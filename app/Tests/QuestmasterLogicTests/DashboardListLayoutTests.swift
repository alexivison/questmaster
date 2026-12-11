import Foundation
import QuestmasterCore

/// The Battle Report list's layout decisions: which workers fold into a group's quiet line, the order the list and the cursor walk (the master,
/// the full worker rows, then the folded workers' chips), the pull request lines a row draws, and what makes a row draw again.
struct DashboardListLayoutTests {
    static func run() {
        foldedStatusesAreDoneIdleAndStopped()
        aGroupStandsMasterFullWorkersThenChips()
        theCursorWalksFullRowsThenChipsInOrder()
        aChipIsAStopLikeAnyRow()
        aChipTakesTheSessionKeysAndRecoversLikeAWorkerRow()
        aRowDrawsALineForEachPullRequestItWatches()
        aColumnCutsAtFiveLinesWithAMoreLine()
        chipsCountAMastersGroupAndAWorkersOwn()
        aHeaderGivesUpItsFactsWholeAndInOrder()
        aRowDrawsAgainOnlyWhenWhatItDrawsChanges()
        print("DashboardListLayoutTests: all tests passed")
    }

    private static func foldedStatusesAreDoneIdleAndStopped() {
        for (kind, folds) in [(TrackerStatusKind.done, true), (.idle, true), (.stopped, true), (.working, false), (.blocked, false), (.error, false), (.needsInput, false)] {
            expect(DashboardRowFold.folds(kind) == folds, "\(kind) \(folds ? "folds" : "keeps its row")")
        }
        // A working worker in a TUI is working: the mode does not matter.
        let tui = TrackerSession(id: "w", title: "w", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m", mode: "tui")
        expect(!DashboardRow(session: tui, kind: .worker, runtime: [], pullRequests: []).isFolded, "a working TUI worker keeps its row")
        var stopped = tui
        stopped.state = "stopped"
        stopped.lifecycle = "stopped"
        expect(DashboardRow(session: stopped, kind: .worker, runtime: [], pullRequests: []).isFolded, "a stopped worker folds")
        var waiting = tui
        waiting.state = "needs-input"
        expect(!DashboardRow(session: waiting, kind: .worker, runtime: [], pullRequests: []).isFolded, "a worker that needs input keeps its row")
        expect(!DashboardRow(session: stopped, kind: .master, runtime: [], pullRequests: []).isFolded, "a master never folds")
    }

    /// m1 has workers a (done), b (working), c (idle), d (blocked): the rows are m1, b, d, then the chips a and c.
    private static func page(states: [String] = ["done", "working", "idle", "blocked"], extra: [TrackerSession] = [], pulls: [PullRequestRow] = []) -> DashboardPage {
        var sessions = [TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working")]
        for (index, state) in states.enumerated() {
            sessions.append(TrackerSession(id: "m1-\(["a", "b", "c", "d", "e"][index])", title: "w", repoName: "A", agent: "claude", role: "worker", state: state, parentID: "m1"))
        }
        sessions += extra
        return DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: sessions)], pullRequests: pulls, workerLines: [:])
    }

    private static func aGroupStandsMasterFullWorkersThenChips() {
        let page = page()
        let group = page.groups[0]
        expect(group.rows.map(\.id) == ["m1", "m1-b", "m1-d", "m1-a", "m1-c"], "the group's order is the master, the full rows, then the chips, got \(group.rows.map(\.id))")
        expect(group.fullWorkers.map(\.id) == ["m1-b", "m1-d"] && group.foldedWorkers.map(\.id) == ["m1-a", "m1-c"], "the workers split by status, in the tracker's order")
        let items = page.items
        expect(items.map(\.id) == ["m1", "m1-b", "m1-d", "quiet-m1"], "the list draws the rows, then the quiet line, got \(items.map(\.id))")
        guard case .quiet(let line) = items[3] else {
            return expect(false, "the last item is the quiet line")
        }
        expect(line.chips.map(\.id) == ["m1-a", "m1-c"], "the line holds the chips in order")
        let entries = page.entries
        expect(entries.map(\.id) == ["m1", "m1-b", "m1-d", "m1-a", "m1-c"], "the cursor's stops are the same order")
        expect(entries.map(\.isFirstInGroup) == [true, false, false, false, false] && entries.map(\.isLastInGroup) == [false, false, false, false, true], "the last stop of the group is its last chip, so the last full row is not the panel's end")
        expect(entries.allSatisfy { $0.workerCount == 4 }, "the master's count includes the folded workers")
        expect(!DashboardPage(groups: [page.groups[0]]).items.isEmpty, "a page holds its items")
        let noQuiet = self.page(states: ["working"])
        expect(noQuiet.items.map(\.id) == ["m1", "m1-a"], "a group with nothing folded has no quiet line")
        let allQuiet = self.page(states: ["done", "idle"])
        expect(allQuiet.items.map(\.id) == ["m1", "quiet-m1"], "a group whose workers all fold is its master and the line")
        let lonely = self.page(states: [])
        expect(lonely.items.map(\.id) == ["m1"], "a master with no workers is a row alone")
    }

    private static func navigator(for page: DashboardPage) -> DashboardNavigator {
        let nav = DashboardNavigator()
        nav.update(rows: page.navRows, attachedSessionID: nil)
        return nav
    }

    private static func key(_ c: Character) -> Keymap.KeyPress {
        Keymap.KeyPress(keyCode: 0, character: String(c), modifiers: [])
    }

    private static func theCursorWalksFullRowsThenChipsInOrder() {
        let page = page(extra: [TrackerSession(id: "m2", title: "m2", repoName: "A", agent: "claude", role: "master", state: "idle")])
        let nav = navigator(for: page)
        expect(nav.cursorID == "m1", "the cursor starts on the first master")
        _ = nav.handle(key("l"))
        expect(nav.cursorID == "m1-b", "l goes to the group's first full worker, not a chip, got \(nav.cursorID ?? "nil")")
        var walked: [String] = []
        for _ in 0..<4 {
            _ = nav.handle(key("j"))
            walked.append(nav.cursorID ?? "nil")
        }
        expect(walked == ["m1-d", "m1-a", "m1-c", "m2"], "j walks the full rows, then the chips, then the next master, got \(walked)")
        nav.select("m1-c")
        _ = nav.handle(key("k"))
        expect(nav.cursorID == "m1-a", "k steps back along the chips")
        _ = nav.handle(key("k"))
        expect(nav.cursorID == "m1-d", "and from the first chip to the last full row")
        nav.select("m1-a")
        _ = nav.handle(key("h"))
        expect(nav.cursorID == "m1", "h from a chip goes back to its master")
        // A group of chips only: l goes to its first chip.
        let chipsOnly = navigator(for: self.page(states: ["done", "idle"]))
        _ = chipsOnly.handle(key("l"))
        expect(chipsOnly.cursorID == "m1-a", "l into a group of chips only lands on the first chip")
    }

    /// A chip's worker is a target of `e`, `E`, `d` and `y`, and a deleted chip's worker hands the cursor to the next chip, else the master.
    private static func aChipTakesTheSessionKeysAndRecoversLikeAWorkerRow() {
        let page = page()
        let nav = navigator(for: page)
        nav.select("m1-a")
        expect(nav.handle(Keymap.KeyPress(keyCode: 14, character: "e", modifiers: [])) == .sessionAction(.edit, "m1-a"), "e edits a chip's worker")
        expect(nav.handle(Keymap.KeyPress(keyCode: 2, character: "d", modifiers: [])) == .sessionAction(.delete, "m1-a"), "d deletes a chip's worker")
        expect(nav.handle(Keymap.KeyPress(keyCode: 16, character: "y", modifiers: [])) == .sessionAction(.copyID, "m1-a"), "y copies a chip's worker ID")
        func landing(lost: String, listed: [String]) -> String? {
            DashboardCursorRecovery.neighbour(of: lost, before: page.navRows, listed: Set(listed))
        }
        expect(landing(lost: "m1-a", listed: ["m1", "m1-b", "m1-d", "m1-c"]) == "m1-c", "a deleted chip hands over to the next chip")
        expect(landing(lost: "m1-c", listed: ["m1", "m1-b", "m1-d", "m1-a"]) == "m1", "the last chip hands over to the master")
        expect(landing(lost: "m1-d", listed: ["m1", "m1-b", "m1-a", "m1-c"]) == "m1-a", "the last full row hands over to the first chip")
        nav.select("m1-c")
        nav.update(rows: page.navRows.filter { $0.id != "m1-c" }, attachedSessionID: nil, neighbourOnLoss: true)
        expect(nav.cursorID == "m1", "the page's rebuild moves the cursor to the master when the last chip goes")
    }

    private static func aChipIsAStopLikeAnyRow() {
        let page = page()
        let nav = navigator(for: page)
        var intents: [DashboardScrollIntent] = []
        nav.onScrollAnchor = { intents.append($0) }
        expect(nav.click("m1-c", count: 1) == .none && nav.cursorID == "m1-c", "a click on a chip selects it")
        expect(nav.click("m1-a", count: 2) == .jump("m1-a"), "a double click on a chip jumps to it")
        nav.select("m1-a")
        expect(nav.handle(Keymap.KeyPress(keyCode: 36, character: "\r", modifiers: [])) == .jump("m1-a"), "Return on a chip jumps to it")
        expect(intents.isEmpty, "moving between a group's stops scrolls through the cursor's reveal, not the group's")
        let again = navigator(for: self.page(extra: [TrackerSession(id: "m2", title: "m2", repoName: "A", agent: "claude", role: "master", state: "idle")]))
        var moves: [DashboardScrollIntent] = []
        again.onScrollAnchor = { moves.append($0) }
        again.select("m2")
        again.select("m1-c")
        expect(moves == [.revealGroup(first: "m2", last: "m2"), .revealGroup(first: "m1", last: "m1-c")], "a group's reveal runs to its last chip, got \(moves)")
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
        expect(page.groups[0].master.drawn.pullRequestChips == masterChips && page.groups[0].master.drawn.pullRequests.all.count == 1, "a row draws both: its lines and its chips")
    }

    /// A header's facts come whole or not at all: a master gives up its project before its count, a worker its effort before its model, the title is
    /// never given up, and no variant shows a fact while one ranked above it is left out.
    private static func aHeaderGivesUpItsFactsWholeAndInOrder() {
        typealias Facts = DashboardHeaderFacts
        expect(Facts.master(hasWorkers: true) == [Facts(project: true, workerCount: true), Facts(workerCount: true), Facts()], "a master with workers drops its project, then its count")
        expect(Facts.master(hasWorkers: false) == [Facts(project: true), Facts()], "a master with none has no count to show, and drops its project")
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
        expect(six.chipMarks.map(\.id) == ["k1", "k2", "k3", "k4", "k5"] && column(3).chipMarks.count == 3, "a quiet chip draws a mark for each pull request, five at most")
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
