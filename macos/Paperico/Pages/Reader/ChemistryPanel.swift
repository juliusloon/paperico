import SwiftUI
import UniformTypeIdentifiers
import PDFKit

struct ChemistryPanel: View {
    @Environment(\.palette) private var palette
    @Environment(ReaderStore.self) private var readerStore
    @Environment(AppServices.self) private var services
    @State private var documents: [SourceDocument] = []
    @State private var revisions: [ChemistryRevision] = []
    @State private var selectedDocumentId = ""
    @State private var importing = false
    @State private var importResult = false
    @State private var busy = false
    @State private var error = ""
    @State private var recommendation: ChemistryRecommendation?
    @State private var checkingRecommendation = false
    @State private var showingConfirmation = false
    @State private var showingCrop = false
    @State private var experiments: [PaperExperiment] = []
    @State private var editingIdentity = false
    @State private var editingMoleculeId = ""
    @State private var moleculeLabel = ""
    @State private var moleculeName = ""
    @State private var preview: ChemicalSourcePreview?

    private var paperId: String { readerStore.paper?.paper.id ?? "" }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text("源文件").font(.system(size: 14, weight: .semibold))
                ForEach(documents) { document in
                    Label(document.originalFileName, systemImage: document.role == .main ? "doc.text" : "paperclip")
                        .font(.system(size: 12)).foregroundStyle(palette.gray600)
                        .lineLimit(2)
                }
                if !documents.isEmpty {
                    PillPicker(selection: $selectedDocumentId,
                        options: documents.map { ($0.id, $0.originalFileName) })
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { importActions }
                    VStack(alignment: .leading, spacing: 8) { importActions }
                }
                workflowActions
                if busy { ProgressView("正在整理结构…").font(.system(size: 12)) }
                if !error.isEmpty {
                    Text(error).font(.system(size: 12)).foregroundStyle(palette.danger)
                        .textSelection(.enabled)
                }
                if revisions.flatMap(\.molecules).isEmpty && !busy {
                    Text("尚无化学识别结果。确认页码后解析，或框选单个分子重试。")
                        .font(.system(size: 12)).foregroundStyle(palette.gray500)
                }
                experimentCards
                ForEach(revisions.filter { $0.documentId == selectedDocumentId }, id: \.id) { revision in
                    ForEach(revision.molecules) { molecule in
                        moleculeCard(molecule, revision: revision)
                    }
                }
            }.padding(16)
        }
        .task(id: "\(paperId)-\(services.chemistry.changeVersion)") { await reload() }
        .onChange(of: selectedDocumentId) { _, _ in Task { await reload() } }
        .sheet(isPresented: $showingConfirmation) {
            if let source = documents.first(where: { $0.id == selectedDocumentId }), let recommendation {
                ChemistryConfirmationSheet(source: source, recommendation: recommendation) { scope, payload, enrich in
                    try await services.chemistry.submit(paperId: paperId, scope: scope, payload: payload, enrich: enrich)
                }
            }
        }
        .sheet(isPresented: $showingCrop) {
            if let source = documents.first(where: { $0.id == selectedDocumentId }) {
                ChemistryCropSheet(source: source) { scope, payload, enrich in
                    try await services.chemistry.submit(paperId: paperId, scope: scope, payload: payload, enrich: enrich)
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: importResult ? [.json] : [.pdf]) { result in
            switch result {
            case .success(let url): Task { await importFile(url) }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .alert("校正分子标识", isPresented: $editingIdentity) {
            TextField("原文代号，例如 1a", text: $moleculeLabel)
            TextField("名称或数据库标识（可选）", text: $moleculeName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                Task {
                    do { try await services.library.setMoleculeIdentity(paperId: paperId, occurrenceId: editingMoleculeId,
                        label: moleculeLabel, name: moleculeName); await reload() }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: { Text("保存更正与原文证据关联，并保留历史版本；核对状态重置为未核对。") }
        .sheet(item: $preview) { selection in
            ChemicalSourceSheet(selection: selection)
        }
    }

    @ViewBuilder private var importActions: some View {
        ToolbarButton(title: "添加补充材料", icon: "paperclip", disabled: busy || paperId.isEmpty) {
            importResult = false
            importing = true
        }
        ToolbarButton(title: "导入识别结果", icon: Ic.upload,
                      disabled: busy || selectedDocumentId.isEmpty) {
            importResult = true
            importing = true
        }
    }

    private func moleculeCard(_ molecule: MoleculeOccurrence, revision: ChemistryRevision) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                if let svg = molecule.computedStructure?.svg,
                   let image = NSImage(data: Data(svg.utf8)) {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 170)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10))
                }
                if let formula = molecule.computedStructure?.formula {
                    Text("分子式 \(formula)").font(.system(size: 13))
                    Text("根据识别结构本地计算 · RDKit \(molecule.computedStructure?.version ?? "")")
                        .font(.system(size: 11)).foregroundStyle(palette.gray500)
                } else if let reason = molecule.computedStructure?.reason {
                    Text(reason).font(.system(size: 12)).foregroundStyle(palette.gray500)
                }
                if let name = molecule.name { Text("名称/标识 · \(name.value)").font(.system(size: 12)) }
                ToolbarButton(title: "校正代号与名称", icon: "pencil") {
                    editingMoleculeId = molecule.id; moleculeLabel = molecule.label; moleculeName = molecule.name?.value ?? ""
                    editingIdentity = true
                }
                Text(molecule.smilesExpanded.isEmpty ? "未获得展开结构" : molecule.smilesExpanded)
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { moleculeActions(molecule, revision: revision) }
                    VStack(alignment: .leading, spacing: 8) { moleculeActions(molecule, revision: revision) }
                }
                ToolbarButton(title: "加入提问", icon: "text.bubble") {
                    readerStore.addAttachedContext(AttachedContext(type: "text_selection", snippet:
                        "识别结构（\(molecule.reviewState.label)）：\(molecule.label)；SMILES=\(molecule.smilesExpanded)；本地计算分子式=\(molecule.computedStructure?.formula ?? "未知")。请结合原图核对。"))
                }
                Menu("核对状态") {
                    ForEach([ChemicalReviewState.unreviewed, .accepted, .rejected], id: \.self) { state in
                        Button(state.label) {
                            Task {
                                do {
                                    try await services.library.setMoleculeReview(paperId: paperId,
                                        occurrenceId: molecule.id, state: state)
                                    await reload()
                                } catch { self.error = error.localizedDescription }
                            }
                        }
                    }
                }.font(.system(size: 12))
            }.padding(.top, 10)
        } label: {
            HStack(spacing: 8) {
                Text(molecule.label.isEmpty ? "未标注代号" : molecule.label)
                    .font(.system(size: 14, weight: .medium))
                Spacer(minLength: 0)
                ChemicalReviewBadge(state: molecule.reviewState)
            }
        }
        .padding(12).liquidInset(cornerRadius: 14)
    }

    @ViewBuilder private func moleculeActions(_ molecule: MoleculeOccurrence, revision: ChemistryRevision) -> some View {
        if let evidence = revision.evidence.first(where: { $0.id == molecule.evidenceId }),
           let region = evidence.region,
           let source = documents.first(where: { $0.id == molecule.documentId }),
           let url = services.library.layout.fileURL(forRelativePath: source.relativePath) {
            ToolbarButton(title: "原文 P\(region.pageIndex + 1)", icon: Ic.fileText) {
                preview = ChemicalSourcePreview(url: url, name: source.originalFileName, region: region)
            }
        }
        ToolbarButton(title: "复制 SMILES", icon: "doc.on.doc", disabled: molecule.smilesExpanded.isEmpty) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(molecule.smilesExpanded, forType: .string)
        }
    }

    private func reload() async {
        let id = paperId
        guard !id.isEmpty else { return }
        do {
            let sources = try await services.library.sourceDocuments(paperId: id)
            let values = try await services.library.chemistryRevisions(paperId: id)
            guard paperId == id else { return }
            documents = sources
            revisions = values
            if !sources.contains(where: { $0.id == selectedDocumentId }) { selectedDocumentId = sources.first?.id ?? "" }
            if !selectedDocumentId.isEmpty {
                recommendation = try await services.library.chemistryRecommendation(paperId: id, documentId: selectedDocumentId)
                experiments = try await services.library.experimentAnalysis(paperId: id, documentId: selectedDocumentId)?.experiments ?? []
            }
        } catch { self.error = error.localizedDescription }
    }

    private func importFile(_ url: URL) async {
        let id = paperId
        let selected = selectedDocumentId
        let isResult = importResult
        busy = true
        error = ""
        defer { busy = false }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            if isResult {
                guard let source = documents.first(where: { $0.id == selected }) else {
                    throw PipelineError("请先选择结果对应的源文件。")
                }
                try await importMolecules(data, source: source, paperId: id)
            } else {
                _ = try await services.library.addSourceDocument(paperId: id, fileName: url.lastPathComponent, data: data)
            }
            if paperId == id { await reload() }
        } catch { self.error = error.localizedDescription }
    }

    private func importMolecules(_ data: Data, source: SourceDocument, paperId: String) async throws {
        try await ChemistryResultImporter.save(data, source: source, paperId: paperId,
            jobId: "import-" + UUID().uuidString.lowercased(), library: services.library)
    }

    private var workflowActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let recommendation {
                Label(recommendation.decision == .recommend ? "建议识别分子结构" : recommendation.decision == .uncertain ? "结构识别需检查" : "暂不建议化学识别",
                      systemImage: "sparkles").font(.system(size: 13, weight: .medium))
                ForEach(recommendation.reasons, id: \.self) { Text($0).font(.system(size: 12)).foregroundStyle(palette.gray600) }
                Text("基于文字与图注的建议，图像内容请核对预览。图注与图像可能分处相邻页。")
                    .font(.system(size: 11)).foregroundStyle(palette.gray500)
                Button("重新判断") { Task { await checkRecommendation(force: true, showScope: false) } }
                    .font(.system(size: 12)).disabled(checkingRecommendation)
            }
            ToolbarButton(title: recommendation == nil ? "检查化学解析建议" : "选择范围并确认", icon: "sparkles",
                          busy: checkingRecommendation, disabled: selectedDocumentId.isEmpty) {
                Task { await checkRecommendation() }
            }
            ToolbarButton(title: "框选单个分子", icon: "crop", disabled: selectedDocumentId.isEmpty) { showingCrop = true }
            ToolbarButton(title: "整理实验与反应", icon: "list.bullet.rectangle",
                busy: services.chemistry.experimentProgress.contains(paperId), disabled: selectedDocumentId.isEmpty) {
                guard let source = documents.first(where: { $0.id == selectedDocumentId }) else { return }
                Task {
                    do { try await services.chemistry.analyzeExperiments(paperId: paperId, document: source); await reload() }
                    catch { self.error = error.localizedDescription }
                }
            }
            ForEach(services.chemistry.jobs.values.filter { $0.paperId == paperId }.sorted { $0.createdAt > $1.createdAt }) { job in
                VStack(alignment: .leading, spacing: 6) {
                    Text(job.state.label).font(.system(size: 12, weight: .medium))
                    if let taskId = job.taskId {
                        Text(taskId).font(.system(size: 10, design: .monospaced)).foregroundStyle(palette.gray500).textSelection(.enabled)
                    }
                    Text(job.consent.scope.taskType == .molecule ? "已确认 1 张分子图片" : "已确认 \(job.consent.scope.originalPages.count) 页")
                        .font(.system(size: 11)).foregroundStyle(palette.gray500)
                    if let error = job.error { Text(error).font(.system(size: 11)).foregroundStyle(palette.danger) }
                    if job.state == .stopped || (job.state == .failed && job.canResume) {
                        Button("继续已有任务") { services.chemistry.resume(job) }.font(.system(size: 12))
                    } else if !job.state.terminal {
                        Button("停止本地等待") { services.chemistry.stop(job.id) }.font(.system(size: 12))
                    }
                }.padding(10).liquidInset(cornerRadius: 12)
            }
        }
    }

    private var experimentCards: some View {
        ForEach(experiments) { record in
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 8) {
                    Text(record.description).font(.system(size: 12)).textSelection(.enabled)
                    ForEach(record.conditions.sorted { $0.key < $1.key }, id: \.key) { key, value in
                        Text("\(key) · \(value)").font(.system(size: 12)).foregroundStyle(palette.gray600)
                    }
                    ForEach(record.outcomes.sorted { $0.key < $1.key }, id: \.key) { key, value in
                        Text("\(key) · \(value)").font(.system(size: 12)).textSelection(.enabled)
                    }
                    FlowChips {
                        ForEach(record.blockIds, id: \.self) { id in
                            Button("证据 \(id.split(separator: "-").last ?? "")") { openExperimentEvidence(id) }
                                .font(.system(size: 11)).buttonStyle(.plain).foregroundStyle(palette.accent)
                        }
                    }
                    ForEach(record.moleculeIds, id: \.self) { moleculeId in
                        if let revision = revisions.first(where: { $0.molecules.contains { $0.id == moleculeId } }),
                           let molecule = revision.molecules.first(where: { $0.id == moleculeId }) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("关联分子（待结合证据核对） · \(molecule.label.isEmpty ? String(molecule.smilesExpanded.prefix(35)) : molecule.label)")
                                    .font(.system(size: 12, weight: .medium))
                                moleculeActions(molecule, revision: revision)
                            }
                        }
                    }
                    Menu("调整分子关联") {
                        ForEach(revisions.filter { $0.documentId == selectedDocumentId }.flatMap(\.molecules)) { molecule in
                            Button((record.moleculeIds.contains(molecule.id) ? "✓ " : "") + (molecule.label.isEmpty ? String(molecule.smilesExpanded.prefix(32)) : molecule.label)) {
                                var ids = Set(record.moleculeIds)
                                if ids.contains(molecule.id) { ids.remove(molecule.id) } else { ids.insert(molecule.id) }
                                Task {
                                    do { try await services.library.setExperimentMolecules(paperId: paperId, documentId: selectedDocumentId,
                                        experimentId: record.id, moleculeIds: Array(ids)); await reload() }
                                    catch { self.error = error.localizedDescription }
                                }
                            }
                        }
                    }.font(.system(size: 12))
                    Button("加入提问") {
                        readerStore.addAttachedContext(AttachedContext(type: "text_selection",
                            refBlockId: readerStore.paper?.blocks.contains(where: { $0.id == record.blockIds.first }) == true ? record.blockIds.first : nil,
                            snippet: "实验整理（\(record.reviewState.label)）：\(record.title)\n\(record.description)\n条件：\(record.conditions)\n结果：\(record.outcomes)"))
                    }.font(.system(size: 12))
                    Menu("核对状态") {
                        ForEach([ChemicalReviewState.unreviewed, .accepted, .rejected], id: \.self) { state in
                            Button(state.label) {
                                Task {
                                    do { try await services.library.setExperimentReview(paperId: paperId, documentId: selectedDocumentId,
                                        experimentId: record.id, state: state); await reload() }
                                    catch { self.error = error.localizedDescription }
                                }
                            }
                        }
                    }.font(.system(size: 12))
                    if let reaction = record.reaction { Text(reaction).font(.system(size: 12, design: .monospaced)) }
                }.padding(.top, 8)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.title).font(.system(size: 13, weight: .medium))
                    Text((record.kind == .computational ? "计算实验 · " : "化学实验 · ") + record.reviewState.label)
                        .font(.system(size: 11)).foregroundStyle(palette.gray500)
                }
            }.padding(12).liquidInset(cornerRadius: 14)
        }
    }

    private func openExperimentEvidence(_ id: String) {
        if readerStore.paper?.blocks.contains(where: { $0.id == id }) == true {
            readerStore.scrollToBlock(id, centered: true)
        } else if let source = documents.first(where: { $0.id == selectedDocumentId }),
                  let page = Int(id.split(separator: "-").last ?? ""),
                  let region = try? EvidenceRegion(pageIndex: page),
                  let url = services.library.layout.fileURL(forRelativePath: source.relativePath) {
            preview = ChemicalSourcePreview(url: url, name: source.originalFileName, region: region)
        }
    }

    private func checkRecommendation(force: Bool = false, showScope: Bool = true) async {
        guard let source = documents.first(where: { $0.id == selectedDocumentId }) else { return }
        checkingRecommendation = true
        error = ""
        defer { checkingRecommendation = false }
        do {
            recommendation = try await services.chemistry.recommend(paperId: paperId, source: source, force: force)
        } catch {
            self.error = error.localizedDescription
            recommendation = ChemistryRecommendation(documentId: source.id, documentRevision: source.revision,
                decision: .uncertain, reasons: ["模型建议暂不可用，可以检查原文后选择范围。"], blockIds: [],
                suggestedPages: [], model: "", createdAt: PaperLibrary.now())
        }
        showingConfirmation = showScope
    }

}

