import Foundation

/// A master's latest message as plain text, kept per master and keyed by the source text it was stripped from, so a rebuild that finds
/// the same message does not strip it again. One entry per master; `keep` drops a master's with it.
struct DashboardPlainTextCache {
    private var held: [String: (source: String, plain: String)] = [:]
    /// How many messages were stripped, for the tests.
    private(set) var strips = 0

    mutating func plain(_ source: String, for masterID: String) -> String {
        if let entry = held[masterID], entry.source == source {
            return entry.plain
        }
        let plain = DashboardPlainText.strip(source)
        held[masterID] = (source, plain)
        strips += 1
        return plain
    }

    mutating func keep(_ live: Set<String>) {
        held = held.filter { live.contains($0.key) }
    }
}

/// Each worker's row lines, kept until something they are built from changes: the master's feed records (`WorkerChatStore.recordsRevision`,
/// which also moves for the workers' names), the Action ticks, the calendar day (the lines' times are read in the calendar's zone), or how many
/// entries the worker's log may draw (`DashboardLogBudget.entries`, which follows its pull requests).
struct DashboardWorkerLinesCache {
    struct Key: Equatable {
        let masterID: String
        let recordsRevision: Int
        let excluded: Set<WorkerLogAction>
        let day: Date
        let limit: Int
    }

    private var held: [String: (key: Key, lines: [WorkerChatLine])] = [:]
    /// How many workers' lines were built, for the tests.
    private(set) var builds = 0

    mutating func lines(for workerID: String, key: Key, build: () -> [WorkerChatLine]) -> [WorkerChatLine] {
        if let entry = held[workerID], entry.key == key {
            return entry.lines
        }
        let lines = build()
        held[workerID] = (key, lines)
        builds += 1
        return lines
    }

    /// Drops the workers not in `workerIDs`.
    mutating func keep(workers workerIDs: Set<String>) {
        held = held.filter { workerIDs.contains($0.key) }
    }

    /// Drops the workers of a master not in `masterIDs`: a master that left and came back starts a new feed store whose revisions
    /// count from zero again.
    mutating func keep(masters masterIDs: Set<String>) {
        held = held.filter { masterIDs.contains($0.value.key.masterID) }
    }
}
