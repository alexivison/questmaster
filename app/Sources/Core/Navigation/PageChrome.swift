import Foundation

/// The header's buttons and the shell chords per page. The Battle Report covers the tracker, the terminal and the dock, so the header shows
/// only what works on it and the chords of what is covered do nothing: one place decides both, so a button and its chord never disagree.
public enum HeaderButton: Hashable, Sendable, CaseIterable {
    /// The section at the left of the page: the tracker in the terminal view, the sidebar on the Battle Report. ⌘\ on both.
    case leftPanel
    case newSession
    case questLog
    case newQuest
    case settings
    case artifacts
    case workerLog
    case watcher
    /// The Battle Report's right column: opens and closes it.
    case rightColumn
    /// The Battle Report's terminal column: opens and closes it.
    case dashboardTerminal
    case caffeinate
}

/// Which buttons the header carries on a page and how they are grouped. The page switch, centred between the two sides, and, on the Battle Report,
/// the tally are the header's own and not listed. A button that shows or hides a section stands on that section's side of the header: the left
/// panel's first, the right side's before Settings and caffeinate, which end the header. The commands keep their place on both pages.
public struct HeaderButtons: Equatable, Sendable {
    /// The groups at the leading end, the outermost first: the buttons of a group a seam apart and the groups a gap apart.
    public let leading: [[HeaderButton]]
    /// The groups at the trailing end, the outermost last.
    public let trailing: [[HeaderButton]]

    public var all: [HeaderButton] { (leading + trailing).flatMap { $0 } }

    public static func on(_ page: HeaderPageSwitch.Page) -> HeaderButtons {
        let rightSide: [HeaderButton] = switch page {
        case .terminal: [.artifacts, .workerLog, .watcher]
        // The Worker Log and the Watcher are covered by the page and come back with the terminal. Artifacts opens the column's panel, and the
        // terminal column and the right column have their own buttons.
        case .battleReport: [.artifacts, .dashboardTerminal, .rightColumn]
        }
        return HeaderButtons(
            leading: [[.leftPanel], [.newSession, .questLog, .newQuest]],
            trailing: [rightSide, [.settings, .caffeinate]]
        )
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
