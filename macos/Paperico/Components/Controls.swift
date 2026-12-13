import SwiftUI

// MARK: - 统一控件规格
//
// 全 app 的下拉选择框 / 搜索框 / 工具栏按钮共用一套尺寸:
// 高 38，胶囊边框；图标操作为同高圆钮，输入与动作分开保持命中区域。

enum ControlSpec {
    static let height: CGFloat = 38
    static let radius: CGFloat = height / 2
    static let iconSize: CGFloat = 15
    static let compactHeight: CGFloat = 32
    static let compactIconSize: CGFloat = 13
}

/// Shared layout geometry for sidebar-detail workspace pages (Library, Methods, Settings).
enum WorkspaceLayoutSpec {
    static let railWidth: CGFloat = 52
    static let expandedSidebarWidth: CGFloat = 206
    static let navBarHeight: CGFloat = 52
    static let outerMargin: CGFloat = 14
    static let columnGap: CGFloat = 12
    static let sidebarInset: CGFloat = 8
    static let sidebarHeaderHeight: CGFloat = 48
    static let sidebarRowHeight: CGFloat = 42
    static let contentBreakpoint: CGFloat = 850
    static let scrollShadowBleed: CGFloat = 12

    /// Shared top offset inside workspace outer margin so sidebars, collapsed toggles,
    /// and main-column search bars align along the exact same horizontal baseline.
    static func topBarOffset(trafficLightClearance: CGFloat) -> CGFloat {
        max(0, trafficLightClearance - 8)
    }
}

/// Shared hierarchy for sheets and workspace overlays.
enum SheetSpec {
    static let titleFont = Font.system(size: 20, weight: .semibold)
    static let bodyFont = Font.system(size: 13)
    static let captionFont = Font.system(size: 12)
    static let padding: CGFloat = 24
    static let spacing: CGFloat = 16
    static let cornerRadius: CGFloat = CornerRadius.floating

    static func width(preferred: CGFloat, containerWidth: CGFloat) -> CGFloat {
        max(320, min(preferred, containerWidth - 32))
    }
}

/// Shared title size; list pages leave a little space before the title.
enum PageTitleSpec {
    static let font = Font.system(size: 23, weight: .bold)
    static let minHeight: CGFloat = 38
    static let listInset: CGFloat = 10
    static let contentInset: CGFloat = 20
    // List titles sit beside 38pt controls, about 5pt taller than the text.
    static let toolbarTopInset: CGFloat = 15

    static func horizontalInset(compact: Bool) -> CGFloat { compact ? 12 : 18 }
}

/// 下拉选择框(可带前导图标)。width 为 nil 时横向撑满(可再以 maxWidth 封顶)。
struct PillPicker: View {
    @Environment(\.palette) private var palette
    var icon: String? = nil
    @Binding var selection: String
    let options: [(String, String)]
    var width: CGFloat? = nil
    var maxWidth: CGFloat? = nil
    var disabled = false

    private var selectedLabel: String {
        options.first(where: { $0.0 == selection })?.1 ?? selection
    }

    var body: some View {
        Menu {
            Picker("", selection: $selection) {
                ForEach(options, id: \.0) { value, label in
                    Text(label).tag(value)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 7) {
                if let icon {
                    Image.ic(icon)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.gray400)
                }
                Text(selectedLabel)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.gray700)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.gray400)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: maxWidth)
            .frame(width: width)
            .frame(height: ControlSpec.height)
            .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(maxWidth: maxWidth)
        .frame(width: width)
        .frame(height: ControlSpec.height)
        .liquidInset(cornerRadius: ControlSpec.radius)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
    }
}

/// Compact toolbar actions share the search button's height and hit area.
struct PillIconButton: View {
    @Environment(\.palette) private var palette
    let title: String
    let icon: String
    var active = false
    var size: CGFloat = ControlSpec.height
    var iconSize: CGFloat? = nil
    let action: () -> Void

