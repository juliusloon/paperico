import SwiftUI

/// Shared concentric geometry for the two floating reader inspector cards.
enum InspectorCardSpec {
    static let cornerRadius: CGFloat = CornerRadius.floating
    static let edgeInset: CGFloat = 8
    static let headerControlSize: CGFloat = ControlSpec.compactHeight
    static let headerHeight: CGFloat = headerControlSize + edgeInset * 2
    static let innerCornerRadius: CGFloat = CornerRadius.concentric(outer: cornerRadius, inset: edgeInset)
    static let composerInnerInset: CGFloat = 3
    static let composerSendSize: CGFloat = (innerCornerRadius - composerInnerInset) * 2
}

private struct InspectorChatCollapsedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var inspectorChatCollapsed: Bool {
        get { self[InspectorChatCollapsedKey.self] }
        set { self[InspectorChatCollapsedKey.self] = newValue }
    }
}

fileprivate enum InspectorSplitMode: String {
    case split
    case infoCollapsed
    case chatCollapsed
}

/// Paragraph actions change the evidence above the conversation. The composer stays mounted
/// through evidence changes, resizing, and moves between the drawer and sidebar.
struct RightPanel: View {
    @Environment(\.palette) private var palette
    @Environment(\.drawerSurface) private var drawerSurface
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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

    private static let fractionDefaultsKey = "reader.inspectorFraction"
    private static let splitModeDefaultsKey = "reader.inspectorSplitMode"

    @State private var fraction: Double = {
        let stored = UserDefaults.standard.double(forKey: RightPanel.fractionDefaultsKey)
        return stored > 0 ? stored : 0.54
    }()
    @State private var splitMode: InspectorSplitMode = {
        let raw = UserDefaults.standard.string(forKey: RightPanel.splitModeDefaultsKey) ?? InspectorSplitMode.split.rawValue
        return InspectorSplitMode(rawValue: raw) ?? .split
    }()

    var body: some View {
        InspectorSplitContainer(
            fraction: $fraction,
            splitMode: $splitMode,
            elevated: drawerSurface,
            onPersist: persistSplit,
            topContent: expandedInformation,
            topCollapsedHeader: collapsedInformationHeader,
            bottomContent: ChatPanel(
                paperId: reader.paper?.paper.id ?? "",
                onExpand: expandSplit
            )
        )
        .onChange(of: requestID) { _, _ in
            if splitMode == .infoCollapsed {
                expandSplit()
            }
        }
        .onChange(of: destination.tab) { _, newTab in
            if newTab != .overview && splitMode == .infoCollapsed {
                expandSplit()
            }
        }
        .onChange(of: reader.attachedContext.count) { oldCount, newCount in
            if newCount > oldCount && splitMode == .chatCollapsed {
                expandSplit()
            }
        }
    }

    private func persistSplit() {
        UserDefaults.standard.set(fraction, forKey: Self.fractionDefaultsKey)
        UserDefaults.standard.set(splitMode.rawValue, forKey: Self.splitModeDefaultsKey)
    }

    private func expandSplit() {
        withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
            splitMode = .split
            fraction = min(0.68, max(0.32, fraction))
        }
        persistSplit()
    }

    private var collapsedInformationHeader: some View {
        Button {
            expandSplit()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: collapsedInfoIcon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text(collapsedInfoTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.gray800)
                    .lineLimit(1)
                if destination.tab == .overview, let title = reader.paper?.paper.displayTitle, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.gray500)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.gray400)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("展开\(collapsedInfoTitle)")
        .accessibilityLabel("展开\(collapsedInfoTitle)")
    }

    private var expandedInformation: some View {
        VStack(spacing: 0) {
            if destination.tab != .overview {
                HStack(spacing: 8) {
                    PillIconButton(title: "返回论文信息", icon: "chevron.backward", size: InspectorCardSpec.headerControlSize) {
                        select(nil, false)
                    }
                    Text(destination.tab == .molecules ? "分子档案" : "反应记录")
                        .font(.headline)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, InspectorCardSpec.edgeInset)
                .padding(.horizontal, InspectorCardSpec.edgeInset)
            }
            if destination.tab == .overview {
                MetaCard { tab, document, item in
                    if tab == .overview {
                        select(nil, true)
                    } else if let item,
                              let entry = evidence.first(where: { $0.document == document && $0.item == item }) {
                        select(entry, false)
                    } else {
                        destination = Router.Destination(tab: tab, document: document, item: item)
                    }
                }
            } else {
                ChemistryPanel(tab: $destination.tab, requested: destination, startWorkflow: workflow,
                               focused: focused, refresh: refresh, revealEvidence: revealEvidence, showSource: showSource)
                    .id(requestID)
            }
        }
    }

    private var collapsedInfoTitle: String {
        switch destination.tab {
        case .overview: return "论文信息"
        case .molecules: return "分子档案"
        case .reactions: return "反应记录"
        }
    }

    private var collapsedInfoIcon: String {
        switch destination.tab {
        case .overview: return Ic.fileText
        case .molecules: return "hexagon"
        case .reactions: return "arrow.left.arrow.right"
        }
    }
}

