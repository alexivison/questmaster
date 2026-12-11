import Foundation

/// The figure in the pane's Log: it stands at the Log's bottom left with its feet on the Log's bottom, and the entries level with it are set in
/// to its right (the figure's width and a gap), the way text runs round a float. An entry is level with the figure when any of it lies at or
/// below the figure's top; the older entries above run the whole width. The rule counts from the bottom, newest first, and an entry's height
/// depends on its width, so the layout hands the heights in as a function.
public enum DashboardLogFloat {
    /// Which entries are set in: `insets[i]` is true when entry `i` (oldest first) is level with the figure. `height(i, inset)` is entry `i`'s height
    /// drawn set in (true) or full width (false); `spacing` is the gap between entries and `figureHeight` the figure's slot height, which
    /// stands on the Log's bottom.
    public static func insets(count: Int, figureHeight: Double, spacing: Double, height: (Int, Bool) -> Double) -> [Bool] {
        var insets = [Bool](repeating: false, count: count)
        guard figureHeight > 0 else {
            return insets
        }
        // The height of everything newer than the entry, spacing included: where the entry's bottom edge stands above the Log's bottom.
        var below = 0.0
        for index in stride(from: count - 1, through: 0, by: -1) {
            guard below < figureHeight else {
                break
            }
            insets[index] = true
            below += height(index, true) + spacing
        }
        return insets
    }
}
