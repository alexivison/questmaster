import Foundation
import QuestmasterCore
import Testing

/// The header's buttons per page and what each shell chord does per page.
struct PageChromeTests {
    @Test static func theTerminalHeaderKeepsEveryButton() {
        let terminal = HeaderButtons.on(.terminal)
        expect(terminal.leading == [.trackerToggle], "the tracker toggle leads")
        expect(terminal.groups == [[.newSession, .questLog, .newQuest, .settings], [.artifacts, .workerLog, .watcher]], "the two groups, as before")
        expect(terminal.trailing == [.caffeinate], "caffeinate trails")
        expect(!terminal.all.contains(.rightColumn) && !terminal.all.contains(.sidebar) && !terminal.all.contains(.dashboardTerminal), "no column or sidebar button: the terminal view has none of them")
    }

    @Test static func theBattleReportHeaderShowsOnlyWhatWorksOnIt() {
        let page = HeaderButtons.on(.battleReport)
        expect(page.leading.isEmpty, "no tracker toggle on the page")
        expect(page.groups == [[.newSession, .questLog, .newQuest, .settings], [.sidebar, .artifacts, .dashboardTerminal, .rightColumn]], "the sidebar's toggle, Artifacts and the two columns'")
        expect(page.trailing == [.caffeinate], "caffeinate stays")
        for hidden in [HeaderButton.trackerToggle, .workerLog, .watcher] {
            expect(!page.all.contains(hidden), "\(hidden) is covered by the page and not shown")
        }
        for kept in [HeaderButton.newSession, .questLog, .newQuest, .settings, .sidebar, .artifacts, .caffeinate, .rightColumn, .dashboardTerminal] {
            expect(page.all.contains(kept), "\(kept) works on the page and shows")
        }
    }

    @Test static func eachChordHasOneMeaningPerPage() {
        for chord in [PageChord.toggleWorkerLog, .toggleWatcher, .previousWorkerTab, .nextWorkerTab, .widenDock, .narrowDock] {
            expect(PageChordPolicy.action(for: chord, on: .terminal) == .run, "\(chord) runs in the terminal view")
            expect(PageChordPolicy.action(for: chord, on: .battleReport) == .ignore, "\(chord) does nothing on the page")
        }
        expect(PageChordPolicy.action(for: .toggleTracker, on: .terminal) == .run, "⌘\\ toggles the tracker in the terminal view")
        expect(PageChordPolicy.action(for: .toggleTracker, on: .battleReport) == .sidebar, "and the page's sidebar on the Battle Report")
        expect(PageChordPolicy.action(for: .toggleArtifacts, on: .terminal) == .run, "⇧⌘A toggles the dock's Artifacts in the terminal view")
        expect(PageChordPolicy.action(for: .toggleArtifacts, on: .battleReport) == .artifactsColumn, "and the column's Artifacts panel on the page")
    }

    @Test static func theRightColumnIsThePagesAlone() {
        expect(PageChordPolicy.action(for: .toggleRightColumn, on: .battleReport) == .rightColumn, "⇧⌘I toggles the column on the page")
        expect(PageChordPolicy.action(for: .toggleRightColumn, on: .terminal) == .ignore, "and is ignored in the terminal view")
    }

    @Test static func theDashboardTerminalIsThePagesAlone() {
        expect(PageChordPolicy.action(for: .toggleDashboardTerminal, on: .battleReport) == .run, "⇧⌘S toggles the terminal column on the page")
        expect(PageChordPolicy.action(for: .toggleDashboardTerminal, on: .terminal) == .ignore, "and is ignored in the terminal view")
    }

    @Test static func theBattleReportStartsNoShellSession() {
        expect(PageChordPolicy.action(for: .newTerminal, on: .terminal) == .run, "⌘S starts a shell session in the terminal view")
        expect(PageChordPolicy.action(for: .newTerminal, on: .battleReport) == .ignore, "and nothing on the Battle Report")
    }

    /// A button that is covered must have a chord that does nothing, so the two never disagree.
    @Test static func everyHeaderButtonOfAPageHasItsChordRule() {
        let covered: [HeaderButton: PageChord] = [.trackerToggle: .toggleTracker, .workerLog: .toggleWorkerLog, .watcher: .toggleWatcher]
        for page in HeaderPageSwitch.Page.allCases {
            let shown = Set(HeaderButtons.on(page).all)
            for (button, chord) in covered {
                expect(shown.contains(button) == (PageChordPolicy.action(for: chord, on: page) == .run), "\(button) shows on \(page) exactly when its chord runs")
            }
        }
    }
}
