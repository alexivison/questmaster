import Foundation
import QuestmasterCore

/// What a Dashboard rebuild keeps and when it runs: the worker lines and the stripped messages are kept until their inputs change,
/// replies that change nothing cost nothing, and replies landing in one run-loop turn share one rebuild.
struct DashboardRebuildTests {
    static func run() {
        linesAreRebuiltOnlyWhenTheirInputsChange()
        aDayChangeRebuildsTheLines()
        strippedMessagesAreKeptByTheirSourceText()
        aReplyThatChangedNothingRebuildsNothing()
        repliesInOneTurnShareOneRebuild()
        aFilterChangeStillUpdatesTheRows()
        recordsOnlyStoresKeepRecordsButBuildNoHistory()
        aFoldedWorkerReadsNoLinesAndPullRequestsRebuildNone()
    }

    /// One store over `masters` masters with two workers each, with every feed and pull-request read it handed out kept, and its rebuild
    /// turns held in `scheduled` until a test runs them.
    private final class Rig {
        var sessions: [TrackerSession]
        var clock = Date(timeIntervalSince1970: 1_796_700_000)
        var scheduled: [() -> Void] = []
        var store: DashboardStore!
        var requests = DashboardRequests()

        init(masters: [String]) {
            sessions = masters.flatMap { id -> [TrackerSession] in
                var master = DashboardRebuildTests.session(id, role: "master", narration: "**\(id)** is *busy*")
                master.pullRequestsRev = "r1"
                return [master] + (0..<2).map { DashboardRebuildTests.session("\(id)-w\($0)", role: "worker", parent: id) }
            }
            store = DashboardStore(
                calendar: DashboardRebuildTests.tokyo,
                now: { [unowned self] in clock },
                schedule: { [unowned self] in scheduled.append($0) }
            )
            sync()
        }

        func sync(visible: Bool = true) {
            let next = store.sync(repos: [TrackerRepo(id: "r", name: "Repo", sessions: sessions)], isVisible: visible)
            requests.feeds += next.feeds
            requests.pullRequests += next.pullRequests
        }

        func feedRequest(_ master: String) -> WorkerFeedRequest {
            requests.feeds.last { $0.masterID == master }!
        }

        func pullRequest(_ master: String) -> PullRequestsRequest {
            requests.pullRequests.last { $0.sessionID == master }!
        }

        func receive(_ entries: [WorkerFeedEntry], master: String) {
            _ = store.receive(WorkerFeedPayload(entries: entries), for: feedRequest(master))
        }

        func runScheduled() {
            let runs = scheduled
            scheduled = []
            runs.forEach { $0() }
        }
    }

    private static func linesAreRebuiltOnlyWhenTheirInputsChange() {
        let rig = Rig(masters: ["m1", "m2"])
        let store = rig.store!
        let opened = store.lineBuildCount
        expect(opened == 4, "opening builds each worker's lines once, got \(opened)")
        rig.sync()
        rig.sync()
        expect(store.lineBuildCount == opened, "a runtime update that changes nothing builds no lines, got \(store.lineBuildCount - opened)")

        rig.receive([entry(0, "m1-w0", "say", "hello")], master: "m1")
        rig.runScheduled()
        expect(store.lineBuildCount == opened + 2, "entries for one master rebuild its two workers' lines and no other's, got \(store.lineBuildCount - opened)")
        expect(store.page.groups[0].workers[0].lines.map { $0.segments.map(\.text).joined() } == ["hello"], "and the row shows the new line")
        expect(store.page.groups[1].workers.allSatisfy { $0.lines.isEmpty }, "the other master's workers have none")

        let afterEntry = store.lineBuildCount
        rig.sessions[1].title = "renamed"
        rig.sync()
        expect(store.lineBuildCount == afterEntry + 2, "a worker's new name rebuilds its master's lines, got \(store.lineBuildCount - afterEntry)")

        let afterName = store.lineBuildCount
        store.toggleAction(at: WorkerLogAction.allCases.firstIndex(of: .message)!)
        expect(store.lineBuildCount == afterName + 4, "the Action filter changing rebuilds every worker's lines, got \(store.lineBuildCount - afterName)")
        expect(store.page.groups[0].workers[0].lines.count == 1, "the ticked action still shows its line")
        store.toggleAction(at: WorkerLogAction.allCases.firstIndex(of: .message)!)
        expect(store.page.groups[0].workers[0].lines.count == 1, "and unticking it shows it again")

        let beforeGone = store.lineBuildCount
        rig.sessions = rig.sessions.filter { $0.id != "m2" && $0.parentID != "m2" }
        rig.sync(visible: false)
        rig.sessions += [session("m2", role: "master"), session("m2-w0", role: "worker", parent: "m2")]
        rig.sync(visible: true)
        expect(store.lineBuildCount == beforeGone + 1, "a master that left while the page was hidden and came back is built afresh, got \(store.lineBuildCount - beforeGone)")
    }

