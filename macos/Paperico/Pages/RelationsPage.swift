import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Project-wide literature relations landscape: overview distribution,
/// clustered component graph, and evidence-backed relation list.
struct RelationsPage: View {
    let domains: [String]
    var horizontalInset: CGFloat = 0
    var topBarLeadingInset: CGFloat = 0
    var canvasSafeLeading: CGFloat = 0
    var isCompactWindow: Bool = false
    @Environment(\.palette) private var palette
    @Environment(\.containerWidth) private var containerWidth
    @Environment(\.trafficLightClearance) private var trafficLightClearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppServices.self) private var services
    @Environment(PapersStore.self) private var store
    @Environment(SettingsStore.self) private var settings
    @Environment(Router.self) private var router

    @State private var collection: [PaperListItem] = []
    @State private var relations: [LiteratureRelation] = []
    @State private var chemStats: [String: PaperChemStat] = [:]
    @State private var searchCorpus: [String: String] = [:]
    @State private var selectedYear: YearFilter?
    @State private var showRejected = false
    @State private var inferring = false
    @State private var inferProgress = ""
    @State private var loading = true
    @State private var error = ""
    @State private var notice = ""
    @State private var reloadID = UUID()
    @State private var overlayExpanded = false
    @State private var sideDrawerFraction: CGFloat = 0.64
    @State private var narrowSheetFraction: CGFloat = 0.44
    @State private var zoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero

    private struct PaperChemStat: Sendable {
        let moleculeCount: Int
        let reactionCount: Int
        let parsedChem: Bool
    }

    private enum YearFilter: Hashable {
        case year(Int)
        case unknown
    }

    private var projectId: String? { store.filter.projectId }
    private var selectedPaperId: String? { router.relationFocus }
    private var mode: String { router.relationMode == "list" ? "list" : "graph" }
    private var narrow: Bool { containerWidth < WorkspaceLayoutSpec.contentBreakpoint }
    private var query: String { router.relationSearch.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Papers filtered by active domain tag.
    private var domainScopedPapers: [PaperListItem] {
        router.libraryDomain.isEmpty ? collection : collection.filter { $0.domainTags.contains(router.libraryDomain) }
    }

    /// Papers filtered only by optional year chip, preserving all domain choices inside the menu.
    private var yearScopedCollection: [PaperListItem] {
        guard let selectedYear else { return collection }
        switch selectedYear {
        case .year(let y): return collection.filter { $0.year == y }
        case .unknown: return collection.filter { $0.year == nil }
        }
    }

    /// Papers further scoped by optional year filter chip.
    private var papers: [PaperListItem] {
        guard let selectedYear else { return domainScopedPapers }
        switch selectedYear {
        case .year(let y): return domainScopedPapers.filter { $0.year == y }
        case .unknown: return domainScopedPapers.filter { $0.year == nil }
        }
    }

    private var paperIDs: Set<String> { Set(papers.map(\.id)) }
    private var focal: PaperListItem? { papers.first { $0.id == selectedPaperId } }

    /// Relations inside the active paper scope (before relation-kind filter, for legend counts).
    private var scopeRelations: [LiteratureRelation] {
        let ids = paperIDs
        return relations.filter {
            ids.contains($0.fromPaperId) && ids.contains($0.toPaperId) && (showRejected || $0.reviewState != .rejected)
        }
    }

    private var visibleRelations: [LiteratureRelation] {
        scopeRelations.filter { router.relationKind == "all" || $0.kind.rawValue == router.relationKind }
    }

    private var names: [String: String] {
        Dictionary(uniqueKeysWithValues: papers.map { ($0.id, $0.displayTitle) })
    }

    private func paperMatchesQuery(_ paper: PaperListItem) -> Bool {
        guard !query.isEmpty else { return true }
        if paper.displayTitle.localizedStandardContains(query) || paper.titleZh.localizedStandardContains(query) {
            return true
        }
        return searchCorpus[paper.id]?.localizedStandardContains(query) ?? false
    }

    private var filteredRelations: [LiteratureRelation] {
        guard !query.isEmpty else { return visibleRelations }
        let paperLookup = Dictionary(uniqueKeysWithValues: papers.map { ($0.id, $0) })
        return visibleRelations.filter { edge in
            if edge.explanation.localizedStandardContains(query) { return true }
            if let fromPaper = paperLookup[edge.fromPaperId], paperMatchesQuery(fromPaper) { return true }
            if let toPaper = paperLookup[edge.toPaperId], paperMatchesQuery(toPaper) { return true }
            return false
        }
    }

    private var connectedPaperIDs: Set<String> {
        var ids = Set<String>()
        for edge in visibleRelations {
            ids.insert(edge.fromPaperId)
            ids.insert(edge.toPaperId)
        }
        return ids
    }

    private var totalMolecules: Int {
        papers.reduce(0) { $0 + (chemStats[$1.id]?.moleculeCount ?? 0) }
    }

    private var totalReactions: Int {
        papers.reduce(0) { $0 + (chemStats[$1.id]?.reactionCount ?? 0) }
    }

    private var parsedChemCount: Int {
        papers.filter { chemStats[$0.id]?.parsedChem == true }.count
    }

    private var isolatedCount: Int {
        let connected = connectedPaperIDs
        return papers.filter { !connected.contains($0.id) }.count
    }

    var body: some View {
        GeometryReader { geo in
            let outer = WorkspaceLayoutSpec.outerMargin
            let topBarY = outer + WorkspaceLayoutSpec.topBarOffset(trafficLightClearance: trafficLightClearance)
            let topBarBottom = topBarY + ControlSpec.height
            let leadingEdge = canvasSafeLeading + horizontalInset
            let trailingEdge = outer + horizontalInset
            let usableWidth = max(0, geo.size.width - leadingEdge - trailingEdge)
            let useSideOverlay = usableWidth >= 600
            let sideOverlayWidth: CGFloat = min(360, max(310, usableWidth * 0.38))
            let navRightEdge: CGFloat = outer + (isCompactWindow ? WorkspaceLayoutSpec.railWidth : WorkspaceLayoutSpec.expandedSidebarWidth)
            let bottomSheetClearsNav = leadingEdge >= navRightEdge + WorkspaceLayoutSpec.columnGap
            let bottomSheetBottomPad = bottomSheetClearsNav ? outer : (outer + WorkspaceLayoutSpec.navBarHeight + WorkspaceLayoutSpec.columnGap)

            let hudHeight: CGFloat = 32
            let hudTopY = topBarBottom + 8
            let hudBottom = hudTopY + hudHeight
            let maxSideHeight = max(240, geo.size.height - topBarBottom - 12 - outer)
            let maxNarrowHeight = max(220, geo.size.height - hudBottom - 12 - bottomSheetBottomPad)
            let activeMaxHeight = useSideOverlay ? maxSideHeight : maxNarrowHeight
            let minDrawerHeight: CGFloat = useSideOverlay ? 210 : 180
            let activeFraction = useSideOverlay ? sideDrawerFraction : narrowSheetFraction
            let baseDrawerHeight = min(activeMaxHeight, max(minDrawerHeight, activeMaxHeight * activeFraction))
            let drawerWidth: CGFloat = useSideOverlay ? sideOverlayWidth : usableWidth
            let drawerBottomPad: CGFloat = useSideOverlay ? outer : bottomSheetBottomPad
            let drawerTopY = geo.size.height - drawerBottomPad - baseDrawerHeight
            let drawerReachesHudRow = useSideOverlay && overlayExpanded && drawerTopY < (hudBottom + 10)
            let hudTrailing = drawerReachesHudRow ? (sideOverlayWidth + trailingEdge + 10) : trailingEdge
            let bannerTrailing = (useSideOverlay && overlayExpanded && drawerTopY < (hudBottom + 56))
                ? (sideOverlayWidth + trailingEdge + 10)
                : trailingEdge

            let mapSafeInsets = EdgeInsets(
                top: hudBottom + 16,
                leading: leadingEdge,
                bottom: outer + (!useSideOverlay && overlayExpanded ? baseDrawerHeight + bottomSheetBottomPad + 12 : 16),
                trailing: trailingEdge + 6
            )

            let excludedDrawerRect: CGRect? = overlayExpanded
                ? CGRect(
                    x: geo.size.width - trailingEdge - drawerWidth,
                    y: geo.size.height - drawerBottomPad - baseDrawerHeight,
                    width: drawerWidth,
                    height: baseDrawerHeight
                )
                : nil

            ZStack(alignment: .topLeading) {
                Group {
                    if loading {
                        ProgressView("正在整理文献关系全景…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.leading, canvasSafeLeading)
                    } else if papers.isEmpty {
                        ContentUnavailableView(
                            collection.isEmpty ? "文献集为空" : "当前筛选下暂无文献",
                            systemImage: "books.vertical",
                            description: Text(collection.isEmpty ? "导入论文后可在此查看全集关系全景。" : "可以清除领域、年份或关系类型筛选。")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.leading, canvasSafeLeading)
                    } else {
                        ProjectLandscapeGraph(
                            papers: papers,
                            relations: filteredRelations,
                            chemStats: Dictionary(uniqueKeysWithValues: papers.map {
                                let s = chemStats[$0.id]
                                return ($0.id, (s?.moleculeCount ?? 0, s?.reactionCount ?? 0))
                            }),
                            domains: domains,
                            focusedPaperId: selectedPaperId,
                            highlightedPaperIds: query.isEmpty ? nil : Set(papers.filter(paperMatchesQuery).map(\.id)),
                            safeInsets: mapSafeInsets,
                            topDragExclusionHeight: topBarBottom,
                            excludedLeadingWidth: canvasSafeLeading,
                            excludedDrawerRect: excludedDrawerRect,
                            zoomScale: $zoomScale,
                            panOffset: $panOffset,
                            kindColor: kindColor,
                            onFocus: focus,
                            onClearFocus: clearFocus,
                            onOpenPaper: { router.go(.reader(paperId: $0)) }
                        )
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .zIndex(0)

                if !loading && !papers.isEmpty {
                    Group {
                        if overlayExpanded {
                            RelationsOverlayDrawer(
                                isSideMode: useSideOverlay,
                                drawerWidth: drawerWidth,
                                maxHeight: activeMaxHeight,
                                minHeight: minDrawerHeight,
                                trailingEdge: trailingEdge,
                                bottomPadding: drawerBottomPad,
                                headerTitle: mode == "list" ? "关系清单 · \(filteredRelations.count)" : (focal != nil ? "焦点详情" : "文献关联"),
                                showOpenReader: mode == "graph" && focal != nil,
                                onOpenReader: {
                                    if let focal { router.go(.reader(paperId: focal.id)) }
                                },
                                scrollIdentity: mode == "list" ? "overlay-list-\(router.relationKind)-\(router.libraryDomain)" : "overlay-focus-\(selectedPaperId ?? "none")",
                                sideDrawerFraction: $sideDrawerFraction,
                                narrowSheetFraction: $narrowSheetFraction,
                                overlayExpanded: $overlayExpanded
                            ) {
                                if mode == "list" {
                                    relationsList
                                } else if let focal {
                                    focusedPaperDetailContent(focal)
                                } else if let first = papers.first {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text("点击地图中的任意论文节点，即可在此查看其化学统计、研究要点及所有双向关联证据。")
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                        Button("聚焦首篇") { focus(first.id) }
                                            .buttonStyle(.link)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        } else if mode == "list" || focal != nil {
                            Button {
                                withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
                                    overlayExpanded = true
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: mode == "list" ? Ic.listBullet : "sidebar.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(palette.accent)
                                    Text(reopenOverlayTitle)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(palette.gray700)
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 34)
                                .contentShape(Capsule(style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .liquidTool()
                            .environment(\.floatingSurface, true)
                            .help("展开\(reopenOverlayTitle)")
                            .padding(.trailing, trailingEdge)
                            .padding(.bottom, drawerBottomPad)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .transition(.opacity)
                        }
                    }
                    .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: overlayExpanded)
                    .zIndex(2)
                }

                VStack(alignment: .leading, spacing: 8) {
                    toolbar
                        .padding(.leading, leadingEdge)
                        .padding(.trailing, trailingEdge)

                    if !loading && !papers.isEmpty {
                        HStack(spacing: 6) {
                            bottomSummaryHud
                            zoomControls
                        }
                        .padding(.leading, leadingEdge)
                        .padding(.trailing, hudTrailing)
                        .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: drawerReachesHudRow)
                    }

                    if hasBannerContent {
                        VStack(alignment: .leading, spacing: 6) {
                            activeFilterPills
                            if inferring && !inferProgress.isEmpty {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text(inferProgress).font(.system(size: 12)).foregroundStyle(palette.gray700).lineLimit(1)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .liquidInset(cornerRadius: CornerRadius.inset, tint: palette.accentFaint)
                            }
                            if !notice.isEmpty {
                                HStack(spacing: 8) {
                                    Image(systemName: "info.circle").foregroundStyle(palette.accent)
                                    Text(notice).font(.callout).foregroundStyle(palette.gray700)
                                    Spacer(minLength: 0)
                                    Button("关闭") { notice = "" }.font(.caption).buttonStyle(.link)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .liquidInset(cornerRadius: CornerRadius.inset)
                            }
                            if !error.isEmpty {
                                Text(error).font(.callout).foregroundStyle(palette.danger).textSelection(.enabled)
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .liquidInset(cornerRadius: CornerRadius.inset)
                            }
                        }
                        .padding(.leading, leadingEdge)
                        .padding(.trailing, bannerTrailing)
                    }
                }
                .padding(.top, topBarY)
                .frame(width: geo.size.width, alignment: .topLeading)
                .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: canvasSafeLeading)
                .environment(\.floatingSurface, true)
                .zIndex(3)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .task(id: projectId) {
            loading = true
            notice = ""
            overlayExpanded = mode == "list" || router.relationFocus != nil
            await reload()
        }
        .onChange(of: mode) { _, nextMode in
            notice = ""
            if nextMode == "list" {
                withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
                    overlayExpanded = true
                }
            }
        }
        .onChange(of: router.libraryDomain) { _, _ in reconcileScope() }
        .onChange(of: selectedYear) { _, _ in reconcileScope() }
        .onChange(of: services.chemistry.changeVersion) { _, _ in Task { await reload() } }
        .onChange(of: store.papers.map(\.id)) { _, _ in Task { await reload() } }
    }

    // MARK: - Toolbar & Overview

    private var hasBannerContent: Bool {
        router.relationKind != "all"
            || !router.libraryDomain.isEmpty
            || selectedYear != nil
            || (inferring && !inferProgress.isEmpty)
            || !notice.isEmpty
            || !error.isEmpty
    }

    private var toolbar: some View {
        @Bindable var state = router
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                ResearchSearch(
                    text: $state.relationSearch,
                    prompt: narrow ? "搜索文献关系" : "搜索文献关系或关联依据"
                )
                .frame(minWidth: 110, maxWidth: .infinity)
                relationKindMenu
                domainYearFilterMenu
                relationViewModeSwitcher
                relationsMoreMenu
            }
            .padding(.leading, topBarLeadingInset)
            .frame(minHeight: ControlSpec.height)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Spacer(minLength: topBarLeadingInset)
                    relationViewModeSwitcher
                    relationsMoreMenu
                }
                .frame(minHeight: ControlSpec.height)
                HStack(spacing: 6) {
                    ResearchSearch(
                        text: $state.relationSearch,
                        prompt: narrow ? "搜索文献关系" : "搜索文献关系或关联依据"
                    )
                    relationKindMenu
                    domainYearFilterMenu
                }
            }
        }
        .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: topBarLeadingInset)
    }

    private var relationViewModeSwitcher: some View {
        @Bindable var state = router
        return SlidingChoice(
            selection: $state.relationMode,
            options: [("graph", "关系全景"), ("list", "关系清单")],
            icons: ["graph": "map", "list": Ic.listBullet]
        )
        .frame(width: 78)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("浏览方式")
    }

    private var relationKindMenu: some View {
        @Bindable var state = router
        let kindCounts = Dictionary(grouping: scopeRelations, by: \.kind).mapValues(\.count)
        let selectedKind = LiteratureRelation.Kind(rawValue: router.relationKind)
        let activeColor = selectedKind.map(kindColor) ?? palette.accent
        let isActive = router.relationKind != "all"

        return Menu {
            Picker("筛选关系类型", selection: $state.relationKind) {
                menuDotLabel("全部联系 (\(scopeRelations.count))", color: palette.gray500)
                    .tag("all")
                ForEach(orderedKinds, id: \.self) { kind in
                    menuDotLabel("\(kind.label) (\(kindCounts[kind] ?? 0))", color: kindColor(kind))
                        .tag(kind.rawValue)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image.ic(Ic.listFilter)
                .font(.system(size: ControlSpec.iconSize, weight: .medium))
                .foregroundStyle(isActive ? activeColor : palette.gray600)
                .frame(width: ControlSpec.height, height: ControlSpec.height)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .contentShape(.focusEffect, Circle())
        .liquidTool(tint: isActive ? activeColor.opacity(palette.dark ? 0.22 : 0.14) : nil)
        .help(selectedKind.map { "联系类型：\($0.label)" } ?? "筛选关系类型")
        .accessibilityLabel("筛选关系类型")
    }

    private var domainYearFilterMenu: some View {
        @Bindable var state = router
        let domainEntries = domainDistribution
        let yearEntries = yearDistribution
        let hasDomain = !router.libraryDomain.isEmpty
        let hasYear = selectedYear != nil
        let isActive = hasDomain || hasYear
        let activeColor = hasDomain ? domainColor(for: router.libraryDomain) : palette.accent

        return Menu {
            Picker("研究领域", selection: $state.libraryDomain) {
                Text("全部领域").tag("")
                ForEach(domainEntries, id: \.0) { domain, count in
                    menuDotLabel("\(domain) (\(count))", color: domainColor(for: domain))
                        .tag(domain)
                }
            }
            .pickerStyle(.inline)

            if !yearEntries.isEmpty {
                Divider()
                Picker("发表年份", selection: $selectedYear) {
                    Text("全部年份").tag(YearFilter?.none)
                    ForEach(yearEntries, id: \.filter) { entry in
                        Text("\(entry.label) (\(entry.count))").tag(Optional(entry.filter))
                    }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Image.ic(Ic.tag)
                .font(.system(size: ControlSpec.iconSize, weight: .medium))
                .foregroundStyle(isActive ? activeColor : palette.gray600)
                .frame(width: ControlSpec.height, height: ControlSpec.height)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .contentShape(.focusEffect, Circle())
        .liquidTool(tint: isActive ? activeColor.opacity(palette.dark ? 0.22 : 0.14) : nil)
        .help(hasDomain ? "研究领域：\(router.libraryDomain)" : "筛选领域与年份")
        .accessibilityLabel("筛选领域与年份")
    }

    @ViewBuilder
    private func menuDotLabel(_ title: String, color: Color) -> some View {
        #if os(macOS)
        Label {
            Text(title)
        } icon: {
            Image(nsImage: MenuDotImage.dot(color: color))
        }
        #else
        Label {
            Text(title)
        } icon: {
            Image(systemName: "circle.fill")
                .foregroundStyle(color)
        }
        #endif
    }

    private var relationsMoreMenu: some View {
        Menu {
            Button(inferring ? "正在分析全集上下游…" : "分析全集上下游", systemImage: Ic.sparkles) {
                Task { await inferAllRelations() }
            }
            .disabled(inferring || papers.count < 2)
            Divider()
            Button("刷新") { Task { await reload() } }
            Toggle("显示已驳回联系", isOn: $showRejected)
            if !router.libraryDomain.isEmpty || selectedYear != nil || router.relationKind != "all" || !query.isEmpty {
                Divider()
                Button("清除全部筛选") {
                    router.libraryDomain = ""
                    router.relationKind = "all"
                    router.relationSearch = ""
                    selectedYear = nil
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: ControlSpec.iconSize, weight: .medium))
                .foregroundStyle(palette.gray600)
                .frame(width: ControlSpec.height, height: ControlSpec.height)
                .contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .contentShape(.focusEffect, Circle())
        .liquidTool()
        .help("更多操作").accessibilityLabel("更多操作")
    }

    @ViewBuilder
    private var activeFilterPills: some View {
        if router.relationKind != "all" || !router.libraryDomain.isEmpty || selectedYear != nil {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let kind = LiteratureRelation.Kind(rawValue: router.relationKind) {
                        let color = kindColor(kind)
                        dismissibleFilterPill(label: kind.label, color: color) {
                            router.relationKind = "all"
                        }
                    }
                    if !router.libraryDomain.isEmpty {
                        let color = domainColor(for: router.libraryDomain)
                        dismissibleFilterPill(label: router.libraryDomain, color: color) {
                            router.libraryDomain = ""
                        }
                    }
                    if let selectedYear {
                        let yearLabel = switch selectedYear {
                        case .year(let y): "\(y) 年"
                        case .unknown: "年份未知"
                        }
                        dismissibleFilterPill(label: yearLabel, color: palette.accent) {
                            self.selectedYear = nil
                        }
                    }
                }
            }
        }
    }

    private func dismissibleFilterPill(label: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 6.5, height: 6.5)
                Text(label).lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(color.opacity(0.8))
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .liquidTool(tint: color.opacity(palette.dark ? 0.20 : 0.12))
    }

    private var domainDistribution: [(String, Int)] {
        let tags = yearScopedCollection.flatMap { Set($0.domainTags) }
        let grouped = Dictionary(grouping: tags, by: { $0 }).mapValues(\.count)
        let ordered = domains.compactMap { dom -> (String, Int)? in
            guard let count = grouped[dom], count > 0 else { return nil }
            return (dom, count)
        }
        let extra = grouped.filter { !domains.contains($0.key) }.sorted { $0.value > $1.value }
        return ordered + extra
    }

    private struct YearEntry: Hashable {
        let filter: YearFilter
        let label: String
        let count: Int
    }

    private var yearDistribution: [YearEntry] {
        var counts: [Int: Int] = [:]
        var unknown = 0
        for paper in domainScopedPapers {
            if let year = paper.year { counts[year, default: 0] += 1 }
            else { unknown += 1 }
        }
        var entries = counts.keys.sorted(by: >).map { year in
            YearEntry(filter: .year(year), label: String(year), count: counts[year] ?? 0)
        }
        if unknown > 0 {
            entries.append(YearEntry(filter: .unknown, label: "年份未知", count: unknown))
        }
        return entries
    }

    private var bottomSummaryHud: some View {
        ViewThatFits(in: .horizontal) {
            summaryHudContent(compact: false)
            summaryHudContent(compact: true)
        }
        .frame(height: 32)
        .liquidTool()
        .help("已化学解析 \(parsedChemCount)/\(papers.count) 篇 · 待关联 \(isolatedCount) 篇")
    }

    private func summaryHudContent(compact: Bool) -> some View {
        HStack(spacing: 8) {
            Text("\(papers.count) 篇").fixedSize()
            hudDot
            Text("\(filteredRelations.count) 联系").foregroundStyle(palette.accent).fixedSize()
            if !compact {
                hudDot
                Text("\(totalMolecules) 分子").foregroundStyle(palette.success).fixedSize()
                hudDot
                Text("\(totalReactions) 反应").foregroundStyle(palette.amber).fixedSize()
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(palette.gray700)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 12)
    }

    private var hudDot: some View {
        Text("·").foregroundStyle(palette.gray400)
    }

    private var zoomControls: some View {
        let activeZoom = min(2.2, max(0.65, zoomScale))
        return HStack(spacing: 2) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { zoomScale = max(0.65, zoomScale - 0.2) }
            } label: {
                Image(systemName: "minus").font(.system(size: 11, weight: .semibold)).frame(width: 26, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("缩小图谱")

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    zoomScale = 1.0
                    panOffset = .zero
                }
            } label: {
                Text("\(Int((activeZoom * 100).rounded()))%")
                    .font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .frame(minWidth: 38).frame(height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("重置视角")

            Button {
                withAnimation(.easeInOut(duration: 0.15)) { zoomScale = min(2.2, zoomScale + 0.2) }
            } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 26, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("放大图谱")
        }
        .foregroundStyle(palette.gray700)
        .padding(.horizontal, 5)
        .frame(height: 32)
        .liquidTool()
    }

    private var reopenOverlayTitle: String {
        if mode == "list" {
            return "关系清单 · \(filteredRelations.count)"
        }
        return focal != nil ? "焦点详情" : "查看关联"
    }

    private func focusedPaperDetailContent(_ paper: PaperListItem) -> some View {
        let stat = chemStats[paper.id] ?? PaperChemStat(moleculeCount: 0, reactionCount: 0, parsedChem: false)
        let incident = filteredRelations.filter { $0.fromPaperId == paper.id || $0.toPaperId == paper.id }
        let groupedByKind = Dictionary(grouping: incident, by: \.kind)

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(paper.displayTitle)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(palette.gray900)
                    .fixedSize(horizontal: false, vertical: true)
                if !paper.titleZh.isEmpty && paper.titleZh != paper.displayTitle {
                    Text(paper.titleZh)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Year / Domain / Molecule / Reaction Pills
            FlowChips(spacing: 6) {
                if let year = paper.year {
                    metaPill(icon: "calendar", text: "\(year) 年", color: palette.gray600)
                }
                if !paper.venue.isEmpty {
                    metaPill(icon: "building.columns", text: paper.venue, color: palette.gray600)
                }
                ForEach(paper.domainTags, id: \.self) { tag in
                    let color = domainColor(for: tag)
                    Button {
                        router.libraryDomain = router.libraryDomain == tag ? "" : tag
                    } label: {
                        HStack(spacing: 4) {
                            Circle().fill(color).frame(width: 6, height: 6)
                            Text(tag)
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(color)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(color.chipBackground(), in: Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    router.openPaper(paper.id, in: .molecules)
                } label: {
                    metaPill(icon: "hexagon", text: "\(stat.moleculeCount) 分子", color: palette.success)
                }
                .buttonStyle(.plain)
                .help("在阅读器中查看该论文的分子档案")

                Button {
                    router.openPaper(paper.id, in: .reactions)
                } label: {
                    metaPill(icon: "arrow.left.arrow.right", text: "\(stat.reactionCount) 反应", color: palette.amber)
                }
                .buttonStyle(.plain)
                .help("在阅读器中查看该论文的化学反应")
            }

            if !paper.tldr.isEmpty {
                Text(paper.tldr)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.gray700)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Text("关联关系 · \(incident.count) 条")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if incident.isEmpty && papers.count >= 2 {
                    Button("分析全集上下游", systemImage: Ic.sparkles) {
                        Task { await inferAllRelations() }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .disabled(inferring)
                }
            }

            if incident.isEmpty {
                Text("当前筛选下该论文暂无关联边。可以切换关系类型、显示已驳回联系，或运行「分析全集上下游」。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(orderedKinds, id: \.self) { kind in
                    if let edges = groupedByKind[kind], !edges.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Circle().fill(kindColor(kind)).frame(width: 8, height: 8)
                                Text(kind.label)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(kindColor(kind))
                                Text("\(edges.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.top, 2)

                            ForEach(edges) { edge in
                                incidentEdgeRow(edge, focalPaperId: paper.id)
                            }
                        }
                    }
                }
            }
        }
    }

    private func incidentEdgeRow(_ edge: LiteratureRelation, focalPaperId: String) -> some View {
        let peerId = edge.counterpart(of: focalPaperId) ?? edge.toPaperId
        let peerTitle = names[peerId] ?? "未知论文"
        let kindTint = kindColor(edge.kind)
        let directionText: String = {
            if edge.kind == .upstream {
                return edge.fromPaperId == focalPaperId ? "本篇 → 下游" : "上游 → 本篇"
            }
            return "双向关联"
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text(directionText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(kindTint)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(kindTint.chipBackground(), in: Capsule(style: .continuous))

                if edge.inferred {
                    Text("模型推断")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.gray500)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(palette.insetSurface, in: Capsule(style: .continuous))
                }

                Spacer(minLength: 4)

                reviewStatusMenu(edge)
            }

            Button {
                focus(peerId)
            } label: {
                Text(peerTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.gray900)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .help("在图谱中聚焦：\(peerTitle)")

            Text(edge.explanation)
                .font(.system(size: 12))
                .foregroundStyle(palette.gray600)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            FlowChips(spacing: 6) {
                evidenceButton(label: "证据 A", paperId: edge.fromPaperId, blockIds: edge.fromBlockIds)
                evidenceButton(label: "证据 B", paperId: edge.toPaperId, blockIds: edge.toBlockIds)
                Button {
                    router.go(.reader(paperId: peerId))
                } label: {
                    Label("打开论文", systemImage: Ic.bookOpen)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                }
                .controlSize(.small)
                .readerAction()
                .help("在阅读器中打开：\(peerTitle)")
            }
        }
        .padding(12)
        .liquidInset(cornerRadius: CornerRadius.inset)
    }

    // MARK: - View 2: Relations List

    private var relationsList: some View {
        let edges = filteredRelations
        let titles = names
        return LazyVStack(alignment: .leading, spacing: 10) {
            if edges.isEmpty {
                ContentUnavailableView {
                    Label("暂无匹配的文献联系", systemImage: "point.3.connected.trianglepath.dotted")
                } description: {
                    Text("可以调整关系类型、搜索词，或运行「分析全集上下游」。")
                } actions: {
                    if papers.count >= 2 {
                        Button("分析全集上下游", systemImage: Ic.sparkles) {
                            Task { await inferAllRelations() }
                        }
                        .controlSize(.small)
                        .readerAction()
                        .disabled(inferring)
                    }
                }
                .padding(.vertical, 48)
                .frame(maxWidth: .infinity)
            }
            ForEach(edges) { edge in
                let kindTint = kindColor(edge.kind)
                let fromTitle = titles[edge.fromPaperId] ?? "未知论文"
                let toTitle = titles[edge.toPaperId] ?? "未知论文"

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        HStack(spacing: 5) {
                            Circle().fill(kindTint).frame(width: 7, height: 7)
                            Text(edge.kind.label)
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(kindTint)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 3.5)
                        .background(kindTint.chipBackground(), in: Capsule(style: .continuous))

                        Text(edge.kind == .upstream ? "A → B" : "A ↔ B")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(palette.gray600)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(palette.insetSurface, in: Capsule(style: .continuous))

                        if edge.inferred {
                            Text("模型推断")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(palette.gray500)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(palette.insetSurface, in: Capsule(style: .continuous))
                        }

                        Spacer(minLength: 4)

                        reviewStatusMenu(edge)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        paperEndpointRow(tag: "A", title: fromTitle, paperId: edge.fromPaperId, accent: kindTint)
                        paperEndpointRow(tag: "B", title: toTitle, paperId: edge.toPaperId, accent: kindTint)
                    }

                    Text(edge.explanation)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.gray700)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)

                    FlowChips(spacing: 6) {
                        evidenceButton(label: "证据 A", paperId: edge.fromPaperId, blockIds: edge.fromBlockIds)
                        evidenceButton(label: "证据 B", paperId: edge.toPaperId, blockIds: edge.toBlockIds)
                        Button {
                            router.relationFocus = edge.fromPaperId
                            router.relationMode = "graph"
                            withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
                                overlayExpanded = true
                            }
                        } label: {
                            Label("全景定位", systemImage: "scope")
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .controlSize(.small)
                        .readerAction()
                        .help("在全景图谱中定位此关联")
                    }
                }
                .padding(12)
                .liquidInset(cornerRadius: CornerRadius.inset)
            }
        }
    }

    private func paperEndpointRow(tag: String, title: String, paperId: String, accent: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(tag)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(accent)
                .frame(width: 18, height: 18)
                .background(accent.chipBackground(), in: Circle())
            Button {
                router.go(.reader(paperId: paperId))
            } label: {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.gray900)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
            }
            .buttonStyle(.plain)
            .help("在阅读器中打开：\(title)")
        }
    }

    private func evidenceButton(label: String, paperId: String, blockIds: [String]) -> some View {
        let text = blockIds.isEmpty ? "\(label) · 打开全文" : "\(label) (\(blockIds.count))"
        return Button {
            openEvidence(paperId: paperId, blockIds: blockIds)
        } label: {
            Label(text, systemImage: blockIds.isEmpty ? "doc.text" : "scope")
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .fixedSize()
        }
        .controlSize(.small)
        .readerAction()
        .help(names[paperId] ?? "")
    }

    private func reviewStatusMenu(_ edge: LiteratureRelation) -> some View {
        Menu {
            ForEach([ChemicalReviewState.unreviewed, .accepted, .rejected], id: \.self) { state in
                Button(state.label) { Task { await review(edge, state: state) } }
            }
        } label: {
            ChemicalReviewBadge(state: edge.reviewState)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("更改核对状态")
    }

    private func metaPill(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 10.5))
            Text(text).lineLimit(1)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(color)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(color.chipBackground(), in: Capsule(style: .continuous))
    }

    // MARK: - Colors & Ordering

    private var orderedKinds: [LiteratureRelation.Kind] {
        [.molecule, .reaction, .method, .domain, .upstream]
    }

    private func kindColor(_ kind: LiteratureRelation.Kind) -> Color {
        switch kind {
        case .molecule: return palette.success
        case .reaction: return palette.amber
        case .method: return palette.accent
        case .domain: return palette.seriesColor(1)
        case .upstream: return palette.seriesColor(2)
        }
    }

    private func domainColor(for domain: String) -> Color {
        palette.seriesColor(domains.prefix(6).firstIndex(of: domain) ?? -1)
    }

    // MARK: - Actions & Data Loading

    private func focus(_ id: String) {
        router.relationFocus = id
        notice = ""
        withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
            overlayExpanded = true
        }
    }

    private func clearFocus() {
        guard router.relationFocus != nil || overlayExpanded else { return }
        withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
            router.relationFocus = nil
            if mode != "list" {
                overlayExpanded = false
            }
        }
    }

    private func reconcileScope() {
        if let selectedPaperId, !paperIDs.contains(selectedPaperId) {
            router.relationFocus = nil
            if mode != "list" {
                overlayExpanded = false
            }
        }
    }

    private func reload() async {
        let token = UUID()
        reloadID = token
        let scope = projectId
        error = ""
        defer { if token == reloadID { loading = false } }
        do {
            let list = await services.library.listPapers(projectId: scope)
            let edges = try await services.library.literatureRelations(projectId: scope)
            var stats: [String: PaperChemStat] = [:]
            var corpus: [String: String] = [:]

            for paper in list {
                try Task.checkCancellation()
                let sources = (try? await services.library.sourceDocuments(paperId: paper.id)) ?? []
                let revisions = (try? await services.library.chemistryRevisions(paperId: paper.id)) ?? []
                let activeMolecules = revisions.flatMap(\.molecules).filter { $0.reviewState != .rejected }

                var activeReactions: [ChemicalReaction] = []
                for source in sources {
                    if let analysis = try? await services.library.reactionAnalysis(paperId: paper.id, documentId: source.id),
                       analysis.documentRevision == source.revision {
                        activeReactions += analysis.reactions.filter { $0.reviewState != .rejected }
                    }
                }

                stats[paper.id] = PaperChemStat(
                    moleculeCount: activeMolecules.count,
                    reactionCount: activeReactions.count,
                    parsedChem: !revisions.isEmpty
                )

                var terms: [String] = [paper.displayTitle, paper.titleZh, paper.venue, paper.tldr] + paper.domainTags + paper.authors
                terms += activeMolecules.map(ReadingIndex.fields)
                terms += activeReactions.map(ReadingIndex.fields)
                corpus[paper.id] = terms.filter { !$0.isEmpty }.joined(separator: " ")
            }

            guard token == reloadID, scope == projectId, !Task.isCancelled else { return }
            collection = list
            relations = edges
            chemStats = stats
            searchCorpus = corpus
            reconcileScope()
        } catch is CancellationError {
        } catch {
            if token == reloadID { self.error = error.localizedDescription }
        }
    }

    private func inferAllRelations() async {
        let targetPapers = papers
        guard !inferring, targetPapers.count >= 2 else { return }
        let scope = projectId
        inferring = true
        error = ""
        notice = ""
        defer {
            inferring = false
            inferProgress = ""
        }
        do {
            if settings.credentialsNeedAuthorization {
                await settings.readSavedCredentials(allowInteraction: true)
            }
            var details: [PaperDetail] = []
            var summaries: [String: String] = [:]
            for (idx, item) in targetPapers.enumerated() {
                try Task.checkCancellation()
                inferProgress = "正在读取文献与化学摘要（\(idx + 1)/\(targetPapers.count)）…"
                let detail = try await services.library.paperDetail(id: item.id, markOpened: false)
                details.append(detail)
                if let summary = try? await services.library.chemistryContext(paperId: item.id, budget: 600),
                   !summary.isEmpty {
                    summaries[item.id] = summary
                }
            }

            let existing = try await services.library.literatureRelations(projectId: scope)
            let reviewed = Set(existing.filter { $0.reviewState == .accepted || $0.reviewState == .rejected }.map(\.id))
            var discovered: [LiteratureRelation] = []
            var seenIds = Set<String>()

            for (idx, detail) in details.enumerated() {
                try Task.checkCancellation()
                inferProgress = "正在分析全集上下游（\(idx + 1)/\(details.count)）：\(detail.paper.displayTitle)"
                let candidates = details.filter { $0.paper.id != detail.paper.id }
                let inferred = try await ChemistryAnalysis.relations(
                    paper: detail,
                    candidates: candidates,
                    chemistrySummaries: summaries,
                    config: settings.llmConfig(for: .translation)
                )
                let fresh = inferred.filter { !reviewed.contains($0.id) && seenIds.insert($0.id).inserted }
                if !fresh.isEmpty {
                    try await services.library.saveLiteratureRelations(fresh)
                    discovered.append(contentsOf: fresh)
                }
            }

            guard scope == projectId else { return }
            await reload()
            notice = discovered.isEmpty
                ? "全集上下游分析完成（\(details.count) 篇）：未发现新的双向原文证据联系。"
                : "全集上下游分析完成：共梳理 \(details.count) 篇文献，提取 \(discovered.count) 条上下游联系，请对照证据核对。"
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func review(_ edge: LiteratureRelation, state: ChemicalReviewState) async {
        var updated = edge
        updated.reviewState = state
        do {
            try await services.library.saveLiteratureRelations([updated])
            await reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func openEvidence(paperId: String, blockIds: [String]) {
        if let id = blockIds.first {
            router.pendingCitationSource = ChatSourceRef(token: id, kind: .block, paperId: paperId, blockId: id)
        }
        router.go(.reader(paperId: paperId))
    }
}

#if os(macOS)
private enum MenuDotImage {
    static func dot(color: Color) -> NSImage {
        let size = NSSize(width: 14, height: 14)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor(color).setFill()
            NSBezierPath(ovalIn: NSRect(x: 3, y: 3, width: 8, height: 8)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
#endif

// MARK: - Interactive Clustered Project Graph

private struct ProjectLandscapeGraph: View {
    let papers: [PaperListItem]
    let relations: [LiteratureRelation]
    let chemStats: [String: (molecules: Int, reactions: Int)]
    let domains: [String]
    let focusedPaperId: String?
    let highlightedPaperIds: Set<String>?
    let safeInsets: EdgeInsets
    let topDragExclusionHeight: CGFloat
    let excludedLeadingWidth: CGFloat
    let excludedDrawerRect: CGRect?
    @Binding var zoomScale: CGFloat
    @Binding var panOffset: CGSize
    let kindColor: (LiteratureRelation.Kind) -> Color
    let onFocus: (String) -> Void
    let onClearFocus: () -> Void
    let onOpenPaper: (String) -> Void

    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if !os(macOS)
    @GestureState private var dragDelta: CGSize = .zero
    #endif
    @GestureState private var magnifyDelta: CGFloat = 1.0

    private struct PairKey: Hashable {
        let a: String
        let b: String
        init(_ id1: String, _ id2: String) {
            if id1 <= id2 { a = id1; b = id2 } else { a = id2; b = id1 }
        }
    }

    private struct ClusterGroup {
        let label: String
        let paperIds: [String]
        let rect: CGRect
    }

    private struct GraphLayout {
        let safeRect: CGRect
        let nodeWidth: CGFloat
        let positions: [String: CGPoint]
        let clusters: [ClusterGroup]
        let isolatedBandY: CGFloat?
        let isolatedCount: Int
    }

    private struct GraphTopologyID: Hashable {
        let paperIds: [String]
        let clusterCount: Int
        let hasIsolatedBand: Bool
    }

    private var activeZoom: CGFloat {
        min(2.2, max(0.65, zoomScale * magnifyDelta))
    }

    private var activePan: CGSize {
        #if os(macOS)
        return panOffset
        #else
        return CGSize(width: panOffset.width + dragDelta.width, height: panOffset.height + dragDelta.height)
        #endif
    }

    private var focalNeighbors: Set<String> {
        guard let focusedPaperId else { return [] }
        var set: Set<String> = [focusedPaperId]
        for edge in relations {
            if edge.fromPaperId == focusedPaperId { set.insert(edge.toPaperId) }
            else if edge.toPaperId == focusedPaperId { set.insert(edge.fromPaperId) }
        }
        return set
    }

    var body: some View {
        let degrees = degreeMap()
        let pairEdges = Dictionary(grouping: relations, by: { PairKey($0.fromPaperId, $0.toPaperId) })
        let sortedPairs = pairEdges.sorted(by: { $0.key.a < $1.key.a }).map(\.value)

        GeometryReader { geo in
            let size = geo.size
            let layout = computeLayout(size: size, degrees: degrees)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let layoutVector = encodeLayoutVector(layout, center: center)
            let topologyID = GraphTopologyID(
                paperIds: papers.map(\.id),
                clusterCount: layout.clusters.count,
                hasIsolatedBand: layout.isolatedBandY != nil
            )

            ZStack {
                // Pan & trackpad-gesture surface behind nodes (excludes the top titlebar/toolbar drag zone on macOS)
                #if os(macOS)
                GraphPanSurface(
                    topExclusionHeight: topDragExclusionHeight,
                    excludedLeadingWidth: excludedLeadingWidth,
                    excludedDrawerRect: excludedDrawerRect,
                    onPanDelta: { delta in
                        panOffset.width += delta.width
                        panOffset.height += delta.height
                    },
                    onZoomAt: { factor, cursor in
                        zoomAt(factor: factor, cursor: cursor, in: size)
                    },
                    onSmartZoomAt: { cursor in
                        smartZoomAt(cursor: cursor, in: size)
                    },
                    onSingleClick: onClearFocus,
                    onDoubleClick: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            zoomScale = 1.0
                            panOffset = .zero
                        }
                    }
                )
                .padding(.top, topDragExclusionHeight)
                #else
                Color.clear
                    .contentShape(Rectangle())
                    .padding(.top, topDragExclusionHeight)
                    .gesture(
                        DragGesture(minimumDistance: 6)
                            .updating($dragDelta) { value, state, _ in
                                state = value.translation
                            }
                            .onEnded { value in
                                panOffset.width += value.translation.width
                                panOffset.height += value.translation.height
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            zoomScale = 1.0
                            panOffset = .zero
                        }
                    }
                    .onTapGesture(count: 1) {
                        onClearFocus()
                    }
                #endif

                GraphAnimatableLayer(
                    layoutVector: layoutVector,
                    activeZoom: activeZoom,
                    activePan: activePan,
                    papers: papers,
                    pairEdges: sortedPairs,
                    clusterLabels: layout.clusters.map(\.label),
                    hasIsolatedBand: layout.isolatedBandY != nil,
                    isolatedCount: layout.isolatedCount,
                    focusedPaperId: focusedPaperId,
                    kindColor: kindColor
                ) { paper, interpolatedNodeWidth in
                    nodeCard(paper, degree: degrees[paper.id] ?? 0, nodeWidth: interpolatedNodeWidth)
                }
                .id(topologyID)
                .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: layoutVector)
            }
            .clipped()
            #if !os(macOS)
            .gesture(
                MagnifyGesture()
                    .updating($magnifyDelta) { value, state, _ in
                        state = value.magnification
                    }
                    .onEnded { value in
                        zoomScale = min(2.2, max(0.65, zoomScale * value.magnification))
                    }
            )
            #endif
        }
    }

    private func zoomAt(factor: CGFloat, cursor: CGPoint, in size: CGSize) {
        let z0 = max(0.65, zoomScale)
        let z1 = min(2.2, max(0.65, z0 * factor))
        let ratio = z1 / z0
        guard abs(ratio - 1) > 0.0001 else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let cx = cursor.x - center.x
        let cy = cursor.y - center.y
        panOffset = CGSize(
            width: cx * (1 - ratio) + panOffset.width * ratio,
            height: cy * (1 - ratio) + panOffset.height * ratio
        )
        zoomScale = z1
    }

    private func smartZoomAt(cursor: CGPoint, in size: CGSize) {
        if zoomScale > 1.15 {
            withAnimation(.easeInOut(duration: 0.22)) {
                zoomScale = 1.0
                panOffset = .zero
            }
            return
        }
        let z0 = max(0.65, zoomScale)
        let z1: CGFloat = 1.55
        let ratio = z1 / z0
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let cx = cursor.x - center.x
        let cy = cursor.y - center.y
        withAnimation(.easeInOut(duration: 0.22)) {
            panOffset = CGSize(
                width: cx * (1 - ratio) + panOffset.width * ratio,
                height: cy * (1 - ratio) + panOffset.height * ratio
            )
            zoomScale = z1
        }
    }

    private func encodeLayoutVector(_ layout: GraphLayout, center: CGPoint) -> AnimatableVector {
        var values: [Double] = []
        values.reserveCapacity(papers.count * 2 + 6 + layout.clusters.count * 2)
        for paper in papers {
            let pt = layout.positions[paper.id] ?? center
            values.append(Double(pt.x))
            values.append(Double(pt.y))
        }
        values.append(Double(layout.nodeWidth))
        values.append(Double(layout.safeRect.minX))
        values.append(Double(layout.safeRect.maxX))
        values.append(Double(layout.isolatedBandY ?? 0))
        values.append(Double(center.x))
        values.append(Double(center.y))
        for cluster in layout.clusters {
            values.append(Double(cluster.rect.origin.x))
            values.append(Double(cluster.rect.origin.y))
        }
        return AnimatableVector(values: values)
    }

    private func resolvedNodeWidth(safeWidth: CGFloat) -> CGFloat {
        if papers.count > 16 { return 148 }
        let t = min(1, max(0, (safeWidth - 520) / 140))
        return 148 + (176 - 148) * t
    }

    private func nodeCard(_ paper: PaperListItem, degree: Int, nodeWidth: CGFloat) -> some View {
        let isFocal = paper.id == focusedPaperId
        let isNeighbor = focusedPaperId == nil || focalNeighbors.contains(paper.id)
        let isSearchMatch = highlightedPaperIds?.contains(paper.id) ?? true
        let stat = chemStats[paper.id] ?? (0, 0)
        let domColor = domainColor(for: paper)

        return Button {
            onFocus(paper.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Circle().fill(domColor).frame(width: 6.5, height: 6.5)
                    if let year = paper.year {
                        Text(String(year))
                            .font(.system(size: 9.5, weight: .medium)).monospacedDigit()
                            .foregroundStyle(palette.gray500)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Spacer(minLength: 4)
                    if stat.molecules > 0 {
                        Text("⬡ \(stat.molecules)")
                            .font(.system(size: 9.5, weight: .medium)).monospacedDigit()
                            .foregroundStyle(palette.success)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if stat.reactions > 0 {
                        Text("⇌ \(stat.reactions)")
                            .font(.system(size: 9.5, weight: .medium)).monospacedDigit()
                            .foregroundStyle(palette.amber)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if degree > 0 {
                        Text("\(degree)")
                            .font(.system(size: 9.5, weight: .bold)).monospacedDigit()
                            .foregroundStyle(isFocal ? palette.accentForeground : palette.gray700)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(isFocal ? palette.accent : palette.insetSurface, in: Capsule(style: .continuous))
                    }
                }

                Text(paper.displayTitle)
                    .font(.system(size: 10.5, weight: isFocal ? .bold : .semibold))
                    .foregroundStyle(palette.gray900)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .frame(width: nodeWidth)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous)
                    .fill(isFocal ? palette.gray0 : palette.gray0.opacity(0.95))
                    .overlay {
                        if isFocal {
                            RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous)
                                .fill(palette.accentFaint)
                        }
                    }
            )
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous)
                    .strokeBorder(
                        isFocal ? palette.accent : ((highlightedPaperIds != nil && isSearchMatch) ? palette.amber : palette.hairlineBorder),
                        lineWidth: isFocal ? 1.8 : ((highlightedPaperIds != nil && isSearchMatch) ? 1.4 : 0.7)
                    )
            )
            .shadow(color: isFocal ? palette.accent.opacity(0.24) : palette.shadowCard, radius: isFocal ? 7 : 3, y: 1.5)
            .opacity((isNeighbor && isSearchMatch) ? 1.0 : 0.42)
        }
        .buttonStyle(.plain)
        .help("\(paper.displayTitle)\n分子 \(stat.molecules) · 反应 \(stat.reactions) · 联系 \(degree)")
    }

    // MARK: - Deterministic Clustered Layout

    private func degreeMap() -> [String: Int] {
        var counts: [String: Int] = [:]
        for edge in relations {
            counts[edge.fromPaperId, default: 0] += 1
            counts[edge.toPaperId, default: 0] += 1
        }
        return counts
    }

    private func computeLayout(size: CGSize, degrees: [String: Int]) -> GraphLayout {
        let safeWidth = max(260, size.width - safeInsets.leading - safeInsets.trailing)
        let safeHeight = max(220, size.height - safeInsets.top - safeInsets.bottom)
        let safeOriginX = min(max(0, safeInsets.leading), max(0, size.width - safeWidth))
        let safeOriginY = min(max(0, safeInsets.top), max(0, size.height - safeHeight))
        let safeRect = CGRect(x: safeOriginX, y: safeOriginY, width: safeWidth, height: safeHeight)
        let width = safeRect.width
        let height = safeRect.height

        var adj: [String: Set<String>] = [:]
        for paper in papers { adj[paper.id] = [] }
        for edge in relations {
            adj[edge.fromPaperId, default: []].insert(edge.toPaperId)
            adj[edge.toPaperId, default: []].insert(edge.fromPaperId)
        }

        var visited = Set<String>()
        var multiClusters: [[String]] = []
        var isolated: [String] = []

        for paper in papers.sorted(by: { (degrees[$0.id] ?? 0, $0.id) > (degrees[$1.id] ?? 0, $1.id) }) {
            guard !visited.contains(paper.id) else { continue }
            var queue = [paper.id]
            visited.insert(paper.id)
            var component: [String] = []
            var idx = 0
            while idx < queue.count {
                let cur = queue[idx]; idx += 1
                component.append(cur)
                for next in (adj[cur] ?? []).sorted() where !visited.contains(next) {
                    visited.insert(next)
                    queue.append(next)
                }
            }
            if component.count >= 2 {
                multiClusters.append(component.sorted {
                    (degrees[$0] ?? 0, $0) > (degrees[$1] ?? 0, $1)
                })
            } else if let only = component.first {
                isolated.append(only)
            }
        }

        multiClusters.sort {
            if $0.count != $1.count { return $0.count > $1.count }
            return ($0.first ?? "") < ($1.first ?? "")
        }

        let paperLookup = Dictionary(uniqueKeysWithValues: papers.map { ($0.id, $0) })
        var positions: [String: CGPoint] = [:]
        var clusterGroups: [ClusterGroup] = []

        let hasClusters = !multiClusters.isEmpty
        let hasIsolated = !isolated.isEmpty
        let nodeW = resolvedNodeWidth(safeWidth: safeRect.width)
        let nodeSlotW = nodeW + 14
        let nodeSlotH: CGFloat = 62
        let topPad: CGFloat = 10
        let sidePad: CGFloat = 8

        let isolatedPerRow = max(1, Int((width - 24) / nodeSlotW))
        let isolatedRows = hasIsolated ? max(1, Int(ceil(Double(isolated.count) / Double(isolatedPerRow)))) : 0
        let isolatedHeight: CGFloat = hasIsolated ? min(height * (hasClusters ? 0.34 : 0.78), CGFloat(isolatedRows) * nodeSlotH + 34) : 0
        let clusterRegionHeight = max(160, height - topPad - (hasIsolated ? isolatedHeight + 14 : 12))
        let isolatedBandY: CGFloat? = hasIsolated ? (safeRect.minY + (hasClusters ? (topPad + clusterRegionHeight + 4) : topPad)) : nil

        // Place connected components in non-overlapping horizontal/grid cells inside safeRect
        if hasClusters {
            let cols = multiClusters.count == 1 ? 1 : (multiClusters.count <= 3 ? multiClusters.count : 2)
            let rows = Int(ceil(Double(multiClusters.count) / Double(cols)))
            let cellGap: CGFloat = 14
            let usableW = width - sidePad * 2 - cellGap * CGFloat(max(0, cols - 1))
            let usableH = clusterRegionHeight - cellGap * CGFloat(max(0, rows - 1))

            for row in 0..<rows {
                let startIdx = row * cols
                let endIdx = min(multiClusters.count, startIdx + cols)
                let rowClusters = Array(multiClusters[startIdx..<endIdx])
                let rowNodeSum = max(1, rowClusters.reduce(0) { $0 + $1.count })
                let cellH = usableH / CGFloat(rows)
                var curX = safeRect.minX + sidePad

                for (colOffset, comp) in rowClusters.enumerated() {
                    let weight = rowClusters.count == 1 ? 1.0 : max(0.28, Double(comp.count) / Double(rowNodeSum))
                    let rawWidth: CGFloat
                    if rowClusters.count == 1 {
                        rawWidth = usableW
                    } else {
                        let sumWeights = rowClusters.reduce(0.0) { $0 + max(0.28, Double($1.count) / Double(rowNodeSum)) }
                        rawWidth = usableW * CGFloat(weight / sumWeights)
                    }
                    let cellRect = CGRect(
                        x: curX,
                        y: safeRect.minY + topPad + CGFloat(row) * (cellH + cellGap),
                        width: rawWidth,
                        height: cellH
                    )
                    curX += rawWidth + (colOffset < rowClusters.count - 1 ? cellGap : 0)

                    let placed = layoutComponent(comp, inside: cellRect, adj: adj, degrees: degrees, nodeWidth: nodeW)
                    for (id, pt) in placed { positions[id] = pt }
                    clusterGroups.append(ClusterGroup(
                        label: clusterLabel(for: comp, papers: paperLookup),
                        paperIds: comp,
                        rect: cellRect
                    ))
                }
            }
        }

        // Place isolated papers in neat non-overlapping rows along the isolated band inside safeRect
        if hasIsolated {
            let startY = (isolatedBandY ?? (safeRect.minY + topPad)) + (hasClusters ? 42 : 24)
            let perRow = max(1, Int((width - 24) / nodeSlotW))
            let rowCapacity = max(1, min(perRow, isolated.count))
            let maxSpanWidth = max(0, width - nodeW - 24)
            let stepX = rowCapacity > 1
                ? min(nodeSlotW + 8, max(nodeSlotW, maxSpanWidth / CGFloat(rowCapacity - 1)))
                : nodeSlotW
            for (idx, id) in isolated.enumerated() {
                let r = idx / perRow
                let c = idx % perRow
                let rowCount = min(perRow, isolated.count - r * perRow)
                let rowSpan = CGFloat(max(0, rowCount - 1)) * stepX
                let xStart = safeRect.midX - rowSpan / 2
                let x = rowCount == 1 ? safeRect.midX : xStart + CGFloat(c) * stepX
                let y = startY + CGFloat(r) * nodeSlotH
                positions[id] = CGPoint(x: x, y: y)
            }
        }

        return GraphLayout(
            safeRect: safeRect,
            nodeWidth: nodeW,
            positions: positions,
            clusters: clusterGroups,
            isolatedBandY: isolatedBandY,
            isolatedCount: isolated.count
        )
    }

    private func layoutComponent(
        _ nodes: [String],
        inside rect: CGRect,
        adj: [String: Set<String>],
        degrees: [String: Int],
        nodeWidth: CGFloat
    ) -> [String: CGPoint] {
        let padX: CGFloat = min(nodeWidth * 0.5 + 10, rect.width * 0.28)
        let padTop: CGFloat = 44
        let padBottom: CGFloat = 32
        let inner = CGRect(
            x: rect.minX + padX,
            y: rect.minY + padTop,
            width: max(40, rect.width - padX * 2),
            height: max(40, rect.height - padTop - padBottom)
        )
        let center = CGPoint(x: inner.midX, y: inner.midY)

        if nodes.count == 2 {
            let horizontal = inner.width >= inner.height * 0.9
            if horizontal {
                let offset = min(inner.width * 0.34, max(105, nodeWidth * 0.65))
                return [nodes[0]: CGPoint(x: center.x - offset, y: center.y),
                        nodes[1]: CGPoint(x: center.x + offset, y: center.y)]
            } else {
                let offset = min(inner.height * 0.28, 65)
                return [nodes[0]: CGPoint(x: center.x, y: center.y - offset),
                        nodes[1]: CGPoint(x: center.x, y: center.y + offset)]
            }
        }

        // Initial deterministic ring/hub seed
        var coords: [String: CGPoint] = [:]
        let hasHub = nodes.count >= 4 && (degrees[nodes[0]] ?? 0) >= 2
        let ringNodes = hasHub ? Array(nodes.dropFirst()) : nodes
        if hasHub { coords[nodes[0]] = center }
        let rx = max(36, inner.width * 0.42)
        let ry = max(32, inner.height * 0.42)
        for (i, id) in ringNodes.enumerated() {
            let angle = Double(i) * 2.0 * .pi / Double(max(1, ringNodes.count)) - .pi / 2.0
            coords[id] = CGPoint(x: center.x + CGFloat(cos(angle)) * rx,
                                 y: center.y + CGFloat(sin(angle)) * ry)
        }

        // Deterministic spring-repulsion relaxation clamped inside `inner`
        let idealDist = min(175.0, max(96.0, sqrt((inner.width * inner.height) / CGFloat(nodes.count)) * 0.9))
        let minBoxW = nodeWidth + 14
        let minBoxH: CGFloat = 64
        for iter in 0..<36 {
            let stepScale = 0.28 * (1.0 - CGFloat(iter) / 42.0)
            var forces: [String: CGVector] = Dictionary(uniqueKeysWithValues: nodes.map { ($0, .zero) })

            for i in nodes.indices {
                for j in nodes.indices where j > i {
                    let u = nodes[i], v = nodes[j]
                    guard let pu = coords[u], let pv = coords[v] else { continue }
                    let dx = pu.x - pv.x
                    let dy = pu.y - pv.y
                    let dist = max(12.0, hypot(dx, dy))
                    let rep = (idealDist * idealDist) / (dist * dist) * 28.0
                    let fx = (dx / dist) * rep
                    let fy = (dy / dist) * rep
                    forces[u]?.dx += fx; forces[u]?.dy += fy
                    forces[v]?.dx -= fx; forces[v]?.dy -= fy

                    if abs(dx) < minBoxW && abs(dy) < minBoxH {
                        let rxHalf = minBoxW * 0.5
                        let ryHalf = minBoxH * 0.5
                        let ex = dx / rxHalf
                        let ey = dy / ryHalf
                        let ellipDist = hypot(ex, ey)
                        if ellipDist < 2.0 {
                            let penetration = 2.0 - ellipDist
                            let inv = 1.0 / max(0.08, ellipDist)
                            let ux = ellipDist > 0.001 ? ex * inv : 1.0
                            let uy = ellipDist > 0.001 ? ey * inv : 0.0
                            let pushX = ux * penetration * (minBoxW * 0.18)
                            let pushY = uy * penetration * (minBoxH * 0.24)
                            forces[u]?.dx += pushX
                            forces[u]?.dy += pushY
                            forces[v]?.dx -= pushX
                            forces[v]?.dy -= pushY
                        }
                    }

                    if adj[u]?.contains(v) == true {
                        let attr = (dist - idealDist) * 0.14
                        let ax = (dx / dist) * attr
                        let ay = (dy / dist) * attr
                        forces[u]?.dx -= ax; forces[u]?.dy -= ay
                        forces[v]?.dx += ax; forces[v]?.dy += ay
                    }
                }
            }

            for id in nodes {
                guard var pt = coords[id], let f = forces[id] else { continue }
                // Gentle centering gravity inside cluster bounds
                let gx = (center.x - pt.x) * 0.04
                let gy = (center.y - pt.y) * 0.04
                pt.x = min(inner.maxX, max(inner.minX, pt.x + (f.dx + gx) * stepScale))
                pt.y = min(inner.maxY, max(inner.minY, pt.y + (f.dy + gy) * stepScale))
                coords[id] = pt
            }
        }
        return coords
    }

    private func clusterLabel(for ids: [String], papers: [String: PaperListItem]) -> String {
        let tags = ids.compactMap { papers[$0]?.domainTags }.flatMap { $0 }
        let topDomain = Dictionary(grouping: tags, by: { $0 }).max { $0.value.count < $1.value.count }?.key
        if let topDomain {
            return "\(topDomain) · \(ids.count) 篇"
        }
        return "关联簇 · \(ids.count) 篇"
    }

    private func domainColor(for paper: PaperListItem) -> Color {
        palette.seriesColor(domains.prefix(6).firstIndex(where: paper.domainTags.contains) ?? -1)
    }
}

private struct AnimatableVector: VectorArithmetic, Equatable {
    var values: [Double]

    static let zero = AnimatableVector(values: [])

    var magnitudeSquared: Double {
        values.reduce(0) { $0 + $1 * $1 }
    }

    mutating func scale(by rhs: Double) {
        for idx in values.indices {
            values[idx] *= rhs
        }
    }

    static func + (lhs: AnimatableVector, rhs: AnimatableVector) -> AnimatableVector {
        let count = max(lhs.values.count, rhs.values.count)
        var result = [Double](repeating: 0, count: count)
        for idx in 0..<count {
            let l = idx < lhs.values.count ? lhs.values[idx] : 0
            let r = idx < rhs.values.count ? rhs.values[idx] : 0
            result[idx] = l + r
        }
        return AnimatableVector(values: result)
    }

    static func - (lhs: AnimatableVector, rhs: AnimatableVector) -> AnimatableVector {
        let count = max(lhs.values.count, rhs.values.count)
        var result = [Double](repeating: 0, count: count)
        for idx in 0..<count {
            let l = idx < lhs.values.count ? lhs.values[idx] : 0
            let r = idx < rhs.values.count ? rhs.values[idx] : 0
            result[idx] = l - r
        }
        return AnimatableVector(values: result)
    }
}

private struct GraphAnimatableLayer<NodeContent: View>: View, Animatable {
    var layoutVector: AnimatableVector
    var activeZoom: CGFloat
    var activePan: CGSize

    let papers: [PaperListItem]
    let pairEdges: [[LiteratureRelation]]
    let clusterLabels: [String]
    let hasIsolatedBand: Bool
    let isolatedCount: Int
    let focusedPaperId: String?
    let kindColor: (LiteratureRelation.Kind) -> Color
    let nodeContent: (PaperListItem, CGFloat) -> NodeContent

    @Environment(\.palette) private var palette

    var animatableData: AnimatablePair<AnimatableVector, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get {
            AnimatablePair(
                layoutVector,
                AnimatablePair(activeZoom, AnimatablePair(activePan.width, activePan.height))
            )
        }
        set {
            layoutVector = newValue.first
            activeZoom = newValue.second.first
            activePan = CGSize(
                width: newValue.second.second.first,
                height: newValue.second.second.second
            )
        }
    }

    private func value(at index: Int, fallback: CGFloat) -> CGFloat {
        guard index >= 0, index < layoutVector.values.count else { return fallback }
        return CGFloat(layoutVector.values[index])
    }

    private func transform(_ pt: CGPoint, center: CGPoint) -> CGPoint {
        CGPoint(
            x: center.x + (pt.x - center.x) * activeZoom + activePan.width,
            y: center.y + (pt.y - center.y) * activeZoom + activePan.height
        )
    }

    private func quadPoint(t: CGFloat, p0: CGPoint, p1: CGPoint, p2: CGPoint, straight: Bool) -> CGPoint {
        if straight {
            return CGPoint(x: p0.x + (p2.x - p0.x) * t, y: p0.y + (p2.y - p0.y) * t)
        }
        let u = 1 - t
        return CGPoint(
            x: u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x,
            y: u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y
        )
    }

    private func quadTangent(t: CGFloat, p0: CGPoint, p1: CGPoint, p2: CGPoint, straight: Bool) -> CGVector {
        if straight {
            return CGVector(dx: p2.x - p0.x, dy: p2.y - p0.y)
        }
        return CGVector(
            dx: 2 * (1 - t) * (p1.x - p0.x) + 2 * t * (p2.x - p1.x),
            dy: 2 * (1 - t) * (p1.y - p0.y) + 2 * t * (p2.y - p1.y)
        )
    }

    var body: some View {
        let baseMetaIndex = papers.count * 2
        let interpolatedNodeWidth = max(120, value(at: baseMetaIndex, fallback: 176))
        let safeMinX = value(at: baseMetaIndex + 1, fallback: 0)
        let safeMaxX = value(at: baseMetaIndex + 2, fallback: safeMinX + 400)
        let bandY = value(at: baseMetaIndex + 3, fallback: 0)
        let center = CGPoint(
            x: value(at: baseMetaIndex + 4, fallback: 0),
            y: value(at: baseMetaIndex + 5, fallback: 0)
        )
        let clusterBaseIndex = baseMetaIndex + 6

        var positionsById: [String: CGPoint] = [:]
        positionsById.reserveCapacity(papers.count)
        for (idx, paper) in papers.enumerated() {
            positionsById[paper.id] = CGPoint(
                x: value(at: idx * 2, fallback: center.x),
                y: value(at: idx * 2 + 1, fallback: center.y)
            )
        }

        return ZStack {
            // Dot grid backdrop, cluster regions, edges, arrowheads
            Canvas { context, canvasSize in
                let gridStep = max(16.0, 28.0 * activeZoom)
                let phaseX = (center.x + activePan.width).truncatingRemainder(dividingBy: gridStep)
                let phaseY = (center.y + activePan.height).truncatingRemainder(dividingBy: gridStep)
                let startX = phaseX >= 0 ? phaseX : phaseX + gridStep
                let startY = phaseY >= 0 ? phaseY : phaseY + gridStep
                var gridPath = Path()
                var gx = startX
                while gx < canvasSize.width {
                    var gy = startY
                    while gy < canvasSize.height {
                        gridPath.addEllipse(in: CGRect(x: gx - 0.75, y: gy - 0.75, width: 1.5, height: 1.5))
                        gy += gridStep
                    }
                    gx += gridStep
                }
                context.fill(gridPath, with: .color(palette.hairlineBorder.opacity(0.65)))

                // Subtle cluster labels for multi-paper connected components without outer box borders
                if clusterLabels.count > 1 {
                    for (idx, label) in clusterLabels.enumerated() where !label.isEmpty {
                        let origin = CGPoint(
                            x: value(at: clusterBaseIndex + idx * 2, fallback: center.x),
                            y: value(at: clusterBaseIndex + idx * 2 + 1, fallback: center.y)
                        )
                        let topLeft = transform(origin, center: center)
                        let labelPoint = CGPoint(x: topLeft.x + 12, y: topLeft.y + 4)
                        context.draw(
                            Text(label)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.gray500),
                            at: labelPoint,
                            anchor: .topLeading
                        )
                    }
                }

                // Isolated shelf separator if both clusters and isolated papers exist
                if hasIsolatedBand && !clusterLabels.isEmpty {
                    let bandScreenY = transform(CGPoint(x: center.x, y: bandY), center: center).y
                    let bandStartX = transform(CGPoint(x: safeMinX + 6, y: bandY), center: center).x
                    let bandEndX = transform(CGPoint(x: safeMaxX - 6, y: bandY), center: center).x
                    var divider = Path()
                    divider.move(to: CGPoint(x: bandStartX, y: bandScreenY))
                    divider.addLine(to: CGPoint(x: bandEndX, y: bandScreenY))
                    context.stroke(
                        divider,
                        with: .color(palette.hairlineBorder),
                        style: StrokeStyle(lineWidth: 0.8, dash: [4, 4])
                    )
                    context.draw(
                        Text("待关联文献 · \(isolatedCount) 篇")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.gray500),
                        at: CGPoint(x: bandStartX + 4, y: bandScreenY + 6),
                        anchor: .topLeading
                    )
                }

                // Draw edges grouped by unordered paper pair so parallel relations fan cleanly
                for links in pairEdges {
                    guard let first = links.first,
                          let baseA = positionsById[first.fromPaperId],
                          let baseB = positionsById[first.toPaperId] else { continue }
                    let pA = transform(baseA, center: center)
                    let pB = transform(baseB, center: center)
                    let dx = pB.x - pA.x
                    let dy = pB.y - pA.y
                    let dist = max(1, hypot(dx, dy))
                    let nx = -dy / dist
                    let ny = dx / dist

                    for (idx, edge) in links.enumerated() {
                        guard let rawFrom = positionsById[edge.fromPaperId],
                              let rawTo = positionsById[edge.toPaperId] else { continue }
                        let start = transform(rawFrom, center: center)
                        let end = transform(rawTo, center: center)

                        let isIncident = focusedPaperId == nil ||
                            edge.fromPaperId == focusedPaperId ||
                            edge.toPaperId == focusedPaperId
                        let opacity: Double = isIncident ? 0.88 : 0.14
                        let color = kindColor(edge.kind).opacity(opacity)
                        let width = (1.55 + min(2.4, CGFloat(links.count - 1) * 0.5)) * (isIncident && focusedPaperId != nil ? 1.25 : 1.0)

                        let fanOffset = (CGFloat(idx) - CGFloat(links.count - 1) / 2.0) * 16.0 * activeZoom
                        let mid = CGPoint(x: (start.x + end.x) / 2 + nx * fanOffset,
                                          y: (start.y + end.y) / 2 + ny * fanOffset)

                        var path = Path()
                        path.move(to: start)
                        if abs(fanOffset) < 0.5 {
                            path.addLine(to: end)
                        } else {
                            path.addQuadCurve(to: end, control: mid)
                        }

                        let style = edge.reviewState == .rejected
                            ? StrokeStyle(lineWidth: width, lineCap: .round, dash: [4, 4])
                            : StrokeStyle(lineWidth: width, lineCap: .round)
                        context.stroke(path, with: .color(color), style: style)

                        // Directional arrowhead for .upstream
                        if edge.kind == .upstream {
                            let t: CGFloat = 0.62
                            let tip = quadPoint(t: t, p0: start, p1: mid, p2: end, straight: abs(fanOffset) < 0.5)
                            let tangent = quadTangent(t: t, p0: start, p1: mid, p2: end, straight: abs(fanOffset) < 0.5)
                            let angle = atan2(tangent.dy, tangent.dx)
                            let headLength: CGFloat = 8.5 * min(1.2, max(0.85, activeZoom))
                            var arrow = Path()
                            arrow.move(to: tip)
                            arrow.addLine(to: CGPoint(x: tip.x - headLength * cos(angle - 0.45),
                                                      y: tip.y - headLength * sin(angle - 0.45)))
                            arrow.addLine(to: CGPoint(x: tip.x - headLength * cos(angle + 0.45),
                                                      y: tip.y - headLength * sin(angle + 0.45)))
                            arrow.closeSubpath()
                            context.fill(arrow, with: .color(color))
                        }
                    }
                }
            }
            .allowsHitTesting(false)

            // Clickable Paper Nodes driven by the exact same interpolated positions
            ForEach(papers) { paper in
                if let basePt = positionsById[paper.id] {
                    let pt = transform(basePt, center: center)
                    nodeContent(paper, interpolatedNodeWidth)
                        .position(pt)
                }
            }
        }
    }
}

