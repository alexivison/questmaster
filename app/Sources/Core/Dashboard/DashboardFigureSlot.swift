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

/// The figure beside the Battle Report's message field: one slot for every class, so the field's left edge never moves when the
/// selection does. It is as wide as the widest idle figure standing centred on its body, and as tall as the tallest, each rounded up
/// to a whole `step`. The field is as tall as the slot, and a figure's soles stand on the field's bottom edge.
public struct DashboardFigureSlot: Equatable, Sendable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    /// The slot for the reach of the masters' idle figures and the familiars' (the art that can show), each drawn at its own
    /// `pixel` points per art pixel; nil for a kind with no art.
    public static func fitting(
        masters: DashboardFigureExtent?, masterPixel: Double,
        familiars: DashboardFigureExtent?, familiarPixel: Double,
        step: Double
    ) -> DashboardFigureSlot {
        let kinds = [(masters, masterPixel), (familiars, familiarPixel)].compactMap { extent, pixel in
            extent.map { (width: Double(2 * $0.halfWidth) * pixel, height: Double($0.height) * pixel) }
        }
        return DashboardFigureSlot(
            width: roundedUp(kinds.map(\.width).max() ?? 0, to: step),
            height: roundedUp(kinds.map(\.height).max() ?? 0, to: step)
        )
    }

    private static func roundedUp(_ value: Double, to step: Double) -> Double {
        step > 0 ? (value / step).rounded(.up) * step : value
    }

    /// The message field's width: what the pane's content leaves beside the slot and the gap between them. The whole content width
    /// when there is no art.
    public func fieldWidth(contentWidth: Double, gap: Double) -> Double {
        width > 0 ? contentWidth - width - gap : contentWidth
    }
}