    /// A worker reads its three newest entries whatever pull requests it owns (the row draws lines, not logs), so a pull request change builds no lines; a
    /// worker that folds (done, idle, stopped) draws a chip and reads nothing, and reads again when it works.
    private static func aFoldedWorkerReadsNoLinesAndPullRequestsRebuildNone() {
        let rig = Rig(masters: ["m1"])
        let store = rig.store!
        rig.receive((0..<30).map { entry(TimeInterval($0), "m1-w0", "say", "line \($0)") } + (0..<30).map { entry(TimeInterval($0), "m1-w1", "say", "other \($0)") }, master: "m1")
        rig.runScheduled()
        expect(store.page.groups[0].workers.map(\.lines.count) == [3, 3], "a working worker reads three entries, got \(store.page.groups[0].workers.map(\.lines.count))")
        let built = store.lineBuildCount
        _ = store.apply((1...5).map { row($0, watcher: "m1-w0") }, for: rig.pullRequest("m1"))
        rig.runScheduled()
        expect(store.page.groups[0].workers.map(\.lines.count) == [3, 3], "five pull requests change no log's size")
        expect(store.lineBuildCount == built, "and rebuild no lines, got \(store.lineBuildCount - built)")
        expect(store.page.groups[0].workers[0].pullRequestColumn.all.count == 5, "they show as the worker's five lines")
        rig.sessions[2].state = "done"
        rig.sync()
        rig.runScheduled()
        expect(store.page.groups[0].workers.map(\.lines.count) == [3, 0], "a worker that is done folds and carries no lines, got \(store.page.groups[0].workers.map(\.lines.count))")
        expect(store.page.groups[0].foldedWorkers.map(\.id) == ["m1-w1"] && store.page.groups[0].fullWorkers.map(\.id) == ["m1-w0"], "it stands in the quiet line")
        rig.sessions[2].state = "working"
        rig.sync()
        rig.runScheduled()
        expect(store.page.groups[0].workers.map(\.lines.count) == [3, 3], "and reads its lines again when it works")
    }

    private static func aDayChangeRebuildsTheLines() {
        let rig = Rig(masters: ["m"])
        let builds = rig.store.lineBuildCount
        rig.clock = rig.clock.addingTimeInterval(3_600)
        rig.sync()
        expect(rig.store.lineBuildCount == builds, "the same day keeps the lines")
        rig.clock = rig.clock.addingTimeInterval(24 * 3_600)
        rig.sync()
        expect(rig.store.lineBuildCount == builds + 2, "a new calendar day builds them again, got \(rig.store.lineBuildCount - builds)")
    }