#if os(macOS)
private struct GraphPanSurface: NSViewRepresentable {
    let topExclusionHeight: CGFloat
    let excludedLeadingWidth: CGFloat
    let excludedDrawerRect: CGRect?
    let onPanDelta: (CGSize) -> Void
    let onZoomAt: (CGFloat, CGPoint) -> Void
    let onSmartZoomAt: (CGPoint) -> Void
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> GraphPanNSView {
        let view = GraphPanNSView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: GraphPanNSView, context: Context) {
        update(nsView)
    }

    static func dismantleNSView(_ nsView: GraphPanNSView, coordinator: ()) {
        nsView.removeMonitor()
    }

    private func update(_ nsView: GraphPanNSView) {
        nsView.topExclusionHeight = topExclusionHeight
        nsView.excludedLeadingWidth = excludedLeadingWidth
        nsView.excludedDrawerRect = excludedDrawerRect
        nsView.onPanDelta = onPanDelta
        nsView.onZoomAt = onZoomAt
        nsView.onSmartZoomAt = onSmartZoomAt
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
    }
}

private final class GraphPanNSView: NSView {
    var topExclusionHeight: CGFloat = 0
    var excludedLeadingWidth: CGFloat = 0
    var excludedDrawerRect: CGRect?
    var onPanDelta: ((CGSize) -> Void)?
    var onZoomAt: ((CGFloat, CGPoint) -> Void)?
    var onSmartZoomAt: ((CGPoint) -> Void)?
    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    private var lastPoint: CGPoint?
    private var didDrag = false
    private var eventMonitor: Any?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            removeMonitor()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
        } else {
            removeMonitor()
        }
    }

    private func installMonitorIfNeeded() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .smartMagnify]) { [weak self] event in
            guard let self else { return event }
            return self.handleTrackpadEvent(event)
        }
    }

    func removeMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    private func handleTrackpadEvent(_ event: NSEvent) -> NSEvent? {
        guard let window = self.window, event.window === window, window.isKeyWindow else {
            return event
        }
        let localPt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(localPt) else {
            return event
        }
        let cursorInGraph = CGPoint(x: localPt.x, y: localPt.y + topExclusionHeight)
        if cursorInGraph.x < excludedLeadingWidth {
            return event
        }
        if let excludedDrawerRect, excludedDrawerRect.contains(cursorInGraph) {
            return event
        }
        if shouldYieldTrackpadEvent(atWindowPoint: event.locationInWindow, in: window) {
            return event
        }

        switch event.type {
        case .scrollWheel:
            if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.command) {
                let dx = event.scrollingDeltaX
                let dy = event.scrollingDeltaY
                if abs(dx) > 0.01 || abs(dy) > 0.01 {
                    onPanDelta?(CGSize(width: dx, height: dy))
                }
                return nil
            } else {
                let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.008 : 0.04
                let dy = event.scrollingDeltaY
                if abs(dy) > 0.01 {
                    let factor = exp(dy * sensitivity)
                    onZoomAt?(factor, cursorInGraph)
                }
                return nil
            }
        case .magnify:
            let factor = max(0.5, 1.0 + event.magnification)
            onZoomAt?(factor, cursorInGraph)
            return nil
        case .smartMagnify:
            onSmartZoomAt?(cursorInGraph)
            return nil
        default:
            return event
        }
    }

    private func shouldYieldTrackpadEvent(atWindowPoint point: NSPoint, in window: NSWindow) -> Bool {
        guard let hitView = window.contentView?.hitTest(point) else { return false }
        var current: NSView? = hitView
        while let view = current {
            if view === self { break }
            if view is DrawerResizeNSControl || view is NSScrollView {
                return true
            }
            current = view.superview
        }
        return false
    }

    override func mouseDown(with event: NSEvent) {
        lastPoint = convert(event.locationInWindow, from: nil)
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let lastPoint else {
            self.lastPoint = point
            return
        }
        let dx = point.x - lastPoint.x
        let dy = point.y - lastPoint.y
        if !didDrag {
            guard hypot(dx, dy) >= 4 else { return }
            didDrag = true
        }
        self.lastPoint = point
        onPanDelta?(CGSize(width: dx, height: dy))
    }

    override func mouseUp(with event: NSEvent) {
        let dragged = didDrag
        lastPoint = nil
        didDrag = false
        guard !dragged else { return }
        if event.clickCount >= 2 {
            onDoubleClick?()
        } else {
            onSingleClick?()
        }
    }
}
#endif

