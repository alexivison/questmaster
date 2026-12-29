import Foundation
import Observation

/// The page's keyboard state: which area has the keys and where the cursor is. The cursor is one row among every master's and every
/// worker's, in page order. Hover moves nothing here.
///
/// The sessions list is a two-level tree, masters and under each its workers. On a master, j/k (and the arrows) step over the masters only,
/// stopping at the ends, and `gg` and `G` go to the first and last master; l goes into the group's first worker (a master with none goes on
/// to the pane). On a worker, j/k step over its group's workers: past the last, j goes to the next master, and before the first, k goes to
/// the group's own master; h goes back to the master. Return jumps to the row; `f` opens the Action filter. ⇧⌘J and ⇧⌘K (`moveMaster`)
/// step over the masters from anywhere. Between the areas the keys move only with ⇧⌘H and ⇧⌘L (`moveArea`), as in the terminal view
/// (decided 2026-12-10); h and l (and the arrows) never cross an area. In the list they are the tree's own moves, and where they would have
/// crossed (l on a worker or a master with no workers, h on a master) they do nothing; in the sidebar and the pane they do nothing. In the
/// pane j/k and `gg`/`G` move the cursor over the pane's items (`DashboardPaneStops`, wrapping at the ends), Return acts on one, and the page keys scroll.
///
/// Not thread-safe; callers use it on the main thread.
@Observable
public final class DashboardNavigator {
    public private(set) var area = DashboardArea.sessions {
        didSet {
            if area != .compose {
                fieldWaits = false
            }
            onBoxChange?()
        }
    }
    /// The prompt the shown session waits on that the message field can answer, nil when it has none. The store sets it.
    public private(set) var boxPromptID: String? {
        didSet { onBoxChange?() }
    }
    /// Whether the prompt has the keys. It stands in the message field's place, so it has whatever keys that place has.
    public var promptHasKeys: Bool { area == .compose && boxPromptID != nil }
    /// The row the cursor is on, nil on a page with no rows.
    public private(set) var cursorID: String? {
        didSet {
            if !movesFromRebuild {
                // A click or a move of the user's, the cursor changed by it or not: it no longer waits for a row that was not there yet.
                pendingSelection = nil
            }
            if cursorID != oldValue {
                announceAnchor(from: oldValue)
            }
        }
    }
    /// The row whose session the pane shows (its plate, Log, pull requests, Artifacts and message field), nil on a page with no rows. The keys move
    /// the cursor alone; this follows it only on a deliberate pick: a click, Space, `i`, `a` or `p` on the list, the page opening, an Attention row, a new session. A row that
    /// leaves the list hands it to the cursor's row.
    public private(set) var shownID: String? {
        didSet {
            if shownID != oldValue {
                onShownChange?()
                onBoxChange?()
            }
        }
    }
    /// Counts openings, so the list scrolls to the cursor when the page opens even if the cursor did not move.
    public private(set) var openCount = 0
    /// The last scroll the pane's keys asked for.
    public private(set) var paneScroll: DashboardPaneScroll?
    /// The last stop the pane's cursor moved onto, which the pane scrolls into view.
    public private(set) var paneReveal: DashboardPaneReveal?
    /// The last scroll the Log's keys asked for (Ctrl-F/B and Ctrl-D/U, whatever the pane's cursor is on).
    public private(set) var logScroll: DashboardPaneScroll?
    /// The last scroll the Log's keys asked for while the prompt box had the keys: they scroll the prompt's content then.
    public private(set) var promptScroll: DashboardPaneScroll?
    /// The last scroll the Artifacts viewer's keys asked for.
    public private(set) var viewerScroll: DashboardPaneScroll?
    /// The pane's cursor: the stop of the detail pane j and k are on (`DashboardPaneStops`), nil while the pane lists none. It shows only while the pane has
    /// the keys and goes to the first stop when the pane shows another session.
    public private(set) var paneCursor: DashboardPaneStop?
    /// The right column: open or closed, and which panel shows. Kept across page opens, as the dock keeps its panels.
    public private(set) var column = DashboardColumn() {
        didSet { onBoxChange?() }
    }
    /// Whether the page's terminal column is open. Kept across page opens, as the right column is.
    public private(set) var terminalOpen = false
    /// Whether the open terminal can take the keyboard, as its controller last reported it: attached, with its view on screen.
    public private(set) var terminalReady = false
    /// The terminal has the keys but cannot take the keyboard yet, so the page's view still has it: a press that reaches the page was
    /// typed for the terminal and does nothing.
    public var awaitsTerminal: Bool { area == .terminal && !terminalReady }
    /// Whether the page has room for the right column beside the terminal (`DashboardPagePlan.columnFitsBesideTerminal`), as the page last reported it.
    public private(set) var columnFits = true
    /// The row of the Artifacts panel's list the cursor is on, nil while the list is empty.
    public private(set) var artifactCursor: String?
    /// Counts the viewer's reloads (`r`, the title bar's refresh): the viewer loads the artifact again when it changes.
    public private(set) var viewerReloadNonce = 0
    /// The sidebar's stop the cursor is on, nil while it has no stops. It is kept while the keys are elsewhere, so h returns to it; it
    /// shows only while the sidebar has the keys.
    public private(set) var sidebarCursor: DashboardSidebarStop?

