import SwiftUI

/// Continuous corners keep nested surfaces visually related; icon controls use circles.
enum CornerRadius {
    static let floating: CGFloat = 24
    static let card: CGFloat = 20
    static let section: CGFloat = 16
    static let inset: CGFloat = 12
    static let chip: CGFloat = 8

    static func concentric(outer: CGFloat, inset: CGFloat, minimum: CGFloat = 6) -> CGFloat {
        max(minimum, outer - inset)
    }
}

private struct BackgroundOpacityKey: EnvironmentKey { static let defaultValue: Double = 1 }
private struct GlassOpacityKey: EnvironmentKey { static let defaultValue: Double = 0.85 }
private struct FloatingSurfaceKey: EnvironmentKey { static let defaultValue = false }
private struct DrawerSurfaceKey: EnvironmentKey { static let defaultValue = false }
private struct InsideGlassPanelKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var backgroundOpacity: Double {
        get { self[BackgroundOpacityKey.self] }
        set { self[BackgroundOpacityKey.self] = newValue }
    }
    var glassOpacity: Double {
        get { self[GlassOpacityKey.self] }
        set { self[GlassOpacityKey.self] = newValue }
    }
    var floatingSurface: Bool {
        get { self[FloatingSurfaceKey.self] }
        set { self[FloatingSurfaceKey.self] = newValue }
    }
    var drawerSurface: Bool {
        get { self[DrawerSurfaceKey.self] }
        set { self[DrawerSurfaceKey.self] = newValue }
    }
    var insideGlassPanel: Bool {
        get { self[InsideGlassPanelKey.self] }
        set { self[InsideGlassPanelKey.self] = newValue }
    }
}

// MARK: - 桌面侧栏轨道的宽度断点

/// 根布局实际宽度决定侧栏是否收起，页面内容一直保留桌面布局。
enum LayoutBreakpoint {
    /// 阅读器页边逻辑链与正文并排展示所需的最小阅读区宽度。
    static let reader: CGFloat = 560
    /// 设置侧栏自动收成图标轨道。
    static let settings: CGFloat = 800
    /// 工作台侧栏自动收成桌面的窄轨道。
    static let workspace: CGFloat = 760
}

private struct ContainerWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1280
}

extension EnvironmentValues {
    /// 根布局实际宽度(RootView 注入),替代 horizontalSizeClass 做窄窗适配。
    var containerWidth: CGFloat {
        get { self[ContainerWidthKey.self] }
        set { self[ContainerWidthKey.self] = newValue }
    }
}

// MARK: - 玻璃面板(页面级 panel 统一为液态玻璃圆角矩形)

/// Fade only the material, never its foreground. Regular glass keeps light
/// surfaces visible; the independent opacity preference permits full build tuning.
struct GlassSurface<S: InsettableShape>: View {
    let shape: S
    var tint: Color? = nil
    var interactive = false
    var bordered = true
    @Environment(\.palette) private var palette
    @Environment(\.glassOpacity) private var glassOpacity
    @Environment(\.floatingSurface) private var floatingSurface
    @Environment(\.drawerSurface) private var drawerSurface
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var opacity: Double { reduceTransparency ? 1 : min(1, max(drawerSurface ? 0.94 : 0, glassOpacity)) }

    var body: some View {
        // Keep the effect's elevation inside its background layer. A page-wide
        // container otherwise lifts detached glass above unrelated text/fields.
        GlassGroup(spacing: 0) { material }
            .overlay {
                if bordered {
                    borderStroke
                }
            }
            .opacity(opacity)
            .background {
                // Floating and drawer surfaces obscure large source text behind
                // them while keeping regular glass translucent.
                if !reduceTransparency && (floatingSurface || drawerSurface) {
                    shape.fill(.regularMaterial).opacity(opacity)
                        .overlay {
                            shape.fill(Color.white.opacity(palette.dark ? 0.08 : 0.24))
                                .opacity(opacity)
                        }
                }
            }
    }