// MARK: - Isolated Resizable Drawer

private struct RelationsOverlayDrawer<Content: View>: View {
    let isSideMode: Bool
    let drawerWidth: CGFloat
    let maxHeight: CGFloat
    let minHeight: CGFloat
    let trailingEdge: CGFloat
    let bottomPadding: CGFloat
    let headerTitle: String
    let showOpenReader: Bool
    let onOpenReader: () -> Void
    let scrollIdentity: String
    @Binding var sideDrawerFraction: CGFloat
    @Binding var narrowSheetFraction: CGFloat
    @Binding var overlayExpanded: Bool
    @ViewBuilder let content: () -> Content

    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOriginHeight: CGFloat?
    @State private var dragLiveHeight: CGFloat?

    private var defaultFraction: CGFloat { isSideMode ? 0.64 : 0.44 }
    private var activeFraction: CGFloat { isSideMode ? sideDrawerFraction : narrowSheetFraction }

    private var restingHeight: CGFloat {
        min(maxHeight, max(minHeight, maxHeight * activeFraction))
    }

    private var displayedHeight: CGFloat {
        if let dragLiveHeight {
            return min(maxHeight, max(110, dragLiveHeight))
        }
        return restingHeight
    }

    var body: some View {
        VStack(spacing: 0) {
            DrawerResizeHandle(
                drawsPill: true,
                onChange: handleDragChange,
                onEnd: handleDragEnd,
                onDoubleClick: handleDoubleClick
            )
            .frame(maxWidth: .infinity)
            .frame(height: 16)
            .help("上下拖拽调整高度，双击切换展开")

            HStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    Text(headerTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.gray800)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    DrawerResizeHandle(
                        drawsPill: false,
                        onChange: handleDragChange,
                        onEnd: handleDragEnd,
                        onDoubleClick: handleDoubleClick
                    )
                }
                .frame(maxWidth: .infinity)
                .frame(height: InspectorCardSpec.headerControlSize)

                if showOpenReader {
                    Button(action: onOpenReader) {
                        HStack(spacing: 5) {
                            Image.ic(Ic.bookOpen)
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("打开阅读器")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .frame(height: InspectorCardSpec.headerControlSize)
                    }
                    .buttonStyle(LiquidActionButtonStyle(prominent: true, horizontalPadding: 11, verticalPadding: 0))
                    .buttonBorderShape(.capsule)
                }

                PillIconButton(title: "收起浮层", icon: Ic.close, size: InspectorCardSpec.headerControlSize) {
                    withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
                        overlayExpanded = false
                    }
                }
            }
            .padding(.top, 2)
            .padding(.bottom, InspectorCardSpec.edgeInset)
            .padding(.trailing, InspectorCardSpec.edgeInset)
            .padding(.leading, 16)

