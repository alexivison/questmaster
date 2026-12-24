import Foundation

/// Where the chat's bubbles stand across the Log's content width (decided 2026-12-16, the user, quest qst-1797393295). A bubble is as wide as its
/// text (up to the content width less `bubbleMargin`), so a short reply sits at the left and a short message of the user's at the right, and the edge nearest its side
/// stands `bubbleMargin` in from that side of the content: the user's from the right, the agent's from the left. The avatar under a bubble stands
/// at the content's edge, so the margin is its radius and the bubble's outer edge lines up with the avatar's centre.
public enum DashboardChatGeometry {
    /// The 20pt disc under every bubble: the agent's portrait, the user's Questmaster Q.
    public static let avatarDiameter = 20.0
    /// 10: the avatar's radius, so a bubble's outer edge is level with the centre of the avatar under it.
    public static let bubbleMargin = avatarDiameter / 2
}
