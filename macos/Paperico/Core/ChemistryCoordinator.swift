import Foundation
import Observation
import PDFKit
import CryptoKit

@MainActor @Observable
final class ChemistryCoordinator {
    private let library: PaperLibrary
    private let settings: SettingsStore
    private let gate = JobGate(limit: 1)
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    private(set) var jobs: [String: ChemistryJob] = [:]
    private(set) var experimentProgress: Set<String> = []
    private(set) var experimentErrors: [String: String] = [:]
    var changeVersion = 0

    init(library: PaperLibrary, settings: SettingsStore) { self.library = library; self.settings = settings }

    func prepareScope(source: SourceDocument, pageText: String) throws -> (ChemistryScope, Data) {
        guard let url = library.layout.fileURL(forRelativePath: source.relativePath), let pdf = PDFDocument(url: url) else {
            throw PipelineError("未找到可读取的源 PDF。")
        }
        let sourceBytes = try Data(contentsOf: url)
        guard SHA256.hash(data: sourceBytes).map({ String(format: "%02x", $0) }).joined() == source.contentHash else {
            throw PipelineError("源文件已变化，请重新登记后确认范围。")
        }
        let pages = try ChemistryPageSelection.parse(pageText, pageCount: pdf.pageCount)
        let selected = PDFDocument()
        for (index, page) in pages.enumerated() {
            guard let value = pdf.page(at: page)?.copy() as? PDFPage else { throw PipelineError("无法读取所选 PDF 页面。") }
            selected.insert(value, at: index)
        }
        guard let payload = selected.dataRepresentation() else { throw PipelineError("无法准备所选页面。") }
        let config = settings.chemistryClientConfig()
        let root = try config.endpoint("").absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let hash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let scope = ChemistryScope(documentId: source.id, documentRevision: source.revision, payloadHash: hash,
            originalPages: pages, serviceOrigin: root, credentialRevision: settings.chemistryCredentialRevision)
        return (scope, payload)
    }

    func prepareCrop(source: SourceDocument, page: Int, bounds: [Double]) throws -> (ChemistryScope, Data) {
        _ = try EvidenceRegion(pageIndex: page, bounds: bounds)
        guard let url = library.layout.fileURL(forRelativePath: source.relativePath),
              let pdf = PDFDocument(url: url), let pdfPage = pdf.page(at: page) else { throw PipelineError("源页面不可读取。") }
        let original = try Data(contentsOf: url)
        guard SHA256.hash(data: original).map({ String(format: "%02x", $0) }).joined() == source.contentHash else {
            throw PipelineError("源文件已变化，请重新确认。")
        }
        let image = pdfPage.thumbnail(of: CGSize(width: 2200, height: 3000), for: .mediaBox)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let crop = cg.cropping(to: CGRect(x: bounds[0] * Double(cg.width), y: bounds[1] * Double(cg.height),
                  width: (bounds[2] - bounds[0]) * Double(cg.width), height: (bounds[3] - bounds[1]) * Double(cg.height))) else {
            throw PipelineError("请框选一枚完整分子。")
        }
        let bitmap = NSBitmapImageRep(cgImage: crop)
        guard let bytes = bitmap.representation(using: .png, properties: [:]) else { throw PipelineError("无法准备分子图片。") }
        let origin = try settings.chemistryClientConfig().endpoint("").absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return (ChemistryScope(documentId: source.id, documentRevision: source.revision, payloadHash: hash,
            originalPages: [page], serviceOrigin: origin, credentialRevision: settings.chemistryCredentialRevision,
            taskType: .molecule, cropBounds: bounds), bytes)
    }

    /// Called only by the explicit confirmation action, with the exact previewed bytes.
    func submit(paperId: String, scope: ChemistryScope, payload: Data, enrich: Bool) async throws {
        let hash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        guard hash == scope.payloadHash, !scope.originalPages.isEmpty else { throw PipelineError("待提交范围与确认内容不一致。") }
        try validate(scope)
        let existing = try await library.chemistryJobs(paperId: paperId)
        if let active = existing.first(where: { $0.consent.scope == scope && !$0.state.terminal }) {
            resume(active); return
        }
        let now = PaperLibrary.now()
        let consent = ChemistryConsent(id: UUID().uuidString.lowercased(), scope: scope,
            enrichExperiments: enrich, confirmedAt: now)
        let job = ChemistryJob(id: UUID().uuidString.lowercased(), paperId: paperId, consent: consent,
            state: .prepared, createdAt: now, updatedAt: now)
        let file = try await library.chemistryPayloadURL(paperId: paperId, jobId: job.id)
        try LibraryFiles.writeData(payload, to: file)
        try await library.saveChemistryJob(job)
        jobs[job.id] = job
        resume(job)
    }