            Divider().opacity(0.45)

            ScrollView {
                content()
                    .padding(14)
            }
            .scrollEdgeFade(top: 16)
            .id(scrollIdentity)
        }
        .liquidPanel(cornerRadius: CornerRadius.floating, elevated: true)
        .environment(\.floatingSurface, true)
        .frame(width: drawerWidth, height: displayedHeight)
        .padding(.trailing, trailingEdge)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .animation(reduceMotion || dragLiveHeight != nil ? nil : LiquidMotion.sidebar, value: isSideMode)
        .animation(reduceMotion || dragLiveHeight != nil ? nil : LiquidMotion.sidebar, value: bottomPadding)
    }

    private func handleDragChange(_ deltaUp: CGFloat) {
        if dragOriginHeight == nil {
            dragOriginHeight = restingHeight
        }
        dragLiveHeight = min(maxHeight, max(110, (dragOriginHeight ?? restingHeight) + deltaUp))
    }

    private func handleDragEnd() {
        guard let live = dragLiveHeight else {
            dragOriginHeight = nil
            return
        }
        let finalHeight = min(maxHeight, max(110, live))
        let collapseThreshold: CGFloat = isSideMode ? 145 : 125
        if finalHeight < collapseThreshold {
            dragOriginHeight = nil
            dragLiveHeight = nil
            withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
                overlayExpanded = false
                if isSideMode {
                    sideDrawerFraction = defaultFraction
                } else {
                    narrowSheetFraction = defaultFraction
                }
            }
            return
        }

        let clampedHeight = min(maxHeight, max(minHeight, finalHeight))
        let defaultHeight = min(maxHeight, max(minHeight, maxHeight * defaultFraction))
        var snappedHeight = clampedHeight
        if abs(clampedHeight - maxHeight) < 22 {
            snappedHeight = maxHeight
        } else if abs(clampedHeight - defaultHeight) < 16 {
            snappedHeight = defaultHeight
        }
        let targetFraction = min(1.0, max(minHeight / max(1, maxHeight), snappedHeight / max(1, maxHeight)))

        if abs(snappedHeight - finalHeight) <= 0.5 {
            var noAnim = Transaction()
            noAnim.disablesAnimations = true
            withTransaction(noAnim) {
                if isSideMode {
                    sideDrawerFraction = targetFraction
                } else {
                    narrowSheetFraction = targetFraction
                }
                dragOriginHeight = nil
                dragLiveHeight = nil
            }
        } else {
            withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
                if isSideMode {
                    sideDrawerFraction = targetFraction
                } else {
                    narrowSheetFraction = targetFraction
                }
                dragOriginHeight = nil
                dragLiveHeight = nil
            }
        }
    }

    private func handleDoubleClick() {
        let targetFraction: CGFloat = activeFraction > 0.92 ? defaultFraction : 1.0
        withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
            if isSideMode {
                sideDrawerFraction = targetFraction
            } else {
                narrowSheetFraction = targetFraction
            }
        }
    }
}