    /// Called whenever the pane's session changes, for the store, which reads what the new session needs.
    @ObservationIgnored public var onShownChange: (() -> Void)?
    /// Called when anything that decides what the field's place shows may have changed, for the store.
    @ObservationIgnored var onBoxChange: (() -> Void)?
    /// Called with what the list does with its scroll when the cursor moves into another group (`DashboardScrollAnchor`): bring that group into view.
    @ObservationIgnored public var onScrollAnchor: ((DashboardScrollIntent) -> Void)?

    @ObservationIgnored private var rows: [DashboardNavRow] = []
    /// A row the cursor is to move to once the page lists it (a session just started: its row waits for the next snapshot).
    @ObservationIgnored private var pendingSelection: DashboardPendingSelection?
    /// True while the page's own rebuild moves the cursor (landing, a pending selection arriving), as opposed to the user.
    @ObservationIgnored private var movesFromRebuild = false
    @ObservationIgnored private var sidebarStops: [DashboardSidebarStop] = []
    @ObservationIgnored private var artifactIDs: [String] = []
    /// The pane's stops, in order, and the session they belong to: a pane for another session puts the cursor on its first.
    @ObservationIgnored private var paneStops = DashboardPaneStops.none
    @ObservationIgnored private var paneStopsSession: String?
    /// Whether a key moved the pane's cursor since the pane last showed another session: until then it stays on the first stop as the pane fills in
    /// (the pull requests arrive after the pane is first built).
    @ObservationIgnored private var paneCursorMoved = false
    /// The column's panel that had the keys last, which ⇧⌘L returns to.
    @ObservationIgnored private var columnPanel = DashboardArea.column.first ?? .sessions
    /// The area that had the keys when the message field took them: they return to it when the field loses the keyboard. The cursor stays where it was meanwhile.
    @ObservationIgnored private var composeReturn = DashboardArea.sessions
    /// The message field had the keys when a prompt took its place, so it gets them back when the prompt goes.
    @ObservationIgnored private var fieldWaits = false
    /// True while the right column is closed only because the terminal took its room: it reopens when the terminal closes or the page widens.
    @ObservationIgnored private var columnYielded = false
    @ObservationIgnored private var keys = ListKeyResolver()
    @ObservationIgnored private var scrollSerial = 0

    /// The sessions list's keys: the shared moves (j, k and the arrows, `gg`, `G`), Return, and the tracker's session keys (`e`, `E`, `d`, `y`),
    /// which act on the row the cursor is on. Not ⌃j and ⌃k: the page's own chords move the cursor.
    static let sessionKeys: ListCapabilities = [.opensOnReturn, .mark, .edit, .editRepo, .delete, .copyID]
    /// The detail pane's cursor takes the shared moves (j, k, `gg`, `G`) and Return; the page keys scroll the pane or the Log. `o`, `y` and `Y` act on a pull
    /// request stop as the Watcher's do and on an artifact stop as the Artifacts panel's list's do (`Y` is `copyURL` here for both; an artifact reads it as its path).
    /// `d` acts on a pull request stop only, as the Watcher's does.
    static let paneKeys: ListCapabilities = [.opensOnReturn, .externalOpen, .openDiff, .copyID, .copyURL]
    /// The Artifacts panel's list: the shared moves, Return, and the dock's `o`, `y`, `Y` and `r` for the row.
    static let artifactListKeys: ListCapabilities = [.opensOnReturn, .externalOpen, .copyID, .copyPath, .refresh]
    /// The viewer scrolls under the shared moves and takes the same four.
    static let artifactViewerKeys: ListCapabilities = [.externalOpen, .copyID, .copyPath, .refresh]
    /// The sidebar's keys: the shared moves and Return, which opens a project or jumps to an Attention row's master.
    /// Space (`.mark`) toggles a Status row.
    static let sidebarKeys: ListCapabilities = [.opensOnReturn, .mark]

    public init() {}

    private var rowIDs: [String] { rows.map(\.id) }

    /// The cursor moved off `old`: say what the list does with its scroll (`DashboardScrollAnchor.intent`).
    private func announceAnchor(from old: String?) {
        guard let intent = DashboardScrollAnchor.intent(from: rows.first { $0.id == old }, to: rows.first { $0.id == cursorID }, rows: rows) else {
            return
        }
        onScrollAnchor?(intent)
    }

    /// The intent that shows the cursor's whole group, for a page that opens with the cursor where it was, or a list that changed shape.
    public func revealIntent() -> DashboardScrollIntent? {
        rows.first { $0.id == cursorID }.flatMap { DashboardScrollAnchor.revealIntent(for: $0, in: rows) }
    }

    /// Brings the cursor's group into view even though the cursor did not move (the filter changed what the list holds).
    public func revealCursorGroup() {
        if let intent = revealIntent() {
            onScrollAnchor?(intent)
        }
    }

