import SwiftUI

/// Keep the document and conversation mounted while inspecting evidence.
struct RightPanel: View {
    @Environment(ReaderStore.self) private var reader
    @Binding var tab: Router.Inspector
    let close: () -> Void
    let revealEvidence: () -> Void
    let showSource: (ChemicalSourcePreview) -> Void
    @State private var chatVisited = false
    @State private var chemistryVisited = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Picker("阅读工具", selection: $tab) {
                    ForEach(Router.Inspector.allCases, id: \.self) { option in
                        Text(option.rawValue).tag(option)
                    }
                }.pickerStyle(.segmented).labelsHidden()
                Button(action: close) { Image(systemName: "sidebar.right").frame(width: 24, height: 26) }
                    .buttonStyle(.plain).help("收起阅读工具")
            }.padding(13)
            Divider()
            ZStack {
                if tab == .overview { MetaCard() }
                if chemistryVisited || isChemistry {
                    ChemistryPanel(tab: $tab, revealEvidence: revealEvidence, showSource: showSource)
                        .opacity(isChemistry ? 1 : 0).disabled(!isChemistry)
                        .allowsHitTesting(isChemistry).accessibilityHidden(!isChemistry)
                }
                if chatVisited || tab == .chat {
                    ChatPanel(paperId: reader.paper?.paper.id ?? "")
                        .opacity(tab == .chat ? 1 : 0).disabled(tab != .chat)
                        .allowsHitTesting(tab == .chat).accessibilityHidden(tab != .chat)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .liquidPanel().environment(\.floatingSurface, true)
        .onChange(of: tab, initial: true) { _, value in
            if value == .chat { chatVisited = true }
            if isChemistry { chemistryVisited = true }
        }
    }
    private var isChemistry: Bool { tab == .molecules || tab == .experiments }
}