    private static func strippedMessagesAreKeptByTheirSourceText() {
        let rig = Rig(masters: ["m1", "m2"])
        let store = rig.store!
        expect(store.stripCount == 2, "each master's message is stripped once, got \(store.stripCount)")
        expect(store.page.groups[0].master.message == "m1 is busy", "and shows as plain text, got \(store.page.groups[0].master.message)")
        rig.sync()
        rig.sync()
        expect(store.stripCount == 2, "the same text is not stripped again, got \(store.stripCount)")
        rig.sessions[0].narration = "**m1** is *done*"
        rig.sync()
        expect(store.stripCount == 3 && store.page.groups[0].master.message == "m1 is done", "a new text is, and only that master's, got \(store.stripCount)")
    }

    private static func aReplyThatChangedNothingRebuildsNothing() {
        let rig = Rig(masters: ["m"])
        let store = rig.store!
        let rebuilds = store.rebuildCount
        _ = store.receive(WorkerFeedPayload(), for: rig.feedRequest("m"))
        _ = store.apply([], for: rig.pullRequest("m"))
        expect(rig.scheduled.isEmpty, "empty replies ask for no rebuild")
        store.flushPendingRebuild()
        expect(store.rebuildCount == rebuilds, "so none runs, got \(store.rebuildCount - rebuilds)")

        rig.receive([entry(0, "m-w0", "say", "")], master: "m")
        expect(rig.scheduled.isEmpty, "entries the feed cannot read change nothing either")

        let rows = [row(1, watcher: "m")]
        rig.sessions[0].pullRequestsRev = "r2"
        rig.sync()
        _ = store.apply(rows, for: rig.pullRequest("m"))
        expect(rig.scheduled.count == 1, "new pull-request rows ask for a rebuild")
        rig.runScheduled()
        expect(store.page.groups[0].master.pullRequests.count == 1, "and the page shows them")

        rig.sessions[0].pullRequestsRev = "r3"
        rig.sync()
        let rebuilt = store.rebuildCount
        _ = store.apply(rows, for: rig.pullRequest("m"))
        expect(rig.scheduled.isEmpty && store.rebuildCount == rebuilt, "equal pull-request rows ask for none, and nothing runs")
    }

    private static func repliesInOneTurnShareOneRebuild() {
        let rig = Rig(masters: ["m1", "m2"])
        let store = rig.store!
        let rebuilds = store.rebuildCount
        rig.receive([entry(0, "m1-w0", "say", "one")], master: "m1")
        rig.receive([entry(1, "m2-w0", "say", "two")], master: "m2")
        _ = store.apply([row(1, watcher: "m1")], for: rig.pullRequest("m1"))
        expect(rig.scheduled.count == 1, "several replies schedule one turn, got \(rig.scheduled.count)")
        expect(store.rebuildCount == rebuilds, "and nothing ran inside them")
        rig.runScheduled()
        expect(store.rebuildCount == rebuilds + 1, "one rebuild ran, got \(store.rebuildCount - rebuilds)")
        expect(
            store.page.groups[0].workers[0].lines.count == 1 && store.page.groups[1].workers[0].lines.count == 1
                && store.page.groups[0].master.pullRequests.count == 1,
            "with all three replies in it"
        )
        rig.receive([entry(2, "m1-w0", "say", "three")], master: "m1")
        expect(rig.scheduled.count == 1, "a later reply schedules the next turn")

        // A sync that rebuilds first covers what a reply marked.
        let pending = store.rebuildCount
        rig.sync()
        expect(store.rebuildCount == pending + 1, "a sync rebuilds as it always did")
        rig.runScheduled()
        expect(store.rebuildCount == pending + 1, "and the turn that was waiting finds it done")

        // A hidden page marks nothing.
        rig.sync(visible: false)
        rig.receive([entry(3, "m1-w0", "say", "four")], master: "m1")
        expect(rig.scheduled.isEmpty, "a hidden page is not rebuilt for a reply")
    }