private struct DrawerResizeHandle: View {
    let drawsPill: Bool
    let onChange: (CGFloat) -> Void
    let onEnd: () -> Void
    let onDoubleClick: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        #if os(macOS)
        MacDrawerResizeHandle(
            drawsPill: drawsPill,
            pillColor: NSColor(palette.gray300),
            activePillColor: NSColor(palette.gray500),
            onChange: onChange,
            onEnd: onEnd,
            onDoubleClick: onDoubleClick
        )
        #else
        ZStack {
            if drawsPill {
                Capsule(style: .continuous)
                    .fill(palette.gray300)
                    .frame(width: 36, height: 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    onChange(-value.translation.height)
                }
                .onEnded { _ in
                    onEnd()
                }
        )
        .onTapGesture(count: 2, perform: onDoubleClick)
        #endif
    }
}

#if os(macOS)
private struct MacDrawerResizeHandle: NSViewRepresentable {
    let drawsPill: Bool
    let pillColor: NSColor
    let activePillColor: NSColor
    let onChange: (CGFloat) -> Void
    let onEnd: () -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> DrawerResizeNSControl {
        let control = DrawerResizeNSControl()
        updateControl(control)
        return control
    }

    func updateNSView(_ control: DrawerResizeNSControl, context: Context) {
        updateControl(control)
    }

