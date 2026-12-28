import Foundation
import QuestmasterCore
import Testing

/// The rows' context menus (`RowMenu`): each offers what its surface's keys do to a row, and each item does what the key does, on the
/// row it was opened on. On the main actor for the `DashboardStore` ones.
@MainActor
struct RowMenusTests {
    // MARK: - The menus against the keys

    /// Every key of a surface that acts on a row, by the item that stands for it. A capability added to a surface fails here until its menu
    /// has it or it is listed as no row action.
    @Test static func everyRowKeyOfASurfaceIsInItsMenu() {
        // Moves, the filter, the tabs and closing the window are the list's, not a row's.
        let listKeys: ListCapabilities = [.controlRows, .modalMoves, .filter, .tabs, .closes]

        func missing<Action>(_ capabilities: ListCapabilities, _ menu: RowMenu<Action>, _ items: [(ListCapabilities, Action)]) -> ListCapabilities {
            items.reduce(capabilities.subtracting(listKeys)) { left, item in
                menu.actions.contains(item.1) ? left.subtracting(item.0) : left
            }
        }

        let session: [(ListCapabilities, SessionMenuAction)] = [
            (.opensOnReturn, .open), (.edit, .run(.edit)), (.editRepo, .run(.editRepo)), (.copyID, .run(.copyID)), (.delete, .run(.delete)),
        ]
        expect(missing(.tracker, .session(editsRepo: true), session).isEmpty, "the tracker's rows")
        expect(missing(.workerLogFeed, .session(editsRepo: false), session).isEmpty, "the Worker Log's tabs")
        expect(missing(.watcher, .pullRequest(hasPage: true, refreshes: true), [
            (.externalOpen, .open), (.openDiff, .openDiff), (.copyID, .copyID), (.copyURL, .copyURL), (.refresh, .refresh),
        ]).isEmpty, "the Watcher's rows")
        expect(missing(.artifacts, .dockArtifact(isMarked: false, count: 1), [
            (.opensOnReturn, .open), (.externalOpen, .openExternal), (.copyID, .copyID), (.copyPath, .copyPath), (.mark, .toggleMark), (.delete, .delete),
        ]).isEmpty, "the Artifacts dock's rows")
        expect(missing(.questLog, .quest(isMarked: false, count: 1), [
            (.start, .start), (.edit, .edit), (.copyID, .copyID), (.mark, .toggleMark), (.delete, .delete),
        ]).isEmpty, "the Quest Log's rows")
    }

    @Test static func aMenuLeavesOutWhatItsRowCannotDo() {
        expect(!RowMenu.session(editsRepo: false).actions.contains(.run(.editRepo)), "no repo, no Edit Repo")
        expect(RowMenu.pullRequest(hasPage: false).actions == [.copyID], "a pull request with no page keeps only its ID")
        expect(!RowMenu.pullRequest(hasPage: true).actions.contains(.refresh), "only the Watcher refreshes")
        expect(RowMenu.artifact().actions == [.open, .openExternal, .copyID, .copyPath], "the Battle Report neither marks nor deletes an artifact")
        let emptied = RowMenu.pullRequest(hasPage: false).sections
        expect(emptied.count == 1 && emptied.allSatisfy { !$0.isEmpty }, "a section with nothing in it leaves no divider")
    }

    /// The destructive item stands alone, last, in every menu that has one.
    @Test static func theDestructiveItemIsLastAndAlone() {
        func check<Action>(_ menu: RowMenu<Action>, _ name: String) {
            let destructive = menu.sections.flatMap { $0 }.filter(\.isDestructive)
            expect(destructive.count == 1 && menu.sections.last == destructive, "\(name)")
        }
        check(.session(editsRepo: true), "session")
        check(.dashboardRow(editsRepo: true, cardForm: .expanded, pause: .init(session: true)), "Battle Report row")
        check(.dockArtifact(isMarked: false, count: 1), "artifact")
        check(.quest(isMarked: false, count: 1), "quest")
        check(.questAttachment, "attachment")
    }

