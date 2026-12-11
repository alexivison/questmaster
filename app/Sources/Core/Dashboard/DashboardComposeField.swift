import Foundation

/// The message field with the selected session's figure standing in it, at its left (decided 2026-12-11: the figure and the input read as one
/// entity). The figure's slot (`DashboardFigureSlot`) stands on the box's bottom edge inside a padding, and the text area runs to its right.
/// One height serves every class and familiar, so the field never jumps when the selection changes: the tallest idle slot over all of them, the
/// padding above and below it, rounded up to a whole `step`. The figure stands on the bottom whatever its own height.
public enum DashboardComposeField {
    /// The field's height: the tallest of `slotHeights` and the padding above and below it, rounded up to `step`, and never less than `minimum`
    /// (the field's height while no art has been measured).
    public static func height(slotHeights: [Double], padding: Double, step: Double, minimum: Double) -> Double {
        let tallest = slotHeights.max() ?? 0
        guard tallest > 0 else {
            return minimum
        }
        let raw = tallest + 2 * padding
        return max(step > 0 ? (raw / step).rounded(.up) * step : raw, minimum)
    }

    /// How far the text area is set in beyond the text's own inset, so the text starts a `gap` right of the figure's slot: the padding, the slot,
    /// the gap, less the inset the text already has. Nothing for an empty slot (no figure, no art yet): the text starts where it always did.
    public static func textLeadingInset(slotWidth: Double, padding: Double, gap: Double, textInset: Double) -> Double {
        guard slotWidth > 0 else {
            return 0
        }
        return max(padding + slotWidth + gap - textInset, 0)
    }
}
