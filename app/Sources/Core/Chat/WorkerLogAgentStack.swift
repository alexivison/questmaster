import Foundation

/// The All tab's marker: one disc per agent harness that has workers under the attached master, each with its worker count above it.
/// Core decides which discs show and in what order; the app draws them.
public enum WorkerLogAgentStack {
    public struct Entry: Equatable, Sendable {
        /// The agent's name as the app draws its logo: the known harness's own name, or the first name seen for an unknown one.
        public let agent: String
        public let count: Int

        public init(agent: String, count: Int) {
            self.agent = agent
            self.count = count
        }
    }

    /// The fixed order of the known harnesses; an unknown agent (and a worker that reports none) comes last.
    private static let order: [AgentKind] = [.claude, .codex, .pi, .antigravity]

    /// One entry per agent that has at least one of `agents` (one name per worker), in the fixed order Claude, Codex, Pi, Antigravity, then the unknown
    /// ones together, each with its worker count. No workers, no entries.
    public static func entries(agents: [String]) -> [Entry] {
        var counts: [AgentKind: Int] = [:]
        var unknownName: String?
        for agent in agents {
            let kind = AgentKind(name: agent)
            if order.contains(kind) {
                counts[kind, default: 0] += 1
            } else {
                counts[.unknown, default: 0] += 1
                unknownName = unknownName ?? agent
            }
        }
        let known = order.compactMap { kind in counts[kind].map { Entry(agent: kind.rawValue, count: $0) } }
        guard let unknown = counts[.unknown] else {
            return known
        }
        return known + [Entry(agent: unknownName ?? "", count: unknown)]
    }
}