    private static func aFilterChangeStillUpdatesTheRows() {
        let rig = Rig(masters: ["m"])
        let store = rig.store!
        rig.receive([entry(0, "m-w0", "say", "hello"), entry(1, "m-w0", "thinking", "pondering"), entry(2, "m-w0", "action", "Bash")], master: "m")
        rig.runScheduled()
        func texts() -> [String] { store.page.groups[0].workers[0].lines.map { $0.segments.map(\.text).joined() } }
        expect(texts().count == 3, "nothing ticked shows all three, got \(texts())")
        store.toggleAction(at: WorkerLogAction.allCases.firstIndex(of: .thinking)!)
        expect(texts() == ["pondering"], "Thinking ticked narrows the rows at once, got \(texts())")
        store.clearActions()
        expect(texts().count == 3, "clearing the ticks widens them again, got \(texts())")
    }

    private static func recordsOnlyStoresKeepRecordsButBuildNoHistory() {
        let full = WorkerChatStore(calendar: tokyo)
        let light = WorkerChatStore(calendar: tokyo, recordsOnly: true)
        let sessions = [session("m", role: "master"), session("w", role: "worker", parent: "m")]
        let entries = (0..<30).map { entry(TimeInterval($0), "w", "say", "line \($0)") }
        let fullRequest = full.sync(selectedSessionID: "m", sessions: sessions, isVisible: true)!
        let lightRequest = light.sync(selectedSessionID: "m", sessions: sessions, isVisible: true)!
        _ = full.receive(WorkerFeedPayload(entries: entries), for: fullRequest)
        let before = light.recordsRevision
        _ = light.receive(WorkerFeedPayload(entries: entries), for: lightRequest)
        expect(light.recordsRevision != before, "entries move the revision")
        expect(light.lines.isEmpty && !full.lines.isEmpty, "a records-only store builds no history")
        expect(light.recentLines(forWorker: "w", limit: 3) == full.recentLines(forWorker: "w", limit: 3), "but serves the same recent lines")

        let revision = light.recordsRevision
        let bulk = (0..<(WorkerChatStore.maxRecords + 50)).map { entry(TimeInterval(100 + $0), "w", "say", "bulk \($0)") }
        let next = light.sync(selectedSessionID: "m", sessions: sessions, isVisible: true)
        expect(light.recordsRevision == revision, "a sync that changes nothing leaves the revision")
        _ = light.receive(WorkerFeedPayload(entries: bulk), for: next ?? lightRequest)
        expect(light.recentLines(forWorker: "w", limit: 1).first?.segments.map(\.text).joined() == "bulk \(WorkerChatStore.maxRecords + 49)", "the newest record is kept past the cap")
    }

    // MARK: - Fixtures

    private static let tokyo: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private static func session(_ id: String, role: String, parent: String = "", narration: String = "") -> TrackerSession {
        var made = TrackerSession(id: id, title: id, repoName: "Repo", agent: "claude", role: role, parentID: parent, narration: narration)
        if role == "worker" {
            // A worker that is working keeps its row (the idle and done ones fold, and read no lines).
            made.state = "working"
        }
        return made
    }

    private static func entry(_ seconds: TimeInterval, _ worker: String, _ kind: String, _ text: String) -> WorkerFeedEntry {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let base = DateComponents(calendar: tokyo, timeZone: tokyo.timeZone, year: 2026, month: 12, day: 8, hour: 9).date!
        return WorkerFeedEntry(timestamp: formatter.string(from: base.addingTimeInterval(seconds)), workerID: worker, workerTitle: worker, kind: kind, text: text)
    }

    private static func row(_ number: Int, watcher: String) -> PullRequestRow {
        let object: [String: Any] = [
            "key": "github.com/owner/repo#\(number)", "host": "github.com", "owner": "owner", "repo": "repo", "number": number,
            "watchers": [["session_id": watcher, "added_at": "2026-12-01T10:00:00Z"]],
            "status": [
                "state": "open", "draft": false, "additions": 1, "deletions": 2, "stale": false, "title": "PR \(number)",
                "updated_at": "2026-12-01T00:00:00Z", "review": "none", "ci": "none",
            ] as [String: Any],
        ]
        return try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardRebuildTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
