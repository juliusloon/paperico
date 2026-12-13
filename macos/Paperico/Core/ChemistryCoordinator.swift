import Foundation
import Observation
import AppKit
import PDFKit
import CryptoKit
import OSLog

private let chemLog = Logger(subsystem: "com.paperico.app", category: "chemistry")

@MainActor @Observable
final class ChemistryCoordinator {
    private let library: PaperLibrary
    private let settings: any ChemistrySettingsProviding
    private let gate = JobGate(limit: 1)
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    private(set) var jobs: [String: ChemistryJob] = [:]
    private(set) var pollStats: [String: (attempts: Int, elapsedSeconds: Int)] = [:]
    private(set) var synthesisProgress: Set<String> = []
    private(set) var synthesisErrors: [String: String] = [:]
    private(set) var pendingChemPaperIds: [String] = []
    private(set) var batchEnriching = false
    private(set) var batchStatus = ""
    @ObservationIgnored private var batchTask: Task<Void, Never>?
    var changeVersion = 0

    init(library: PaperLibrary, settings: any ChemistrySettingsProviding) { self.library = library; self.settings = settings }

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
    func submit(paperId: String, scope: ChemistryScope, payload: Data, enrich: Bool, useVLMFallback: Bool = false) async throws {
        let hash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        guard hash == scope.payloadHash, !scope.originalPages.isEmpty else { throw PipelineError("待提交范围与确认内容不一致。") }
        try validate(scope)
        let existing = try await library.chemistryJobs(paperId: paperId)
        if let active = existing.first(where: { !$0.state.terminal && $0.consent.scope.matchesRequest(scope) }) {
            resume(active); return
        }
        let now = PaperLibrary.now()
        let consent = ChemistryConsent(id: UUID().uuidString.lowercased(), scope: scope,
            enrichExperiments: enrich, confirmedAt: now, useVLMFallback: useVLMFallback ? true : nil)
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

    func stopBatchEnrichment() {
        batchTask?.cancel()
        batchTask = nil
        batchEnriching = false
        batchStatus = "已停止批量补全"
    }

    func clearBatchStatus() {
        if !batchEnriching { batchStatus = "" }
    }

    /// Runs metadata backfill (Crossref/arXiv + PDF fallback) and configured local LLM synthesis
    /// (recommendations, 1-to-1 molecule/reaction synthesis on existing Chem data, and cross-paper relations).
    /// MinerU.Chem API jobs run ONLY when `includeMolecules == true` after user confirmation.
    func enrichLibrary(paperIds: [String]? = nil, includeMolecules: Bool = false,
                       inferRelations: Bool = true, forceSynthesis: Bool = false) async {
        guard !batchEnriching else { return }
        batchEnriching = true
        batchStatus = "正在准备补全全部文献信息…"
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performLibraryEnrichment(paperIds: paperIds, includeMolecules: includeMolecules,
                                                inferRelations: inferRelations, forceSynthesis: forceSynthesis)
        }
        batchTask = task
        await task.value
        batchTask = nil
        batchEnriching = false
    }

