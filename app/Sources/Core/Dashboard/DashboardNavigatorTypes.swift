import Foundation

/// The page's keyboard areas, left to right: the sidebar (projects, statuses, Attention and Unrated Quests), the sessions list, the terminal
/// column while it is open and, in the column at the right, the panel that shows (the detail pane or the Artifacts panel, `DashboardColumn`;
/// none while the column is closed). The message field at the pane's foot is entered by `i` and left by Esc, back to the area it came from, so it is not a stop of the chain and not one of the
/// column's panels.
public enum DashboardArea: Equatable, Sendable {
    case sidebar
    case sessions
    /// The page's terminal has the keys: the shell takes them, and only the chords are the page's.
    case terminal
    case detail
    /// The message field has the keys: the text takes them, and only Return and Esc are the page's (`composeKey`).
    case compose

    /// The right column's area: its panel, whichever shows.
    public static let column: [DashboardArea] = [.detail]
}

/// One stop of the sessions list as the navigator sees it: its id, whether it is a master's row, and the group it stands in (its master's id).
public struct DashboardNavRow: Equatable {
    public let id: String
    public let isMaster: Bool
    public let groupID: String

    public init(id: String, isMaster: Bool, groupID: String) {
        self.id = id
        self.isMaster = isMaster
        self.groupID = groupID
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

/// A request to bring one stop of the detail pane into view with the least scroll (its cursor moved onto it). `serial` makes two equal requests two.
public struct DashboardPaneReveal: Equatable, Sendable {
    public let stop: DashboardPaneStop
    public let serial: Int
}

/// What a press or a click on the page asks the App to do. Everything else it changes (the cursor, the area with the keys) the navigator
/// has already done.
public enum DashboardKeyAction: Equatable, Sendable {
    /// Nothing for the App: the press was taken, or is not the page's. The page swallows every plain key.
    case none
    /// Esc on the sessions list or the sidebar: `DashboardStore.handle` closes an open menu or clears the sidebar's filters, else
    /// nothing. Esc never leaves the page (decided 2026-12-23, the user); the toggle, Focus Terminal or a jump does.
    case cancel
    /// Return on a session's row, or a double click on it: jump to it.
    case jump(String)
    /// `f` (the Worker Log's filter key) on the sessions list: open or close the Action filter menu. `DashboardStore.handle` acts on it.
    case toggleFilter
    /// `c` (`Keymap.Action.toggleCard`) on the sessions list: expand or collapse the card of this master, the cursor's row's. `DashboardStore.handle` acts on it.
    case toggleCardForm(String)
    /// `s` or `S` (`Keymap.Action.pauseSession`, `.pauseGroup`) on the sessions list: stop the turn of the cursor's session, with `S` a master's
    /// workers' too. `DashboardStore.handle` checks that there is one to stop and asks for it.
    case pause(String, includeWorkers: Bool)
    /// `i` (`Keymap.Action.composeMessage`): the keys go to the message field. `DashboardStore.handle` acts on it.
    case focusCompose
    /// Return on a project's row in the sidebar: filter the list to that project, or clear the filter when it is the active one.
    /// `DashboardStore.handle` acts on it. A click does the same through `DashboardStore.clickSidebar`.
    case toggleProjectFilter(String)
    /// Space on a Status row in the sidebar, or a click on it: add the status to the filter, or take it out. Return does nothing there.
    case toggleStatusFilter(DashboardStatusBucket)
    /// Return on an Unrated Quests row, or a click on it: open that quest's edit form over the page. The App does it.
    case editQuest(String)
    /// `e`, `E`, `d` or `y` on the cursor's row: the tracker's session action on that session (`WorkerLogSessionAction`). The App runs it, as it
    /// runs the Worker Log's, so the sheets, the delete confirmation and its recovery are the tracker's own.
    case sessionAction(WorkerLogSessionAction, String)
    /// `o`, `y`, `Y` or `r` on the Artifacts panel's cursor row or its viewer: open the artifact in its external app, copy its ID or its path, or load
    /// it again. The App does it.
    case artifactAction(DashboardArtifactAction, String)
    /// Return or `o` on a pull request row of the pane: open its page in the browser, as a click on it does. The App does it.
    case openPullRequest(URL)
    /// `d` on a pull request row of the pane: open its diff in the page's terminal, which the App opens first if it is closed.
    case openPullRequestDiff(key: String, url: URL)
    /// `y` or `Y` on a pull request row of the pane: copy its ID (`host/owner/repo#number`) or its URL, as the Watcher's keys do. The App runs it
    /// through the Watcher's own copy effect (`PullRequestEffect.copy`), so the confirmation is the Watcher's.
    case copyPullRequest(String)
}

/// What the Artifacts panel's keys ask of the App for an artifact (the dock's `o`, `y`, `Y` and `r`).
public enum DashboardArtifactAction: Equatable, Sendable {
    case openExternal
    case copyID
    case copyPath
    case refresh
}

/// How the page looks at its cursor, from one place: the row under it, and the panel its group stands on. The cursor is a pure cursor
/// (`RowLook.cursor`): it shows while the sessions list has the keys and hides when they leave. The group's panel is the selection
/// instead: it stays under the session the dock shows while the keys are in the dock (its pane, its pull requests, its message
/// field) and goes only when a modal takes the page's keys. The pointer is the standard hover
/// (`RowLook.hovered`, applied by `stateRow`) on the row under it only, with no fill, and never moves the cursor.
public enum DashboardLook {
    /// A row of the sidebar, as a shell row of the tracker looks (`ShellRowStyle`): the active project filter is the lasting selection
    /// (`RowLook.selected`, the `item` fill and bold); the cursor, only while the sidebar has the keys, is a 1pt `controlBorder` outline with the
    /// row's own fill and text (`shellCursor`); on the active row it is both (`shellSelectedCursor`). An Attention row is never active.
    public static func sidebarRow(isActive: Bool, isCursor: Bool, areaFocused: Bool) -> RowLook {
        ShellRowStyle.look(viewed: isActive, cursor: PlateBand.showsCursor(highlighted: isCursor, areaFocused: areaFocused))
    }

    /// The fill of the row the pane shows, on every card, lit or not (decided 2026-12-16, the user: "Make the hover/keyboard selection of the dashboard be brighter so it
    /// shows on focused items as well"). It is the `item` fill one rung up, so it stands off the lit panel by the step `item` stands off the window by. Narrowed
    /// 2026-12-17, the user: "But now the hover and selection also change the background color...": the cursor and the pointer wear no fill, only the app's hover outline.
    public static let highlightFill = StateColor.lineSoftSubtle

    /// The row's look. Two roles, two marks: the row the pane shows takes the highlight fill (the lasting selection, kept while the keys are elsewhere), and the
    /// cursor, while the sessions list has the keys, takes the standard 1pt `controlBorder` outline with no fill (`RowLook.hovered`). A row in both wears both
    /// (`RowLook.shownCursor`). The pointer's outline is `underPointer`'s, on a row with no mark of its own.
    public static func row(isCursor: Bool, isShown: Bool, areaFocused: Bool) -> RowLook {
        let cursor = PlateBand.showsCursor(highlighted: isCursor, areaFocused: areaFocused)
        switch (isShown, cursor) {
        case (true, true): return RowLook.shownCursor.filled(highlightFill)
        case (true, false): return RowLook.highlighted.filled(highlightFill)
        case (false, true): return RowLook.hovered
        case (false, false): return RowLook.rest
        }
    }

    /// An item of the detail pane (a pull request, an artifact, the `+N`, the Log, the message field): the pane's cursor is the list's cursor outline
    /// (`hovered`, the 1pt `controlBorder` outline and no fill) while the pane has the keys, and the item rests otherwise. The pointer's hover is its own look.
    public static func paneItem(isCursor: Bool, areaFocused: Bool) -> RowLook {
        PlateBand.showsCursor(highlighted: isCursor, areaFocused: areaFocused) ? .hovered : .rest
    }

    /// Whether a group takes the panel surface: the session the pane shows is in it, whichever area of the page has the keys. A modal over
    /// the page takes the keys from every area, and the panel goes with them.
    public static func groupIsLit(containsShown: Bool, modalDrawn: Bool) -> Bool {
        containsShown && !modalDrawn
    }

    /// The surface a group's card draws its content on: the window, or the panel while the group is lit. Its elements' fills (pills, portrait discs and badges,
    /// health bar wells) step up with it, so each stands the same step above the raised background (decided 2026-12-16; the lines and borders do not step).
    public static func groupSurface(isLit: Bool) -> SurfaceLevel {
        isLit ? .onPanel : .onWindow
    }

    /// The surface a row's content is on: the card's, or the highlight fill's level while the row wears it.
    public static func rowSurface(group: SurfaceLevel, look: RowLook) -> SurfaceLevel {
        group.under(fill: look.fill)
    }
}
