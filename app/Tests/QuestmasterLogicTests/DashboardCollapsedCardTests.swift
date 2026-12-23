import Foundation
import QuestmasterCore

/// The Battle Report's collapsed card (decided 2026-12-21; the v2 design, 2026-12-23): one list-wide form (`DashboardCardForm`) kept across launches, and the cards switched by themselves (`DashboardCardForms`, decided 2026-12-23),
/// the layout it asks of `DashboardGroupColumns` (the workers as items and the right column beside them) and the geometry of the master's block and bubble
/// (`DashboardCollapsedMaster`) and the workers' items (`DashboardCollapsedItems`), whose numbers are measured on the v2 design's SVG.
struct DashboardCollapsedCardTests {
    static func run() {
        theFormIsOneSwitchWithItsTooltipAndMessageLimit()
        thePreferenceKeepsTheFormAndDefaultsToExpanded()
        theStoreSwitchesAndSaves()
        expandedIsTheLayoutThatWasThere()
        theColumnStandsBesideTheWorkersOrTheirRoom()
        noRoomIsKeptForTheColumn()
        aNarrowListDropsTheColumnButKeepsTheItems()
        hiddenContentCountsAsNoneInACollapsedCard()
        theItemsMatchTheDesignsMeasures()
        theItemsStandInThreeColumnsWhileTheColumnKeepsItsFloor()
        theMastersBlockMatchesTheDesign()
        theBubbleGoesUnderTheBlockWhenNarrow()
        theHeightSignatureFollowsTheForm()
        aCardTakesItsOwnChoiceElseTheListsForm()
        theListWideSwitchClearsTheCardsChoices()
        theKeySwitchesTheCardOfTheCursorsRow()
        theKeyBringsTheSwitchedCardIntoView()
        theKeyDoesNothingFromTheSidebarOrThePane()
        aGoneMastersChoiceDrops()
        theHeightSignatureTakesEachCardsForm()
        print("DashboardCollapsedCardTests: all tests passed")
    }

    private static let collapsed = DashboardCardForm.collapsed

    private static func columns(
        _ workers: Int, _ pulls: Int, _ artifacts: Int, shown: Bool = true, content: Set<DashboardCardContent> = DashboardCardContent.all, form: DashboardCardForm = .collapsed
    ) -> DashboardGroupColumns {
        DashboardGroupColumns(workerCount: workers, pullRequestCount: pulls, artifactCount: artifacts, columnShown: shown, shown: content, form: form)
    }

    private static func theFormIsOneSwitchWithItsTooltipAndMessageLimit() {
        expect(DashboardCardForm.allCases == [.expanded, .collapsed], "two forms, expanded first")
        expect(DashboardCardForm.expanded.toggled == .collapsed && DashboardCardForm.collapsed.toggled == .expanded, "a click changes to the other")
        expect(!DashboardCardForm.expanded.isCollapsed && DashboardCardForm.collapsed.isCollapsed, "collapsed is the one that says so")
        expect(DashboardCardForm.expanded.switchTitle == "Collapse cards" && DashboardCardForm.collapsed.switchTitle == "Expand cards", "the tooltip says what a click does")
        expect(DashboardCardForm.expanded.masterLineLimit == DashboardModel.masterLineLimit, "an expanded master keeps its message's lines")
        expect(DashboardCardForm.collapsed.masterLineLimit == 5, "a collapsed master's message takes five lines, as the design's bubbles do")
        expect(DashboardCardForm.iconName == "view-card-collapse", "the switch's icon")
    }

    private static func thePreferenceKeepsTheFormAndDefaultsToExpanded() {
        let suite = "questmaster.dashboard-card-form-tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            fail("test preferences should be available")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        expect(DashboardCardFormPreference.load(in: defaults) == .expanded, "the cards are expanded until the user collapses them")
        DashboardCardFormPreference.save(.collapsed, in: defaults)
        expect(DashboardCardFormPreference.load(in: defaults) == .collapsed, "the collapsed form is kept")
        DashboardCardFormPreference.save(.expanded, in: defaults)
        expect(DashboardCardFormPreference.load(in: defaults) == .expanded, "and the expanded one")
        expect(DashboardCardFormPreference.collapsedKey == "Questmaster.DashboardCardsCollapsed", "under its own key")
    }

