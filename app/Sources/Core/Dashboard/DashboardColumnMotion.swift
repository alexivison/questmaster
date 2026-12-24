import Foundation

/// What the page does with a change of the right column's openness.
public enum DashboardColumnStep: Equatable, Sendable {
    /// The column is already heading there.
    case unchanged
    /// The column is in its new state at once: Reduce Motion, or a page that is not on screen.
    case snap
    /// The column moves to its new state over one step (`DashboardColumnMotion.target`).
    case animate
}

/// Which columns are open, as the page last laid them out: what `DashboardColumnPassage` compares.
public struct DashboardOpenColumns: Equatable, Sendable {
    public var column: Bool
    public var terminal: Bool
    /// Whether the page has room for the right column beside a terminal (`DashboardPagePlan.columnFitsBesideTerminal`).
    public var fits: Bool

    public init(column: Bool, terminal: Bool, fits: Bool) {
        self.column = column
        self.terminal = terminal
        self.fits = fits
    }
}

/// How the right column takes a change of its openness, the terminal column beside it considered.
public enum DashboardColumnPassage: Equatable, Sendable {
    /// It moves in or out by itself.
    case slide
    /// The arriving terminal covers it: it stays where it is until the terminal is in, then goes.
    case leaveUnderTerminal
    /// It is there or gone at once: a leaving terminal uncovers it, or the page's width changed what fits.
    case snap

    public static func of(_ old: DashboardOpenColumns, _ new: DashboardOpenColumns) -> DashboardColumnPassage {
        if old.terminal != new.terminal {
            return new.terminal && !new.column ? .leaveUnderTerminal : .snap
        }
        return new.terminal && old.fits != new.fits ? .snap : .slide
    }
}

/// How the sessions list moves with the sidebar: the two travel as one piece, across the sidebar's width and its gap, so neither passes over the
/// other. The list is laid out once a toggle, at the wider of its two widths, and its slot cuts off what reaches past the slot's far edge.
public enum DashboardSidebarMotion {
    /// The room the sidebar takes: its width and the gap after it.
    public static let room = DashboardPageGeometry.sidebarWidth + DashboardPageGeometry.columnGap

    /// How far the list stands from its slot while the sidebar is `presence` (0 gone, 1 in place) of the way in. `sidebarShown` says which slot: beside
    /// the sidebar, or over its room.
    public static func listShift(presence: Double, sidebarShown: Bool) -> Double {
        (min(max(presence, 0), 1) - (sidebarShown ? 1 : 0)) * room
    }

    /// How wide the list is drawn in a slot `slotWidth` wide: a list making room for an arriving sidebar keeps the width it had until the sidebar is in.
    public static func listWidth(slotWidth: Double, sidebarArriving: Bool) -> Double {
        max(0, slotWidth) + (sidebarArriving ? room : 0)
    }
}

/// How the Battle Report's right column comes and goes, as the dock comes and goes in the terminal view: it fades in and slides in from its edge over
/// `standard`, and out again on close. The list does not re-lay out frame by frame while it does: it takes the column's room (`layoutOpen`) at the
/// start of an opening, under the column as it arrives, and gives it back at the end of a closing, so only the column moves. The terminal column and the sidebar take the same steps, each with a motion of its own.
///
/// The page asks it what to do (`request`) and tells it when the step has run (`finished`); it owns the decisions, so they are tested, and the
/// page owns the views. A request while a step runs reverses it from where it stands: the room is kept as long as the column is on its way in or out.
public struct DashboardColumnMotion: Equatable, Sendable {
    /// Whether the column is open, or on its way to it.
    public private(set) var target: Bool
    /// Whether the list and the sidebar stand as with the column open: from the start of an opening to the end of a closing.
    public private(set) var layoutOpen: Bool
    /// A step is running.
    public private(set) var isRunning = false

    public init(open: Bool) {
        target = open
        layoutOpen = open
    }

    /// The column should now be `open`. `animated` is false while the page is not on screen; Reduce Motion is read by the caller's `reduceMotion`.
    public mutating func request(open: Bool, animated: Bool, reduceMotion: Bool) -> DashboardColumnStep {
        guard open != target else {
            return .unchanged
        }
        target = open
        guard animated, !reduceMotion else {
            isRunning = false
            layoutOpen = open
            return .snap
        }
        isRunning = true
        if open {
            layoutOpen = true
        }
        return .animate
    }

    /// The step ran its course: the room goes with a column that closed.
    public mutating func finished() {
        guard isRunning else {
            return
        }
        isRunning = false
        layoutOpen = target
    }

    /// How far out the column stands when it is `presence` (0 gone, 1 in place) of the way in: it slides in from its own edge, across its width.
    public static func offset(presence: Double, columnWidth: Double) -> Double {
        (1 - min(max(presence, 0), 1)) * columnWidth
    }
}
