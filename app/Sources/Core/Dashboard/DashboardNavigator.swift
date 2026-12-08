import Foundation
import Observation

/// The page's keyboard areas: the sessions list at the left and, in the column at the right, the panels stacked top to bottom (today the
/// detail pane alone).
public enum DashboardArea: Equatable, Sendable {
    case sessions
    case detail

    /// The right column's panels, top first. ⇧⌘K takes the keys to the first and ⇧⌘J to the last, as they do in the dock.
    public static let column: [DashboardArea] = [.detail]
}

/// What a press or a click on the page asks the App to do. Everything else it changes (the cursor, the area with the keys) the navigator
/// has already done.
public enum DashboardKeyAction: Equatable, Sendable {
    /// Nothing for the App: the press was taken, or is not the page's. The page swallows every plain key.
    case none
    /// Esc: leave the page.
    case leave
    /// Return on a session's row, or a double click on it: jump to it.
    case jump(String)
    /// `f` (the Worker Log's filter key) on the sessions list: open or close the Action filter menu. `DashboardStore.handle` acts on it.
    case toggleFilter
}

/// How the page looks at its cursor, from one place: the row under it, and the panel its group stands on. The cursor is a pure cursor
/// (`RowLook.cursor`): it shows while the sessions list has the keys and hides when they leave. The pointer is the standard hover
/// (`RowLook.hovered`, applied by `stateRow`) on the row under it only, and never moves the cursor.
public enum DashboardLook {
    /// The row's look: the lighter fill when it is the cursor and the list has the keys.
    public static func row(isCursor: Bool, areaFocused: Bool) -> RowLook {
        RowLook.cursor(highlighted: isCursor, areaFocused: areaFocused)
    }

    /// Whether a group takes the panel surface: the cursor is in it and shows.
    public static func groupIsLit(containsCursor: Bool, areaFocused: Bool) -> Bool {
        PlateBand.showsCursor(highlighted: containsCursor, areaFocused: areaFocused)
    }
}

/// The page's keyboard state: which area has the keys and where the sessions list's cursor is (one row among every master's and every
/// worker's, in page order). The keys are the shared list keys (`ListKeyResolver`); the detail pane has none yet and follows the
/// cursor. Hover moves nothing here.
///
/// Not thread-safe; callers use it on the main thread.
@Observable
public final class DashboardNavigator {
    public private(set) var area = DashboardArea.sessions
    /// The row the cursor is on, nil on a page with no rows.
    public private(set) var cursorID: String?
    /// Counts openings, so the list scrolls to the cursor when the page opens even if the cursor did not move.
    public private(set) var openCount = 0

    @ObservationIgnored private var rowIDs: [String] = []
    /// The column's panel that had the keys last, which ⇧⌘L returns to.
    @ObservationIgnored private var columnPanel = DashboardArea.column.first ?? .sessions
    @ObservationIgnored private var keys = ListKeyResolver()

    /// The sessions list's keys: the shared moves (j, k and the arrows, `gg`, `G`) and Return.
    static let sessionKeys: ListCapabilities = [.opensOnReturn]

    public init() {}

    /// Whether `area` takes the keys. A modal over the page (the Quest Log) takes them from both.
    public func hasKeys(_ area: DashboardArea, modalDrawn: Bool) -> Bool {
        self.area == area && !modalDrawn
    }

    /// The page opens: the sessions list has the keys, with the cursor on the attached session's row, else the first.
    public func open(attachedSessionID: String?) {
        keys.reset()
        area = .sessions
        openCount &+= 1
        cursorID = Self.landing(attachedSessionID: attachedSessionID, in: rowIDs)
    }

    /// The page was rebuilt: the cursor stays on its row while that row is listed, else it lands as on opening.
    public func update(rowIDs: [String], attachedSessionID: String?) {
        self.rowIDs = rowIDs
        guard cursorID.map(rowIDs.contains) != true else {
            return
        }
        cursorID = Self.landing(attachedSessionID: attachedSessionID, in: rowIDs)
    }

    /// The terminal view's chords: ⇧⌘H takes the keys to the sessions list, ⇧⌘L to the right column (the panel that had them last, the top one
    /// at first), and ⇧⌘K and ⇧⌘J to the column's top and bottom panel. At an edge they stay put.
    public func moveArea(_ direction: NavigationDirection) {
        switch direction {
        case .left: focus(.sessions)
        case .right: focus(columnPanel)
        case .up: focus(DashboardArea.column.first ?? .sessions)
        case .down: focus(DashboardArea.column.last ?? .sessions)
        }
    }

    public func focus(_ next: DashboardArea) {
        keys.reset()
        area = next
        if DashboardArea.column.contains(next) {
            columnPanel = next
        }
    }

    /// Moves the cursor onto a row, as a click on it does.
    public func select(_ id: String) {
        guard rowIDs.contains(id) else {
            return
        }
        cursorID = id
    }

    /// A click on a session's row. The first click selects at once (the cursor moves there, so the pane follows) and the sessions list
    /// takes the keys if it had not; a second click of a double click jumps. A click on a row the page does not list does nothing.
    public func click(_ id: String, count: Int) -> DashboardKeyAction {
        guard rowIDs.contains(id) else {
            return .none
        }
        if area != .sessions {
            focus(.sessions)
        }
        cursorID = id
        return count >= 2 ? .jump(id) : .none
    }

    /// Handles a plain key on the page. Esc leaves, from either area; the rest is the focused area's list keys.
    public func handle(_ press: Keymap.KeyPress) -> DashboardKeyAction {
        if Keymap.matches(press, .cancel) {
            keys.reset()
            return .leave
        }
        switch area {
        case .sessions:
            return handleSessions(press)
        case .detail:
            // The pane has no keys yet: the press is taken.
            keys.reset()
            return .none
        }
    }

    private func handleSessions(_ press: Keymap.KeyPress) -> DashboardKeyAction {
        if Keymap.matches(press, .toggleFilterMenu) {
            keys.reset()
            return .toggleFilter
        }
        switch keys.command(for: press, in: Self.sessionKeys) {
        case .move(let delta)?:
            move(by: delta)
        case .jumpToTop?:
            cursorID = rowIDs.first ?? cursorID
        case .jumpToBottom?:
            cursorID = rowIDs.last ?? cursorID
        case .open?:
            return cursorID.map(DashboardKeyAction.jump) ?? .none
        default:
            break
        }
        return .none
    }

    /// Wraps at both ends, as the tracker's and the Quest Log's moves do.
    private func move(by delta: Int) {
        guard !rowIDs.isEmpty else {
            return
        }
        let current = cursorID.flatMap(rowIDs.firstIndex(of:)) ?? 0
        let count = rowIDs.count
        cursorID = rowIDs[((current + delta) % count + count) % count]
    }

    private static func landing(attachedSessionID: String?, in rowIDs: [String]) -> String? {
        if let attachedSessionID, rowIDs.contains(attachedSessionID) {
            return attachedSessionID
        }
        return rowIDs.first
    }
}
