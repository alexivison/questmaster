import Foundation
import QuestmasterCore

/// The Battle Report's right column: its state machine (closed, the detail pane, the Artifacts list and viewer, Esc stepping back), the
/// navigator's areas and keys around it, the Artifacts panel's list following the cursor, and the page geometry with the column closed.
struct DashboardColumnTests {
    static func run() {
        theColumnStartsOpenOnTheDetailPane()
        theColumnsOwnButtonClosesAndReopensOnTheSamePanel()
        theArtifactsButtonSwitchesPanelsAndOpensAClosedColumn()
        aClickOnAPaneArtifactOpensItsViewer()
        escStepsBackFromTheViewerToTheListToThePaneThenLeaves()
        aVanishedArtifactSendsTheViewerBackToTheList()
        theStateIsKeptAcrossPageOpens()
        shiftCommandLStopsAtTheListUnlessAnArtifactsPanelShows()
        closingTheColumnUnderTheKeysReturnsThemToTheList()
        theMessageFieldIsOnlyInTheDetailPane()
        theArtifactsListKeysMoveOpenAndAskForActions()
        theViewerKeysScrollAndStepBack()
        theArtifactsListFollowsTheCursorSession()
        theStoreListsTheWholeGroupAndFindsTheViewersArtifact()
        aClosedColumnLeavesItsRoomToTheListAndTheSidebarShowsSooner()
    }

    private static func key(_ character: String?, _ modifiers: Set<Keymap.Modifier> = [], keyCode: UInt16 = 0) -> Keymap.KeyPress {
        Keymap.KeyPress(keyCode: keyCode, character: character, modifiers: modifiers)
    }

    private static let esc = key(nil, keyCode: 53)
    private static let enter = key(nil, keyCode: 36)

    private static func navigator(artifacts: [String] = ["a1", "a2", "a3"]) -> DashboardNavigator {
        let navigator = DashboardNavigator()
        navigator.update(rows: [DashboardNavRow(id: "m1", isMaster: true, groupID: "m1"), DashboardNavRow(id: "m2", isMaster: true, groupID: "m2")], attachedSessionID: nil)
        navigator.open(attachedSessionID: nil)
        navigator.update(artifacts: artifacts)
        return navigator
    }

    private static func theColumnStartsOpenOnTheDetailPane() {
        let column = DashboardColumn()
        expect(column.isOpen && column.panel == .detail && column.route == .list, "open, on the detail pane, with the list route")
        expect(column.showsDetail && !column.showsArtifacts && column.viewerArtifactID == nil, "so it shows the pane")
    }

    private static func theColumnsOwnButtonClosesAndReopensOnTheSamePanel() {
        var column = DashboardColumn()
        column.toggleOpen()
        expect(!column.isOpen && !column.showsDetail && !column.showsArtifacts, "the button closes it: no panel shows")
        column.toggleOpen()
        expect(column.showsDetail, "and opens it on the pane it had")
        column.toggleArtifacts()
        column.toggleOpen()
        column.toggleOpen()
        expect(column.showsArtifacts, "closed on Artifacts, it reopens on Artifacts")
    }

    private static func theArtifactsButtonSwitchesPanelsAndOpensAClosedColumn() {
        var column = DashboardColumn()
        column.toggleArtifacts()
        expect(column.showsArtifacts && column.route == .list, "the pane gives way to the Artifacts list")
        column.toggleArtifacts()
        expect(column.showsDetail, "and the button again returns to the pane")
        column.toggleOpen()
        column.toggleArtifacts()
        expect(column.isOpen && column.showsArtifacts, "a closed column opens on Artifacts")
        var onArtifacts = DashboardColumn(isOpen: false, panel: .artifacts)
        onArtifacts.toggleArtifacts()
        expect(onArtifacts.showsArtifacts, "a closed column that had Artifacts opens on them, not on the pane")
    }

    private static func aClickOnAPaneArtifactOpensItsViewer() {
        var column = DashboardColumn(isOpen: false)
        column.openViewer("a2")
        expect(column.showsArtifacts && column.viewerArtifactID == "a2", "even a closed column opens, on that artifact's viewer")
    }

    private static func escStepsBackFromTheViewerToTheListToThePaneThenLeaves() {
        var column = DashboardColumn()
        column.openViewer("a1")
        expect(column.stepBack() && column.route == .list && column.showsArtifacts, "Esc: the viewer gives way to the list")
        expect(column.stepBack() && column.showsDetail, "then the list to the pane")
        expect(!column.stepBack(), "then nothing is taken, which leaves Esc to the page")
        var closed = DashboardColumn(isOpen: false, panel: .artifacts, route: .viewer("a1"))
        expect(!closed.stepBack(), "a closed column takes no Esc")

        let nav = navigator()
        nav.openArtifact("a2")
        expect(nav.area == .detail && nav.column.viewerArtifactID == "a2", "an opened artifact gives the keys to the column")
        expect(nav.handle(esc) == .none && nav.column.route == .list, "Esc in the viewer steps back and does not leave")
        expect(nav.handle(esc) == .none && nav.column.showsDetail, "Esc in the list goes to the pane")
        expect(nav.handle(esc) == .none && nav.area == .sessions, "Esc in the pane returns the keys to the list")
        expect(nav.handle(esc) == .leave, "and Esc on the list leaves the page")
        nav.toggleArtifacts()
        expect(nav.handle(esc) == .leave, "Esc from the sessions list leaves the page even while the panel shows")
    }