struct ChemicalSourcePreview: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
    let region: EvidenceRegion
}

struct ChemicalSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    let selection: ChemicalSourcePreview

    var body: some View {
        VStack(alignment: .leading, spacing: SheetSpec.spacing) {
            HStack {
                Text("\(selection.name) · P\(selection.region.pageIndex + 1)").font(SheetSpec.titleFont)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ChemicalSourcePDF(url: selection.url, region: selection.region)
        }
        .padding(SheetSpec.padding)
        .frame(minWidth: 460, idealWidth: 720, minHeight: 520)
    }
}

private struct ChemicalSourcePDF: NSViewRepresentable {
    let url: URL
    let region: EvidenceRegion

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayBox = .mediaBox
        view.document = PDFDocument(url: url)
        if let page = view.document?.page(at: region.pageIndex) {
            view.go(to: page)
            if let bounds = PDFEvidenceGeometry.rectangle(for: region,
                    mediaBox: page.bounds(for: .mediaBox), rotation: page.rotation) {
                let annotation = PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil)
                annotation.color = .clear
                annotation.interiorColor = NSColor.controlAccentColor.withAlphaComponent(0.25)
                page.addAnnotation(annotation)
            }
        }
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        DispatchQueue.main.async {
            if let page = nsView.document?.page(at: region.pageIndex), nsView.currentPage !== page { nsView.go(to: page) }
        }
    }
}
