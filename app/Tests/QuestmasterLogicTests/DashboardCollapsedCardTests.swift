import Foundation
import QuestmasterCore
import Testing

/// The Battle Report's collapsed card (decided 2026-12-21; the v2 design, 2026-12-23): one list-wide form (`DashboardCardForm`) kept across launches, and the cards switched by themselves (`DashboardCardForms`, decided 2026-12-23),
/// and the geometry of the master's block and bubble
/// (`DashboardMasterBlock`) and the workers' items (`DashboardCollapsedItems`), whose numbers are measured on the v2 design's SVG.
/// On the main actor: a `DashboardStore` rebuilds on the main queue, and a test holds that queue until it is done.
@MainActor
struct DashboardCollapsedCardTests {
    private static let collapsed = DashboardCardForm.collapsed

    @Test static func theFormIsOneSwitchWithItsTooltipAndMessageLimit() {
        expect(DashboardCardForm.allCases == [.expanded, .collapsed], "two forms, expanded first")
        expect(DashboardCardForm.expanded.toggled == .collapsed && DashboardCardForm.collapsed.toggled == .expanded, "a click changes to the other")
        expect(!DashboardCardForm.expanded.isCollapsed && DashboardCardForm.collapsed.isCollapsed, "collapsed is the one that says so")
        expect(DashboardCardForm.expanded.switchTitle == "Collapse cards" && DashboardCardForm.collapsed.switchTitle == "Expand cards", "the tooltip says what a click does")
        expect(DashboardModel.masterLineLimit == 5, "a master's message takes five lines in either form, as the design's bubbles do")
        expect(DashboardCardForm.iconName == "view-card-collapse", "the switch's icon")
    }

    @Test static func thePreferenceKeepsTheFormAndDefaultsToExpanded() {
        let suite = "questmaster.dashboard-card-form-tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return fail("test preferences should be available")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        expect(DashboardCardFormPreference.load(in: defaults) == .expanded, "the cards are expanded until the user collapses them")
        DashboardCardFormPreference.save(.collapsed, in: defaults)
        expect(DashboardCardFormPreference.load(in: defaults) == .collapsed, "the collapsed form is kept")
        DashboardCardFormPreference.save(.expanded, in: defaults)
        expect(DashboardCardFormPreference.load(in: defaults) == .expanded, "and the expanded one")
        expect(DashboardCardFormPreference.collapsedKey == "Questmaster.DashboardCardsCollapsed", "under its own key")
    }

