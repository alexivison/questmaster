import Foundation

public struct AgentAvailability: Decodable, Equatable {
    public struct RoleDefault: Decodable, Equatable {
        public let model: String
        public let reasoningEffort: String

        public init(model: String, reasoningEffort: String) {
            self.model = model
            self.reasoningEffort = reasoningEffort
        }

        private enum CodingKeys: String, CodingKey {
            case model
            case reasoningEffort = "reasoning_effort"
        }
    }

    public struct Entry: Decodable, Equatable {
        public let name: String
        public fileprivate(set) var enabled: Bool
        public fileprivate(set) var defaults: [String: RoleDefault]
        /// The agent cannot run a master. False when the backend omits it.
        public let workerOnly: Bool

        public init(name: String, enabled: Bool, defaults: [String: RoleDefault] = [:], workerOnly: Bool = false) {
            self.name = name
            self.enabled = enabled
            self.defaults = defaults
            self.workerOnly = workerOnly
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decode(String.self, forKey: .name)
            enabled = try values.decode(Bool.self, forKey: .enabled)
            defaults = try values.decode([String: RoleDefault].self, forKey: .defaults)
            workerOnly = try values.decodeIfPresent(Bool.self, forKey: .workerOnly) ?? false
        }

        private enum CodingKeys: String, CodingKey {
            case name, enabled, defaults
            case workerOnly = "worker_only"
        }
    }

    public let agents: [Entry]

    public init(agents: [Entry]) {
        self.agents = agents
    }

    public var enabledNames: [String] {
        agents.filter(\.enabled).map(\.name)
    }

    /// The enabled agents that can run a master.
    public var masterNames: [String] {
        agents.filter { $0.enabled && !$0.workerOnly }.map(\.name)
    }

    /// Returns a copy with one agent's enabled flag changed while preserving
    /// the rest of its entry and the daemon's agent order.
    public func updatingEnabled(_ enabled: Bool, for agent: String) -> AgentAvailability? {
        updating(agent) { $0.enabled = enabled }
    }

    /// Returns a copy with one agent's saved default for a role replaced.
    public func updatingDefault(_ value: RoleDefault, role: String, for agent: String) -> AgentAvailability? {
        updating(agent) { $0.defaults[role] = value }
    }

    private func updating(_ agent: String, _ change: (inout Entry) -> Void) -> AgentAvailability? {
        guard let index = agents.firstIndex(where: { $0.name == agent }) else {
            return nil
        }
        var updated = agents
        change(&updated[index])
        return AgentAvailability(agents: updated)
    }
}
