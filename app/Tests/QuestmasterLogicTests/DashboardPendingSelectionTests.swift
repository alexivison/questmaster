import Foundation
import QuestmasterCore
import Testing

/// A session started from the Battle Report: the cursor waits for its row, then goes there, and the wait is bounded.
/// On the main actor: a `DashboardStore` rebuilds on the main queue, and a test holds that queue until it is done.
@MainActor
struct DashboardPendingSelectionTests {
    private static let t0 = Date(timeIntervalSince1970: 1_796_700_000)

    private static func rows(_ ids: [String]) -> [DashboardNavRow] {
        ids.map { DashboardNavRow(id: $0, isMaster: true, groupID: $0) }
    }

    private static func navigator(_ ids: [String]) -> DashboardNavigator {
        let nav = DashboardNavigator()
        nav.update(rows: rows(ids), attachedSessionID: nil, now: t0)
        return nav
    }

    @Test static func theCursorWaitsForARowThatIsNotListedYet() {
        let nav = navigator(["a", "b"])
        nav.select(whenListed: "new", now: t0)
        expect(nav.cursorID == "a", "the cursor stays while the row is not listed")
        nav.update(rows: rows(["a", "b"]), attachedSessionID: "a", now: t0.addingTimeInterval(1))
        expect(nav.cursorID == "a", "a rebuild without the row leaves the cursor")
        nav.update(rows: rows(["a", "b", "new"]), attachedSessionID: "a", now: t0.addingTimeInterval(2))
        expect(nav.cursorID == "new", "the rebuild that lists the row moves the cursor there")
        expect(nav.shownID == "new", "and the pane shows it: a new session is a deliberate pick")
        nav.select("b")
        nav.update(rows: rows(["a", "b", "new"]), attachedSessionID: "a", now: t0.addingTimeInterval(3))
        expect(nav.cursorID == "b", "the selection is spent: a later rebuild does not pull the cursor back")
    }

    @Test static func aListedRowIsSelectedAtOnce() {
        let nav = navigator(["a", "b"])
        nav.select(whenListed: "b", now: t0)
        expect(nav.cursorID == "b", "a row already listed is selected at once")
    }

    @Test static func theUsersOwnMoveEndsTheWait() {
        let nav = navigator(["a", "b"])
        nav.select(whenListed: "new", now: t0)
        nav.select("b")
        nav.update(rows: rows(["a", "b", "new"]), attachedSessionID: nil, now: t0.addingTimeInterval(1))
        expect(nav.cursorID == "b", "a click on a row ends the wait")

        nav.select(whenListed: "new2", now: t0)
        _ = nav.handle(Keymap.KeyPress(keyCode: 38, character: "j", modifiers: []))
        let moved = nav.cursorID
        nav.update(rows: rows(["a", "b", "new", "new2"]), attachedSessionID: nil, now: t0.addingTimeInterval(1))
        expect(nav.cursorID == moved, "a key press ends the wait")

        nav.select(whenListed: "new3", now: t0)
        nav.open(attachedSessionID: "a")
        nav.update(rows: rows(["a", "b", "new", "new2", "new3"]), attachedSessionID: "a", now: t0.addingTimeInterval(1))
        expect(nav.cursorID == "a", "the page opening ends the wait")
    }

    @Test static func aClickOrAMoveThatLeavesTheCursorWhereItWasEndsTheWait() {
        let workerless: [(String, (DashboardNavigator) -> Void)] = [
            ("a click on the cursor's row", { _ = $0.click("b", count: 1) }),
            ("a pick of it", { $0.select("b") }),
            ("its +N", { $0.showArtifacts(of: "b") }),
            ("j at the end", { _ = $0.handle(keyPress("j", keyCode: 38)) }),
            ("G at the end", { _ = $0.handle(keyPress("G")) }),
            ("the next-master chord at the end", { $0.moveMaster(.down) }),
            ("l with no worker", { _ = $0.handle(keyPress("l", keyCode: 37)) }),
            ("h on a master", { _ = $0.handle(keyPress("h", keyCode: 4)) }),
        ]
        for (what, act) in workerless {
            let nav = navigator(["a", "b"])
            nav.select("b")
            nav.select(whenListed: "new", now: t0)
            act(nav)
            nav.update(rows: rows(["a", "b", "new"]), attachedSessionID: nil, now: t0.addingTimeInterval(1))
            expect(nav.cursorID == "b" && nav.shownID == "b", "\(what) ends the wait, got \(nav.cursorID ?? "nil")")
        }
    }

    @Test static func aRowThatNeverComesExpires() {
        let nav = navigator(["a"])
        nav.select(whenListed: "late", now: t0)
        let inTime = t0.addingTimeInterval(DashboardPendingSelection.lifetime)
        nav.update(rows: rows(["a"]), attachedSessionID: nil, now: inTime)
        nav.update(rows: rows(["a", "late"]), attachedSessionID: nil, now: inTime)
        expect(nav.cursorID == "late", "a row listed within the lifetime is selected")

        let nav2 = navigator(["a"])
        nav2.select(whenListed: "late", now: t0)
        let past = t0.addingTimeInterval(DashboardPendingSelection.lifetime + 1)
        nav2.update(rows: rows(["a", "late"]), attachedSessionID: nil, now: past)
        expect(nav2.cursorID == "a", "a row that comes after the lifetime is not selected")
        nav2.update(rows: rows(["a", "late"]), attachedSessionID: nil, now: past)
        expect(nav2.cursorID == "a", "and the wait is gone")
    }

    @Test static func aNewerRequestReplacesTheOlder() {
        let nav = navigator(["a"])
        nav.select(whenListed: "one", now: t0)
        nav.select(whenListed: "two", now: t0)
        nav.update(rows: rows(["a", "one", "two"]), attachedSessionID: nil, now: t0.addingTimeInterval(1))
        expect(nav.cursorID == "two", "the latest started session wins")
    }

    @Test static func theStoreSelectsTheStartedSessionOnlyWhileThePageShows() {
        var clock = t0
        let store = DashboardStore(calendar: .current, now: { clock })
        func repo(_ ids: [String]) -> [TrackerRepo] {
            [TrackerRepo(id: "r", name: "Repo", sessions: ids.map { TrackerSession(id: $0, title: $0, repoName: "Repo", agent: "claude", role: "master") })]
        }
        _ = store.sync(repos: repo(["a"]), isVisible: true, attachedSessionID: "a")
        store.selectWhenListed("new")
        expect(store.navigator.cursorID == "a", "the cursor stays until the row is listed")
        clock = t0.addingTimeInterval(2)
        _ = store.sync(repos: repo(["a", "new"]), isVisible: true, attachedSessionID: "new")
        expect(store.navigator.cursorID == "new", "the snapshot with the row moves the cursor")
        expect(store.pane?.entry.id == "new", "and the pane follows it")

        _ = store.sync(repos: repo(["a", "new"]), isVisible: false, attachedSessionID: "new")
        store.selectWhenListed("a")
        _ = store.sync(repos: repo(["a", "new"]), isVisible: true, attachedSessionID: "new")
        expect(store.navigator.cursorID == "new", "a hidden page takes no pending selection; opening lands on the attached session")
    }
}
