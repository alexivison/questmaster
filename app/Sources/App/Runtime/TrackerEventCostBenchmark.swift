#if DEBUG
import Darwin
import Foundation
import QuestmasterCore

/// A tracker event line the size of a real one: 30 active sessions, the rest stopped, masters with four workers each,
/// under four projects, and 200 artifacts. Rows are invented (example-app, no real data). `revision` changes one
/// session's `elapsed_ms`, so two lines with different revisions differ in that one session.
enum TrackerEventFixture {
    static let activeSessionCount = 30
    static let sessionsPerGroup = 5
    static let projectCount = 4
    static let artifactCount = 200
    /// The master a viewer is attached to, and the Worker Log's master.
    static let attachedID = "qm-m0000"

    /// The session whose row `revision` changes: the last row of the last project (the worst case for an equality walk),
    /// or the very first row.
    enum ChangedRow {
        case first
        case last
    }

    static func line(sessionCount: Int, revision: Int = 0, changedRow: ChangedRow = .last) -> Data {
        let changedIndex = changedRow == .first ? 0 : sessionCount - 1
        let sessions = (0..<sessionCount).map { row(index: $0, revision: $0 == changedIndex ? revision : 0, sessionCount: sessionCount) }
        let envelope: [String: Any] = [
            "protocol_version": ServeContract.protocolVersion,
            "type": "event",
            "topic": "tracker",
            "data": [
                "observed_at": "2026-12-05T10:00:00Z",
                "current": ["id": attachedID, "title": "Master 0", "session_type": "master"],
                "sessions": sessions,
                "projects": (0..<projectCount).map(project),
                "unlisted_folders": [] as [Any],
                "artifacts": (0..<artifactCount).map { artifact(index: $0, sessionCount: sessionCount) },
                "quests": [] as [Any],
                "health_limit_tokens": 250_000,
            ] as [String: Any],
        ]
        // sortedKeys keeps two lines of the same shape byte-comparable.
        return try! JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func sessionID(index: Int) -> String {
        index % sessionsPerGroup == 0 ? String(format: "qm-m%04d", index / sessionsPerGroup) : String(format: "qm-w%05d", index)
    }

    static func masterID(ofGroup group: Int) -> String {
        String(format: "qm-m%04d", group)
    }

    private static func projectIndex(group: Int) -> Int { group % projectCount }

    private static func projectPath(_ index: Int) -> String { "/Users/dev/Code/example-app-\(index)" }

    private static func project(_ index: Int) -> [String: Any] {
        ["id": projectPath(index) + "/.git", "name": "example-app-\(index)", "default_name": "example-app-\(index)", "path": projectPath(index), "color": ["indigo", "green", "orange", "violet"][index]]
    }

    private static func instant(_ seconds: Int) -> String {
        String(format: "2026-12-05T09:%02d:%02dZ", (seconds / 60) % 60, seconds % 60)
    }

    private static func row(index: Int, revision: Int, sessionCount: Int) -> [String: Any] {
        let group = index / sessionsPerGroup
        let isMaster = index % sessionsPerGroup == 0
        let isActive = group < activeSessionCount / sessionsPerGroup
        let project = projectIndex(group: group)
        let id = sessionID(index: index)
        var row: [String: Any] = [
            "id": id,
            "title": isMaster ? "Master \(group): ship the sync feature" : "Worker \(index): fix flaky retry",
            "status": isActive ? "active" : "stopped",
            "state": isActive ? (index % 2 == 0 ? "working" : "idle") : "stopped",
            "elapsed_ms": 734_000 + index + revision,
            "latest_activity": "Bash: go test ./...",
            "last_kind": isActive ? "PreToolUse" : "Stop",
            "worktree_path": "/Users/dev/wt/fix-retry-\(index)",
            "agent": ["claude", "codex", "pi"][index % 3],
            "worker_count": isMaster ? sessionsPerGroup - 1 : 0,
            "repo": [
                "identity": projectPath(project) + "/.git",
                "name": "example-app-\(project)",
                "color": ["indigo", "green", "orange", "violet"][project],
            ],
        ]
        if !isMaster {
            row["parent_id"] = masterID(ofGroup: group)
            row["mode"] = "headless"
            row["model"] = "claude-sonnet-5-5"
            row["reasoning_effort"] = "medium"
        } else {
            row["session_type"] = "master"
            row["mode"] = "tui"
            row["class"] = "wizard"
            row["display_color"] = "violet"
        }
        if isActive {
            row["elapsed_since"] = instant(index % 3000)
            row["last_chat_at"] = instant(1_000)
            row["narration"] = "Pinning the retry seed."
            row["requested_model"] = "sonnet"
            row["health"] = ["score": 0.7, "score_reason": "0.3 of 4 contexts spent, context 75K of 250K", "budget_tokens": 1_000_000, "spent_tokens": 300_000] as [String: Any]
            if index % 2 == 0 {
                row["cast"] = ["tool": "Bash", "started_at": "2026-12-05T09:59:48.529Z", "typical_ms": 6000] as [String: Any]
            }
            row["artifacts"] = (0..<artifactCount).filter { $0 % activeSessionCount == index % activeSessionCount && index < activeSessionCount }
                .map { artifact(index: $0, sessionCount: sessionCount) }
        }
        if isMaster {
            row["pull_requests_rev"] = "abcdef1234567890"
            row["pull_request_counts"] = ["open": 2, "merged": 3] as [String: Any]
        }
        return row
    }

    /// Artifact `index` belongs to the active session `index % 30`, so the attached master's own list holds 7 and the
    /// all-projects list holds all 200.
    private static func artifact(index: Int, sessionCount: Int) -> [String: Any] {
        let owner = index % activeSessionCount
        let ownerID = sessionID(index: owner)
        let project = projectIndex(group: owner / sessionsPerGroup)
        return [
            "id": String(format: "art-%04d", index),
            "kind": ["html", "markdown", "image"][index % 3],
            "path": "\(projectPath(project))-worktrees/docs/report-\(index).\(["html", "md", "png"][index % 3])",
            "label": "Report \(index)",
            "session_id": ownerID,
            "session_ids": [ownerID],
            "created_by_session_id": ownerID,
            "project_id": projectPath(project) + "/.git",
            "added_at": instant(index),
        ]
    }
}

/// What the app does with each tracker event, timed on this thread with the app's own types and no window.
/// Run: `QUESTMASTER_EVENT_COST_BENCHMARK=1 swift run -c release -Xswiftc -DDEBUG --package-path app Questmaster --run-logic-tests`
/// (the self-tests are DEBUG-only, so an optimised run defines it; a plain release build refuses the flag).
/// Prints a table and asserts nothing about time; the counts are asserted by `testTrackerEventCostFixture`.
@MainActor
enum TrackerEventCostBenchmark {
    static let runs = 20
    static let warmups = 3
    static let sizes = [500, 2_000]

