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

    let values: [Slice]
    let selected: Int?
    let total: Int
    let unit: String
    let select: (Int) -> Void
    private let radius: CGFloat = 68
    private let innerRatio: CGFloat = 0.69

    var body: some View {
        Chart(values.filter { $0.count > 0 }) { slice in
            SectorMark(angle: .value("数量", Double(slice.count)), innerRadius: .ratio(innerRatio),
                       outerRadius: .ratio(selected == slice.id ? 1 : 0.94), angularInset: 0.85)
                .cornerRadius(2.5)
                .foregroundStyle(slice.color)
                .accessibilityLabel(slice.label)
                .accessibilityValue(String(slice.count))
        }
        .frame(width: radius * 2, height: radius * 2)
        .contentShape(Circle())
        .onTapGesture { point in
            // Start at twelve o’clock, clockwise. Hover and scroll must never filter.
            let x = point.x - radius, y = point.y - radius
            guard hypot(x, y) >= radius * innerRatio else { return }
            let turns = atan2(x, -y) / (2 * .pi)
            var value = (turns < 0 ? turns + 1 : turns) * Double(values.reduce(0) { $0 + $1.count })
            for slice in values where slice.count > 0 {
                if value < Double(slice.count) { select(slice.id); return }
                value -= Double(slice.count)
            }
        }
        .overlay {
            VStack(spacing: 1) {
                Text("\(total)").font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }.allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity)
    }
}

/// The chart sits at the bottom with short lists and stays reachable on small windows.
struct GroupSidebarScroll<Rows: View, Footer: View>: View {
    var inset: CGFloat = 8
    @ViewBuilder let rows: () -> Rows
    @ViewBuilder let footer: () -> Footer
    var body: some View {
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
