import Foundation

/// How the prompt box shares its height, and the pane's foot its own, for the layouts that draw them.
public enum DashboardPromptSizing {
    /// The box: its content's height, never under the message field's and never over `maximum`, which a taller field raises. Offered less
    /// (`proposed`), it shrinks as far as `floor`, what its header, rows and refusal line take.
    public static func boxHeight(content: CGFloat, floor: CGFloat, field: CGFloat, maximum: CGFloat, proposed: CGFloat?) -> CGFloat {
        let ideal = min(max(content, field), max(maximum, field))
        guard let proposed else {
            return ideal
        }
        return min(ideal, max(proposed, field, floor))
    }

    /// The height of what stands under the Log, in `available` for both. Short of room, the prompt's text gives way while the Log keeps
    /// `logFloor`; then the Log, to nothing, while the text keeps `textKeep`; then the text again. It never goes under `floor`: the header,
    /// the rows and the refusal line are always whole.
    public static func footHeight(available: CGFloat, ideal: CGFloat, floor: CGFloat, textKeep: CGFloat, logFloor: CGFloat) -> CGFloat {
        let wanted = max(available - logFloor, min(ideal, floor + textKeep))
        return max(floor, min(ideal, wanted, available))
    }

    /// The text over the rows in `available` (the gap between them left out). The rows keep their height while the text keeps `minText` of
    /// its own; the text takes what is left and scrolls. Rows too tall for that scroll too.
    public static func split(text: CGFloat, rows: CGFloat, available: CGFloat, minText: CGFloat) -> (text: CGFloat, rows: CGFloat) {
        let room = max(0, available)
        let rowsHeight = max(0, min(rows, room - min(text, minText)))
        return (min(text, room - rowsHeight), rowsHeight)
    }
}
