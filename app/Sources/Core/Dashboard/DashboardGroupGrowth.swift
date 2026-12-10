import Foundation

/// Where the cursor's group stands in the list's scroll content, with the scroll it was measured under: its top and bottom from the content's
/// top, the clip's origin and the viewport's height.
public struct DashboardGroupSpan: Equatable, Sendable {
    public var top: Double
    public var bottom: Double
    public var origin: Double
    public var viewport: Double

    public init(top: Double, bottom: Double, origin: Double, viewport: Double) {
        self.top = top
        self.bottom = bottom
        self.origin = origin
        self.viewport = viewport
    }

    public var height: Double { bottom - top }

    /// Both ends inside the viewport (the fade margin is not asked: a group the list brought into view stands inside it).
    var isFullyVisible: Bool {
        top >= origin - DashboardGroupGrowth.tolerance && bottom <= origin + viewport + DashboardGroupGrowth.tolerance
    }
}

/// Whether the user is scrolling the list: a scroll gesture is in progress (momentum included), or one ended a moment ago. The App feeds it
/// the scroll view's live-scroll notifications and its clip's bounds changes that the list itself did not make.
public struct DashboardScrollActivity: Equatable, Sendable {
    /// How long after the last scroll the user is still taken to be scrolling.
    public static let grace: TimeInterval = 0.5

    private var isLive = false
    private var lastEvent: Date?

    public init() {}

    public mutating func began(at date: Date) {
        isLive = true
        lastEvent = date
    }

    public mutating func ended(at date: Date) {
        isLive = false
        lastEvent = date
    }

    /// The scroll position changed by the user (a wheel tick, a drag).
    public mutating func moved(at date: Date) {
        lastEvent = date
    }

    public func isScrolling(at date: Date) -> Bool {
        if isLive {
            return true
        }
        guard let lastEvent else {
            return false
        }
        return date.timeIntervalSince(lastEvent) < Self.grace
    }
}

/// The scroll that follows the cursor's group growing (a worker spawns into it, a pull request makes a row taller, a log grows) past the
/// list's bottom edge (decided 2026-12-10).
public enum DashboardGroupGrowth {
    /// Pixel slack when comparing two measured positions.
    static let tolerance = 0.5

    /// The offset that shows the whole group again, or nil to leave the list alone. It scrolls only when the change was growth, not a scroll
    /// (the group is taller, the clip's origin and the viewport are what they were), the group was fully visible before it grew (a group the
    /// user has scrolled partly or wholly out of view is never pulled back), and the user is not scrolling now. The scroll is the least that
    /// shows the group (`DashboardScrollTarget.origin`, a group taller than the viewport keeps its header at the top), then the least that
    /// still shows the cursor's row, so the row never leaves the view. `row` is the cursor's row after the growth, from its top to its bottom.
    public static func origin(
        before: DashboardGroupSpan, after: DashboardGroupSpan, row: (top: Double, bottom: Double)?, margin: Double, userScrolling: Bool
    ) -> Double? {
        guard !userScrolling,
              abs(after.origin - before.origin) <= tolerance, abs(after.viewport - before.viewport) <= tolerance,
              after.height > before.height + tolerance,
              before.isFullyVisible
        else {
            return nil
        }
        var target = DashboardScrollTarget.origin(top: after.top, bottom: after.bottom, origin: after.origin, viewport: after.viewport, margin: margin)
        if let row, let moved = DashboardScrollTarget.origin(
            top: row.top, bottom: row.bottom, origin: target ?? after.origin, viewport: after.viewport, margin: margin
        ) {
            target = moved
        }
        return target
    }
}
