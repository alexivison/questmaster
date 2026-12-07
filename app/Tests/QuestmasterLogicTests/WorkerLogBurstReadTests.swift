import Foundation
import QuestmasterCore

/// What the Worker Log reads again when the visible worker set changes while a pull is in flight (a spawn burst). The fake
/// backend answers as `workerfeed` does: a worker with no cursor is read from the start, the visible workers read that way
/// share the newest 400 entries and the hidden ones the newest 150, and the rest read on from their cursors.
struct WorkerLogBurstReadTests {
    private static let visibleLimit = 400
    private static let hiddenLimit = 150

    static func run() {
        burstGivesWhatAColdReadGives()
        shortHistoriesAreReadOncePerWorker()
        workerReadHiddenThenShownIsReadAgainOnce()
        workerReadHiddenThatStaysHiddenIsReadAgainWhenShown()
        workerLeavingTheSetKeepsItsResultsAndIsNotReread()
        print("WorkerLogBurstReadTests: all tests passed")
    }

    // MARK: scenarios

    /// Four workers join one at a time, each while the previous pull is in flight, and their logs hold 660 entries between
    /// them, more than the visible cap. The lines are those of one cold read of the final set.
    private static func burstGivesWhatAColdReadGives() {
        let ids = ["w1", "w2", "w3", "w4"]
        let backend = FakeBackend(logs: blockLogs(ids: ids, rounds: 3, blockSize: 55))
        let burst = Drive(backend: backend)
        burst.join(ids, overlapped: true)
        expect(burst.lines == cold(backend: FakeBackend(logs: backend.logs), ids: ids), "the burst's lines should equal a cold read's")
        expect(!burst.lines.isEmpty, "the burst should show lines")
        expect(backend.initialReads.values.allSatisfy { $0 <= 2 }, "no worker should be read from the start more than twice, got \(backend.initialReads)")
        expect(backend.initialReads.values.reduce(0, +) <= 2 * ids.count, "the burst should read from the start at most twice a worker, got \(backend.initialReads)")
    }

    /// Histories under the hidden cap lose nothing when read as hidden, so the burst reads each worker from the start once.
    private static func shortHistoriesAreReadOncePerWorker() {
        let ids = (1...12).map { "w\($0)" }
        let backend = FakeBackend(logs: roundRobinLogs(ids: ids, count: 10))
        let burst = Drive(backend: backend)
        burst.join(ids, overlapped: true)
        expect(backend.initialReads == Dictionary(uniqueKeysWithValues: ids.map { ($0, 1) }), "each worker should be read from the start once, got \(backend.initialReads)")
        expect(burst.lines == cold(backend: FakeBackend(logs: backend.logs), ids: ids), "the burst's lines should equal a cold read's")
        expect(burst.requests <= ids.count + 2, "the burst should not make more requests than workers plus the opening and closing ones, made \(burst.requests)")
    }

    /// A worker the backend lists before the tracker shows it is read under the hidden cap. Shown by the time the response
    /// arrives, with its history cut by that cap, it is read once more, and only it.
    private static func workerReadHiddenThenShownIsReadAgainOnce() {
        var logs = roundRobinLogs(ids: ["w1", "w2"], count: 160)
        logs["w1"] = Array(logs["w1"]!.prefix(30))
        let backend = FakeBackend(logs: logs)
        let drive = Drive(backend: backend)
        drive.join(["w1"], overlapped: false)
        drive.backendJoin("w2")
        drive.pullAgain()
        drive.showInTracker("w2")
        drive.settle()
        expect(backend.initialReads == ["w1": 1, "w2": 2], "only the worker read hidden should be read again, got \(backend.initialReads)")
        expect(drive.lines == cold(backend: FakeBackend(logs: backend.logs), ids: ["w1", "w2"]), "the reread should leave a cold read's lines")
        expect(drive.store.lines.filter { $0.workerID == "w2" }.count == 160, "the worker should show its whole history, shown \(drive.store.lines.filter { $0.workerID == "w2" }.count) of 160 entries")
    }

