import SwiftUI

/// Workspace-level reaction & molecule library lens scoped to the active project and domain.
struct ReactionsLibraryView: View {
    let domains: [String]
    var horizontalInset: CGFloat = 0
    var topBarLeadingInset: CGFloat = 0
    @Environment(\.palette) private var palette
    @Environment(\.containerWidth) private var containerWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppServices.self) private var services
    @Environment(PapersStore.self) private var store
    @Environment(Router.self) private var router

    @State private var collection: [PaperListItem] = []
    @State private var allReactions: [LinkedReaction] = []
    @State private var allMolecules: [LinkedMolecule] = []
    @State private var loading = true
    @State private var error = ""
    @State private var reloadID = UUID()

    // Molecules & Substructure Search state
    @State private var substructureEnabled = false
    @State private var computableOnly = false
    @State private var tableViewMode = false
    @State private var sortColumn: ReactionSortColumn = .paper
    @State private var sortAscending = true
    @State private var structureService: ChemicalStructureService?
    @State private var substructureMatches: [String: Int] = [:]
    @State private var reactionSubstructureMatches: Set<String> = []
    @State private var reactionSvgById: [String: String] = [:]
    @State private var failedReactionSvgIds: Set<String> = []
    @State private var substructureSearching = false
    @State private var substructureError = ""

    private enum ReactionSortColumn: String {
        case title, type, yield, paper
    }

    private struct LinkedReaction: Identifiable {
        let paper: PaperListItem
        let source: SourceDocument
        let reaction: ChemicalReaction
        let moleculesById: [String: MoleculeOccurrence]
        var id: String { paper.id + "/" + source.id + "/" + reaction.id }
    }

    private struct LinkedMolecule: Identifiable {
        let paper: PaperListItem
        let source: SourceDocument
        let molecule: MoleculeOccurrence
        let region: EvidenceRegion?
        let linkedReactionCount: Int
        var id: String { paper.id + "/" + source.id + "/" + molecule.id }

        var preferredSVG: String? {
            molecule.computedStructure?.svg ?? molecule.svg
        }
        var searchSmiles: String {
            molecule.computedStructure?.canonicalSmiles ?? molecule.smilesExpanded
        }
        var isComputable: Bool {
            molecule.computedStructure?.computable == true && !searchSmiles.isEmpty
        }
    }

    private struct SubstructureKey: Equatable {
        let isMolecules: Bool
        let enabled: Bool
        let query: String
        let domain: String
        let projectId: String?
        let itemCount: Int
    }

    private var projectId: String? { store.filter.projectId }
    private var isMoleculesMode: Bool { router.reactionViewMode == "molecules" }
    private var narrow: Bool { containerWidth < WorkspaceLayoutSpec.contentBreakpoint }
    private var query: String { router.reactionSearch.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var scopedPaperIDs: Set<String> {
        let filtered = router.libraryDomain.isEmpty
            ? collection
            : collection.filter { $0.domainTags.contains(router.libraryDomain) }
        return Set(filtered.map(\.id))
    }

    private var scopedReactions: [LinkedReaction] {
        let ids = scopedPaperIDs
        return allReactions.filter { ids.contains($0.paper.id) }
    }

    private var scopedMolecules: [LinkedMolecule] {
        let ids = scopedPaperIDs
        return allMolecules.filter { ids.contains($0.paper.id) }
    }

    private var reactionTypes: [String] {
        let types = Set(scopedReactions.map(\.reaction.reactionType).filter { !$0.isEmpty })
        return types.sorted()
    }

    private var filteredReactions: [LinkedReaction] {
        let base = scopedReactions.filter { item in
            let typeMatch = router.reactionTypeFilter == "all" || item.reaction.reactionType == router.reactionTypeFilter
            guard typeMatch else { return false }
            guard !query.isEmpty else { return true }
            if substructureEnabled {
                return reactionSubstructureMatches.contains(item.id)
            }
            return item.paper.displayTitle.localizedStandardContains(query)
                || item.paper.titleZh.localizedStandardContains(query)
                || ReadingIndex.fields(item.reaction).localizedStandardContains(query)
        }
        guard tableViewMode else { return base }
        return base.sorted { lhs, rhs in
            let comparison: ComparisonResult = switch sortColumn {
            case .title:
                lhs.reaction.title.localizedCaseInsensitiveCompare(rhs.reaction.title)
            case .type:
                lhs.reaction.reactionType.localizedCaseInsensitiveCompare(rhs.reaction.reactionType)
            case .yield:
                (lhs.reaction.yieldText ?? "").localizedStandardCompare(rhs.reaction.yieldText ?? "")
            case .paper:
                lhs.paper.displayTitle.localizedCaseInsensitiveCompare(rhs.paper.displayTitle)
            }
            return sortAscending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
    }

    private var filteredMolecules: [LinkedMolecule] {
        scopedMolecules.filter { item in
            if computableOnly && !item.isComputable { return false }
            guard !query.isEmpty else { return true }
            if substructureEnabled {
                return substructureMatches[item.id] != nil
            }
            return item.paper.displayTitle.localizedStandardContains(query)
                || item.paper.titleZh.localizedStandardContains(query)
                || ReadingIndex.fields(item.molecule).localizedStandardContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                toolbar
                summaryHeader

                if services.chemistry.batchEnriching || !services.chemistry.batchStatus.isEmpty {
                    batchStatusBanner
                }
                if !error.isEmpty {
                    Text(error).font(.callout).foregroundStyle(palette.danger).textSelection(.enabled)
                }
                if substructureEnabled && !substructureError.isEmpty {
                    Text(substructureError)
                        .font(.caption)
                        .foregroundStyle(palette.danger)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .liquidInset(cornerRadius: CornerRadius.inset)
                }
            }
            .padding(.horizontal, horizontalInset)

            if loading {
                ProgressView("正在汇总反应与分子档案…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, horizontalInset)
            } else if isMoleculesMode {
                moleculesContent
            } else {
                reactionsContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: projectId) {
            loading = true
            await reload()
        }
        .onChange(of: services.chemistry.changeVersion) { _, _ in Task { await reload() } }
        .onChange(of: store.papers.map(\.id)) { _, _ in Task { await reload() } }
        .onChange(of: router.libraryDomain) { _, _ in
            if router.reactionTypeFilter != "all" && !reactionTypes.contains(router.reactionTypeFilter) {
                router.reactionTypeFilter = "all"
            }
        }
        .task(id: SubstructureKey(
            isMolecules: isMoleculesMode,
            enabled: substructureEnabled,
            query: query,
            domain: router.libraryDomain,
            projectId: projectId,
            itemCount: isMoleculesMode ? scopedMolecules.count : scopedReactions.count
        )) {
            await runSubstructureSearch()
        }
    }

    // MARK: - Toolbar & Header

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                reactionSearchField
                    .frame(minWidth: 110, maxWidth: .infinity)
                if !isMoleculesMode {
                    reactionTypeFilterMenu
                }
                reactionViewModeSwitcher
                reactionsMoreMenu
            }
            .padding(.leading, topBarLeadingInset)
            .frame(minHeight: ControlSpec.height)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Spacer(minLength: topBarLeadingInset)
                    reactionViewModeSwitcher
                    reactionsMoreMenu
                }
                .frame(minHeight: ControlSpec.height)
                HStack(spacing: 6) {
                    reactionSearchField
                    if !isMoleculesMode {
                        reactionTypeFilterMenu
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: topBarLeadingInset)
    }

    private var reactionViewModeSwitcher: some View {
        @Bindable var state = router
        return SlidingChoice(
            selection: $state.reactionViewMode,
            options: [("reactions", "反应条目"), ("molecules", "分子与子结构")],
            icons: ["reactions": "arrow.left.arrow.right", "molecules": "hexagon"]
        )
        .frame(width: 78)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("反应库视图模式")
    }

    private var reactionSearchField: some View {
        @Bindable var state = router
        return ResearchSearch(
            text: $state.reactionSearch,
            prompt: isMoleculesMode
                ? (narrow ? "搜索分子或子结构" : "搜索分子名称、分子式或 SMARTS/SMILES")
                : (narrow ? "搜索反应" : "搜索反应名称、类型、催化剂或条件")
        )
    }

    private var substructureToggleButton: some View {
        Button {
            substructureEnabled.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "hexagon.fill")
                    .font(.system(size: 11))
                Text("子结构检索 (RDKit)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(substructureEnabled ? palette.accent : palette.gray700)
            .padding(.horizontal, 11)
            .frame(height: ControlSpec.compactHeight)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .liquidTool(tint: substructureEnabled ? palette.accentSoft : nil)
        .help("开启后使用本地 RDKit 引擎按 SMARTS / SMILES 进行子结构匹配")
        .accessibilityAddTraits(substructureEnabled ? .isSelected : [])
    }

    private var computableChoice: some View {
        SlidingChoice(
            selection: Binding(
                get: { computableOnly ? "computable" : "all" },
                set: { computableOnly = ($0 == "computable") }
            ),
            options: [("all", "全部"), ("computable", "可计算")]
        )
        .frame(width: 124)
    }

    private var reactionTypeFilterMenu: some View {
        @Bindable var state = router
        return PillIconMenu(
            title: "筛选反应类型",
            icon: Ic.listFilter,
            selection: $state.reactionTypeFilter,
            options: [("all", "全部反应类型")] + reactionTypes.map { ($0, $0) },
            active: router.reactionTypeFilter != "all"
        )
    }

    private var reactionsMoreMenu: some View {
        Menu {
            Button("补全/刷新反应梳理", systemImage: Ic.sparkles) {
                Task { await services.chemistry.enrichLibrary(includeMolecules: false, inferRelations: false) }
            }
            .disabled(services.chemistry.batchEnriching)
            Button("强制重梳理全部反应") {
                Task {
                    await services.chemistry.enrichLibrary(
                        includeMolecules: false,
                        inferRelations: false,
                        forceSynthesis: true
                    )
                }
            }
            .disabled(services.chemistry.batchEnriching)
            Divider()
            Menu("导出数据", systemImage: "square.and.arrow.up") {
                Button("导出当前反应 (.csv)") { Task { await exportFilteredReactions(.csv) } }
                    .disabled(filteredReactions.isEmpty)
                Button("导出当前反应 (.tsv)") { Task { await exportFilteredReactions(.tsv) } }
                    .disabled(filteredReactions.isEmpty)
                Button("导出当前反应 (.json)") { Task { await exportFilteredReactions(.reactionJSON) } }
                    .disabled(filteredReactions.isEmpty)
                Divider()
                Button("导出当前分子 (.sdf)") { Task { await exportFilteredMolecules(.sdf) } }
                    .disabled(filteredMolecules.isEmpty)
                Button("导出当前分子 (.smi)") { Task { await exportFilteredMolecules(.smi) } }
                    .disabled(filteredMolecules.isEmpty)
                Button("导出当前分子 (.csv)") { Task { await exportFilteredMolecules(.csv) } }
                    .disabled(filteredMolecules.isEmpty)
            }
            Divider()
            Button("刷新列表") { Task { await reload() } }
            if !router.libraryDomain.isEmpty || router.reactionTypeFilter != "all" || !query.isEmpty || computableOnly || substructureEnabled {
                Divider()
                Button("清除全部筛选") {
                    router.libraryDomain = ""
                    router.reactionTypeFilter = "all"
                    router.reactionSearch = ""
                    computableOnly = false
                    substructureEnabled = false
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: ControlSpec.iconSize, weight: .medium))
                .foregroundStyle(palette.gray600)
                .frame(width: ControlSpec.height, height: ControlSpec.height)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .contentShape(.focusEffect, Circle())
        .liquidTool()
        .help("更多操作")
        .accessibilityLabel("更多操作")
    }

    private var summaryHeader: some View {
        let computableCount = scopedMolecules.filter(\.isComputable).count
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                summaryHeaderBadges(computableCount: computableCount)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    substructureToggleButton
                    if isMoleculesMode {
                        computableChoice
                    } else {
                        tableToggleButton
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    summaryHeaderBadges(computableCount: computableCount)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    substructureToggleButton
                    if isMoleculesMode {
                        computableChoice
                    } else {
                        tableToggleButton
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var tableToggleButton: some View {
        PillIconButton(
            title: tableViewMode ? "切换为卡片视图" : "切换为表格对比视图",
            icon: tableViewMode ? "rectangle.grid.1x2" : "tablecells",
            active: tableViewMode,
            size: ControlSpec.compactHeight
        ) {
            tableViewMode.toggle()
        }
        .help(tableViewMode ? "切换回反应卡片视图" : "切换为可排序的条件对比表格")
    }

    @ViewBuilder
    private func summaryHeaderBadges(computableCount: Int) -> some View {
        if !router.libraryDomain.isEmpty {
            let domColor = domainColor(for: router.libraryDomain)
            Button {
                router.libraryDomain = ""
            } label: {
                HStack(spacing: 5) {
                    Circle().fill(domColor).frame(width: 7, height: 7)
                    Text(router.libraryDomain)
                    Image(systemName: "xmark.circle.fill").font(.caption)
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(domColor)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(domColor.chipBackground(), in: Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
        }

        if !isMoleculesMode && router.reactionTypeFilter != "all" {
            Button {
                router.reactionTypeFilter = "all"
            } label: {
                Label(router.reactionTypeFilter, systemImage: "xmark.circle.fill")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.link)
        }

        if isMoleculesMode {
            Text("\(filteredMolecules.count) 个分子 · \(computableCount) 个可计算")
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        } else {
            let unreviewed = filteredReactions.filter { $0.reaction.reviewState == .unreviewed }.count
            Text("\(filteredReactions.count) 条反应 · \(unreviewed) 条待核对")
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }
        if substructureSearching {
            ProgressView().controlSize(.small)
            Text("RDKit 子结构匹配中…").font(.caption).foregroundStyle(palette.accent)
        }
    }

    private var batchStatusBanner: some View {
        HStack(spacing: 8) {
            if services.chemistry.batchEnriching {
                ProgressView().controlSize(.small)
            } else {
                Image.ic(Ic.sparkles).font(.system(size: 12)).foregroundStyle(palette.accent)
            }
            Text(services.chemistry.batchStatus)
                .font(.system(size: 12)).foregroundStyle(palette.gray700).lineLimit(1)
            Spacer(minLength: 0)
            if services.chemistry.batchEnriching {
                Button("停止") { services.chemistry.stopBatchEnrichment() }
                    .font(.system(size: 11.5)).buttonStyle(.link)
            } else {
                Button("关闭") { services.chemistry.clearBatchStatus() }
                    .font(.system(size: 11.5)).buttonStyle(.link)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .liquidInset(cornerRadius: CornerRadius.inset)
    }

    // MARK: - Mode 1: Reactions

    private var reactionsContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if filteredReactions.isEmpty {
                    ContentUnavailableView(
                        scopedReactions.isEmpty ? "暂无结构化反应记录" : "没有匹配的反应条目",
                        systemImage: "flask",
                        description: Text(scopedReactions.isEmpty
                            ? "可点击右上角「…」菜单中的「补全/刷新反应梳理」，或在阅读器中对含化学结构的论文进行整理。"
                            : "可以调整反应类型筛选或搜索条件。")
                    )
                    .padding(.vertical, 56)
                    .frame(maxWidth: .infinity)
                } else if tableViewMode {
                    reactionsTableView
                } else {
                    ForEach(filteredReactions) { item in
                        reactionCard(item)
                    }
                }
            }
            .padding(.horizontal, horizontalInset + WorkspaceLayoutSpec.scrollShadowBleed)
            .padding(.top, 10)
            .padding(.bottom, 76)
        }
        .padding(.horizontal, -WorkspaceLayoutSpec.scrollShadowBleed)
        .padding(.top, -6)
        .scrollEdgeFade(top: 24)
        .liquidScrollEdge(for: [.top, .bottom])
        .id("reactions-\(router.reactionTypeFilter)-\(router.libraryDomain)")
    }

    private func reactionCard(_ item: LinkedReaction) -> some View {
        let rxn = item.reaction
        let reactants = rxn.participants.filter { $0.role == .reactant }
        let products = rxn.participants.filter { $0.role == .product }
        let aboveArrow = rxn.participants.filter { $0.role == .catalyst || $0.role == .ligand || $0.role == .reagent }
        let belowArrow = rxn.participants.filter { $0.role == .solvent || $0.role == .additive }

        return VStack(alignment: .leading, spacing: 11) {
            // Card Header
            HStack(alignment: .top, spacing: 8) {
                FlowChips(spacing: 6) {
                    Text(rxn.reactionType.isEmpty ? "化学转化" : rxn.reactionType)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.amber)
                        .lineLimit(1)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(palette.amber.chipBackground(), in: Capsule(style: .continuous))

                    if let yieldText = rxn.yieldText, !yieldText.isEmpty {
                        Text("产率 \(yieldText)")
                            .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(palette.success)
                            .lineLimit(1)
                            .padding(.horizontal, 8).padding(.vertical, 3.5)
                            .background(palette.success.chipBackground(), in: Capsule(style: .continuous))
                    }

                    if let selectivity = rxn.selectivityText, !selectivity.isEmpty {
                        Text(selectivity)
                            .font(.system(size: 11, weight: .medium)).monospacedDigit()
                            .foregroundStyle(palette.seriesColor(2))
                            .lineLimit(1)
                            .padding(.horizontal, 8).padding(.vertical, 3.5)
                            .background(palette.seriesColor(2).chipBackground(), in: Capsule(style: .continuous))
                    }

                    if rxn.direction == .retrosynthesis {
                        Text("逆合成 ⟹")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.seriesColor(2))
                            .lineLimit(1)
                            .padding(.horizontal, 8).padding(.vertical, 3.5)
                            .background(palette.seriesColor(2).chipBackground(), in: Capsule(style: .continuous))
                    }
                    if rxn.routeId != nil || rxn.stepOrder != nil {
                        let routeLabel = [
                            rxn.routeId.flatMap { $0.isEmpty ? nil : "路线 \($0)" },
                            rxn.stepOrder.map { "第 \($0) 步" }
                        ].compactMap { $0 }.joined(separator: " · ")
                        if !routeLabel.isEmpty {
                            Text(routeLabel)
                                .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                                .foregroundStyle(palette.accent)
                                .lineLimit(1)
                                .padding(.horizontal, 8).padding(.vertical, 3.5)
                                .background(palette.accentSoft, in: Capsule(style: .continuous))
                        }
                    }
                    if let rank = rxn.modelRank {
                        Text("Rank #\(rank)")
                            .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                            .foregroundStyle(palette.gray700)
                            .lineLimit(1)
                            .padding(.horizontal, 7).padding(.vertical, 3.5)
                            .background(palette.insetSurface, in: Capsule(style: .continuous))
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    ChemicalReviewBadge(state: rxn.reviewState)

                    Button {
                        if item.source.role == .main, let blockId = rxn.blockIds.first {
                            router.pendingCitationSource = ChatSourceRef(token: blockId, kind: .block, paperId: item.paper.id, blockId: blockId)
                        }
                        router.openPaper(item.paper.id, in: .reactions, document: item.source.id, item: rxn.id)
                    } label: {
                        Label("核对原文", systemImage: Ic.bookOpen)
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .controlSize(.small)
                    .readerAction(prominent: false)
                }
                .fixedSize()
            }

            // Title & Source Paper Link
            VStack(alignment: .leading, spacing: 4) {
                Text(rxn.title.isEmpty ? "未命名反应" : rxn.title)
                    .font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)

                if !rxn.summary.isEmpty {
                    Text(rxn.summary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.gray600)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    router.go(.reader(paperId: item.paper.id))
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 10.5))
                        Text(item.paper.displayTitle)
                            .lineLimit(1)
                        if item.source.role != .main {
                            Text("· \(item.source.originalFileName)")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 11.5))
                }
                .buttonStyle(.link)
            }

            // Visual Reaction Equation Strip (or RDKit Reaction SVG when participant mini-cards are absent)
            if !rxn.participants.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .center, spacing: 10) {
                        if !reactants.isEmpty {
                            participantGroup(reactants, item: item)
                        } else {
                            placeholderSpecies("底物")
                        }

                        reactionArrow(
                            above: aboveArrow,
                            below: belowArrow,
                            conditions: rxn.conditions,
                            isRetrosynthesis: rxn.direction == .retrosynthesis,
                            item: item
                        )

                        if !products.isEmpty {
                            participantGroup(products, item: item)
                        } else {
                            placeholderSpecies("产物")
                        }
                    }
                    .padding(10)
                }
                .liquidInset(cornerRadius: CornerRadius.inset)
            } else if let rxnSmiles = rxn.reactionSmiles, !rxnSmiles.isEmpty {
                let plate = RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous)
                Group {
                    if let svg = reactionSvgById[item.id], let img = NSImage(data: Data(svg.utf8)) {
                        Image(nsImage: img).resizable().scaledToFit().padding(8)
                            .frame(maxWidth: .infinity).frame(height: 120)
                            .background(plate.fill(Color.white.opacity(palette.dark ? 0.94 : 1)))
                            .overlay(plate.strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
                            .clipShape(plate)
                    } else if failedReactionSvgIds.contains(item.id) {
                        Text(rxnSmiles)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.gray500)
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidInset(cornerRadius: CornerRadius.inset)
                    } else {
                        ProgressView("渲染反应式…").controlSize(.small)
                            .frame(maxWidth: .infinity).frame(height: 80)
                            .liquidInset(cornerRadius: CornerRadius.inset)
                            .task(id: item.id + rxnSmiles) {
                                await ensureReactionSvg(for: item)
                            }
                    }
                }
            }

            // Compact Conditions Pills + Procedure Summary
            if !rxn.conditions.isEmpty {
                FlowChips(spacing: 6) {
                    ForEach(rxn.conditions.keys.sorted(), id: \.self) { key in
                        if let value = rxn.conditions[key], !value.isEmpty {
                            HStack(spacing: 4) {
                                Text(key).foregroundStyle(palette.gray500)
                                Text(value).foregroundStyle(palette.gray800).fontWeight(.medium)
                            }
                            .font(.system(size: 11))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(palette.insetSurface, in: Capsule(style: .continuous))
                            .overlay(Capsule(style: .continuous).strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
                        }
                    }
                }
            }

            if let proc = rxn.procedureSummary, !proc.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "text.alignleft")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.gray400)
                        .padding(.top, 2)
                    Text(proc)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.gray600)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .liquidInset(cornerRadius: CornerRadius.inset)
            }
        }
        .padding(15)
        .liquidPanel(cornerRadius: CornerRadius.card)
    }

    @ViewBuilder
    private func participantGroup(_ participants: [ReactionParticipantLink], item: LinkedReaction) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(participants.enumerated()), id: \.element.id) { idx, participant in
                if idx > 0 {
                    Text("+")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.gray400)
                }
                participantMiniCard(participant, item: item)
            }
        }
    }

    private func participantMiniCard(_ participant: ReactionParticipantLink, item: LinkedReaction) -> some View {
        let linked = participant.moleculeId.flatMap { item.moleculesById[$0] }
        let svg = linked?.computedStructure?.svg ?? linked?.svg
        let code = !participant.label.isEmpty ? participant.label : (linked?.label ?? "")
        let name = participant.name ?? linked?.name?.value

        let card = VStack(alignment: .leading, spacing: 5) {
            MoleculeSVGPlate(svg: svg, width: 116, height: 68)

            HStack(spacing: 4) {
                if !code.isEmpty {
                    Text(code)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(palette.accent)
                        .lineLimit(1)
                }
                if let stoich = participant.stoichiometry, !stoich.isEmpty {
                    Text(stoich)
                        .font(.system(size: 10, weight: .medium)).monospacedDigit()
                        .foregroundStyle(palette.gray500)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if participant.moleculeId != nil {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 9.5))
                        .foregroundStyle(palette.gray400)
                }
            }

            if let name, !name.isEmpty, name != code {
                Text(name)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.gray700)
                    .lineLimit(1)
            } else if code.isEmpty {
                Text(participant.role.label)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.gray500)
            }
        }
        .padding(7)
        .frame(width: 130, alignment: .leading)
        .background(palette.gray0.opacity(palette.dark ? 0.72 : 0.88),
                    in: RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous)
                .strokeBorder(participant.moleculeId != nil ? palette.accent.opacity(0.28) : palette.hairlineBorder, lineWidth: 0.75)
        )

        return Group {
            if let moleculeId = participant.moleculeId {
                Button {
                    router.openPaper(item.paper.id, in: .molecules, document: item.source.id, item: moleculeId)
                } label: {
                    card
                }
                .buttonStyle(.plain)
                .help("跳转到该分子的一对一档案：\(code.isEmpty ? (name ?? moleculeId) : code)")
            } else {
                card
            }
        }
    }

    private func reactionArrow(
        above: [ReactionParticipantLink],
        below: [ReactionParticipantLink],
        conditions: [String: String],
        isRetrosynthesis: Bool = false,
        item: LinkedReaction
    ) -> some View {
        let conditionBrief = conditions.keys.sorted().prefix(2).compactMap { key -> String? in
            guard let val = conditions[key], !val.isEmpty else { return nil }
            return val
        }.joined(separator: ", ")

        return VStack(spacing: 4) {
            // Catalyst / Ligand / Reagent strip above arrow
            if !above.isEmpty {
                HStack(spacing: 4) {
                    ForEach(above.prefix(3)) { p in
                        let label = [p.label, p.name ?? ""].filter { !$0.isEmpty }.first ?? p.role.label
                        let text = p.stoichiometry.map { "\(label) (\($0))" } ?? label
                        if let mid = p.moleculeId {
                            Button {
                                router.openPaper(item.paper.id, in: .molecules, document: item.source.id, item: mid)
                            } label: {
                                Text(text)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(palette.accentFaint, in: Capsule(style: .continuous))
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .help("查看催化剂/配体分子档案")
                        } else {
                            Text(text)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(palette.gray700)
                                .lineLimit(1)
                        }
                    }
                }
            }

            // Arrow shaft + arrowhead (double shaft for retrosynthesis)
            if isRetrosynthesis {
                Text("⟹")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(palette.seriesColor(2))
                    .frame(height: 16)
            } else {
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(palette.gray500)
                        .frame(width: 92, height: 1.6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(palette.gray500)
                        .offset(x: -3)
                }
                .frame(height: 12)
            }

            // Solvent / Temperature / Condition summary below arrow
            let belowParts = below.prefix(2).map { p -> String in
                [p.label, p.name ?? ""].filter { !$0.isEmpty }.first ?? p.role.label
            }
            let lowerSummary = (belowParts + (conditionBrief.isEmpty ? [] : [conditionBrief]))
                .joined(separator: " · ")
            if !lowerSummary.isEmpty {
                Text(lowerSummary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.gray500)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 150)
            }
        }
        .frame(minWidth: 112)
        .padding(.horizontal, 4)
    }

    private func placeholderSpecies(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5))
            .foregroundStyle(palette.gray400)
            .frame(width: 72, height: 68)
            .background(palette.insetSurface, in: RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous))
    }

    // MARK: - Mode 2: Molecules & Substructure

    private var moleculesContent: some View {
        ScrollView {
            if filteredMolecules.isEmpty {
                ContentUnavailableView(
                    scopedMolecules.isEmpty ? "暂无已识别的分子结构" : "没有匹配的分子",
                    systemImage: "hexagon",
                    description: Text(substructureEnabled && !query.isEmpty
                        ? "当前 SMARTS/SMILES 子结构未匹配到可计算分子。可尝试标准 SMILES 片段（如 c1ccccc1 或 C(=O)O）。"
                        : "可以调整搜索词、关闭「仅看可计算」，或在阅读器中识别分子结构。")
                )
                .padding(.horizontal, horizontalInset + WorkspaceLayoutSpec.scrollShadowBleed)
                .padding(.vertical, 56)
                .frame(maxWidth: .infinity)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: narrow ? 240 : 275, maximum: 380), spacing: 12)],
                    spacing: 12
                ) {
                    ForEach(filteredMolecules) { item in
                        moleculeCard(item)
                    }
                }
                .padding(.horizontal, horizontalInset + WorkspaceLayoutSpec.scrollShadowBleed)
                .padding(.top, 10)
                .padding(.bottom, 76)
            }
        }
        .padding(.horizontal, -WorkspaceLayoutSpec.scrollShadowBleed)
        .padding(.top, -6)
        .scrollEdgeFade(top: 24)
        .liquidScrollEdge(for: [.top, .bottom])
        .id("molecules-\(substructureEnabled)-\(computableOnly)-\(router.libraryDomain)")
    }

    private func moleculeCard(_ item: LinkedMolecule) -> some View {
        let mol = item.molecule
        let titleText = !mol.label.isEmpty ? mol.label : (mol.name?.value ?? "未标注代号")
        let chemName = mol.name?.value
        let formula = mol.computedStructure?.formula
        let mw = mol.computedStructure?.molecularWeight

        return Button {
            router.openPaper(item.paper.id, in: .molecules, document: item.source.id, item: mol.id)
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Text(titleText)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(palette.gray900)
                        .lineLimit(1)

                    if let role = mol.role, !role.isEmpty {
                        Text(role)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 7).padding(.vertical, 2.5)
                            .background(palette.accentSoft, in: Capsule(style: .continuous))
                    }

                    Spacer(minLength: 0)

                    if item.linkedReactionCount > 0 {
                        Text("⇌ \(item.linkedReactionCount)")
                            .font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(palette.amber)
                            .padding(.horizontal, 7).padding(.vertical, 2.5)
                            .background(palette.amber.chipBackground(), in: Capsule(style: .continuous))
                    }

                    ChemicalReviewBadge(state: mol.reviewState)
                }

                MoleculeSVGPlate(svg: item.preferredSVG, width: nil, height: 118)

                if let chemName, !chemName.isEmpty, chemName != titleText {
                    Text(chemName)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.gray800)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                HStack(spacing: 8) {
                    if let formula, !formula.isEmpty {
                        Text(verbatim: formula)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(palette.gray700)
                    }
                    if let mw {
                        Text(String(format: "MW %.1f", mw))
                            .font(.system(size: 11, design: .rounded)).monospacedDigit()
                            .foregroundStyle(palette.gray500)
                    }
                    Spacer(minLength: 0)
                    if let atoms = substructureMatches[item.id], substructureEnabled && !query.isEmpty {
                        Text("匹配 \(atoms) 原子")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.success)
                    } else if !item.isComputable {
                        Text("未展开/不可计算")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.gray400)
                    }
                }

                if let handling = mol.experimentalHandling?.value, !handling.isEmpty {
                    Text(handling)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.gray600)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                Divider()

                HStack(spacing: 6) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.gray400)
                    Text(item.paper.displayTitle)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.gray600)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let page = item.region?.pageIndex {
                        Text("P\(page + 1)")
                            .font(.system(size: 10.5)).monospacedDigit()
                            .foregroundStyle(palette.gray400)
                    }
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidPanel(cornerRadius: CornerRadius.section)
            .contentShape(RoundedRectangle(cornerRadius: CornerRadius.section, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("在阅读器中查看 \(titleText) 的完整分子档案与原文框选")
    }

    // MARK: - Data Loading & RDKit Substructure Search

    private func reload() async {
        let token = UUID()
        reloadID = token
        let scope = projectId
        error = ""
        defer { if token == reloadID { loading = false } }

        do {
            let list = await services.library.listPapers(projectId: scope)
            var reactions: [LinkedReaction] = []
            var molecules: [LinkedMolecule] = []

            for paper in list {
                try Task.checkCancellation()
                let chemRoot = services.library.layout.paperDir(paper.id).appendingPathComponent("chem")
                guard FileManager.default.fileExists(atPath: chemRoot.path) else { continue }

                let sources = try await services.library.sourceDocuments(paperId: paper.id)
                let revisions = try await services.library.chemistryRevisions(paperId: paper.id)

                var paperReactionLinks: [String: Int] = [:]
                var revisionByDocId: [String: ChemistryRevision] = [:]
                for rev in revisions {
                    revisionByDocId[rev.documentId] = rev
                }

                // Pass 1: aggregate reactions and molecule-reaction link counts across all sources.
                for source in sources {
                    let rev = revisionByDocId[source.id]
                    let validRev = rev?.documentRevision == source.revision ? rev : nil
                    let molLookup = Dictionary(
                        (validRev?.molecules ?? []).map { ($0.id, $0) },
                        uniquingKeysWith: { first, _ in first }
                    )

                    if let analysis = try await services.library.reactionAnalysis(paperId: paper.id, documentId: source.id),
                       analysis.documentRevision == source.revision {
                        let active = analysis.reactions.filter { $0.reviewState != .rejected }
                        for rxn in active {
                            for mid in rxn.linkedMoleculeIds {
                                paperReactionLinks[mid, default: 0] += 1
                            }
                            reactions.append(LinkedReaction(
                                paper: paper,
                                source: source,
                                reaction: rxn,
                                moleculesById: molLookup
                            ))
                        }
                    }
                }

                // Pass 2: collect molecules with complete linkedReactionCount across all sources.
                for source in sources {
                    let rev = revisionByDocId[source.id]
                    guard let validRev = rev?.documentRevision == source.revision ? rev : nil else { continue }
                    let regionMap = Dictionary(
                        validRev.evidence.map { ($0.id, $0.region) },
                        uniquingKeysWith: { first, _ in first }
                    )
                    for mol in validRev.molecules where mol.reviewState != .rejected {
                        molecules.append(LinkedMolecule(
                            paper: paper,
                            source: source,
                            molecule: mol,
                            region: regionMap[mol.evidenceId] ?? nil,
                            linkedReactionCount: paperReactionLinks[mol.id] ?? 0
                        ))
                    }
                }
            }

            guard token == reloadID, scope == projectId, !Task.isCancelled else { return }
            collection = list
            allReactions = reactions
            allMolecules = molecules
        } catch is CancellationError {
        } catch {
            if token == reloadID { self.error = error.localizedDescription }
        }
    }

    private func runSubstructureSearch() async {
        guard substructureEnabled && !query.isEmpty else {
            substructureMatches = [:]
            reactionSubstructureMatches = []
            substructureSearching = false
            substructureError = ""
            return
        }

        do {
            try await Task.sleep(for: .milliseconds(250))
        } catch {
            return
        }
        guard !Task.isCancelled else { return }

        substructureSearching = true
        substructureError = ""
        defer { substructureSearching = false }

        let engine = structureService ?? ChemicalStructureService()
        if structureService == nil { structureService = engine }

        if isMoleculesMode {
            let candidates = scopedMolecules.filter(\.isComputable)
            var matches: [String: Int] = [:]
            var firstError: Error?

            for item in candidates {
                if Task.isCancelled { return }
                do {
                    let atoms = try await engine.substructure(query, in: item.searchSmiles)
                    if !atoms.isEmpty {
                        matches[item.id] = atoms.count
                    }
                } catch {
                    if firstError == nil { firstError = error }
                }
            }

            guard !Task.isCancelled else { return }
            substructureMatches = matches
            if matches.isEmpty, let firstError {
                substructureError = "子结构检索提示：\(firstError.localizedDescription)"
            }
        } else {
            var matchedReactionIds = Set<String>()
            var firstError: Error?
            for item in scopedReactions {
                if Task.isCancelled { return }
                let participants = item.reaction.participants.filter { $0.role == .reactant || $0.role == .product }
                let pool = participants.isEmpty ? item.reaction.participants : participants
                for participant in pool {
                    guard let mid = participant.moleculeId,
                          let mol = item.moleculesById[mid],
                          let smiles = mol.computedStructure?.canonicalSmiles ?? (mol.smilesExpanded.isEmpty ? nil : mol.smilesExpanded) else { continue }
                    do {
                        let atoms = try await engine.substructure(query, in: smiles)
                        if !atoms.isEmpty {
                            matchedReactionIds.insert(item.id)
                            break
                        }
                    } catch {
                        if firstError == nil { firstError = error }
                    }
                }
            }
            guard !Task.isCancelled else { return }
            reactionSubstructureMatches = matchedReactionIds
            if matchedReactionIds.isEmpty, let firstError {
                substructureError = "子结构检索提示：\(firstError.localizedDescription)"
            }
        }
    }

    private var reactionsTableView: some View {
        ScrollView(.horizontal, showsIndicators: narrow) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    sortHeaderButton("反应 / 路线", column: .title).frame(width: 190, alignment: .leading)
                    sortHeaderButton("类型", column: .type).frame(width: 110, alignment: .leading)
                    Text("底物 → 产物").font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.gray600)
                        .frame(width: 210, alignment: .leading)
                    Text("催化剂 / 配体 / 条件").font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.gray600)
                        .frame(width: 200, alignment: .leading)
                    sortHeaderButton("产率", column: .yield).frame(width: 80, alignment: .leading)
                    sortHeaderButton("来源文献", column: .paper).frame(width: 160, alignment: .leading)
                    Text("操作").font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.gray600)
                        .frame(width: 80, alignment: .trailing)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(palette.insetSurface)

                ForEach(filteredReactions) { item in
                    Divider().overlay(palette.hairlineBorder)
                    let rxn = item.reaction
                    let reactants = rxn.participants.filter { $0.role == .reactant }.map { $0.name ?? $0.label }.joined(separator: " + ")
                    let products = rxn.participants.filter { $0.role == .product }.map { $0.name ?? $0.label }.joined(separator: " + ")
                    let arrow = rxn.direction == .retrosynthesis ? " ⟹ " : " → "
                    let equation = [reactants, products].allSatisfy({ !$0.isEmpty }) ? "\(reactants)\(arrow)\(products)" : (rxn.summary.isEmpty ? "—" : rxn.summary)
                    let cats = rxn.participants.filter { $0.role == .catalyst || $0.role == .ligand }.map { $0.name ?? $0.label }
                    let conds = rxn.conditions.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
                    let condSummary = (cats + conds).joined(separator: " · ")

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rxn.title.isEmpty ? "未命名反应" : rxn.title)
                                .font(.system(size: 12, weight: .semibold)).lineLimit(2)
                            if let step = rxn.stepOrder {
                                Text("Step \(step)" + (rxn.routeId.map { " · 路线 \($0)" } ?? ""))
                                    .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(palette.seriesColor(2))
                            }
                        }
                        .frame(width: 190, alignment: .leading)

                        Text(rxn.reactionType.isEmpty ? "—" : rxn.reactionType)
                            .font(.system(size: 11.5)).foregroundStyle(palette.amber).lineLimit(2)
                            .frame(width: 110, alignment: .leading)

                        Text(equation)
                            .font(.system(size: 11.5)).foregroundStyle(palette.gray800).lineLimit(2)
                            .frame(width: 210, alignment: .leading)

                        Text(condSummary.isEmpty ? "—" : condSummary)
                            .font(.system(size: 11.5)).foregroundStyle(palette.gray600).lineLimit(2)
                            .frame(width: 200, alignment: .leading)

                        Text(rxn.yieldText ?? "—")
                            .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                            .foregroundStyle(rxn.yieldText != nil ? palette.success : palette.gray400)
                            .frame(width: 80, alignment: .leading)

                        Button {
                            router.go(.reader(paperId: item.paper.id))
                        } label: {
                            Text(item.paper.displayTitle).font(.system(size: 11.5)).lineLimit(1)
                        }
                        .buttonStyle(.link)
                        .frame(width: 160, alignment: .leading)

                        Button("核对原文") {
                            if item.source.role == .main, let blockId = rxn.blockIds.first {
                                router.pendingCitationSource = ChatSourceRef(token: blockId, kind: .block, paperId: item.paper.id, blockId: blockId)
                            }
                            router.openPaper(item.paper.id, in: .reactions, document: item.source.id, item: rxn.id)
                        }
                        .controlSize(.small).readerAction()
                        .frame(width: 80, alignment: .trailing)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
            .frame(minWidth: 1080, alignment: .leading)
        }
        .liquidPanel(cornerRadius: CornerRadius.card)
    }

    private func sortHeaderButton(_ title: String, column: ReactionSortColumn) -> some View {
        Button {
            if sortColumn == column { sortAscending.toggle() }
            else { sortColumn = column; sortAscending = true }
        } label: {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 11, weight: .semibold))
                if sortColumn == column {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
            }
            .foregroundStyle(sortColumn == column ? palette.accent : palette.gray600)
        }
        .buttonStyle(.plain)
    }

    private func ensureReactionSvg(for item: LinkedReaction) async {
        guard let rxnSmiles = item.reaction.reactionSmiles, !rxnSmiles.isEmpty,
              reactionSvgById[item.id] == nil,
              !failedReactionSvgIds.contains(item.id) else { return }
        let engine = structureService ?? ChemicalStructureService()
        if structureService == nil { structureService = engine }
        if let svg = try? await engine.renderReactionSvg(rxnSmiles), !svg.isEmpty {
            reactionSvgById[item.id] = svg
        } else {
            failedReactionSvgIds.insert(item.id)
        }
    }

    private func exportFilteredMolecules(_ format: ChemistryExportFormat) async {
        let records = filteredMolecules.map { item in
            ChemistryExportMoleculeRecord(
                paperTitle: item.paper.displayTitle,
                paperDOI: item.paper.doi ?? "",
                pageIndex: item.region?.pageIndex,
                molecule: item.molecule
            )
        }
        do {
            try await ChemistryExporter.exportMolecules(records, format: format, defaultName: "paperico-library-molecules")
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func exportFilteredReactions(_ format: ChemistryExportFormat) async {
        let records = filteredReactions.map { item in
            ChemistryExportReactionRecord(
                paperTitle: item.paper.displayTitle,
                paperDOI: item.paper.doi ?? "",
                reaction: item.reaction
            )
        }
        do {
            try await ChemistryExporter.exportReactions(records, format: format, defaultName: "paperico-library-reactions")
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func domainColor(for domain: String) -> Color {
        palette.seriesColor(domains.prefix(6).firstIndex(of: domain) ?? -1)
    }
}

// MARK: - Molecule SVG Plate

private struct MoleculeSVGPlate: View {
    @Environment(\.palette) private var palette
    let svg: String?
    let width: CGFloat?
    let height: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous)
        Group {
            if let svg, !svg.isEmpty, let image = NSImage(data: Data(svg.utf8)) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(6)
                    .frame(maxWidth: width == nil ? .infinity : nil)
                    .frame(width: width, height: height)
                    .background(shape.fill(Color.white.opacity(palette.dark ? 0.94 : 1)))
                    .overlay(shape.strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
                    .clipShape(shape)
            } else {
                VStack(spacing: 4) {
                    Image(systemName: "hexagon")
                        .font(.system(size: min(22, height * 0.28)))
                        .foregroundStyle(palette.gray400)
                }
                .frame(maxWidth: width == nil ? .infinity : nil)
                .frame(width: width, height: height)
                .background(shape.fill(palette.insetSurface))
                .overlay(shape.strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
            }
        }
    }
}