    private var resolvedIconSize: CGFloat {
        if let iconSize { return iconSize }
        return size <= ControlSpec.compactHeight
            ? min(ControlSpec.compactIconSize, size * 0.44)
            : min(ControlSpec.iconSize, size / 2)
    }

    var body: some View {
        Button(action: action) {
            Image.ic(icon)
                .font(.system(size: resolvedIconSize, weight: .medium))
                .foregroundStyle(active ? palette.accent : palette.gray600)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, Circle())
        .liquidTool(tint: active ? palette.accentFaint : nil)
        .help(title).accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct PillIconMenu: View {
    @Environment(\.palette) private var palette
    let title: String
    let icon: String
    @Binding var selection: String
    let options: [(String, String)]
    var active = false

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.0) { value, label in
                    Text(label).tag(value)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image.ic(icon)
                .font(.system(size: ControlSpec.iconSize, weight: .medium))
                .foregroundStyle(active ? palette.accent : palette.gray600)
                .frame(width: ControlSpec.height, height: ControlSpec.height)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .contentShape(.focusEffect, Circle())
        .liquidTool(tint: active ? palette.accentFaint : nil)
        .help(title).accessibilityLabel(title)
        .accessibilityValue(options.first(where: { $0.0 == selection })?.1 ?? selection)
    }
}

/// 工具栏 / 动作行按钮:primary = 强调色填充,secondary = 描边。
struct ToolbarButton: View {
    @Environment(\.palette) private var palette

    enum Kind {
        case primary, secondary, danger
    }

    let title: String
    var icon: String? = nil
    var kind: Kind = .secondary
    var busy = false
    var disabled = false
    var flexible = false
    var active = false
    let action: () -> Void

    var body: some View {
        styledButton
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .disabled(disabled || busy)
            .help(title)
    }

    @ViewBuilder private var styledButton: some View {
        button.buttonStyle(LiquidActionButtonStyle(prominent: kind == .primary,
            foreground: kind == .danger ? palette.danger : (active ? palette.accent : nil)))
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if busy { ProgressView().controlSize(.small) }
                else if let icon { Image.ic(icon) }
                Text(title).lineLimit(1)
            }
            .font(.system(size: 12.5, weight: .semibold))
            .frame(maxWidth: flexible ? .infinity : nil, minHeight: 22)
        }
    }
}

/// One native action shared by the PDF and bilingual document selections.
struct SelectionConversationButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "text.bubble")
                .font(.system(size: 16, weight: .medium))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(LiquidActionButtonStyle(prominent: true, horizontalPadding: 10, verticalPadding: 10))
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .accessibilityLabel("加入论文对话")
        .help("把选中的原文加入论文对话")
    }
}

/// Places the native selection action above or below the visible selection,
/// keeping the whole hit target inside the document viewport.
struct SelectionActionOverlay: View {
    let selectionRect: CGRect
    let viewport: CGSize
    let action: () -> Void
    private var center: CGPoint {
        let halfWidth: CGFloat = 22
        let halfHeight: CGFloat = 22
        let x = min(max(selectionRect.midX, halfWidth + 8), max(halfWidth + 8, viewport.width - halfWidth - 8))
        let proposedY = selectionRect.minY >= 112 ? selectionRect.minY - halfHeight - 8 : selectionRect.maxY + halfHeight + 8
        let y = min(max(proposedY, 76 + halfHeight), max(76 + halfHeight, viewport.height - halfHeight - 8))
        return CGPoint(x: x, y: y)
    }
    var body: some View {
        SelectionConversationButton(action: action)
            .position(center)
    }
}

/// 设置页带边框的文本输入框(与 PillPicker 同规格;placeholder 承载提示文字)。
struct FormTextField: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .accessibilityLabel(placeholder)
            .padding(.horizontal, 12)
            .frame(height: ControlSpec.height)
            .frame(maxWidth: .infinity)
            .liquidInset(cornerRadius: ControlSpec.radius)
    }
}

/// 设置页带边框的 Stepper(与 PillPicker 同规格)。
struct FormStepper: View {
    @Environment(\.palette) private var palette
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int

