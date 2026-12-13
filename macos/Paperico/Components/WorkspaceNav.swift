import SwiftUI

/// Single persistent bottom-left workspace bar owned by RootView.
/// Route transitions never destroy or reload this bar or its brand mark.
struct GlobalWorkspaceMenu: View {
    let containerSize: CGSize

    @Environment(Router.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isCompact: Bool { containerSize.width < LayoutBreakpoint.workspace }

    private var currentPaperId: String? {
        if case .reader(let id) = router.page { return id }
        return nil
    }

    private var includesDirectory: Bool { currentPaperId != nil }

    private var isCollapsed: Bool {
        switch router.page {
        case .reader:
            false
        case .settings:
            isCompact
        case .library, .relations, .reactions, .methods:
            isCompact ? true : router.sidebarCollapsed
        }
    }

    private var isEnabled: Bool {
        router.libraryManagement == nil && !(isCompact && router.chrome.compactSidebarExpanded)
    }

    private var isHidden: Bool {
        router.libraryManagement != nil || (includesDirectory && router.chrome.readerInspectorOverlayVisible)
    }

    private var isOpen: Bool { router.chrome.menuSection != nil }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if isOpen {
                OutsideDismissArea(label: "收起底部菜单") { dismiss() }
                    .transition(.opacity)
            }
            WorkspaceNavSurface(
                containerSize: containerSize,
                isCollapsed: isCollapsed,
                currentPaperId: currentPaperId,
                includesDirectory: includesDirectory
            )
            .padding(.leading, WorkspaceLayoutSpec.outerMargin)
            .padding(.bottom, WorkspaceLayoutSpec.outerMargin)
            .disabled(!isEnabled)
            .opacity(isHidden ? 0 : 1)
            .allowsHitTesting(!isHidden)
            .accessibilityHidden(isHidden)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isHidden)
        }
        .frame(width: containerSize.width, height: containerSize.height, alignment: .bottomLeading)
        .onExitCommand {
            if isOpen { dismiss() }
        }
        .onChange(of: isHidden) { _, hidden in
            if hidden { router.chrome.dismissMenu() }
        }
        .onChange(of: isEnabled) { _, active in
            if !active { router.chrome.dismissMenu() }
        }
    }

    private func dismiss() {
        withAnimation(reduceMotion ? nil : LiquidMotion.menu) {
            router.chrome.dismissMenu()
        }
    }
}

private struct WorkspaceNavSurface: View {
    let containerSize: CGSize
    let isCollapsed: Bool
    let currentPaperId: String?
    let includesDirectory: Bool

    @Environment(\.palette) private var palette
    @Environment(Router.self) private var router
    @Environment(PapersStore.self) private var papersStore
    @Environment(ReaderStore.self) private var readerStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct NavPage: Identifiable {
        let page: Router.Page
        let label: String
        let icon: String
        let shortcut: String
        var id: String { label }
    }

    private var navPages: [NavPage] {
        let targetId = [currentPaperId, router.lastPaperId, papersStore.papers.first?.id]
            .compactMap { $0 }
            .first { !$0.isEmpty } ?? ""
        return [
            NavPage(page: .library, label: "论文库", icon: Ic.library, shortcut: "⌘1"),
            NavPage(page: .methods, label: "方法索引", icon: Ic.layers, shortcut: "⌘2"),
            NavPage(page: .reader(paperId: targetId), label: "阅读器", icon: Ic.bookOpen, shortcut: "⌘3"),
            NavPage(page: .settings, label: "设置", icon: Ic.settings, shortcut: "⌘4"),
        ]
    }

    private var maxWidth: CGFloat {
        max(WorkspaceLayoutSpec.railWidth, containerSize.width - WorkspaceLayoutSpec.outerMargin * 2)
    }

    private var expandedWidth: CGFloat {
        min(WorkspaceLayoutSpec.expandedSidebarWidth, maxWidth)
    }

    private var activeMenuWidth: CGFloat { expandedWidth }