    func restore() async {
        for paper in await library.listPapers() {
            guard let saved = try? await library.chemistryJobs(paperId: paper.id) else { continue }
            for savedJob in saved {
                let job = savedJob.recoveredAfterInterruption()
                if job.state != savedJob.state { try? await library.saveChemistryJob(job) }
                jobs[job.id] = job
                if !job.state.terminal && job.state != .stopped { resume(job) }
            }
        }
    }

    func resume(_ job: ChemistryJob) {
        guard tasks[job.id] == nil, job.canResume else { return }
        tasks[job.id] = Task { [weak self] in
            guard let self else { return }
            await self.run(job)
            self.tasks[job.id] = nil
        }
    }

    func stop(_ jobId: String) { tasks[jobId]?.cancel() }

    func cancel(paperId: String) async {
        let ids = jobs.values.filter { $0.paperId == paperId }.map(\.id)
        for id in ids { tasks[id]?.cancel() }
        for id in ids { await tasks[id]?.value }
    }

    func analyzeExperiments(paperId: String, document: SourceDocument) async throws {
        guard !experimentProgress.contains(paperId) else { return }
        experimentProgress.insert(paperId)
        experimentErrors[paperId] = nil
        defer { experimentProgress.remove(paperId); changeVersion += 1 }
        do {
            let blocks = try await documentBlocks(paperId: paperId, source: document)
            let revision = try await library.chemistryRevisions(paperId: paperId).first { $0.documentId == document.id }
            let molecules = revision?.molecules.filter { $0.reviewState != .rejected } ?? []
            let pages = Dictionary(uniqueKeysWithValues: molecules.compactMap { molecule -> (String, Int)? in
                guard let page = revision?.evidence.first(where: { $0.id == molecule.evidenceId })?.region?.pageIndex else { return nil }
                return (molecule.id, page)
            })
            var result = try await ChemistryAnalysis.experiments(document: document, blocks: blocks, molecules: molecules,
                moleculePages: pages, config: settings.llmConfig(for: .translation))
            let previous = try await library.experimentAnalysis(paperId: paperId, documentId: document.id)
            for index in result.experiments.indices {
                if let accepted = previous?.experiments.first(where: { $0.id == result.experiments[index].id && $0.reviewState == .accepted }) {
                    result.experiments[index] = accepted
                }
            }
            try Task.checkCancellation()
            try await library.saveExperimentAnalysis(result, paperId: paperId)
        } catch {
            experimentErrors[paperId] = error.localizedDescription
            throw error
        }
    }

    func recommend(paperId: String, source: SourceDocument, force: Bool = false) async throws -> ChemistryRecommendation {
        if !force, let saved = try await library.chemistryRecommendation(paperId: paperId, documentId: source.id),
           saved.documentRevision == source.revision, saved.model == settings.llmConfig(for: .translation).model { return saved }
        let blocks = try await documentBlocks(paperId: paperId, source: source)
        let title = await library.paper(id: paperId)?.displayTitle ?? source.originalFileName
        let result = try await ChemistryAnalysis.recommendation(document: source, blocks: blocks,
            title: title, config: settings.llmConfig(for: .translation))
        try await library.saveChemistryRecommendation(result, paperId: paperId)
        return result
    }

    private func documentBlocks(paperId: String, source: SourceDocument) async throws -> [Block] {
        if source.role == .main { return try await library.paperDetail(id: paperId, markOpened: false).blocks }
        guard let url = library.layout.fileURL(forRelativePath: source.relativePath), let pdf = PDFDocument(url: url) else {
            throw PipelineError("补充材料暂不可读取。")
        }
        return (0..<pdf.pageCount).compactMap { index in
            guard let text = pdf.page(at: index)?.string, !text.isEmpty else { return nil }
            return Block(id: "s\(source.id)-\(index)", order: index, kind: "paragraph", pageIdx: index, bbox: nil,
                sectionTitle: "补充材料", textOriginal: text, textZh: "", oneLiner: "", keywords: [], roleInNarrative: "",
                imagePath: "", captionOriginal: "", captionZh: "", figureType: "", coreTakeaways: [], dataReadingNotes: "",
                tableHtml: "", latex: "", plainExplanation: "", entityRefs: [])
        }
    }

    private func validate(_ scope: ChemistryScope) throws {
        let config = settings.chemistryClientConfig()
        let root = try config.endpoint("").absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !config.token.isEmpty else { throw PipelineError("请先在设置中保存 Chem Token。") }
        guard root == scope.serviceOrigin, settings.chemistryCredentialRevision == scope.credentialRevision else {
            throw PipelineError("服务或账户配置已变化，请恢复原配置以继续已有任务，或重新确认新的请求。")
        }
    }

