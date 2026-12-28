import Foundation
import QuestmasterCore
import Testing

/// The header's buttons per page and what each shell chord does per page.
struct PageChromeTests {
    @Test static func eachSectionsToggleStandsOnItsOwnSide() {
        for page in HeaderPageSwitch.Page.allCases {
            let layout = HeaderButtons.on(page)
            expect(layout.leading.first == [.leftPanel], "the left section's toggle is the first button on \(page)")
        }
        expect(HeaderButtons.on(.terminal).trailing.first == [.artifacts, .workerLog, .watcher], "the dock's toggles stand at the right in the terminal view")
        expect(HeaderButtons.on(.battleReport).trailing.first == [.artifacts, .dashboardTerminal, .rightColumn], "and the columns' on the page")
    }

    @Test static func theCommandsKeepTheirPlaceAcrossThePages() {
        for page in HeaderPageSwitch.Page.allCases {
            let layout = HeaderButtons.on(page)
            expect(layout.leading.dropFirst() == [[.newSession, .questLog, .newQuest]], "session and quests lead on \(page)")
            expect(layout.trailing.dropFirst() == [[.settings, .caffeinate]], "Settings and caffeinate end the header on \(page)")
        }
        expect(HeaderButtons.on(.terminal).trailing.map(\.count) == HeaderButtons.on(.battleReport).trailing.map(\.count), "as many buttons on both pages, so none moves")
    }

    @Test static func aHeaderShowsOnlyWhatWorksOnItsPage() {
        let terminal = HeaderButtons.on(.terminal).all
        let page = HeaderButtons.on(.battleReport).all
        for hidden in [HeaderButton.rightColumn, .dashboardTerminal] {
            expect(!terminal.contains(hidden) && page.contains(hidden), "\(hidden) is the Battle Report's")
        }
        for hidden in [HeaderButton.workerLog, .watcher] {
            expect(terminal.contains(hidden) && !page.contains(hidden), "\(hidden) is covered by the page")
        }
        expect(Set(terminal + page) == Set(HeaderButton.allCases), "every button shows on some page")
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
        let covered: [HeaderButton: PageChord] = [.leftPanel: .toggleTracker, .workerLog: .toggleWorkerLog, .watcher: .toggleWatcher, .rightColumn: .toggleRightColumn, .dashboardTerminal: .toggleDashboardTerminal]
        for page in HeaderPageSwitch.Page.allCases {
            let shown = Set(HeaderButtons.on(page).all)
            for (button, chord) in covered {
                expect(shown.contains(button) == (PageChordPolicy.action(for: chord, on: page) != .ignore), "\(button) shows on \(page) exactly when its chord does something")
            }
        }
    }
}
