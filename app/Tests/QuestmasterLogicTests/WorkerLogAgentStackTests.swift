import Foundation
import QuestmasterCore

/// The All tab's agent stack: one entry per agent with workers, in a fixed order, with its count.
struct WorkerLogAgentStackTests {
    static func run() {
        entriesFollowTheFixedAgentOrderWithTheirCounts()
        onlyAgentsWithWorkersShow()
        unknownAgentsComeLastTogether()
        print("WorkerLogAgentStackTests: all tests passed")
    }

    private static func entriesFollowTheFixedAgentOrderWithTheirCounts() {
        // The worker order is the tracker's, so it must not set the discs' order.
        let entries = WorkerLogAgentStack.entries(agents: ["pi", "codex", "claude", "codex", "claude"])
        expect(
            entries == [
                WorkerLogAgentStack.Entry(agent: "claude", count: 2),
                WorkerLogAgentStack.Entry(agent: "codex", count: 2),
                WorkerLogAgentStack.Entry(agent: "pi", count: 1),
            ],
            "Claude, Codex, Pi with their counts, got \(entries)"
        )
        expect(WorkerLogAgentStack.entries(agents: [" Claude", "CODEX"]).map(\.agent) == ["claude", "codex"], "agent names match as the app's agent kinds do")
    }

    private static func onlyAgentsWithWorkersShow() {
        expect(WorkerLogAgentStack.entries(agents: []).isEmpty, "no workers, no discs")
        expect(WorkerLogAgentStack.entries(agents: ["pi", "pi"]) == [WorkerLogAgentStack.Entry(agent: "pi", count: 2)], "an agent with no workers has no disc")
    }

    private static func unknownAgentsComeLastTogether() {
        let entries = WorkerLogAgentStack.entries(agents: ["mystery", "pi", "other", "claude", ""])
        expect(entries.map(\.agent) == ["claude", "pi", "mystery"], "unknown agents follow the known ones as one disc under the first name seen, got \(entries.map(\.agent))")
        expect(entries.map(\.count) == [1, 1, 3], "and carry all their workers' count, a worker with no agent included, got \(entries.map(\.count))")
    }

    private static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            fputs("WorkerLogAgentStackTests failed: \(message)\n", stderr)
            exit(1)
        }
    }
}