    private var availableHeight: CGFloat {
        max(WorkspaceLayoutSpec.navBarHeight, containerSize.height - WorkspaceLayoutSpec.outerMargin - 44)
    }

    private var isOpen: Bool { router.chrome.menuSection != nil }
    private var isCompactCircle: Bool { isCollapsed && !isOpen }

    private var currentWidth: CGFloat {
        isCompactCircle ? WorkspaceLayoutSpec.railWidth : activeMenuWidth
    }

    private var currentHeight: CGFloat {
        switch router.chrome.menuSection {
        case .pages:
            min(availableHeight, WorkspaceLayoutSpec.navBarHeight + 22 + CGFloat(navPages.count) * 43)
        case .directory:
            min(availableHeight, 520)
        case nil:
            WorkspaceLayoutSpec.navBarHeight
        }
    }

    private var cornerRadius: CGFloat {
        isOpen ? CornerRadius.floating : WorkspaceLayoutSpec.navBarHeight / 2
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            if let section = router.chrome.menuSection {
                VStack(spacing: 0) {
                    Group {
                        switch section {
                        case .pages: pageMenu
                        case .directory: directory
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                        .opacity(0.45)
                        .padding(.horizontal, 12)
                }
                .frame(width: activeMenuWidth)
                .frame(maxHeight: .infinity)
                .padding(.bottom, WorkspaceLayoutSpec.navBarHeight)
                .transition(.opacity)
            }

            bottomBar
        }
        .frame(width: currentWidth, height: currentHeight, alignment: .bottomLeading)
        .clipShape(shape)
        .liquidContainerShape(cornerRadius: cornerRadius)
        .contentShape(shape)
        .environment(\.insideGlassPanel, true)
        .environment(\.floatingSurface, false)
        .environment(\.drawerSurface, false)
        .background {
            GlassSurface(shape: shape, tint: nil, interactive: false, bordered: true)
                .environment(\.floatingSurface, true)
                .shadow(color: isOpen ? palette.shadowFloat : palette.shadowCard,
                        radius: isOpen ? 16 : 10,
                        y: isOpen ? 6 : 3)
        }
        .animation(reduceMotion ? nil : LiquidMotion.menu, value: router.chrome.menuSection)
        .animation(reduceMotion ? nil : LiquidMotion.menu, value: isCollapsed)
    }

    private var brandIcon: some View {
        Image("PapericoMark")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: 28, height: 28)
            .foregroundStyle(palette.accent)
            .frame(width: 36, height: 36)
    }

