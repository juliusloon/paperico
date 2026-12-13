import SwiftUI

/// Mirrors chat/ChatPanel.tsx — sessions, streaming bubbles, citation chips,
/// attached context, preset prompts, note synthesis and export.
struct ChatPanel: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.inspectorChatCollapsed) private var envCollapsed
    @Environment(AppServices.self) private var services
    @Environment(Router.self) private var router
    @Environment(ChatStore.self) private var chatStore
    @Environment(ReaderStore.self) private var readerStore
    @Environment(SettingsStore.self) private var settingsStore

    let paperId: String
    var collapsed: Bool = false
    var onExpand: (() -> Void)? = nil

    private var isCollapsed: Bool { collapsed || envCollapsed }

    @State private var selectedSource: ChatSourceRef?
    @State private var input = ""
    @State private var composerFocused = false
    @State private var inputHeight: CGFloat = InspectorCardSpec.composerSendSize
    @State private var editingMessageId: String?
    @State private var draftBeforeEditing = ""
    @State private var followsLatest = true
    @State private var noteMode = false
    @State private var selectedIds: [String] = []
    @State private var notes: [Note] = []
    @State private var busyNote = false
    @State private var dismissedTruncatedNoteIds: Set<String> = []
    @State private var copiedId: String?
    @State private var isExportingNote = false
    @State private var hoveredPrompt: Int?
    @State private var historyExpanded = false
    @State private var renamingSessionId: String?
    @State private var sessionTitle = ""
    @State private var sessionToDelete: ChatSession?
    @State private var cachedCitationKey = ""
    @State private var cachedCitationIds: Set<String> = []
    @State private var siblingCounts: (ready: Int, error: Int) = (0, 0)
    @AppStorage("paperico:allow-library-chat") private var allowLibraryChat = false
    @FocusState private var historyFocused: Bool

    private var messages: [ChatMessage] {
        var result = chatStore.currentSession?.messages ?? []
        if let pending = chatStore.pendingMessage { result.append(pending) }
        return result
    }
    private var prompts: [PresetPrompt] { settingsStore.settings?.chatDefaults.presetPrompts ?? [] }
    private var citationKey: String { "\(paperId)-\(readerStore.paper?.blocks.count ?? 0)" }

    var body: some View {
        VStack(spacing: 0) {
            sessionBar
                .frame(height: InspectorCardSpec.headerHeight)
                .layoutPriority(1)
            Color.clear
                .overlay(alignment: .top) {
                    chatBody
                }
                .clipped()
                .opacity(isCollapsed ? 0 : 1)
                .allowsHitTesting(!isCollapsed)
                .accessibilityHidden(isCollapsed)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isCollapsed)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.clear)
        .overlay(alignment: .topLeading) {
            if !isCollapsed && historyExpanded {
                GeometryReader { geometry in
                    ZStack(alignment: .topLeading) {
                        Color.clear.contentShape(Rectangle()).onTapGesture { closeHistory() }
                        historyPanel
                            .frame(height: min(280, max(90, geometry.size.height - 12), CGFloat(chatStore.sessions.count) * 48 + 16))
                            .padding(.horizontal, InspectorCardSpec.edgeInset)
                            .transition(.opacity.combined(with: .offset(y: -6)))
                    }
                }.padding(.top, InspectorCardSpec.headerHeight)
            }
        }
        .sheet(item: $selectedSource) { source in
            ChatSourceCard(source: source, library: services.library) {
                selectedSource = nil
                if source.kind == .method { router.go(.methods) }
                else if let target = source.paperId {
                    router.pendingCitationSource = source
                    router.citationReturnPaperId = paperId
                    router.go(.reader(paperId: target))
                }
            }
        }
        .onExitCommand {
            if historyExpanded { closeHistory() }
            else if chatStore.streaming { chatStore.stopGenerating() }
        }
        .onAppear { refreshCitationIds() }
        .onChange(of: citationKey) { _, _ in refreshCitationIds() }
        .onChange(of: isCollapsed) { _, nowCollapsed in
            if nowCollapsed {
                historyExpanded = false
                if composerFocused {
                    composerFocused = false
                    #if os(macOS)
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    #endif
                }
            }
        }
        .onChange(of: paperId) { _, _ in
            historyExpanded = false
            renamingSessionId = nil
            sessionToDelete = nil
            selectedIds = []
            noteMode = false
            dismissedTruncatedNoteIds = []
        }
        .task(id: paperId) {
            notes = []
            selectedIds = []
            noteMode = false
            let allPapers = await services.library.listPapers()
            let current = allPapers.first { $0.id == paperId }
            let siblings: [PaperListItem]
            if let projectId = current?.projectId {
                siblings = allPapers.filter { $0.id != paperId && ($0.projectId == projectId || $0.additionalProjectIds.contains(projectId)) }
            } else {
                siblings = allPapers.filter { $0.id != paperId }
            }
            siblingCounts = (
                ready: siblings.filter { $0.statusEnum == .ready }.count,
                error: siblings.filter { $0.statusEnum == .error }.count
            )
            do {
                let loaded = try await services.library.notes(paperId: paperId)
                guard !Task.isCancelled else { return }
                notes = loaded
            } catch is CancellationError {
                return
            } catch {
                chatStore.error = ApiFailure.wrap(error).errorDescription ?? "笔记读取失败"
            }
        }
        .alert("对话与笔记", isPresented: .init(get: { !chatStore.error.isEmpty }, set: { if !$0 { chatStore.error = "" } })) {
            Button("好") { chatStore.error = "" }
        } message: { Text(chatStore.error) }
        .alert("删除对话？", isPresented: .init(get: { sessionToDelete != nil }, set: { if !$0 { sessionToDelete = nil } })) {
            Button("取消", role: .cancel) { sessionToDelete = nil }
            Button("删除", role: .destructive) {
                guard let session = sessionToDelete else { return }
                sessionToDelete = nil
                let wasCurrent = session.id == chatStore.currentSession?.id
                Task {
                    await chatStore.deleteSession(paperId: paperId, sessionId: session.id)
                    if renamingSessionId == session.id { renamingSessionId = nil }
                    if wasCurrent && chatStore.currentSession == nil {
                        selectedIds = []
                        if editingMessageId != nil { cancelEditing() }
                    }
                }
            }
        } message: {
            Text("将永久删除“\(sessionToDelete?.title ?? "")”及其全部消息。已导出的笔记会保留。")
        }
    }

    // MARK: session bar

    private var sessionBar: some View {
        HStack(spacing: 7) {
            GlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    PillIconButton(title: "历史对话", icon: "clock.arrow.circlepath",
                                   active: historyExpanded, size: InspectorCardSpec.headerControlSize) {
                        if isCollapsed { onExpand?() }
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { historyExpanded.toggle() }
                    }
                    .disabled(chatStore.busy || chatStore.sessions.isEmpty)
                    .accessibilityValue(historyExpanded ? "已展开" : "已收起")

                    PillIconButton(title: "新对话", icon: "plus", size: InspectorCardSpec.headerControlSize) {
                        if isCollapsed { onExpand?() }
                        closeHistory()
                        chatStore.newSession()
                        selectedIds = []
                        if editingMessageId != nil { cancelEditing() }
                    }
                    .disabled(chatStore.busy)
                }
            }

            Button {
                onExpand?()
            } label: {
                HStack(spacing: 4) {
                    Text(historyTitle(chatStore.currentSession?.title ?? "新对话", limit: 40))
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(palette.gray700)
                        .lineLimit(1).truncationMode(.tail)
                    if isCollapsed {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.gray400)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: InspectorCardSpec.headerControlSize, alignment: .center)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isCollapsed)
            .help(isCollapsed ? "展开对话" : (chatStore.currentSession?.title ?? "新对话"))
            .accessibilityLabel("当前对话：" + (chatStore.currentSession?.title ?? "新对话"))

            GlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    PillIconButton(
                        title: libraryChatTooltip,
                        icon: Ic.library,
                        active: allowLibraryChat,
                        size: InspectorCardSpec.headerControlSize
                    ) {
                        allowLibraryChat.toggle()
                    }
                    .accessibilityLabel("全库检索")
                    .accessibilityValue(allowLibraryChat ? "已开启" : "已关闭")

                    PillIconButton(title: "选择回答导出笔记", icon: "square.and.arrow.up",
                                   active: noteMode, size: InspectorCardSpec.headerControlSize) {
                        if isCollapsed { onExpand?() }
                        closeHistory()
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
                            noteMode.toggle()
                            if !noteMode { selectedIds = [] }
                        }
                    }
                    .accessibilityLabel("导出笔记")
                }
            }
        }
        .padding(InspectorCardSpec.edgeInset)
    }

    private var libraryChatTooltip: String {
        let state = allowLibraryChat ? "已开启" : "已关闭"
        return "全库检索（\(state)）· 同集文献已就绪 \(siblingCounts.ready) / 出错 \(siblingCounts.error)"
    }

    private var historyPanel: some View {
        ScrollView {
            LazyVStack(spacing: 3) {
                ForEach(chatStore.sessions) { session in
                    if renamingSessionId == session.id {
                        InlineNameEditor(name: $sessionTitle, prompt: "对话名称", fontSize: 12, busy: chatStore.updatingSession) {
                            Task {
                                if await chatStore.renameSession(paperId: paperId, sessionId: session.id, title: sessionTitle) {
                                    renamingSessionId = nil
                                }
                            }
                        } onCancel: { renamingSessionId = nil }
                        .padding(.horizontal, 10).frame(minHeight: 45)
                    } else {
                        Button {
                        closeHistory()
                        selectedIds = []
                        if editingMessageId != nil { cancelEditing() }
                        Task { await chatStore.loadSession(paperId: paperId, sessionId: session.id) }
                    } label: {
                        HStack(spacing: 8) {
                            Text(historyTitle(session.title, limit: 60))
                                .font(.system(size: 12)).lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if session.id == chatStore.currentSession?.id {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                            }
                        }
                        .foregroundStyle(palette.gray800).padding(.horizontal, 10).frame(height: 45)
                        .background(session.id == chatStore.currentSession?.id ? palette.accentFaint : Color.clear,
                                    in: RoundedRectangle(cornerRadius: CornerRadius.chip, style: .continuous))
                        .contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(chatStore.busy)
                        .contextMenu {
                            Button("改名", systemImage: "pencil") {
                                sessionTitle = session.title
                                renamingSessionId = session.id
                            }.disabled(chatStore.busy)
                            Button("删除", systemImage: "trash", role: .destructive) { sessionToDelete = session }
                                .disabled(chatStore.busy)
                        }
                    }
                }
            }.padding(8)
        }
        .scrollIndicators(.hidden)
        .liquidPanel(cornerRadius: InspectorCardSpec.innerCornerRadius).environment(\.floatingSurface, true)
        .focusable().focusEffectDisabled().focused($historyFocused)
        .onAppear { historyFocused = true }
        .onDisappear { historyFocused = false }
        .onExitCommand { closeHistory() }
        .accessibilityLabel("历史对话列表")
    }

    private func closeHistory() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { historyExpanded = false }
        renamingSessionId = nil
    }

    // MARK: messages

    private var chatBody: some View {
        VStack(spacing: 0) {
            messagesList
            if chatStore.libraryPaperCount > 0 || chatStore.libraryQueryCount > 0 {
                Text("查阅 \(chatStore.libraryPaperCount) 篇论文 / 执行 \(chatStore.libraryQueryCount) 次库内查询")
                    .font(.caption).foregroundStyle(.secondary).padding(6)
            }
            if !readerStore.attachedContext.isEmpty { attachedRow }
            if !prompts.isEmpty { promptRow }
            if noteMode { noteToolbar }
            if let truncated = activeTruncatedNote { truncatedNoteStrip(truncated) }
            composer
        }
    }

    private var activeTruncatedNote: Note? {
        notes.first { $0.isTruncated == true && !dismissedTruncatedNoteIds.contains($0.id) }
    }

    private var sessionUsesLibraryScope: Bool {
        if chatStore.libraryPaperCount > 0 || chatStore.libraryQueryCount > 0 { return true }
        if let messages = chatStore.currentSession?.messages {
            return messages.contains { message in
                (message.sourceRefs ?? []).contains { $0.paperId != nil && $0.paperId != paperId }
            }
        }
        return false
    }

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(messages) { message in
                        messageRow(message)
                    }
                    if chatStore.streaming { streamingBubble }
                    Color.clear.frame(height: 1).id("chat-end")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .overlay {
                if messages.isEmpty && !chatStore.streaming {
                    emptyState
                        .padding(.horizontal, 16)
                }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 60
            } action: { _, nearBottom in followsLatest = nearBottom }
            .overlay(alignment: .bottomTrailing) {
                if !followsLatest && !messages.isEmpty {
                    PillIconButton(title: "回到最新回答", icon: "arrow.down", size: InspectorCardSpec.headerControlSize) {
                        followsLatest = true
                        withAnimation { proxy.scrollTo("chat-end", anchor: .bottom) }
                    }
                    .padding(8)
                }
            }
            .onChange(of: messages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("chat-end", anchor: .bottom) }
            }
            .onChange(of: chatStore.streamContent) { _, _ in
                if followsLatest { proxy.scrollTo("chat-end", anchor: .bottom) }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "text.bubble")
                .font(.system(size: 24, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(palette.accent)
            Text("向论文提问")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.gray800)
            Text("选中原文追问，或从下方开始。\n回答中的证据可带你回到论文。")
                .font(.system(size: 11.5))
                .lineSpacing(4)
                .foregroundStyle(palette.gray500)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private func messageRow(_ message: ChatMessage) -> some View {
        let isUser = message.role == "user"
        return VStack(alignment: isUser ? .trailing : .leading, spacing: 8) {
            if noteMode {
                Button {
                    if selectedIds.contains(message.id) { selectedIds.removeAll { $0 == message.id } }
                    else { selectedIds.append(message.id) }
                } label: {
                    Label("选入笔记", systemImage: selectedIds.contains(message.id) ? Ic.checkSquare : Ic.square)
                        .font(.system(size: 11))
                        .foregroundStyle(selectedIds.contains(message.id) ? palette.accent : palette.gray500)
                }
                .buttonStyle(.plain)
            }
            if isUser {
                HStack {
                    Spacer(minLength: 24)
                    let bubbleShape = RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous)
                    VStack(alignment: .leading, spacing: 8) {
                        if let contexts = message.attachedContext, !contexts.isEmpty {
                            FlowChips {
                                ForEach(Array(contexts.enumerated()), id: \.offset) { _, context in
                                    Label(context.snippet?.prefix(36).description ?? context.type, systemImage: "text.quote")
                                        .font(.system(size: 11)).lineLimit(2)
                                        .foregroundStyle(palette.gray600)
                                }
                            }
                        }
                        Text(message.content)
                            .foregroundStyle(palette.gray900)
                            .font(.system(size: 13)).lineSpacing(4)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, 13).padding(.vertical, 10)
                    .background(bubbleShape.fill(palette.accentSoft))
                    .overlay(bubbleShape.strokeBorder(palette.accent.opacity(0.20), lineWidth: 0.5))
                }
                messageActions(message, isUser: true)
            } else {
                MarkdownText(text: message.content, fontSize: 13, color: palette.gray800,
                             citationIds: message.sourceRefs.map { Set($0.map(\.token)) } ?? cachedCitationIds,
                             citationLabels: labels(message.sourceRefs ?? []),
                             onCitation: { openSource($0, sources: message.sourceRefs ?? []) })
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                if let state = message.generationState {
                    Text(state == "stopped" ? "已停止生成" : "回答中断，可重新生成")
                        .font(.system(size: 10)).foregroundStyle(palette.gray500)
                }
                messageActions(message, isUser: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
    }

    private func refreshCitationIds() {
        let key = citationKey
        guard cachedCitationKey != key else { return }
        cachedCitationKey = key
        cachedCitationIds = Set(readerStore.paper?.blocks.map(\.id) ?? [])
    }

    private func labels(_ sources: [ChatSourceRef]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: sources.map { ($0.token, $0.label(currentPaperId: paperId)) })
    }
    private func openSource(_ token: String, sources: [ChatSourceRef]) {
        if let source = sources.first(where: { $0.token == token }) {
            if source.kind == .block, source.paperId == paperId, let block = source.blockId {
                readerStore.scrollToBlock(block, centered: true)
            } else { selectedSource = source }
        } else if cachedCitationIds.contains(token) || (readerStore.paper?.blocks.contains(where: { $0.id == token }) == true) {
            readerStore.scrollToBlock(token, centered: true)
        }
    }

    private func messageActions(_ message: ChatMessage, isUser: Bool) -> some View {
        HStack(spacing: 4) {
            if isUser { Spacer(minLength: 0) }
            Button {
                copyToClipboard(message.content); copiedId = message.id
                Task {
                    try? await Task.sleep(for: .seconds(1.6))
                    if copiedId == message.id { copiedId = nil }
                }
            } label: {
                Image.ic(copiedId == message.id ? Ic.check : Ic.copy).frame(width: 25, height: 25)
            }.help(copiedId == message.id ? "已复制" : "复制消息").accessibilityLabel("复制消息")
            if isUser {
                Button { beginEditing(message) } label: { Image(systemName: "pencil").frame(width: 25, height: 25) }
                    .disabled(chatStore.busy).help("编辑并重新发送").accessibilityLabel("编辑提问")
            } else {
                Button { Task { await chatStore.regenerate(paperId: paperId, assistantId: message.id) } } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 25, height: 25)
                }.disabled(chatStore.busy).help("重新生成，保留原对话").accessibilityLabel("重新生成回答")
                if message.generationState == "stopped" {
                    Button {
                        input = "请继续上一条尚未完成的回答，从停止的位置接着写。"
                        composerFocused = true
                    } label: { Image(systemName: "play").frame(width: 25, height: 25) }
                    .help("继续回答").accessibilityLabel("继续回答")
                }
                Spacer(minLength: 0)
            }
        }.font(.system(size: 11)).foregroundStyle(palette.gray500).buttonStyle(.plain)
    }

    private var streamingBubble: some View {
        VStack(alignment: .leading, spacing: 10) {
            if chatStore.streamContent.isEmpty {
                HStack(spacing: 7) {
                    SpinnerIcon(size: 11)
                    Text(chatStore.agentActivity.isEmpty ? "正在思考…" : chatStore.agentActivity).font(.system(size: 12)).foregroundStyle(palette.gray500)
                }
            } else {
                MarkdownText(text: chatStore.streamContent, fontSize: 13, color: palette.gray800,
                             citationIds: Set(chatStore.streamSources.map(\.token)),
                             citationLabels: labels(chatStore.streamSources),
                             onCitation: { openSource($0, sources: chatStore.streamSources) })
                    .lineSpacing(4)
                SpinnerIcon(size: 11)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: rows above composer

    private var attachedRow: some View {
        FlowChips {
            ForEach(Array(readerStore.attachedContext.enumerated()), id: \.offset) { index, context in
                HStack(spacing: 3) {
                    Image.ic(context.type == "text_selection" ? Ic.fileText : (context.type == "figure" ? Ic.image : Ic.tag))
                        .font(.system(size: 11))
                    Text(context.snippet?.prefix(28).description ?? context.type)
                        .lineLimit(1)
                    Button {
                        readerStore.removeAttachedContext(at: index)
                    } label: {
                        Image.ic(Ic.close).font(.system(size: 10, weight: .medium))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("移除附加证据")
                    .accessibilityLabel("移除附加证据")
                }
                .font(.system(size: 11))
                .foregroundStyle(palette.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: CornerRadius.chip, style: .continuous).fill(palette.accentSoft))
            }
        }
        .padding(.horizontal, InspectorCardSpec.edgeInset)
        .padding(.vertical, 6)
    }

    private var promptRow: some View {
        HStack(spacing: 6) {
            ForEach(Array(prompts.prefix(4).enumerated()), id: \.offset) { index, prompt in
                Button {
                    input = prompt.template
                    composerFocused = true
                } label: {
                    HStack(spacing: 0) {
                        Image(systemName: promptIcon(index)).font(.system(size: ControlSpec.compactIconSize))
                            .frame(width: InspectorCardSpec.headerControlSize, height: InspectorCardSpec.headerControlSize)
                        if hoveredPrompt == index {
                            Text(prompt.label).font(.system(size: 11)).lineLimit(1)
                                .padding(.trailing, 12)
                                .transition(.opacity)
                        }
                    }
                    .foregroundStyle(hoveredPrompt == index ? palette.accent : palette.gray600)
                    .frame(height: InspectorCardSpec.headerControlSize)
                    .liquidTool(tint: hoveredPrompt == index ? palette.accentFaint : nil)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
                        if hovering { hoveredPrompt = index }
                        else if hoveredPrompt == index { hoveredPrompt = nil }
                    }
                }
                .help(prompt.label).accessibilityLabel(prompt.label)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, InspectorCardSpec.edgeInset).padding(.vertical, 4)
    }

    private func promptIcon(_ index: Int) -> String {
        switch index {
        case 0: return "doc.text"
        case 1: return "list.bullet.rectangle"
        case 2: return "sparkles"
        default: return "binoculars"
        }
    }

    private var noteToolbar: some View {
        let scopeTag = sessionUsesLibraryScope ? "全库对话" : "单篇对话"
        let statusText = Text("\(scopeTag) · 已选 \(selectedIds.count) 条")
            .font(.system(size: 11))
            .foregroundStyle(palette.gray500)
            .lineLimit(1)
        let generateButton = Button {
            Task { await synthesizeNote() }
        } label: {
            HStack(spacing: 4) {
                if busyNote { SpinnerIcon(size: 10) }
                Text("生成笔记")
            }
        }
        .controlSize(.small)
        .readerAction(prominent: true)
        .disabled(selectedIds.isEmpty || busyNote)

        let downloadButton: some View = Group {
            if let recent = notes.first {
                Button("下载最近笔记") {
                    chatStore.error = ""
                    isExportingNote = true
                    Task {
                        defer { isExportingNote = false }
                        do { try await MarkdownExporter.export(recent) }
                        catch { chatStore.error = "笔记导出失败：\(ApiFailure.wrap(error).localizedDescription)" }
                    }
                }
                .controlSize(.small)
                .readerAction()
                .disabled(isExportingNote)
            }
        }

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                statusText
                generateButton
                downloadButton
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 6) {
                statusText
                HStack(spacing: 8) {
                    generateButton
                    downloadButton
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, InspectorCardSpec.edgeInset)
        .padding(.vertical, 6)
    }

    private func truncatedNoteStrip(_ note: Note) -> some View {
        HStack(spacing: 8) {
            Text("笔记草稿因输出上限被截断（未完成），已保留已生成内容。")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.gray700)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                Task { await continueTruncatedNote(note) }
            } label: {
                HStack(spacing: 4) {
                    if busyNote { SpinnerIcon(size: 10) }
                    Text("继续生成")
                }
            }
            .controlSize(.small)
            .readerAction()
            .disabled(busyNote)
            Button {
                dismissedTruncatedNoteIds.insert(note.id)
            } label: {
                Image.ic(Ic.close)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.gray500)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭提示")
            .accessibilityLabel("关闭截断提示")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .liquidInset(cornerRadius: CornerRadius.inset, tint: palette.amber.opacity(palette.dark ? 0.16 : 0.10))
        .padding(.horizontal, InspectorCardSpec.edgeInset)
        .padding(.bottom, 4)
    }

    // MARK: composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 5) {
            if editingMessageId != nil {
                HStack(spacing: 6) {
                    Image(systemName: "pencil").font(.system(size: 10))
                    Text("编辑提问，原对话会保留").font(.system(size: 10))
                    Spacer()
                    Button(action: cancelEditing) { Image(systemName: "xmark").frame(width: 20, height: 20) }
                        .buttonStyle(.plain).help("取消编辑")
                }
                .foregroundStyle(palette.accent)
                .padding(.top, 4)
                .padding(.trailing, 6)
            }
            HStack(alignment: .bottom, spacing: 6) {
                MessageInput(text: $input, height: $inputHeight, focused: $composerFocused,
                             placeholder: "向论文提问…", onSubmit: sendMessage,
                             onCancel: {
                                 if editingMessageId != nil { cancelEditing() }
                                 else if chatStore.streaming { chatStore.stopGenerating() }
                             }, onRecall: {
                                 if let message = messages.last(where: { $0.role == "user" }) { beginEditing(message) }
                             }, fontSize: editingMessageId == nil ? 12.5 : 13,
                             contentInset: NSSize(width: 2, height: 5),
                             minHeight: InspectorCardSpec.composerSendSize)
                    .frame(height: inputHeight).frame(maxWidth: .infinity)
                    .accessibilityLabel("针对这篇论文提问")
                Button {
                    if chatStore.streaming { chatStore.stopGenerating() }
                    else { sendMessage() }
                } label: {
                    Image(systemName: chatStore.streaming ? "stop.fill" : "arrow.up")
                        .font(.system(size: chatStore.streaming ? 10 : ControlSpec.compactIconSize, weight: .semibold))
                        .foregroundStyle(canSend || chatStore.streaming ? palette.accentForeground : palette.gray500)
                        .frame(width: InspectorCardSpec.composerSendSize, height: InspectorCardSpec.composerSendSize)
                        .background(Circle().fill(canSend || chatStore.streaming ? palette.accent : palette.insetSurface))
                }.buttonStyle(.plain).disabled(!canSend && !chatStore.streaming)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help(chatStore.streaming ? "停止生成（Esc）" : "发送（Enter 或 ⌘↩），Shift+Enter 换行")
                    .accessibilityLabel(chatStore.streaming ? "停止生成" : "发送")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, InspectorCardSpec.composerInnerInset)
        .padding(.vertical, InspectorCardSpec.composerInnerInset)
        .liquidInset(cornerRadius: InspectorCardSpec.innerCornerRadius)
        .overlay(RoundedRectangle(cornerRadius: InspectorCardSpec.innerCornerRadius, style: .continuous)
            .strokeBorder(composerFocused ? palette.accent.opacity(0.45) : Color.clear, lineWidth: 1))
        .padding(.horizontal, InspectorCardSpec.edgeInset)
        .padding(.bottom, InspectorCardSpec.edgeInset)
        .padding(.top, 4)
    }

    private var canSend: Bool { !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !chatStore.busy }
    private func historyTitle(_ title: String, limit: Int) -> String {
        let value = title.isEmpty ? "未命名对话" : title.replacingOccurrences(of: "\n", with: " ")
        return value.count > limit ? String(value.prefix(limit)) + "…" : value
    }

    // MARK: actions

    private func beginEditing(_ message: ChatMessage) {
        guard !chatStore.busy else { return }
        if editingMessageId == nil { draftBeforeEditing = input }
        editingMessageId = message.id; input = message.content; composerFocused = true
    }
    private func cancelEditing() { editingMessageId = nil; input = draftBeforeEditing; composerFocused = true }
    private func sendMessage() {
        let content = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, !chatStore.busy else { return }
        let editing = editingMessageId
        input = ""; editingMessageId = nil; followsLatest = true
        let contexts = readerStore.attachedContext.isEmpty ? nil : readerStore.attachedContext
        readerStore.clearAttachedContext()
        Task {
            if let editing { await chatStore.editAndResend(paperId: paperId, messageId: editing, content: content) }
            else { await chatStore.sendMessage(paperId: paperId, content: content, attachedContext: contexts) }
        }
    }

    private func synthesizeNote() async {
        guard !selectedIds.isEmpty else { return }
        busyNote = true
        defer { busyNote = false }
        do {
            let note = try await ChatService.synthesizeNote(
                paperId: paperId, title: "", messageIds: selectedIds,
                library: services.library, llm: settingsStore.llmConfig(for: .notes)
            )
            notes.removeAll { $0.id == note.id }
            notes.insert(note, at: 0)
            dismissedTruncatedNoteIds.remove(note.id)
            selectedIds = []
            noteMode = true
        } catch let truncation as LLMTruncationError {
            if let loaded = try? await services.library.notes(paperId: paperId) {
                notes = loaded
            }
            if notes.first(where: { $0.isTruncated == true }) == nil {
                chatStore.error = truncation.localizedDescription
            }
        } catch {
            chatStore.error = "笔记生成失败：\(ApiFailure.wrap(error).localizedDescription)"
        }
    }

    private func continueTruncatedNote(_ note: Note) async {
        guard !busyNote else { return }
        busyNote = true
        defer { busyNote = false }
        do {
            let updated = try await ChatService.continueNote(
                paperId: paperId,
                note: note,
                library: services.library,
                llm: settingsStore.llmConfig(for: .notes)
            )
            if let idx = notes.firstIndex(where: { $0.id == updated.id }) {
                notes[idx] = updated
            } else {
                notes.insert(updated, at: 0)
            }
            if updated.isTruncated != true {
                dismissedTruncatedNoteIds.remove(updated.id)
            }
        } catch let truncation as LLMTruncationError {
            if let loaded = try? await services.library.notes(paperId: paperId) {
                notes = loaded
            }
            if notes.first(where: { $0.id == note.id })?.isTruncated != true {
                chatStore.error = truncation.localizedDescription
            }
        } catch {
            chatStore.error = "继续生成笔记失败：\(ApiFailure.wrap(error).localizedDescription)"
        }
    }

    private func copyToClipboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