    struct Timing {
        var wallMilliseconds: Double
        var cpuMilliseconds: Double
    }

    struct FeedCounts: Equatable {
        var requests = 0
        /// Workers a response read from the start of their log (no cursor on the request).
        var initialReads = 0
        var entries = 0
    }

    // MARK: report

    static func run() throws {
        print("TRACKER_EVENT_COST runs=\(runs) warmups=\(warmups) median wall/cpu ms, one thread, no window, no machine-load control")
        for size in sizes {
            let lineA = TrackerEventFixture.line(sessionCount: size, revision: 0)
            let lineB = TrackerEventFixture.line(sessionCount: size, revision: 1)
            let lineFirst = TrackerEventFixture.line(sessionCount: size, revision: 1, changedRow: .first)
            print(String(format: "SIZE sessions=%d line_bytes=%d session_row_bytes_per_session=%.0f (the line also carries %d artifacts)", size, lineA.count, rowBytesPerSession(lineA, size), TrackerEventFixture.artifactCount))
            let updateA = try decode(lineA)
            let updateB = try decode(lineB)
            let updateFirst = try decode(lineFirst)

            report(size, "1 decode one tracker line (socket queue, off main)", time(setup: { lineA }) { line in _ = try? ServeContract.update(fromLine: line) })
            report(size, "2a RuntimeStore.apply, differs in last session", time(setup: { storeApplied(updateA) }) { $0.apply(updateB) })
            report(size, "2b RuntimeStore.apply, differs in first session", time(setup: { storeApplied(updateA) }) { $0.apply(updateFirst) })
            report(size, "2c RuntimeStore.apply, identical snapshot", time(setup: { storeApplied(updateA) }) { $0.apply(updateA) })

            let snapshotA = storeApplied(updateA).snapshot
            let snapshotB = storeApplied(updateB).snapshot
            report(size, "3 TrackerRenderProjection.update, differs in one session", time(setup: { TrackerRenderProjection(snapshot: snapshotA) }) { _ = $0.update(snapshot: snapshotB) })
            report(size, "3a  of which repos equality check", time(setup: { snapshotA.tracker.repos }) { _ = $0 != snapshotB.tracker.repos })
            report(size, "3b  of which TrackerRenderer.tracker", time(setup: { snapshotB }) { _ = TrackerRenderer.tracker($0) })
            let rendered = TrackerRenderer.tracker(snapshotB)
            report(size, "3c  of which flatSessions + selectableSessions", time(setup: { rendered }) { _ = TrackerSessionShortcuts.selectableSessions(TrackerRenderer.flatSessions(in: $0)) })
            report(size, "3d RuntimeStore.apply + tracker observer (3 + avatar feed + selection)", time(setup: { observedStore(updateA) }) { $0.store.apply(updateB) })

            for scope in [ArtifactScope.session, .all] {
                report(size, "4 DockPaneModel.apply, \(TrackerEventFixture.artifactCount) artifacts, scope \(scope)", time(setup: { dockModel(snapshotA, scope: scope) }) { model in
                    model.apply(DockState(bottomVisible: true, dockContent: .artifactList, artifactScope: scope), snapshot: snapshotB, preferredArtifactSessionID: TrackerEventFixture.attachedID)
                })
            }

            let all = snapshotB.tracker.repos.flatMap(\.sessions)
            report(size, "5a WorkerChatStore.sync, open, group unchanged (incl. session flatMap)", time(setup: { chatStore(all) }) { store in
                _ = store.sync(selectedSessionID: TrackerEventFixture.attachedID, sessions: snapshotB.tracker.repos.flatMap(\.sessions), isVisible: true)
            })
            report(size, "5b PullRequestStore.sync (incl. session flatMap)", time(setup: { PullRequestStore() }) { store in
                _ = store.sync(selectedSessionID: TrackerEventFixture.attachedID, sessions: snapshotB.tracker.repos.flatMap(\.sessions), isVisible: true)
            })
        }

        for overlapped in [false, true] {
            let counts = addWorkersOneAtATime(workers: 12, entriesPerWorker: 100, overlapped: overlapped)
            let mode = overlapped ? "each worker added while the previous pull is in flight" : "each pull settles before the next worker"
            print("FEED add 12 workers one at a time, \(mode): requests=\(counts.requests) initial_reads=\(counts.initialReads) entries_returned=\(counts.entries)")
        }
        let feedTiming = time(setup: { 0 }) { _ in _ = addWorkersOneAtATime(workers: 12, entriesPerWorker: 100, overlapped: true) }
        print(String(format: "FEED store time for the overlapped run (100 entries per initial read): wall %.3f ms cpu %.3f ms", feedTiming.wallMilliseconds, feedTiming.cpuMilliseconds))
    }

