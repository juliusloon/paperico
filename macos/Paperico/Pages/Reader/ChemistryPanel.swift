import SwiftUI
import UniformTypeIdentifiers
import PDFKit

struct ChemistryPanel: View {
    @Environment(\.palette) private var palette
    @Environment(ReaderStore.self) private var readerStore
    @Environment(AppServices.self) private var services
    @Environment(Router.self) private var router
    @Binding var tab: Router.Inspector
    let requested: Router.Destination
    let startWorkflow: Bool
    let focused: (String, String?, ReaderEvidence.Kind) -> Void
    let refresh: () -> Void
    let revealEvidence: () -> Void
    let showSource: (ChemicalSourcePreview) -> Void
    @State private var focusedExperiment: String?
    @State private var focusedMolecule: String?
    @State private var showWorkflow = false
    @State private var initialized = false
    @State private var query = ""
    @State private var loadID = UUID()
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

    private var paperId: String { readerStore.paper?.paper.id ?? "" }

    private var current: ChemistryRevision? { revisions.first { $0.documentId == selectedDocumentId } }
    private var molecules: [MoleculeOccurrence] { current?.molecules ?? [] }
    private var source: SourceDocument? { documents.first { $0.id == selectedDocumentId } }
    private var jobs: [ChemistryJob] {
        services.chemistry.jobs.values.filter { $0.paperId == paperId && $0.consent.scope.documentId == selectedDocumentId }
            .sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Menu {
                    ForEach(documents) { doc in
                        Button((doc.id == selectedDocumentId ? "✓ " : "") + doc.originalFileName) {
                            if selectedDocumentId != doc.id {
                                revealEvidence()
                                selectedDocumentId = doc.id
                                experiments = []; recommendation = nil
                                focusedExperiment = nil; focusedMolecule = nil; query = ""; error = ""
                            }
                        }
                    }
                    Divider()
                    Button("浏览分子结构") { showWorkflow = false; tab = .molecules }
                    Button("浏览实验记录") { showWorkflow = false; focusedExperiment = nil; tab = .experiments }
                    Divider()
                    Button("添加补充材料…") { importResult = false; importing = true }.disabled(busy)
                    Button("导入识别结果…") { importResult = true; importing = true }.disabled(busy || source == nil)
                } label: {
                    Label(source?.role == .main ? "论文正文" : source?.originalFileName ?? "源文件", systemImage: "doc.text")
                        .lineLimit(1)
                }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: source?.role == .main ? 92 : 130, alignment: .leading)
                    .padding(.horizontal, 10).frame(height: 28).liquidTool()
                    .help(source?.originalFileName ?? "源文件")
                Spacer()
                Button {
                    showWorkflow.toggle()
                } label: {
                    Label(showWorkflow ? "返回结果" : "识别与任务", systemImage: showWorkflow ? "chevron.left" : "sparkles")
                }.readerAction().fixedSize().disabled(checkingRecommendation)
            }.padding(.horizontal, 16).padding(.bottom, 10)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if busy || services.chemistry.experimentProgress.contains(paperId) {
                        ProgressView("整理中…").controlSize(.small)
                    }
                    if !error.isEmpty {
                        Text(error).font(.caption).foregroundStyle(palette.danger).textSelection(.enabled).padding(10)
                    }
                    if !showWorkflow, let pending = jobs.first(where: { !$0.state.terminal || $0.state == .submissionUnknown }) {
                        Button(pending.state.label + " · 查看任务") { showWorkflow = true }.controlSize(.small).readerAction()
                    }
                    if showWorkflow { workflowActions }
                    else if !initialized { ProgressView().controlSize(.small) }
                    else if tab == .molecules { structureResults }
                    else if tab == .experiments { experimentResults }
                }.padding(.horizontal, 16).padding(.vertical, 6).padding(.bottom, 12)
            }.id(showWorkflow ? "workflow" : "\(tab.rawValue)-\(focusedExperiment ?? "")-\(focusedMolecule ?? "")-\(selectedDocumentId)")
        }
        .onAppear { showWorkflow = startWorkflow }
        .onChange(of: query) { _, _ in reportFocus() }
        .onChange(of: showWorkflow) { _, _ in reportFocus() }
        .onChange(of: focusedExperiment) { _, _ in reportFocus() }
        .onChange(of: focusedMolecule) { _, _ in reportFocus() }
        .task(id: "\(paperId)-\(selectedDocumentId)-\(services.chemistry.changeVersion)") { await reload() }
        .onChange(of: tab) { _, value in
            if value == .molecules || value == .experiments { showWorkflow = false; query = ""; reportFocus() }
        }
        .sheet(isPresented: $showingConfirmation) {
            if let source = documents.first(where: { $0.id == selectedDocumentId }), let recommendation {
                ChemistryConfirmationSheet(source: source, recommendation: recommendation) { scope, payload, enrich in
                    try await services.chemistry.submit(paperId: paperId, scope: scope, payload: payload, enrich: enrich)
                }
            }
        }
        .sheet(isPresented: $showingCrop) {
            if let source = documents.first(where: { $0.id == selectedDocumentId }) {
                ChemistryCropSheet(source: source, initialPage: recommendation?.suggestedPages.first ?? 0) { scope, payload, enrich in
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
                        label: moleculeLabel, name: moleculeName); refresh(); await reload() }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: { Text("保存更正与原文证据关联，并保留历史版本；核对状态重置为未核对。") }
    }

    private var structureResults: some View {
        Group {
            if molecules.isEmpty {
                emptyContent("还没有分子结构", icon: "hexagon", action: "检查识别建议")
            } else if let revision = current {
                if molecules.count > 1 {
                    ResearchSearch(text: $query, prompt: "代号、名称、分子式或 SMILES", glass: true)
                }
                let matches = matchingMolecules
                if matches.isEmpty { Text("未找到匹配的分子").foregroundStyle(.secondary) }
                else {
                    let molecule = matches.first { $0.id == focusedMolecule } ?? matches[0]
                    if matches.count > 1 {
                        Picker("选择分子", selection: Binding(get: { molecule.id }, set: { focusedMolecule = $0 })) {
                            ForEach(matches) { item in
                                Text(moleculeTitle(item)).tag(item.id)
                            }
                        }
                    }
                    moleculeCard(molecule, revision: revision)
                }
            }
        }
    }

    private func moleculeTitle(_ molecule: MoleculeOccurrence) -> String {
        if !molecule.label.isEmpty { return molecule.label }
        if let name = molecule.name?.value, !name.isEmpty { return name }
        return molecule.smilesExpanded.isEmpty ? "未标注代号" : String(molecule.smilesExpanded.prefix(35))
    }

    private func emptyContent(_ title: String, icon: String, action: String) -> some View {
        VStack(spacing: 13) {
            Image(systemName: icon).font(.system(size: 32)).foregroundStyle(palette.accent)
            Text(title).font(.headline)
            if let recommendation, tab == .molecules {
                Text(recommendation.reasons.first ?? "").foregroundStyle(.secondary).lineLimit(4)
            }
            Button(action) { showWorkflow = true }.readerAction(prominent: true)
            Text("上传前会请你确认文件和识别范围。").font(.caption).foregroundStyle(.secondary)
        }.multilineTextAlignment(.center).padding(.vertical, 36).frame(maxWidth: .infinity)
    }

    private func moleculeCard(_ molecule: MoleculeOccurrence, revision: ChemistryRevision) -> some View {
        let linked = experiments.filter { $0.moleculeIds.contains(molecule.id) }
        let region = revision.evidence.first { $0.id == molecule.evidenceId }?.region
        let url = source.flatMap { services.library.layout.fileURL(forRelativePath: $0.relativePath) }
        let open = {
            if let region, let url, let source {
                showSource(ChemicalSourcePreview(url: url, name: source.originalFileName, region: region))
            }
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(moleculeTitle(molecule)).font(.title2.bold()).lineLimit(2)
                    if let name = molecule.name, name.value != moleculeTitle(molecule) {
                        Text(name.value).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                Button {
                    editingMoleculeId = molecule.id; moleculeLabel = molecule.label
                    moleculeName = molecule.name?.value ?? ""; editingIdentity = true
                } label: { Image(systemName: "pencil") }.controlSize(.small).readerAction().help("校正代号与名称")
                Spacer()
                reviewMenu(molecule.reviewState) { state in
                    try await services.library.setMoleculeReview(paperId: paperId, occurrenceId: molecule.id, state: state)
                }
            }
            if let svg = molecule.computedStructure?.svg, let image = NSImage(data: Data(svg.utf8)) {
                Image(nsImage: image).resizable().scaledToFit().padding(2)
                    .frame(maxWidth: .infinity).frame(height: 132)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .padding(4).liquidInset(cornerRadius: 16)
                    .accessibilityLabel("本地绘制的分子结构")
                    .contentShape(Rectangle()).onTapGesture(perform: open)
                    .help(region == nil ? "本地绘制的分子结构" : "对照原图")
            }
            if let formula = molecule.computedStructure?.formula {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: formula)
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .textSelection(.enabled)
                    Spacer()
                    Text("RDKit 本地计算").font(.caption).foregroundStyle(.secondary)
                }
            } else if let reason = molecule.computedStructure?.reason { Text(reason).foregroundStyle(.secondary) }
            FlowChips(spacing: 8) {
                if let region, url != nil {
                    Button("原图 P\(region.pageIndex + 1)", systemImage: "scope", action: open)
                        .readerAction(prominent: true)
                }
                Button("加入提问", systemImage: "text.bubble") {
                    readerStore.addAttachedContext(AttachedContext(type: "text_selection", snippet:
                        "识别结构（\(molecule.reviewState.label)） \(molecule.label) \(molecule.name?.value ?? "")，SMILES=\(molecule.smilesExpanded)，本地计算分子式=\(molecule.computedStructure?.formula ?? "未知")。请结合原图核对。"))
                }.readerAction()
            }
            DisclosureGroup("SMILES 与计算来源") {
                VStack(alignment: .leading, spacing: 7) {
                    Text(molecule.smilesExpanded.isEmpty ? "未获得展开结构" : molecule.smilesExpanded)
                        .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    Text("RDKit \(molecule.computedStructure?.version ?? "不可用")").font(.caption)
                    Button("复制 SMILES") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(molecule.smilesExpanded, forType: .string)
                    }.controlSize(.small).readerAction().disabled(molecule.smilesExpanded.isEmpty)
                }.padding(.vertical, 8)
            }.font(.subheadline).padding(11).liquidInset(cornerRadius: 14)
            HStack {
                Text("关联实验 · \(linked.count)").font(.headline)
                Spacer()
                Button("全部 \(experiments.count)") { focusedExperiment = nil; tab = .experiments }.controlSize(.small).readerAction()
            }
            if linked.isEmpty { Text("在实验详情中调整分子关联。").foregroundStyle(.secondary) }
            ForEach(linked) { record in
                experimentLink(record)
            }
            Button("查看关联文献", systemImage: "point.3.connected.trianglepath.dotted") { router.explore(paperId) }
                .controlSize(.small).readerAction()
        }
    }

    private func reviewMenu(_ state: ChemicalReviewState, save: @escaping (ChemicalReviewState) async throws -> Void) -> some View {
        Menu {
            ForEach([ChemicalReviewState.unreviewed, .accepted, .rejected], id: \.self) { choice in
                Button(choice.label) {
                    Task {
                        do { try await save(choice); refresh(); await reload() }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
        } label: { ChemicalReviewBadge(state: state) }.menuStyle(.borderlessButton).fixedSize().help("更改核对状态")
    }

    private var matchingMolecules: [MoleculeOccurrence] {
        molecules.filter { query.isEmpty || ReadingIndex.fields($0).localizedStandardContains(query) }
    }

    private func reportFocus() {
        if showWorkflow { focused(selectedDocumentId, nil, .molecule); return }
        if tab == .experiments { focused(selectedDocumentId, focusedExperiment, .experiment) }
        else {
            let matches = matchingMolecules
            focused(selectedDocumentId, matches.first { $0.id == focusedMolecule }?.id ?? matches.first?.id, .molecule)
        }
    }

    private func reload() async {
        let id = paperId
        let token = UUID()
        loadID = token
        guard !id.isEmpty else { return }
        do {
            let sources = try await services.library.sourceDocuments(paperId: id)
            let values = try await services.library.chemistryRevisions(paperId: id)
            let target = initialized ? selectedDocumentId : requested.document ?? ""
            let selected = sources.first { $0.id == target } ?? sources.first
            let doc = selected?.id ?? ""
            let advice = try await services.library.chemistryRecommendation(paperId: id, documentId: doc)
            let analysis = try await services.library.experimentAnalysis(paperId: id, documentId: doc)
            guard paperId == id, token == loadID, !Task.isCancelled else { return }
            documents = sources
            revisions = values.filter { $0.documentId == doc && $0.documentRevision == selected?.revision }
            recommendation = advice?.documentRevision == selected?.revision ? advice : nil
            experiments = analysis?.documentRevision == selected?.revision ? analysis?.experiments ?? [] : []
            if !initialized {
                if requested.tab == .experiments { focusedExperiment = requested.item }
                if requested.tab == .molecules { focusedMolecule = requested.item }
            }
            initialized = true
            selectedDocumentId = doc
            reportFocus()
        } catch { if token == loadID { self.error = error.localizedDescription; initialized = true } }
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
            if paperId == id { refresh(); await reload() }
        } catch { self.error = error.localizedDescription }
    }

    private func importMolecules(_ data: Data, source: SourceDocument, paperId: String) async throws {
        try await ChemistryResultImporter.save(data, source: source, paperId: paperId,
            jobId: "import-" + UUID().uuidString.lowercased(), library: services.library)
    }

    private var workflowActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let recommendation {
                if !recommendation.suggestedPages.isEmpty {
                    Text("建议检查 P" + recommendation.suggestedPages.map { String($0 + 1) }.joined(separator: "、P"))
                        .font(.headline).foregroundStyle(palette.accent)
                }
                Label(recommendation.decision == .recommend ? "建议识别分子结构" : recommendation.decision == .uncertain ? "结构识别需检查" : "暂不建议化学识别",
                      systemImage: "sparkles").font(.system(size: 13, weight: .medium))
                DisclosureGroup("查看判断依据") {
                    ForEach(recommendation.reasons, id: \.self) { Text($0).font(.system(size: 12)).foregroundStyle(palette.gray600) }
                }
                Text("基于文字与图注的建议，图像内容请核对预览。图注与图像可能分处相邻页。")
                    .font(.system(size: 11)).foregroundStyle(palette.gray500)
                Button("重新判断") { Task { await checkRecommendation(force: true, showScope: false) } }
                    .controlSize(.small).readerAction().disabled(checkingRecommendation)
            }
            ToolbarButton(title: recommendation == nil ? "检查建议与范围" : "选择范围并确认", icon: "sparkles", kind: .primary,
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
            if !jobs.isEmpty { Divider(); Text("识别记录").font(.headline) }
            ForEach(jobs) { job in
                VStack(alignment: .leading, spacing: 6) {
                    Text(job.state.label).font(.system(size: 12, weight: .medium))
                    if let taskId = job.taskId {
                        DisclosureGroup("任务编号") {
                            Text(taskId).font(.system(size: 10, design: .monospaced)).foregroundStyle(palette.gray500).textSelection(.enabled)
                        }.font(.caption)
                    }
                    Text(job.consent.scope.taskType == .molecule ? "已确认 1 张分子图片" : "已确认 \(job.consent.scope.originalPages.count) 页")
                        .font(.system(size: 11)).foregroundStyle(palette.gray500)
                    if let error = job.error { Text(error).font(.system(size: 11)).foregroundStyle(palette.danger) }
                    if job.state == .stopped || (job.state == .failed && job.canResume) {
                        Button("继续已有任务") { services.chemistry.resume(job) }.controlSize(.small).readerAction()
                    } else if !job.state.terminal {
                        Button("停止本地等待") { services.chemistry.stop(job.id) }.controlSize(.small).readerAction()
                    }
                }.padding(10).liquidInset(cornerRadius: 12)
            }
        }
    }

    @ViewBuilder private var experimentResults: some View {
        if let record = experiments.first(where: { $0.id == focusedExperiment }) {
            HStack {
                Button("全部实验", systemImage: "chevron.backward") { focusedExperiment = nil }.controlSize(.small).readerAction()
                Spacer()
                reviewMenu(record.reviewState) { state in
                    try await services.library.setExperimentReview(paperId: paperId, documentId: selectedDocumentId,
                        experimentId: record.id, state: state)
                }
            }
            Text(record.title).font(.system(size: 17, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Text(record.description).lineSpacing(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let reaction = record.reaction { Text(reaction).font(.system(.body, design: .monospaced)).textSelection(.enabled) }
            FlowChips {
                ForEach(Array(record.blockIds.enumerated()), id: \.offset) { offset, id in
                    let page = readerStore.paper?.blocks.first { $0.id == id }?.pageIdx
                    Button("证据 \(offset + 1)" + (page.map { " · P\($0 + 1)" } ?? "")) { openExperimentEvidence(id) }
                        .controlSize(.small).readerAction()
                }
            }
            Button("加入提问", systemImage: "text.bubble") {
                readerStore.addAttachedContext(AttachedContext(type: "text_selection",
                    refBlockId: readerStore.paper?.blocks.contains(where: { $0.id == record.blockIds.first }) == true ? record.blockIds.first : nil,
                    snippet: "实验整理（\(record.reviewState.label)）\(record.title)\n\(record.description)\n条件 \(record.conditions)\n结果 \(record.outcomes)"))
            }.readerAction(prominent: true)
            HStack {
                Text("关联分子").font(.headline)
                Spacer()
                Menu("调整关联") {
                    ForEach(molecules) { molecule in
                        Button((record.moleculeIds.contains(molecule.id) ? "✓ " : "") + moleculeTitle(molecule)) {
                            var ids = Set(record.moleculeIds)
                            if ids.contains(molecule.id) { ids.remove(molecule.id) } else { ids.insert(molecule.id) }
                            let document = selectedDocumentId
                            Task {
                                do { try await services.library.setExperimentMolecules(paperId: paperId, documentId: document,
                                    experimentId: record.id, moleculeIds: ids.sorted()); await reload() }
                                catch { self.error = error.localizedDescription }
                            }
                        }
                    }
                }.menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 10).frame(height: 26)
                    .liquidTool().disabled(molecules.isEmpty)
            }
            ForEach(molecules.filter { record.moleculeIds.contains($0.id) }) { item in
                Button(moleculeTitle(item) + "  ·  " + (item.name?.value ?? item.computedStructure?.formula ?? item.reviewState.label),
                       systemImage: "hexagon") { focusedMolecule = item.id; tab = .molecules }.controlSize(.small).readerAction()
            }
            ExperimentFields(record: record)
        } else if experiments.isEmpty {
            emptyContent("还没有实验记录", icon: "flask", action: "查看整理选项")
        } else {
            ResearchSearch(text: $query, prompt: "搜索实验、条件、结果", glass: true)
            let matches = experiments.filter { query.isEmpty || ReadingIndex.fields($0).localizedStandardContains(query) }
            Text("\(matches.count) 条实验").font(.headline)
            ForEach(matches) { record in experimentLink(record) }
        }
    }

    private func experimentLink(_ record: PaperExperiment) -> some View {
        Button {
            focusedExperiment = record.id; tab = .experiments
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(record.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                Text((record.kind == .computational ? "计算实验" : "化学实验") + "  ·  " + record.reviewState.label)
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(12).contentShape(Rectangle())
            .background { GlassSurface(shape: RoundedRectangle(cornerRadius: 15), interactive: true) }
        }.buttonStyle(.plain)
    }

    private func openExperimentEvidence(_ id: String) {
        if readerStore.paper?.blocks.contains(where: { $0.id == id }) == true {
            readerStore.scrollToBlock(id, centered: true)
            revealEvidence()
        } else if let source = documents.first(where: { $0.id == selectedDocumentId }),
                  let page = Int(id.split(separator: "-").last ?? ""),
                  let region = try? EvidenceRegion(pageIndex: page),
                  let url = services.library.layout.fileURL(forRelativePath: source.relativePath) {
            showSource(ChemicalSourcePreview(url: url, name: source.originalFileName, region: region))
        }
    }

    private func checkRecommendation(force: Bool = false, showScope: Bool = true) async {
        guard let source = documents.first(where: { $0.id == selectedDocumentId }) else { return }
        checkingRecommendation = true
        error = ""
        defer { checkingRecommendation = false }
        do {
            let result = try await services.chemistry.recommend(paperId: paperId, source: source, force: force)
            guard source.id == selectedDocumentId else { return }
            recommendation = result
        } catch {
            guard source.id == selectedDocumentId else { return }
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

struct SourceComparison: View {
    let selection: ChemicalSourcePreview
    let close: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button("返回阅读", systemImage: "chevron.backward", action: close)
                    .keyboardShortcut("[")
                Text(selection.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                Text("P\(selection.region.pageIndex + 1)").monospacedDigit()
            }.padding(.horizontal, 16).frame(height: 40).liquidTool(cornerRadius: 20)
                .padding(.leading, 80).padding(.trailing, 12)
            ChemicalSourcePDF(url: selection.url, region: selection.region)
        }.padding(.top, 13).background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct ChemicalSourcePDF: NSViewRepresentable {
    let url: URL
    let region: EvidenceRegion

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePage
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

struct ExperimentFields: View {
    let record: PaperExperiment
    var body: some View {
        fields("实验结果", record.outcomes)
        fields("实验条件", record.conditions)
    }
    @ViewBuilder private func fields(_ name: String, _ values: [String: String]) -> some View {
        if !values.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                Text(name).font(.headline)
                ForEach(values.keys.sorted(), id: \.self) { key in
                    Divider()
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(key).foregroundStyle(.secondary).frame(maxWidth: 122, alignment: .leading)
                        Text(values[key] ?? "").monospacedDigit().fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    }.font(.system(size: 12)).textSelection(.enabled)
                }
            }.padding(12).liquidInset(cornerRadius: 15)
        }
    }
}
