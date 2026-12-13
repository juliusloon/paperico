import SwiftUI

/// One responsive reader shell: document, margin chain, and trailing floating cards.
struct ReaderPage: View {
    let paperId: String

    @Environment(\.palette) private var palette
    @Environment(\.containerWidth) private var containerWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppServices.self) private var services
    @Environment(ReaderStore.self) private var readerStore
    @Environment(Router.self) private var router
    @Environment(ChatStore.self) private var chatStore

    @State private var leftWidth: CGFloat = LocalPrefs.leftWidth > 0 ? LocalPrefs.leftWidth : 250
    @State private var rightWidth: CGFloat = LocalPrefs.rightWidth > 0 ? LocalPrefs.rightWidth : 370
    @State private var compactOutlineExpanded = false
    @State private var presentsHiddenPanels = false
    @State private var original: ChemicalSourcePreview?
    @State private var hideInspector = false
    @State private var destination = Router.Destination(tab: .overview)
    @State private var evidence: [ReaderEvidence] = []
    @State private var evidenceError = ""
    private struct Focus: Equatable {
        let document: String
        let item: String
        let kind: ReaderEvidence.Kind

        init(_ document: String, _ item: String, _ kind: ReaderEvidence.Kind) {
            self.document = document
            self.item = item
            self.kind = kind
        }

        init(_ record: ReaderEvidence) {
            self.init(record.document, record.item, record.kind)
        }
    }
    @State private var activeEvidence: Focus?
    @State private var requestID = UUID()
    @State private var refreshID = UUID()
    @State private var showWorkflow = false

    private var paperStatus: PaperStatus? { readerStore.paper?.paper.statusEnum }
    private var canPresentInspector: Bool {
        readerStore.paper?.paper.id == paperId && !readerStore.loading
    }

    private var isWideWindow: Bool { ReaderOutlineLayout.isWideWindow(containerWidth) }
    private var readerCanToggleMargin: Bool { canPresentInspector }

    private func isOutlineVisible(for shellWidth: CGFloat) -> Bool {
        let inline = floatingPanelsFit(shellWidth) && !hideInspector
        let readingWidth = shellWidth - (inline ? rightWidth + 24 : 0)
        return ReaderOutlineLayout.isOutlineVisible(
            shellWidth: shellWidth,
            readingWidth: readingWidth,
            leftPanelCollapsed: readerStore.leftPanelCollapsed,
            compactOutlineExpanded: compactOutlineExpanded
        )
    }

    private func toggleLeftPanel(shellWidth: CGFloat) {
        let inline = floatingPanelsFit(shellWidth) && !hideInspector
        let result = ReaderOutlineLayout.toggledState(
            shellWidth: shellWidth,
            inlineInspectorVisible: inline,
            rightPanelFootprint: rightWidth + 24,
            leftPanelCollapsed: readerStore.leftPanelCollapsed,
            compactOutlineExpanded: compactOutlineExpanded
        )
        readerStore.leftPanelCollapsed = result.leftPanelCollapsed
        compactOutlineExpanded = result.compactOutlineExpanded
        if result.shouldHideInspector {
            hideInspector = true
        }
        if result.shouldDismissInspectorOverlay {
            presentsHiddenPanels = false
        }
        if result.shouldDismissDirectory, router.chrome.menuSection == .directory {
            withAnimation(reduceMotion ? nil : LiquidMotion.menu) {
                router.chrome.dismissMenu()
            }
        }
        syncChrome()
    }

    private func syncChrome() {
        let canToggle = readerCanToggleMargin
        let outlineVisible = canPresentInspector && isOutlineVisible(for: containerWidth)
        if router.chrome.readerCanToggleMargin != canToggle {
            router.chrome.readerCanToggleMargin = canToggle
        }
        if router.chrome.readerOutlineVisible != outlineVisible {
            router.chrome.readerOutlineVisible = outlineVisible
        }
        if router.chrome.readerInspectorOverlayVisible != presentsHiddenPanels {
            router.chrome.readerInspectorOverlayVisible = presentsHiddenPanels
        }
    }

    var body: some View {
        Group {
            if readerStore.loading {
                readerState {
                    ProgressView().controlSize(.regular)
                    Text("正在打开论文工作台…")
                }
            } else if readerStore.paper == nil || (readerStore.paper?.paper.id != paperId && !readerStore.error.isEmpty) {
                readerState {
                    Image.ic(Ic.alertCircle).font(.system(size: 26))
                    Text(readerStore.error.isEmpty ? "没有找到这篇论文" : readerStore.error)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        PrimaryActionButton(title: "重新载入") {
                            Task { await readerStore.fetchPaper(id: paperId) }
                        }
                        BackToLibraryButton()
                            .buttonStyle(LiquidActionButtonStyle())
                    }
                }
            } else {
                if readerStore.paper?.paper.id == paperId { desktopReader }
                else { ProgressView() }
            }
        }
        .background(Color.clear)
        .environment(\.trafficLightClearance, 0)
        .onAppear {
            destination = router.inspector
            if canPresentInspector, (destination.tab != .overview || router.inspector.showConversation) {
                presentsHiddenPanels = !floatingPanelsFit(containerWidth)
            } else if !canPresentInspector {
                presentsHiddenPanels = false
            }
            syncChrome()
        }
        .onChange(of: containerWidth) { oldWidth, newWidth in
            if ReaderOutlineLayout.isWideWindow(oldWidth) != ReaderOutlineLayout.isWideWindow(newWidth) {
                compactOutlineExpanded = false
            }
            syncChrome()
        }
        .onChange(of: hideInspector) { _, _ in syncChrome() }
        .onChange(of: rightWidth) { _, _ in syncChrome() }
        .onChange(of: presentsHiddenPanels) { _, _ in syncChrome() }
        .onChange(of: canPresentInspector) { _, ready in
            if !ready { presentsHiddenPanels = false }
            syncChrome()
        }
        .onChange(of: readerStore.leftPanelCollapsed) { _, _ in syncChrome() }
        .onChange(of: compactOutlineExpanded) { _, _ in syncChrome() }
        .onChange(of: router.chrome.readerToggleMarginRequest) { _, _ in
            guard canPresentInspector, readerStore.viewMode == .text else { return }
            toggleLeftPanel(shellWidth: containerWidth)
        }
        .task(id: paperId) { await bootstrap() }
        .task(id: "\(refreshID)-\(services.chemistry.changeVersion)-\(readerStore.paper?.paper.id ?? "")-\(paperStatus?.rawValue ?? "")") {
            guard let detail = readerStore.paper, detail.paper.id == paperId else { return }
            do {
                let items = try await services.library.readerEvidence(paperId: paperId, blocks: detail.blocks)
                guard !Task.isCancelled else { return }
                evidence = items
                router.chrome.readerChemistryEvidence = items
                evidenceError = ""
            } catch {
                if !Task.isCancelled { evidenceError = error.localizedDescription }
            }
        }
        .task(id: "\(paperId):\(services.pipeline.isProcessing(paperId))") { await pollLoop() }
        .task { await perfLoop() }
        .onChange(of: readerStore.attachedContext.count) { oldValue, newValue in
            guard newValue > oldValue else { return }
            hideInspector = false
            presentsHiddenPanels = !floatingPanelsFit(containerWidth)
        }
    }

    private func openChemistry(tab: Router.Inspector, workflow: Bool) {
        original = nil
        activeEvidence = nil
        showWorkflow = workflow
        destination = Router.Destination(tab: tab)
        requestID = UUID()
        hideInspector = false
        presentsHiddenPanels = !floatingPanelsFit(containerWidth)
    }

    private func selectEvidence(_ item: ReaderEvidence?, workflow: Bool = false) {
        original = nil
        activeEvidence = item.map(Focus.init)
        showWorkflow = workflow
        destination = Router.Destination(tab: item.map { $0.kind == .molecule ? .molecules : .reactions }
                                            ?? (workflow ? .molecules : .overview),
                                         document: item?.document, item: item?.item)
        requestID = UUID()
        hideInspector = false
        presentsHiddenPanels = !floatingPanelsFit(containerWidth)
    }

    private func bootstrap() async {
        if !canPresentInspector { presentsHiddenPanels = false }
        chatStore.bind(to: paperId)
        LocalPrefs.lastPaperId = paperId
        let startedAt = ReaderPerf.start("reader.open(\(paperId))")
        if readerStore.paper?.paper.id != paperId {
            await readerStore.fetchPaper(id: paperId)
        }
        guard !Task.isCancelled else { return }
        await chatStore.fetchSessions(paperId: paperId)
        guard !Task.isCancelled else { return }
        if let source = router.pendingCitationSource, source.paperId == paperId {
            if let blockId = source.blockId { readerStore.scrollToBlock(blockId, centered: true) }
            router.pendingCitationSource = nil
        }
        ReaderPerf.end("reader.open(\(paperId))", startedAt: startedAt)
    }

    /// 轮询改成"轻量 status + 按需整篇重载"。
    ///
    /// 原来在论文处于 processing 状态时,每 3.5s 拉一次完整的 paper detail
    /// (实测 414 KB / 181 block),替换 store 里的整个 `paper` → 文档里每一个
    /// 视图失效重建。处理中的论文几乎点不动,就是这个循环造成的。
    private func pollLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if Task.isCancelled { return }
            // 已就绪/出错:没有再轮询的必要,直接退出循环。
            guard let current = paperStatus,
                  current.isActive || services.pipeline.isProcessing(paperId) else { return }
            guard let status = await services.pipeline.status(paperId: paperId) else { continue }
            let next = PaperStatus(raw: status.status)
            // 同一阶段只更新轻量状态；单次分析全部校验落盘后才整篇刷新。
            if next == current {
                readerStore.applyStatus(status)
                continue
            }
            await readerStore.refreshPaper(id: paperId)
            if !next.isActive { return }
        }
    }

    /// 性能采样输出(默认关闭,见 Support/ReaderPerf.swift)。
    private func perfLoop() async {
        guard ReaderPerf.isEnabled else { return }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if Task.isCancelled { return }
            ReaderPerf.dumpSummary()
        }
    }

    private func readerState<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 10) {
            content()
        }
        .font(.system(size: 12))
        .foregroundStyle(palette.gray500)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
    }

    // MARK: desktop shell

    private var desktopReader: some View {
        GeometryReader { shell in
            let visible = floatingPanelsFit(shell.size.width) && !hideInspector
            // The overlay can use the window's available width; its 12pt outer
            // margins still leave room to dismiss without squeezing the chat.
            let drawerWidth = visible ? rightWidth : min(rightWidth, max(0, shell.size.width - 24))
            ZStack(alignment: .trailing) {
                ReadingArea(toolsObscured: presentsHiddenPanels && !visible,
                            inspectorVisible: visible || presentsHiddenPanels,
                            inspectorTab: destination.tab,
                            leftWidth: $leftWidth,
                            shellWidth: shell.size.width,
                            outlineVisible: isOutlineVisible(for: shell.size.width),
                            evidence: evidence,
                            evidenceError: evidenceError,
                            selectedEvidence: evidence.firstIndex { Focus($0) == activeEvidence } ?? -1,
                            onEvidence: { selectEvidence($0) },
                            onToggleInspector: {
                                if floatingPanelsFit(shell.size.width) {
                                    hideInspector.toggle()
                                    presentsHiddenPanels = false
                                } else {
                                    hideInspector = false
                                    presentsHiddenPanels.toggle()
                                }
                            }, onToggleOutline: {
                                toggleLeftPanel(shellWidth: shell.size.width)
                            }, onToggleDirectory: {
                                presentsHiddenPanels = false
                                withAnimation(reduceMotion ? nil : LiquidMotion.menu) {
                                    router.chrome.toggleMenu(.directory)
                                }
                            }, onOpenChemistry: { tab, workflow in
                                openChemistry(tab: tab, workflow: workflow)
                            }, onRefreshEvidence: {
                                refreshID = UUID()
                            })
                    .environment(\.containerWidth, shell.size.width - (visible ? rightWidth + 24 : 0))
                    .disabled(original != nil)
                    .accessibilityHidden(original != nil)
                    .overlay {
                        if let original {
                            SourceComparison(selection: original) { self.original = nil }
                                .id(original.id)
                        }
                    }
                    .padding(.trailing, visible ? rightWidth + 24 : 0)
                    .accessibilityHidden(presentsHiddenPanels && !visible)
                if !visible, presentsHiddenPanels {
                    OutsideDismissArea(label: "收起论文信息与问答", dimOpacity: palette.dark ? 0.28 : 0.14) {
                        presentsHiddenPanels = false
                    }
                    .transition(.opacity)
                }
                // Keep the card and chat state mounted when switching between inline and drawer presentation.
                RightPanel(destination: $destination, requestID: requestID, workflow: showWorkflow,
                           evidence: evidence, evidenceError: evidenceError, select: selectEvidence,
                           focused: { document, id, kind in
                    activeEvidence = id.map { Focus(document, $0, kind) }
                }, refresh: { refreshID = UUID() }, close: {
                    if visible { hideInspector = true }
                    presentsHiddenPanels = false
                }, revealEvidence: { original = nil; presentsHiddenPanels = false },
                showSource: { value in
                    original = value
                    presentsHiddenPanels = false
                })
                    .environment(\.drawerSurface, !visible)
                    .frame(width: drawerWidth)
                    .padding(.trailing, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 12)
                    .padding(.leading, 12)
                    .offset(x: visible || presentsHiddenPanels ? 0 : drawerWidth + 24)
                    .allowsHitTesting(visible || presentsHiddenPanels)
                    .accessibilityHidden(!visible && !presentsHiddenPanels)
                if visible {
                    resizeHandle(shellWidth: shell.size.width)
                        .frame(width: 12)
                        .padding(.trailing, rightWidth + 12)
                        .transition(.opacity)
                }
            }
            .clipped()
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: presentsHiddenPanels)
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: visible)
            .onChange(of: visible) { _, inline in
                if inline { presentsHiddenPanels = false }
            }
            .onChange(of: destination.tab) { _, value in
                original = nil
                if value == .overview { activeEvidence = nil }
            }
            .onChange(of: readerStore.pendingScrollTarget) { _, target in if target != nil { original = nil } }
            .onExitCommand {
                if presentsHiddenPanels { presentsHiddenPanels = false }
                else { original = nil }
            }
        }
    }

    private func floatingPanelsFit(_ width: CGFloat) -> Bool {
        // Both document modes use the same shell breakpoint, so switching to
        // PDF never moves the toolbar by suddenly inserting the right cards.
        return width >= 480 + rightWidth + 24
    }

    private func resizeHandle(shellWidth: CGFloat) -> some View {
        ReaderDivider(axis: .horizontal, label: "调整右侧卡片宽度") { translation in
            let base = dragStartRightWidth ?? rightWidth
            if dragStartRightWidth == nil { dragStartRightWidth = rightWidth }
            let candidate = base - translation
            let clamped = min(520, max(310, candidate))
            let limit = shellWidth - 480 - 24
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                rightWidth = max(310, min(clamped, max(310, limit)))
            }
        } onEnd: {
            dragStartRightWidth = nil
            LocalPrefs.rightWidth = rightWidth
        }
    }

    @State private var dragStartRightWidth: CGFloat?

}

struct BackToLibraryButton: View {
    @Environment(Router.self) private var router

    var body: some View {
        Button("返回论文库") {
            router.go(.library)
        }
    }
}
