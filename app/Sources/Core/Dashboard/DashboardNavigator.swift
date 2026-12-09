import Foundation
import Observation

/// The page's keyboard areas, left to right: the sidebar (projects and Attention), the sessions list and, in the column at the right, the
/// panels stacked top to bottom (today the detail pane alone). The message field at the pane's foot is entered by `i` and left by Esc,
/// back to the area it came from, so it is not a stop of the chain and not one of the column's panels.
public enum DashboardArea: Equatable, Sendable {
    case sidebar
    case sessions
    case detail
    /// The message field has the keys: the text takes them, and only Return and Esc are the page's (`composeKey`).
    case compose

    /// The right column's panels, top first (today the detail pane alone).
    public static let column: [DashboardArea] = [.detail]
}

/// One stop of the sessions list as the navigator sees it: its id, whether it is a master's row, and the links of the pull requests the row
/// draws (a nil for one with no link), in the order it draws them. The cursor walks into those, and only those.
public struct DashboardNavRow: Equatable {
    public let id: String
    public let isMaster: Bool
    public let pullRequestURLs: [URL?]

    public init(id: String, isMaster: Bool, pullRequestURLs: [URL?] = []) {
        self.id = id
        self.isMaster = isMaster
        self.pullRequestURLs = pullRequestURLs
    }
}

/// A scroll the detail pane's keys ask for. `serial` makes two equal steps in a row two requests, so the view applies each.
public struct DashboardPaneScroll: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case lines(Int)
        case pages(Double)
        case top
        case bottom
    }

    public let step: Step
    public let serial: Int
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
    /// Return or `o` on a row's pull request: open it in the browser, as a click on it does.
    case openPullRequest(URL)
    /// `i` (`Keymap.Action.composeMessage`): the keys go to the message field. `DashboardStore.handle` acts on it.
    case focusCompose
    /// Return on a project's row in the sidebar: filter the list to that project, or clear the filter when it is the active one.
    /// `DashboardStore.handle` acts on it. A click does the same through `DashboardStore.clickSidebar`.
    case toggleProjectFilter(String)
}

/// How the page looks at its cursor, from one place: the row under it, and the panel its group stands on. The cursor is a pure cursor
/// (`RowLook.cursor`): it shows while the sessions list has the keys and hides when they leave. The group's panel is the selection
/// instead: it stays under the session the dock shows while the keys are in the dock (its pane, its pull requests, its message
/// field) and goes only when a modal takes the page's keys. The pointer is the standard hover
/// (`RowLook.hovered`, applied by `stateRow`) on the row under it only, and never moves the cursor.
public enum DashboardLook {
    /// A row of the sidebar, as a shell row of the tracker looks (`ShellRowStyle`): the active project filter is the lasting selection
    /// (`RowLook.selected`, the `item` fill and bold); the cursor, only while the sidebar has the keys, is a 1pt `controlBorder` outline with the
    /// row's own fill and text (`shellCursor`); on the active row it is both (`shellSelectedCursor`). An Attention row is never active.
    public static func sidebarRow(isActive: Bool, isCursor: Bool, areaFocused: Bool) -> RowLook {
        ShellRowStyle.look(viewed: isActive, cursor: PlateBand.showsCursor(highlighted: isCursor, areaFocused: areaFocused))
    }

    /// The row's look: the lighter fill when it is the cursor and the list has the keys.
    public static func row(isCursor: Bool, areaFocused: Bool) -> RowLook {
        RowLook.cursor(highlighted: isCursor, areaFocused: areaFocused)
    }

    /// Whether a group takes the panel surface: the session the dock shows is in it, whichever area of the page has the keys. A modal over
    /// the page takes the keys from every area, and the panel goes with them.
    public static func groupIsLit(containsCursor: Bool, modalDrawn: Bool) -> Bool {
        containsCursor && !modalDrawn
    }
}