    /// A worker read as hidden that the tracker shows only after the response was merged is read again on the next pull.
    private static func workerReadHiddenThatStaysHiddenIsReadAgainWhenShown() {
        let backend = FakeBackend(logs: roundRobinLogs(ids: ["w1", "w2"], count: 20))
        let drive = Drive(backend: backend)
        drive.join(["w1"], overlapped: false)
        drive.backendJoin("w2")
        drive.pullAgain()
        drive.settle()
        expect(drive.store.lines.allSatisfy { $0.workerID == "w1" }, "a hidden worker's lines should stay off the log")
        expect(backend.initialReads == ["w1": 1, "w2": 1], "the hidden worker should be read once so far, got \(backend.initialReads)")
        drive.showInTracker("w2")
        drive.settle()
        expect(backend.initialReads == ["w1": 1, "w2": 2], "showing the hidden worker should read it again once, got \(backend.initialReads)")
        expect(drive.lines == cold(backend: FakeBackend(logs: backend.logs), ids: ["w1", "w2"]), "the reread should leave a cold read's lines")
        drive.pullAgain()
        drive.settle()
        expect(backend.initialReads == ["w1": 1, "w2": 2], "the reread should not repeat, got \(backend.initialReads)")
    }

    /// A worker that leaves the set before its response keeps its first result, which the client trims as hidden, and no
    /// worker is read again.
    private static func workerLeavingTheSetKeepsItsResultsAndIsNotReread() {
        let backend = FakeBackend(logs: roundRobinLogs(ids: ["w1", "w2"], count: 30))
        let drive = Drive(backend: backend)
        for id in ["w1", "w2"] {
            drive.backendJoin(id)
            drive.track(id)
        }
        drive.sync()
        drive.hideFromTracker("w1")
        drive.sync()
        drive.settle()
        expect(backend.initialReads == ["w1": 1, "w2": 1], "a leaving worker should cause no reread, got \(backend.initialReads)")
        expect(drive.store.lines.allSatisfy { $0.workerID == "w2" } && drive.store.lines.count == 30, "only the remaining worker's lines should show")
        expect(drive.lines == cold(backend: FakeBackend(logs: backend.logs), ids: ["w2"]), "the remaining lines should equal a cold read of the final set")
        let next = drive.store.sync(selectedSessionID: "m", sessions: drive.sessions, isVisible: true)
        expect(next == nil, "the settled feed should not pull again")
    }

    // MARK: fixtures

    /// Worker logs of `rounds` rounds of one block per worker: a block is `blockSize` actions with names of its own inside
    /// one calendar minute, so each is one line and a cut falls inside a block.
    private static func blockLogs(ids: [String], rounds: Int, blockSize: Int) -> [String: [WorkerFeedEntry]] {
        var logs: [String: [WorkerFeedEntry]] = [:]
        for round in 0..<rounds {
            for (index, id) in ids.enumerated() {
                let block = round * ids.count + index
                for number in 0..<blockSize {
                    logs[id, default: []].append(entry(TimeInterval(block * 60 + number), id, "action", "T\(block)n\(number)"))
                }
            }
        }
        return logs
    }

    /// `count` says per worker, one second apart in turn, so no two entries share a time.
    private static func roundRobinLogs(ids: [String], count: Int) -> [String: [WorkerFeedEntry]] {
        var logs: [String: [WorkerFeedEntry]] = [:]
        for number in 0..<count {
            for (index, id) in ids.enumerated() {
                logs[id, default: []].append(entry(TimeInterval(number * ids.count + index), id, "say", "\(id) says \(number)"))
            }
        }
        return logs
    }

    /// The lines of a store that opens on all of `ids` at once and reads them in one pull.
    private static func cold(backend: FakeBackend, ids: [String]) -> [String] {
        let drive = Drive(backend: backend)
        drive.join(ids, overlapped: false, together: true)
        return drive.lines
    }

    private static func entry(_ seconds: TimeInterval, _ worker: String, _ kind: String, _ text: String) -> WorkerFeedEntry {
        WorkerFeedEntry(timestamp: timestamp(seconds), workerID: worker, workerTitle: nil, kind: kind, text: text)
    }