    private static func theStoreSwitchesAndSaves() {
        var saved: [DashboardCardForm] = []
        let store = DashboardStore(cardForm: .collapsed, saveCardForm: { saved.append($0) })
        expect(store.cardForm == .collapsed, "the store starts from the kept form")
        store.toggleCardForm()
        expect(store.cardForm == .expanded && saved == [.expanded], "a click expands the cards and saves")
        store.toggleCardForm()
        expect(store.cardForm == .collapsed && saved == [.expanded, .collapsed], "and collapses them again")
        expect(DashboardStore().cardForm == .expanded, "a store with no kept form shows the expanded cards")
        let withMenu = DashboardStore()
        withMenu.toggleViewMenu()
        withMenu.toggleCardForm()
        expect(withMenu.viewMenu.isOpen, "the switch is its own button: it leaves an open menu open")
    }

    /// The form's default is the layout every card had before it.
    private static func expandedIsTheLayoutThatWasThere() {
        for (workers, pulls, artifacts) in [(0, 0, 0), (0, 2, 0), (0, 5, 5), (0, 0, 9), (1, 0, 0), (2, 3, 0), (4, 5, 9)] {
            for shown in [true, false] {
                let old = DashboardGroupColumns(workerCount: workers, pullRequestCount: pulls, artifactCount: artifacts, columnShown: shown)
                expect(old == columns(workers, pulls, artifacts, shown: shown, form: .expanded), "the expanded form changes nothing for \(workers), \(pulls), \(artifacts), column shown \(shown)")
            }
        }
    }

    /// The design: the column (pull requests, then artifacts) stands beside the workers, at the same place with none, and the artifacts are lines, never the grid.
    private static func theColumnStandsBesideTheWorkersOrTheirRoom() {
        for workers in [0, 1, 8] {
            let c = columns(workers, 5, 3)
            expect(c.rightPullRequests && c.rightArtifacts && c.hasRight && c.hasLower, "\(workers) workers: the pull requests and the artifacts stand in the column under the master")
            expect(c.left == (workers == 0 ? .nothing : .workers), "\(workers) workers: only workers stand at the left")
            expect(c.artifactLayout == .column && c.artifactGridColumns == 0 && c.shownArtifacts == 3 && c.hiddenArtifacts == 0, "\(workers) workers: the artifacts are lines of the column")
        }
        let many = columns(0, 5, 9)
        expect(many.artifactLayout == .column && many.shownArtifacts == 3 && many.hiddenArtifacts == 6 && many.artifactCells == 4, "no workers, nine artifacts: three and a +6, as the column beside workers is")
        expect(columns(0, 0, 4).hasRight && !columns(0, 0, 4).rightPullRequests, "artifacts alone make a column too")
        expect(columns(8, 5, 0).rightPullRequests && !columns(8, 5, 0).rightArtifacts, "pull requests alone make a column too")
        expect(!columns(8, 0, 0).hasRight && columns(8, 0, 0).hasLower, "nothing to list: no column, the workers alone")
        expect(!columns(0, 0, 0).hasLower, "nothing to list and no workers: the card is its master's row")
    }

    /// The master's message takes the card's width, so nothing is kept empty for a column the group has nothing for (an expanded card keeps it beside its workers).
    private static func noRoomIsKeptForTheColumn() {
        for (pulls, artifacts) in [(0, 0), (5, 3)] {
            let c = columns(8, pulls, artifacts)
            expect(!c.hasColumnRoom && !c.reservesColumnRoom, "\(pulls) pull requests, \(artifacts) artifacts: a collapsed card reserves nothing")
        }
        expect(columns(3, 0, 0, form: .expanded).reservesColumnRoom, "the expanded card still does")
    }

