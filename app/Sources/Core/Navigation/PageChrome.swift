import Foundation

/// The header's buttons and the shell chords per page. The Battle Report covers the tracker, the terminal and the dock, so the header shows
/// only what works on it and the chords of what is covered do nothing: one place decides both, so a button and its chord never disagree.
public enum HeaderButton: Hashable, Sendable, CaseIterable {
    case trackerToggle
    case newSession
    case questLog
    case newQuest
    case settings
    case artifacts
    case workerLog
    case watcher
    /// The Battle Report's sidebar: hides and shows it.
    case sidebar
    /// The Battle Report's right column: opens and closes it.
    case rightColumn
    /// The Battle Report's terminal column: opens and closes it.
    case dashboardTerminal
    case caffeinate
}

/// Which buttons the header carries on a page and how they are grouped. The page switch and, on the Battle Report, the tally are the header's
/// own and not listed.
public struct HeaderButtons: Equatable, Sendable {
    /// Before the page switch.
    public let leading: [HeaderButton]
    /// At the trailing end, the buttons of a group a seam apart and the groups a gap apart.
    public let groups: [[HeaderButton]]
    /// After the groups.
    public let trailing: [HeaderButton]

    public var all: [HeaderButton] { leading + groups.flatMap { $0 } + trailing }

    public static func on(_ page: HeaderPageSwitch.Page) -> HeaderButtons {
        switch page {
        case .terminal:
            return HeaderButtons(
                leading: [.trackerToggle],
                groups: [[.newSession, .questLog, .newQuest, .settings], [.artifacts, .workerLog, .watcher]],
                trailing: [.caffeinate]
            )
        case .battleReport:
            // The tracker, the Worker Log and the Watcher are covered by the page and come back with the terminal. The sidebar has its own button,
            // Artifacts opens the column's panel, and the terminal column and the right column have their own buttons.
            return HeaderButtons(
                leading: [],
                groups: [[.newSession, .questLog, .newQuest, .settings], [.sidebar, .artifacts, .dashboardTerminal, .rightColumn]],
                trailing: [.caffeinate]
            )
        }
    }
}

/// A shell chord whose meaning depends on the page.
public enum PageChord: Equatable, Sendable, CaseIterable {
    case toggleTracker
    case toggleArtifacts
    case toggleWorkerLog
    case toggleWatcher
    case previousWorkerTab
    case nextWorkerTab
    case widenDock
    case narrowDock
    case toggleRightColumn
    case toggleDashboardTerminal
    /// ⌘S, which starts a shell session and shows it in the terminal view.
    case newTerminal
}

/// What a chord does on a page.
public enum PageChordAction: Equatable, Sendable {
    /// What it does in the terminal view.
    case run
    /// Nothing: the chord's surface is not on this page. Its menu item is disabled.
    case ignore
    /// The Battle Report's Artifacts panel (`DashboardColumn.toggleArtifacts`).
    case artifactsColumn
    /// The Battle Report's right column (`DashboardColumn.toggleOpen`).
    case rightColumn
    /// The Battle Report's sidebar (`DashboardStore.toggleSidebar`).
    case sidebar
}

public enum PageChordPolicy {
    public static func action(for chord: PageChord, on page: HeaderPageSwitch.Page) -> PageChordAction {
        switch (page, chord) {
        case (.terminal, .toggleRightColumn), (.terminal, .toggleDashboardTerminal):
            return .ignore
        case (.terminal, _):
            return .run
        case (.battleReport, .toggleArtifacts):
            return .artifactsColumn
        case (.battleReport, .toggleRightColumn):
            return .rightColumn
        case (.battleReport, .toggleDashboardTerminal):
            return .run
        // ⌘\ is "the left panel" on both pages: the tracker in the terminal view, the sidebar here.
        case (.battleReport, .toggleTracker):
            return .sidebar
        // The page starts no shell session: it would come unseen, and ⌘S is one key from ⇧⌘S, the page's own terminal.
        case (.battleReport, .newTerminal):
            return .ignore
        case (.battleReport, .toggleWorkerLog), (.battleReport, .toggleWatcher),
             (.battleReport, .previousWorkerTab), (.battleReport, .nextWorkerTab), (.battleReport, .widenDock), (.battleReport, .narrowDock):
            return .ignore
        }
    }
}