    private static func aVanishedArtifactSendsTheViewerBackToTheList() {
        let nav = navigator()
        nav.openArtifact("gone")
        nav.viewerGone()
        expect(nav.column.route == .list && nav.column.showsArtifacts, "the viewer's artifact is gone: back to the list")
        nav.viewerGone()
        expect(nav.column.route == .list, "and nothing more happens")
    }

    private static func theStateIsKeptAcrossPageOpens() {
        let nav = navigator()
        nav.toggleArtifacts()
        nav.openArtifact("a3")
        nav.open(attachedSessionID: nil)
        expect(nav.column.viewerArtifactID == "a3" && nav.area == .sessions, "the page opens with the column as it was, and the keys on the list")
        nav.toggleColumn()
        nav.open(attachedSessionID: nil)
        expect(!nav.column.isOpen, "and a closed column stays closed")
    }

    private static func shiftCommandLStopsAtTheListUnlessAnArtifactsPanelShows() {
        let nav = navigator()
        nav.moveArea(.right)
        expect(nav.area == .sessions, "with the detail pane showing ⇧⌘L does not move into it (decided 2026-12-16)")
        nav.toggleArtifacts()
        nav.moveArea(.right)
        expect(nav.area == .detail && nav.column.showsArtifacts, "the Artifacts panel is still one stop right of the list")
        nav.moveArea(.left)
        expect(nav.area == .sessions, "⇧⌘H goes back")
        nav.toggleArtifacts()
        nav.toggleColumn()
        nav.moveArea(.right)
        expect(nav.area == .sessions, "closed, ⇧⌘L stops at the list")
        nav.focus(.detail)
        expect(nav.area == .sessions, "and nothing else puts the keys in a closed column")
        nav.moveArea(.left)
        expect(nav.area != .detail, "⇧⌘H still goes left")
        nav.toggleColumn()
        nav.focus(.detail)
        expect(nav.area == .detail, "reopened, it takes the keys again")
    }

    private static func closingTheColumnUnderTheKeysReturnsThemToTheList() {
        let nav = navigator()
        nav.focus(.detail)
        nav.toggleColumn()
        expect(nav.area == .sessions && !nav.column.isOpen, "closing it with the keys in it hands them to the list")
        nav.toggleColumn()
        nav.focus(.detail)
        nav.toggleArtifacts()
        expect(nav.area == .detail && nav.column.showsArtifacts, "switching its panel keeps the keys in it")
    }

    private static func theMessageFieldIsOnlyInTheDetailPane() {
        let nav = navigator()
        expect(nav.handle(key("i")) == .focusCompose && nav.area == .compose, "i enters the field on the pane")
        nav.toggleArtifacts()
        expect(nav.area != .compose && nav.column.showsArtifacts, "the Artifacts panel has no field: it gives the keys back")
        expect(nav.handle(key("i")) == .none && !nav.enterCompose(), "i does nothing while Artifacts show")
        nav.moveArea(.right)
        expect(nav.handle(key("i")) == .none && nav.area == .detail, "nor in the panel")
        nav.toggleArtifacts()
        nav.toggleColumn()
        expect(!nav.enterCompose(), "nor with the column closed")
    }

    private static func theArtifactsListKeysMoveOpenAndAskForActions() {
        let nav = navigator()
        nav.toggleArtifacts()
        nav.moveArea(.right)
        expect(nav.artifactCursor == "a1", "the cursor starts on the first artifact")
        _ = nav.handle(key("j"))
        expect(nav.artifactCursor == "a2", "j moves down")
        _ = nav.handle(key("G"))
        expect(nav.artifactCursor == "a3", "G goes to the last")
        _ = nav.handle(key("j"))
        expect(nav.artifactCursor == "a1", "and j past it wraps, as the dock's list does")
        _ = nav.handle(key("k"))
        expect(nav.artifactCursor == "a3", "k wraps back")
        _ = nav.handle(key("g"))
        _ = nav.handle(key("g"))
        expect(nav.artifactCursor == "a1", "gg goes to the first")
        expect(nav.handle(key("o", keyCode: 31)) == .artifactAction(.openExternal, "a1"), "o opens the row in its external app")
        expect(nav.handle(key("y", keyCode: 16)) == .artifactAction(.copyID, "a1"), "y copies its ID")
        expect(nav.handle(key("Y", [.shift], keyCode: 16)) == .artifactAction(.copyPath, "a1"), "Y copies its path")
        _ = nav.handle(key("j"))
        expect(nav.handle(enter) == .none && nav.column.viewerArtifactID == "a2" && nav.area == .detail, "Return opens the cursor's artifact in the viewer")
        let empty = navigator(artifacts: [])
        empty.toggleArtifacts()
        empty.moveArea(.right)
        expect(empty.artifactCursor == nil && empty.handle(enter) == .none && empty.handle(key("y", keyCode: 16)) == .none && empty.handle(key("j")) == .none, "an empty list has nothing to move or open")
    }