    /// The logo occupies a fixed leading 52×52 slot while wordmark and trailing
    /// buttons stay detached to its right and fade cleanly during bar collapse.
    private var bottomBar: some View {
        HStack(spacing: 0) {
            Button { toggleMenu(.pages) } label: {
                brandIcon
                    .frame(width: WorkspaceLayoutSpec.railWidth, height: WorkspaceLayoutSpec.navBarHeight)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("展开工作台导航")
            .accessibilityLabel("展开工作台导航")

            HStack(spacing: 4) {
                Button { toggleMenu(.pages) } label: {
                    HStack(spacing: 6) {
                        PapericoWordmark()
                            .frame(width: 75, height: 17, alignment: .leading)
                        if !includesDirectory {
                            Spacer(minLength: 0)
                        }
                        Image.ic(Ic.chevronDown)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(router.chrome.menuSection == .pages ? 180 : 0))
                            .frame(width: includesDirectory ? nil : 32, height: 32)
                        if includesDirectory {
                            Spacer(minLength: 0)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("展开工作台导航")
                .accessibilityLabel("展开工作台导航")

                if includesDirectory {
                    Button { toggleMenu(.directory) } label: {
                        Image.ic(Ic.listTree)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("展开或收起论文逻辑链目录")
                    .accessibilityLabel("论文逻辑链目录")
                    .accessibilityValue(router.chrome.menuSection == .directory ? "已展开" : "已收起")
                }
            }
            .padding(.trailing, 10)
            .frame(width: max(0, activeMenuWidth - WorkspaceLayoutSpec.railWidth),
                   height: WorkspaceLayoutSpec.navBarHeight, alignment: .leading)
            .opacity(isCompactCircle ? 0 : 1)
            .allowsHitTesting(!isCompactCircle)
            .accessibilityHidden(isCompactCircle)
        }
        .frame(width: activeMenuWidth, height: WorkspaceLayoutSpec.navBarHeight, alignment: .leading)
    }

    private func toggleMenu(_ next: WorkspaceMenuSection) {
        withAnimation(reduceMotion ? nil : LiquidMotion.menu) {
            router.chrome.toggleMenu(next)
        }
    }

    private func dismissMenu() {
        withAnimation(reduceMotion ? nil : LiquidMotion.menu) {
            router.chrome.dismissMenu()
        }
    }

    @ViewBuilder
    private var pageMenu: some View {
        let rowRadius = CornerRadius.concentric(outer: CornerRadius.floating, inset: 8)
        let items = navPages
        let neededHeight = WorkspaceLayoutSpec.navBarHeight + 22 + CGFloat(items.count) * 43
        let list = VStack(spacing: 3) {
            ForEach(items) { item in
                let isReaderDisabled = if case .reader(let id) = item.page { id.isEmpty } else { false }
                let isSelected = !isReaderDisabled && item.page == router.workspace
                Button {
                    dismissMenu()
                    router.go(item.page)
                } label: {
                    HStack(spacing: 8) {
                        Image.ic(item.icon).font(.system(size: 13)).frame(width: 20)
                        Text(item.label).font(.system(size: 13))
                        Spacer(minLength: 0)
                        Text(item.shortcut)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                        if isSelected {
                            Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(palette.accent)
                        }
                    }
                    .foregroundStyle(isReaderDisabled ? Color.secondary.opacity(0.5) : Color.primary)
                    .padding(.horizontal, 9).frame(height: 40)
                    .background(Color.primary.opacity(isSelected ? 0.07 : 0),
                                in: RoundedRectangle(cornerRadius: rowRadius, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isReaderDisabled)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }.padding(8)
        if availableHeight < neededHeight {
            ScrollView { list }.scrollIndicators(.hidden)
        } else {
            list.frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    private var directory: some View {
        let rowRadius = CornerRadius.concentric(outer: CornerRadius.floating, inset: 8)
        let blocksById = Dictionary(uniqueKeysWithValues: readerStore.activeBlocks.map { ($0.id, $0) })
        let evidenceByBlock: [String: Set<ReaderEvidence.Kind>] = router.chrome.readerChemistryEvidence.reduce(into: [:]) { map, item in
            for blockId in item.blocks {
                map[blockId, default: []].insert(item.kind)
            }
        }
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("论文逻辑链").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if router.chrome.readerCanToggleMargin && readerStore.viewMode == .text {
                        Button {
                            router.chrome.requestToggleReaderMargin()
                        } label: {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(router.chrome.readerOutlineVisible ? palette.accent : Color.secondary)
                                .frame(width: 26, height: 26)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(router.chrome.readerOutlineVisible ? "收起论文逻辑链" : "展开论文逻辑链")
                        .accessibilityLabel(router.chrome.readerOutlineVisible ? "收起论文逻辑链" : "展开论文逻辑链")
                    }
                    Text("\(readerStore.outlineEntries.count) 个节点")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14).padding(.top, 15).padding(.bottom, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(readerStore.outlineEntries) { entry in
                        if let block = blocksById[entry.blockId] {
                            let kinds = evidenceByBlock[entry.blockId] ?? []
                            Button {
                                readerStore.scrollToBlock(block.id)
                                dismissMenu()
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    if block.pageIdx != nil || !kinds.isEmpty {
                                        HStack(spacing: 5) {
                                            if let page = block.pageIdx {
                                                Text("第 \(page + 1) 页").font(.system(size: 10)).foregroundStyle(.secondary)
                                            }
                                            if kinds.contains(.molecule) {
                                                Text("⬡")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(palette.success)
                                                    .help("包含分子结构证据")
                                            }
                                            if kinds.contains(.reaction) {
                                                Text("⇌")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(palette.amber)
                                                    .help("包含反应证据")
                                            }
                                        }
                                    }
                                    Text(entry.title)
                                        .font(.system(size: entry.heading ? (entry.level == 1 ? 16 : 14.5) : 13.5,
                                                      weight: entry.heading ? .semibold : .regular))
                                        .lineLimit(3).foregroundStyle(.primary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(9).padding(.leading, CGFloat(entry.level - 1) * 10)
                                .background(Color.primary.opacity(block.id == readerStore.activeBlockId ? 0.07 : 0),
                                            in: RoundedRectangle(cornerRadius: rowRadius, style: .continuous))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.padding(8)
            }
        }
        .foregroundStyle(.primary)
    }
}

private struct WorkspaceSidebarMaxHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 600
}

extension EnvironmentValues {
    var workspaceSidebarMaxHeight: CGFloat {
        get { self[WorkspaceSidebarMaxHeightKey.self] }
        set { self[WorkspaceSidebarMaxHeightKey.self] = newValue }
    }
}

/// One desktop layout at every width. A narrow window keeps the same sidebar
/// rail; expanding it reserves its own column until the user clicks outside.
struct WorkspaceSplitLayout<Sidebar: View, Content: View>: View {
    var compact: Bool
    var collapsed: Bool
    @Binding var temporarilyExpanded: Bool
    var floatingCollapsedRail: Bool = false
    var fullBleedContent: Bool = false
    var collapsedToggleTitle: String = "展开侧栏"
    var collapsedToggleLeadingInset: CGFloat = 0
    var onExpandCollapsed: (() -> Void)? = nil
    @ViewBuilder var sidebar: () -> Sidebar
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.trafficLightClearance) private var trafficLightClearance
    @Environment(\.palette) private var palette

    private var railCollapsed: Bool { compact ? !temporarilyExpanded : collapsed }
    private var overlaysCollapsed: Bool { floatingCollapsedRail && railCollapsed }
    private var reservedWidth: CGFloat {
        railCollapsed ? WorkspaceLayoutSpec.railWidth : WorkspaceLayoutSpec.expandedSidebarWidth
    }

    private var contentLeadingInset: CGFloat {
        if floatingCollapsedRail {
            (!compact && !railCollapsed) ? (WorkspaceLayoutSpec.expandedSidebarWidth + WorkspaceLayoutSpec.columnGap) : 0
        } else {
            (compact ? WorkspaceLayoutSpec.railWidth : reservedWidth) + WorkspaceLayoutSpec.columnGap
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let outer = WorkspaceLayoutSpec.outerMargin
            let innerWidth = max(0, geometry.size.width - outer * 2)
            let innerHeight = max(0, geometry.size.height - outer)
            let sidebarTopOffset = WorkspaceLayoutSpec.topBarOffset(trafficLightClearance: trafficLightClearance)
            let sidebarBottomClearance = outer + WorkspaceLayoutSpec.navBarHeight + WorkspaceLayoutSpec.columnGap
            let sidebarHeight = max(ControlSpec.height, innerHeight - sidebarTopOffset - sidebarBottomClearance)

            ZStack(alignment: .topLeading) {
                Group {
                    if fullBleedContent {
                        content()
                            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                            .disabled(compact && temporarilyExpanded)
                            .accessibilityHidden(compact && temporarilyExpanded)
                    } else {
                        content()
                            .padding(.leading, contentLeadingInset)
                            .frame(width: innerWidth, height: innerHeight, alignment: .topLeading)
                            .offset(x: outer, y: outer)
                            .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: contentLeadingInset)
                            .disabled(compact && temporarilyExpanded)
                            .accessibilityHidden(compact && temporarilyExpanded)
                    }
                }
                .zIndex(0)

                if floatingCollapsedRail, let onExpandCollapsed {
                    PillIconButton(
                        title: collapsedToggleTitle,
                        icon: Ic.panelLeft,
                        size: ControlSpec.height
                    ) {
                        withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
                            onExpandCollapsed()
                        }
                    }
                    .environment(\.floatingSurface, fullBleedContent)
                    .opacity(overlaysCollapsed ? 1 : 0)
                    .scaleEffect(overlaysCollapsed ? 1 : 0.84)
                    .allowsHitTesting(overlaysCollapsed)
                    .disabled(!overlaysCollapsed)
                    .accessibilityHidden(!overlaysCollapsed)
                    .offset(x: outer + collapsedToggleLeadingInset, y: outer + sidebarTopOffset)
                    .animation(
                        reduceMotion ? nil : (overlaysCollapsed ? .easeOut(duration: 0.20).delay(0.08) : .easeOut(duration: 0.14)),
                        value: overlaysCollapsed
                    )
                    .zIndex(1)
                }

                ZStack {
                    if compact && temporarilyExpanded {
                        OutsideDismissArea(label: "点击空白收起侧栏", dimOpacity: palette.dark ? 0.24 : 0.10) {
                            withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
                                temporarilyExpanded = false
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: temporarilyExpanded)
                .zIndex(2)

                Group {
                    if floatingCollapsedRail {
                        slidingSidebarCard(
                            sidebarHeight: sidebarHeight,
                            sidebarTopOffset: sidebarTopOffset,
                            outerMargin: outer
                        )
                    } else {
                        sidebar()
                            .environment(\.workspaceSidebarMaxHeight, sidebarHeight)
                            .frame(width: reservedWidth, alignment: .top)
                            .frame(maxHeight: sidebarHeight, alignment: .top)
                            .offset(x: outer, y: outer + sidebarTopOffset)
                            .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: reservedWidth)
                    }
                }
                .zIndex(3)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
        }
        .onChange(of: compact) { _, _ in temporarilyExpanded = false }
        .onExitCommand {
            if temporarilyExpanded {
                withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
                    temporarilyExpanded = false
                }
            }
        }
    }

    @ViewBuilder
    private func slidingSidebarCard(sidebarHeight: CGFloat, sidebarTopOffset: CGFloat, outerMargin: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: CornerRadius.floating, style: .continuous)
        let isFloatingOverlay = compact || fullBleedContent
        let parkedX = -(WorkspaceLayoutSpec.expandedSidebarWidth + outerMargin + 16)

        sidebar()
            .frame(width: WorkspaceLayoutSpec.expandedSidebarWidth, height: sidebarHeight, alignment: .top)
            .clipShape(shape)
            .liquidContainerShape(cornerRadius: CornerRadius.floating)
            .contentShape(shape)
            .environment(\.insideGlassPanel, true)
            .environment(\.floatingSurface, false)
            .environment(\.drawerSurface, false)
            .background {
                GlassSurface(shape: shape, tint: nil, interactive: false, bordered: true)
                    .environment(\.floatingSurface, isFloatingOverlay)
                    .shadow(color: isFloatingOverlay ? palette.shadowFloat : palette.shadowCard,
                            radius: isFloatingOverlay ? 16 : 12,
                            y: isFloatingOverlay ? 6 : 4)
            }
            .opacity(overlaysCollapsed ? 0 : 1)
            .allowsHitTesting(!overlaysCollapsed)
            .disabled(overlaysCollapsed)
            .accessibilityHidden(overlaysCollapsed)
            .offset(x: overlaysCollapsed ? parkedX : outerMargin, y: outerMargin + sidebarTopOffset)
            .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: overlaysCollapsed)
            .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: compact)
    }
}

/// A real control prevents window-background dragging from swallowing a click
/// intended to dismiss an overlay in a titlebar-free workspace.
struct OutsideDismissArea: View {
    let label: String
    var dimOpacity: Double = 0
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Color.black.opacity(dimOpacity).contentShape(Rectangle())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
