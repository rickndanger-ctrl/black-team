import SwiftUI
import BlackTeamKit

/// What the emblem is showing. Only live work glows; offline, approval and stopping stay still.
enum AvatarState: Equatable {
    case idle, preparing, thinking, responding, working

    init(_ activity: ResponseActivity?) {
        guard let activity, activity.glowing else { self = .idle; return }
        switch activity.phase {
        case .preparing: self = .preparing
        case .thinking: self = .thinking
        case .responding: self = .responding
        default: self = .working
        }
    }
    var isActive: Bool { self != .idle }
}

/// The emblem as the assistant's avatar: a flat, still, sharp square mark. A tiny 6pt dot (the same one used
/// for "Running / Local") shows while the model is working — no glow, no breathing, no orbiting ring.
struct AgentAvatar: View {
    var state: AvatarState = .idle
    var large = false
    var diameter: CGFloat?
    @Environment(\.btTheme) private var theme

    init(state: AvatarState = .idle, large: Bool = false, diameter: CGFloat? = nil) { self.state = state; self.large = large; self.diameter = diameter }
    init(activity: ResponseActivity?, large: Bool = false) { self.init(state: AvatarState(activity), large: large) }

    private var size: CGFloat { diameter ?? (large ? 76 : 42) }

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(theme.surface2)
            .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).stroke(theme.line2, lineWidth: 1))
            .overlay(IconView(.terminal, size: size * 0.46, stroke: 1.5).foregroundStyle(theme.ink))
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                if state.isActive {
                    Circle().fill(theme.ok).frame(width: 6, height: 6)
                        .overlay(Circle().stroke(theme.surface2, lineWidth: 1.5))
                        .offset(x: 1, y: 1)
                }
            }
            .accessibilityLabel(state.isActive ? "Black Team is working" : "Black Team")
    }
}
