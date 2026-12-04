import SwiftUI

struct ChemicalReviewBadge: View {
    @Environment(\.palette) private var palette
    let state: ChemicalReviewState

    var body: some View {
        Label(state.label, systemImage: icon)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(state == .conflict ? palette.danger : palette.gray600)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .liquidInset(cornerRadius: 10)
            .accessibilityLabel("核对状态，\(state.label)")
    }

    private var icon: String {
        switch state {
        case .accepted: return "checkmark.circle"
        case .rejected: return "xmark.circle"
        case .conflict: return "exclamationmark.triangle"
        case .stale: return "arrow.clockwise"
        case .unreviewed: return "circle.dashed"
        }
    }
}