    private func performLibraryEnrichment(paperIds: [String]?, includeMolecules: Bool,
                                          inferRelations: Bool, forceSynthesis: Bool) async {
        let allReady = await library.listPapers().filter { $0.statusEnum == .ready }
        let targets = if let paperIds {
            allReady.filter { paperIds.contains($0.id) }
        } else {
            allReady
        }
        guard !targets.isEmpty else {
            batchStatus = "暂无可补全的已就绪论文"
            return
        }

        // Phase A: Public DOI/arXiv metadata backfill (does not require paid model keys).
        for (idx, paper) in targets.enumerated() {
            if Task.isCancelled { return }
            if paper.metaSource != MetaSource.manual && (paper.authors.isEmpty || paper.year == nil || paper.venue.isEmpty) {
                batchStatus = "正在识别元数据（\(idx + 1)/\(targets.count)）：\(paper.displayTitle)"
                _ = try? await MetadataRecognition.backfill(paperId: paper.id, library: library)
                changeVersion += 1
            }
        }

        // Phase B: Standard macOS Keychain authorization if credentials are locked.
        if settings.credentialsNeedAuthorization {
            batchStatus = "正在读取已保存的服务凭据…"
            await settings.readSavedCredentials(allowInteraction: true)
        }

        let llmReady = settings.llmConfig(for: .translation).isConfigured
        let chemReady = includeMolecules && settings.chemistryCredentialConfigured
        guard llmReady else {
            batchStatus = "元数据已补全；请在设置中解锁或配置 AI 模型以整理分子与反应"
            return
        }

        // Phase C1: Local LLM chemical structure recommendation + synthesis for already-parsed Chem papers.
        var completed = 0
        var pendingChem: [String] = []
        var chemCandidates: [(PaperListItem, SourceDocument)] = []
        for (idx, paper) in targets.enumerated() {
            if Task.isCancelled { return }
            guard let sources = try? await library.sourceDocuments(paperId: paper.id),
                  let source = sources.first(where: { $0.role == .main }) else { continue }

            let title = paper.displayTitle
            if (try? await library.chemistryRecommendation(paperId: paper.id, documentId: source.id)) == nil {
                batchStatus = "正在评估结构推荐（\(idx + 1)/\(targets.count)）：\(title)"
                _ = try? await recommend(paperId: paper.id, source: source)
                changeVersion += 1
            }

            if Task.isCancelled { return }
            let existingRevisions = (try? await library.chemistryRevisions(paperId: paper.id)) ?? []
            let hasRevisions = existingRevisions.contains { $0.documentId == source.id && !$0.providerJobId.hasPrefix("inline-text-") }
            let existingReactions = try? await library.reactionAnalysis(paperId: paper.id, documentId: source.id)
            let rec = try? await library.chemistryRecommendation(paperId: paper.id, documentId: source.id)
            let willRunOcsr = !hasRevisions && chemReady && (rec != nil && rec?.decision != .notRecommended && !(rec?.suggestedPages.isEmpty ?? true))
            let existingJobs = (try? await library.chemistryJobs(paperId: paper.id)) ?? []
            let chemReturnedEmpty = existingJobs.contains { job in
                job.consent.scope.documentId == source.id &&
                (job.remoteTerminalFailure == true || (job.error?.contains("未检测到化学内容") == true))
            }
            let hasTextEvidence = await hasTextOrTableChemistryEvidence(paperId: paper.id, document: source)
            let shouldSynthesize = hasRevisions || ((rec?.decision == .recommend || rec?.decision == .uncertain || chemReturnedEmpty) && hasTextEvidence)
            if !willRunOcsr && shouldSynthesize && (forceSynthesis || existingReactions == nil) {
                batchStatus = "正在整理分子身份与反应（\(idx + 1)/\(targets.count)）：\(title)"
                do {
                    try await synthesizeChemistry(paperId: paper.id, document: source)
                } catch {
                    chemLog.error("Batch synthesis failed for \(paper.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
                changeVersion += 1
            }

            if !hasRevisions,
               let rec,
               rec.decision != .notRecommended, !rec.suggestedPages.isEmpty {
                pendingChem.append(paper.id)
                if chemReady { chemCandidates.append((paper, source)) }
            }
            completed += 1
        }
        pendingChemPaperIds = pendingChem

        // Phase C2: MinerU.Chem molecular structure extraction ONLY when explicitly confirmed by caller.
        for (idx, (paper, source)) in chemCandidates.enumerated() {
            if Task.isCancelled { return }
            let existingRevisions = (try? await library.chemistryRevisions(paperId: paper.id)) ?? []
            if existingRevisions.contains(where: { $0.documentId == source.id && !$0.providerJobId.hasPrefix("inline-text-") }) { continue }
            guard let rec = try? await library.chemistryRecommendation(paperId: paper.id, documentId: source.id) else { continue }
            let pages = Array(rec.suggestedPages.prefix(4))
            let existingJobs = (try? await library.chemistryJobs(paperId: paper.id)) ?? []
            let matchesTarget: (ChemistryJob) -> Bool = { job in
                let scope = job.consent.scope
                return scope.documentId == source.id &&
                    scope.documentRevision == source.revision &&
                    scope.originalPages == pages &&
                    (scope.taskType ?? .pdf) == .pdf
            }
            if existingJobs.contains(where: { $0.state == .completed && matchesTarget($0) }) { continue }
            if let active = existingJobs.first(where: { !$0.state.terminal && $0.canResume && matchesTarget($0) }) {
                batchStatus = "正在识别分子结构（\(idx + 1)/\(chemCandidates.count)）：\(paper.displayTitle)"
                resume(active)
                await tasks[active.id]?.value
                changeVersion += 1
                continue
            }
            let pageText = pages.map { String($0 + 1) }.joined(separator: ",")
            if let (scope, payload) = try? prepareScope(source: source, pageText: pageText) {
                batchStatus = "正在识别分子结构（\(idx + 1)/\(chemCandidates.count)）：\(paper.displayTitle)"
                if (try? await submit(paperId: paper.id, scope: scope, payload: payload, enrich: true)) != nil {
                    let matchingJob = jobs.values.first(where: { $0.paperId == paper.id && !$0.state.terminal && $0.consent.scope.matchesRequest(scope) })
                        ?? jobs.values.first(where: { $0.paperId == paper.id && $0.consent.scope.matchesRequest(scope) })
                    if let jobId = matchingJob?.id {
                        await tasks[jobId]?.value
                    }
                }
                changeVersion += 1
            }
        }

        // Phase C3: Discover directional upstream-downstream relations across the target papers.
        if inferRelations && targets.count >= 2 {
            var details: [PaperDetail] = []
            var summaries: [String: String] = [:]
            for paper in targets {
                if Task.isCancelled { return }
                if let detail = try? await library.paperDetail(id: paper.id, markOpened: false) {
                    details.append(detail)
                    if let summary = try? await library.chemistryContext(paperId: paper.id, budget: 600), !summary.isEmpty {
                        summaries[paper.id] = summary
                    }
                }
            }
            let existingRelations = (try? await library.literatureRelations(projectId: nil)) ?? []
            let reviewedIds = Set(existingRelations.filter { $0.reviewState == .accepted || $0.reviewState == .rejected }.map(\.id))
            let upstreamCoveredIds = Set(existingRelations.filter { $0.kind == .upstream }.flatMap { [$0.fromPaperId, $0.toPaperId] })
            for (idx, detail) in details.enumerated() {
                if Task.isCancelled { return }
                if !forceSynthesis && upstreamCoveredIds.contains(detail.paper.id) { continue }
                batchStatus = "正在分析文献上下游关系（\(idx + 1)/\(details.count)）：\(detail.paper.displayTitle)"
                let peers = details.filter { $0.paper.id != detail.paper.id }
                do {
                    let inferred = try await ChemistryAnalysis.relations(paper: detail, candidates: peers,
                                                                         chemistrySummaries: summaries,
                                                                         config: settings.llmConfig(for: .translation))
                    let filtered = inferred.filter { !reviewedIds.contains($0.id) }
                    if !filtered.isEmpty {
                        try? await library.saveLiteratureRelations(filtered)
                        changeVersion += 1
                    }
                } catch {
                    chemLog.error("Upstream relation inference failed for \(detail.paper.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
        }

        let confirmHint = pendingChem.isEmpty ? "" : "（\(pendingChem.count) 篇含结构待确认解析）"
        batchStatus = "已完成 \(completed) 篇文献的信息与化学关联整理\(confirmHint)"
    }

    func cancel(paperId: String) async {
        let ids = jobs.values.filter { $0.paperId == paperId }.map(\.id)
        for id in ids { tasks[id]?.cancel() }
        for id in ids { await tasks[id]?.value }
    }

    func synthesizeChemistry(paperId: String, document: SourceDocument) async throws {
        guard !synthesisProgress.contains(paperId) else { return }
        synthesisProgress.insert(paperId)
        synthesisErrors[paperId] = nil
        defer { synthesisProgress.remove(paperId); changeVersion += 1 }
        do {
            let blocks = try await documentBlocks(paperId: paperId, source: document)
            if !blocks.isEmpty {
                let engine = ChemicalStructureService()
                _ = try? await InlineChemistryExtractor.extractAndPersist(
                    paperId: paperId,
                    document: document,
                    blocks: blocks,
                    library: library,
                    engine: engine
                )
            }
            let revision = try await library.chemistryRevisions(paperId: paperId).first { $0.documentId == document.id }
            let molecules = revision?.molecules.filter {
                $0.reviewState != .rejected &&
                $0.reviewState != .conflict &&
                $0.isMultiCoreMixture != true &&
                $0.hasPlaceholderAtom != true
            } ?? []
            let pages = Dictionary(uniqueKeysWithValues: molecules.compactMap { molecule -> (String, Int)? in
                guard let page = revision?.evidence.first(where: { $0.id == molecule.evidenceId })?.region?.pageIndex else { return nil }
                return (molecule.id, page)
            })
            var synthesis = try await ChemistryAnalysis.synthesizeChemistry(
                document: document, blocks: blocks, molecules: molecules,
                moleculePages: pages, config: settings.llmConfig(for: .translation)
            )
            let previous = try await library.reactionAnalysis(paperId: paperId, documentId: document.id)
            for index in synthesis.reactionAnalysis.reactions.indices {
                if let accepted = previous?.reactions.first(where: { $0.id == synthesis.reactionAnalysis.reactions[index].id && $0.reviewState == .accepted }) {
                    synthesis.reactionAnalysis.reactions[index] = accepted
                }
            }
            try Task.checkCancellation()
            try await library.applyMoleculeEnrichments(paperId: paperId, documentId: document.id, enrichments: synthesis.moleculeEnrichments)
            try await library.saveReactionAnalysis(synthesis.reactionAnalysis, paperId: paperId)
        } catch {
            chemLog.error("synthesizeChemistry failed for \(paperId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            synthesisErrors[paperId] = error.localizedDescription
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

    private func hasTextOrTableChemistryEvidence(paperId: String, document: SourceDocument) async -> Bool {
        guard let blocks = try? await documentBlocks(paperId: paperId, source: document), !blocks.isEmpty else {
            return false
        }
        if blocks.contains(where: { $0.kind == "table" || !$0.tableHtml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return true
        }
        let keywords = ["reaction", "catalyst", "ligand", "yield", "coupling", "solvent", "equiv", "scheme",
                        "反应", "催化", "配体", "产率", "偶联", "溶剂", "底物", "产物", "当量"]
        return blocks.contains { block in
            let text = (block.textOriginal + " " + block.captionOriginal).lowercased()
            return keywords.contains { text.contains($0) }
        }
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
            pollStats[job.id] = nil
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
                if job.consent.useVLMFallback == true {
                    _ = await runVLMPageFallbackIfNeeded(paperId: job.paperId, document: source, scope: scope, jobId: taskId)
                }
                if job.consent.enrichExperiments {
                    try await update(&job, state: .enriching)
                    do { try await synthesizeChemistry(paperId: job.paperId, document: source) }
                    catch { job.error = "结构已保存，化学梳理需继续：\(error.localizedDescription)" }
                }
                try await update(&job, state: .completed)
                pollStats[job.id] = nil
                return
            }
            if status.state == "waiting-file", let upload = job.upload {
                try await client.upload(Data(contentsOf: payloadURL), receipt: upload)
                job.upload = nil
            } else if status.isTerminal {
                let vlmSaved = job.consent.useVLMFallback == true
                    ? await runVLMPageFallbackIfNeeded(paperId: job.paperId, document: source, scope: scope, jobId: taskId)
                    : 0
                if job.consent.enrichExperiments {
                    let hasEvidence = await hasTextOrTableChemistryEvidence(paperId: job.paperId, document: source)
                    if vlmSaved > 0 || job.consent.useVLMFallback == true || hasEvidence {
                        do {
                            try await synthesizeChemistry(paperId: job.paperId, document: source)
                        } catch {
                            let failedPaperId = job.paperId
                            chemLog.error("Fallback text/table chemistry synthesis failed for \(failedPaperId, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        }
                    }
                }
                pollStats[job.id] = nil
                job.remoteTerminalFailure = true
                throw PipelineError(status.error?.message ?? "远程化学任务已结束，状态为\(status.state)。")
            }
            polls += 1
            let elapsed = Int(started.duration(to: .now).components.seconds)
            pollStats[job.id] = (attempts: polls, elapsedSeconds: max(0, elapsed))
            try await update(&job, state: status.state == "running" ? .running : .pending)
            guard started.duration(to: .now) < .seconds(4 * 3600) else {
                throw URLError(.timedOut)
            }
            try await Task.sleep(for: .seconds(polls < 60 ? 5 : min(90, polls / 6)))
        }
    }

    @discardableResult
    private func runVLMPageFallbackIfNeeded(
        paperId: String,
        document: SourceDocument,
        scope: ChemistryScope,
        jobId: String
    ) async -> Int {
        let llm = settings.llmConfig(for: .translation)
        guard llm.isConfigured else { return 0 }
        let url = library.layout.fileURL(forRelativePath: document.relativePath)
        guard let url, let pdf = PDFDocument(url: url) else { return 0 }

        let existingRevisions = (try? await library.chemistryRevisions(paperId: paperId)) ?? []
        let previous = existingRevisions.first { $0.documentId == document.id }
        let pagesWithMolecules: Set<Int> = Set((previous?.molecules ?? []).compactMap { mol in
            guard mol.reviewState != .rejected, mol.computedStructure?.computable == true else { return nil }
            return previous?.evidence.first(where: { $0.id == mol.evidenceId })?.region?.pageIndex
        })
        let blocks = (try? await documentBlocks(paperId: paperId, source: document)) ?? []
        let engine = ChemicalStructureService()
        var existingMols = previous?.molecules ?? []
        var existingEv = previous?.evidence ?? []
        var seenSmiles = Set(existingMols.compactMap { $0.computedStructure?.canonicalSmiles })
        var addedCount = 0

        for pageIndex in scope.originalPages.prefix(4) where !pagesWithMolecules.contains(pageIndex) {
            if Task.isCancelled { break }
            guard let page = pdf.page(at: pageIndex) else { continue }
            let rendered = page.thumbnail(of: NSSize(width: 1200, height: 1550), for: .mediaBox)
            let imageData: Data? = {
                guard let cg = rendered.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
                let target: CGImage
                if let bounds = scope.cropBounds, bounds.count == 4,
                   let cropped = cg.cropping(to: CGRect(
                       x: bounds[0] * Double(cg.width),
                       y: bounds[1] * Double(cg.height),
                       width: (bounds[2] - bounds[0]) * Double(cg.width),
                       height: (bounds[3] - bounds[1]) * Double(cg.height)
                   )) {
                    target = cropped
                } else {
                    target = cg
                }
                return NSBitmapImageRep(cgImage: target).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
            }()
            guard let imageData, !imageData.isEmpty else { continue }
            let captions = blocks
                .filter { $0.pageIdx == pageIndex && (!$0.captionOriginal.isEmpty || !$0.captionZh.isEmpty) }
                .map { $0.captionOriginal.isEmpty ? $0.captionZh : $0.captionOriginal }
                .joined(separator: " ")
            guard let candidates = try? await ChemistryAnalysis.extractMoleculesFromPageImage(
                imageData: imageData,
                mimeType: "image/jpeg",
                pageIndex: pageIndex,
                captionHint: captions,
                useVLMFallback: true,
                config: llm
            ) else { continue }

            for item in candidates {
                if Task.isCancelled { break }
                guard let structure = try? await engine.analyze(item.smiles),
                      structure.computable,
                      structure.hasPlaceholderAtom != true,
                      structure.isMultiCoreMixture != true,
                      let canonical = structure.canonicalSmiles,
                      !canonical.isEmpty,
                      seenSmiles.insert(canonical).inserted else { continue }
                var annotated = structure
                annotated.structureSource = "vlm_fallback"
                let entity = try? await library.registerChemicalStructure(annotated)
                let evId = UUID().uuidString.lowercased()
                let region = try? EvidenceRegion(pageIndex: pageIndex, bounds: scope.cropBounds)
                existingEv.append(SourceEvidence(
                    id: evId, paperId: paperId, documentId: document.id, documentRevision: document.revision,
                    region: region, quote: item.name ?? item.label, quoteHash: ""
                ))
                let molName = (item.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                    $0.isEmpty ? nil : ChemicalField(value: $0, rawValue: $0, origin: .model, evidenceIds: [evId])
                }
                existingMols.append(MoleculeOccurrence(
                    id: UUID().uuidString.lowercased(),
                    documentId: document.id,
                    documentRevision: document.revision,
                    providerJobId: "\(jobId)-vlm",
                    providerMoleculeId: nil,
                    label: item.label.trimmingCharacters(in: .whitespacesAndNewlines),
                    smilesExpanded: canonical,
                    smilesUnexpanded: "",
                    molBlock: annotated.molBlock ?? "",
                    svg: annotated.svg,
                    evidenceId: evId,
                    entityId: entity?.id,
                    entityRevision: entity?.revision,
                    computedStructure: annotated,
                    labelOrigin: .paperText,
                    name: molName,
                    role: item.role,
                    experimentalHandling: nil,
                    handlingBlockIds: nil,
                    reviewState: .unreviewed,
                    structureSource: "vlm_fallback",
                    structureConflict: annotated.structureConflict,
                    fragmentCount: annotated.fragmentCount,
                    isMultiCoreMixture: annotated.isMultiCoreMixture,
                    parentCanonicalSmiles: annotated.parentCanonicalSmiles,
                    parentInchiKey: annotated.parentInchiKey,
                    hasPlaceholderAtom: annotated.hasPlaceholderAtom
                ))
                addedCount += 1
            }
        }

        if addedCount > 0 {
            let revision = ChemistryRevision(
                id: previous?.id ?? UUID().uuidString.lowercased(),
                documentId: document.id,
                documentRevision: document.revision,
                providerJobId: previous?.providerJobId ?? "\(jobId)-vlm",
                molecules: existingMols,
                reactions: previous?.reactions ?? [],
                experiments: previous?.experiments ?? [],
                evidence: existingEv,
                createdAt: PaperLibrary.now()
            )
            try? await library.saveChemistryRevision(revision, rawData: Data("{\"vlm_fallback\":true}".utf8), paperId: paperId)
            changeVersion += 1
        }
        return addedCount
    }
}