    @ViewBuilder private var borderStroke: some View {
        if reduceTransparency {
            shape.strokeBorder(palette.strongBorder, lineWidth: 1)
        } else if #available(macOS 26.0, iOS 26.0, *) {
            shape.strokeBorder(palette.hairlineBorder, lineWidth: 0.5)
        } else {
            shape.strokeBorder(
                LinearGradient(
                    colors: palette.dark
                        ? [Color.white.opacity(0.20), Color.white.opacity(0.05)]
                        : [Color.white.opacity(0.55), Color.black.opacity(0.09)],
                    startPoint: .top, endPoint: .bottom
                ),
                lineWidth: 0.5
            )
        }
    }

    @ViewBuilder private var material: some View {
        if reduceTransparency {
            shape.fill(palette.gray0)
                .overlay { if let tint { shape.fill(tint) } }
        } else if #available(macOS 26.0, iOS 26.0, *) {
            Color.clear.glassEffect(glass, in: shape).glassEffectTransition(.identity)
        } else {
            shape.fill(.regularMaterial)
                .overlay { if let tint { shape.fill(tint) } }
        }
    }

    @available(macOS 26.0, iOS 26.0, *)
    private var glass: Glass {
        var value = Glass.regular
        if let tint { value = value.tint(tint) }
        if interactive { value = value.interactive() }
        return value
    }
}

// MARK: - 玻璃容器（26+ 的共享玻璃合并区；旧系统透传）

/// `GlassEffectContainer` 的可用性封装：macOS/iOS 26+ 原样转发共享玻璃合并行为，
/// 旧系统直接透传内容，由内部的 `GlassSurface` 自行落到 `.regularMaterial` 回退。
/// App 最低支持 macOS 15：需要玻璃容器一律走这里，禁止直接使用 GlassEffectContainer。
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 0
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

/// Canonical Apple spring physics shared by glass surfaces and panels.
enum LiquidMotion {
    static let menu: Animation = .spring(duration: 0.34, bounce: 0.08)
    static let sidebar: Animation = .spring(duration: 0.36, bounce: 0.06)
    static let morph: Animation = .spring(duration: 0.34, bounce: 0.08)
    static let interactive: Animation = .spring(duration: 0.28, bounce: 0.10)
    static let tabBar: Animation = .spring(duration: 0.42, bounce: 0.24)
}

private struct LiquidPanelModifier: ViewModifier {
    var cornerRadius: CGFloat
    var tint: Color?
    var elevated: Bool
    var bordered = true
    @Environment(\.palette) private var palette
    @Environment(\.floatingSurface) private var floatingSurface
    @Environment(\.drawerSurface) private var drawerSurface
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }
    func body(content: Content) -> some View {
        let isFloating = elevated || floatingSurface || drawerSurface
        let isProminentFloat = floatingSurface || drawerSurface
        content
            .clipShape(shape)
            .liquidContainerShape(cornerRadius: cornerRadius)
            .environment(\.insideGlassPanel, true)
            .environment(\.floatingSurface, false)
            .environment(\.drawerSurface, false)
            .background {
                GlassSurface(shape: shape, tint: tint, bordered: bordered)
                    .shadow(color: isFloating ? (isProminentFloat ? palette.shadowFloat : palette.shadowCard) : .clear,
                            radius: isFloating ? (isProminentFloat ? 18 : 12) : 0,
                            y: isFloating ? (isProminentFloat ? 6 : 4) : 0)
            }
    }
}

