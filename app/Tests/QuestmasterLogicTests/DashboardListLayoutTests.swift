import Foundation
import QuestmasterCore

/// The Battle Report list's layout decisions: the order the list and the cursor walk (a master, then every one of its workers in the tracker's
/// order, whatever its status), the pull request lines a row draws, and what makes a row draw again.
struct DashboardListLayoutTests {
    static func run() {
        aGroupStandsMasterThenEveryWorkerInTheTrackersOrder()
        theCursorWalksEveryRowInOrder()
        aDoneWorkerTakesTheSessionKeysAndRecoversLikeAnyRow()
        aDoneWorkerIsAStopLikeAnyRow()
        aRowDrawsALineForEachPullRequestItWatches()
        aColumnCutsAtFiveLinesWithAMoreLine()
        chipsCountAMastersGroupAndAWorkersOwn()
        aHeaderGivesUpItsFactsWholeAndInOrder()
        aRowDrawsAgainOnlyWhenWhatItDrawsChanges()
        print("DashboardListLayoutTests: all tests passed")
    }

    /// m1 has workers a (done), b (working), c (idle), d (blocked): every one has its row, in the tracker's order.
    private static func page(states: [String] = ["done", "working", "idle", "blocked"], extra: [TrackerSession] = [], pulls: [PullRequestRow] = []) -> DashboardPage {
        var sessions = [TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working")]
        for (index, state) in states.enumerated() {
            sessions.append(TrackerSession(id: "m1-\(["a", "b", "c", "d", "e"][index])", title: "w", repoName: "A", agent: "claude", role: "worker", state: state, parentID: "m1"))
        }
        sessions += extra
        return DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: sessions)], pullRequests: pulls, workerLines: [:])
    }

    private static func aGroupStandsMasterThenEveryWorkerInTheTrackersOrder() {
        let page = page()
        let group = page.groups[0]
        expect(group.rows.map(\.id) == ["m1", "m1-a", "m1-b", "m1-c", "m1-d"], "the group's order is the master, then every worker as the tracker lists them, got \(group.rows.map(\.id))")
        let entries = page.entries
        expect(entries.map(\.id) == ["m1", "m1-a", "m1-b", "m1-c", "m1-d"], "the list draws a row for each, in the same order the cursor walks")
        expect(entries.map(\.isFirstInGroup) == [true, false, false, false, false] && entries.map(\.isLastInGroup) == [false, false, false, false, true], "the group's panel ends on its last worker")
        expect(entries.allSatisfy { $0.workerCount == 4 }, "the master's count includes every worker")
        expect(self.page(states: ["done", "idle"]).entries.map(\.id) == ["m1", "m1-a", "m1-b"], "a group whose workers are all done or idle lists them all")
        expect(self.page(states: []).entries.map(\.id) == ["m1"], "a master with no workers is a row alone")
    }

    private static func navigator(for page: DashboardPage) -> DashboardNavigator {
        let nav = DashboardNavigator()
        nav.update(rows: page.navRows, attachedSessionID: nil)
        return nav
    }

    private static func key(_ c: Character) -> Keymap.KeyPress {
        Keymap.KeyPress(keyCode: 0, character: String(c), modifiers: [])
    }

    private static func theCursorWalksEveryRowInOrder() {
        let page = page(extra: [TrackerSession(id: "m2", title: "m2", repoName: "A", agent: "claude", role: "master", state: "idle")])
        let nav = navigator(for: page)
        expect(nav.cursorID == "m1", "the cursor starts on the first master")
        _ = nav.handle(key("l"))
        expect(nav.cursorID == "m1-a", "l goes to the group's first worker, whatever its status, got \(nav.cursorID ?? "nil")")
        var walked: [String] = []
        for _ in 0..<4 {
            _ = nav.handle(key("j"))
            walked.append(nav.cursorID ?? "nil")
        }
        expect(walked == ["m1-b", "m1-c", "m1-d", "m2"], "j walks the workers in order, then the next master, got \(walked)")
        nav.select("m1-c")
        _ = nav.handle(key("k"))
        expect(nav.cursorID == "m1-b", "k steps back along the workers")
        nav.select("m1-a")
        _ = nav.handle(key("k"))
        expect(nav.cursorID == "m1", "k from the first worker goes to its master")
        nav.select("m1-c")
        _ = nav.handle(key("h"))
        expect(nav.cursorID == "m1", "h from an idle worker goes back to its master")
    }

    /// A done or idle worker is a target of `e`, `E`, `d` and `y` like any row, and a deleted worker's row hands the cursor to the next worker, else the master.
    private static func aDoneWorkerTakesTheSessionKeysAndRecoversLikeAnyRow() {
        let page = page()
        let nav = navigator(for: page)
        nav.select("m1-a")
        expect(nav.handle(Keymap.KeyPress(keyCode: 14, character: "e", modifiers: [])) == .sessionAction(.edit, "m1-a"), "e edits a done worker")
        expect(nav.handle(Keymap.KeyPress(keyCode: 2, character: "d", modifiers: [])) == .sessionAction(.delete, "m1-a"), "d deletes a done worker")
        expect(nav.handle(Keymap.KeyPress(keyCode: 16, character: "y", modifiers: [])) == .sessionAction(.copyID, "m1-a"), "y copies a done worker's ID")
        func landing(lost: String, listed: [String]) -> String? {
            DashboardCursorRecovery.neighbour(of: lost, before: page.navRows, listed: Set(listed))
        }
        expect(landing(lost: "m1-a", listed: ["m1", "m1-b", "m1-c", "m1-d"]) == "m1-b", "a deleted worker hands over to the next worker")
        expect(landing(lost: "m1-d", listed: ["m1", "m1-a", "m1-b", "m1-c"]) == "m1", "the last worker hands over to the master")
        nav.select("m1-d")
        nav.update(rows: page.navRows.filter { $0.id != "m1-d" }, attachedSessionID: nil, neighbourOnLoss: true)
        expect(nav.cursorID == "m1", "the page's rebuild moves the cursor to the master when the last worker goes")
    }

    private static func aDoneWorkerIsAStopLikeAnyRow() {
        let page = page()
        let nav = navigator(for: page)
        var intents: [DashboardScrollIntent] = []
        nav.onScrollAnchor = { intents.append($0) }
        expect(nav.click("m1-c", count: 1) == .none && nav.cursorID == "m1-c", "a click on an idle worker selects it")
        expect(nav.click("m1-a", count: 2) == .jump("m1-a"), "a double click on a done worker jumps to it")
        nav.select("m1-a")
        expect(nav.handle(Keymap.KeyPress(keyCode: 36, character: "\r", modifiers: [])) == .jump("m1-a"), "Return on a done worker jumps to it")
        expect(intents.isEmpty, "moving between a group's stops scrolls through the cursor's reveal, not the group's")
        let again = navigator(for: self.page(extra: [TrackerSession(id: "m2", title: "m2", repoName: "A", agent: "claude", role: "master", state: "idle")]))
        var moves: [DashboardScrollIntent] = []
        again.onScrollAnchor = { moves.append($0) }
        again.select("m2")
        again.select("m1-c")
        expect(moves == [.revealGroup(first: "m2", last: "m2"), .revealGroup(first: "m1", last: "m1-d")], "a group's reveal runs to its last worker, got \(moves)")
    }

    private static func pull(_ number: Int, watcher: String, state: String = "open", draft: Bool = false, conflicts: Bool = false, ci: String = "success", title: String = "PR") -> PullRequestRow {
        let object: [String: Any] = [
            "key": "github.com/owner/repo#\(number)", "host": "github.com", "owner": "owner", "repo": "repo", "number": number,
            "watchers": [["session_id": watcher, "added_at": "2026-12-01T10:00:00Z"]],
            "status": [
                "state": state, "draft": draft, "conflicts": conflicts, "additions": 1, "deletions": 2, "stale": false, "title": title,
                "updated_at": "2026-12-01T00:00:00Z", "review": "none", "ci": ci,
            ] as [String: Any],
        ]
        return try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
    }

    /// A row draws a line for each pull request its session watches (a pull request shows once, on its watcher's row), with the Watcher's git state
    /// (a conflicting open or draft one is `conflicting` alone) and its CI as a mark, none for a pull request with no CI; closed ones and ones with no
    /// status yet are not drawn.
    private static func aRowDrawsALineForEachPullRequestItWatches() {
        let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working")
        let worker = TrackerSession(id: "m1-a", title: "w", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1")
        let rows = [
            pull(1, watcher: "m1"), pull(2, watcher: "m1-a", ci: "failure"), pull(3, watcher: "m1-a", state: "merged", ci: "none"),
            pull(4, watcher: "m1-a", draft: true, conflicts: true, ci: "pending"), pull(5, watcher: "m1-a", draft: true), pull(6, watcher: "m1-a", state: "closed"),
        ]
        let page = DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master, worker])], pullRequests: rows, workerLines: [:])
        let masterLines = page.groups[0].master.pullRequestColumn.all
        expect(masterLines.map(\.label) == ["#1 PR"] && masterLines.map(\.kind) == [.open] && masterLines.map(\.checks) == [.passing], "a master draws the pull request it watches, not its workers', got \(masterLines)")
        let lines = page.groups[0].workers[0].pullRequestColumn.all
        expect(lines.map(\.kind) == [.open, .conflicting, .draft, .merged], "a worker's lines are its own, in the Watcher's order, the conflicting draft one under conflicting alone and the closed one left out, got \(lines.map(\.kind))")
        expect(lines.map(\.checks) == [.failing, .pending, .passing, nil], "each line carries its CI: failing, running, passing, and none for a pull request with no CI")
        expect(lines[0].label == "#2 PR" && lines[0].url?.absoluteString == "https://github.com/owner/repo/pull/2", "a line is `#number title` and opens the pull request's page, got \(lines[0])")
        expect(DashboardPullRequestColumn().isEmpty && !page.groups[0].workers[0].pullRequestColumn.isEmpty, "a row with none has no column")
        let noStatus = try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: [
            "key": "github.com/owner/repo#9", "host": "github.com", "owner": "owner", "repo": "repo", "number": 9, "watchers": [],
        ] as [String: Any]))
        expect(DashboardPullRequestColumn(rows: PullRequestDisplayRow.make(from: [noStatus], selectedSessionID: nil, sessions: [])).isEmpty, "a pull request not polled yet is not drawn")
    }

    /// A narrow list draws the counts as chips of the pull requests the row's column would list, so a pull request counts on one row only: each
    /// row counts the pull requests it owns by the daemon's rule (a conflicting open or draft one counts only under conflicts; closed ones nowhere).
    private static func chipsCountAMastersGroupAndAWorkersOwn() {
        var master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working")
        master.pullRequestCounts = PullRequestCounts(conflicts: 1, open: 2, draft: 1, merged: 3, closed: 4)
        let worker = TrackerSession(id: "m1-a", title: "w", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1")
        let rows = [
            pull(1, watcher: "m1"), pull(7, watcher: "m1", ci: "failure"), pull(2, watcher: "m1-a", ci: "failure"), pull(3, watcher: "m1-a", state: "merged"),
            pull(4, watcher: "m1-a", draft: true, conflicts: true, ci: "failure"), pull(5, watcher: "m1-a", draft: true), pull(6, watcher: "m1-a", state: "closed"),
        ]
        let page = DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master, worker])], pullRequests: rows, workerLines: [:])
        let masterChips = page.groups[0].master.pullRequestChips
        expect(masterChips == DashboardPullRequestChips(open: 2, ciFailing: 1), "a master's chips count the pull requests it watches itself, not its workers' and not the daemon's group counts, got \(masterChips)")
        let workerChips = page.groups[0].workers[0].pullRequestChips
        expect(workerChips == DashboardPullRequestChips(open: 1, draft: 1, conflicts: 1, merged: 1, ciFailing: 2), "a worker's chips count its own pull requests by the daemon's rule, got \(workerChips)")
        expect(DashboardPullRequestChips().isEmpty && !workerChips.isEmpty, "no counts is no chips")
        expect(DashboardPullRequestChips.label(3) == "3" && DashboardPullRequestChips.label(9) == "9" && DashboardPullRequestChips.label(10) == "9+", "a count past nine reads 9+")
        expect(page.groups[0].master.drawn.pullRequestChips == masterChips && page.groups[0].master.drawn.pullRequests.all.count == 2, "a row draws both: its lines and its chips")
    }

    /// A header's facts come whole or not at all: a master gives up its model pill before its count, a worker its effort before its model, the title is
    /// never given up, and no variant shows a fact while one ranked above it is left out.
    private static func aHeaderGivesUpItsFactsWholeAndInOrder() {
        typealias Facts = DashboardHeaderFacts
        expect(Facts.master(hasWorkers: true) == [Facts(runtime: true, workerCount: true), Facts(workerCount: true), Facts()], "a master with workers drops its model pill, then its count")
        expect(Facts.master(hasWorkers: false) == [Facts(runtime: true), Facts()], "a master with none has no count to show, and drops its model pill")
        expect(Facts.worker(runtimeParts: 2) == [Facts(runtimeParts: 2), Facts(runtimeParts: 1), Facts(runtimeParts: 0)], "a worker drops its effort, then its model")
        expect(Facts.worker(runtimeParts: 1) == [Facts(runtimeParts: 1), Facts(runtimeParts: 0)] && Facts.worker(runtimeParts: 0) == [Facts()], "a worker with one part or none has fewer to give up")
        for variants in [Facts.master(hasWorkers: true), Facts.master(hasWorkers: false), Facts.worker(runtimeParts: 2)] {
            expect(variants.last == Facts(), "the last variant is the title alone")
        }
    }

    /// A column draws five lines at most: with more pull requests than that the fifth line reads `+n more`, n being those past the fourth.
    private static func aColumnCutsAtFiveLinesWithAMoreLine() {
        func column(_ count: Int) -> DashboardPullRequestColumn {
            DashboardPullRequestColumn(all: (1...max(count, 1)).prefix(count).map {
                DashboardPullRequestLine(id: "k\($0)", kind: .open, checks: nil, label: "#\($0) t", url: nil)
            })
        }
        for count in 0...5 {
            let one = column(count)
            expect(one.lines.count == count && one.more == 0 && one.moreLabel == nil && one.lineCount == count, "\(count) pull requests draw \(count) lines and no more line")
        }
        let six = column(6)
        expect(six.lines.map(\.id) == ["k1", "k2", "k3", "k4"] && six.more == 2 && six.moreLabel == "+2 more" && six.lineCount == 5, "six draw four and `+2 more` on the fifth line, got \(six.lines.count) lines and \(six.moreLabel ?? "none")")
        expect(column(12).moreLabel == "+8 more" && column(12).lineCount == DashboardPullRequestColumn.lineLimit, "twelve draw `+8 more`, still five lines")
    }

    private static func aRowDrawsAgainOnlyWhenWhatItDrawsChanges() {
        func entry(_ rows: [PullRequestRow]) -> DashboardRowEntry {
            let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working")
            let worker = TrackerSession(id: "m1-a", title: "w", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1")
            return DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master, worker])], pullRequests: rows, workerLines: [:]).entries[1]
        }
        let base = entry([pull(1, watcher: "m1-a")])
        let retitled = entry([pull(1, watcher: "m1-a", title: "A new title")])
        expect(retitled != base && !retitled.drawsSameAs(base), "a pull request's new title is drawn by its line")
        expect(!entry([pull(1, watcher: "m1-a", state: "merged")]).drawsSameAs(base), "a pull request that merged changes its icon, so the row draws again")
        expect(!entry([pull(1, watcher: "m1-a", ci: "failure")]).drawsSameAs(base), "a pull request whose CI fails does too")
        expect(!entry([pull(1, watcher: "m1-a"), pull(2, watcher: "m1-a")]).drawsSameAs(base), "and a second one")
        expect(entry([pull(1, watcher: "m1-a", ci: "pending")]).drawsSameAs(entry([pull(1, watcher: "m1-a", ci: "pending")])), "the same pull requests draw the same")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardListLayoutTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