    private static func theViewerKeysScrollAndStepBack() {
        let nav = navigator()
        nav.openArtifact("a1")
        let before = nav.viewerScroll
        _ = nav.handle(key("j"))
        expect(nav.viewerScroll != before && nav.viewerScroll?.step == .lines(1), "j scrolls the viewer a line")
        _ = nav.handle(key("G"))
        expect(nav.viewerScroll?.step == .bottom, "G scrolls to the bottom")
        expect(nav.paneScroll == nil, "and the pane's own scroll is untouched")
        expect(nav.handle(key("Y", [.shift], keyCode: 16)) == .artifactAction(.copyPath, "a1"), "Y copies the open artifact's path")
        expect(nav.handle(key("r", keyCode: 15)) == .artifactAction(.refresh, "a1"), "r asks to load it again")
        nav.reloadViewer()
        expect(nav.viewerReloadNonce == 1, "which bumps the nonce the viewer reloads on")
        expect(nav.handle(key("h", keyCode: 4)) == .none && nav.column.route == .list, "h steps back to the list, as in the dock's viewer")
    }

    private static func theArtifactsListFollowsTheCursorSession() {
        let nav = navigator(artifacts: ["a1", "a2"])
        nav.toggleArtifacts()
        nav.moveArea(.right)
        _ = nav.handle(key("j"))
        nav.update(artifacts: ["a1", "a2", "a9"])
        expect(nav.artifactCursor == "a2", "a list that still has the cursor's row keeps it there")
        nav.update(artifacts: ["b1", "b2"])
        expect(nav.artifactCursor == "b1", "the cursor moved to another group: it lands on the first of its artifacts")
        nav.update(artifacts: [])
        expect(nav.artifactCursor == nil, "a group with none leaves no cursor")
    }

    private static func theStoreListsTheWholeGroupAndFindsTheViewersArtifact() {
        func artifact(_ id: String, _ day: String) -> ArtifactReference {
            ArtifactReference(kind: "html", path: "/tmp/\(id).html", label: id, sessionID: "m", projectID: "p", addedAt: "2026-04-\(day)T10:00:00Z", id: id, sessionIDs: ["m"])
        }
        let many = (1...8).map { artifact("a\($0)", "0\($0)") }
        let session = TrackerSession(id: "m", title: "m", repoIdentity: "/p", repoName: "P", agent: "claude", role: "master", state: "idle", artifacts: many)
        let result = DashboardPaneArtifacts.make(sessions: [session], projectNames: [:], fallbackProjectName: "P")
        expect(result.rows.count == 5 && result.listed.count == 8, "the section shows five, the panel lists all eight")
        expect(result.listed.map(\.id) == (1...8).reversed().map { "a\($0)" }, "newest first, the section's order")
        expect(DashboardPaneArtifacts.none.listed.isEmpty, "none lists none")
    }

    private static func aClosedColumnLeavesItsRoomToTheListAndTheSidebarShowsSooner() {
        typealias G = DashboardPageGeometry
        let open = G.listWidth(pageWidth: 1962, sidebarShown: true)
        let closed = G.listWidth(pageWidth: 1962, sidebarShown: true, columnShown: false)
        expect(closed == open + G.paneWidth + G.columnGap, "the list takes the column and the gap beside it")
        expect(G.listWidth(pageWidth: 1962, sidebarShown: true, columnShown: true) == open, "an open column is as it was")
        expect(G.minPageWidthWithSidebar(columnShown: false) == G.minPageWidthWithSidebar - G.paneWidth - G.columnGap, "the sidebar's page threshold drops by the column")
        let threshold = DashboardSidebarVisibility.minPageWidth(columnShown: false)
        expect(DashboardSidebarVisibility.shows(pageWidth: threshold, columnShown: false) && !DashboardSidebarVisibility.shows(pageWidth: threshold - 1, columnShown: false), "the sidebar shows from it")
        expect(G.listWidth(pageWidth: threshold, sidebarShown: true, columnShown: false) == G.minListWidth, "which leaves the list its minimum")
        expect(!DashboardSidebarVisibility.shows(pageWidth: threshold), "an open column still needs the wider page")
        // The narrow-list rules hold for the wider list: the group's right column shows from its own minimum, whatever the page's other parts.
        let minimum = G.groupColumnMinListWidth
        expect(G.groupColumnShown(listWidth: G.listWidth(pageWidth: 1050, sidebarShown: false, columnShown: false)) == (1050 - 40 >= minimum), "the column's rule reads the list's width")
        expect(G.workerLogWidth(listWidth: closed, columnPresent: true) >= G.workerLogFloor && G.masterMessageWidth(listWidth: closed, timeShown: true) >= G.masterMessageFloor, "the text columns keep their floors in the wider list")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardColumnTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