private struct LiquidInsetModifier: ViewModifier {
    var cornerRadius: CGFloat
    var tint: Color?
    var bordered = true
    @Environment(\.palette) private var palette
    @Environment(\.insideGlassPanel) private var insideGlassPanel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }
    func body(content: Content) -> some View {
        if insideGlassPanel {
            content
                .clipShape(shape)
                .liquidContainerShape(cornerRadius: cornerRadius)
                .background {
                    shape.fill(reduceTransparency ? palette.gray50 : palette.insetSurface)
                        .overlay { if let tint { shape.fill(tint) } }
                        .overlay {
                            if bordered {
                                shape.strokeBorder(reduceTransparency ? palette.strongBorder : palette.hairlineBorder,
                                                   lineWidth: reduceTransparency ? 1 : 0.5)
                            }
                        }
                }
        } else {
            content
                .clipShape(shape)
                .liquidContainerShape(cornerRadius: cornerRadius)
                .environment(\.insideGlassPanel, true)
                .environment(\.floatingSurface, false)
                .environment(\.drawerSurface, false)
                .background {
                    GlassSurface(shape: shape, tint: tint, bordered: bordered)
                }
        }
    }
}

struct LiquidToolModifier: ViewModifier {
    var tint: Color? = nil
    private var shape: Capsule { Capsule(style: .continuous) }
    func body(content: Content) -> some View {
        content
            .contentShape(.focusEffect, shape)
            .background { GlassSurface(shape: shape, tint: tint, interactive: true) }
    }
}

/// Shared button geometry and glass preference, including prominent actions.
struct LiquidActionButtonStyle: ButtonStyle {
    var prominent = false
    var tint: Color? = nil
    var foreground: Color? = nil
    var horizontalPadding: CGFloat = 14
    var verticalPadding: CGFloat = 8
    @Environment(\.palette) private var palette
    @Environment(\.glassOpacity) private var glassOpacity
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var usesProminentFill: Bool {
        prominent && (reduceTransparency || glassOpacity > 0.45)
    }

    private var usesManualPressScale: Bool {
        if reduceMotion { return false }
        if #available(macOS 26.0, iOS 26.0, *), !reduceTransparency { return false }
        return true
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule(style: .continuous)
        let hPad = controlSize == .small ? max(8, horizontalPadding - 3) : horizontalPadding
        let vPad = controlSize == .small ? max(4, verticalPadding - 1.5) : verticalPadding
        configuration.label
            .foregroundStyle(foreground ?? (usesProminentFill ? (tint ?? palette.accent).contrastingForeground : (prominent ? tint ?? palette.accent : palette.gray800)))
            .padding(.horizontal, hPad).padding(.vertical, vPad)
            .contentShape([.interaction, .focusEffect], shape)
            .background {
                // Keep primary-action contrast independent of the material's
                // tint rendering and the user's glass-opacity preference.
                GlassSurface(shape: shape, tint: prominent ? tint ?? palette.accent : nil, interactive: true)
                    .background { if usesProminentFill { shape.fill(tint ?? palette.accent) } }
            }
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed && usesManualPressScale ? 0.98 : 1)
    }
}

extension View {
    /// 页面级 panel:侧栏、主内容卡、首页面板、阅读器右侧卡等。
    func liquidPanel(cornerRadius: CGFloat = CornerRadius.card, tint: Color? = nil, elevated: Bool = false) -> some View {
        modifier(LiquidPanelModifier(cornerRadius: cornerRadius, tint: tint, elevated: elevated))
    }

    /// Nested notices, fields and cards step down to tonal wells inside panels/sheets,
    /// while preserving regular glass when placed directly on the window canvas.
    func liquidInset(cornerRadius: CGFloat = CornerRadius.inset, tint: Color? = nil, bordered: Bool = true) -> some View {
        modifier(LiquidInsetModifier(cornerRadius: cornerRadius, tint: tint, bordered: bordered))
    }

    /// 浮动工具小件(阅读器悬浮工具条上的单件)。
    func liquidTool(tint: Color? = nil) -> some View {
        modifier(LiquidToolModifier(tint: tint))
    }

    /// Concentric container shape helper for macOS 26+ (no-op on macOS 15).
    @ViewBuilder
    func liquidContainerShape(cornerRadius: CGFloat) -> some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            containerShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            self
        }
    }

    /// macOS 26+ 的滚动边缘柔光；旧系统无对应效果，原样返回。
    @ViewBuilder
    func liquidScrollEdge(for edges: Edge.Set = .bottom) -> some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: edges)
        } else {
            self
        }
    }

    /// Translucent-glass-safe scroll edge fade mask driven by scroll offset.
    func scrollEdgeFade(top: CGFloat = 24, bottom: CGFloat = 0) -> some View {
        modifier(ScrollEdgeFadeModifier(top: top, bottom: bottom))
    }
}