    private static func report(_ size: Int, _ step: String, _ timing: Timing) {
        let label = step.padding(toLength: 80, withPad: " ", startingAt: 0)
        print(String(format: "TIMING sessions=%-5d %@ wall %8.3f ms  cpu %8.3f ms", size, label, timing.wallMilliseconds, timing.cpuMilliseconds))
    }

    static func rowBytesPerSession(_ line: Data, _ size: Int) -> Double {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let data = object["data"] as? [String: Any],
              let sessions = data["sessions"] else {
            return 0
        }
        let rows = (try? JSONSerialization.data(withJSONObject: sessions, options: [.withoutEscapingSlashes])) ?? Data()
        return Double(rows.count) / Double(size)
    }

    // MARK: fixtures

    static func decode(_ line: Data) throws -> RuntimeUpdate {
        guard let update = try ServeContract.update(fromLine: line) else {
            throw EventCostFailure("tracker line decoded no update")
        }
        return update
    }

    private static func storeApplied(_ update: RuntimeUpdate) -> RuntimeStore {
        let store = RuntimeStore(sourceLabel: "event-cost", currentTerminalSessionID: TrackerEventFixture.attachedID)
        store.apply(update)
        return store
    }

    /// A store with the tracker's observer: the projection, the avatar feed and selection recovery, as `SwiftUITracker` runs them.
    @MainActor private final class ObservedStore {
        let store: RuntimeStore
        var projection: TrackerRenderProjection
        var commandState = TrackerCommandState(selectedID: TrackerEventFixture.attachedID)
        let avatar = TrackerAvatarStage()
        var observation: RuntimeStoreObservation?

