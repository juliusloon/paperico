import SwiftUI
#if os(macOS)
import AppKit
#endif

@main
struct PapericoApp: App {
    @NSApplicationDelegateAdaptor(PapericoAppDelegate.self) private var appDelegate
    @State private var appModel = AppModel()

    var body: some Scene {
        Window("Paperico", id: "workspace") {
            RootView()
                .modifier(AppEnvironment(model: appModel))
                #if os(macOS)
                .frame(minWidth: 490, minHeight: 560)
                #endif
        }
        #if os(macOS)
        // 去掉系统标题栏:红绿灯悬浮于窗口左上角,由左侧栏顶部承接
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1360, height: 860)
        .commands {
            WorkspaceCommands(appModel: appModel)
            ReaderAnnotationCommands()
        }
        #endif
    }
}

#if os(macOS)
@MainActor final class PapericoAppDelegate: NSObject, NSApplicationDelegate {
    static var quitDecision: (() -> NSApplication.TerminateReply)?
    static var quitDecisionOwner: UUID?
    static var openWorkspaceWindow: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        if let miniaturized = sender.windows.first(where: { $0.isMiniaturized }) {
            miniaturized.deminiaturize(nil)
            miniaturized.makeKeyAndOrderFront(nil)
            return false
        }
        Self.openWorkspaceWindow?()
        sender.activate(ignoringOtherApps: true)
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.quitDecision?() ?? .terminateNow
    }
}

private struct WorkspaceCommands: Commands {
    let appModel: AppModel
    @Environment(\.openWindow) private var openWindow

    private func openDestination(_ page: Router.Page, wantsUpdateSettings: Bool = false) {
        if wantsUpdateSettings {
            appModel.updateStore.wantsUpdateSettings = true
        }
        appModel.router.go(page)
        openWindow(id: "workspace")
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("关于 Paperico…") {
                openDestination(.settings, wantsUpdateSettings: true)
            }
            Divider()
            Button("检查更新…") {
                openDestination(.settings, wantsUpdateSettings: true)
                Task { await appModel.updateStore.check(manual: true) }
            }
                .disabled(appModel.updateStore.checking)
        }
        CommandGroup(replacing: .appSettings) {
            Button("设置…") {
                openDestination(.settings)
            }
            .keyboardShortcut(",", modifiers: .command)
        }
        CommandMenu("工作台") {
            Button("论文库") { openDestination(.library) }.keyboardShortcut("1")
            Button("方法索引") { openDestination(.methods) }.keyboardShortcut("2")
            let targetReaderId = appModel.router.lastPaperId ?? appModel.papersStore.papers.first?.id
            Button("阅读器") { if let id = targetReaderId { openDestination(.reader(paperId: id)) } }
                .keyboardShortcut("3")
                .disabled(targetReaderId == nil)
            Button("设置") { openDestination(.settings) }.keyboardShortcut("4")
        }
    }
}
private struct ReaderAnnotationStoreKey: FocusedValueKey { typealias Value = ReaderStore }
extension FocusedValues {
    var readerAnnotationStore: ReaderStore? {
        get { self[ReaderAnnotationStoreKey.self] }
        set { self[ReaderAnnotationStoreKey.self] = newValue }
    }
}

/// Text editors keep their own undo stack; completed node edits share the paper draft.
private struct ReaderAnnotationCommands: Commands {
    @FocusedValue(\.readerAnnotationStore) private var readerStore
    private var textEditing: Bool {
        NSApp.keyWindow?.firstResponder is NSTextView || readerStore?.editingAnnotation == true
    }
    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("撤销") {
                if let readerStore, !textEditing { readerStore.annotationDraft.undo() }
                else { NSApp.sendAction(NSSelectorFromString("undo:"), to: nil, from: nil) }
            }.keyboardShortcut("z", modifiers: .command)
                .disabled(textEditing ? false : !(readerStore?.annotationDraft.canUndo ?? NSApp.keyWindow?.firstResponder?.undoManager?.canUndo ?? false))
            Button("重做") {
                if let readerStore, !textEditing { readerStore.annotationDraft.redo() }
                else { NSApp.sendAction(NSSelectorFromString("redo:"), to: nil, from: nil) }
            }.keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(textEditing ? false : !(readerStore?.annotationDraft.canRedo ?? NSApp.keyWindow?.firstResponder?.undoManager?.canRedo ?? false))
        }
        CommandGroup(after: .newItem) {
            Button("保存逻辑链与节点笔记") { Task { _ = await readerStore?.saveAnnotations() } }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(readerStore == nil || readerStore?.hasUnsavedAnnotations != true || readerStore?.savingAnnotations == true)
        }
    }
}
#endif