    init(title: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int = 1) {
        self.title = title
        self._value = value
        self.range = range
        self.step = step
    }

    var body: some View {
        HStack(spacing: 8) {
            Button { value = max(range.lowerBound, value - step) } label: {
                Image(systemName: "minus").frame(width: 30, height: 30).contentShape(Circle())
            }.disabled(value <= range.lowerBound).accessibilityLabel("减少")
            Text(title).font(.system(size: 12.5)).frame(maxWidth: .infinity)
            Button { value = min(range.upperBound, value + step) } label: {
                Image(systemName: "plus").frame(width: 30, height: 30).contentShape(Circle())
            }.disabled(value >= range.upperBound).accessibilityLabel("增加")
        }
        .buttonStyle(.plain).foregroundStyle(palette.gray700)
        .padding(.horizontal, 8).frame(height: ControlSpec.height)
        .liquidInset(cornerRadius: ControlSpec.radius)
    }
}

/// 设置页密钥输入(明文/安全切换),placeholder 承载提示文字。
struct FormSecretField: View {
    @Environment(\.palette) private var palette
    @Binding var text: String
    let placeholder: String
    @Binding var visible: Bool

    var body: some View {
        HStack(spacing: 0) {
            SecureOrPlainField(text: $text, visible: visible, placeholder: placeholder)
                .padding(.leading, 12)
            Button {
                visible.toggle()
            } label: {
                Image.ic(visible ? Ic.eyeOff : Ic.eye)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.gray400)
                    .padding(.horizontal, 10)
                    .frame(height: ControlSpec.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(visible ? "隐藏密钥" : "显示密钥")
            .help(visible ? "隐藏密钥" : "显示密钥")
        }
        .frame(height: ControlSpec.height)
        .frame(maxWidth: .infinity)
        .liquidInset(cornerRadius: ControlSpec.radius)
    }
}

/// Discrete choices with a sliding Liquid Glass selection; labels sit above the
/// background lens so glass compositing never occludes foreground icons or text.
struct SlidingChoice: View {
    @Binding var selection: String
    let options: [(String, String)]
    var icons: [String: String] = [:]
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0
    @State private var isScrubbing = false
    @State private var travelStretch: CGFloat = 0
    @State private var slotStride: CGFloat = 0
    @State private var bounceCounts: [String: Int] = [:]
    @State private var stretchTask: Task<Void, Never>?

    private let spacing: CGFloat = 2

