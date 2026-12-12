import SwiftUI
import AppKit

extension ReaderKey {
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags
        guard let letter = event.characters(byApplyingModifiers: []), letter.count == 1 else { return nil }
        self.init(letter, option: flags.contains(.option), control: flags.contains(.control),
                  command: flags.contains(.command), shift: flags.contains(.shift))
    }
}

// Option + letter can become a composed character before SwiftUI sees it.
// Scope the local monitor to the hosting window, including its PDF and web views.
struct ShortcutEventView: NSViewRepresentable {
    let handle: (NSEvent) -> Bool
    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) { view.handle = handle }
    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }

    final class KeyView: NSView {
        var handle: ((NSEvent) -> Bool)?
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, window === event.window,
                      window.isKeyWindow, window.attachedSheet == nil, !self.isHiddenOrHasHiddenAncestor
                else { return event }
                return self.handle?(event) == true ? nil : event
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

struct ReaderShortcutSettings: View {
    @Environment(\.palette) private var palette
    @AppStorage(ReaderShortcuts.storageKey) private var data = Data()
    @State private var recording: ReaderAction?
    @State private var warning = ""
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let shortcuts = ReaderShortcuts(data: data)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("阅读器").font(.headline)
                Spacer()
                Button("恢复默认") {
                    recording = nil
                    warning = ""
                    data = Data()
                }.buttonStyle(LiquidActionButtonStyle()).disabled(data.isEmpty && recording == nil)
            }
            ForEach(ReaderAction.allCases, id: \.self) { action in
                Divider()
                HStack(spacing: 12) {
                    Image(systemName: icon(action)).frame(width: 22).foregroundStyle(palette.accent)
                    Text(action.title).font(.system(size: 14, weight: .medium))
                    Spacer(minLength: 0)
                    Button {
                        warning = ""
                        recording = recording == action ? nil : action
                    } label: {
                        Text(recording == action ? "请按组合键" : shortcuts[action].label)
                            .font(.system(size: recording == action ? 12 : 15, weight: .medium))
                            .frame(minWidth: 92)
                    }.buttonStyle(LiquidActionButtonStyle(prominent: recording == action))
                        .accessibilityLabel(action.title)
                        .accessibilityValue(recording == action ? "正在录入" : shortcuts[action].label)
                }.frame(minHeight: 42)
            }
            if !warning.isEmpty { Text(warning).foregroundStyle(palette.danger) }
        }
        .background {
            if let recording {
                ShortcutEventView { event in capture(event, for: recording) }
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { recording = nil; warning = "" } }
    }

    private func capture(_ event: NSEvent, for action: ReaderAction) -> Bool {
        guard !event.isARepeat else { return true }
        if event.keyCode == 53 { recording = nil; warning = ""; return true }
        if event.keyCode == 48 { recording = nil; warning = ""; return false }
        guard let key = ReaderKey(event), key.valid else {
            warning = "请使用未被占用的组合键，包含 ⌥、⌃ 或 ⌘ 和一个字母或数字。"
            return true
        }
        var shortcuts = ReaderShortcuts(data: data)
        guard shortcuts.assign(key, to: action) else {
            warning = "该快捷键已用于「\(shortcuts.action(for: key)?.title ?? "")」。"
            return true
        }
        data = shortcuts.data
        recording = nil
        warning = ""
        return true
    }

    private func icon(_ action: ReaderAction) -> String {
        switch action {
        case .outline: "sidebar.left"
        case .inspector: "sidebar.right"
        case .document: "doc.text"
        case .language: "globe"
        }
    }
}
