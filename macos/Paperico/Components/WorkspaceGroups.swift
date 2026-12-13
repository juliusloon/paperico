import SwiftUI
import UniformTypeIdentifiers

/// Shared editor for paper projects and method groups.
struct WorkspaceGroupEditor: View {
    @Binding var name: String
    var creating = false
    var busy = false
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        InlineNameEditor(name: $name, prompt: "分组名称", fontSize: 14, lineLimit: 1...1,
                         confirmTitle: creating ? "创建" : "保存", busy: busy, onSave: onSave, onCancel: onCancel)
        .padding(.horizontal, 2).padding(.vertical, 4)
        .onExitCommand { if !busy { onCancel() } }
    }
}

private struct UsesExternalSidebarLensKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var usesExternalSidebarLens: Bool {
        get { self[UsesExternalSidebarLensKey.self] }
        set { self[UsesExternalSidebarLensKey.self] = newValue }
    }
}

private enum SidebarSelectionSpace {
    static let name = "paperico.sidebar.selection"
}

private struct SidebarRowFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, rhs in rhs })
    }
}

extension View {
    func sidebarSelectionItem(id: String) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear
                    .preference(
                        key: SidebarRowFramesKey.self,
                        value: [id: proxy.frame(in: .named(SidebarSelectionSpace.name))]
                    )
            }
        }
    }
}

struct SidebarSelectionList<Content: View>: View {
    let selection: String
    var spacing: CGFloat = 2
    @ViewBuilder var content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeId: String
    @State private var rowFrames: [String: CGRect] = [:]
    @State private var travelStretch: CGFloat = 0
    @State private var stretchTask: Task<Void, Never>?

    init(selection: String, spacing: CGFloat = 2, @ViewBuilder content: @escaping () -> Content) {
        self.selection = selection
        self.spacing = spacing
        self.content = content
        _activeId = State(initialValue: selection)
    }

    var body: some View {
        VStack(spacing: spacing) {
            content()
        }
        .environment(\.usesExternalSidebarLens, true)
        .coordinateSpace(name: SidebarSelectionSpace.name)
        .onPreferenceChange(SidebarRowFramesKey.self) { frames in
            if rowFrames != frames {
                rowFrames = frames
            }
        }
        .background(alignment: .topLeading) {
            if let rect = rowFrames[activeId], rect.width > 0, rect.height > 0 {
                let stretchDelta: CGFloat = reduceMotion ? 0 : travelStretch
                let lensHeight = rect.height + stretchDelta
                let maxBottom = rowFrames.values.map(\.maxY).max() ?? rect.maxY
                let lensY = min(max(0, rect.minY - stretchDelta / 2), max(0, maxBottom - lensHeight))
                LiquidSelectionLens(
                    shape: Capsule(style: .continuous),
                    elevated: !reduceMotion && travelStretch > 0.05
                )
                .frame(width: rect.width, height: lensHeight)
                .offset(x: rect.minX, y: lensY)
                .allowsHitTesting(false)
            }
        }
        .onChange(of: selection) { _, newValue in
            guard newValue != activeId else { return }
            stretchTask?.cancel()
            if reduceMotion {
                activeId = newValue
                travelStretch = 0
                return
            }
            let distance: CGFloat = {
                if let oldRect = rowFrames[activeId], let newRect = rowFrames[newValue] {
                    let stride = max(1, WorkspaceLayoutSpec.sidebarRowHeight + spacing)
                    return min(3, max(1, abs(newRect.midY - oldRect.midY) / stride))
                }
                return 1
            }()
            withAnimation(LiquidMotion.tabBar) {
                activeId = newValue
                travelStretch = 4 + distance * 2.5
            }
            stretchTask = Task {
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled else { return }
                withAnimation(LiquidMotion.tabBar) {
                    travelStretch = 0
                }
            }
        }
        .onDisappear {
            stretchTask?.cancel()
            stretchTask = nil
            travelStretch = 0
        }
    }
}

struct WorkspaceGroupRow: View {
    @Environment(\.palette) private var palette
    @Environment(\.usesExternalSidebarLens) private var usesExternalSidebarLens
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let name: String
    let count: Int
    let active: Bool
    var color: Color?
    var targeted = false
    let onSelect: () -> Void
    var onRename: (() -> Void)?
    var onDelete: (() -> Void)?

    var body: some View {
        let rowShape = Capsule(style: .continuous)
        Button(action: onSelect) {
            HStack(spacing: 8) {
                if let color { Circle().fill(color).frame(width: 7, height: 7) }
                Text(name)
                    .font(.system(size: 14, weight: active || targeted ? .semibold : .regular))
                    .lineLimit(1)
                    .foregroundStyle(active || targeted ? palette.accent : palette.gray700)
                Spacer(minLength: 0)
                if targeted {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .accessibilityLabel("移入此分组")
                } else {
                    Text("\(count)")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(active ? palette.accent.opacity(0.85) : palette.gray500)
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: WorkspaceLayoutSpec.sidebarRowHeight, alignment: .leading)
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, rowShape)
        .accessibilityAddTraits(active ? .isSelected : [])
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: active)
        .background {
            rowShape.fill(targeted || (active && !usesExternalSidebarLens) ? palette.accentSoft : .clear)
        }
        .overlay {
            rowShape.strokeBorder(targeted ? palette.accent.opacity(0.75) : .clear, lineWidth: 1.5)
        }
        .contextMenu {
            if let onRename { Button("重命名分组", action: onRename) }
            if let onDelete { Button("删除分组", role: .destructive, action: onDelete) }
        }
    }
}
