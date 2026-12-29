import Foundation
import QuestmasterCore
import Testing

/// The Battle Report's terminal column in the navigator: opening and closing it, the right column giving way to it on a narrow page and taking its
/// room back, the swap, and where the keys go.
/// On the main actor: a `DashboardStore` rebuilds on the main queue, and a test holds that queue until it is done.
@MainActor
struct DashboardTerminalNavigationTests {
    private static let esc = Keymap.KeyPress(keyCode: 53, character: nil, modifiers: [])
    private static let down = Keymap.KeyPress(keyCode: 0, character: "j", modifiers: [])
    private static let delete = Keymap.KeyPress(keyCode: 2, character: "d", modifiers: [])
    private static let enter = Keymap.KeyPress(keyCode: 36, character: "\r", modifiers: [])

    private static func navigator(columnFits: Bool = true) -> DashboardNavigator {
        let navigator = DashboardNavigator()
        navigator.update(rows: [DashboardNavRow(id: "m1", isMaster: true, groupID: "m1"), DashboardNavRow(id: "m2", isMaster: true, groupID: "m2")], attachedSessionID: nil)
        navigator.open(attachedSessionID: nil)
        navigator.update(artifacts: ["a1"])
        navigator.setColumnFits(columnFits)
        return navigator
    }

    @Test static func openingAndClosingFlipTheColumnAndReturnTheKeysToTheList() {
        let nav = navigator()
        expect(!nav.terminalOpen, "the page starts without a terminal")
        nav.openTerminal()
        expect(nav.terminalOpen && nav.area == .sessions, "it opens, and the keys stay until it is focused")
        nav.focusTerminal()
        expect(nav.area == .terminal, "focused")
        nav.closeTerminal()
        expect(!nav.terminalOpen && nav.area == .sessions, "closed, the keys are the list's, got \(nav.area)")
    }

    @Test static func aWidePageKeepsTheRightColumn() {
        let nav = navigator()
        nav.openTerminal()
        expect(nav.column.isOpen, "both fit")
    }

    @Test static func aNarrowPageClosesTheRightColumnUntilTheTerminalCloses() {
        let nav = navigator(columnFits: false)
        nav.openTerminal()
        expect(!nav.column.isOpen, "the column gives its room to the terminal")
        nav.closeTerminal()
        expect(nav.column.isOpen, "and takes it back")
    }

    @Test static func aRightColumnClosedByHandStaysClosed() {
        let nav = navigator(columnFits: false)
        nav.toggleColumn()
        nav.openTerminal()
        nav.closeTerminal()
        expect(!nav.column.isOpen, "the terminal did not close it, so it does not open it")
    }

    @Test static func openingTheRightColumnOnANarrowPageSwapsItForTheTerminal() {
        let openers: [(String, (DashboardNavigator) -> Void)] = [
            ("toggleColumn", { $0.toggleColumn() }),
            ("toggleArtifacts", { $0.toggleArtifacts() }),
            ("showArtifacts", { $0.showArtifacts(of: "m1") }),
            ("openArtifact", { $0.openArtifact("a1") }),
        ]
        for (name, open) in openers {
            let nav = navigator(columnFits: false)
            nav.openTerminal()
            open(nav)
            expect(!nav.terminalOpen && nav.column.isOpen, "\(name): the terminal closes and the column opens")
            let after = nav.column
            nav.closeTerminal()
            expect(nav.column == after && !nav.terminalOpen, "\(name): a later close changes nothing")
        }
    }

    @Test static func aResizeClosesTheRightColumnAndReopensIt() {
        let nav = navigator()
        nav.openTerminal()
        nav.setColumnFits(false)
        expect(nav.terminalOpen && !nav.column.isOpen, "narrower, the column yields")
        nav.setColumnFits(true)
        expect(nav.terminalOpen && nav.column.isOpen, "wide again, it is back")

        let byHand = navigator()
        byHand.openTerminal()
        byHand.toggleColumn()
        byHand.setColumnFits(false)
        byHand.setColumnFits(true)
        expect(!byHand.column.isOpen, "closed by hand, a resize does not open it")
    }

    @Test static func aYieldingRightColumnHandsItsKeysToTheList() {
        let nav = navigator()
        nav.openTerminal()
        nav.openArtifact("a1")
        expect(nav.area == .detail, "the column has the keys")
        nav.setColumnFits(false)
        expect(nav.area == .sessions, "the list takes them, got \(nav.area)")
    }

    @Test static func theAreaChordsStepThroughTheTerminal() {
        let nav = navigator()
        nav.update(sidebar: [.project("p")])
        nav.openTerminal()
        nav.moveArea(.right)
        expect(nav.area == .terminal, "right of the list is the terminal")
        nav.moveArea(.right)
        expect(nav.area == .detail && nav.column.showsDetail, "right of the terminal is the detail pane")
        nav.moveArea(.left)
        nav.toggleArtifacts()
        nav.moveArea(.right)
        expect(nav.area == .detail && nav.column.showsArtifacts, "or the Artifacts panel, when it shows")
        nav.moveArea(.left)
        expect(nav.area == .terminal, "left of the right column is the terminal")
        nav.moveArea(.left)
        expect(nav.area == .sessions, "then the list")
        nav.moveArea(.left)
        expect(nav.area == .sidebar, "then the sidebar")

        nav.moveArea(.right)
        expect(nav.enterCompose() == false, "the message field is not on the Artifacts panel")
        nav.toggleArtifacts()
        expect(nav.enterCompose(), "it is on the detail pane")
        nav.moveArea(.left)
        expect(nav.area == .terminal, "left of the message field is the terminal")
    }