    private func updateControl(_ control: DrawerResizeNSControl) {
        control.drawsPill = drawsPill
        control.pillColor = pillColor
        control.activePillColor = activePillColor
        control.onChange = onChange
        control.onEnd = onEnd
        control.onDoubleClick = onDoubleClick
        control.setAccessibilityElement(true)
        control.setAccessibilityRole(.splitter)
        control.setAccessibilityLabel("上下拖拽调整高度，双击切换展开")
    }
}

private final class DrawerResizeNSControl: NSControl {
    override var mouseDownCanMoveWindow: Bool { false }

    var drawsPill = true {
        didSet { if oldValue != drawsPill { needsDisplay = true } }
    }
    var pillColor: NSColor = .tertiaryLabelColor {
        didSet { if oldValue != pillColor { needsDisplay = true } }
    }
    var activePillColor: NSColor = .secondaryLabelColor {
        didSet { if oldValue != activePillColor { needsDisplay = true } }
    }
    var onChange: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    private var origin: NSPoint?
    private var didDrag = false
    private var hovered = false
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        if drawsPill { needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        if drawsPill { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard drawsPill else { return }
        ((hovered || origin != nil) ? activePillColor : pillColor).setFill()
        let rect = CGRect(
            x: bounds.midX - 18,
            y: bounds.midY - 2,
            width: 36,
            height: 4
        )
        NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        origin = screenPoint(event)
        didDrag = false
        if drawsPill { needsDisplay = true }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin else { return }
        let deltaUp = screenPoint(event).y - origin.y
        if !didDrag {
            guard abs(deltaUp) >= 2 else { return }
            didDrag = true
        }
        onChange?(deltaUp)
    }

    override func mouseUp(with event: NSEvent) {
        let wasDragging = didDrag
        let currentOrigin = origin
        origin = nil
        didDrag = false
        if drawsPill { needsDisplay = true }
        if wasDragging {
            if let currentOrigin {
                onChange?(screenPoint(event).y - currentOrigin.y)
            }
            onEnd?()
        } else if event.clickCount >= 2 {
            onDoubleClick?()
        }
    }

    private func screenPoint(_ event: NSEvent) -> NSPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
    }
}
#endif
