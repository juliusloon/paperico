import SwiftUI

/// Tabs change the evidence above the conversation. The composer stays mounted
/// through evidence changes, resizing, and moves between the drawer and sidebar.
struct RightPanel: View {
    @Environment(ReaderStore.self) private var reader
    @Binding var tab: Router.Inspector
    let close: () -> Void
    let revealEvidence: () -> Void
    let showSource: (ChemicalSourcePreview) -> Void
    @State private var chemistryVisited = false
    @AppStorage("reader.inspectorFraction") private var fraction = 0.54
    @State private var dragOrigin: CGFloat?
    @State private var dragHeight: CGFloat?
    private let gap: CGFloat = 12

    var body: some View {
        GeometryReader { geometry in
            let available = max(0, geometry.size.height - gap)
            let minimum = min(190, available * 0.42)
            let maximum = max(minimum, available - 270)
            let height = min(maximum, max(minimum, dragHeight ?? available * fraction))
            VStack(spacing: 0) {
                information.frame(height: height).liquidPanel()
                ReaderDivider(axis: .vertical, label: "调整信息与对话卡片高度") { translation in
                    if dragOrigin == nil { dragOrigin = height }
                    dragHeight = min(maximum, max(minimum, (dragOrigin ?? height) + translation))
                } onEnd: {
                    if let dragHeight, available > 0 { fraction = dragHeight / available }
                    dragOrigin = nil
                    dragHeight = nil
                }
                .frame(height: gap)
                ChatPanel(paperId: reader.paper?.paper.id ?? "")
                    .frame(height: available - height).liquidPanel()
            }
            .environment(\.floatingSurface, true)
        }
    }

    private var information: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                SlidingChoice(selection: Binding(get: { tab.rawValue }, set: { value in
                    if let option = Router.Inspector(rawValue: value) { tab = option }
                }), options: Router.Inspector.allCases.map { ($0.rawValue, $0.rawValue) })
                PillIconButton(title: "收起阅读工具", icon: "sidebar.right", size: 34, action: close)
            }.padding(12)
            ZStack {
                if tab == .overview { MetaCard() }
                if chemistryVisited || tab != .overview {
                    ChemistryPanel(tab: $tab, revealEvidence: revealEvidence, showSource: showSource)
                        .opacity(tab == .overview ? 0 : 1)
                        .disabled(tab == .overview)
                        .allowsHitTesting(tab != .overview)
                        .accessibilityHidden(tab == .overview)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: tab, initial: true) { _, value in
            if value != .overview { chemistryVisited = true }
        }
    }
}
