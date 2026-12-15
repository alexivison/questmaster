import Foundation

/// How the right column's width changes when an artifact opens in it or closes (`DashboardPageGeometry.columnWidth`): the column's drawn width
/// moves over `standard` on the Snappy easing, and the list does not re-lay out frame by frame while it does. As `DashboardColumnMotion` does for
/// opening and closing, the list takes the room the column will need at the start of a widening (under the column as it grows) and gives it back at the
/// end of a narrowing, so the list stands in the larger of the two widths while the column moves and only the column's own frame animates.
///
/// The page asks it what to do (`request`) and tells it when the step has run (`finished`); the page owns the views.
public struct DashboardColumnWidthMotion: Equatable, Sendable {
    /// The width the column is heading for, or stands at.
    public private(set) var target: Double
    /// The width the list leaves for the column: the target, or while a step runs the larger of the old and the new.
    public private(set) var layoutWidth: Double
    /// A step is running.
    public private(set) var isRunning = false

    public init(width: Double) {
        target = width
        layoutWidth = width
    }

    /// The column should now be `width` wide. `animated` is false for a change that is not an artifact opening or closing (a resize of the window) and
    /// while the page is not on screen or the column not open; Reduce Motion is read by the caller's `reduceMotion`.
    public mutating func request(width: Double, animated: Bool, reduceMotion: Bool) -> DashboardColumnStep {
        guard width != target else {
            return .unchanged
        }
        let previous = target
        target = width
        guard animated, !reduceMotion else {
            isRunning = false
            layoutWidth = width
            return .snap
        }
        isRunning = true
        // A request that reverses a step in flight keeps the larger room it already holds.
        layoutWidth = max(layoutWidth, previous, width)
        return .animate
    }

    /// The step ran its course: the list takes the target width.
    public mutating func finished() {
        guard isRunning else {
            return
        }
        isRunning = false
        layoutWidth = target
    }
}
