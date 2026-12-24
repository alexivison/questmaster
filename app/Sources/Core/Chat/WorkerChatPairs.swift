import Foundation

/// The records that share one line with another record of their worker: a Done behind closing words, a compaction's end, and
/// a sub-agent's dismiss and task. The folded record draws no line of its own; the line keeps the other one's id, time and
/// place, and lists both as its sources. These pairs are decided over all the records, before the filter cuts any, so a line reads the
/// same whatever the Action boxes show. A Done also takes its turn's time here.
enum WorkerChatPairs {
    /// A sub-agent by its id, or by its familiar name for entries written without one.
    private struct SubAgent: Hashable {
        let workerID: String
        var id = ""
        var name = ""
    }

    /// `records` must already be in chronological order.
    static func folding(_ records: [WorkerChatRecord]) -> [WorkerChatRecord] {
        var folded: [WorkerChatRecord] = []
        folded.reserveCapacity(records.count)
        // Each worker's record directly before the one in hand, when it is words a Done can take.
        var closingWords: [String: Int] = [:]
        var turnStarts: [String: Date] = [:]
        var openCompactions: [String: Int] = [:]
        var openSummons: [SubAgent: [Int]] = [:]
        // A task can land before or after its summon, so all are read first.
        var tasks: [SubAgent: WorkerChatRecord] = [:]
        for record in records where record.kind == .subagentTask && !record.subagentID.isEmpty {
            tasks[subAgent(record)] = record
        }
        for var record in records {
            // Skipped before anything, so one never comes between a say and its Done.
            if record.kind == .subagentTask {
                continue
            }
            let workerID = record.workerID
            let words = closingWords.removeValue(forKey: workerID)
            switch record.kind {
            case .say, .message:
                closingWords[workerID] = folded.count
            case .status(.working):
                turnStarts[workerID] = record.timestamp
            case .done:
                let turn = turnStarts[workerID].map { milliseconds(from: $0, to: record.timestamp) }
                if let words {
                    folded[words].kind = .done(closing: folded[words].text)
                    folded[words].elapsedMS = turn
                    folded[words].pairedSequence = record.sequence
                    continue
                }
                record.elapsedMS = turn
            case .compact(.started, _, _):
                openCompactions[workerID] = folded.count
            case .compact(let phase, let trigger, let durationMS):
                if let start = openCompactions.removeValue(forKey: workerID), case .compact(_, let startTrigger, _) = folded[start].kind {
                    folded[start].kind = .compact(phase: phase, trigger: startTrigger.isEmpty ? trigger : startTrigger, durationMS: durationMS)
                    folded[start].pairedSequence = record.sequence
                    continue
                }
            case .summon:
                if record.detail.isEmpty, let task = tasks[subAgent(record)] {
                    record.detail = task.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    record.taskSequence = task.sequence
                }
                openSummons[subAgent(record), default: []].append(folded.count)
            case .dismiss:
                // Its own summon by id; else the newest summon of that name still out that has none.
                if let summon = openSummons[subAgent(record)]?.popLast() ?? openSummons[namedSubAgent(record)]?.popLast() {
                    folded[summon].elapsedMS = milliseconds(from: folded[summon].timestamp, to: record.timestamp)
                    folded[summon].pairedSequence = record.sequence
                    continue
                }
            default:
                break
            }
            folded.append(record)
        }
        return folded
    }

    private static func subAgent(_ record: WorkerChatRecord) -> SubAgent {
        record.subagentID.isEmpty ? namedSubAgent(record) : SubAgent(workerID: record.workerID, id: record.subagentID)
    }

    private static func namedSubAgent(_ record: WorkerChatRecord) -> SubAgent {
        SubAgent(workerID: record.workerID, name: record.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func milliseconds(from start: Date, to end: Date) -> Int {
        Int(end.timeIntervalSince(start) * 1000)
    }
}
