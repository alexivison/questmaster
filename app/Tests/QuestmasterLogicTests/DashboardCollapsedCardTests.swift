import Foundation
import QuestmasterCore

/// The Battle Report's collapsed card (decided 2026-12-21, the user's design `Collapsed Dashboard List Item`): one list-wide form (`DashboardCardForm`) kept across launches, and the cards switched by themselves (`DashboardCardForms`, decided 2026-12-23),
/// the layout it asks of `DashboardGroupColumns` (the right column beside the master's message, the workers alone under it) and the geometry of the workers' items
/// (`DashboardCollapsedItems`), whose numbers are measured on the design's SVG.
struct DashboardCollapsedCardTests {
    static func run() {
        theFormIsOneSwitchWithItsTooltipAndMessageLimit()
        thePreferenceKeepsTheFormAndDefaultsToExpanded()
        theStoreSwitchesAndSaves()
        expandedIsTheLayoutThatWasThere()
        theColumnStandsBesideTheMasterWhateverTheWorkers()
        theWorkersTakeTheWholeWidthUnderTheMaster()
        theMasterKeepsTheColumnsRoomWhenItIsEmpty()
        aNarrowListDropsTheColumnButKeepsTheItems()
        hiddenContentCountsAsNoneInACollapsedCard()
        theItemsMatchTheDesignsMeasures()
        theItemsFlowAndWrap()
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
        expect(DashboardCardForm.collapsed.masterLineLimit == 6, "a collapsed master's message takes six lines, as the design draws on every card")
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
                expect(!old.rightBesideMaster, "an expanded card's column is under the master, never beside its message")
            }
        }
    }

    /// The design: the column (pull requests, then artifacts) stands beside the master's message, with or without workers, and the artifacts are lines, never the grid.
    private static func theColumnStandsBesideTheMasterWhateverTheWorkers() {
        for workers in [0, 1, 8] {
            let c = columns(workers, 5, 3)
            expect(c.rightPullRequests && c.rightArtifacts && c.rightBesideMaster, "\(workers) workers: the pull requests and the artifacts stand in the column beside the master's message")
            expect(c.artifactLayout == .column && c.artifactGridColumns == 0 && c.shownArtifacts == 3 && c.hiddenArtifacts == 0, "\(workers) workers: the artifacts are lines of the column")
        }
        let many = columns(0, 5, 9)
        expect(many.artifactLayout == .column && many.shownArtifacts == 3 && many.hiddenArtifacts == 6 && many.artifactCells == 4, "no workers, nine artifacts: three and a +6, as the column beside workers is")
        expect(columns(0, 0, 4).rightBesideMaster && !columns(0, 0, 4).rightPullRequests, "artifacts alone make a column too")
        expect(columns(8, 5, 0).rightPullRequests && !columns(8, 5, 0).rightArtifacts, "pull requests alone make a column too")
        expect(!columns(8, 0, 0).hasRight && !columns(8, 0, 0).rightBesideMaster, "nothing to list: no column")
    }

    /// The workers are the only thing under the master: no room is kept for a column beside them.
    private static func theWorkersTakeTheWholeWidthUnderTheMaster() {
        let withColumn = columns(8, 5, 3)
        expect(withColumn.left == .workers && withColumn.hasLower, "workers stand under the master")
        expect(!withColumn.hasColumnRoom && !withColumn.reservesColumnRoom, "and take the card's width: the column stands beside the message, not beside them")
        let noColumn = columns(3, 0, 0)
        expect(noColumn.left == .workers && !noColumn.hasColumnRoom && !noColumn.reservesColumnRoom, "with nothing for the column the workers keep no room empty either (an expanded card does)")
        expect(columns(3, 0, 0, form: .expanded).reservesColumnRoom, "the expanded card still does")
        for (pulls, artifacts) in [(0, 0), (2, 0), (5, 5), (0, 9)] {
            let alone = columns(0, pulls, artifacts)
            expect(!alone.hasLower && alone.left == .nothing, "no workers, \(pulls) pull requests, \(artifacts) artifacts: nothing stands under the master, the card is its row")
        }
    }

    /// The design wraps the master's message at one width on every card: a wide list keeps the column's room beside it when the group has nothing for the column.
    private static func theMasterKeepsTheColumnsRoomWhenItIsEmpty() {
        for workers in [0, 3] {
            let empty = columns(workers, 0, 0)
            expect(empty.masterReservesColumnRoom && empty.hasMasterColumnRoom && !empty.rightBesideMaster && !empty.hasRight, "\(workers) workers and nothing for the column: its room stays empty beside the message")
            expect(columns(workers, 2, 0).hasMasterColumnRoom && !columns(workers, 2, 0).masterReservesColumnRoom, "\(workers) workers and a pull request: the column stands there, nothing is only reserved")
            expect(!columns(workers, 0, 0, shown: false).hasMasterColumnRoom, "a narrow list has no column and keeps no room")
            expect(!columns(workers, 5, 5, content: []).hasMasterColumnRoom, "with both kinds hidden the message takes the width")
            expect(columns(workers, 5, 5, content: [.artifacts]).hasMasterColumnRoom && columns(workers, 0, 0, content: [.artifacts]).masterReservesColumnRoom, "one kind shown keeps the room")
            expect(!columns(workers, 0, 0, form: .expanded).masterReservesColumnRoom, "an expanded card keeps none beside its master")
        }
    }

    private static func aNarrowListDropsTheColumnButKeepsTheItems() {
        let narrow = columns(8, 5, 5, shown: false)
        expect(!narrow.hasRight && !narrow.rightBesideMaster && narrow.shownArtifacts == 0, "a narrow list has no column and lists no artifacts")
        expect(narrow.left == .workers && narrow.hasLower, "the workers still stand, as items")
        expect(narrow.showsPullRequestChips, "and the chips stand in for the pull requests")
        expect(!columns(0, 5, 5, shown: false).hasLower, "no workers in a narrow list: the master's row alone")
    }

    private static func hiddenContentCountsAsNoneInACollapsedCard() {
        let noPulls = columns(8, 5, 3, content: [.artifacts])
        expect(!noPulls.rightPullRequests && noPulls.rightArtifacts && noPulls.rightBesideMaster, "pull requests hidden: the artifacts stand alone beside the message")
        let neither = columns(8, 5, 3, content: [])
        expect(!neither.hasRight && !neither.rightBesideMaster && neither.left == .workers && !neither.hasColumnRoom, "both hidden: the master's row and the items, no column")
    }

    /// Measured on the design's SVG (1200 wide): the portrait is 40, the frame 5 round it (50 high, pitch 50), the text column starts 5 after the portrait and is 144.83 wide
    /// (the model, the dot and the effort at 11pt: 15 + 5 characters of 6.6, and the dot with 5 each side), the frames 209.83 apart: 5 to a row.
    private static func theItemsMatchTheDesignsMeasures() {
        typealias I = DashboardCollapsedItems
        expect(I.portrait == 40 && I.padding == 5 && I.portraitToText == 5 && I.gap == 10, "the portrait, the padding, the gap to the text and the gap between items")
        let runtime = I.runtimeWidth(partWidths: [15 * 6.6, 5 * 6.6])
        expect(abs(runtime - 144.8) < 0.05, "model-model-1-2 • xhigh is the design's 144.8, got \(runtime)")
        expect(I.runtimeWidth(partWidths: [99]) == 99 && I.runtimeWidth(partWidths: []) == 0, "a lone part has no dot")
        expect(I.textWidth(widestRuntime: runtime) == 145, "the column is the floor when the line is shorter, which the design's is, rounded")
        expect(I.textWidth(widestRuntime: 100) == 145 && I.textWidth(widestRuntime: 170) == 170 && I.textWidth(widestRuntime: 500) == 200, "the floor, the widest line, and the ceiling")
        expect(I.itemWidth(textWidth: 145) == 200, "a frame is 200 wide: padding, portrait, gap, text, padding (the design's 199.83)")
        expect(I.itemWidth(textWidth: 145) + I.gap == 210, "and the frames are 210 apart (the design's 209.83)")
        expect(I.areaWidth(listWidth: 1200) == 1190, "the frames flow across the card's width less the inset each side")
    }

    private static func theItemsFlowAndWrap() {
        typealias I = DashboardCollapsedItems
        let width = I.itemWidth(textWidth: 145)
        expect(I.columns(areaWidth: I.areaWidth(listWidth: 1200), itemWidth: width) == 5, "five to a row at the design's 1200")
        expect(I.columns(areaWidth: I.areaWidth(listWidth: 1122), itemWidth: width) == 5, "and at the 1122 list")
        expect(I.columns(areaWidth: I.areaWidth(listWidth: 1002), itemWidth: width) == 4, "four at 1002")
        expect(I.columns(areaWidth: I.areaWidth(listWidth: 700), itemWidth: width) == 3, "three at 700")
        expect(I.columns(areaWidth: 1040, itemWidth: width) == 5 && I.columns(areaWidth: 1039, itemWidth: width) == 4, "a row takes a frame only while its gap and frame fit: five frames and four gaps are 1040")
        expect(I.columns(areaWidth: 100, itemWidth: width) == 1, "a card narrower than a frame still draws one to a row")
        expect(I.rows(count: 8, columns: 5) == [[0, 1, 2, 3, 4], [5, 6, 7]], "eight workers are two rows, filled row by row, as the design's")
        expect(I.rows(count: 3, columns: 5) == [[0, 1, 2]] && I.rows(count: 0, columns: 5).isEmpty, "fewer fill one row, none draw none")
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
        expect(DashboardCardForm.expanded.cardSwitchTitle == "Collapse card" && DashboardCardForm.collapsed.cardSwitchTitle == "Expand card", "the chevron's tooltip says what a click does")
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
        expect(intents.count == 1, "a click on a chevron scrolls nothing: the card is under the pointer")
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