    @Test static func titlesSayWhatTheItemWillDo() {
        func titles<Action>(_ menu: RowMenu<Action>) -> [String] { menu.sections.flatMap { $0.map(\.title) } }
        expect(titles(.dashboardRow(editsRepo: true, cardForm: .expanded, pause: .init())).contains("Collapse Card"), "an expanded card collapses")
        expect(titles(.dashboardRow(editsRepo: true, cardForm: .collapsed, pause: .init())).contains("Expand Card"), "a collapsed one expands")
        expect(titles(.dockArtifact(isMarked: true, count: 3)) == [
            "Open Artifact", "Open Externally", "Copy 3 Artifact IDs", "Copy 3 Paths", "Deselect", "Delete 3 Artifacts…",
        ], "a menu over several artifacts says how many")
        expect(titles(.quest(isMarked: true, count: 2)) == [
            "Send Forth 2 Quests…", "Edit Quest…", "Copy 2 Quest IDs", "Deselect", "Abandon 2 Quests…",
        ], "and over several quests, but Edit is the row's own")
        expect(titles(.quest(isMarked: true, count: 1)).contains("Abandon Quest…"), "one marked quest is one quest")
    }

    @Test static func aMenuActsOnTheMarkedRowsOnlyFromOneOfThem() {
        expect(RowMenuTargets.ids(for: "a", marked: []) == ["a"], "no marks: the row")
        expect(RowMenuTargets.ids(for: "a", marked: ["a", "b"]) == ["a", "b"], "on a marked row: every marked one")
        expect(RowMenuTargets.ids(for: "c", marked: ["a", "b"]) == ["c"], "on another row: that row alone, whatever is marked")
    }

    // MARK: - Pull requests

    @Test static func pullRequestItemsRunTheWatchersEffects() throws {
        let url = try #require(URL(string: "https://github.com/example/example-app/pull/7"))
        let key = "github.com/example/example-app#7"
        expect(PullRequestMenuAction.open.effect(key: key, url: url) == .open(url), "open")
        expect(PullRequestMenuAction.openDiff.effect(key: key, url: url) == .openDiff(key: key, url: url), "diff")
        expect(PullRequestMenuAction.copyID.effect(key: key, url: nil) == .copy(key), "the ID needs no page")
        expect(PullRequestMenuAction.copyURL.effect(key: key, url: url) == .copy(url.absoluteString), "URL")
        expect(PullRequestMenuAction.open.effect(key: key, url: nil) == nil && PullRequestMenuAction.refresh.effect(key: key, url: url) == nil, "nothing to run")
    }

    // MARK: - The Quest Log

    private static let file = QuestAttachment(id: "att-1", name: "one.png", path: "/tmp/example-app/one.png", size: 4)
    private static let first = QuestItem(id: "qst-1", content: "First", attachments: [file], createdAt: "2026-07-03T01:00:00Z")
    private static let second = QuestItem(id: "qst-2", content: "Second", createdAt: "2026-07-02T01:00:00Z")
    private static let third = QuestItem(id: "qst-3", content: "Third", createdAt: "2026-07-01T01:00:00Z")

    private static func questLog() -> QuestLogStore {
        let store = QuestLogStore()
        store.sync(quests: [first, second, third], repos: [])
        return store
    }

    @Test static func aQuestItemActsOnItsRowNotTheSelection() {
        let store = questLog()
        store.select(first.id)
        expect(store.runMenu(.edit, on: second.id) == .edit(second) && store.selectedID == second.id, "the row is selected, then edited")
        expect(store.runMenu(.start, on: third.id) == .start([third]), "send forth")
        expect(store.runMenu(.copyID, on: third.id) == .copy([third]), "copy")
        expect(store.runMenu(.delete, on: first.id) == .delete([first]), "abandon")
        expect(store.runMenu(.delete, on: "qst-gone") == nil && store.selectedID == first.id, "a quest that left the list does nothing")
    }