    private func update(_ job: inout ChemistryJob, state: ChemistryJob.State) async throws {
        job.state = state
        job.updatedAt = PaperLibrary.now()
        try await library.saveChemistryJob(job)
        jobs[job.id] = job
        changeVersion += 1
    }

    private func run(_ saved: ChemistryJob) async {
        var job = saved
        do {
            try validate(job.consent.scope)
            job.error = nil
            try await gate.withPermit {
                try await self.perform(&job)
            }
        } catch {
            job.error = error.localizedDescription
            if job.state == .creating && job.taskId == nil && (Task.isCancelled || !(error is ChemAPIError) || ((error as? ChemAPIError)?.statusCode ?? 0) >= 500) {
                job = job.recoveredAfterInterruption()
            } else if Task.isCancelled { job.state = .stopped; job.error = nil }
            else if job.taskId != nil && (error is URLError || (error as? ChemAPIError)?.statusCode == 429 || ((error as? ChemAPIError)?.statusCode ?? 0) >= 500) { job.state = .stopped }
            else { job.state = .failed }
            job.updatedAt = PaperLibrary.now()
            try? await library.saveChemistryJob(job)
            jobs[job.id] = job
            changeVersion += 1
        }
    }

    private func perform(_ job: inout ChemistryJob) async throws {
        let client = ChemClient(configuration: settings.chemistryClientConfig())
        let scope = job.consent.scope
        guard let source = try await library.sourceDocuments(paperId: job.paperId)
            .first(where: { $0.id == scope.documentId && $0.revision == scope.documentRevision }) else {
            throw PipelineError("任务对应的源文件已变化。")
        }
        let payloadURL = try await library.chemistryPayloadURL(paperId: job.paperId, jobId: job.id)
        if job.taskId == nil {
            guard job.state != .submissionUnknown else { throw PipelineError("请先核实上次提交状态。") }
            let payload = try Data(contentsOf: payloadURL)
            guard SHA256.hash(data: payload).map({ String(format: "%02x", $0) }).joined() == scope.payloadHash else {
                throw PipelineError("已确认的上传文件已变化，请重新选择范围。")
            }
            try await update(&job, state: .creating)
            let created = try await client.create(type: scope.taskType ?? .pdf, fileName: scope.taskType == .molecule ? "paperico-molecule.png" : "paperico-selected.pdf", data: payload)
            job.taskId = created.taskId
            job.upload = created.files?.first?.upload
            try await update(&job, state: job.upload == nil ? .pending : .uploading)
        }
        guard let taskId = job.taskId else { throw PipelineError("缺少远程任务 ID。") }
        if job.state == .uploading, let upload = job.upload {
            try await client.upload(Data(contentsOf: payloadURL), receipt: upload)
            job.upload = nil
            try await update(&job, state: .pending)
        }
        let started = ContinuousClock.now
        var polls = 0
        while true {
            try Task.checkCancellation()
            guard started.duration(to: .now) < .seconds(4 * 3600) else { throw URLError(.timedOut) }
            try validate(scope)
            let status: ChemClient.TaskStatus
            do { status = try await client.status(taskId: taskId) }
            catch let error as ChemAPIError where error.statusCode == 429 || error.statusCode >= 500 {
                try await Task.sleep(for: .seconds(min(90, max(5, error.retryAfter ?? 15)))); continue
            } catch let error as URLError where error.code != .cancelled {
                try await Task.sleep(for: .seconds(15)); continue
            }
            if status.state == "completed" {
                guard let url = status.apicallMolUrl else { throw PipelineError("已完成任务缺少结构结果地址。") }
                job.resultURL = url
                try await update(&job, state: .downloading)
                let result = try await client.result(at: url)
                try Task.checkCancellation()
                try await ChemistryResultImporter.save(result.rawData, source: source, paperId: job.paperId,
                    jobId: taskId, originalPages: scope.originalPages, cropBounds: scope.cropBounds, library: library)
                if job.consent.enrichExperiments {
                    try await update(&job, state: .enriching)
                    do { try await analyzeExperiments(paperId: job.paperId, document: source) }
                    catch { job.error = "结构已保存，实验整理需继续：\(error.localizedDescription)" }
                }
                try await update(&job, state: .completed)
                return
            }
            if status.state == "waiting-file", let upload = job.upload {
                try await client.upload(Data(contentsOf: payloadURL), receipt: upload)
                job.upload = nil
            } else if status.isTerminal {
                job.remoteTerminalFailure = true
                throw PipelineError(status.error?.message ?? "远程化学任务已结束，状态为\(status.state)。")
            }
            try await update(&job, state: status.state == "running" ? .running : .pending)
            polls += 1
            guard started.duration(to: .now) < .seconds(4 * 3600) else {
                throw URLError(.timedOut)
            }
            try await Task.sleep(for: .seconds(polls < 60 ? 5 : min(90, polls / 6)))
        }
    }
}
