import Foundation
import Observation

/// The page's keyboard areas: the sessions list at the left and, in the column at the right, the panels stacked top to bottom (today
/// the Quest panel alone).
public enum DashboardArea: Equatable, Sendable {
    case sessions
    case quests

    /// The right column's panels, top first. ⇧⌘K takes the keys to the first and ⇧⌘J to the last, as they do in the dock.
    public static let column: [DashboardArea] = [.quests]
}

/// What a press on the page asks the App to do. Everything else a press changes (the cursor, the Quest panel's selection and tab) the
/// navigator has already done.
public enum DashboardKeyAction: Equatable, Sendable {
    /// Nothing for the App: the press was taken, or is not the page's. The page swallows every plain key.
    case none
    /// Esc: leave the page.
    case leave
    /// `/`: put the keys in the Quest panel's filter.
    case focusFilter
    /// Return on a session's row: jump to it, as a click does.
    case jump(String)
    /// Return or `o` on a quest: open the Quest Log on it, as a click does.
    case openQuest(String)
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
/// worker's, in page order). The keys are the shared list keys (`ListKeyResolver`); the Quest panel borrows the Quest Log's own list
/// (`QuestLogStore`), so its selection and project tab are that store's. Hover moves nothing here.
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

    /// Moves the cursor onto a row a click jumped to or the pointer was pressed on.
    public func select(_ id: String) {
        guard rowIDs.contains(id) else {
            return
        }
        cursorID = id
    }

    /// Handles a plain key on the page. Esc leaves and `/` goes to the Quest panel's filter, from either area; the rest is the focused
    /// area's list keys.
    public func handle(_ press: Keymap.KeyPress, quests: QuestLogStore) -> DashboardKeyAction {
        if Keymap.matches(press, .cancel) {
            keys.reset()
            return .leave
        }
        if Keymap.matches(press, .focusFilter) {
            focus(.quests)
            return .focusFilter
        }
        switch area {
        case .sessions:
            return handleSessions(press)
        case .quests:
            return handleQuests(press, store: quests)
        }
    }

    private func handleSessions(_ press: Keymap.KeyPress) -> DashboardKeyAction {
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

    private func handleQuests(_ press: Keymap.KeyPress, store: QuestLogStore) -> DashboardKeyAction {
        // The panel shows no files, so the Quest Log's file row (h and l) is not for it.
        if ModalKeys.cycleStep(press) != nil {
            keys.reset()
            return .none
        }
        // The Quest Log's own list has no open key (its modal opens nothing); the panel opens the quest as a click does.
        if Keymap.matches(press, .open) || Keymap.matches(press, .openExternal) {
            keys.reset()
            return store.selectedID.map(DashboardKeyAction.openQuest) ?? .none
        }
        guard let command = store.command(for: press) else {
            return .none
        }
        switch command {
        case .move, .jumpToTop, .jumpToBottom, .previousTab, .nextTab:
            _ = store.handle(command)
        case .focusFilter:
            return .focusFilter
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
