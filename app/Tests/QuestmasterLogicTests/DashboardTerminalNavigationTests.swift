import QuestmasterCore
import Testing

/// The Battle Report's terminal column in the navigator: opening and closing it, the right column giving way to it on a narrow page and taking its
/// room back, the swap, and where the keys go.
struct DashboardTerminalNavigationTests {
    private static let esc = Keymap.KeyPress(keyCode: 53, character: nil, modifiers: [])
    private static let down = Keymap.KeyPress(keyCode: 0, character: "j", modifiers: [])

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
        expect(nav.area == .terminal, "the detail pane takes no keys by the chords")
        nav.toggleArtifacts()
        nav.moveArea(.right)
        expect(nav.area == .detail, "the Artifacts panel is one stop further")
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
        _ = nav.composeKey(esc)
        expect(nav.area == .sessions, "Esc gives them to the list, not the terminal, got \(nav.area)")
    }

    @Test static func thePageOpeningAgainKeepsTheTerminal() {
        let nav = navigator()
        nav.openTerminal()
        nav.open(attachedSessionID: "m2")
        expect(nav.terminalOpen && nav.area == .sessions, "still open, with the keys on the list")
    }
}
