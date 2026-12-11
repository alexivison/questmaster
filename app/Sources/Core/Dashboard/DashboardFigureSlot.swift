import Foundation

/// How far one class's idle figure reaches, in art pixels, about the body column and above the sole. The body column's left edge is
/// the slot's centre line (`placeRoot` puts it there), so a figure's reach is counted from that line, not from its bounding box: a staff
/// or antlers on one side widen that side only.
public struct DashboardFigureExtent: Equatable, Sendable {
    /// Pixels from the centre line to the figure's leftmost opaque pixel's left edge.
    public let left: Int
    /// Pixels from the centre line to the figure's rightmost opaque pixel's right edge.
    public let right: Int
    /// Pixels from the sole's bottom edge up to the figure's top.
    public let height: Int

    public init(left: Int, right: Int, height: Int) {
        self.left = left
        self.right = right
        self.height = height
    }

    /// The reach of a frame whose opaque pixels span `columns` and `rows` (zero-based, from the canvas's top left) on a pose whose
    /// body stands on `bodyColumn` and feet on `footRow`.
    public init(columns: ClosedRange<Int>, rows: ClosedRange<Int>, bodyColumn: Int, footRow: Int) {
        self.init(
            left: bodyColumn - columns.lowerBound,
            right: columns.upperBound + 1 - bodyColumn,
            height: TrackerTagLayout.figureHeight(topRow: rows.lowerBound, footRow: footRow)
        )
    }

    /// The reach of both: the furthest each way and the tallest.
    public func union(_ other: DashboardFigureExtent) -> DashboardFigureExtent {
        DashboardFigureExtent(left: max(left, other.left), right: max(right, other.right), height: max(height, other.height))
    }

    /// Half the width a slot needs to hold this figure centred on its body: its longer side.
    public var halfWidth: Int { max(left, right, 0) }
}

/// The figure at the bottom left of the Battle Report's Log: one slot per class (and per familiar), from the figure's own reach over its
/// idle and steady loops, so the entries set in beside it are set in by the same amount whatever pose it takes. It is as wide as the figure from its leftmost
/// to its rightmost opaque pixel and as tall as its tallest steady frame, each rounded up to a whole `step`. A figure's soles stand on the slot's bottom edge, which is
/// the Log's bottom.
public struct DashboardFigureSlot: Equatable, Sendable {
    /// The room the figure takes in the Log: its span from its leftmost to its rightmost opaque pixel, and its tallest frame, each rounded up.
    public let width: Double
    public let height: Double
    /// The box the figure is drawn in, centred on its body column (`TrackerAvatar` puts the body column on the box's centre line), and where its
    /// left edge stands relative to the slot's: at most zero, since the figure's short side is narrower than its long one.
    public let figureWidth: Double
    public let figureOffset: Double

    public init(width: Double, height: Double, figureWidth: Double? = nil, figureOffset: Double = 0) {
        self.width = width
        self.height = height
        self.figureWidth = figureWidth ?? width
        self.figureOffset = figureOffset
    }

    /// The slot for one figure's reach (`extent`, over the frames it stands in: `TrackerAvatarAnimation.figureFrames`), drawn at `pixel` points to an art pixel: as wide as the figure is from
    /// its leftmost to its rightmost pixel (so the entries beside it are set in by what it needs and no more) and as tall as its tallest steady frame,
    /// each rounded up to `step`. Its box stands on the body column, so a figure with a staff on one side reaches into the slot's left by
    /// the difference of its two sides.
    public static func fitting(extent: DashboardFigureExtent, pixel: Double, step: Double) -> DashboardFigureSlot {
        let box = roundedUp(Double(2 * extent.halfWidth) * pixel, to: step)
        return DashboardFigureSlot(
            width: roundedUp(Double(extent.left + extent.right) * pixel, to: step),
            height: roundedUp(Double(extent.height) * pixel, to: step),
            figureWidth: box,
            figureOffset: Double(extent.left) * pixel - box / 2
        )
    }

    private static func roundedUp(_ value: Double, to step: Double) -> Double {
        step > 0 ? (value / step).rounded(.up) * step : value
    }
}