    private static func aNarrowListDropsTheColumnButKeepsTheItems() {
        let narrow = columns(8, 5, 5, shown: false)
        expect(!narrow.hasRight && narrow.shownArtifacts == 0, "a narrow list has no column and lists no artifacts")
        expect(narrow.left == .workers && narrow.hasLower, "the workers still stand, as items")
        expect(narrow.showsPullRequestChips, "and the chips stand in for the pull requests")
        expect(!columns(0, 5, 5, shown: false).hasLower, "no workers in a narrow list: the master's row alone")
    }

    private static func hiddenContentCountsAsNoneInACollapsedCard() {
        let noPulls = columns(8, 5, 3, content: [.artifacts])
        expect(!noPulls.rightPullRequests && noPulls.rightArtifacts, "pull requests hidden: the artifacts stand alone in the column")
        let neither = columns(8, 5, 3, content: [])
        expect(!neither.hasRight && neither.left == .workers && !neither.hasColumnRoom, "both hidden: the master's row and the items, no column")
    }

    /// Measured on the v2 design's SVG (1200 wide): the portrait is 40, the frame 5 round it (50 high, pitch 50) and 10 from the card's edge, the text column starts 5 after the
    /// portrait and is 155 wide (the health bar), the frames 210 apart in three columns, and the pull request lines' boxes start at 650.
    private static func theItemsMatchTheDesignsMeasures() {
        typealias I = DashboardCollapsedItems
        expect(I.portrait == 40 && I.padding == 5 && I.portraitToText == 5 && I.inset == 10, "the portrait, the padding, the gap to the text and the inset")
        expect(I.textWidth == 155 && I.titleToTime == 10 && I.dotGap == 5, "the text column is the design's health bar")
        expect(I.itemWidth == 210, "a frame is 210 wide whatever it says, the design's pitch: padding, portrait, gap, text, padding")
        expect(I.sideColumnX(columns: 3) == 650, "the right column starts 10 after the three frames, at the design's 650")
        expect(I.sideColumnWidth(listWidth: 1200, columns: 3) == 540, "and runs to the card's padding, at 1190")
        expect(I.sideColumnX(columns: 2) == 440, "and follows the columns")
    }

    private static func theItemsStandInThreeColumnsWhileTheColumnKeepsItsFloor() {
        typealias I = DashboardCollapsedItems
        expect(I.maxColumns == 3 && I.sideColumnFloor == 300, "three columns, and the right column's floor")
        func beside(_ list: Double) -> Int { I.columns(listWidth: list, besideColumn: true) }
        func alone(_ list: Double) -> Int { I.columns(listWidth: list, besideColumn: false) }
        expect(beside(2000) == 3 && beside(1200) == 3 && beside(1002) == 3, "three at the design's width and the page's")
        expect(beside(960) == 3 && beside(959) == 2, "the third frame only while the column keeps 300")
        expect(beside(DashboardPageGeometry.groupColumnMinListWidth) == 2, "two at the narrowest list with the column")
        expect(alone(650) == 3 && alone(649) == 2 && alone(440) == 2 && alone(439) == 1, "with no column the frames take the card less its inset each side")
        expect(alone(100) == 1, "a card narrower than a frame still draws one to a row")
        expect(I.rows(count: 8, columns: 3) == [[0, 1, 2], [3, 4, 5], [6, 7]], "eight workers are three rows, filled row by row, as the design's")
        expect(I.rows(count: 1, columns: 3) == [[0]] && I.rows(count: 0, columns: 3).isEmpty, "one fills one, none draw none")
    }

    /// The design: a 50 portrait, 10 to a text column as wide as its health bar (190), the bubble 10 after the block, at 270 in the card.
    private static func theMastersBlockMatchesTheDesign() {
        typealias M = DashboardCollapsedMaster
        expect(M.portrait == 50 && M.portraitToText == 10 && M.textWidth == 190 && M.blockWidth == 250 && M.bubbleGap == 10, "the block and its gap to the bubble")
        expect(10 + M.blockWidth + M.bubbleGap == 270, "the bubble's left edge is the design's 270")
    }