        init(_ update: RuntimeUpdate) {
            store = RuntimeStore(sourceLabel: "event-cost", currentTerminalSessionID: TrackerEventFixture.attachedID)
            store.apply(update)
            projection = TrackerRenderProjection(snapshot: store.snapshot)
            observation = store.observe { [unowned self] in
                let previousRows = projection.selectableRows
                _ = projection.update(snapshot: store.snapshot)
                let sessions = projection.sessions
                let attachedID = TerminalSessionChipResolver.cleanSessionID(store.avatarAttachedSessionID)
                avatar.observe(sessions: sessions, attachedID: attachedID)
                TrackerAvatarLibrary.prefetch(for: sessions, attachedID: attachedID, attachedPose: avatar.pose)
                commandState.recoverStaleSelection(previousRows: previousRows, rows: projection.selectableRows, currentTerminalSessionID: store.currentTerminalSessionID)
            }
        }
    }

    private static func observedStore(_ update: RuntimeUpdate) -> ObservedStore {
        ObservedStore(update)
    }

    private static func dockModel(_ snapshot: RuntimeSnapshot, scope: ArtifactScope) -> DockPaneModel {
        let model = DockPaneModel()
        model.apply(DockState(bottomVisible: true, dockContent: .artifactList, artifactScope: scope), snapshot: snapshot, preferredArtifactSessionID: TrackerEventFixture.attachedID)
        return model
    }

    private static func chatStore(_ sessions: [TrackerSession]) -> WorkerChatStore {
        let store = WorkerChatStore(calendar: Calendar(identifier: .gregorian))
        var next = store.sync(selectedSessionID: TrackerEventFixture.attachedID, sessions: sessions, isVisible: true)
        while let request = next {
            next = store.receive(feedResponse(for: request, workerIDs: request.visibleWorkerIDs, entriesPerWorker: 0).payload, for: request)
        }
        return store
    }

    // MARK: Worker Log feed requests

    /// A visible Worker Log gains `workers` workers one by one. `overlapped` adds the next worker before the previous pull's
    /// response arrives (a spawn burst); otherwise each pull settles first. The fake daemon answers as `workerfeed` does:
    /// a cursor for every worker under the master, and a whole first load for each one the request holds no cursor for.
    static func addWorkersOneAtATime(workers: Int, entriesPerWorker: Int, overlapped: Bool) -> FeedCounts {
        let store = WorkerChatStore(calendar: Calendar(identifier: .gregorian))
        var counts = FeedCounts()
        var sessions = [TrackerSession(id: TrackerEventFixture.attachedID, title: "Master", repoName: "example-app", agent: "claude", role: "master")]
        var inFlight: WorkerFeedRequest?

        func sync() {
            if let request = store.sync(selectedSessionID: TrackerEventFixture.attachedID, sessions: sessions, isVisible: true) {
                inFlight = request
            }
        }
        var counting = false
        func deliver() {
            guard let request = inFlight else { return }
            inFlight = nil
            let response = feedResponse(for: request, workerIDs: sessions.dropFirst().map(\.id), entriesPerWorker: entriesPerWorker)
            if counting {
                counts.requests += 1
                counts.initialReads += response.initialReads
                counts.entries += response.payload.entries.count
            }
            inFlight = store.receive(response.payload, for: request)
        }

        // The log opens on the master alone, and that first pull settles before the first worker arrives.
        sync()
        while inFlight != nil { deliver() }
        counting = true
        for index in 0..<workers {
            sessions.append(TrackerSession(id: String(format: "qm-w%05d", index), title: "Worker \(index)", repoName: "example-app", agent: "claude", role: "worker", parentID: TrackerEventFixture.attachedID))
            if overlapped {
                // The response to the request issued before this worker arrives only now.
                sync()
                if index > 0 { deliver() }
            } else {
                sync()
                while inFlight != nil { deliver() }
            }
        }
        while inFlight != nil { deliver() }
        return counts
    }