/// Isolated Liquid Glass selection lens rendered strictly in a background layer
/// so foreground icons and labels are never occluded by the glass container.
struct LiquidSelectionLens<S: InsettableShape>: View {
    let shape: S
    var elevated: Bool = false
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if #available(macOS 26.0, iOS 26.0, *), !reduceTransparency {
            let lensGlass: Glass = elevated
                ? .clear.tint(palette.accent.opacity(0.14)).interactive()
                : .regular.tint(palette.accentSoft).interactive()
            GlassGroup(spacing: 0) {
                Color.clear
                    .glassEffect(lensGlass, in: shape)
            }
            .overlay {
                shape.strokeBorder(
                    palette.accent.opacity(elevated ? 0.34 : (palette.dark ? 0.28 : 0.18)),
                    lineWidth: 0.5
                )
            }
            .shadow(color: elevated ? palette.shadowCard : .clear, radius: elevated ? 6 : 0, y: 2)
        } else {
            shape
                .fill(palette.accentSoft)
                .overlay {
                    shape.strokeBorder(
                        palette.accent.opacity(palette.dark ? 0.28 : 0.18),
                        lineWidth: 0.5
                    )
                }
        }
    }
}

private struct ScrollEdgeFadeState: Equatable {
    var top: Bool
    var bottom: Bool
}

private struct ScrollEdgeFadeModifier: ViewModifier {
    let top: CGFloat
    let bottom: CGFloat
    @State private var state = ScrollEdgeFadeState(top: false, bottom: false)

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: ScrollEdgeFadeState.self) { geo in
                let topThreshold = -geo.contentInsets.top + 2
                let bottomLimit = geo.contentSize.height + geo.contentInsets.bottom
                let canScroll = bottomLimit - geo.contentInsets.top > geo.containerSize.height + 2
                return ScrollEdgeFadeState(
                    top: top > 0 && geo.contentOffset.y > topThreshold,
                    bottom: bottom > 0 && canScroll && geo.contentOffset.y + geo.containerSize.height < bottomLimit - 2
                )
            } action: { _, next in
                state = next
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: state.top ? top : 0)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: state.bottom ? bottom : 0)
                }
                .animation(.easeOut(duration: 0.18), value: state)
            }
    }
}

// MARK: - macOS 红绿灯留白

extension View {
    /// 隐藏标题栏后红绿灯悬浮在窗口左上角;给面板/内容顶部留出安全高度。
    /// 非 macOS 平台为无操作。
    ///
    /// 高度取 `WindowChrome.topClearance`(见 App/WindowChrome.swift)这一个固定值:
    /// RootView 已忽略系统顶部安全区,不会出现"安全区 + 补白"双重叠加的空顶栏。
    /// 紧凑页面也消费相同留白;阅读器的分段栏自行避开红绿灯。
    func trafficLightTopPadding(_ extra: CGFloat = 0) -> some View {
        modifier(TrafficLightTopPaddingModifier(extra: extra))
    }
}

private struct TrafficLightTopPaddingModifier: ViewModifier {
    var extra: CGFloat
    @Environment(\.trafficLightClearance) private var clearance

    func body(content: Content) -> some View {
        #if os(macOS)
        content.padding(.top, clearance + extra)
        #else
        content
        #endif
    }
}

extension View {
    /// Keep the same interactive GlassSurface and label contrast as the floating tools,
    /// including when the window is inactive beside another app.
    func readerAction(prominent: Bool = false) -> some View {
        font(.system(size: 12, weight: .medium))
            .buttonStyle(LiquidActionButtonStyle(prominent: prominent, horizontalPadding: 11, verticalPadding: 6))
    }
}