/// The page's keyboard state: which area has the keys and where the cursor is. The cursor is one row among every master's and every
/// worker's, in page order, and from a row it may go sideways into that row's pull requests and from there to the detail pane. Hover moves
/// nothing here.
///
/// The keys, from the sessions list: j/k (and the arrows) move over every row, wrapping at the ends; `gg` and `G` go to the first and last
/// row; Return jumps to the row; `f` opens the Action filter. ⇧⌘J and ⇧⌘K (`moveMaster`) step over the masters' rows only. Sideways is a
/// chain walked with h and l: from a row with pull requests, l puts the cursor on its first drawn pull request (j/k move over those, with
/// no wrap and no leaving by them, `gg` and `G` go to the first and last, Return or `o` opens the one under the cursor); l again moves the
/// keys to the detail pane, and from a row with none l goes straight there. h walks back one step: the pane to the row's pull requests
/// (the one the cursor left), if it has any, else to the row; a pull request to its row. In the pane j/k, the page keys and `gg`/`G`
/// scroll it. Only h and l (and ⇧⌘H and ⇧⌘L, the direct jumps `moveArea`) move the keys between the list and the pane; j and k never do.
///
/// Not thread-safe; callers use it on the main thread.
@Observable
public final class DashboardNavigator {
    public private(set) var area = DashboardArea.sessions
    /// The row the cursor is on, nil on a page with no rows.
    public private(set) var cursorID: String? {
        didSet {
            if cursorID != oldValue {
                pullRequestIndex = nil
                onCursorChange?()
            }
        }
    }
    /// Which of the cursor row's drawn pull requests the cursor is on, while the keys are in that row's pull request section; nil while
    /// they are on the row.
    public private(set) var pullRequestIndex: Int?
    /// Counts openings, so the list scrolls to the cursor when the page opens even if the cursor did not move.
    public private(set) var openCount = 0
    /// The last scroll the pane's keys asked for.
    public private(set) var paneScroll: DashboardPaneScroll?
    /// The sidebar's stop the cursor is on, nil while it has no stops. It is kept while the keys are elsewhere, so h returns to it; it
    /// shows only while the sidebar has the keys.
    public private(set) var sidebarCursor: DashboardSidebarStop?

    /// Called whenever the cursor lands on another row, for the store, which reads what the new selection needs.
    @ObservationIgnored public var onCursorChange: (() -> Void)?

    @ObservationIgnored private var rows: [DashboardNavRow] = []
    @ObservationIgnored private var sidebarStops: [DashboardSidebarStop] = []
    /// The column's panel that had the keys last, which ⇧⌘L returns to.
    @ObservationIgnored private var columnPanel = DashboardArea.column.first ?? .sessions
    /// The area that had the keys when the message field took them, which Esc returns them to. The cursor stays where it was meanwhile.
    @ObservationIgnored private var composeReturn = DashboardArea.sessions
    /// The pull request the cursor was on when the keys went to the pane, which h returns to.
    @ObservationIgnored private var returnPullRequestIndex = 0
    @ObservationIgnored private var keys = ListKeyResolver()
    @ObservationIgnored private var scrollSerial = 0

    /// The sessions list's keys: the shared moves (j, k and the arrows, `gg`, `G`) and Return.
    static let sessionKeys: ListCapabilities = [.opensOnReturn]
    /// A row's pull requests: the shared moves, Return and `o` open the pull request.
    static let pullRequestKeys: ListCapabilities = [.opensOnReturn, .externalOpen]
    /// The detail pane scrolls under the shared moves and takes nothing else.
    static let paneKeys: ListCapabilities = []
    /// The sidebar's keys: the shared moves and Return, which opens a project or jumps to an Attention row's master.
    static let sidebarKeys: ListCapabilities = [.opensOnReturn]

    public init() {}

    private var rowIDs: [String] { rows.map(\.id) }
    private var cursorRow: DashboardNavRow? { cursorID.flatMap { id in rows.first { $0.id == id } } }

    /// Whether `area` takes the keys. A modal over the page (the Quest Log) takes them from both.
    public func hasKeys(_ area: DashboardArea, modalDrawn: Bool) -> Bool {
        self.area == area && !modalDrawn
    }

    /// Whether the row's own cursor shows: the cursor is on it and the keys are not in its pull request section.
    public func isRowCursor(_ id: String) -> Bool {
        id == cursorID && pullRequestIndex == nil
    }

