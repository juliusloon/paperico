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
    @State private var focusedReaction: String?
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
    @State private var reactions: [ChemicalReaction] = []
    @State private var editingIdentity = false
    @State private var editingMoleculeId = ""
    @State private var moleculeLabel = ""
    @State private var moleculeName = ""
    @State private var structureViewMode: StructureViewMode = .original
    @State private var crossPaperMatches: [CrossPaperMatch] = []
    @State private var loadingCrossMatches = false
    @State private var showingMoleculeGrid = false
    @State private var showingFragmentSplit = false
    @State private var fragmentSplitResult: SplitFragmentsResult?
    @State private var loadingFragments = false
    @State private var splittingFragment = false
    @State private var mmpExpanded = false
    @State private var selectedMmpPartnerId: String?
    @State private var mmpDiffResult: MCSDiffResult?
    @State private var loadingMmpDiff = false
    @State private var queryingPubChem = false
    @State private var pubchemSourceNote = ""
    @State private var showReactionSvg = false
    @State private var reactionSvgById: [String: String] = [:]
    @State private var failedReactionSvgIds: Set<String> = []
    @State private var structureService: ChemicalStructureService?

    private enum StructureViewMode: String, Hashable { case original, rdkit }

    private struct CrossPaperMatch: Identifiable {
        let id: String
        let paper: PaperListItem
        let documentId: String
        let moleculeId: String
        let relationText: String
        let score: Double
    }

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
                                reactions = []; recommendation = nil; crossPaperMatches = []
                                focusedReaction = nil; focusedMolecule = nil; query = ""; error = ""
                            }
                        }
                    }
                    Divider()
                    Button("浏览分子档案") { showWorkflow = false; tab = .molecules }
                    Button("浏览反应记录") { showWorkflow = false; focusedReaction = nil; tab = .reactions }
                    Divider()
                    Button("添加补充材料…") { importResult = false; importing = true }.disabled(busy)
                    Button("导入识别结果…") { importResult = true; importing = true }.disabled(busy || source == nil)
                    Divider()
                    Menu("导出化学数据") {
                        Button("导出分子 (.sdf)") { Task { await exportMolecules(.sdf) } }
                            .disabled(molecules.isEmpty)
                        Button("导出分子 (.smi)") { Task { await exportMolecules(.smi) } }
                            .disabled(molecules.isEmpty)
                        Button("导出分子 (.csv)") { Task { await exportMolecules(.csv) } }
                            .disabled(molecules.isEmpty)
                        Divider()
                        Button("导出反应 (.csv)") { Task { await exportReactions(.csv) } }
                            .disabled(reactions.isEmpty)
                        Button("导出反应 (.json)") { Task { await exportReactions(.reactionJSON) } }
                            .disabled(reactions.isEmpty)
                    }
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
                    Label(showWorkflow ? "返回结果" : "识别与任务", systemImage: showWorkflow ? "chevron.backward" : "sparkles")
                }.readerAction().fixedSize().disabled(checkingRecommendation)
            }.padding(.horizontal, 16).padding(.bottom, 10)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if busy || services.chemistry.synthesisProgress.contains(paperId) {
                        ProgressView("整理中…").controlSize(.small)
                    }
                    let activeError = !error.isEmpty ? error : (services.chemistry.synthesisErrors[paperId] ?? "")
                    if !activeError.isEmpty {
                        Text(activeError).font(.caption).foregroundStyle(palette.danger).textSelection(.enabled).padding(10)
                    }
                    if !showWorkflow, let pending = jobs.first(where: { !$0.state.terminal || $0.state == .submissionUnknown }) {
                        Button(pending.state.label + " · 查看任务") { showWorkflow = true }.controlSize(.small).readerAction()
                    }
                    if showWorkflow { workflowActions }
                    else if !initialized { ProgressView().controlSize(.small) }
                    else if tab == .molecules { structureResults }
                    else if tab == .reactions { reactionResults }
                }.padding(.horizontal, 16).padding(.vertical, 6).padding(.bottom, 12)
            }.id(showWorkflow ? "workflow" : "\(tab.rawValue)-\(focusedReaction ?? "")-\(focusedMolecule ?? "")-\(selectedDocumentId)")
        }
        .onAppear { showWorkflow = startWorkflow }
        .onChange(of: query) { _, _ in reportFocus() }
        .onChange(of: showWorkflow) { _, _ in reportFocus() }
        .onChange(of: focusedReaction) { _, _ in reportFocus() }
        .onChange(of: focusedMolecule) { _, _ in
            mmpExpanded = false
            selectedMmpPartnerId = nil
            mmpDiffResult = nil
            pubchemSourceNote = ""
            fragmentSplitResult = nil
            reportFocus()
        }
        .task(id: "\(paperId)-\(selectedDocumentId)-\(services.chemistry.changeVersion)") { await reload() }
        .task(id: "\(paperId)-\(tab.rawValue)-\(activeMolecule?.id ?? "")-\(selectedDocumentId)-\(services.chemistry.changeVersion)") {
            await loadCrossPaperMatches(for: activeMolecule)
        }
        .onChange(of: tab) { _, value in
            if value == .molecules || value == .reactions { showWorkflow = false; query = ""; reportFocus() }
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
                ChemistryCropSheet(
                    source: source,
                    initialPage: recommendation?.suggestedPages.first ?? 0,
                    onSubmit: { scope, payload, enrich in
                        try await services.chemistry.submit(paperId: paperId, scope: scope, payload: payload, enrich: enrich)
                    },
                    onSubmitBatch: { items, enrich, useVLMFallback in
                        for (scope, payload) in items {
                            try await services.chemistry.submit(
                                paperId: paperId, scope: scope, payload: payload,
                                enrich: enrich, useVLMFallback: useVLMFallback
                            )
                        }
                    }
                )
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

    private var activeMolecule: MoleculeOccurrence? {
        let matches = matchingMolecules
        return matches.first { $0.id == focusedMolecule } ?? matches.first
    }

    private var structureResults: some View {
        Group {
            if molecules.isEmpty {
                emptyContent("还没有分子结构", icon: "hexagon", action: "检查识别建议")
            } else if let revision = current {
                if molecules.count > 1 {
                    ResearchSearch(text: $query, prompt: "代号、名称、分子式或 SMILES", glass: false, height: ControlSpec.compactHeight)
                }
                let matches = matchingMolecules
                if matches.isEmpty { Text("未找到匹配的分子").foregroundStyle(.secondary) }
                else if let molecule = activeMolecule {
                    if matches.count > 1 {
                        let activeIndex = matches.firstIndex(where: { $0.id == molecule.id }) ?? 0
                        Button {
                            showingMoleculeGrid.toggle()
                        } label: {
                            HStack(spacing: 8) {
                                Text("分子 \(activeIndex + 1)/\(matches.count)")
                                    .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                                    .foregroundStyle(palette.accent)
                                Text(moleculeTitle(molecule))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(palette.gray800)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(palette.gray500)
                            }
                            .padding(.horizontal, 11).padding(.vertical, 8)
                            .contentShape(Rectangle())
                            .liquidInset(cornerRadius: CornerRadius.inset)
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showingMoleculeGrid, arrowEdge: .bottom) {
                            moleculeGridPopover(matches: matches, activeId: molecule.id)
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
        let linked = reactions.filter { $0.participants.contains { $0.moleculeId == molecule.id } }
        let evidenceRecord = revision.evidence.first { $0.id == molecule.evidenceId }
        let region = evidenceRecord?.region
        let url = source.flatMap { services.library.layout.fileURL(forRelativePath: $0.relativePath) }
        let open = {
            if let region, let url, let source {
                showSource(ChemicalSourcePreview(url: url, name: source.originalFileName, region: region))
            }
        }
        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(moleculeTitle(molecule)).font(.title2.bold()).lineLimit(2)
                        Button {
                            editingMoleculeId = molecule.id; moleculeLabel = molecule.label
                            moleculeName = molecule.name?.value ?? ""; editingIdentity = true
                        } label: { Image(systemName: "pencil") }.controlSize(.small).readerAction().help("校正代号与名称")
                    }
                    if let role = molecule.role, !role.isEmpty {
                        Text(role)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.accent)
                            .lineLimit(1)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(palette.accentSoft, in: Capsule(style: .continuous))
                    }
                    if let name = molecule.name, !name.value.isEmpty, name.value != moleculeTitle(molecule) {
                        Text(name.value).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if molecule.isMultiCoreMixture == true || molecule.hasPlaceholderAtom == true || molecule.computedStructure?.hasPlaceholderAtom == true {
                        FlowChips(spacing: 6) {
                            if molecule.isMultiCoreMixture == true {
                                amberWarningCapsule("疑似多片段混合")
                            }
                            if molecule.hasPlaceholderAtom == true || molecule.computedStructure?.hasPlaceholderAtom == true {
                                amberWarningCapsule("含未展开基团")
                            }
                        }
                    }
                }
                Spacer()
                reviewMenu(molecule.reviewState) { state in
                    try await services.library.setMoleculeReview(paperId: paperId, occurrenceId: molecule.id, state: state)
                }
            }

            structurePlate(for: molecule, hasRegion: region != nil, open: open)
            physicochemicalStrip(for: molecule)

            FlowChips(spacing: 8) {
                if let region, url != nil {
                    Button("原图 P\(region.pageIndex + 1)", systemImage: "scope", action: open)
                        .readerAction(prominent: true)
                }
                Button("加入提问", systemImage: "text.bubble") {
                    readerStore.addAttachedContext(AttachedContext(
                        type: "text_selection",
                        refBlockId: evidenceRecord?.blockId,
                        snippet: moleculeQuestionSnippet(molecule)
                    ))
                }.readerAction()
                if molecule.reviewState == .conflict,
                   (molecule.fragmentCount ?? molecule.computedStructure?.fragmentCount ?? 0) > 1 {
                    Button("拆分多片段", systemImage: "scissors") {
                        showingFragmentSplit = true
                        Task { await loadFragmentSplit(for: molecule) }
                    }
                    .controlSize(.small).readerAction()
                    .popover(isPresented: $showingFragmentSplit, arrowEdge: .bottom) {
                        fragmentSplitPopover(for: molecule)
                    }
                }
            }

            handlingSection(for: molecule)
            linkedReactionsSection(linked, moleculeId: molecule.id)
            mmpComparisonSection(for: molecule)
            crossPaperSection
            smilesDetailsSection(for: molecule)
        }
    }

    @ViewBuilder
    private func structurePlate(for molecule: MoleculeOccurrence, hasRegion: Bool, open: @escaping () -> Void) -> some View {
        let originalImage = molecule.svg.flatMap { $0.isEmpty ? nil : NSImage(data: Data($0.utf8)) }
        let rdkitImage = molecule.computedStructure?.svg.flatMap { $0.isEmpty ? nil : NSImage(data: Data($0.utf8)) }
        let hasBoth = originalImage != nil && rdkitImage != nil
        let activeImage = structureViewMode == .original ? (originalImage ?? rdkitImage) : (rdkitImage ?? originalImage)
        if let activeImage {
            VStack(alignment: .trailing, spacing: 6) {
                if hasBoth {
                    Picker("结构视图", selection: $structureViewMode) {
                        Text("原图布局").tag(StructureViewMode.original)
                        Text("RDKit").tag(StructureViewMode.rdkit)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 160)
                }
                let plate = RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous)
                Image(nsImage: activeImage).resizable().scaledToFit().padding(6)
                    .frame(maxWidth: .infinity).frame(height: 138)
                    .background(plate.fill(Color.white.opacity(palette.dark ? 0.94 : 1)))
                    .overlay(plate.strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
                    .clipShape(plate)
                    .accessibilityLabel(structureViewMode == .original && originalImage != nil ? "MinerU.Chem 原图布局结构" : "RDKit 本地绘制结构")
                    .contentShape(plate).onTapGesture(perform: open)
                    .help(hasRegion ? "点击对照原图" : "分子结构视图")
            }
        }
    }

    @ViewBuilder
    private func physicochemicalStrip(for molecule: MoleculeOccurrence) -> some View {
        if let cs = molecule.computedStructure, cs.computable {
            let chips = visibleMetricChips(for: cs)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    if let formula = cs.formula {
                        Text(verbatim: formula)
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Text("RDKit 本地计算").font(.caption).foregroundStyle(.secondary)
                }
                FlowChips(spacing: 6) {
                    ForEach(Array(chips.prefix(6).enumerated()), id: \.offset) { _, pair in
                        metricChip(pair.0, pair.1)
                    }
                    compactStatusBadge(for: cs)
                }
            }
        } else {
            Text("含未展开 R 基团 / 缩写（保留 MinerU.Chem 原图结构）")
                .font(.caption)
                .foregroundStyle(palette.gray500)
        }
    }

    private func visibleMetricChips(for cs: ChemicalStructure) -> [(String, String)] {
        var chips: [(String, String)] = []
        if let mw = cs.molecularWeight { chips.append(("MW", String(format: "%.1f", mw))) }
        if let clogP = cs.clogP { chips.append(("cLogP", String(format: "%.2f", clogP))) }
        if let tpsa = cs.tpsa { chips.append(("TPSA", String(format: "%.1f", tpsa))) }
        if cs.hbd != nil || cs.hba != nil {
            chips.append(("HBD/HBA", "\(cs.hbd ?? 0)/\(cs.hba ?? 0)"))
        }
        if let fsp3 = cs.fsp3 { chips.append(("Fsp3", String(format: "%.2f", fsp3))) }
        if let qed = cs.qed {
            chips.append(("QED", String(format: "%.2f", qed)))
        } else if cs.aromaticRings != nil || cs.ringCount != nil {
            chips.append(("Arom/Rings", "\(cs.aromaticRings ?? 0)/\(cs.ringCount ?? 0)"))
        }
        return Array(chips.prefix(6))
    }

    @ViewBuilder
    private func compactStatusBadge(for cs: ChemicalStructure) -> some View {
        if let alerts = cs.structuralAlerts, !alerts.isEmpty {
            amberWarningCapsule("结构警示 ×\(alerts.count)")
                .help(alerts.joined(separator: "、"))
        } else if let stereo = cs.unspecifiedStereoCenters, stereo > 0 {
            amberWarningCapsule("未指定手性 ×\(stereo)")
                .help("存在 \(stereo) 个未确定构型的手性中心")
        } else if let mw = cs.molecularWeight, let clogP = cs.clogP {
            let hbdVal = cs.lipinskiHBD ?? cs.hbd ?? 0
            let hbaVal = cs.lipinskiHBA ?? cs.hba ?? 0
            let violations = (mw > 500 ? 1 : 0) + (clogP > 5 ? 1 : 0) + (hbdVal > 5 ? 1 : 0) + (hbaVal > 10 ? 1 : 0)
            if violations == 0 {
                Text("Ro5 ✓")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.success)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(palette.success.opacity(palette.dark ? 0.16 : 0.10), in: Capsule(style: .continuous))
                    .overlay(Capsule(style: .continuous).strokeBorder(palette.success.opacity(0.24), lineWidth: 0.5))
            } else {
                amberWarningCapsule("Ro5 ×\(violations)")
                    .help("违反 \(violations) 项 Lipinski 类药五规则")
            }
        }
    }

    private func metricChip(_ name: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(name).foregroundStyle(palette.gray500)
            Text(value).fontWeight(.medium).monospacedDigit().foregroundStyle(palette.gray800)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule(style: .continuous).fill(palette.insetSurface))
        .overlay(Capsule(style: .continuous).strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
    }

    private func amberWarningCapsule(_ title: String) -> some View {
        Label(title, systemImage: "exclamationmark.triangle")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(palette.amber)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(palette.amber.opacity(palette.dark ? 0.16 : 0.10), in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(palette.amber.opacity(0.24), lineWidth: 0.5)
            }
    }

    @ViewBuilder
    private func handlingSection(for molecule: MoleculeOccurrence) -> some View {
        if let handling = molecule.experimentalHandling?.value, !handling.isEmpty {
            let blockIds = molecule.handlingBlockIds ?? []
            VStack(alignment: .leading, spacing: 8) {
                Text("对应实验处理").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.gray700)
                Text(handling)
                    .font(.system(size: 12))
                    .lineSpacing(3)
                    .foregroundStyle(palette.gray800)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if !blockIds.isEmpty {
                    FlowChips(spacing: 6) {
                        ForEach(Array(blockIds.enumerated()), id: \.offset) { offset, blockId in
                            Button(evidenceLabel(for: blockId, index: offset)) {
                                openEvidenceBlock(blockId)
                            }
                            .controlSize(.small).readerAction()
                        }
                    }
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidInset(cornerRadius: CornerRadius.inset)
        }
    }

    @ViewBuilder
    private func linkedReactionsSection(_ linked: [ChemicalReaction], moleculeId: String) -> some View {
        HStack {
            Text("参与反应 · \(linked.count)").font(.headline)
            Spacer()
            Button("全部 \(reactions.count)") { focusedReaction = nil; tab = .reactions }
                .controlSize(.small).readerAction()
        }
        if linked.isEmpty {
            Text("在反应详情中可调整参与分子关联。").font(.caption).foregroundStyle(.secondary)
        } else {
            ForEach(linked) { reaction in
                let roles = Array(Set(reaction.participants.filter { $0.moleculeId == moleculeId }.map(\.role.label))).sorted()
                Button {
                    focusedReaction = reaction.id
                    tab = .reactions
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 6) {
                            Text(reaction.title)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        FlowChips(spacing: 6) {
                            ForEach(roles, id: \.self) { roleLabel in
                                Text(roleLabel)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(palette.accentSoft, in: Capsule(style: .continuous))
                            }
                            if let yield = reaction.yieldText, !yield.isEmpty {
                                Text("产率 \(yield)")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(palette.success)
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(palette.success.opacity(0.12), in: Capsule(style: .continuous))
                            }
                        }
                    }
                    .padding(10).contentShape(Rectangle())
                    .background(RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous).fill(palette.insetSurface))
                    .overlay(RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous).strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
                }.buttonStyle(.plain)
            }
        }
    }

    private var crossPaperSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("跨文献关联分子").font(.headline)
                Spacer()
                Button("关系图谱", systemImage: "point.3.connected.trianglepath.dotted") {
                    router.explore(paperId)
                }.controlSize(.small).readerAction()
            }
            if loadingCrossMatches {
                ProgressView().controlSize(.small)
            } else if crossPaperMatches.isEmpty {
                Text("暂未在其他文献中检测到同构或高相似分子（Tanimoto ≥ 0.65）。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(crossPaperMatches) { match in
                    Button {
                        router.openPaper(match.paper.id, in: .molecules, document: match.documentId, item: match.moleculeId)
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(match.paper.displayTitle)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Text(match.relationText)
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.accent)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(10).contentShape(Rectangle())
                        .background(RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous).fill(palette.insetSurface))
                        .overlay(RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous).strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    private func smilesDetailsSection(for molecule: MoleculeOccurrence) -> some View {
        DisclosureGroup("SMILES 与计算详情") {
            VStack(alignment: .leading, spacing: 8) {
                if !molecule.smilesUnexpanded.isEmpty && molecule.smilesUnexpanded != molecule.smilesExpanded {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("未展开 SMILES（保留缩写/R基）").font(.caption).foregroundStyle(.secondary)
                        Text(molecule.smilesUnexpanded)
                            .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        Button("复制未展开 SMILES") {
                            copyToPasteboard(molecule.smilesUnexpanded)
                        }.controlSize(.small).readerAction()
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("展开 SMILES").font(.caption).foregroundStyle(.secondary)
                    Text(molecule.smilesExpanded.isEmpty ? "未获得展开结构" : molecule.smilesExpanded)
                        .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    Button("复制展开 SMILES") {
                        copyToPasteboard(molecule.smilesExpanded)
                    }.controlSize(.small).readerAction().disabled(molecule.smilesExpanded.isEmpty)
                }
                if let canonical = molecule.computedStructure?.canonicalSmiles,
                   !canonical.isEmpty, canonical != molecule.smilesExpanded {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Canonical SMILES").font(.caption).foregroundStyle(.secondary)
                        Text(canonical)
                            .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        Button("复制 Canonical SMILES") {
                            copyToPasteboard(canonical)
                        }.controlSize(.small).readerAction()
                    }
                }
                if let cs = molecule.computedStructure, cs.computable {
                    FlowChips(spacing: 6) {
                        if let exactMass = cs.exactMass { metricChip("ExactMass", String(format: "%.4f", exactMass)) }
                        if let rot = cs.rotatableBonds { metricChip("RotBonds", "\(rot)") }
                        if let heavy = cs.heavyAtomCount { metricChip("HeavyAtoms", "\(heavy)") }
                        if let hetero = cs.heteroatoms { metricChip("Heteroatoms", "\(hetero)") }
                        if let amides = cs.amideBonds { metricChip("AmideBonds", "\(amides)") }
                        if cs.aromaticRings != nil || cs.ringCount != nil {
                            metricChip("Arom/Rings", "\(cs.aromaticRings ?? 0)/\(cs.ringCount ?? 0)")
                        }
                        if let qed = cs.qed { metricChip("QED", String(format: "%.3f", qed)) }
                    }
                    if let alerts = cs.structuralAlerts, !alerts.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("结构警示命中").font(.caption).foregroundStyle(palette.amber)
                            Text(alerts.joined(separator: "、"))
                                .font(.system(size: 11.5)).foregroundStyle(palette.gray700)
                        }
                    }
                }
                if let inchi = molecule.computedStructure?.inchi, !inchi.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("InChI").font(.caption).foregroundStyle(.secondary)
                        Text(inchi)
                            .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        Button("复制 InChI") {
                            copyToPasteboard(inchi)
                        }.controlSize(.small).readerAction()
                    }
                }
                if let inchiKey = molecule.computedStructure?.inchiKey, !inchiKey.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("InChIKey").font(.caption).foregroundStyle(.secondary)
                        Text(inchiKey)
                            .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        Button("复制 InChIKey") {
                            copyToPasteboard(inchiKey)
                        }.controlSize(.small).readerAction()
                    }
                }
                if let parentSmiles = molecule.parentCanonicalSmiles ?? molecule.computedStructure?.parentCanonicalSmiles,
                   !parentSmiles.isEmpty {
                    let count = molecule.fragmentCount ?? molecule.computedStructure?.fragmentCount ?? 0
                    VStack(alignment: .leading, spacing: 4) {
                        Text("主核结构（共 \(max(1, count)) 片段）").font(.caption).foregroundStyle(.secondary)
                        Text(parentSmiles)
                            .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    }
                }
                if let source = molecule.structureSource ?? molecule.computedStructure?.structureSource, !source.isEmpty {
                    Text("结构解析来源：\(source)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let conflict = molecule.structureConflict ?? molecule.computedStructure?.structureConflict, !conflict.isEmpty {
                    Text("冲突标记：\(conflict)")
                        .font(.caption).foregroundStyle(palette.danger)
                }
                if (molecule.computedStructure?.canonicalSmiles ?? molecule.smilesExpanded).isEmpty == false {
                    HStack(spacing: 8) {
                        Button(queryingPubChem ? "查询 PubChem 中…" : "查询 PubChem") {
                            Task { await lookupPubChem(for: molecule) }
                        }
                        .controlSize(.small).readerAction()
                        .disabled(queryingPubChem)
                        if molecule.name?.origin == .externalDatabase || !pubchemSourceNote.isEmpty {
                            Text(pubchemSourceNote.isEmpty ? "来源：PubChem" : pubchemSourceNote)
                                .font(.system(size: 11)).foregroundStyle(palette.gray500)
                        }
                    }
                }
                Text("RDKit \(molecule.computedStructure?.version ?? "不可用")")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 8)
        }.font(.subheadline).padding(11).liquidInset(cornerRadius: CornerRadius.inset)
    }

    private func moleculeQuestionSnippet(_ molecule: MoleculeOccurrence) -> String {
        var parts = ["识别分子（\(molecule.reviewState.label)）\(moleculeTitle(molecule))"]
        if let name = molecule.name?.value, !name.isEmpty, name != moleculeTitle(molecule) {
            parts.append("名称=\(name)")
        }
        if let role = molecule.role, !role.isEmpty {
            parts.append("角色=\(role)")
        }
        if let formula = molecule.computedStructure?.formula, !formula.isEmpty {
            parts.append("分子式=\(formula)")
        }
        if !molecule.smilesExpanded.isEmpty {
            parts.append("SMILES=\(molecule.smilesExpanded)")
        } else if !molecule.smilesUnexpanded.isEmpty {
            parts.append("SMILES=\(molecule.smilesUnexpanded)")
        }
        if let handling = molecule.experimentalHandling?.value, !handling.isEmpty {
            parts.append("实验处理=\(handling)")
        }
        return parts.joined(separator: "，") + "。请结合原图核对。"
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func loadCrossPaperMatches(for molecule: MoleculeOccurrence?) async {
        guard tab == .molecules, let molecule, !paperId.isEmpty else {
            crossPaperMatches = []
            return
        }
        let targetCanonical = molecule.computedStructure?.canonicalSmiles.flatMap { $0.isEmpty ? nil : $0 }
        let targetFP = molecule.computedStructure?.fingerprint.flatMap { $0.isEmpty ? nil : $0 }
        guard targetCanonical != nil || targetFP != nil else {
            crossPaperMatches = []
            return
        }
        loadingCrossMatches = true
        defer { loadingCrossMatches = false }

        let papers = await services.library.listPapers(projectId: nil)
        guard !Task.isCancelled else { return }

        var matches: [CrossPaperMatch] = []
        for other in papers where other.id != paperId {
            if Task.isCancelled { return }
            guard let revisions = try? await services.library.chemistryRevisions(paperId: other.id) else { continue }
            var bestForPaper: CrossPaperMatch?
            for revision in revisions {
                for candidate in revision.molecules where
                    candidate.reviewState != .rejected &&
                    candidate.reviewState != .conflict &&
                    candidate.isMultiCoreMixture != true &&
                    candidate.computedStructure?.isMultiCoreMixture != true &&
                    candidate.hasPlaceholderAtom != true &&
                    candidate.computedStructure?.hasPlaceholderAtom != true {
                    let candidateLabel = candidate.label.isEmpty
                        ? (candidate.name?.value ?? candidate.computedStructure?.formula ?? "分子")
                        : candidate.label
                    if let c1 = targetCanonical,
                       let c2 = candidate.computedStructure?.canonicalSmiles,
                       c1 == c2 {
                        let item = CrossPaperMatch(
                            id: "\(other.id)-\(candidate.id)",
                            paper: other,
                            documentId: revision.documentId,
                            moleculeId: candidate.id,
                            relationText: "同分子 · \(candidateLabel)",
                            score: 1.0
                        )
                        if (bestForPaper?.score ?? 0) < item.score { bestForPaper = item }
                    } else if let sim = ChemicalStructure.tanimoto(targetFP, candidate.computedStructure?.fingerprint),
                              sim >= 0.65 {
                        let item = CrossPaperMatch(
                            id: "\(other.id)-\(candidate.id)",
                            paper: other,
                            documentId: revision.documentId,
                            moleculeId: candidate.id,
                            relationText: String(format: "相似度 %.0f%% · %@", sim * 100, candidateLabel),
                            score: sim
                        )
                        if (bestForPaper?.score ?? 0) < item.score { bestForPaper = item }
                    }
                }
            }
            if let bestForPaper { matches.append(bestForPaper) }
        }
        guard !Task.isCancelled else { return }
        crossPaperMatches = Array(matches.sorted { $0.score > $1.score }.prefix(6))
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
        if tab == .reactions { focused(selectedDocumentId, focusedReaction, .reaction) }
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
            let analysis = try await services.library.reactionAnalysis(paperId: id, documentId: doc)
            guard paperId == id, token == loadID, !Task.isCancelled else { return }
            documents = sources
            revisions = values.filter { $0.documentId == doc && $0.documentRevision == selected?.revision }
            recommendation = advice?.documentRevision == selected?.revision ? advice : nil
            reactions = analysis?.documentRevision == selected?.revision ? analysis?.reactions ?? [] : []
            if !initialized {
                if requested.tab == .reactions { focusedReaction = requested.item }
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
            ToolbarButton(title: "整理分子身份与反应", icon: "list.bullet.rectangle",
                busy: services.chemistry.synthesisProgress.contains(paperId), disabled: selectedDocumentId.isEmpty) {
                guard let source = documents.first(where: { $0.id == selectedDocumentId }) else { return }
                Task {
                    do {
                        try await services.chemistry.synthesizeChemistry(paperId: paperId, document: source)
                        refresh()
                        await reload()
                    } catch { self.error = error.localizedDescription }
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
                    if let stats = services.chemistry.pollStats[job.id], !job.state.terminal {
                        Text("轮询第 \(stats.attempts) 次 · 已耗时 \(stats.elapsedSeconds)s")
                            .font(.system(size: 11)).monospacedDigit().foregroundStyle(palette.gray500)
                    }
                    if job.state == .stopped || (job.state == .failed && job.canResume) {
                        Button("继续已有任务") { services.chemistry.resume(job) }.controlSize(.small).readerAction()
                    } else if !job.state.terminal {
                        Button("停止本地等待") { services.chemistry.stop(job.id) }.controlSize(.small).readerAction()
                    }
                }.padding(10).liquidInset(cornerRadius: CornerRadius.inset)
            }
        }
    }

    @ViewBuilder private var reactionResults: some View {
        if let record = reactions.first(where: { $0.id == focusedReaction }) {
            reactionCard(record)
        } else if reactions.isEmpty {
            emptyContent("还没有反应记录", icon: "flask", action: "查看整理选项")
        } else {
            ResearchSearch(text: $query, prompt: "搜索反应类型、参与分子、条件或产率", glass: false, height: ControlSpec.compactHeight)
            let matches = reactions.filter { query.isEmpty || ReadingIndex.fields($0).localizedStandardContains(query) }
            Text("\(matches.count) 条反应").font(.headline)
            ForEach(matches) { record in reactionLink(record) }
        }
    }

    @ViewBuilder
    private func reactionCard(_ record: ChemicalReaction) -> some View {
        HStack {
            Button("全部反应", systemImage: "chevron.backward") { focusedReaction = nil }.controlSize(.small).readerAction()
            Spacer()
            reviewMenu(record.reviewState) { state in
                try await services.library.setReactionReview(paperId: paperId, documentId: selectedDocumentId,
                    reactionId: record.id, state: state)
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            FlowChips(spacing: 6) {
                if !record.reactionType.isEmpty {
                    Text(record.reactionType)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(palette.accentSoft, in: Capsule(style: .continuous))
                }
                if record.direction == .retrosynthesis {
                    Text("逆合成 ⟹")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.seriesColor(2))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(palette.seriesColor(2).chipBackground(), in: Capsule(style: .continuous))
                }
                if record.routeId != nil || record.stepOrder != nil {
                    let routeText = [
                        record.routeId.flatMap { $0.isEmpty ? nil : "路线 \($0)" },
                        record.stepOrder.map { "第 \($0) 步" }
                    ].compactMap { $0 }.joined(separator: " · ")
                    if !routeText.isEmpty {
                        Text(routeText)
                            .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                            .foregroundStyle(palette.seriesColor(2))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(palette.seriesColor(2).chipBackground(), in: Capsule(style: .continuous))
                    }
                }
                if let rank = record.modelRank {
                    Text("Rank #\(rank)")
                        .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(palette.accentSoft, in: Capsule(style: .continuous))
                }
                if let conf = record.confidenceText, !conf.isEmpty {
                    Text(conf)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.gray700)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(palette.insetSurface, in: Capsule(style: .continuous))
                }
            }
            Text(record.title).font(.system(size: 17, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            if !record.summary.isEmpty {
                Text(record.summary).font(.system(size: 13)).lineSpacing(4)
                    .foregroundStyle(palette.gray700).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }

        reactionEquationCard(record)

        if (record.yieldText?.isEmpty == false) || (record.selectivityText?.isEmpty == false) {
            FlowChips(spacing: 6) {
                if let yield = record.yieldText, !yield.isEmpty {
                    Text("产率 · \(yield)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.success)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(palette.success.opacity(0.12), in: Capsule(style: .continuous))
                }
                if let selectivity = record.selectivityText, !selectivity.isEmpty {
                    Text("选择性 · \(selectivity)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(palette.accentSoft, in: Capsule(style: .continuous))
                }
            }
        }

        if let procedure = record.procedureSummary, !procedure.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("实验步骤").font(.headline)
                Text(procedure)
                    .font(.system(size: 12))
                    .lineSpacing(4)
                    .foregroundStyle(palette.gray800)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidInset(cornerRadius: CornerRadius.inset)
        }

        ReactionConditionsCard(conditions: record.conditions, unverifiedConditions: Set(record.unverifiedConditions ?? []))

        if let reactionSmiles = record.reactionSmiles, !reactionSmiles.isEmpty {
            DisclosureGroup("反应 SMILES") {
                VStack(alignment: .leading, spacing: 7) {
                    Text(reactionSmiles)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                    Button("复制反应 SMILES") { copyToPasteboard(reactionSmiles) }
                        .controlSize(.small).readerAction()
                }.padding(.vertical, 8)
            }.font(.subheadline).padding(11).liquidInset(cornerRadius: CornerRadius.inset)
        }

        if !record.blockIds.isEmpty || !record.pageIndices.isEmpty {
            FlowChips(spacing: 6) {
                ForEach(Array(record.blockIds.enumerated()), id: \.offset) { offset, id in
                    Button(evidenceLabel(for: id, index: offset)) {
                        openEvidenceBlock(id, fallbackPages: record.pageIndices)
                    }.controlSize(.small).readerAction()
                }
                if record.blockIds.isEmpty {
                    ForEach(record.pageIndices, id: \.self) { page in
                        Button("原图 P\(page + 1)") { openSourcePage(page) }
                            .controlSize(.small).readerAction()
                    }
                }
            }
        }

        FlowChips(spacing: 8) {
            Button("加入提问", systemImage: "text.bubble") {
                readerStore.addAttachedContext(AttachedContext(
                    type: "text_selection",
                    refBlockId: readerStore.paper?.blocks.contains(where: { $0.id == record.blockIds.first }) == true ? record.blockIds.first : nil,
                    snippet: reactionQuestionSnippet(record)
                ))
            }.readerAction(prominent: true)

            Menu("关联参与分子") {
                ForEach(record.participants) { participant in
                    Menu("\(participant.role.label) · \(participant.label)") {
                        if participant.moleculeId != nil {
                            Button("取消关联") {
                                linkParticipant(reactionId: record.id, participantId: participant.id, moleculeId: nil)
                            }
                            Divider()
                        }
                        ForEach(molecules) { molecule in
                            Button((participant.moleculeId == molecule.id ? "✓ " : "") + moleculeTitle(molecule)) {
                                linkParticipant(reactionId: record.id, participantId: participant.id, moleculeId: molecule.id)
                            }
                        }
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.horizontal, 10).frame(height: 28)
            .liquidTool()
            .disabled(record.participants.isEmpty || molecules.isEmpty)
        }
    }

    @ViewBuilder
    private func reactionEquationCard(_ record: ChemicalReaction) -> some View {
        let reactants = record.participants.filter { $0.role == .reactant }
        let reagents = record.participants.filter { $0.role != .reactant && $0.role != .product }
        let products = record.participants.filter { $0.role == .product }
        let hasParticipants = !record.participants.isEmpty
        let hasReactionSmiles = !(record.reactionSmiles ?? "").isEmpty
        let shouldShowSvgByDefault = !hasParticipants && hasReactionSmiles

        if hasParticipants || hasReactionSmiles {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(record.direction == .retrosynthesis ? "逆合成路径组成 ⟹" : "反应式组成")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.gray500)
                    Spacer()
                    if hasParticipants && hasReactionSmiles {
                        Button(showReactionSvg ? "参与物芯片" : "反应式视图") {
                            showReactionSvg.toggle()
                        }
                        .controlSize(.small).readerAction()
                    }
                }
                if shouldShowSvgByDefault || (showReactionSvg && hasReactionSmiles) {
                    if let svg = reactionSvgById[record.id], let image = NSImage(data: Data(svg.utf8)) {
                        let plate = RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous)
                        Image(nsImage: image).resizable().scaledToFit().padding(6)
                            .frame(maxWidth: .infinity).frame(height: 110)
                            .background(plate.fill(Color.white.opacity(palette.dark ? 0.94 : 1)))
                            .overlay(plate.strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
                            .clipShape(plate)
                    } else if failedReactionSvgIds.contains(record.id) {
                        Text(record.reactionSmiles ?? "无法渲染反应式")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.gray500)
                            .textSelection(.enabled)
                    } else {
                        ProgressView("渲染反应式…").controlSize(.small)
                            .task(id: record.reactionSmiles ?? record.id) {
                                await loadReactionSvg(for: record)
                            }
                    }
                } else if hasParticipants {
                    if !reactants.isEmpty {
                        FlowChips(spacing: 6) {
                            ForEach(reactants) { participantChip($0, showRole: false) }
                        }
                    }
                    HStack(alignment: .center, spacing: 8) {
                        Image(systemName: record.direction == .retrosynthesis ? "arrow.down.circle" : "arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(record.direction == .retrosynthesis ? palette.seriesColor(2) : palette.accent)
                        if !reagents.isEmpty {
                            FlowChips(spacing: 5) {
                                ForEach(reagents) { participantChip($0, showRole: true) }
                            }
                        } else if let summaryConditions = compactConditionLine(record.conditions) {
                            Text(summaryConditions).font(.caption).foregroundStyle(palette.gray600)
                        }
                    }
                    if !products.isEmpty {
                        FlowChips(spacing: 6) {
                            ForEach(products) { participantChip($0, showRole: false) }
                        }
                    }
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidInset(cornerRadius: CornerRadius.inset, tint: palette.accentFaint)
        }
    }

    @ViewBuilder
    private func participantChip(_ participant: ReactionParticipantLink, showRole: Bool) -> some View {
        let stoich = participant.stoichiometry.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
        let prefix = showRole ? "\(participant.role.label) · " : ""
        let text = prefix + participant.label + stoich
        if let moleculeId = participant.moleculeId {
            Button {
                focusedMolecule = moleculeId
                tab = .molecules
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "hexagon").font(.system(size: 10))
                    Text(text).lineLimit(1)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.accent)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Capsule(style: .continuous).fill(palette.accentSoft))
                .overlay(Capsule(style: .continuous).strokeBorder(palette.accent.opacity(0.35), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .help(participant.name ?? "点击查看对应分子档案")
        } else {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(palette.gray700)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Capsule(style: .continuous).fill(palette.insetSurface))
                .overlay(Capsule(style: .continuous).strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
                .help(participant.name ?? participant.label)
        }
    }

    private func compactConditionLine(_ conditions: [String: String]) -> String? {
        guard !conditions.isEmpty else { return nil }
        return conditions.keys.sorted().prefix(3).compactMap { key in
            guard let val = conditions[key], !val.isEmpty else { return nil }
            return "\(key): \(val)"
        }.joined(separator: " · ")
    }

    private func linkParticipant(reactionId: String, participantId: String, moleculeId: String?) {
        let document = selectedDocumentId
        Task {
            do {
                try await services.library.setReactionParticipantMolecule(
                    paperId: paperId, documentId: document, reactionId: reactionId,
                    participantId: participantId, moleculeId: moleculeId
                )
                refresh()
                await reload()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func reactionQuestionSnippet(_ record: ChemicalReaction) -> String {
        let participantsText = record.participants.map { "\($0.role.label):\($0.label)" }.joined(separator: "，")
        var lines = ["反应记录（\(record.reviewState.label)）\(record.title)"]
        if !record.reactionType.isEmpty { lines.append("类型：\(record.reactionType)") }
        if !record.summary.isEmpty { lines.append(record.summary) }
        if !participantsText.isEmpty { lines.append("参与分子：\(participantsText)") }
        if let yield = record.yieldText, !yield.isEmpty { lines.append("产率：\(yield)") }
        if let selectivity = record.selectivityText, !selectivity.isEmpty { lines.append("选择性：\(selectivity)") }
        if !record.conditions.isEmpty { lines.append("条件：\(record.conditions)") }
        if let procedure = record.procedureSummary, !procedure.isEmpty { lines.append("步骤：\(procedure)") }
        return lines.joined(separator: "\n")
    }

    private func reactionLink(_ record: ChemicalReaction) -> some View {
        let reactants = record.participants.filter { $0.role == .reactant }.map(\.label).joined(separator: " + ")
        let products = record.participants.filter { $0.role == .product }.map(\.label).joined(separator: " + ")
        let arrow = record.direction == .retrosynthesis ? " ⟹ " : " → "
        let equation = (!reactants.isEmpty && !products.isEmpty) ? "\(reactants)\(arrow)\(products)" : record.summary
        return Button {
            focusedReaction = record.id; tab = .reactions
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    FlowChips(spacing: 5) {
                        if !record.reactionType.isEmpty {
                            Text(record.reactionType)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.accent)
                                .lineLimit(1)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(palette.accentSoft, in: Capsule(style: .continuous))
                        }
                        if record.direction == .retrosynthesis {
                            Text("逆合成")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.seriesColor(2))
                                .lineLimit(1)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(palette.seriesColor(2).chipBackground(), in: Capsule(style: .continuous))
                        }
                        if let step = record.stepOrder {
                            Text("Step \(step)")
                                .font(.system(size: 10, weight: .medium)).monospacedDigit()
                                .foregroundStyle(palette.gray700)
                                .lineLimit(1)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(palette.insetSurface, in: Capsule(style: .continuous))
                        }
                        if let yield = record.yieldText, !yield.isEmpty {
                            Text(yield)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.success)
                                .lineLimit(1)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(palette.success.opacity(0.12), in: Capsule(style: .continuous))
                        }
                        if let sel = record.selectivityText, !sel.isEmpty {
                            Text(sel)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.gray700)
                                .lineLimit(1)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(palette.insetSurface, in: Capsule(style: .continuous))
                        }
                    }
                    Spacer(minLength: 4)
                    ChemicalReviewBadge(state: record.reviewState)
                        .fixedSize()
                }
                HStack {
                    Text(record.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                if !equation.isEmpty {
                    Text(equation).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(12).contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous).fill(palette.insetSurface))
            .overlay(RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous).strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
        }.buttonStyle(.plain)
    }

    private func evidenceLabel(for blockId: String, index: Int) -> String {
        if let page = current?.evidence.first(where: { $0.blockId == blockId })?.region?.pageIndex
            ?? readerStore.paper?.blocks.first(where: { $0.id == blockId })?.pageIdx {
            return "证据 P\(page + 1)"
        }
        return "证据 \(index + 1)"
    }

    private func openEvidenceBlock(_ id: String, fallbackPages: [Int] = []) {
        if readerStore.paper?.blocks.contains(where: { $0.id == id }) == true {
            readerStore.scrollToBlock(id, centered: true)
            revealEvidence()
        } else if let page = current?.evidence.first(where: { $0.blockId == id })?.region?.pageIndex ?? fallbackPages.first {
            openSourcePage(page)
        }
    }

    private func openSourcePage(_ page: Int) {
        if let source = documents.first(where: { $0.id == selectedDocumentId }),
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

    // MARK: - P1/P2 Popovers, MMP, PubChem & Export Helpers

    private func moleculeGridPopover(matches: [MoleculeOccurrence], activeId: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("选择分子 (\(matches.count))")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.gray700)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8)], spacing: 8) {
                    ForEach(matches) { item in
                        let selected = item.id == activeId
                        let svg = item.computedStructure?.svg ?? item.svg
                        Button {
                            focusedMolecule = item.id
                            showingMoleculeGrid = false
                        } label: {
                            VStack(spacing: 4) {
                                ZStack(alignment: .topTrailing) {
                                    if let svg, !svg.isEmpty, let image = NSImage(data: Data(svg.utf8)) {
                                        let tilePlate = RoundedRectangle(cornerRadius: CornerRadius.chip, style: .continuous)
                                        Image(nsImage: image).resizable().scaledToFit().padding(4)
                                            .frame(width: 48, height: 48)
                                            .background(Color.white.opacity(palette.dark ? 0.94 : 1), in: tilePlate)
                                            .overlay(tilePlate.strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
                                    } else {
                                        Image(systemName: "hexagon")
                                            .font(.system(size: 16)).foregroundStyle(palette.gray400)
                                            .frame(width: 48, height: 48)
                                            .liquidInset(cornerRadius: CornerRadius.chip)
                                    }
                                    Circle()
                                        .fill(item.reviewState == .accepted ? palette.success : (item.reviewState == .conflict ? palette.danger : palette.gray400))
                                        .frame(width: 6, height: 6)
                                        .padding(3)
                                }
                                Text(moleculeTitle(item))
                                    .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? palette.accent : palette.gray800)
                                    .lineLimit(1)
                            }
                            .padding(6)
                            .frame(maxWidth: .infinity)
                            .background(
                                RoundedRectangle(cornerRadius: CornerRadius.chip, style: .continuous)
                                    .fill(selected ? palette.accentSoft : palette.insetSurface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: CornerRadius.chip, style: .continuous)
                                    .strokeBorder(selected ? palette.accent.opacity(0.5) : palette.hairlineBorder, lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(12)
        .frame(width: 320)
    }

    private func fragmentSplitPopover(for molecule: MoleculeOccurrence) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("拆分多片段结构")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.gray900)
            Text("选择要保留作为主核的有机片段（将自动剔除共晶/碰撞片段并保存新版本）。")
                .font(.system(size: 11.5)).foregroundStyle(palette.gray600)
            if loadingFragments {
                ProgressView("正在拆解片段…").controlSize(.small)
            } else if let result = fragmentSplitResult, !result.fragments.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(result.fragments) { frag in
                            HStack(spacing: 10) {
                                if let svg = frag.svg, !svg.isEmpty, let img = NSImage(data: Data(svg.utf8)) {
                                    Image(nsImage: img).resizable().scaledToFit().padding(4)
                                        .frame(width: 64, height: 48)
                                        .background(Color.white.opacity(palette.dark ? 0.94 : 1),
                                                    in: RoundedRectangle(cornerRadius: CornerRadius.chip, style: .continuous))
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(frag.formula ?? frag.canonicalSmiles)
                                            .font(.system(size: 12, weight: .semibold))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        if frag.isSaltOrSolvent {
                                            Text("盐/溶剂")
                                                .font(.system(size: 10))
                                                .foregroundStyle(palette.gray500)
                                                .padding(.horizontal, 5).padding(.vertical, 1)
                                                .background(palette.insetSurface, in: Capsule())
                                        }
                                    }
                                    if let mw = frag.molecularWeight {
                                        Text(String(format: "MW %.1f · %d 重原子", mw, frag.heavyAtomCount))
                                            .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(palette.gray500)
                                    }
                                }
                                Spacer()
                                Button("保留此主核") {
                                    Task { await applySplitFragment(frag, to: molecule) }
                                }
                                .controlSize(.small).readerAction(prominent: !frag.isSaltOrSolvent)
                                .disabled(splittingFragment)
                            }
                            .padding(8)
                            .liquidInset(cornerRadius: CornerRadius.inset)
                        }
                    }
                }
                .frame(maxHeight: 260)
            } else {
                Text(fragmentSplitResult?.reason ?? "未能拆解片段。")
                    .font(.caption).foregroundStyle(palette.gray500)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    @ViewBuilder
    private func mmpComparisonSection(for molecule: MoleculeOccurrence) -> some View {
        let partners = mmpCandidates(for: molecule)
        if !partners.isEmpty,
           let baseSmiles = molecule.computedStructure?.canonicalSmiles,
           !baseSmiles.isEmpty {
            let activePartner = partners.first { $0.id == selectedMmpPartnerId } ?? partners[0]
            DisclosureGroup("相似分子 / MMP 对比（\(partners.count)）", isExpanded: $mmpExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    if partners.count > 1 {
                        Picker("对比分子", selection: Binding(
                            get: { activePartner.id },
                            set: { selectedMmpPartnerId = $0; mmpDiffResult = nil }
                        )) {
                            ForEach(partners) { candidate in
                                Text(moleculeTitle(candidate)).tag(candidate.id)
                            }
                        }
                        .labelsHidden()
                    }
                    if loadingMmpDiff {
                        ProgressView("计算最大公共子结构 (MCS)…").controlSize(.small)
                    } else if let diff = mmpDiffResult, diff.computable {
                        HStack(spacing: 8) {
                            if let svgA = diff.svgA, let imgA = NSImage(data: Data(svgA.utf8)) {
                                mmpSvgPlate(imgA, title: moleculeTitle(molecule))
                            }
                            if let svgB = diff.svgB, let imgB = NSImage(data: Data(svgB.utf8)) {
                                mmpSvgPlate(imgB, title: moleculeTitle(activePartner))
                            }
                        }
                        FlowChips(spacing: 6) {
                            if let dmw = diff.deltaMW {
                                metricChip("ΔMW", String(format: "%+.1f", dmw))
                            }
                            if let dclogp = diff.deltaClogP {
                                metricChip("ΔcLogP", String(format: "%+.2f", dclogp))
                            }
                            if let dtpsa = diff.deltaTPSA {
                                metricChip("ΔTPSA", String(format: "%+.1f", dtpsa))
                            }
                            if let dfsp3 = diff.deltaFsp3 {
                                metricChip("ΔFsp3", String(format: "%+.2f", dfsp3))
                            }
                        }
                    } else if let reason = mmpDiffResult?.reason {
                        Text(reason).font(.caption).foregroundStyle(palette.gray500)
                    }
                }
                .padding(.top, 6)
                .task(id: "\(mmpExpanded)-\(molecule.id)-\(activePartner.id)") {
                    if mmpExpanded {
                        await loadMmpDiff(for: molecule, partner: activePartner)
                    }
                }
            }
            .font(.subheadline)
            .padding(11)
            .liquidInset(cornerRadius: CornerRadius.inset)
        }
    }

    private func mmpSvgPlate(_ image: NSImage, title: String) -> some View {
        VStack(spacing: 4) {
            let plate = RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous)
            Image(nsImage: image).resizable().scaledToFit().padding(4)
                .frame(maxWidth: .infinity).frame(height: 88)
                .background(plate.fill(Color.white.opacity(palette.dark ? 0.94 : 1)))
                .overlay(plate.strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
                .clipShape(plate)
            Text(title).font(.system(size: 10.5)).foregroundStyle(palette.gray600).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private func mmpCandidates(for molecule: MoleculeOccurrence) -> [MoleculeOccurrence] {
        guard let fp = molecule.computedStructure?.fingerprint,
              let canonical = molecule.computedStructure?.canonicalSmiles,
              !canonical.isEmpty else { return [] }
        return molecules.compactMap { candidate -> (MoleculeOccurrence, Double)? in
            guard candidate.id != molecule.id,
                  candidate.reviewState != .rejected,
                  candidate.reviewState != .conflict,
                  candidate.isMultiCoreMixture != true,
                  let cSmiles = candidate.computedStructure?.canonicalSmiles,
                  !cSmiles.isEmpty, cSmiles != canonical,
                  let sim = ChemicalStructure.tanimoto(fp, candidate.computedStructure?.fingerprint),
                  sim >= 0.55 else { return nil }
            return (candidate, sim)
        }
        .sorted { $0.1 > $1.1 }
        .prefix(8)
        .map(\.0)
    }

    private func ensureStructureService() -> ChemicalStructureService {
        if let structureService { return structureService }
        let service = ChemicalStructureService()
        structureService = service
        return service
    }

    private func loadFragmentSplit(for molecule: MoleculeOccurrence) async {
        let input = molecule.computedStructure?.canonicalSmiles ?? molecule.smilesExpanded
        guard !input.isEmpty else { return }
        loadingFragments = true
        defer { loadingFragments = false }
        fragmentSplitResult = try? await ensureStructureService().splitFragments(input)
    }

    private func applySplitFragment(_ fragment: MoleculeFragmentInfo, to molecule: MoleculeOccurrence) async {
        splittingFragment = true
        defer { splittingFragment = false }
        do {
            let structure = try await ensureStructureService().analyze(fragment.canonicalSmiles)
            try await services.library.splitMoleculeOccurrence(
                paperId: paperId,
                occurrenceId: molecule.id,
                keptSmiles: fragment.canonicalSmiles,
                structure: structure
            )
            showingFragmentSplit = false
            refresh()
            await reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadMmpDiff(for molecule: MoleculeOccurrence, partner: MoleculeOccurrence) async {
        guard let a = molecule.computedStructure?.canonicalSmiles,
              let b = partner.computedStructure?.canonicalSmiles else { return }
        loadingMmpDiff = true
        defer { loadingMmpDiff = false }
        mmpDiffResult = try? await ensureStructureService().computeMCSDiff(a, b)
    }

    private func loadReactionSvg(for record: ChemicalReaction) async {
        guard let rxnSmiles = record.reactionSmiles, !rxnSmiles.isEmpty,
              reactionSvgById[record.id] == nil,
              !failedReactionSvgIds.contains(record.id) else { return }
        if let svg = try? await ensureStructureService().renderReactionSvg(rxnSmiles), !svg.isEmpty {
            reactionSvgById[record.id] = svg
        } else {
            failedReactionSvgIds.insert(record.id)
        }
    }

    private func lookupPubChem(for molecule: MoleculeOccurrence) async {
        let smiles = molecule.computedStructure?.canonicalSmiles ?? molecule.smilesExpanded
        guard !smiles.isEmpty else { return }
        queryingPubChem = true
        defer { queryingPubChem = false }
        do {
            let encoded = smiles.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? smiles
            guard let url = URL(string: "https://pubchem.ncbi.nlm.nih.gov/rest/pug/compound/smiles/property/Title,IUPACName/JSON?smiles=\(encoded)") else {
                throw PipelineError("PubChem 查询地址无效。")
            }
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw PipelineError("PubChem 未返回匹配化合物。")
            }
            struct PubChemResponse: Decodable {
                struct Table: Decodable {
                    struct Row: Decodable {
                        let Title: String?
                        let IUPACName: String?
                    }
                    let Properties: [Row]?
                }
                let PropertyTable: Table?
            }
            let decoded = try JSONDecoder().decode(PubChemResponse.self, from: data)
            guard let prop = decoded.PropertyTable?.Properties?.first,
                  let resolved = (prop.Title?.isEmpty == false ? prop.Title : prop.IUPACName),
                  !resolved.isEmpty else {
                throw PipelineError("PubChem 未收录该分子名称。")
            }
            try await services.library.setMoleculeIdentity(
                paperId: paperId,
                occurrenceId: molecule.id,
                label: molecule.label,
                name: resolved,
                origin: .externalDatabase
            )
            pubchemSourceNote = "来源：PubChem"
            refresh()
            await reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func exportMolecules(_ format: ChemistryExportFormat) async {
        let paper = readerStore.paper?.paper
        let paperTitle = paper?.displayTitle ?? source?.originalFileName ?? "Paper"
        let paperDOI = paper?.doi ?? ""
        let evidenceById = Dictionary((current?.evidence ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let records = molecules.map { mol in
            ChemistryExportMoleculeRecord(
                paperTitle: paperTitle,
                paperDOI: paperDOI,
                pageIndex: evidenceById[mol.evidenceId]?.region?.pageIndex,
                molecule: mol
            )
        }
        do {
            try await ChemistryExporter.exportMolecules(records, format: format, defaultName: paperTitle + "-molecules")
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func exportReactions(_ format: ChemistryExportFormat) async {
        let paper = readerStore.paper?.paper
        let paperTitle = paper?.displayTitle ?? source?.originalFileName ?? "Paper"
        let paperDOI = paper?.doi ?? ""
        let records = reactions.map { rxn in
            ChemistryExportReactionRecord(paperTitle: paperTitle, paperDOI: paperDOI, reaction: rxn)
        }
        do {
            try await ChemistryExporter.exportReactions(records, format: format, defaultName: paperTitle + "-reactions")
        } catch {
            self.error = error.localizedDescription
        }
    }

}

struct ChemicalSourcePreview: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
    let region: EvidenceRegion
}

struct SourceComparison: View {
    @Environment(\.palette) private var palette
    let selection: ChemicalSourcePreview
    let close: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button("返回阅读", systemImage: "chevron.backward", action: close)
                    .controlSize(.small).readerAction()
                    .keyboardShortcut("[")
                Text(selection.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                Text("P\(selection.region.pageIndex + 1)").monospacedDigit()
            }.padding(.horizontal, 16).frame(height: 40).liquidTool()
                .padding(.leading, 80).padding(.trailing, 12)
            ChemicalSourcePDF(url: selection.url, region: selection.region, accent: palette.accent)
        }.padding(.top, 13).background(palette.windowCanvas)
    }
}

private struct ChemicalSourcePDF: NSViewRepresentable {
    let url: URL
    let region: EvidenceRegion
    let accent: Color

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
                annotation.interiorColor = NSColor(accent).withAlphaComponent(0.25)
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

private struct ReactionConditionsCard: View {
    @Environment(\.palette) private var palette
    let conditions: [String: String]
    var unverifiedConditions: Set<String> = []
    var body: some View {
        if !conditions.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                Text("反应条件").font(.headline)
                ForEach(conditions.keys.sorted(), id: \.self) { key in
                    Divider()
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        HStack(spacing: 4) {
                            Text(key).foregroundStyle(.secondary)
                            if unverifiedConditions.contains(key) {
                                Image(systemName: "exclamationmark.circle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.amber)
                                    .help("该条件未在原文文本/表格中直接匹配，请对照原图或正文核对")
                            }
                        }
                        .frame(maxWidth: 122, alignment: .leading)
                        Text(conditions[key] ?? "").monospacedDigit().fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.font(.system(size: 12)).textSelection(.enabled)
                }
            }.padding(12).liquidInset(cornerRadius: CornerRadius.inset)
        }
    }
}