    private static func feedResponse(for request: WorkerFeedRequest, workerIDs: [String], entriesPerWorker: Int) -> (payload: WorkerFeedPayload, initialReads: Int) {
        var cursors: [String: WorkerFeedCursor] = [:]
        var thinkingCursors: [String: WorkerFeedCursor] = [:]
        var hasMore: [String: Bool] = [:]
        var entries: [WorkerFeedEntry] = []
        var initialReads = 0
        for workerID in workerIDs {
            hasMore[workerID] = false
            thinkingCursors[workerID] = WorkerFeedCursor(offset: 0, fileID: "thinking-\(workerID)")
            if let cursor = request.cursors[workerID], cursor.fileID?.isEmpty == false {
                cursors[workerID] = cursor
                continue
            }
            initialReads += 1
            cursors[workerID] = WorkerFeedCursor(offset: Int64(entriesPerWorker * 100), fileID: "state-\(workerID)")
            for line in 0..<entriesPerWorker {
                entries.append(WorkerFeedEntry(
                    timestamp: String(format: "2026-12-05T10:%02d:%02dZ", (line / 60) % 60, line % 60),
                    workerID: workerID,
                    workerTitle: nil,
                    kind: "say",
                    text: "Synthetic entry \(line) for \(workerID)"
                ))
            }
        }
        return (WorkerFeedPayload(entries: entries, cursors: cursors, thinkingCursors: thinkingCursors, hasMore: hasMore), initialReads)
    }

    // MARK: timing

    static func time<State>(setup: () -> State, _ body: (inout State) -> Void) -> Timing {
        for _ in 0..<warmups {
            var state = setup()
            body(&state)
        }
        var walls: [Double] = []
        var cpus: [Double] = []
        for _ in 0..<runs {
            var state = setup()
            let wallStart = DispatchTime.now().uptimeNanoseconds
            let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            body(&state)
            let cpuEnd = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let wallEnd = DispatchTime.now().uptimeNanoseconds
            walls.append(Double(wallEnd - wallStart) / 1_000_000)
            cpus.append(Double(cpuEnd - cpuStart) / 1_000_000)
        }
        return Timing(wallMilliseconds: median(walls), cpuMilliseconds: median(cpus))
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    // MARK: self-test

    /// The checks that run with the other self-tests: the line's shape and size, and the feed request counts. No time threshold.
    static func testFixtureAndCounts() throws {
        for size in sizes {
            let line = TrackerEventFixture.line(sessionCount: size)
                        try require((400...700).contains(rowBytesPerSession(line, size)), "a \(size)-session line has \(rowBytesPerSession(line, size)) session-row bytes per session, not near the real 490 (the 200 artifacts add a fixed share at small sizes)")
            let update = try decode(line)
            let sessions = update.tracker?.repos.flatMap(\.sessions) ?? []
            try require(sessions.count == size, "the line decoded \(sessions.count) of \(size) sessions")
            try require(sessions.filter { $0.lifecycle == "active" }.count == TrackerEventFixture.activeSessionCount, "the line should hold 30 active sessions")
            try require(update.tracker?.repos.count == TrackerEventFixture.projectCount, "the line should hold \(TrackerEventFixture.projectCount) projects")
            try require(update.tracker?.artifacts.count == TrackerEventFixture.artifactCount, "the line should hold \(TrackerEventFixture.artifactCount) artifacts")
            let changed = try decode(TrackerEventFixture.line(sessionCount: size, revision: 1))
            let changedRows = zip(sessions, changed.tracker?.repos.flatMap(\.sessions) ?? []).filter { $0 != $1 }
            try require(changedRows.count == 1, "a revision should change exactly one session, changed \(changedRows.count)")
        }

        let settled = addWorkersOneAtATime(workers: 12, entriesPerWorker: 5, overlapped: false)
        try require(settled.requests == 12, "12 workers added with each pull settled should take 12 requests, took \(settled.requests)")
        try require(settled.initialReads == 12, "each worker's log should be read from the start once, read \(settled.initialReads) times")
        let overlapped = addWorkersOneAtATime(workers: 12, entriesPerWorker: 5, overlapped: true)
        try require(overlapped.requests >= 12 && overlapped.initialReads >= 12, "an overlapped burst cannot read less than the settled one")
        try require(overlapped.requests <= 12 && overlapped.initialReads <= 24, "a burst should not repeat first reads (at most twice a worker), took \(overlapped.requests) requests and \(overlapped.initialReads) first reads")
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw EventCostFailure(message) }
    }
}

private struct EventCostFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
#endif
