import Foundation

/// How the prompt box shares its height, for the two layouts that draw it.
public enum DashboardPromptSizing {
    /// The box: its content's height, never under the message field's and never over `maximum`, which a taller field raises.
    public static func boxHeight(content: CGFloat, field: CGFloat, maximum: CGFloat) -> CGFloat {
        min(max(content, field), max(maximum, field))
    }

    /// The text over the rows in `available` (the gap between them left out). The rows keep their height while the text keeps `minText` of
    /// its own; the text takes what is left and scrolls. Rows too tall for that scroll too.
    public static func split(text: CGFloat, rows: CGFloat, available: CGFloat, minText: CGFloat) -> (text: CGFloat, rows: CGFloat) {
        let room = max(0, available)
        let rowsHeight = max(0, min(rows, room - min(text, minText)))
        return (min(text, room - rowsHeight), rowsHeight)
    }
}