    private static func timestamp(_ seconds: TimeInterval) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: 1_800_000_000 + seconds))
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }

    /// A store, the tracker rows it sees and one request in flight at most, as the app drives it.
    private final class Drive {
        let store = WorkerChatStore(calendar: WorkerLogBurstReadTests.calendar)
        let backend: FakeBackend
        var sessions = [TrackerSession(id: "m", title: "Master", repoName: "Repo", agent: "claude", role: "master")]
        var inFlight: WorkerFeedRequest?
        var requests = 0

        init(backend: FakeBackend) {
            self.backend = backend
            sync()
            settle()
        }

        var lines: [String] {
            store.lines.map { "\($0.workerID)|\($0.time)|" + $0.segments.map(\.text).joined() }
        }

        func sync() {
            if let request = store.sync(selectedSessionID: "m", sessions: sessions, isVisible: true) {
                inFlight = request
            }
        }

        func deliver() {
            guard let request = inFlight else { return }
            inFlight = nil
            requests += 1
            inFlight = store.receive(backend.answer(request), for: request)
        }

        func settle() {
            while inFlight != nil { deliver() }
        }

        func backendJoin(_ id: String) {
            if !backend.manifest.contains(id) { backend.manifest.append(id) }
        }

        func track(_ id: String) {
            sessions.append(TrackerSession(id: id, title: "Worker \(id)", repoName: "Repo", agent: "claude", role: "worker", parentID: "m"))
        }

        func showInTracker(_ id: String) {
            track(id)
            sync()
        }

        func hideFromTracker(_ id: String) {
            sessions.removeAll { $0.id == id }
        }

        /// A tracker change that makes the store pull, as a worker's new chat line does.
        func pullAgain() {
            sessions = sessions.map { row in
                var row = row
                row.lastChatAt = (row.lastChatAt ?? Date(timeIntervalSince1970: 0)).addingTimeInterval(1)
                return row
            }
            sync()
        }

        /// Workers join the master and the tracker one at a time. Overlapped, each joins while the previous pull is in
        /// flight and that pull's response arrives only now; otherwise each pull settles first. Together, all join before
        /// the first pull.
        func join(_ ids: [String], overlapped: Bool, together: Bool = false) {
            for (index, id) in ids.enumerated() {
                backendJoin(id)
                track(id)
                if together { continue }
                sync()
                if overlapped {
                    if index > 0 { deliver() }
                } else {
                    settle()
                }
            }
            if together { sync() }
            settle()
        }
    }

    /// The backend's reading of worker logs under the shared first-read budgets.
    private final class FakeBackend {
        let logs: [String: [WorkerFeedEntry]]
        var manifest: [String] = []
        var initialReads: [String: Int] = [:]

        init(logs: [String: [WorkerFeedEntry]]) {
            self.logs = logs
        }

        func answer(_ request: WorkerFeedRequest) -> WorkerFeedPayload {
            let visible = Set(request.visibleWorkerIDs)
            var cursors: [String: WorkerFeedCursor] = [:]
            var hasMore: [String: Bool] = [:]
            var entries: [WorkerFeedEntry] = []
            var visibleFirst: [WorkerFeedEntry] = []
            var hiddenFirst: [WorkerFeedEntry] = []
            for id in manifest {
                let log = logs[id] ?? []
                hasMore[id] = false
                cursors[id] = WorkerFeedCursor(offset: Int64(log.count), fileID: "file-\(id)")
                if let cursor = request.cursors[id], cursor.fileID?.isEmpty == false {
                    entries += log.dropFirst(Int(cursor.offset))
                } else {
                    initialReads[id, default: 0] += 1
                    if visible.contains(id) {
                        visibleFirst = Self.newest(visibleFirst + log, WorkerLogBurstReadTests.visibleLimit)
                    } else {
                        hiddenFirst = Self.newest(hiddenFirst + log, WorkerLogBurstReadTests.hiddenLimit)
                    }
                }
            }
            entries += visibleFirst + hiddenFirst
            return WorkerFeedPayload(entries: Self.newest(entries, entries.count), cursors: cursors, hasMore: hasMore)
        }

        private static func newest(_ entries: [WorkerFeedEntry], _ limit: Int) -> [WorkerFeedEntry] {
            Array(entries.sorted { $0.timestamp < $1.timestamp }.suffix(limit))
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("WorkerLogBurstReadTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
