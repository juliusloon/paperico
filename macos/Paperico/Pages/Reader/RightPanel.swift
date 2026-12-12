import SwiftUI

/// Paragraph actions change the evidence above the conversation. The composer stays mounted
/// through evidence changes, resizing, and moves between the drawer and sidebar.
struct RightPanel: View {
    @Environment(ReaderStore.self) private var reader
    @Binding var destination: Router.Destination
    let requestID: UUID
    let workflow: Bool
    let evidence: [ReaderEvidence]
    let evidenceError: String
    let select: (ReaderEvidence?, Bool) -> Void
    let focused: (String, String?, ReaderEvidence.Kind) -> Void
    let refresh: () -> Void
    let close: () -> Void
    let revealEvidence: () -> Void
    let showSource: (ChemicalSourcePreview) -> Void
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
            HStack(spacing: 8) {
                if destination.tab != .overview {
                    PillIconButton(title: "返回论文信息", icon: "chevron.backward", size: 29) { select(nil, false) }
                }
                Text(destination.tab == .overview ? "论文信息" : (destination.tab == .molecules ? "分子证据" : "实验证据"))
                    .font(.headline)
                Spacer(minLength: 0)
                if destination.tab == .overview {
                    PillIconButton(title: "识别与任务", icon: "sparkles", size: 30) { select(nil, true) }
                }
                Menu {
                    if !evidenceError.isEmpty {
                        Text(evidenceError)
                        Button("重新载入证据", action: refresh)
                    } else if evidence.isEmpty { Text("还没有识别记录") }
                    ForEach([ReaderEvidence.Kind.molecule, .experiment], id: \.self) { kind in
                        let entries = evidence.indices.filter { evidence[$0].kind == kind }
                        if !entries.isEmpty {
                            Section(kind == .molecule ? "分子结构" : "实验记录") {
                                ForEach(entries, id: \.self) { index in
                                    let entry = evidence[index]
                                    Button {
                                        select(entry, false)
                                        if let id = entry.blocks.first { reader.scrollToBlock(id, centered: true) }
                                    } label: {
                                        Text(directoryLabel(entry))
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button("识别与任务", systemImage: "sparkles") { select(nil, true) }
                } label: {
                    Label("\(evidence.count)", systemImage: "list.bullet.rectangle")
                }.menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 10).frame(height: 30)
                    .liquidTool().help("证据目录").accessibilityLabel("证据目录")
                PillIconButton(title: "收起论文信息与问答", icon: "sidebar.right", size: 30, action: close)
            }.padding(12)
            if destination.tab == .overview {
                MetaCard()
            } else {
                ChemistryPanel(tab: $destination.tab, requested: destination, startWorkflow: workflow,
                               focused: focused, refresh: refresh, revealEvidence: revealEvidence, showSource: showSource)
                    .id(requestID)
            }
        }
    }

    private func directoryLabel(_ entry: ReaderEvidence) -> String {
        let page = reader.paper?.blocks.first { $0.id == entry.blocks.first }?.pageIdx
        let source = page.map { "P\($0 + 1)" } ?? (entry.source == "正文" ? "未定位" : entry.source)
        let prefix = entry.kind == .experiment ? entry.label + " · " : ""
        return prefix + String(entry.title.prefix(48)) + " · " + source
    }
}
