import Foundation
import QuestmasterCore
import Testing

/// Skipped unless asked for: `QM_LOG_PERF_BENCH=1 swift test -c release --package-path app --filter LogPerformanceBenchmark`.
/// Inputs and timed operations stay in memory; no app instance or live state is used.
struct LogPerformanceBenchmark {
    private static let workerCount = 8
    private static let receiveIterations = 15
    private static let questIterations = 21

    @Test(.enabled(if: ProcessInfo.processInfo.environment["QM_LOG_PERF_BENCH"] == "1", "set QM_LOG_PERF_BENCH=1 to run it"))
    static func printsMedians() throws {
        let entries = syntheticEntries(count: 3_200)
        let boundedEntries = Array(entries.suffix(WorkerChatStore.maxRecords))
        let fractionalEntries = Array(syntheticEntries(count: 3_200, fractional: true).suffix(WorkerChatStore.maxRecords))
        let fullSamples = try receiveSamples(entries: entries)
        let boundedSamples = try receiveSamples(entries: boundedEntries)
        let fractionalSamples = try receiveSamples(entries: fractionalEntries)
        let questSamples = questSyncSamples()
        print("WorkerChatStore.receive, 3200 synthetic entries: median \(milliseconds(fullSamples)) ms, n=\(fullSamples.count)")
        print("WorkerChatStore.receive, newest 400 of those entries: median \(milliseconds(boundedSamples)) ms, n=\(boundedSamples.count)")
        print("WorkerChatStore.receive, newest 400 with fractional timestamps: median \(milliseconds(fractionalSamples)) ms, n=\(fractionalSamples.count)")
        print("QuestLogStore.sync, 500 synthetic 1 KiB quests, unchanged no-match filter: median \(milliseconds(questSamples)) ms, n=\(questSamples.count)")
    }

    private static func receiveSamples(entries: [WorkerFeedEntry]) throws -> [Double] {
        for _ in 0..<3 { _ = try receiveOnce(entries: entries) }
        return try (0..<receiveIterations).map { _ in try receiveOnce(entries: entries) }
    }

    private static func receiveOnce(entries: [WorkerFeedEntry]) throws -> Double {
        let store = WorkerChatStore(calendar: Calendar(identifier: .gregorian))
        let sessions = [TrackerSession(id: "synthetic-master", title: "Synthetic Master", repoName: "example-app", agent: "claude", role: "master")]
            + (0..<workerCount).map { index in
                TrackerSession(id: "synthetic-worker-\(index)", title: "Synthetic Worker \(index)", repoName: "example-app", agent: "codex", role: "worker", parentID: "synthetic-master")
            }
        guard let request = store.sync(selectedSessionID: "synthetic-master", sessions: sessions, isVisible: true) else {
            throw TestFailure("synthetic Worker Log setup did not produce a request")
        }
        let started = DispatchTime.now().uptimeNanoseconds
        _ = store.receive(WorkerFeedPayload(entries: entries), for: request)
        return Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
    }

    private static func questSyncSamples() -> [Double] {
        let quests = (0..<500).map { index in
            let prefix = "Synthetic quest \(index) "
            return QuestItem(
                id: "synthetic-quest-\(index)",
                content: prefix + String(repeating: "x", count: 1_024 - prefix.count),
                projectID: "synthetic-project",
                projectName: "Synthetic Project",
                createdAt: String(format: "2026-11-%02dT12:00:00Z", index % 27 + 1)
            )
        }
        let filter = QuestListFilter(text: "zzzz-never-present")
        let store = QuestLogStore()
        store.sync(quests: freshQuests(quests), repos: [], filter: filter)
        for _ in 0..<3 { store.sync(quests: freshQuests(quests), repos: [], filter: QuestListFilter(text: filter.text)) }
        return (0..<questIterations).map { _ in
            let snapshot = freshQuests(quests)
            let nextFilter = QuestListFilter(text: filter.text)
            let started = DispatchTime.now().uptimeNanoseconds
            store.sync(quests: snapshot, repos: [], filter: nextFilter)
            return Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        }
    }

    private static func freshQuests(_ quests: [QuestItem]) -> [QuestItem] {
        quests.map { quest in
            QuestItem(
                id: String(decoding: Array(quest.id.utf8), as: UTF8.self),
                content: String(decoding: Array(quest.content.utf8), as: UTF8.self),
                attachments: quest.attachments,
                types: quest.types,
                size: quest.size,
                projectID: quest.projectID,
                projectPath: quest.projectPath,
                projectName: quest.projectName,
                createdAt: quest.createdAt,
                updatedAt: quest.updatedAt,
                sessionID: quest.sessionID
            )
        }
    }

    private static func syntheticEntries(count: Int, fractional: Bool = false) -> [WorkerFeedEntry] {
        (0..<count).map { index in
            let prefix = "Synthetic log entry \(index) "
            let fraction = fractional ? String(format: ".%09d", (index * 12_345_679) % 1_000_000_000) : ""
            return WorkerFeedEntry(
                timestamp: String(format: "2026-11-27T12:%02d:%02d", (index / 60) % 60, index % 60) + fraction + "Z",
                workerID: "synthetic-worker-\(index % workerCount)",
                workerTitle: "Synthetic Worker \(index % workerCount)",
                kind: "say",
                text: prefix + String(repeating: "x", count: 1_024 - prefix.count)
            )
        }
    }

    private static func milliseconds(_ samples: [Double]) -> String {
        let sorted = samples.sorted()
        let middle = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        return String(format: "%.4f", median)
    }
}
