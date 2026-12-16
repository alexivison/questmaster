import Foundation

/// Where the chat's bubbles stand across the Log's content width (decided 2026-12-16, the user, quest qst-1797393295). A bubble is as wide as its
/// text (up to `bubbleMaxWidth`), so a short reply sits at the left and a short message of the user's at the right, and the edge nearest its side
/// stands `bubbleMargin` in from that side of the content: the user's from the right, the agent's from the left. The avatar under a bubble stands
/// at the content's edge, so the margin is its radius and the bubble's outer edge lines up with the avatar's centre.
public enum DashboardChatGeometry {
    /// The 20pt disc under every bubble: the agent's portrait, the user's Questmaster Q.
    public static let avatarDiameter = 20.0
    /// 10: the avatar's radius, so a bubble's outer edge is level with the centre of the avatar under it.
    public static let bubbleMargin = avatarDiameter / 2

    /// The widest a bubble grows: the content width less the margin on its own side. Longer text wraps.
    public static func bubbleMaxWidth(contentWidth: Double) -> Double {
        max(0, contentWidth - bubbleMargin)
    }

    /// The x, from the content's left edge, of a bubble's outer edge: the agent's left edge, the user's right edge.
    public static func bubbleOuterEdge(isUser: Bool, contentWidth: Double) -> Double {
        isUser ? contentWidth - bubbleMargin : bubbleMargin
    }

    /// The x, from the content's left edge, of the avatar's centre: the agent's at the left, the user's at the right.
    public static func avatarCentre(isUser: Bool, contentWidth: Double) -> Double {
        isUser ? contentWidth - avatarDiameter / 2 : avatarDiameter / 2
    }
}