    private static func theBubbleGoesUnderTheBlockWhenNarrow() {
        typealias M = DashboardCollapsedMaster
        expect(M.bubbleMinWidth == 300, "the bubble's floor")
        expect(M.bubbleBesideBlock(listWidth: 1200) && M.bubbleBesideBlock(listWidth: 805), "beside at the design's width and the narrowest list with the column")
        expect(M.bubbleBesideBlock(listWidth: 580) && !M.bubbleBesideBlock(listWidth: 579), "beside while the card leaves it 300: 580 less 280")
    }

    private static func theHeightSignatureFollowsTheForm() {
        let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working")
        let worker = TrackerSession(id: "m1-a", title: "w", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1")
        let page = DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master, worker])], pullRequests: [], workerLines: [:])
        let expanded = page.heightSignature()
        expect(expanded == page.heightSignature(forms: DashboardCardForms(listWide: .expanded)), "the default is expanded")
        let collapsedSignature = page.heightSignature(forms: DashboardCardForms(listWide: collapsed))
        expect(expanded != collapsedSignature && expanded[0].form == .expanded && collapsedSignature[0].form == .collapsed, "the form is part of the signature")
        expect(DashboardHeightMotion.animates(from: expanded, to: collapsedSignature) && DashboardHeightMotion.animates(from: collapsedSignature, to: expanded), "so switching animates every card's height, both ways")
        expect(collapsedSignature[0].rows.allSatisfy { $0.lines == 0 || $0.id == "m1" }, "a collapsed worker draws no log lines, so they count for nothing")
    }

    // MARK: - One card by itself

    private static func key(_ character: String?, keyCode: UInt16 = 0) -> Keymap.KeyPress {
        Keymap.KeyPress(keyCode: keyCode, character: character, modifiers: [])
    }

    private static func session(_ id: String, of parent: String = "") -> TrackerSession {
        TrackerSession(id: id, title: id, repoName: "A", agent: "claude", role: parent.isEmpty ? "master" : "worker", state: "working", parentID: parent)
    }

    private static func sync(_ store: DashboardStore, _ sessions: [TrackerSession], isVisible: Bool = true) {
        let project = TrackerProject(id: "r", name: "A", path: "/r")
        _ = store.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: sessions)], projects: [project], isVisible: isVisible)
    }

    /// A page of two masters, m1 with workers w1 and w2, and m2 with none; the cursor is on m1.
    private static func store(_ form: DashboardCardForm = .expanded, save: @escaping (DashboardCardForm) -> Void = { _ in }) -> DashboardStore {
        let store = DashboardStore(cardForm: form, saveCardForm: save)
        sync(store, [session("m1"), session("w1", of: "m1"), session("w2", of: "m1"), session("m2")])
        return store
    }

    private static func aCardTakesItsOwnChoiceElseTheListsForm() {
        for form in DashboardCardForm.allCases {
            var forms = DashboardCardForms(listWide: form)
            expect(forms.form(of: "m1") == form && forms.form(of: "m2") == form, "\(form): every card takes the list's form")
            forms.toggle("m1")
            expect(forms.form(of: "m1") == form.toggled && forms.form(of: "m2") == form && forms.listWide == form, "\(form): one card switched, its neighbour and the list are as they were")
            forms.toggle("m1")
            expect(forms == DashboardCardForms(listWide: form), "\(form): switched back it is a card with no choice")
        }
    }

    private static func theListWideSwitchClearsTheCardsChoices() {
        var saved: [DashboardCardForm] = []
        let store = store(save: { saved.append($0) })
        store.toggleCardForm(of: "m1")
        expect(store.cardForms.form(of: "m1") == .collapsed && store.cardForms.form(of: "m2") == .expanded, "one card collapses alone")
        expect(saved.isEmpty && store.cardForm == .expanded, "and nothing is saved: the list's form did not change")
        store.toggleCardForm()
        expect(store.cardForms == DashboardCardForms(listWide: .collapsed), "the list-wide switch collapses every card and clears the choice")
        store.toggleCardForm()
        expect(store.cardForms.form(of: "m1") == .expanded && saved == [.collapsed, .expanded], "so the next press expands that card too")
    }

    private static func theKeySwitchesTheCardOfTheCursorsRow() {
        let store = store()
        expect(store.navigator.handle(key("c")) == .toggleCardForm("m1"), "c on a master asks for its own card")
        expect(store.handle(key("c")) == .none && store.cardForms.form(of: "m1") == .collapsed, "and the store switches it, leaving nothing for the App")
        store.navigator.select("w2")
        expect(store.handle(key("c")) == .none && store.cardForms.form(of: "m1") == .expanded, "c on a worker switches its master's card")
        expect(store.cardForms.form(of: "w2") == .expanded && store.cardForms.form(of: "m2") == .expanded, "and no other")
        expect(store.navigator.cursorID == "w2" && store.navigator.shownID == "w2", "the cursor stays on the worker's row, and the pane on its session")
        _ = store.handle(key("c"))
        expect(store.navigator.cursorID == "w2", "in both forms")
        _ = store.handle(key("j"))
        expect(store.navigator.cursorID == "m2", "the workers are the same stops in a collapsed card: j leaves the last for the next master")
        _ = store.handle(key("c"))
        expect(store.cardForms.form(of: "m2") == .collapsed, "a master with no workers has a card to collapse too")
        let empty = DashboardStore()
        expect(empty.navigator.handle(key("c")) == .none, "with no rows c does nothing")
    }

    /// A card that changes height under the cursor may carry its row out of the viewport, so the key shows the card, as a filter does.
    private static func theKeyBringsTheSwitchedCardIntoView() {
        let store = store()
        store.navigator.select("w1")
        var intents: [DashboardScrollIntent] = []
        store.navigator.onScrollAnchor = { intents.append($0) }
        _ = store.handle(key("c"))
        expect(intents == [.revealGroup(first: "m1", last: "w2")], "the key brings the whole card into view, got \(intents)")
        store.toggleCardForm(of: "m2")
        expect(intents.count == 1, "switching a card without the key scrolls nothing")
    }

    private static func theKeyDoesNothingFromTheSidebarOrThePane() {
        let store = store()
        store.navigator.focus(.sidebar)
        expect(store.navigator.area == .sidebar, "the sidebar has the keys")
        expect(store.handle(key("c")) == .none && store.cardForms == DashboardCardForms(), "c does nothing there")
        store.navigator.focus(.detail)
        expect(store.navigator.area == .detail, "the pane has the keys")
        expect(store.handle(key("c")) == .none && store.cardForms == DashboardCardForms(), "nor there")
    }

    private static func aGoneMastersChoiceDrops() {
        let store = store()
        store.toggleCardForm(of: "m1")
        store.toggleCardForm(of: "m2")
        sync(store, [session("m1"), session("m2")], isVisible: false)
        expect(store.cardForms.form(of: "m1") == .collapsed && store.cardForms.form(of: "m2") == .collapsed, "the choices outlive the page being hidden and a card losing its workers")
        sync(store, [session("m2")])
        expect(store.cardForms.form(of: "m2") == .collapsed, "a master still there keeps its choice")
        sync(store, [session("m1"), session("m2")])
        expect(store.cardForms.form(of: "m1") == .expanded, "one that went and came back starts from the list's form")
    }

    private static func theHeightSignatureTakesEachCardsForm() {
        let store = store()
        let before = store.page.heightSignature(forms: store.cardForms)
        store.toggleCardForm(of: "m1")
        let after = store.page.heightSignature(forms: store.cardForms)
        expect(after.map(\.form) == [.collapsed, .expanded], "each card's key holds its own form")
        expect(DashboardHeightMotion.animates(from: before, to: after) && before[1] == after[1], "so one card's switch animates, and its neighbour's height is unchanged")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("DashboardCollapsedCardTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