    @Test static func aQuestItemTakesTheMarkedQuestsFromOneOfThem() {
        let store = questLog()
        expect(store.runMenu(.toggleMark, on: first.id) == nil && store.runMenu(.toggleMark, on: third.id) == nil, "Select marks and asks nothing")
        expect(store.markedIDs == [first.id, third.id] && store.menuCount(for: first.id) == 2 && store.menuCount(for: second.id) == 1, "two are marked")
        expect(store.runMenu(.delete, on: third.id) == .delete([first, third]), "from a marked row, the marked quests in list order")
        expect(store.runMenu(.edit, on: third.id) == .edit(third), "edit is one quest's")
        expect(store.runMenu(.delete, on: second.id) == .delete([second]), "from an unmarked row, that quest alone")
        _ = store.runMenu(.toggleMark, on: first.id)
        expect(store.markedIDs == [third.id], "Deselect takes the mark away")
    }

    @Test static func anAttachmentItemActsOnItsFile() {
        let store = questLog()
        store.select(first.id)
        expect(store.runMenu(.open, onAttachment: file.id) == .openAttachment(file), "open")
        expect(store.runMenu(.remove, onAttachment: file.id) == .removeAttachment(first, file), "remove, with no file focused by the keys")
        store.select(second.id)
        expect(store.runMenu(.remove, onAttachment: file.id) == nil, "a file of another quest's page does nothing")
    }

    // MARK: - The Battle Report

    private static func session(_ id: String, of parent: String = "") -> TrackerSession {
        TrackerSession(id: id, title: id, repoName: "A", agent: "claude", role: parent.isEmpty ? "master" : "worker", state: "working", parentID: parent)
    }

    /// Two masters, m1 with a worker w1, and m2; the cursor is on m1.
    private static func page() -> DashboardStore {
        let store = DashboardStore()
        _ = store.sync(
            repos: [TrackerRepo(id: "r", name: "A", sessions: [session("m1"), session("w1", of: "m1"), session("m2")])],
            projects: [TrackerProject(id: "r", name: "A", path: "/r")], isVisible: true
        )
        return store
    }

    @Test static func aBattleReportItemSelectsItsRowThenActs() {
        let store = page()
        expect(store.runRowMenu(.session(.open), on: "m2") == .jump("m2") && store.navigator.cursorID == "m2", "Open jumps")
        for action in [WorkerLogSessionAction.edit, .editRepo, .copyID, .delete] {
            expect(store.runRowMenu(.session(.run(action)), on: "w1") == .sessionAction(action, "w1"), "\(action) goes to the App for the row's session")
        }
        expect(store.navigator.cursorID == "w1" && store.navigator.shownID == "w1", "the row is selected as a click selects it")
        expect(store.runRowMenu(.session(.open), on: "gone") == .none && store.navigator.cursorID == "w1", "a row that left the list does nothing")
    }

    @Test static func aWorkersCardItemSwitchesItsMastersCard() {
        let store = page()
        expect(store.runRowMenu(.toggleCard, on: "w1") == .none, "the page does it itself")
        expect(store.cardForms.form(of: "m1") == .collapsed && store.cardForms.form(of: "m2") == .expanded, "the worker's card, and no other")
        _ = store.runRowMenu(.toggleCard, on: "m1")
        expect(store.cardForms.form(of: "m1") == .expanded, "and back")
    }

    /// `i` does nothing without the pane; an item the user picked opens it.
    @Test static func messageSessionOpensThePaneItNeeds() {
        for hide in [{ (_: DashboardNavigator) in }, { $0.toggleColumn() }, { $0.toggleArtifacts() }, { $0.toggleArtifacts(); $0.toggleColumn() }] {
            let store = page()
            if !store.column.showsDetail {
                store.navigator.toggleColumn()
            }
            hide(store.navigator)
            let requested = store.compose.focusRequest
            expect(store.runRowMenu(.message, on: "m2") == .none, "the page does it itself")
            expect(store.column.showsDetail && store.composeSessionID == "m2", "the pane shows the row's session")
            expect(store.navigator.area == .compose && store.compose.focusRequest == requested + 1, "and its field has the keys")
        }
    }
}
