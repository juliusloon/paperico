import PDFKit
import SwiftUI

enum ReaderViewMode: String {
    case text, pdf
}

/// Mirrors reader/ReadingArea.tsx — floating tools, margin-outline document,
/// processing/error stages, progress tracking, block flash highlighting.
struct ReadingArea: View {
    @Environment(\.palette) private var palette
    @Environment(\.containerWidth) private var containerWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(ReaderStore.self) private var readerStore
    @Environment(AppServices.self) private var services

    @Environment(Router.self) private var router
    var toolsObscured = false
    var inspectorVisible = false
    var inspectorTab: Router.Inspector = .overview
    @Binding var leftWidth: CGFloat
    let shellWidth: CGFloat
    let outlineVisible: Bool
    let evidence: [ReaderEvidence]
    var evidenceError: String = ""
    let selectedEvidence: Int
    let onEvidence: (ReaderEvidence) -> Void

    @State private var viewModeOverride: ReaderViewMode?
    @State private var pdfVisited = false
    @State private var textProgress: Double = 0
    @State private var pdfProgress: Double = 0
    @State private var pdfZoom: Double = 1
    @State private var pdfState = SharedPdfState()
    let onToggleInspector: () -> Void
    let onToggleOutline: () -> Void
    let onToggleDirectory: () -> Void
    var onOpenChemistry: ((Router.Inspector, Bool) -> Void)? = nil
    var onRefreshEvidence: (() -> Void)? = nil
    @AppStorage(ReaderShortcuts.storageKey) private var shortcutData = Data()
    @State private var retranslateBusy = false
    @State private var retranslateRequestedFor = ""
    @State private var retranslateError = ""
    @State private var confirmRetranslate = false
    @State private var retranslateStartedAt: Date?
    @State private var retranslateCompleted = false
    @State private var blockRetranslateBusy = false
    @State private var blockRetranslateError = ""
    @State private var confirmDiscardBodyEdits = false
    @State private var recoveryMode: PaperPipeline.RecoveryMode = .reparse

    private var paper: PaperListItem? { readerStore.paper?.paper }
    private var blocks: [Block] { readerStore.paper?.blocks ?? [] }
    private var paperId: String { paper?.id ?? "" }

    private var viewMode: ReaderViewMode {
        if let override = viewModeOverride { return override }
        if !paperId.isEmpty { return LocalPrefs.readerMode(paperId: paperId) == "pdf" ? .pdf : .text }
        return .text
    }

    private var compactEditBar: Bool { containerWidth < 680 }
    private var moleculeEntries: [ReaderEvidence] { evidence.filter { $0.kind == .molecule } }
    private var reactionEntries: [ReaderEvidence] { evidence.filter { $0.kind == .reaction } }
    private let effectiveButtonSize: CGFloat = 42
    private let effectiveIconSize: CGFloat = 16.5
    private let effectiveSpacing: CGFloat = 7
    private var pagePillWidth: CGFloat { viewMode == .pdf ? 90 : 78 }
    private var zoomPillWidth: CGFloat { viewMode == .pdf ? 90 : 82 }
    private let scaleButtonWidth: CGFloat = 24
    private var outlineWidth: CGFloat {
        ReaderOutlineLayout.effectiveOutlineWidth(
            preferred: leftWidth,
            readingWidth: containerWidth,
            visible: outlineVisible
        )
    }
    private var paperProcessing: Bool {
        guard let status = paper?.statusEnum else { return false }
        return status.isActive || services.pipeline.isProcessing(paperId)
    }
    private var activeProgress: Double { viewMode == .pdf ? pdfProgress : textProgress }

    private var retranslateActive: Bool {
        retranslateBusy || (retranslateRequestedFor == paperId && paperProcessing && !retranslateRequestedFor.isEmpty)
    }

    private var backgroundRetranslateError: String? {
        guard retranslateRequestedFor == paperId,
              !services.pipeline.isProcessing(paperId),
              paper?.statusEnum == .error,
              let message = paper?.errorMessage, !message.isEmpty else { return nil }
        return "重新翻译失败：\(message)"
    }