    @Test static func theStoreSwitchesAndSaves() {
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

    /// Measured on the v2 design's SVG (1200 wide): the portrait is 40, the frame 5 round it (50 high, pitch 50), the text column starts 5 after the
    /// portrait. The frames start 65 in and share their room (decided 2026-12-24, the user).
    @Test static func theItemsMatchTheDesignsMeasures() {
        typealias I = DashboardCollapsedItems
        expect(I.portrait == 40 && I.padding == 5 && I.portraitToText == 5 && I.inset == 65, "the portrait, the padding, the gap to the text and the inset")
        expect(I.titleToTime == 10 && I.dotGap == 5, "the gaps inside the text column")
        expect(I.fixedWidth == 55 && I.minFrameWidth == 195, "a frame keeps 140 for its text beside the padding, the portrait and the gap")
    }

    @Test static func theItemsFillTheCardAndWrap() {
        typealias I = DashboardCollapsedItems
        func columns(_ list: Double) -> Int { I.columns(listWidth: list) }
        expect(I.gap == DashboardExpandedWorkers.gap && I.gap == 10 && I.rowGap == 0, "frames stand 10 apart across, as expanded rows do, and rows sit on each other")
        expect(columns(680) == 3 && columns(679) == 2 && columns(475) == 2 && columns(474) == 1, "the frames take the card from their inset to 10 before its edge")
        expect(columns(100) == 1, "a card narrower than a frame still draws one to a row")
        expect(columns(1002) == 4 && columns(1022) == 4 && columns(1200) == 5 && columns(2000) == 9, "as many as fit, with no cap")
        expect(I.rows(count: 8, columns: 3) == [[0, 1, 2], [3, 4, 5], [6, 7]], "eight workers are three rows, filled row by row, as the design's")
        expect(I.rows(count: 1, columns: 3) == [[0]] && I.rows(count: 0, columns: 3).isEmpty, "one fills one, none draw none")
    }

    /// The frames of a card share the room of its columns, so nothing is left at the card's right but its inset (decided 2026-12-24, the user).
    @Test static func theItemsShareTheCardsRoom() {
        typealias I = DashboardCollapsedItems
        expect(I.frameWidth(listWidth: 1200) == 217, "five share the design's card")
        expect(I.frameWidth(listWidth: 100) == I.minFrameWidth, "a card narrower than a frame draws one at its least width")
        for width in stride(from: DashboardPageGeometry.groupSectionMinListWidth, through: 2000.0, by: 1) {
            let columns = Double(I.columns(listWidth: width))
            let end = I.inset + columns * I.frameWidth(listWidth: width) + (columns - 1) * I.gap
            let left = width - DashboardPageGeometry.workerInset - end
            expect(left >= 0 && left < columns, "at \(width) the last frame ends at the card's inset, less the rounding: \(left)")
        }
    }

    /// An expanded card's workers stand side by side in as many columns as fit a 305 row, sharing their room 10 apart, up to three.
    @Test static func expandedWorkersStandUpToThreeToARow() {
        typealias E = DashboardExpandedWorkers
        expect(E.minRowWidth == 305 && E.gap == 10 && E.maxColumns == 3, "a row keeps 305, rows stand 10 apart, three at most")
        expect(E.columns(listWidth: 1022, count: 3) == 3 && E.columns(listWidth: 2000, count: 3) == 3, "three from the design page's list up, and never more")
        expect(E.rowWidth(listWidth: 1022, count: 3) == 310 && E.rowWidth(listWidth: 2000, count: 3) == 636, "sharing the card less the indent and the inset at the right")
        expect(E.columns(listWidth: 1005, count: 3) == 3 && E.columns(listWidth: 1004, count: 3) == 2, "the third only while each keeps 305")
        expect(E.columns(listWidth: 690, count: 3) == 2 && E.columns(listWidth: 689, count: 3) == 1, "and one where two do not fit")
        expect(E.columns(listWidth: 100, count: 3) == 1, "a card narrower than a row still draws one")
    }

    /// The rows stand in no more columns than the card has workers, so the workers there share the whole room: a lone one takes all of it
    /// (the user, 2026-12-24: a lone worker took a third of a card).
    @Test static func expandedWorkersShareTheRoomAmongThoseThere() {
        typealias E = DashboardExpandedWorkers
        expect(E.room(listWidth: 1022) == 952, "the card less the indent and the inset at the right")
        expect(E.columns(listWidth: 1022, count: 1) == 1 && E.rowWidth(listWidth: 1022, count: 1) == 952, "a lone worker takes the whole room")
        expect(E.columns(listWidth: 1022, count: 2) == 2 && E.rowWidth(listWidth: 1022, count: 2) == 471, "two share it in halves")
        expect(E.columns(listWidth: 1022, count: 4) == 3 && E.rowWidth(listWidth: 1022, count: 4) == 310, "four keep the three columns, the fourth in one of them")
        expect(E.columns(listWidth: 1022, count: 0) == 1, "a card with no workers still answers one column")
    }

    /// The design: a 50 portrait and 10 to the text column, which is its health bar's 190 and 50 more (the user, 2026-12-23); the bubble 10 after the block.
    @Test static func theMastersBlockMatchesTheDesign() {
        typealias M = DashboardMasterBlock
        expect(M.portrait == 50 && M.portraitToText == 10 && M.textWidth == 200 && M.blockWidth == 260 && M.bubbleGap == 10, "the block and its gap to the bubble")
        expect(10 + M.blockWidth + M.bubbleGap == 280, "the bubble's left edge is at 280")
    }

    @Test static func theBubbleGoesUnderTheBlockWhenNarrow() {
        typealias M = DashboardMasterBlock
        expect(M.bubbleMinWidth == 300, "the bubble's floor")
        expect(M.bubbleBesideBlock(listWidth: 1200) && M.bubbleBesideBlock(listWidth: 630), "beside at the design's width and the narrowest list with the section")
        expect(M.bubbleBesideBlock(listWidth: 590) && !M.bubbleBesideBlock(listWidth: 589), "beside while the card leaves it 300: 590 less 290")
    }

    @Test static func theHeightSignatureFollowsTheForm() {
        let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working")
        let worker = TrackerSession(id: "m1-a", title: "w", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1")
        let page = DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master, worker])], pullRequests: [], workerLines: [:])
        let expanded = page.heightSignature()
        expect(expanded == page.heightSignature(forms: DashboardCardForms(listWide: .expanded)), "the default is expanded")
        let collapsedSignature = page.heightSignature(forms: DashboardCardForms(listWide: collapsed))
        expect(try expanded != collapsedSignature && expanded.at(0).form == .expanded && collapsedSignature.at(0).form == .collapsed, "the form is part of the signature")
        expect(DashboardHeightMotion.animates(from: expanded, to: collapsedSignature) && DashboardHeightMotion.animates(from: collapsedSignature, to: expanded), "so switching animates every card's height, both ways")
        expect(try collapsedSignature.at(0).rows.allSatisfy { $0.lines == 0 || $0.id == "m1" }, "a collapsed worker draws no log lines, so they count for nothing")
    }

    // MARK: - One card by itself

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

    @Test static func aCardTakesItsOwnChoiceElseTheListsForm() {
        for form in DashboardCardForm.allCases {
            var forms = DashboardCardForms(listWide: form)
            expect(forms.form(of: "m1") == form && forms.form(of: "m2") == form, "\(form): every card takes the list's form")
            forms.toggle("m1")
            expect(forms.form(of: "m1") == form.toggled && forms.form(of: "m2") == form && forms.listWide == form, "\(form): one card switched, its neighbour and the list are as they were")
            forms.toggle("m1")
            expect(forms == DashboardCardForms(listWide: form), "\(form): switched back it is a card with no choice")
        }
    }

    @Test static func theListWideSwitchClearsTheCardsChoices() {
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

    @Test static func theKeySwitchesTheCardOfTheCursorsRow() {
        let store = store()
        expect(store.navigator.handle(keyPress("c")) == .toggleCardForm("m1"), "c on a master asks for its own card")
        expect(store.handle(keyPress("c")) == .none && store.cardForms.form(of: "m1") == .collapsed, "and the store switches it, leaving nothing for the App")
        store.navigator.select("w2")
        expect(store.handle(keyPress("c")) == .none && store.cardForms.form(of: "m1") == .expanded, "c on a worker switches its master's card")
        expect(store.cardForms.form(of: "w2") == .expanded && store.cardForms.form(of: "m2") == .expanded, "and no other")
        expect(store.navigator.cursorID == "w2" && store.navigator.shownID == "w2", "the cursor stays on the worker's row, and the pane on its session")
        _ = store.handle(keyPress("c"))
        expect(store.navigator.cursorID == "w2", "in both forms")
        _ = store.handle(keyPress("j"))
        expect(store.navigator.cursorID == "m2", "the workers are the same stops in a collapsed card: j leaves the last for the next master")
        _ = store.handle(keyPress("c"))
        expect(store.cardForms.form(of: "m2") == .collapsed, "a master with no workers has a card to collapse too")
        let empty = DashboardStore()
        expect(empty.navigator.handle(keyPress("c")) == .none, "with no rows c does nothing")
    }

    /// A card that changes height under the cursor may carry its row out of the viewport, so the key shows the card, as a filter does.
    @Test static func theKeyBringsTheSwitchedCardIntoView() {
        let store = store()
        store.navigator.select("w1")
        var intents: [DashboardScrollIntent] = []
        store.navigator.onScrollAnchor = { intents.append($0) }
        _ = store.handle(keyPress("c"))
        expect(intents == [.revealGroup(first: "m1", last: "w2")], "the key brings the whole card into view, got \(intents)")
        store.toggleCardForm(of: "m2")
        expect(intents.count == 1, "switching a card without the key scrolls nothing")
    }

    @Test static func theKeyDoesNothingFromTheSidebarOrThePane() {
        let store = store()
        store.navigator.focus(.sidebar)
        expect(store.navigator.area == .sidebar, "the sidebar has the keys")
        expect(store.handle(keyPress("c")) == .none && store.cardForms == DashboardCardForms(), "c does nothing there")
        store.navigator.focus(.detail)
        expect(store.navigator.area == .detail, "the pane has the keys")
        expect(store.handle(keyPress("c")) == .none && store.cardForms == DashboardCardForms(), "nor there")
    }

    @Test static func aGoneMastersChoiceDrops() {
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

    @Test static func theHeightSignatureTakesEachCardsForm() {
        let store = store()
        let before = store.page.heightSignature(forms: store.cardForms)
        store.toggleCardForm(of: "m1")
        let after = store.page.heightSignature(forms: store.cardForms)
        expect(after.map(\.form) == [.collapsed, .expanded], "each card's key holds its own form")
        expect(try DashboardHeightMotion.animates(from: before, to: after) && before.at(1) == after.at(1), "so one card's switch animates, and its neighbour's height is unchanged")
    }
}