    /// Whether the sidebar's cursor shows on `stop`: it is the cursor, and the sidebar has the keys (the caller passes `hasKeys`).
    public func isSidebarCursor(_ stop: DashboardSidebarStop) -> Bool {
        stop == sidebarCursor
    }

    /// The pull request the cursor is on within `id`'s row, nil for another row or while the keys are on the row.
    public func pullRequestCursor(in id: String) -> Int? {
        id == cursorID ? pullRequestIndex : nil
    }

    /// The page opens: the sessions list has the keys, with the cursor on the attached session's row, else the first.
    public func open(attachedSessionID: String?) {
        keys.reset()
        area = .sessions
        pullRequestIndex = nil
        returnPullRequestIndex = 0
        openCount &+= 1
        cursorID = Self.landing(attachedSessionID: attachedSessionID, in: rowIDs)
    }

    /// The page was rebuilt: the cursor stays on its row while that row is listed, else it lands as on opening. The pull request cursor
    /// stays in range of what the row draws now.
    public func update(rows: [DashboardNavRow], attachedSessionID: String?) {
        self.rows = rows
        guard cursorID.map(rowIDs.contains) == true else {
            cursorID = Self.landing(attachedSessionID: attachedSessionID, in: rowIDs)
            return
        }
        let count = cursorRow?.pullRequestURLs.count ?? 0
        if let index = pullRequestIndex {
            pullRequestIndex = count == 0 ? nil : min(index, count - 1)
        }
        returnPullRequestIndex = min(returnPullRequestIndex, max(0, count - 1))
    }

    /// The sidebar's stops changed: the cursor stays on its stop while that is listed, else it lands on the first. With no stops the keys
    /// are not left in the sidebar.
    public func update(sidebar stops: [DashboardSidebarStop]) {
        sidebarStops = stops
        if let cursor = sidebarCursor, stops.contains(cursor) {
            return
        }
        sidebarCursor = stops.first
        if stops.isEmpty, area == .sidebar {
            area = .sessions
        }
    }

    /// The terminal view's chords: ⇧⌘H and ⇧⌘L step the keys one area left or right (the sidebar, the sessions list, the right column's
    /// panel that had them last), from anywhere on the page, and stay at the ends. ⇧⌘K and ⇧⌘J are `moveMaster`'s. The sidebar is skipped
    /// while it has no stops.
    public func moveArea(_ direction: NavigationDirection) {
        let from = composeOrigin ?? area
        switch (direction, from) {
        case (.left, .sidebar): break
        case (.left, .sessions): focus(.sidebar)
        case (.left, _): focus(.sessions)
        case (.right, .sidebar): focus(.sessions)
        case (.right, _): focus(columnPanel)
        case (.up, _), (.down, _): break
        }
    }

    /// While the message field has the keys it stands in the right column, whatever area it came from.
    private var composeOrigin: DashboardArea? {
        area == .compose ? columnPanel : nil
    }

    public func focus(_ next: DashboardArea) {
        if next == .sidebar, sidebarStops.isEmpty {
            return
        }
        keys.reset()
        if next == .detail, area == .sessions {
            returnPullRequestIndex = pullRequestIndex ?? 0
        }
        if next == .sessions || next == .sidebar {
            pullRequestIndex = nil
        }
        area = next
        if DashboardArea.column.contains(next) {
            columnPanel = next
        }
    }

    /// ⇧⌘J and ⇧⌘K: the cursor goes to the next or the previous master's row, wrapping at the ends, whichever area has the keys and
    /// wherever the cursor is (a worker's row steps to the master before it). `.up` is the previous master and `.down` the next.
    public func moveMaster(_ direction: NavigationDirection) {
        keys.reset()
        guard direction == .up || direction == .down else {
            return
        }
        let masters = rows.indices.filter { rows[$0].isMaster }
        guard !masters.isEmpty else {
            return
        }
        let current = cursorID.flatMap(rowIDs.firstIndex(of:)) ?? -1
        let target: Int?
        if direction == .down {
            target = masters.first { $0 > current } ?? masters.first
        } else {
            target = masters.last { $0 < current } ?? masters.last
        }
        if let target {
            cursorID = rows[target].id
            pullRequestIndex = nil
        }
    }