    var body: some View {
        let count = options.count
        let activeIndex = options.firstIndex(where: { $0.0 == selection }) ?? 0
        let maxIndex = CGFloat(max(0, count - 1))
        let dragIndexOffset = slotStride > 0 ? dragOffset / slotStride : 0
        let clampedIndex = min(maxIndex, max(0, CGFloat(activeIndex) + dragIndexOffset))
        let hoveredIndex = Int(clampedIndex.rounded())
        let scrubStretch = isScrubbing ? (4 + abs(clampedIndex - clampedIndex.rounded()) * 14) : 0
        let stretchDelta: CGFloat = reduceMotion ? 0 : max(travelStretch, scrubStretch)
        let isElevated = isScrubbing || travelStretch > 0.05

        HStack(spacing: spacing) {
            ForEach(Array(options.enumerated()), id: \.element.0) { index, pair in
                let value = pair.0
                let label = pair.1
                let highlighted = isScrubbing ? (index == hoveredIndex) : (selection == value)
                Button {
                    select(value)
                } label: {
                    Group {
                        if let icon = icons[value] {
                            Image.ic(icon)
                                .font(.system(size: 14, weight: highlighted ? .semibold : .medium))
                                .symbolEffect(.bounce, value: reduceMotion ? 0 : bounceCounts[value, default: 0])
                                .scaleEffect(!reduceMotion && isScrubbing && highlighted ? 1.08 : 1.0)
                        } else {
                            Text(label)
                                .font(.system(size: 12, weight: highlighted ? .semibold : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .foregroundStyle(highlighted ? palette.accent : palette.gray500)
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .help(label)
                .accessibilityLabel(label)
                .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .background(alignment: .leading) {
            GeometryReader { proxy in
                let totalSpacing = spacing * CGFloat(max(0, count - 1))
                let slotWidth = count > 0 ? max(0, (proxy.size.width - totalSpacing) / CGFloat(count)) : 0
                let stride = slotWidth + spacing
                let localIndex = min(maxIndex, max(0, CGFloat(activeIndex) + (stride > 0 ? dragOffset / stride : 0)))
                let pillWidth = min(proxy.size.width, slotWidth + stretchDelta)
                let maxX = max(0, proxy.size.width - pillWidth)
                let pillX = min(max(0, localIndex * stride - stretchDelta / 2), maxX)
                if count > 0 {
                    LiquidSelectionLens(shape: Capsule(style: .continuous), elevated: isElevated)
                        .frame(width: pillWidth, height: proxy.size.height)
                        .offset(x: pillX)
                        .allowsHitTesting(false)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { geo in
            let totalSpacing = spacing * CGFloat(max(0, count - 1))
            return count > 0 ? max(0, (geo.size.width - totalSpacing) / CGFloat(count)) + spacing : 0
        } action: { _, next in
            slotStride = next
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .local)
                .onChanged { value in
                    guard count > 1 else { return }
                    if !isScrubbing {
                        stretchTask?.cancel()
                        travelStretch = 0
                    }
                    isScrubbing = true
                    dragOffset = value.translation.width
                }
                .onEnded { value in
                    guard count > 1 else { return }
                    let stride = max(1, slotStride)
                    let targetIndex = min(count - 1, max(0, Int((CGFloat(activeIndex) + value.translation.width / stride).rounded())))
                    let target = options[targetIndex].0
                    let commit = {
                        isScrubbing = false
                        dragOffset = 0
                        if target != selection {
                            selection = target
                            bounceCounts[target, default: 0] += 1
                        }
                    }
                    if reduceMotion { commit() }
                    else { withAnimation(LiquidMotion.tabBar, commit) }
                }
        )
        .padding(3)
        .liquidInset(cornerRadius: ControlSpec.radius)
        .animation(reduceMotion ? nil : LiquidMotion.tabBar, value: selection)
        .onDisappear {
            stretchTask?.cancel()
            stretchTask = nil
            travelStretch = 0
            isScrubbing = false
            dragOffset = 0
        }
    }

    private func select(_ value: String) {
        let oldIndex = options.firstIndex(where: { $0.0 == selection }) ?? 0
        let newIndex = options.firstIndex(where: { $0.0 == value }) ?? 0
        guard value != selection else { return }
        stretchTask?.cancel()
        if reduceMotion {
            selection = value
            travelStretch = 0
            return
        }
        let distance = min(3, abs(newIndex - oldIndex))
        bounceCounts[value, default: 0] += 1
        withAnimation(LiquidMotion.tabBar) {
            selection = value
            travelStretch = 4 + CGFloat(distance) * 2.5
        }
        stretchTask = Task {
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            withAnimation(LiquidMotion.tabBar) {
                travelStretch = 0
            }
        }
    }
}

struct ReasoningSlider: View {
    @Binding var selection: String
    let options: [(String, String)]
    private var index: Binding<Double> {
        Binding(get: { Double(options.firstIndex(where: { $0.0 == selection }) ?? 0) }, set: { value in
            let i = min(options.count - 1, max(0, Int(value.rounded())))
            if options.indices.contains(i) { selection = options[i].0 }
        })
    }
    var body: some View {
        HStack(spacing: 9) {
            Slider(value: index, in: 0...Double(max(1, options.count - 1)), step: 1)
                .disabled(options.count < 2).accessibilityLabel("思考强度")
            Text(options.first(where: { $0.0 == selection })?.1 ?? "关闭")
                .font(.system(size: 12.5)).frame(minWidth: 26).lineLimit(1)
        }.padding(.horizontal, 10).frame(height: ControlSpec.height)
    }
}