    /// Whether `area` takes the keys. A modal over the page (the Quest Log) takes them from both.
    public func hasKeys(_ area: DashboardArea, modalDrawn: Bool) -> Bool {
        self.area == area && !modalDrawn
    }

    /// Whether the row's own cursor shows: the cursor is on it.
    public func isRowCursor(_ id: String) -> Bool {
        id == cursorID
    }

    /// Whether the pane shows this row's session.
    public func isRowShown(_ id: String) -> Bool {
        id == shownID
    }

    /// The page opens: the sessions list has the keys, with the cursor on the attached session's row, else the first.
    public func open(attachedSessionID: String?) {
        keys.reset()
        area = .sessions
        openCount &+= 1
        land(on: Self.landing(attachedSessionID: attachedSessionID, in: rowIDs))
    }

    /// The cursor and the pane's session move to `id` together: a pick, as a click, the page opening or a new session is.
    private func land(on id: String?) {
        cursorID = id
        shownID = id
    }

    /// The page was rebuilt: the cursor stays on its row while that row is listed. A row that left (deleted) hands the cursor to its neighbour
    /// (`DashboardCursorRecovery`) when `neighbourOnLoss`; else, or with none to hand it to, it lands as on opening. A pending selection
    /// (`select(whenListed:now:)`) moves the cursor to its row once the row is listed, and is dropped when it has waited out its lifetime.
    public func update(rows: [DashboardNavRow], attachedSessionID: String?, neighbourOnLoss: Bool = false, now: Date = Date()) {
        movesFromRebuild = true
        defer { movesFromRebuild = false }
        let before = self.rows
        self.rows = rows
        if let lost = cursorID, !rowIDs.contains(lost) {
            let neighbour = neighbourOnLoss ? DashboardCursorRecovery.neighbour(of: lost, before: before, listed: Set(rowIDs)) : nil
            cursorID = neighbour ?? Self.landing(attachedSessionID: attachedSessionID, in: rowIDs)
        } else if cursorID == nil {
            cursorID = Self.landing(attachedSessionID: attachedSessionID, in: rowIDs)
        }
        if !(shownID.map(rowIDs.contains) ?? false) {
            // The pane's session left the list (deleted, filtered out): the pane shows the cursor's row, where recovery placed it.
            shownID = cursorID
        }
        applyPendingSelection(now: now)
    }

    /// Moves the cursor to `id` as soon as the page lists it: at once when it already does, else on the first rebuild that has it. A session
    /// started from the page waits for its row this way. The wait ends when the user moves the cursor, another call replaces it, or
    /// `DashboardPendingSelection.lifetime` passes, so a row that never lands (filtered out, never created) leaves nothing behind.
    public func select(whenListed id: String, now: Date = Date()) {
        pendingSelection = DashboardPendingSelection(id: id, requestedAt: now)
        movesFromRebuild = true
        defer { movesFromRebuild = false }
        applyPendingSelection(now: now)
    }

    private func applyPendingSelection(now: Date) {
        guard let pending = pendingSelection else {
            return
        }
        if pending.isExpired(at: now) {
            pendingSelection = nil
        } else if area != .compose, rowIDs.contains(pending.id) {
            // Not under the field's keys: the shown session does not change by itself.
            pendingSelection = nil
            land(on: pending.id)
        }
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

    /// The terminal view's chords: ⇧⌘H and ⇧⌘L step the keys one area left or right (the sidebar, the sessions list, the terminal column while it
    /// is open, the right column's panel while that is), from anywhere on the page, and stay at the ends. They are the only way between areas, the
    /// detail pane's `i`, `a`, `p` and Esc and the terminal's click and ⇧⌘S aside. ⇧⌘K and ⇧⌘J are
    /// `moveMaster`'s. The sidebar is skipped while it has no stops. From an Attention row, going right selects that row's master first, so the
    /// list and the pane show it. Keys that come back to the list bring the cursor's group into view, so a cursor scrolled away meanwhile shows
    /// where they landed.
    public func moveArea(_ direction: NavigationDirection) {
        let from = composeOrigin ?? area
        defer {
            if from != .sessions, area == .sessions {
                revealCursorGroup()
            }
        }
        switch (direction, from) {
        case (.left, .sidebar): break
        case (.left, .sessions): focus(.sidebar)
        case (.left, .terminal): focus(.sessions)
        case (.left, _):
            if terminalOpen {
                focusTerminal()
            } else {
                focus(.sessions)
            }
        case (.right, .sidebar):
            if case .attention(let id)? = sidebarCursor, rowIDs.contains(id) {
                land(on: id)
            }
            focus(.sessions)
        case (.right, .sessions) where terminalOpen: focusTerminal()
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
        if next == .terminal, !terminalOpen {
            return
        }
        if DashboardArea.column.contains(next), !column.isOpen {
            return
        }
        keys.reset()
        area = next
        if DashboardArea.column.contains(next) {
            columnPanel = next
        }
    }

    /// ⇧⌘J and ⇧⌘K: the cursor goes to the next or the previous master's row, stopping at the ends, whichever area has the keys and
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
            target = masters.first { $0 > current }
        } else {
            target = masters.last { $0 < current }
        }
        // Assigned at the ends too: a move ends the wait for a started session.
        cursorID = target.map { rows[$0].id } ?? cursorID
    }