    /// Moves the cursor onto a row, as a click on it does.
    public func select(_ id: String) {
        guard rowIDs.contains(id) else {
            return
        }
        cursorID = id
        pullRequestIndex = nil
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
        pullRequestIndex = nil
        return count >= 2 ? .jump(id) : .none
    }

    /// A click on a sidebar row. A project's filters the list to it (the sidebar keeps the cursor on it). An Attention row selects its
    /// master in the list and the pane, as a click on the list's row does, and a second click of a double click jumps. A master the list does
    /// not show is left alone.
    public func clickSidebar(_ stop: DashboardSidebarStop, count: Int) -> DashboardKeyAction {
        switch stop {
        case .project(let id):
            guard sidebarStops.contains(stop) else {
                return .none
            }
            sidebarCursor = stop
            if area != .sidebar {
                focus(.sidebar)
            }
            return count == 1 ? .toggleProjectFilter(id) : .none
        case .attention(let id):
            sidebarCursor = sidebarStops.contains(stop) ? stop : sidebarCursor
            return click(id, count: count)
        }
    }

    /// `i`, a click in the field: the message field takes the keys, if a session is selected for it to send to. The area it left is kept.
    @discardableResult
    public func enterCompose() -> Bool {
        guard cursorID != nil else {
            return false
        }
        if area != .compose {
            composeReturn = area
            keys.reset()
            area = .compose
        }
        return true
    }

    /// Esc in the field, or its losing the keyboard: the keys return to the area they came from, with the cursor and the pull request cursor
    /// where they were.
    public func leaveCompose() {
        guard area == .compose else {
            return
        }
        keys.reset()
        area = composeReturn
    }

    /// A press in the message field: Return (or ⌘Return) sends, Esc leaves it; the rest, Shift-Return included, is the text's.
    public func composeKey(_ press: Keymap.KeyPress) -> DashboardComposeKey {
        if Keymap.matches(press, .cancel) {
            leaveCompose()
            return .leave
        }
        return Keymap.matches(press, .submit) ? .send : .type
    }

    /// Handles a plain key on the page. Esc leaves, from either area; the rest is the focused area's keys.
    public func handle(_ press: Keymap.KeyPress) -> DashboardKeyAction {
        if area == .compose {
            // The field should hold the keys. A press that reaches the page means it lost them: the page takes them back first.
            leaveCompose()
        }
        if Keymap.matches(press, .cancel) {
            keys.reset()
            return .leave
        }
        switch area {
        case .sidebar:
            return handleSidebar(press)
        case .sessions:
            return pullRequestIndex == nil ? handleRows(press) : handlePullRequests(press, index: pullRequestIndex ?? 0)
        case .detail:
            return handlePane(press)
        case .compose:
            return .none
        }
    }

    // MARK: - The sidebar

    private func handleSidebar(_ press: Keymap.KeyPress) -> DashboardKeyAction {
        if Keymap.matches(press, .cycleRight) {
            // On the way to the list: an Attention row brings its master's row along, so the list and the pane show it.
            if case .attention(let id)? = sidebarCursor, rowIDs.contains(id) {
                cursorID = id
            }
            focus(.sessions)
            return .none
        }
        if Keymap.matches(press, .cycleLeft) {
            keys.reset()
            return .none
        }
        switch keys.command(for: press, in: Self.sidebarKeys) {
        case .move(let delta)?:
            moveSidebar(by: delta)
        case .jumpToTop?:
            sidebarCursor = sidebarStops.first ?? sidebarCursor
        case .jumpToBottom?:
            sidebarCursor = sidebarStops.last ?? sidebarCursor
        case .open?:
            switch sidebarCursor {
            case .project(let id)?: return .toggleProjectFilter(id)
            case .attention(let id)?: return rowIDs.contains(id) ? .jump(id) : .none
            case nil: break
            }
        default:
            break
        }
        return .none
    }

