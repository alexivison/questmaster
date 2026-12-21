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
        aGroupDrawsALineForEachPullRequestOfItsRows()
        aGroupsColumnHasNoCap()
        theHeightSignatureChangesWithWhatChangesAHeight()
        aGroupsArtifactsAreItsRowsMergedNewestFirst()
        theColumnsHoldWhatTheDesignPlacesInThem()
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

    private static func pull(_ number: Int, watcher: String, state: String = "open", draft: Bool = false, conflicts: Bool = false, ci: String = "success", review: String = "none", stale: Bool = false, title: String = "PR") -> PullRequestRow {
        let object: [String: Any] = [
            "key": "github.com/owner/repo#\(number)", "host": "github.com", "owner": "owner", "repo": "repo", "number": number,
            "watchers": [["session_id": watcher, "added_at": "2026-12-01T10:00:00Z"]],
            "status": [
                "state": state, "draft": draft, "conflicts": conflicts, "additions": 1, "deletions": 2, "stale": stale, "title": title,
                "updated_at": "2026-12-01T00:00:00Z", "review": review, "ci": ci,
            ] as [String: Any],
        ]
        return try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
    }

    /// A group draws a line for each pull request its rows watch (a pull request shows once, on its watcher's row), in the Watcher's order, with the
    /// Watcher's marks (git state, review, CI colour); closed
    /// ones and ones with no status yet are not drawn. The lines carry no owner: the master's and the workers' stand in one list.
    private static func aGroupDrawsALineForEachPullRequestOfItsRows() {
        let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working")
        let worker = TrackerSession(id: "m1-a", title: "w", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1")
        let rows = [
            pull(1, watcher: "m1"), pull(2, watcher: "m1-a", ci: "failure"), pull(3, watcher: "m1-a", state: "merged", ci: "none"),
            pull(4, watcher: "m1-a", draft: true, conflicts: true, ci: "pending"), pull(5, watcher: "m1-a", draft: true), pull(6, watcher: "m1-a", state: "closed"),
        ]
        let page = DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master, worker])], pullRequests: rows, workerLines: [:])
        let lines = page.groups[0].pullRequestColumn.lines
        expect(lines.map(\.label) == ["#1 PR", "#2 PR", "#4 PR", "#5 PR", "#6 PR", "#3 PR"], "the group's lines are its rows' together in the Watcher's order, the closed one before the merged, got \(lines.map(\.label))")
        expect(lines.map { $0.git?.glyph } == [.gitOpen, .gitOpen, .ringChanges, .gitDraft, .gitClosed, .gitMerged], "each line has the Watcher's git icon, the conflicting draft one the red X ring alone, got \(lines.map { $0.git?.glyph })")
        expect(lines.map(\.ci) == [.green, .red, .amber, .green, .green, .line], "each line carries the Watcher's CI colour: passing, failing, running, passing, and the dim grey for no CI, got \(lines.map(\.ci))")
        expect(lines.allSatisfy { $0.review == PullRequestMark(glyph: .ringWaiting, tone: .amber) }, "a pull request with no review yet draws the Watcher's waiting ring")
        expect(lines[1].url?.absoluteString == "https://github.com/owner/repo/pull/2", "a line opens the pull request's page, got \(String(describing: lines[1].url))")
        expect(DashboardPullRequestColumn().isEmpty && !page.groups[0].pullRequestColumn.isEmpty, "a group with none has no column")
        let noStatus = try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: [
            "key": "github.com/owner/repo#9", "host": "github.com", "owner": "owner", "repo": "repo", "number": 9, "watchers": [],
        ] as [String: Any]))
        expect(DashboardPullRequestColumn(rows: PullRequestDisplayRow.make(from: [noStatus], selectedSessionID: nil, sessions: [])).lines.count == 1, "a pull request not polled yet is drawn, as the Watcher lists it")
        // A status filter hides rows only (decided 2026-12-16): the master stays with the one worker's rows gone, and the column still has every line.
        let idleWorker = TrackerSession(id: "m1-a", title: "w", repoName: "A", agent: "claude", role: "worker", state: "idle", parentID: "m1")
        let unfiltered = DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master, idleWorker])], pullRequests: rows, workerLines: [:])
        let filtered = unfiltered.filtered(toStatuses: [.working])
        expect(filtered.groups.count == 1 && filtered.groups[0].workers.isEmpty, "the idle worker's row is hidden, got \(filtered.groups.map(\.workers.count))")
        expect(filtered.groups[0].pullRequestColumn == unfiltered.groups[0].pullRequestColumn && filtered.groups[0].pullRequestColumn.lines.count == lines.count, "a hidden worker's pull requests stay in the column")
        expect(filtered.groups[0].allPullRequests.count == unfiltered.groups[0].allPullRequests.count, "and in the pane's list")
        expect(filtered.groups[0].rows.allSatisfy { $0.pullRequests.count == unfiltered.groups[0].rows[0].pullRequests.count }, "a row keeps only its own pull requests (the narrow list's chips)")
        expect(filtered.groups[0].entries.allSatisfy { $0.workerCount == 0 }, "the header counts the rows shown")
        expect(DashboardGroupColumns(group: filtered.groups[0], columnShown: true).left == .pullRequests, "a card with every worker filtered out lays out as a card with no workers: the pull requests take the left column")
    }

    /// There is no cap on the group's column: a tall card is rare, and every pull request has its line.
    private static func aGroupsColumnHasNoCap() {
        let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working")
        let rows = (1...9).map { pull($0, watcher: "m1") }
        let page = DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master])], pullRequests: rows, workerLines: [:])
        expect(page.groups[0].pullRequestColumn.lines.count == 9, "nine pull requests draw nine lines, got \(page.groups[0].pullRequestColumn.lines.count)")
    }

    /// The list animates its rows' move when this changes, and not for a change that cannot move a row (a state colour, a title).
    private static func theHeightSignatureChangesWithWhatChangesAHeight() {
        let base = page().heightSignature()
        expect(base == page().heightSignature(), "the same page has the same signature")
        expect(base != page(states: ["done", "working", "idle"]).heightSignature(), "a worker leaving changes it")
        expect(base != page(pulls: [pull(1, watcher: "m1")]).heightSignature(), "a pull request arriving changes it")
        expect(base == page(states: ["working", "done", "blocked", "idle"]).heightSignature(), "a state change alone does not")
        let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working", artifacts: [artifact("a", at: "2026-12-10T09:00:00Z")])
        let withArtifact = DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master])], pullRequests: [], workerLines: [:]).heightSignature()
        let without = DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working")])], pullRequests: [], workerLines: [:]).heightSignature()
        expect(withArtifact != without, "an artifact arriving changes it")
        expect(DashboardHeightMotion.animates(from: base, to: page(states: ["done", "working", "idle"]).heightSignature()), "a worker leaving animates")
        expect(!DashboardHeightMotion.animates(from: base, to: base), "no change, no animation")
        expect(!DashboardHeightMotion.animates(from: nil, to: base), "the first layout does not animate")
        expect(DashboardHeightMotion.animates(from: base, to: base + base), "a group joining the page animates (a filter removed)")
        expect(DashboardHeightMotion.animates(from: base + base, to: base), "a group leaving the page animates (a filter added)")
    }

    private static func artifact(_ name: String, at: String, project: String = "p1", session: String = "m1") -> ArtifactReference {
        ArtifactReference(kind: "markdown", path: "/tmp/\(name).md", label: name, sessionID: session, projectID: project, addedAt: at)
    }

    /// A group lists the artifacts of its rows, the same list the detail pane shows for the master: one registered to two rows once, newest first, each
    /// with its project's name and colour (the group's name for an unknown project), none cut.
    private static func aGroupsArtifactsAreItsRowsMergedNewestFirst() {
        let shared = artifact("shared", at: "2026-12-10T09:00:00Z")
        let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working", artifacts: [shared, artifact("old", at: "2026-12-01T09:00:00Z")])
        let worker = TrackerSession(
            id: "m1-a", title: "w", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1",
            artifacts: [shared, artifact("new", at: "2026-12-12T09:00:00Z", project: "gone"), artifact("odd", at: "not a time")]
        )
        let repos = [TrackerRepo(id: "r", name: "A", sessions: [master, worker])]
        let page = DashboardModel.build(repos: repos, pullRequests: [], workerLines: [:], projectNames: ["p1": "Dotfiles"], projectColors: ["p1": "green"])
        let listed = page.groups[0].artifacts
        expect(listed.map(\.artifact.label) == ["new", "shared", "old", "odd"], "newest first, the shared one once, an unreadable time last, got \(listed.map(\.artifact.label))")
        expect(listed.map(\.projectName) == ["A", "Dotfiles", "Dotfiles", "Dotfiles"], "an artifact's project name is its project's, the group's for an unknown one, got \(listed.map(\.projectName))")
        expect(listed.map(\.projectColor) == ["", "green", "green", "green"], "and its colour is the project's, none for an unknown one")
        let pane = DashboardPaneArtifacts.make(sessions: [master, worker], projectNames: ["p1": "Dotfiles"], projectColors: ["p1": "green"], fallbackProjectName: "A")
        expect(pane.listed == listed, "the list is the one the pane shows for the master")
        let many = (0..<9).map { artifact("a\($0)", at: "2026-12-0\(1 + $0 % 9)T09:00:00Z") }
        let big = DashboardModel.build(
            repos: [TrackerRepo(id: "r", name: "A", sessions: [TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working", artifacts: many)])],
            pullRequests: [], workerLines: [:]
        )
        expect(big.groups[0].artifacts.count == 9, "none is cut")
        // A status filter hides rows only (decided 2026-12-16): a hidden worker's artifacts stay in the list.
        let idle = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "idle", artifacts: [artifact("mine", at: "2026-12-10T09:00:00Z")])
        let done = TrackerSession(id: "m1-a", title: "w", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1", artifacts: [artifact("theirs", at: "2026-12-11T09:00:00Z", session: "m1-a")])
        let both = DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [idle, done])], pullRequests: [], workerLines: [:])
        expect(both.groups[0].artifacts.count == 2, "both rows' artifacts show")
        let hiding = both.filtered(toStatuses: [.idle]).groups[0]
        expect(hiding.workers.isEmpty && hiding.artifacts == both.groups[0].artifacts, "a worker the status filter hides keeps its artifacts in the list")
    }

    /// What the card holds in each of the design's states: workers hold the left column and their pull requests and artifacts share the right; with
    /// no workers the artifacts take the left column and the pull requests the right; an empty column is not there; a narrow list has no right column.
    private static func theColumnsHoldWhatTheDesignPlacesInThem() {
        typealias C = DashboardGroupColumns
        func columns(_ workers: Int, _ pulls: Int, _ artifacts: Int, shown: Bool = true) -> C {
            C(workerCount: workers, pullRequestCount: pulls, artifactCount: artifacts, columnShown: shown)
        }
        let nothing = columns(0, 0, 0)
        expect(nothing.left == .nothing && !nothing.hasRight && !nothing.hasLower, "Nothing: the master's row is the whole card")
        let pullsOnly = columns(0, 2, 0)
        expect(pullsOnly.left == .pullRequests && !pullsOnly.hasRight && !pullsOnly.rightPullRequests && !pullsOnly.rightArtifacts && pullsOnly.hasLower, "No Workers, PRs alone: the pull requests in two columns across the card, no right column")
        expect(columns(0, 2, 0, shown: false).left == .nothing, "and a narrow list lists none (the header's chips count them)")
        let both = columns(0, 5, 5)
        expect(both.left == .artifacts && both.rightPullRequests && !both.rightArtifacts, "No Workers, PRs and artifacts: the artifacts in the left column, the pull requests in the right")
        expect(columns(0, 0, 5).left == .artifacts && !columns(0, 0, 5).hasRight, "No workers, artifacts alone: the left column, full width")
        let alone = columns(1, 0, 0)
        expect(alone.left == .workers && !alone.hasRight, "1 Worker: no column is drawn")
        expect(alone.reservesColumnRoom && alone.hasColumnRoom, "1 Worker with nothing for the column: its room stays empty, so the worker row stops at the health bar's end (decided 2026-12-16)")
        let narrowAlone = columns(1, 0, 0, shown: false)
        expect(!narrowAlone.reservesColumnRoom && !narrowAlone.hasColumnRoom, "a narrow list has no column at all: the workers take the card's width")
        expect(!columns(0, 0, 0).reservesColumnRoom && !columns(0, 0, 5).reservesColumnRoom && !columns(0, 2, 0).reservesColumnRoom, "no workers, nothing beside them: nothing to reserve")
        expect(!columns(2, 3, 0).reservesColumnRoom && columns(2, 3, 0).hasColumnRoom && columns(2, 0, 3).hasColumnRoom && !columns(2, 0, 3).reservesColumnRoom, "a drawn column is the room, nothing is reserved besides it")
        let onePulls = columns(1, 2, 0)
        expect(onePulls.left == .workers && onePulls.rightPullRequests && !onePulls.rightArtifacts, "1 Worker, PRs: the right column holds the pull requests")
        let full = columns(4, 5, 5)
        expect(full.left == .workers && full.rightPullRequests && full.rightArtifacts, "Workers, PRs and artifacts: the right column holds both, the pull requests first")
        expect(columns(2, 0, 5).rightArtifacts && !columns(2, 0, 5).rightPullRequests, "workers with artifacts alone: the artifacts in the right column")
        let narrow = columns(4, 5, 5, shown: false)
        expect(narrow.left == .workers && !narrow.hasRight, "a narrow list keeps the workers and drops the right column")
        expect(columns(0, 5, 5, shown: false).left == .nothing && !columns(0, 5, 5, shown: false).hasLower, "a narrow list with no workers shows no artifacts and no column")
    }

    /// A narrow list draws the counts as chips of the pull requests the row watches, so a pull request counts on one row only: each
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
        expect(page.groups[0].master.drawn.pullRequestChips == masterChips, "a row draws its chips")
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

    private static func aRowDrawsAgainOnlyWhenWhatItDrawsChanges() {
        func entry(_ rows: [PullRequestRow]) -> DashboardRowEntry {
            let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working")
            let worker = TrackerSession(id: "m1-a", title: "w", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1")
            return DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master, worker])], pullRequests: rows, workerLines: [:]).entries[1]
        }
        let base = entry([pull(1, watcher: "m1-a")])
        let retitled = entry([pull(1, watcher: "m1-a", title: "A new title")])
        expect(retitled != base, "a pull request's new title is a change of the page")
        expect(retitled.drawsSameAs(base), "a row draws chips only, so a new title redraws no row: the group's column draws it")
        expect(!entry([pull(1, watcher: "m1-a", state: "merged")]).drawsSameAs(base), "a pull request that merged changes the row's chips, so the row draws again")
        expect(!entry([pull(1, watcher: "m1-a", ci: "failure")]).drawsSameAs(base), "a pull request whose CI fails does too")
        expect(!entry([pull(1, watcher: "m1-a"), pull(2, watcher: "m1-a")]).drawsSameAs(base), "and a second one")
        expect(entry([pull(1, watcher: "m1-a", ci: "pending")]).drawsSameAs(entry([pull(1, watcher: "m1-a", ci: "pending")])), "the same pull requests draw the same")
        func group(_ rows: [PullRequestRow]) -> DashboardGroup {
            let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working")
            let worker = TrackerSession(id: "m1-a", title: "w", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1")
            return DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master, worker])], pullRequests: rows, workerLines: [:]).groups[0]
        }
        let plain = group([pull(1, watcher: "m1-a")])
        expect(!group([pull(1, watcher: "m1-a", title: "A new title")]).drawsSameAs(plain), "the group draws a pull request's new title")
        expect(group([pull(1, watcher: "m1-a")]).drawsSameAs(plain), "and the same pull requests draw the same")
        // Every fact a line draws redraws the group: its CI alone, its review alone, its state, and a row going stale. A card that kept an old green
        // while the pane (which compares `==`) showed the new CI would disagree with it.
        let running = group([pull(1, watcher: "m1-a", ci: "pending")])
        expect(!running.drawsSameAs(group([pull(1, watcher: "m1-a", ci: "success")])), "a CI that went from running to passing redraws the group")
        expect(running.pullRequestColumn != group([pull(1, watcher: "m1-a", ci: "success")]).pullRequestColumn, "and changes the column")
        expect(!plain.drawsSameAs(group([pull(1, watcher: "m1-a", review: "approved")])), "a review alone redraws the group")
        expect(!plain.drawsSameAs(group([pull(1, watcher: "m1-a", state: "merged")])), "a merge redraws the group")
        expect(!plain.drawsSameAs(group([pull(1, watcher: "m1-a", stale: true)])), "a row going stale redraws the group")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardListLayoutTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