/// Isolates high-frequency live drag state (`dragOrigin`/`dragHeight`) from heavy
/// `MetaCard`, `ChemistryPanel`, and `ChatPanel` subtrees so vertical resizing
/// moves only the frame bounds and keeps both panels permanently mounted.
private struct InspectorSplitContainer<Top: View, TopCollapsed: View, Bottom: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var fraction: Double
    @Binding var splitMode: InspectorSplitMode
    let elevated: Bool
    let onPersist: () -> Void
    let topContent: Top
    let topCollapsedHeader: TopCollapsed
    let bottomContent: Bottom

    @State private var dragOrigin: CGFloat?
    @State private var dragHeight: CGFloat?
    private let gap: CGFloat = 12

    private struct SplitBounds {
        let minSplitTop: CGFloat
        let minSplitBottom: CGFloat
        let maxSplitTop: CGFloat
        let collapseTop: CGFloat
        let collapseBottom: CGFloat
    }

    private func resolvedSplitBounds(available: CGFloat, collapsedHeight: CGFloat) -> SplitBounds {
        let minSplitTop = min(136, available * 0.36)
        let minSplitBottom = min(168, available * 0.36)
        let maxSplitTop = max(minSplitTop, available - minSplitBottom)
        let collapseTop = min(96, (collapsedHeight + minSplitTop) * 0.5)
        let collapseBottom = min(116, (collapsedHeight + minSplitBottom) * 0.5)
        return SplitBounds(
            minSplitTop: minSplitTop,
            minSplitBottom: minSplitBottom,
            maxSplitTop: maxSplitTop,
            collapseTop: collapseTop,
            collapseBottom: collapseBottom
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let available = max(0, geometry.size.height - gap)
            let collapsedHeight = min(InspectorCardSpec.headerHeight, available * 0.48)
            let minHeight = collapsedHeight
            let maxHeight = max(minHeight, available - collapsedHeight)
            let bounds = resolvedSplitBounds(available: available, collapsedHeight: collapsedHeight)
            let restingHeight: CGFloat = {
                switch splitMode {
                case .infoCollapsed:
                    return minHeight
                case .chatCollapsed:
                    return maxHeight
                case .split:
                    return min(bounds.maxSplitTop, max(bounds.minSplitTop, available * fraction))
                }
            }()
            let height = min(maxHeight, max(minHeight, dragHeight ?? restingHeight))
            let infoCollapsed = height <= collapsedHeight + 12
            let chatCollapsed = (available - height) <= collapsedHeight + 12

            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    Color.clear
                        .overlay(alignment: .top) {
                            topContent
                        }
                        .opacity(infoCollapsed ? 0 : 1)
                        .allowsHitTesting(!infoCollapsed)
                        .accessibilityHidden(infoCollapsed)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: infoCollapsed)

                    topCollapsedHeader
                        .frame(height: collapsedHeight)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .opacity(infoCollapsed ? 1 : 0)
                        .allowsHitTesting(infoCollapsed)
                        .accessibilityHidden(!infoCollapsed)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: infoCollapsed)
                }
                .frame(height: height, alignment: .top)
                .liquidPanel(cornerRadius: InspectorCardSpec.cornerRadius, elevated: elevated)

                ReaderDivider(axis: .vertical, label: "调整信息与对话卡片高度") { translation in
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        if dragOrigin == nil { dragOrigin = height }
                        dragHeight = min(maxHeight, max(minHeight, (dragOrigin ?? height) + translation))
                    }
                } onEnd: {
                    let finalHeight = min(maxHeight, max(minHeight, dragHeight ?? height))
                    let nextMode: InspectorSplitMode
                    let nextFraction: Double
                    let targetHeight: CGFloat
                    if available > collapsedHeight * 2 + 24 {
                        if finalHeight < bounds.collapseTop {
                            nextMode = .infoCollapsed
                            nextFraction = fraction
                            targetHeight = minHeight
                        } else if (available - finalHeight) < bounds.collapseBottom {
                            nextMode = .chatCollapsed
                            nextFraction = fraction
                            targetHeight = maxHeight
                        } else {
                            let clamped = min(bounds.maxSplitTop, max(bounds.minSplitTop, finalHeight))
                            nextMode = .split
                            nextFraction = clamped / available
                            targetHeight = clamped
                        }
                    } else if available > 0 {
                        nextMode = .split
                        nextFraction = finalHeight / available
                        targetHeight = finalHeight
                    } else {
                        nextMode = splitMode
                        nextFraction = fraction
                        targetHeight = finalHeight
                    }

                    if abs(targetHeight - finalHeight) <= 0.5 {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            splitMode = nextMode
                            fraction = nextFraction
                            dragOrigin = nil
                            dragHeight = nil
                        }
                    } else {
                        withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
                            splitMode = nextMode
                            fraction = nextFraction
                            dragOrigin = nil
                            dragHeight = nil
                        }
                    }
                    onPersist()
                }
                .frame(height: gap)

                bottomContent
                    .environment(\.inspectorChatCollapsed, chatCollapsed)
                    .frame(height: max(0, available - height), alignment: .top)
                    .liquidPanel(cornerRadius: InspectorCardSpec.cornerRadius, elevated: elevated)
            }
            .environment(\.floatingSurface, true)
        }
    }
}