    /// Wraps at both ends, over the projects and then the Attention rows as one list.
    private func moveSidebar(by delta: Int) {
        guard !sidebarStops.isEmpty else {
            return
        }
        let current = sidebarCursor.flatMap(sidebarStops.firstIndex(of:)) ?? 0
        let count = sidebarStops.count
        sidebarCursor = sidebarStops[((current + delta) % count + count) % count]
    }

    // MARK: - The rows

    private func handleRows(_ press: Keymap.KeyPress) -> DashboardKeyAction {
        if Keymap.matches(press, .composeMessage) {
            return composeAction()
        }
        if Keymap.matches(press, .toggleFilterMenu) {
            keys.reset()
            return .toggleFilter
        }
        if Keymap.matches(press, .cycleRight) {
            keys.reset()
            if cursorRow?.pullRequestURLs.isEmpty == false {
                pullRequestIndex = 0
            } else {
                focus(.detail)
            }
            return .none
        }
        if Keymap.matches(press, .cycleLeft) {
            // The end of the chain, unless the sidebar has something to stand on.
            keys.reset()
            focus(.sidebar)
            return .none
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
        guard !rows.isEmpty else {
            return
        }
        let current = cursorID.flatMap(rowIDs.firstIndex(of:)) ?? 0
        let count = rows.count
        cursorID = rows[((current + delta) % count + count) % count].id
    }

    // MARK: - A row's pull requests

    private func handlePullRequests(_ press: Keymap.KeyPress, index: Int) -> DashboardKeyAction {
        if Keymap.matches(press, .composeMessage) {
            return composeAction()
        }
        if Keymap.matches(press, .cycleRight) {
            keys.reset()
            focus(.detail)
            return .none
        }
        if Keymap.matches(press, .cycleLeft) {
            keys.reset()
            pullRequestIndex = nil
            return .none
        }
        let urls = cursorRow?.pullRequestURLs ?? []
        guard !urls.isEmpty else {
            pullRequestIndex = nil
            return .none
        }
        switch keys.command(for: press, in: Self.pullRequestKeys) {
        case .move(let delta)?:
            // No wrap and no leaving by the ends: the cursor stays on the first or last pull request.
            pullRequestIndex = min(max(index + delta, 0), urls.count - 1)
        case .jumpToTop?:
            pullRequestIndex = 0
        case .jumpToBottom?:
            pullRequestIndex = urls.count - 1
        case .open?, .openExternal?:
            if urls.indices.contains(index), let url = urls[index] {
                return .openPullRequest(url)
            }
        default:
            break
        }
        return .none
    }

    // MARK: - The detail pane

    private func handlePane(_ press: Keymap.KeyPress) -> DashboardKeyAction {
        if Keymap.matches(press, .composeMessage) {
            return composeAction()
        }
        if Keymap.matches(press, .cycleLeft) {
            keys.reset()
            let count = cursorRow?.pullRequestURLs.count ?? 0
            area = .sessions
            pullRequestIndex = count == 0 ? nil : min(returnPullRequestIndex, count - 1)
            return .none
        }
        if Keymap.matches(press, .cycleRight) {
            keys.reset()
            return .none
        }
        switch keys.command(for: press, in: Self.paneKeys) {
        case .move(let delta)?: scroll(.lines(delta))
        case .page(let delta)?: scroll(.pages(Double(delta)))
        case .halfPage(let delta)?: scroll(.pages(Double(delta) / 2))
        case .jumpToTop?: scroll(.top)
        case .jumpToBottom?: scroll(.bottom)
        default: break
        }
        return .none
    }

    private func composeAction() -> DashboardKeyAction {
        enterCompose() ? .focusCompose : .none
    }

    private func scroll(_ step: DashboardPaneScroll.Step) {
        scrollSerial &+= 1
        paneScroll = DashboardPaneScroll(step: step, serial: scrollSerial)
    }

    private static func landing(attachedSessionID: String?, in rowIDs: [String]) -> String? {
        if let attachedSessionID, rowIDs.contains(attachedSessionID) {
            return attachedSessionID
        }
        return rowIDs.first
    }
}