    var body: some View {
        ZStack(alignment: .top) {
            if viewMode == .text {
                textReadingScroll
            }
            if pdfVisited, !paperId.isEmpty {
                PdfReadingArea(
                    paperId: paperId,
                    layout: services.library.layout,
                    zoom: $pdfZoom,
                    progress: $pdfProgress,
                    shared: pdfState,
                    onAttachSelection: { snippet in
                        readerStore.addAttachedContext(AttachedContext(
                            type: "text_selection", refBlockId: nil, refEntityId: nil, snippet: snippet
                        ))
                    }
                )
                .opacity(viewMode == .pdf ? 1 : 0)
                .allowsHitTesting(viewMode == .pdf)
                .accessibilityHidden(viewMode != .pdf)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 8) {
                floatingTools
                if readerStore.bodyEditMode && viewMode == .text {
                    bodyEditBar
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if retranslateActive {
                    retranslationProgress.transition(.opacity)
                }
                if retranslateCompleted {
                    retryBanner(icon: Ic.check, spinner: false, text: "重新翻译完成，正文与论文简介已更新。", color: palette.success)
                }
                if let error = visibleRetranslateError {
                    retryBanner(icon: Ic.alertTriangle, spinner: false, text: error, color: palette.danger)
                        .transition(.opacity)
                }
            }
            .padding(.top, WorkspaceLayoutSpec.outerMargin)
            .padding(.trailing, WorkspaceLayoutSpec.outerMargin)
            .padding(.leading, 80)
            .opacity(toolsObscured ? 0 : 1)
            .allowsHitTesting(!toolsObscured)
            .accessibilityHidden(toolsObscured)
        }
        .overlay(alignment: .bottomTrailing) {
            if paper != nil {
                floatingChemistryDock
                    .padding(.trailing, WorkspaceLayoutSpec.outerMargin)
                    .padding(.bottom, WorkspaceLayoutSpec.outerMargin)
                    .opacity(toolsObscured ? 0 : 1)
                    .allowsHitTesting(!toolsObscured)
                    .accessibilityHidden(toolsObscured)
            }
        }
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                let clampedProgress = min(100, max(0, activeProgress.isFinite ? activeProgress : 0))
                Rectangle()
                    .fill(palette.accent)
                    .frame(width: geo.size.width * clampedProgress / 100, height: 2)
            }
            .frame(height: 2)
            .allowsHitTesting(false)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: activeProgress)
        }
        .background(Color.clear)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: readerStore.bodyEditMode)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: retranslateActive)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: visibleRetranslateError == nil)
        .alert("放弃未保存的正文修改？", isPresented: $confirmDiscardBodyEdits) {
            Button("继续编辑", role: .cancel) {}
            Button("放弃并退出", role: .destructive) {
                cancelAndExitBodyEdit()
            }
        } message: {
            Text("当前存在尚未保存的排版或文本改动，退出后将恢复为修改前的正文。")
        }
        .alert("重新翻译这篇论文？", isPresented: $confirmRetranslate) {
            Button("取消", role: .cancel) {}
            Button("重新翻译") {
                Task {
                    if readerStore.bodyEditMode {
                        let saved = await readerStore.saveBodyEdits()
                        if !saved { return }
                    }
                    await handleRetranslate()
                }
            }
        } message: {
            Text(readerStore.bodyEditMode
                 ? "将先保存当前正文结构修改，再重新生成全文译文、逻辑链和论文简介（调用已配置的模型）。对话和笔记会保留。"
                 : "将重新生成全文译文、逻辑链和论文简介，并调用已配置的模型。成功后替换现有结果；对话和笔记会保留。")
        }
        .onChange(of: services.pipeline.isProcessing(paperId)) { wasProcessing, processing in
            guard wasProcessing, !processing, retranslateRequestedFor == paperId else { return }
            Task {
                await readerStore.refreshPaper(id: paperId)
                retranslateCompleted = paper?.statusEnum == .ready
                if let failure = services.pipeline.failures[paperId] { retranslateError = failure }
                if retranslateCompleted {
                    try? await Task.sleep(for: .seconds(6))
                    retranslateCompleted = false
                }
            }
        }
        .background {
            let keys = ReaderShortcuts(data: shortcutData)
            ShortcutEventView { event in
                guard isEnabled, !paperId.isEmpty, router.page == .reader(paperId: paperId),
                      !readerStore.editingBodyField, !readerStore.editingAnnotation,
                      let key = ReaderKey(event), let action = keys.action(for: key) else { return false }
                guard !event.isARepeat else { return true }
                switch action {
                case .outline:
                    switch ReaderOutlineLayout.shortcutTarget(
                        shellWidth: shellWidth,
                        isPDF: viewMode == .pdf,
                        outlineVisible: outlineVisible
                    ) {
                    case .marginOutline: onToggleOutline()
                    case .directoryMenu: onToggleDirectory()
                    }
                case .inspector: onToggleInspector()
                case .document: toggleViewMode()
                case .language:
                    guard viewMode == .text else { return false }
                    toggleLanguage()
                }
                return true
            }
        }
        .onAppear { hydrateLocalState() }
        .onChange(of: paperId) { _, _ in hydrateLocalState() }
    }

    private var visibleRetranslateError: String? {
        if !readerStore.bodyEditError.isEmpty { return readerStore.bodyEditError }
        if !blockRetranslateError.isEmpty { return blockRetranslateError }
        return retranslateError.isEmpty ? backgroundRetranslateError : retranslateError
    }

    private func hydrateLocalState() {
        guard !paperId.isEmpty else { return }
        if viewModeOverride == nil {
            let stored: ReaderViewMode = LocalPrefs.readerMode(paperId: paperId) == "pdf" ? .pdf : .text
            viewModeOverride = stored
            pdfVisited = stored == .pdf
        }
        // Chat chips / MetaCard / outline jumps branch on the active surface (T2.3).
        readerStore.setViewMode(viewMode)
        textProgress = LocalPrefs.textProgress(paperId: paperId)
        pdfProgress = LocalPrefs.pdfProgress(paperId: paperId)
        pdfZoom = min(2.4, max(0.6, LocalPrefs.pdfZoom(paperId: paperId)))
        if retranslateRequestedFor != paperId {
            retranslateError = ""
            blockRetranslateError = ""
        }
    }

    // MARK: floating tools

    private var floatingTools: some View {
        GlassGroup(spacing: effectiveSpacing) {
            HStack(spacing: effectiveSpacing) {
                PillIconButton(title: viewMode == .text ? "查看原始 PDF" : "返回文本精读",
                               icon: viewMode == .text ? Ic.fileText : Ic.fileType,
                               active: viewMode == .pdf, size: effectiveButtonSize, iconSize: effectiveIconSize) { toggleViewMode() }
                    .accessibilityValue(viewMode == .pdf ? "原始 PDF" : "文本精读")
                    .accessibilityAddTraits(viewMode == .pdf ? .isSelected : [])
                PillIconButton(title: viewMode == .pdf ? "PDF 模式不提供译文切换" : "切换原文与双语，右键选择译文",
                               icon: readerStore.bilingualMode == .original ? Ic.pilcrow : Ic.languages,
                               active: viewMode == .text && readerStore.bilingualMode != .original,
                               size: effectiveButtonSize, iconSize: effectiveIconSize) {
                    toggleLanguage()
                }
                .contextMenu {
                    Button("原文") { readerStore.setBilingualMode(.original) }
                    Button("双语") { readerStore.setBilingualMode(.bilingual) }
                    Button("译文") { readerStore.setBilingualMode(.translation) }
                }
                .disabled(viewMode == .pdf)
                .accessibilityValue(viewMode == .pdf ? "不可用" : (readerStore.bilingualMode == .original ? "原文" : (readerStore.bilingualMode == .bilingual ? "双语" : "译文")))
                .accessibilityAddTraits(viewMode == .text && readerStore.bilingualMode != .original ? .isSelected : [])
                Button {
                    if readerStore.bodyEditMode {
                        Task { await saveAndExitBodyEdit() }
                    } else {
                        blockRetranslateError = ""
                        readerStore.enterBodyEditMode()
                    }
                } label: {
                    Group {
                        if retranslateActive || blockRetranslateBusy || readerStore.savingBodyEdits {
                            SpinnerIcon(size: effectiveIconSize)
                        } else {
                            Image.ic(Ic.pencil).font(.system(size: effectiveIconSize, weight: .medium))
                        }
                    }
                    .foregroundStyle((readerStore.bodyEditMode || retranslateActive || blockRetranslateBusy) ? palette.accent : palette.gray600)
                    .frame(width: effectiveButtonSize, height: effectiveButtonSize)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .contentShape(.focusEffect, Circle())
                .liquidTool(tint: (readerStore.bodyEditMode || retranslateActive) ? palette.accentFaint : nil)
                .disabled(paper == nil || blocks.isEmpty || paperProcessing || retranslateBusy || viewMode == .pdf || blockRetranslateBusy || readerStore.savingBodyEdits)
                .contextMenu {
                    if !paperProcessing && !retranslateBusy && !blocks.isEmpty {
                        Button("重新翻译全文") { confirmRetranslate = true }
                    }
                }
                .help(viewMode == .pdf ? "请切换到文本精读模式编辑正文" : (readerStore.bodyEditMode ? "保存并退出编辑" : "编辑正文、译文与逻辑链"))
                .accessibilityLabel(readerStore.bodyEditMode ? "保存并退出编辑" : "编辑正文")
                .accessibilityAddTraits(readerStore.bodyEditMode ? .isSelected : [])
                if viewMode == .pdf {
                    HStack(spacing: 0) {
                        scaleButton(icon: "chevron.left", help: "上一页") { pdfState.pdfView?.goToPreviousPage(nil) }
                            .disabled(pdfState.pageNumber <= 1)
                        Text("\(pdfState.pageNumber)/\(pdfState.pageCount)")
                            .monospacedDigit().font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.gray700)
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity)
                        scaleButton(icon: "chevron.right", help: "下一页") { pdfState.pdfView?.goToNextPage(nil) }
                            .disabled(pdfState.pageNumber >= pdfState.pageCount)
                    }.frame(width: pagePillWidth, height: effectiveButtonSize).liquidTool()
                } else {
                    HStack(spacing: 5) {
                        ZStack {
                            Circle().stroke(palette.gray300, lineWidth: 2.0)
                            Circle().trim(from: 0, to: activeProgress / 100)
                                .stroke(palette.accent, style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }.frame(width: 15, height: 15)
                        Text("\(Int(activeProgress.rounded()))%")
                            .font(.system(size: 12.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(palette.gray700)
                    }
                    .frame(width: pagePillWidth, height: effectiveButtonSize).liquidTool()
                    .help("阅读进度")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("阅读进度")
                    .accessibilityValue("\(Int(activeProgress.rounded()))%")
                }
                HStack(spacing: 0) {
                    scaleButton(icon: "minus", help: "缩小") { changeReadingScale(-1) }.keyboardShortcut("-")
                    if viewMode == .pdf {
                        Button {
                            pdfZoom = 1
                            LocalPrefs.setPdfZoom(1, paperId: paperId)
                        } label: {
                            Text("\(Int((pdfZoom * 100).rounded()))%")
                                .lineLimit(1).minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).monospacedDigit()
                            .foregroundStyle(palette.gray700)
                            .help("适合宽度")
                            .accessibilityLabel("适合宽度")
                    } else {
                        Text("\(Int(readerStore.fontSize))").font(.system(size: 12.5, weight: .medium))
                            .monospacedDigit().foregroundStyle(palette.gray700)
                            .frame(maxWidth: .infinity)
                    }
                    scaleButton(icon: "plus", help: "放大") { changeReadingScale(1) }.keyboardShortcut("+")
                }.frame(width: zoomPillWidth, height: effectiveButtonSize).liquidTool()
                PillIconButton(
                    title: inspectorVisible ? "收起论文信息与问答" : "展开论文信息与问答",
                    icon: "sidebar.right",
                    active: inspectorVisible,
                    size: effectiveButtonSize,
                    iconSize: effectiveIconSize,
                    action: onToggleInspector
                )
            }
        }
    }

    private var floatingChemistryDock: some View {
        GlassGroup(spacing: effectiveSpacing) {
            HStack(spacing: effectiveSpacing) {
                chemistryPillButton(
                    tab: .molecules,
                    icon: "hexagon",
                    title: "分子档案",
                    entries: moleculeEntries
                )
                chemistryPillButton(
                    tab: .reactions,
                    icon: "arrow.left.arrow.right",
                    title: "反应记录",
                    entries: reactionEntries
                )
            }
        }
        .environment(\.floatingSurface, true)
    }

    private func chemistryPillButton(
        tab: Router.Inspector,
        icon: String,
        title: String,
        entries: [ReaderEvidence]
    ) -> some View {
        let active = inspectorVisible && inspectorTab == tab
        let showCount = !entries.isEmpty
        return Button {
            if active {
                onOpenChemistry?(.overview, false)
            } else if !entries.isEmpty {
                onOpenChemistry?(tab, false)
            } else {
                onOpenChemistry?(tab, true)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: effectiveIconSize, weight: .medium))
                if showCount {
                    Text("\(entries.count)")
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                }
            }
            .foregroundStyle(active ? palette.accent : palette.gray700)
            .padding(.horizontal, showCount ? 13 : 0)
            .frame(minWidth: effectiveButtonSize)
            .frame(height: effectiveButtonSize)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, Capsule(style: .continuous))
        .liquidTool(tint: active ? palette.accentFaint : nil)
        .help("\(title)\(entries.isEmpty ? "（点击开始识别，右键查看菜单）" : "（\(entries.count) 项，右键直接定位）")")
        .accessibilityLabel(entries.isEmpty ? title : "\(title) \(entries.count)")
        .accessibilityAddTraits(active ? .isSelected : [])
        .contextMenu {
            Button("打开\(title)", systemImage: icon) {
                onOpenChemistry?(tab, false)
            }
            Button("识别与任务", systemImage: "sparkles") {
                onOpenChemistry?(tab, true)
            }
            if !evidenceError.isEmpty {
                Divider()
                Text(evidenceError)
                Button("重新载入证据") { onRefreshEvidence?() }
            }
            if !entries.isEmpty {
                Divider()
                ForEach(entries.indices, id: \.self) { index in
                    let entry = entries[index]
                    Button {
                        onEvidence(entry)
                        if let id = entry.blocks.first { readerStore.scrollToBlock(id, centered: true) }
                    } label: {
                        Text(chemistryEntryLabel(entry))
                    }
                }
            }
        }
    }

    private func chemistryEntryLabel(_ entry: ReaderEvidence) -> String {
        let page = readerStore.paper?.blocks.first { $0.id == entry.blocks.first }?.pageIdx
        let source = page.map { "P\($0 + 1)" } ?? (entry.source == "正文" ? "未定位" : entry.source)
        let prefix = entry.kind == .reaction ? entry.label + " · " : ""
        return prefix + String(entry.title.prefix(48)) + " · " + source
    }

    private var bodyEditBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                bodyEditPrimaryActions
                bodyEditSecondaryActions
                bodyEditCancelButton
                bodyEditDoneButton
            }
            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 6) {
                    bodyEditPrimaryActions
                    bodyEditCancelButton
                    bodyEditDoneButton
                }
                HStack(spacing: 6) {
                    bodyEditSecondaryActions
                }
            }
        }
        .padding(6)
        .liquidPanel(cornerRadius: CornerRadius.floating, elevated: true)
        .environment(\.floatingSurface, true)
    }

    @ViewBuilder
    private var bodyEditPrimaryActions: some View {
        editActionButton(
            title: compactEditBar ? "重译此段" : "重译当前段",
            icon: Ic.refresh,
            busy: blockRetranslateBusy,
            disabled: readerStore.selectedEditBlockIds.isEmpty || blockRetranslateBusy || retranslateActive || readerStore.savingBodyEdits,
            helpText: readerStore.selectedEditBlockIds.isEmpty ? "先在正文中点击选中一个或多个段落" : "使用上下文术语仅重译当前选中的段落"
        ) {
            Task { await handleRetranslateSelectedBlocks() }
        }
        editActionButton(
            title: "重译全文",
            icon: "arrow.triangle.2.circlepath",
            busy: retranslateActive,
            disabled: retranslateActive || blockRetranslateBusy || paperProcessing || readerStore.savingBodyEdits,
            helpText: "保存当前结构调整并重新翻译整篇论文"
        ) {
            confirmRetranslate = true
        }
        editActionButton(
            title: compactEditBar ? "合并" : "合并两段",
            icon: "arrow.triangle.merge",
            disabled: !readerStore.canMergeSelectedBlocks || blockRetranslateBusy || readerStore.savingBodyEdits,
            helpText: "合并选中的两段（包含原文与翻译；按住 ⌘ 点击多段后可合并或批量重译）"
        ) {
            readerStore.mergeSelectedBlocks()
        }
    }

    @ViewBuilder
    private var bodyEditSecondaryActions: some View {
        editIconButton(
            title: "拆分段落",
            icon: "scissors",
            disabled: !readerStore.canSplitSelectedBlock || blockRetranslateBusy || readerStore.savingBodyEdits
        ) {
            readerStore.splitSelectedBlock()
        }
        editIconButton(
            title: "切换标题 / 正文",
            icon: "textformat.size",
            disabled: !readerStore.canToggleSelectedHeading || blockRetranslateBusy || readerStore.savingBodyEdits
        ) {
            readerStore.toggleSelectedBlockHeading()
        }
        editIconButton(
            title: "删除选中段落",
            icon: Ic.trash,
            danger: true,
            disabled: !readerStore.canDeleteSelectedBlocks || blockRetranslateBusy || readerStore.savingBodyEdits
        ) {
            readerStore.deleteSelectedBlocks()
        }
        editIconButton(
            title: "撤销上一步",
            icon: "arrow.uturn.backward",
            disabled: !readerStore.bodyEditDraft.canUndo || blockRetranslateBusy || readerStore.savingBodyEdits
        ) {
            readerStore.undoBodyEdit()
        }
    }

    private var bodyEditCancelButton: some View {
        PillIconButton(
            title: readerStore.hasUnsavedBodyEdits ? "放弃修改并退出" : "退出编辑",
            icon: Ic.close,
            size: ControlSpec.height
        ) {
            if readerStore.hasUnsavedBodyEdits {
                confirmDiscardBodyEdits = true
            } else {
                cancelAndExitBodyEdit()
            }
        }
        .disabled(readerStore.savingBodyEdits || blockRetranslateBusy)
    }

    private var bodyEditDoneButton: some View {
        Button {
            Task { await saveAndExitBodyEdit() }
        } label: {
            Group {
                if readerStore.savingBodyEdits {
                    SpinnerIcon(size: ControlSpec.iconSize)
                } else {
                    Image(systemName: "checkmark")
                        .font(.system(size: ControlSpec.iconSize, weight: .bold))
                }
            }
            .frame(width: ControlSpec.height, height: ControlSpec.height)
            .contentShape(Circle())
        }
        .buttonStyle(LiquidActionButtonStyle(prominent: true, horizontalPadding: 0, verticalPadding: 0))
        .buttonBorderShape(.circle)
        .disabled(readerStore.savingBodyEdits || blockRetranslateBusy)
        .help("保存并退出")
        .accessibilityLabel("保存并退出")
    }

    private func editActionButton(
        title: String,
        icon: String,
        busy: Bool = false,
        disabled: Bool = false,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if busy {
                    SpinnerIcon(size: 12)
                } else {
                    Image.ic(icon).font(.system(size: 12, weight: .medium))
                }
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .frame(height: 22)
        }
        .buttonStyle(LiquidActionButtonStyle(horizontalPadding: 12, verticalPadding: 8))
        .disabled(disabled)
        .help(helpText)
    }

    private func editIconButton(
        title: String,
        icon: String,
        danger: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image.ic(icon)
                .font(.system(size: ControlSpec.iconSize, weight: .medium))
                .foregroundStyle(danger && !disabled ? palette.danger : palette.gray600)
                .frame(width: ControlSpec.height, height: ControlSpec.height)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, Circle())
        .liquidTool()
        .opacity(disabled ? 0.45 : 1)
        .disabled(disabled)
        .help(title)
        .accessibilityLabel(title)
    }

    private func scaleButton(icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.gray600)
                .frame(width: scaleButtonWidth, height: effectiveButtonSize)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    private func retryBanner(icon: String?, spinner: Bool, text: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 7) {
            if spinner {
                SpinnerIcon(size: 14)
            } else if let icon {
                Image.ic(icon).font(.system(size: 14)).foregroundStyle(color)
            }
            Text(text)
                .font(.system(size: 11))
                .lineSpacing(3)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: 420, alignment: .leading)
        .liquidPanel(cornerRadius: CornerRadius.inset, elevated: true)
        .environment(\.floatingSurface, true)
    }

    private var retranslationProgress: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(services.pipeline.progress[paperId] ?? "正在准备重新翻译…")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(palette.gray700)
                Spacer(minLength: 8)
                if let startedAt = retranslateStartedAt {
                    Text(startedAt, style: .timer).font(.system(size: 11))
                        .foregroundStyle(palette.gray500)
                }
            }
            if let progress = services.pipeline.nodeProgress[paperId], progress.total > 0 {
                ProgressView(value: Double(progress.completed), total: Double(progress.total))
                    .progressViewStyle(.linear).tint(palette.accent)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
        }
        .padding(14).frame(maxWidth: 420, alignment: .leading)
        .liquidPanel(cornerRadius: CornerRadius.inset, elevated: true)
        .environment(\.floatingSurface, true)
    }

    // MARK: actions

    private func toggleLanguage() {
        readerStore.setBilingualMode(readerStore.bilingualMode == .bilingual ? .original : .bilingual)
    }

    private func toggleViewMode() {
        if viewMode == .text, readerStore.bodyEditMode {
            Task {
                if await readerStore.saveBodyEdits() {
                    applyViewMode(.pdf)
                }
            }
            return
        }
        applyViewMode(viewMode == .text ? .pdf : .text)
    }

    private func applyViewMode(_ next: ReaderViewMode) {
        viewModeOverride = next
        if next == .pdf { pdfVisited = true }
        readerStore.setViewMode(next)
        if !paperId.isEmpty { LocalPrefs.setReaderMode(next.rawValue, paperId: paperId) }
    }

    private func saveAndExitBodyEdit() async {
        blockRetranslateError = ""
        _ = await readerStore.saveBodyEdits()
        if readerStore.hasUnsavedAnnotations {
            _ = await readerStore.saveAnnotations()
        }
    }

    private func cancelAndExitBodyEdit() {
        blockRetranslateError = ""
        readerStore.cancelPendingAnnotation()
        readerStore.discardBodyEdits()
    }

    private func handleRetranslateSelectedBlocks() async {
        guard let paper, !blockRetranslateBusy, !retranslateActive else { return }
        readerStore.commitPendingBodyFieldEdit()
        let targets = readerStore.selectedEditBlocks
        guard !targets.isEmpty else { return }
        let all = readerStore.activeBlocks
        let firstIdx = all.firstIndex(where: { $0.id == targets.first?.id })
        let lastIdx = all.lastIndex(where: { $0.id == targets.last?.id })
        let contextBefore = firstIdx.flatMap { $0 > 0 ? all[$0 - 1] : nil }
        let contextAfter = lastIdx.flatMap { $0 + 1 < all.count ? all[$0 + 1] : nil }
        blockRetranslateBusy = true
        blockRetranslateError = ""
        defer { blockRetranslateBusy = false }
        do {
            let updates = try await services.pipeline.retranslateBlocks(
                paperId: paper.id,
                title: paper.displayTitle,
                targets: targets,
                contextBefore: contextBefore,
                contextAfter: contextAfter
            )
            readerStore.applyBlockTranslations(updates)
        } catch is CancellationError {
            return
        } catch {
            blockRetranslateError = ApiFailure.wrap(error).localizedDescription
        }
    }

    private func changeReadingScale(_ direction: Int) {
        if viewMode == .pdf {
            let next = pdfZoom + Double(direction) * 0.1
            let clamped = min(2.4, max(0.6, (next * 100).rounded() / 100))
            pdfZoom = clamped
            if !paperId.isEmpty { LocalPrefs.setPdfZoom(clamped, paperId: paperId) }
        } else {
            readerStore.setFontSize(readerStore.fontSize + CGFloat(direction))
        }
    }

    private func handleRetranslate() async {
        guard let paper, !blocks.isEmpty, !retranslateBusy, !paperProcessing else { return }
        retranslateBusy = true
        retranslateError = ""
        retranslateCompleted = false
        retranslateStartedAt = Date()
        retranslateRequestedFor = paper.id
        defer { retranslateBusy = false }
        // 本地管线直接启动重译任务;失败会在论文状态上落 error,由轮询呈现。
        services.pipeline.retranslate(paperId: paper.id)
        await readerStore.refreshPaper(id: paper.id)
    }

    private func handleReparse() async {
        guard let paper else { return }
        services.pipeline.reparse(paperId: paper.id)
        await readerStore.refreshPaper(id: paper.id)
    }

    // MARK: text reading scroll

    @ViewBuilder
    private var textReadingScroll: some View {
        if let detail = readerStore.paper, !detail.blocks.isEmpty {
            PaperDocumentView(
                detail: detail, evidence: evidence, selectedEvidence: selectedEvidence, onEvidence: onEvidence,
                annotations: readerStore.nodeAnnotations,
                onAnnotation: { id, field, value, phase in
                    if phase == "cancel" { readerStore.cancelPendingAnnotation() }
                    else {
                        readerStore.stageAnnotation(blockId: id, field: field, text: value)
                        if phase == "commit" { readerStore.commitPendingAnnotation() }
                    }
                }, onAnnotationFocus: { readerStore.editingAnnotation = $0 }, layout: services.library.layout,
                fontSize: readerStore.fontSize, mode: readerStore.bilingualMode,
                outlineWidth: outlineWidth, progress: textProgress,
                pendingTarget: readerStore.pendingScrollTarget,
                centered: readerStore.pendingScrollAnchorCentered,
                bodyEditMode: readerStore.bodyEditMode,
                editBlocks: readerStore.bodyEditDraft.blocks,
                editRevision: readerStore.bodyEditRevision,
                selectedEditBlockIds: readerStore.selectedEditBlockIds,
                onBodyEditSelect: { ids, field in
                    readerStore.setBodyEditSelection(
                        ids,
                        focusedField: field.flatMap { f in
                            ids.count == 1 ? ReaderStore.FocusedEditField(blockId: ids[0], field: f) : nil
                        }
                    )
                },
                onBodyEditDraft: { blockId, field, value in
                    readerStore.stageBodyFieldEdit(blockId: blockId, field: field, value: value)
                },
                onBodyEditCommit: { blockId, field, value in
                    readerStore.commitBodyFieldEdit(blockId: blockId, field: field, value: value)
                },
                onBodyEditFocus: { readerStore.editingBodyField = $0 },
                onProgress: { progress, blockId in
                    if abs(textProgress - progress) >= 0.03 { textProgress = progress }
                    if !blockId.isEmpty, readerStore.activeBlockId != blockId { readerStore.setActiveBlock(blockId) }
                    if abs(lastPersistedProgress - progress) >= 0.05 {
                        lastPersistedProgress = progress
                        persistTextProgress(progress)
                    }
                },
                onAttach: { readerStore.addAttachedContext($0) },
                onJump: { id in
                    if readerStore.pendingScrollTarget == id { readerStore.consumeScrollTarget() }
                    readerStore.setActiveBlock(id)
                }
            )
            .overlay(alignment: .leading) {
                if outlineVisible && !readerStore.editingAnnotation {
                    outlineResizeHandle
                        .padding(.top, 60)
                        .padding(.bottom, 74)
                        .offset(x: outlineWidth - 4)
                }
            }
        } else if let paper, paper.statusEnum == .error {
            ScrollView { errorStage(paper: paper) }
        } else if let paper {
            processingStage(paper: paper)
        }
    }

    private func persistTextProgress(_ value: Double) {
        let id = paperId
        guard !id.isEmpty else { return }
        progressPersistItem?.cancel()
        let item = DispatchWorkItem { LocalPrefs.setTextProgress(value, paperId: id) }
        progressPersistItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }

    private var outlineResizeHandle: some View {
        ReaderDivider(axis: .horizontal, label: "调整逻辑链宽度") { translation in
            if dragStartWidth == nil { dragStartWidth = outlineWidth }
            let maxWidth = min(390, max(190, containerWidth - ReaderOutlineLayout.minBodyWidth))
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                leftWidth = min(maxWidth, max(190, (dragStartWidth ?? outlineWidth) + translation))
            }
        } onEnd: {
            dragStartWidth = nil
            LocalPrefs.leftWidth = leftWidth
        }
        .frame(width: 9)
    }

    @State private var dragStartWidth: CGFloat?
    @State private var lastPersistedProgress: Double = -1
    @State private var progressPersistItem: DispatchWorkItem?

    // MARK: stages

    private func processingStage(paper: PaperListItem) -> some View {
        VStack(spacing: 8) {
            Circle()
                .fill(palette.accentSoft)
                .frame(width: 54, height: 54)
                .overlay(ProgressView().controlSize(.regular).tint(palette.accent))
            Text(paper.statusEnum.processingCopy ?? "正在准备论文内容")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(palette.gray900)
            Text("可以留在此页，完成后正文和逻辑目录会自动出现。")
                .font(.system(size: 11))
                .foregroundStyle(palette.gray500)
            stageRail(status: paper.statusEnum)
        }
        .frame(maxWidth: 520, minHeight: 520)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 60)
    }

    private func stageRail(status: PaperStatus) -> some View {
        HStack {
            railDot(done: true)
            railDot(done: status != .uploaded)
            railDot(done: false)
            railDot(done: false)
        }
        .padding(.horizontal, 4)
        .overlay(alignment: .center) {
            Rectangle()
                .stroke(palette.gray300, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(height: 1)
                .padding(.horizontal, 12)
        }
        .frame(width: 210)
        .padding(.top, 30)
    }

    private func railDot(done: Bool) -> some View {
        Circle()
            .fill(done ? palette.accent : palette.gray300)
            .frame(width: 9, height: 9)
            .background(Circle().fill(done ? palette.accentSoft : Color.clear).frame(width: 17, height: 17))
    }

    private func errorStage(paper: PaperListItem) -> some View {
        VStack(spacing: 8) {
            Image.ic(Ic.alertTriangle)
                .font(.system(size: 22))
                .foregroundStyle(palette.accent)
                .frame(width: 54, height: 54)
                .background(Circle().fill(palette.accentSoft))
            Text("论文处理没有完成")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(palette.gray900)
            Text(paper.originalFileName)
                .font(.system(size: 11))
                .foregroundStyle(palette.gray500)
            if let errorCode = paper.errorCode, !errorCode.isEmpty {
                // Mirrors web .error-code-chip (T0.1): programmable failure reason.
                Text(errorCode)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.danger)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: CornerRadius.chip, style: .continuous).fill(palette.danger.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: CornerRadius.chip, style: .continuous).stroke(palette.danger.opacity(0.3)))
            }
            Text(paper.errorMessage.isEmpty ? "请检查 API 配置后重新解析。" : paper.errorMessage)
                .font(.system(size: 12))
                .lineSpacing(3)
                .foregroundStyle(palette.danger)
                .lineLimit(3)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous).fill(palette.danger.opacity(0.08)))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                primaryRecoveryButton(for: paper)
                Menu {
                    if recoveryMode != .resumeAnalysis {
                        Button("继续处理（复用已有结果）") {
                            services.pipeline.continueAnalysis(paperId: paper.id)
                        }
                    }
                    Button("本地恢复已返回结果") {
                        services.pipeline.recoverAnalysis(paperId: paper.id)
                    }
                    Button("重新翻译") {
                        services.pipeline.retranslate(paperId: paper.id)
                    }
                    Button("重新解析 PDF") {
                        Task { await handleReparse() }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text("更多恢复方式")
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.gray800)
                    .padding(.horizontal, 16)
                    .frame(height: ControlSpec.height)
                    .contentShape(Capsule(style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .liquidTool()
                .disabled(paperProcessing)
            }
            .padding(.top, 10)
        }
        .frame(maxWidth: 520, minHeight: 520)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 60)
        .task(id: "\(paper.id)-\(paper.status)-\(paper.errorCode ?? "")") {
            recoveryMode = await services.pipeline.recommendedRecoveryMode(paperId: paper.id)
        }
    }

    @ViewBuilder
    private func primaryRecoveryButton(for paper: PaperListItem) -> some View {
        switch recoveryMode {
        case .resumeLocalResponse:
            PrimaryActionButton(title: "本地恢复已返回结果", systemImage: Ic.sparkles) {
                services.pipeline.recoverAnalysis(paperId: paper.id)
            }
            .disabled(paperProcessing)
        case .resumeAnalysis:
            PrimaryActionButton(title: "继续处理（复用已有结果）", systemImage: "play.fill") {
                services.pipeline.continueAnalysis(paperId: paper.id)
            }
            .disabled(paperProcessing)
        case .retranslate:
            PrimaryActionButton(title: "重新翻译", systemImage: Ic.rotateCcw) {
                services.pipeline.retranslate(paperId: paper.id)
            }
            .disabled(paperProcessing)
        case .reparse:
            PrimaryActionButton(title: "重新解析", systemImage: Ic.rotateCcw) {
                Task { await handleReparse() }
            }
            .disabled(paperProcessing)
        }
    }
}