    /// Moves the cursor onto a row and shows it in the pane, as a click on it does.
    public func select(_ id: String) {
        guard rowIDs.contains(id) else {
            return
        }
        land(on: id)
    }

    /// Space on the list: the pane shows the cursor's session.
    private func showCursor() {
        shownID = cursorID
    }

    /// `i`, `a` and `p` on the list act on the cursor's session, so the detail pane shows it first. Without the pane on screen they do nothing,
    /// and the shown session stays.
    private func showCursorInDetail() {
        if column.showsDetail {
            showCursor()
        }
    }

    /// A click on a session's row. The first click selects at once (the cursor and the pane move there together) and the sessions list
    /// takes the keys if it had not; a second click of a double click jumps. A click on a row the page does not list does nothing.
    public func click(_ id: String, count: Int) -> DashboardKeyAction {
        guard rowIDs.contains(id) else {
            return .none
        }
        if area != .sessions {
            focus(.sessions)
        }
        land(on: id)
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
        case .status(let bucket):
            guard sidebarStops.contains(stop) else {
                return .none
            }
            sidebarCursor = stop
            if area != .sidebar {
                focus(.sidebar)
            }
            return count == 1 ? .toggleStatusFilter(bucket) : .none
        case .attention(let id):
            sidebarCursor = sidebarStops.contains(stop) ? stop : sidebarCursor
            return click(id, count: count)
        case .quest(let id):
            guard sidebarStops.contains(stop) else {
                return .none
            }
            sidebarCursor = stop
            if area != .sidebar {
                focus(.sidebar)
            }
            return .editQuest(id)
        }
    }

    /// A click in the field or the box, or `composeAction`: the field's place takes the keys, if a session is selected for it to send to. The
    /// area it left is kept.
    @discardableResult
    public func enterCompose() -> Bool {
        guard shownID != nil, column.showsDetail else {
            return false
        }
        if area != .compose {
            // The terminal gave up the keyboard to the field, so leaving must not name it as the keys' owner again.
            composeReturn = area == .terminal ? .sessions : area
            if area == .detail {
                // Leaving returns the keys to the pane, with its cursor on the field they were in.
                paneCursor = .compose
                paneCursorMoved = true
            }
            keys.reset()
            area = .compose
        }
        return true
    }

    /// The box's prompt went while its text was typed: the message field takes its place and its keys.
    func returnKeysToField() {
        fieldWaits = area == .compose
        setBoxPrompt(nil)
    }

    /// The shown session's prompt changed. One that arrives over the message field takes its keys, and gives them back when it goes. Keys that
    /// were on a prompt that is replaced, or gone with no field waiting, leave the field's place, so a number typed for it never answers another.
    public func setBoxPrompt(_ id: String?) {
        guard id != boxPromptID else {
            return
        }
        let hadPrompt = boxPromptID != nil
        boxPromptID = id
        guard area == .compose else {
            return
        }
        if !hadPrompt {
            fieldWaits = true
        } else if id == nil, fieldWaits {
            fieldWaits = false
        } else {
            leaveCompose()
        }
    }

    /// Esc in the prompt's box, or the field losing the keyboard: the keys return to the area they came from, with the cursor where it was.
    public func leaveCompose() {
        guard area == .compose else {
            return
        }
        keys.reset()
        area = composeReturn
    }

    /// A press in the message field: Return (or ⌘Return) sends, Esc pauses the session and ⇧Esc a master and its workers, as Esc in a terminal
    /// does; the rest, Shift-Return included, is the text's. No plain key leaves the field: ⇧⌘H does (`moveArea`).
    public func composeKey(_ press: Keymap.KeyPress) -> DashboardComposeKey {
        if Keymap.matches(press, .pauseFromField) {
            return .pause(includeWorkers: false)
        }
        if Keymap.matches(press, .pauseGroupFromField) {
            return .pause(includeWorkers: true)
        }
        return Keymap.matches(press, .submit) ? .send : .type
    }

    /// Handles a plain key on the page. Esc steps back within it and never leaves it; the rest is the focused area's keys.
    public func handle(_ press: Keymap.KeyPress) -> DashboardKeyAction {
        if awaitsTerminal {
            // Read as the list's, `d` and Return typed for a terminal that is still starting would delete a session.
            return .none
        }
        if area == .terminal {
            // A plain key reached the page, so the page has the keys.
            pageTookKeys()
        }
        if area == .compose {
            // The field should hold the keys. A press that reaches the page means it lost them: the page takes them back first.
            leaveCompose()
        }
        if Keymap.matches(press, .cancel) {
            keys.reset()
            // In the Artifacts panel Esc steps back (the viewer to the list, the list to the detail pane); from the detail pane it
            // returns the keys to the sessions list (decided 2026-12-16). On the list or the sidebar it is `cancel`, which stays on the page.
            if area == .detail {
                if !column.stepBack() {
                    leaveColumn()
                }
                return .none
            }
            return .cancel
        }
        switch area {
        case .sidebar:
            return handleSidebar(press)
        case .sessions:
            return handleRows(press)
        case .detail:
            return handlePane(press)
        case .terminal, .compose:
            return .none
        }
    }

    // MARK: - The sidebar

    private func handleSidebar(_ press: Keymap.KeyPress) -> DashboardKeyAction {
        if Keymap.matches(press, .cycleRight) || Keymap.matches(press, .cycleLeft) {
            // Sideways is ⇧⌘H and ⇧⌘L only (`moveArea`).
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
            case .attention(let id)?: return rowIDs.contains(id) ? .jump(id) : .none
            case .quest(let id)?: return .editQuest(id)
            case .project?, .status?, nil: break
            }
        case .toggleMark?:
            switch sidebarCursor {
            case .project(let id)?: return .toggleProjectFilter(id)
            case .status(let bucket)?: return .toggleStatusFilter(bucket)
            case .attention?, .quest?, nil: break
            }
        default:
            break
        }
        return .none
    }

    /// Wraps at both ends, over the projects, the statuses, the Attention rows and then the Unrated Quests rows as one list.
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
            showCursorInDetail()
            return composeAction()
        }
        if Keymap.matches(press, .focusArtifacts) {
            showCursorInDetail()
            focusPaneSection(artifacts: true)
            return .none
        }
        if Keymap.matches(press, .focusPullRequests) {
            showCursorInDetail()
            focusPaneSection(artifacts: false)
            return .none
        }
        if Keymap.matches(press, .toggleFilterMenu) {
            keys.reset()
            return .toggleFilter
        }
        if Keymap.matches(press, .toggleCard) {
            keys.reset()
            return cursorIndex.map { .toggleCardForm(rows[$0].groupID) } ?? .none
        }
        let pausesGroup = Keymap.matches(press, .pauseGroup)
        if pausesGroup || Keymap.matches(press, .pauseSession) {
            keys.reset()
            // `S` is a master's: on a worker it does nothing.
            guard let index = cursorIndex, !pausesGroup || rows[index].isMaster else {
                return .none
            }
            return .pause(rows[index].id, includeWorkers: pausesGroup)
        }
        if Keymap.matches(press, .cycleRight) {
            keys.reset()
            cursorID = firstWorker(ofMasterAt: cursorIndex)?.id ?? cursorID
            return .none
        }
        if Keymap.matches(press, .cycleLeft) {
            keys.reset()
            cursorID = masterRow(ofWorkerAt: cursorIndex)?.id ?? cursorID
            return .none
        }
        switch keys.command(for: press, in: Self.sessionKeys) {
        case .move(let delta)?:
            move(by: delta)
        case .jumpToTop?:
            cursorID = rows.first { $0.isMaster }?.id ?? rowIDs.first ?? cursorID
        case .jumpToBottom?:
            cursorID = rows.last { $0.isMaster }?.id ?? rowIDs.last ?? cursorID
        case .open?:
            return cursorID.map(DashboardKeyAction.jump) ?? .none
        case .toggleMark?:
            showCursor()
        case .page(let delta)?:
            // The pane's Log scrolls from the list too (decided 2026-12-16).
            scrollPane(.pages(Double(delta)))
        case .halfPage(let delta)?:
            scrollPane(.pages(Double(delta) / 2))
        case let command?:
            if let action = WorkerLogSessionAction(command), let id = cursorID {
                return .sessionAction(action, id)
            }
        case nil:
            break
        }
        return .none
    }

    private var cursorIndex: Int? {
        cursorID.flatMap(rowIDs.firstIndex(of:))
    }

    /// The group's first worker, when the row at `index` is a master with workers.
    private func firstWorker(ofMasterAt index: Int?) -> DashboardNavRow? {
        guard let index, rows[index].isMaster, index + 1 < rows.count else {
            return nil
        }
        let next = rows[index + 1]
        return !next.isMaster && next.groupID == rows[index].groupID ? next : nil
    }

    /// The group's own master, when the row at `index` is a worker whose master is listed.
    private func masterRow(ofWorkerAt index: Int?) -> DashboardNavRow? {
        guard let index, !rows[index].isMaster else {
            return nil
        }
        return rows.first { $0.isMaster && $0.groupID == rows[index].groupID }
    }

    /// j and k. On a master they step over the masters, stopping at the ends (`moveMaster`). On a worker they step within its group: past
    /// the last worker j goes to the next master, and before the first k goes to its own master (the row above it).
    private func move(by delta: Int) {
        guard let index = cursorIndex, !rows[index].isMaster else {
            moveMaster(delta < 0 ? .up : .down)
            return
        }
        let neighbour = index + delta
        if rows.indices.contains(neighbour), rows[neighbour].groupID == rows[index].groupID, delta < 0 || !rows[neighbour].isMaster {
            cursorID = rows[neighbour].id
        } else {
            moveMaster(delta < 0 ? .up : .down)
        }
    }

    // MARK: - The detail pane

    private func handlePane(_ press: Keymap.KeyPress) -> DashboardKeyAction {
        if column.showsArtifacts {
            return handleArtifacts(press)
        }
        if Keymap.matches(press, .composeMessage) {
            return composeAction()
        }
        if Keymap.matches(press, .focusArtifacts) {
            focusPaneSection(artifacts: true)
            return .none
        }
        if Keymap.matches(press, .focusPullRequests) {
            focusPaneSection(artifacts: false)
            return .none
        }
        if Keymap.matches(press, .cycleLeft) || Keymap.matches(press, .cycleRight) {
            // Back to the row is ⇧⌘H (`moveArea`) or Esc.
            keys.reset()
            return .none
        }
        switch keys.command(for: press, in: Self.paneKeys) {
        case .move(let delta)?: movePaneCursor(by: delta)
        case .jumpToTop?: setPaneCursor(paneStops.stops.first)
        case .jumpToBottom?: setPaneCursor(paneStops.stops.last)
        case .page(let delta)?: scrollPane(.pages(Double(delta)))
        case .halfPage(let delta)?: scrollPane(.pages(Double(delta) / 2))
        case .open?: return openPaneStop()
        case .openExternal?: return paneStopAction(.open)
        case .openDiff?: return paneStopAction(.diff)
        case .copyID?: return paneStopAction(.copyID)
        case .copyURL?: return paneStopAction(.copyLocation)
        default: break
        }
        return .none
    }

    private enum PaneStopKey {
        case open, copyID
        /// `d`: a pull request's diff.
        case diff
        /// `Y`: a pull request's URL, an artifact's path.
        case copyLocation
    }

    /// `o`, `y`, `Y` and `d` on the cursor's stop. A pull request: its page, its ID, its URL, its diff (the Watcher's keys; a pull request with no page
    /// offers neither the page, the URL nor the diff). An artifact row: the Artifacts panel's list's keys, external app, ID, path (it has no diff).
    /// The `+N` and the message field take none.
    private func paneStopAction(_ key: PaneStopKey) -> DashboardKeyAction {
        switch paneCursor {
        case .pullRequest(let pullKey)?:
            let url = paneStops.urls[pullKey]
            switch key {
            case .open: return url.map { .openPullRequest($0) } ?? .none
            case .copyID: return .copyPullRequest(pullKey)
            case .copyLocation: return url.map { .copyPullRequest($0.absoluteString) } ?? .none
            case .diff: return url.map { .openPullRequestDiff(key: pullKey, url: $0) } ?? .none
            }
        case .artifact(let id)?:
            switch key {
            case .open: return .artifactAction(.openExternal, id)
            case .copyID: return .artifactAction(.copyID, id)
            case .copyLocation: return .artifactAction(.copyPath, id)
            case .diff: return .none
            }
        case .moreArtifacts?, .compose?, nil:
            return .none
        }
    }

    // MARK: - The pane's cursor

    /// The pane was built for `sessionID` (`nil` for none) with these stops. The cursor goes to the first stop for a session the pane did not show
    /// before; for the same one it stays on its stop while that is listed, else it keeps its place in the walk (the nearest stop at or before it).
    public func update(paneStops next: DashboardPaneStops, for sessionID: String?) {
        let previous = paneStops
        paneStops = next
        defer { paneStopsSession = sessionID }
        guard sessionID == paneStopsSession, paneCursorMoved, let current = paneCursor else {
            if sessionID != paneStopsSession {
                paneCursorMoved = false
            }
            paneCursor = next.stops.first
            return
        }
        if next.stops.contains(current) {
            return
        }
        let index = previous.stops.firstIndex(of: current) ?? 0
        paneCursor = next.stops.isEmpty ? nil : next.stops[min(index, next.stops.count - 1)]
    }

    /// j and k: the next or previous stop, wrapping at the ends.
    private func movePaneCursor(by delta: Int) {
        let stops = paneStops.stops
        guard !stops.isEmpty else {
            return
        }
        let current = paneCursor.flatMap(stops.firstIndex(of:)) ?? 0
        setPaneCursor(stops[((current + delta) % stops.count + stops.count) % stops.count])
    }

    /// Puts the cursor on `stop` and asks the pane to bring it into view: the first stop shows the top, so its section header does too.
    private func setPaneCursor(_ stop: DashboardPaneStop?) {
        guard let stop else {
            return
        }
        paneCursor = stop
        paneCursorMoved = true
        if stop == paneStops.stops.first {
            scroll(.top)
        } else if stop != .compose {
            // The message field stands under the scroll area and is always in view.
            scrollSerial &+= 1
            paneReveal = DashboardPaneReveal(stop: stop, serial: scrollSerial)
        }
    }

    /// `a` and `p`, from the list (which shows the cursor's session first) or the pane: the keys go to the detail pane, with its cursor on the first stop of
    /// the Artifacts section (its `+N` when it has one, else its first row) or of the Pull Requests section. Nothing happens when the section has no
    /// stops, when the column does not show the pane, or when the pane is not yet built for the shown session.
    private func focusPaneSection(artifacts: Bool) {
        guard let shownID, column.showsDetail, paneStopsSession == shownID else {
            return
        }
        let stop = paneStops.stops.first { stop in
            switch stop {
            case .pullRequest: return !artifacts
            case .moreArtifacts, .artifact: return artifacts
            case .compose: return false
            }
        }
        guard let stop else {
            return
        }
        focus(.detail)
        setPaneCursor(stop)
    }

    /// The page keys (Ctrl-F/B and Ctrl-D/U) while the prompt box has the keys. True when the press was one.
    func scrollPrompt(_ press: Keymap.KeyPress) -> Bool {
        let steps: [(Keymap.Action, Double)] = [(.pageDown, 1), (.pageUp, -1), (.halfPageDown, 0.5), (.halfPageUp, -0.5)]
        guard let pages = steps.first(where: { Keymap.matches(press, $0.0) })?.1 else {
            return false
        }
        scrollSerial &+= 1
        promptScroll = DashboardPaneScroll(step: .pages(pages), serial: scrollSerial)
        return true
    }

    /// Ctrl-F/B and Ctrl-D/U: the Log's own scroll view, whichever stop the cursor is on (the Log is no stop).
    private func scrollPane(_ step: DashboardPaneScroll.Step) {
        scrollSerial &+= 1
        logScroll = DashboardPaneScroll(step: step, serial: scrollSerial)
    }

    /// Return on the cursor's stop: a pull request opens in the browser, an artifact in the Artifacts panel's viewer, the `+N` the panel's list, the
    /// message field takes the keys. The Log does nothing.
    private func openPaneStop() -> DashboardKeyAction {
        switch paneCursor {
        case .pullRequest(let key)?:
            return paneStops.urls[key].map { .openPullRequest($0) } ?? .none
        case .artifact(let id)?:
            openArtifact(id)
        case .moreArtifacts?:
            if let shownID {
                showArtifacts(of: shownID)
            }
        case .compose?:
            return composeAction()
        case nil:
            break
        }
        return .none
    }

    // MARK: - The terminal column

    /// Opens the terminal column. The keys stay where they are until `focusTerminal`.
    public func openTerminal() {
        guard !terminalOpen else {
            return
        }
        terminalOpen = true
        yieldColumnIfNeeded()
    }

    /// Closes the terminal column, and reopens a right column that had given it its room.
    public func closeTerminal() {
        guard terminalOpen else {
            return
        }
        shutTerminal()
        reopenYieldedColumn()
    }

    /// The controller's report, whenever it may have changed. A closed terminal is never ready, and the next one starts as not.
    public func setTerminalReady(_ ready: Bool) {
        terminalReady = ready && terminalOpen
    }

    public func focusTerminal() {
        guard terminalOpen else {
            return
        }
        leaveCompose()
        focus(.terminal)
    }

    /// The page took the keyboard while the terminal had it (a click on the page, a plain key).
    public func pageTookKeys() {
        guard area == .terminal else {
            return
        }
        keys.reset()
        area = .sessions
    }

    /// The page's width now does or does not hold the right column beside the terminal.
    public func setColumnFits(_ fits: Bool) {
        columnFits = fits
        if !fits {
            yieldColumnIfNeeded()
        } else if terminalOpen {
            reopenYieldedColumn()
        }
    }

    private func shutTerminal() {
        terminalOpen = false
        terminalReady = false
        if area == .terminal {
            keys.reset()
            area = .sessions
            revealCursorGroup()
        }
    }

    private func yieldColumnIfNeeded() {
        guard terminalOpen, !columnFits, column.isOpen else {
            return
        }
        column.toggleOpen()
        leaveColumn()
        columnYielded = true
    }

    private func reopenYieldedColumn() {
        guard columnYielded else {
            return
        }
        columnYielded = false
        if !column.isOpen {
            column.toggleOpen()
        }
    }

    /// The right column is about to open where only one of it and the terminal fits: the terminal closes for it.
    private func columnWillOpen() {
        guard terminalOpen, !columnFits else {
            return
        }
        columnYielded = false
        shutTerminal()
    }

    // MARK: - The right column

    /// The column's own button: closes an open column, opens a closed one on the panel it had. Closing it takes the keys back to the sessions list
    /// when the column had them.
    public func toggleColumn() {
        if !column.isOpen {
            columnWillOpen()
        }
        column.toggleOpen()
        if !column.isOpen {
            columnYielded = false
            leaveColumn()
        }
    }

    /// The Artifacts button and ⇧⌘A: see `DashboardColumn.toggleArtifacts`. The message field is not in the Artifacts panel, so it gives the keys back.
    public func toggleArtifacts() {
        if !column.isOpen {
            columnWillOpen()
        }
        column.toggleArtifacts()
        if !column.showsDetail {
            leaveCompose()
        }
    }

    /// A click on a `+N`, on a card or in the pane's Artifacts section: the Artifacts panel opens on its list of `sessionID`'s artifacts (a master's group's,
    /// a worker's own: the pane speaks for the shown session). A session other than the shown one becomes it, as a click on its row does, so the panel lists
    /// what the `+N` counted. Returns whether the shown session changed. A session the page does not list is left alone.
    @discardableResult
    public func showArtifacts(of sessionID: String) -> Bool {
        guard rowIDs.contains(sessionID) else {
            return false
        }
        let changed = shownID != sessionID
        pendingSelection = nil
        columnWillOpen()
        leaveCompose()
        if changed {
            land(on: sessionID)
        }
        column.showArtifactList()
        keys.reset()
        area = .detail
        columnPanel = .detail
        return changed
    }

    /// A click on a row of the pane's Artifacts section, or on one of the panel's list: its viewer shows in the column, which has the keys.
    public func openArtifact(_ id: String) {
        columnWillOpen()
        leaveCompose()
        column.openViewer(id)
        artifactCursor = id
        keys.reset()
        area = .detail
        columnPanel = .detail
    }

    /// The Artifacts panel's rows changed (the cursor moved to another session, an artifact came or went): the cursor stays on its row while it is
    /// listed, else lands on the first.
    public func update(artifacts ids: [String]) {
        artifactIDs = ids
        if let artifactCursor, ids.contains(artifactCursor) {
            return
        }
        artifactCursor = ids.first
    }

    /// Esc, `h` and the title bar's back arrow: see `DashboardColumn.stepBack`.
    @discardableResult
    public func stepBackColumn() -> Bool {
        column.stepBack()
    }

    /// `r` and the title bar's refresh: the viewer loads its artifact again.
    public func reloadViewer() {
        viewerReloadNonce &+= 1
    }

    /// The artifact the viewer showed is gone from every session.
    public func viewerGone() {
        column.viewerGone()
    }

    /// The column closed under the keys: they go back to the sessions list.
    private func leaveColumn() {
        guard area == .detail || area == .compose else {
            return
        }
        keys.reset()
        area = .sessions
        revealCursorGroup()
    }

    private func handleArtifacts(_ press: Keymap.KeyPress) -> DashboardKeyAction {
        if case .viewer(let id) = column.route {
            return handleViewer(press, artifactID: id)
        }
        switch keys.command(for: press, in: Self.artifactListKeys) {
        case .move(let delta)?:
            moveArtifactCursor(by: delta)
        case .jumpToTop?:
            artifactCursor = artifactIDs.first ?? artifactCursor
        case .jumpToBottom?:
            artifactCursor = artifactIDs.last ?? artifactCursor
        case .open?:
            if let id = artifactCursor {
                openArtifact(id)
            }
        case .openExternal?: return artifactCursor.map { .artifactAction(.openExternal, $0) } ?? .none
        case .copyID?: return artifactCursor.map { .artifactAction(.copyID, $0) } ?? .none
        case .copyPath?: return artifactCursor.map { .artifactAction(.copyPath, $0) } ?? .none
        default:
            break
        }
        return .none
    }

    private func handleViewer(_ press: Keymap.KeyPress, artifactID: String) -> DashboardKeyAction {
        if Keymap.matches(press, .back) {
            keys.reset()
            column.stepBack()
            return .none
        }
        switch keys.command(for: press, in: Self.artifactViewerKeys) {
        case .move(let delta)?: scrollViewer(.lines(delta))
        case .page(let delta)?: scrollViewer(.pages(Double(delta)))
        case .halfPage(let delta)?: scrollViewer(.pages(Double(delta) / 2))
        case .jumpToTop?: scrollViewer(.top)
        case .jumpToBottom?: scrollViewer(.bottom)
        case .openExternal?: return .artifactAction(.openExternal, artifactID)
        case .copyID?: return .artifactAction(.copyID, artifactID)
        case .copyPath?: return .artifactAction(.copyPath, artifactID)
        case .refresh?: return .artifactAction(.refresh, artifactID)
        default: break
        }
        return .none
    }

    /// Wraps at both ends, as the dock's list does.
    private func moveArtifactCursor(by delta: Int) {
        guard !artifactIDs.isEmpty else {
            return
        }
        let current = artifactCursor.flatMap(artifactIDs.firstIndex(of:)) ?? 0
        let count = artifactIDs.count
        artifactCursor = artifactIDs[((current + delta) % count + count) % count]
    }

    private func scrollViewer(_ step: DashboardPaneScroll.Step) {
        scrollSerial &+= 1
        viewerScroll = DashboardPaneScroll(step: step, serial: scrollSerial)
    }

    /// Message Session in a row's menu, once the row is selected. `i` does nothing without the pane on screen; an item the user picked opens it.
    func composeInDetail() -> DashboardKeyAction {
        if !column.isOpen {
            toggleColumn()
        }
        if column.showsArtifacts {
            toggleArtifacts()
        }
        return composeAction()
    }

    /// `i`, Return on the field's stop and Send Message: the field's place takes the keys.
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
