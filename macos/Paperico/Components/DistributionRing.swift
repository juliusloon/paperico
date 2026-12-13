import SwiftUI
import Charts

extension Palette {
    // The same ordered ink scale is used in legends, graph nodes and sectors.
    func seriesColor(_ index: Int) -> Color {
        let inks = ["#386BDD", "#4EA7BC", "#766DC4", "#80ACEE", "#40877F", "#475E95", "#AB98D2", "#7394AD"]
        guard inks.indices.contains(index) else {
            return accent.mix(with: gray200, ratio: dark ? 0.26 : 0.13)
        }
        if index == 0 { return accent }
        let ink = (Color(hex: inks[index]) ?? accent).mix(with: accent, ratio: 0.88)
        return dark ? ink.mix(with: .white, ratio: 0.74) : ink
    }
}

struct DistributionRing: View {
    struct Slice: Identifiable {
        let id: Int
        let label: String
        let count: Int
        let color: Color
    }

    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let values: [Slice]
    let selected: Int?
    let total: Int
    let unit: String
    let select: (Int) -> Void

    private let radius: CGFloat = 64
    private let innerRatio: CGFloat = 0.69

    @State private var hoveredSlice: Slice?
    @State private var hoverPoint: CGPoint?
    @State private var containerWidth: CGFloat = 186
    @State private var tooltipSize: CGSize = .zero

    private var diameter: CGFloat { radius * 2 }

    var body: some View {
        let chartOriginX = max(0, (containerWidth - diameter) / 2)

        Chart(values.filter { $0.count > 0 }) { slice in
            let highlighted = selected == slice.id || hoveredSlice?.id == slice.id
            SectorMark(
                angle: .value("数量", Double(slice.count)),
                innerRadius: .ratio(innerRatio),
                outerRadius: .ratio(highlighted ? 1.0 : 0.94),
                angularInset: 0.85
            )
            .cornerRadius(2.5)
            .foregroundStyle(slice.color)
            .accessibilityLabel(slice.label)
            .accessibilityValue(String(slice.count))
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hoveredSlice?.id)
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let location):
                if let hit = slice(at: location) {
                    hoveredSlice = hit
                    hoverPoint = location
                } else {
                    hoveredSlice = nil
                    hoverPoint = nil
                }
            case .ended:
                hoveredSlice = nil
                hoverPoint = nil
            }
        }
        .onTapGesture { point in
            if let hit = slice(at: point) {
                select(hit.id)
            }
        }
        .overlay {
            VStack(spacing: 1) {
                Text("\(total)").font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }.allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _, next in
            containerWidth = next
        }
        .overlay(alignment: .topLeading) {
            if let slice = hoveredSlice, let point = hoverPoint {
                let halfW = (tooltipSize.width > 0 ? tooltipSize.width : 80) / 2
                let tipH = tooltipSize.height > 0 ? tooltipSize.height : 26
                let pointerX = chartOriginX + point.x
                let clampedX = min(max(halfW + 2, pointerX), max(halfW + 2, containerWidth - halfW - 2))
                let targetX = clampedX - halfW
                let targetY = max(-8, point.y - tipH - 14)

                hoverTooltip(for: slice)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { _, next in
                        tooltipSize = next
                    }
                    .offset(x: targetX, y: targetY)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .onChange(of: values.count) { _, _ in
            hoveredSlice = nil
            hoverPoint = nil
        }
        .onDisappear {
            hoveredSlice = nil
            hoverPoint = nil
        }
    }

    private func hoverTooltip(for slice: Slice) -> some View {
        let shape = Capsule(style: .continuous)
        return HStack(spacing: 6) {
            Circle()
                .fill(slice.color)
                .frame(width: 7, height: 7)
            Text(slice.label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.gray900)
                .lineLimit(1)
            Text("\(slice.count)")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(palette.gray600)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .fixedSize()
        .background {
            GlassSurface(shape: shape, bordered: true)
                .environment(\.floatingSurface, true)
                .shadow(color: palette.shadowFloat, radius: 10, y: 4)
        }
    }

    private func slice(at point: CGPoint) -> Slice? {
        // Start at twelve o’clock, clockwise.
        let x = point.x - radius
        let y = point.y - radius
        let dist = hypot(x, y)
        guard dist >= radius * innerRatio, dist <= radius else { return nil }
        let totalCount = values.reduce(0) { $0 + $1.count }
        guard totalCount > 0 else { return nil }
        let turns = atan2(x, -y) / (2 * .pi)
        var value = (turns < 0 ? turns + 1 : turns) * Double(totalCount)
        for slice in values where slice.count > 0 {
            if value < Double(slice.count) { return slice }
            value -= Double(slice.count)
        }
        return nil
    }
}

/// The chart sits at the bottom with short lists and stays reachable on small windows.
struct GroupSidebarScroll<Rows: View, Footer: View>: View {
    var inset: CGFloat = WorkspaceLayoutSpec.sidebarInset
    var pinFooter: Bool = false
    @ViewBuilder let rows: () -> Rows
    @ViewBuilder let footer: () -> Footer
    @State private var showBottomFade = false

    var body: some View {
        if pinFooter {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 2) {
                        rows()
                    }
                    .padding(.horizontal, inset)
                    .padding(.top, inset)
                    .padding(.bottom, 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onScrollGeometryChange(for: Bool.self) { geo in
                    geo.contentSize.height > geo.containerSize.height + 1 &&
                    geo.contentOffset.y + geo.containerSize.height < geo.contentSize.height - 2
                } action: { _, visible in
                    showBottomFade = visible
                }
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: showBottomFade ? 28 : 0)
                    }
                    .animation(.easeOut(duration: 0.16), value: showBottomFade)
                }
                footer()
            }
        } else {
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: 2) {
                        rows()
                        Spacer(minLength: 10)
                        footer()
                    }.padding(inset).frame(minHeight: geometry.size.height, alignment: .top)
                }
            }
        }
    }
}

/// Compact circular indicator for per-paper reading progress in list rows.
struct ReadingProgressRing: View {
    @Environment(\.palette) private var palette
    let progress: Double
    var size: CGFloat = 34
    var lineWidth: CGFloat = 2.75

    private var clamped: Double { min(100, max(0, progress.isFinite ? progress : 0)) }
    private var percent: Int { Int(clamped.rounded()) }
    private var complete: Bool { percent >= 100 }

    var body: some View {
        ZStack {
            Circle()
                .stroke(palette.hairlineBorder, lineWidth: lineWidth)
            if clamped > 0 {
                Circle()
                    .trim(from: 0, to: clamped / 100)
                    .stroke(complete ? palette.success : palette.accent,
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            if complete {
                Image(systemName: "checkmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(palette.success)
            } else {
                Text("\(percent)%")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(percent > 0 ? palette.gray700 : palette.gray400)
            }
        }
        .frame(width: size, height: size)
        .help("已读 \(percent)%")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("阅读进度")
        .accessibilityValue("\(percent)%")
    }
}