    @Test static func theTerminalTakesTheKeysOnlyWhileOpenAndThePageTakesThemBack() {
        let nav = navigator()
        nav.focusTerminal()
        nav.focus(.terminal)
        expect(nav.area == .sessions, "closed, it takes none")
        nav.focus(.detail)
        nav.pageTookKeys()
        expect(nav.area == .detail, "the page taking the keyboard moves no other area")
        nav.openTerminal()
        nav.setTerminalReady(true)
        nav.focusTerminal()
        nav.pageTookKeys()
        expect(nav.area == .sessions, "but takes them from the terminal")
        nav.focusTerminal()
        expect(nav.handle(down) == .none && nav.area == .sessions, "a plain key that reached the page is the page's")
        expect(nav.cursorID == "m2", "and acts on the list")
    }

    @Test static func theMessageFieldEnteredFromTheTerminalReturnsToTheList() {
        let nav = navigator()
        nav.openTerminal()
        nav.focusTerminal()
        expect(nav.enterCompose(), "the field takes the keys")
        nav.leaveCompose()
        expect(nav.area == .sessions, "losing them gives them to the list, not the terminal, got \(nav.area)")
    }

    /// ⇧⌘S gives the terminal the keys at once; until it is ready the page's view has the keyboard.
    private static func starting(columnFits: Bool = true) -> DashboardNavigator {
        let nav = navigator(columnFits: columnFits)
        nav.openTerminal()
        nav.focusTerminal()
        return nav
    }

    @Test static func keysTypedBeforeTheTerminalIsReadyDoNothing() {
        let nav = starting()
        for press in [down, delete, enter, esc] {
            expect(nav.handle(press) == .none && nav.area == .terminal && nav.cursorID == "m1", "\(press.character ?? "key \(press.keyCode)") is swallowed, got \(nav.area)")
        }
        nav.setTerminalReady(true)
        expect(nav.handle(down) == .none && nav.area == .sessions && nav.cursorID == "m2", "once ready, a stray key hands the keys to the list and acts there")
    }

    /// `d` on a pull request opens the terminal with the keys (`open(focus: true)`). On a narrow page the pane gives way to it, so a second `d`
    /// and Return must not reach the sessions list, where they would delete a session.
    @Test static func aDiffFromThePaneOnANarrowPageLeavesNoKeysForTheSessionsList() {
        let nav = navigator(columnFits: false)
        let url = URL(string: "https://github.com/owner/repo/pull/1")!
        nav.update(paneStops: DashboardPaneStops(stops: [.pullRequest("k#1"), .compose], urls: ["k#1": url]), for: "m1")
        nav.focus(.detail)
        expect(nav.handle(delete) == .openPullRequestDiff(key: "k#1", url: url), "d on the pull request")
        nav.openTerminal()
        nav.focusTerminal()
        expect(!nav.column.isOpen && nav.area == .terminal, "the pane gave way and the terminal has the keys, got \(nav.area)")
        for press in [delete, enter] {
            expect(nav.handle(press) == .none && nav.area == .terminal, "a press before the terminal is ready does nothing")
        }
    }

    @Test static func leavingTheTerminalDuringTheStartKeepsTheKeysThereAfterTheAttach() {
        let leaves: [(String, (DashboardNavigator) -> Void)] = [
            ("a click on the page", { $0.pageTookKeys() }),
            ("⇧⌘H", { $0.moveArea(.left) }),
            ("the page opening again", { $0.open(attachedSessionID: nil) }),
        ]
        for (name, leave) in leaves {
            let nav = starting()
            leave(nav)
            nav.setTerminalReady(true)
            expect(nav.area == .sessions && nav.handle(delete) == .sessionAction(.delete, "m1"), "\(name): the list has the keys, got \(nav.area)")
        }

        let composing = starting()
        expect(composing.enterCompose(), "the field takes the keys")
        composing.setTerminalReady(true)
        expect(composing.area == .compose, "and keeps them after the attach, got \(composing.area)")
    }

    @Test static func aStartThatEndsGivesTheListItsKeysBack() {
        let ends: [(String, Bool, (DashboardNavigator) -> Void)] = [
            ("closed: a failed start, an ended session, ⇧⌘S", true, { $0.closeTerminal() }),
            ("swapped for the right column", false, { $0.toggleColumn() }),
        ]
        for (name, columnFits, end) in ends {
            let nav = starting(columnFits: columnFits)
            end(nav)
            expect(!nav.awaitsTerminal && nav.area == .sessions, "\(name): nothing is swallowed, got \(nav.area)")
            expect(nav.handle(delete) == .sessionAction(.delete, "m1"), "\(name): d works on the list")
        }
    }

    @Test static func aClosedTerminalIsNotReadyAndNeitherIsTheNextOne() {
        let nav = starting()
        nav.setTerminalReady(true)
        nav.closeTerminal()
        nav.setTerminalReady(true)
        expect(!nav.terminalReady, "a late report about a closed terminal is ignored")
        nav.openTerminal()
        nav.focusTerminal()
        expect(nav.awaitsTerminal, "reopened, it waits to be reported ready again")
    }

    @Test static func anOpenMenuTakesNoKeysTypedForAStartingTerminal() {
        let store = DashboardStore()
        let master = TrackerSession(id: "m", title: "m", repoName: "A", agent: "claude", role: "master", state: "working")
        _ = store.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: [master])], isVisible: true)
        store.toggleViewMenu()
        store.navigator.openTerminal()
        store.navigator.focusTerminal()
        expect(store.handle(down) == .none && store.viewMenu.cursor == 0, "j does not move the menu's cursor")
    }

    @Test static func thePageOpeningAgainKeepsTheTerminal() {
        let nav = navigator()
        nav.openTerminal()
        nav.open(attachedSessionID: "m2")
        expect(nav.terminalOpen && nav.area == .sessions, "still open, with the keys on the list")
    }
}
