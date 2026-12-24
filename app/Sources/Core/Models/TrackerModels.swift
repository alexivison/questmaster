import Foundation

public struct TrackerSnapshot: Decodable, Equatable {
    public var repos: [TrackerRepo]
    public var projects: [TrackerProject]
    /// Session folders that belong to no project, sorted by path.
    public var unlistedFolders: [TrackerUnlistedFolder]
    public var artifacts: [ArtifactReference]
    public var quests: [QuestItem]
    /// The session health hand-off limit in tokens: the size of one full context, before a harness's window caps it. Absent
    /// means the default.
    public var healthLimitTokens: Int
    /// The session health budget in full contexts: how many a conversation may spend, the ones its compactions summarised
    /// included, before its score reaches 0. Absent means the default.
    public var healthBudgetContexts: Int
    /// The general instructions slots that have a saved file. Absent means none.
    public var instructions: InstructionsPresence
    /// The rev of each general instructions file, which moves when its text does. Absent means no files.
    public var instructionsRevs: InstructionsRevs
    /// Plan usage per account. Absent means none has been reported.
    public var usageLimits: [AccountUsage]

    public init(
        repos: [TrackerRepo],
        projects: [TrackerProject] = [],
        unlistedFolders: [TrackerUnlistedFolder] = [],
        artifacts: [ArtifactReference] = [],
        quests: [QuestItem] = [],
        healthLimitTokens: Int = HealthLimitSetting.defaultTokens,
        healthBudgetContexts: Int = HealthBudgetSetting.defaultContexts,
        instructions: InstructionsPresence = .none,
        instructionsRevs: InstructionsRevs = .none,
        usageLimits: [AccountUsage] = []
    ) {
        self.repos = repos
        self.projects = projects
        self.unlistedFolders = unlistedFolders
        self.artifacts = artifacts
        self.quests = quests
        self.healthLimitTokens = healthLimitTokens
        self.healthBudgetContexts = healthBudgetContexts
        self.instructions = instructions
        self.instructionsRevs = instructionsRevs
        self.usageLimits = usageLimits
    }

    private enum CodingKeys: String, CodingKey {
        case repos
        case sessions
        case projects
        case unlistedFolders = "unlisted_folders"
        case artifacts
        case quests
        case healthLimitTokens = "health_limit_tokens"
        case healthBudgetContexts = "health_budget_contexts"
        case instructions
        case instructionsRevs = "instructions_revs"
        case usageLimits = "usage_limits"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        usageLimits = try container.decodeIfPresent([AccountUsage].self, forKey: .usageLimits) ?? []
        healthLimitTokens = try container.decodeIfPresent(Int.self, forKey: .healthLimitTokens) ?? HealthLimitSetting.defaultTokens
        healthBudgetContexts = try container.decodeIfPresent(Int.self, forKey: .healthBudgetContexts) ?? HealthBudgetSetting.defaultContexts
        instructions = try container.decodeIfPresent(InstructionsPresence.self, forKey: .instructions) ?? .none
        instructionsRevs = try container.decodeIfPresent(InstructionsRevs.self, forKey: .instructionsRevs) ?? .none
        artifacts = try container.decodeIfPresent([ArtifactReference].self, forKey: .artifacts) ?? []
        quests = try container.decodeIfPresent([QuestItem].self, forKey: .quests) ?? []
        projects = try container.decodeIfPresent([TrackerProject].self, forKey: .projects) ?? []
        unlistedFolders = try container.decodeIfPresent([TrackerUnlistedFolder].self, forKey: .unlistedFolders) ?? []
        if let repos = try container.decodeIfPresent([TrackerRepo].self, forKey: .repos) {
            self.repos = repos
            return
        }
        let sessions = try container.decodeIfPresent([TrackerSession].self, forKey: .sessions) ?? []
        self.repos = TrackerRepo.grouping(sessions)
    }
}

/// A project as the tracker lists it, in the user's order. `name` is the effective display name; `defaultName`
/// is the folder's name, which the name reverts to when the user clears the override.
public struct TrackerProject: Decodable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var defaultName: String
    public var path: String
    public var color: String
    /// This project's instructions slots that have a saved file. Absent means none.
    public var instructions: InstructionsPresence
    /// The rev of each of this project's instructions files. Absent means no files.
    public var instructionsRevs: InstructionsRevs

    public init(id: String, name: String, defaultName: String? = nil, path: String = "", color: String = "", instructions: InstructionsPresence = .none, instructionsRevs: InstructionsRevs = .none) {
        self.id = id
        self.name = name
        self.defaultName = defaultName ?? name
        self.path = path
        self.color = color
        self.instructions = instructions
        self.instructionsRevs = instructionsRevs
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case identity
        case name
        case defaultName = "default_name"
        case path
        case color
        case instructions
        case instructionsRevs = "instructions_revs"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
            ?? container.decodeIfPresent(String.self, forKey: .identity)
            ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
        defaultName = try container.decodeIfPresent(String.self, forKey: .defaultName) ?? name
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        color = try container.decodeIfPresent(String.self, forKey: .color) ?? ""
        instructions = try container.decodeIfPresent(InstructionsPresence.self, forKey: .instructions) ?? .none
        instructionsRevs = try container.decodeIfPresent(InstructionsRevs.self, forKey: .instructionsRevs) ?? .none
    }
}

/// A folder that holds sessions but belongs to no project. `path` is the session cwd as stored, and `sessionCount`
/// counts the sessions whose cwd is exactly that path.
public struct TrackerUnlistedFolder: Decodable, Equatable, Identifiable {
    public var path: String
    public var sessionCount: Int

    public var id: String { path }

    public init(path: String, sessionCount: Int) {
        self.path = path
        self.sessionCount = sessionCount
    }

    private enum CodingKeys: String, CodingKey {
        case path
        case sessionCount = "session_count"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        sessionCount = try container.decodeIfPresent(Int.self, forKey: .sessionCount) ?? 0
    }
}

public struct TrackerRepo: Decodable, Equatable {
    public var id: String
    public var name: String
    public var path: String
    public var color: String
    public var sessions: [TrackerSession]

    public init(id: String, name: String, path: String = "", color: String = "", sessions: [TrackerSession]) {
        self.id = id
        self.name = name
        self.path = path
        self.color = color
        self.sessions = sessions
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case repo
        case path
        case color
        case sessions
        case rows
        case groups
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let repoRef = try? container.decode(RepoReference.self, forKey: .repo)
        let repoString = try? container.decode(String.self, forKey: .repo)
        id = try container.decodeIfPresent(String.self, forKey: .id)
            ?? repoString
            ?? repoRef?.identity
            ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name)
            ?? repoString
            ?? repoRef?.name
            ?? id
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? repoRef?.path ?? ""
        color = try container.decodeIfPresent(String.self, forKey: .color)
            ?? repoRef?.color
            ?? ""
        sessions = try container.decodeIfPresent([TrackerSession].self, forKey: .sessions)
            ?? container.decodeIfPresent([TrackerSession].self, forKey: .rows)
            ?? []
        if sessions.isEmpty, let groups = try container.decodeIfPresent([TrackerSessionGroup].self, forKey: .groups) {
            sessions = groups.flatMap(\.sessions)
        }
    }

    /// Groups the daemon's sessions by project. The daemon sends them in the user's project order, so the groups keep
    /// the order each project first appears in, with ungrouped (and every shell) last.
    public static func grouping(_ sessions: [TrackerSession]) -> [TrackerRepo] {
        let groupKey = { (session: TrackerSession) -> String in
            if AgentKind(name: session.agent) == .shell {
                return "ungrouped"
            }
            if !session.repoIdentity.isEmpty {
                return session.repoIdentity
            }
            return session.repoName.isEmpty ? "ungrouped" : session.repoName
        }
        let grouped = Dictionary(grouping: sessions, by: groupKey)
        var seen = Set<String>()
        let projectKeys = sessions.map(groupKey).filter { $0 != "ungrouped" && seen.insert($0).inserted }
        let keys = grouped["ungrouped"] == nil ? projectKeys : projectKeys + ["ungrouped"]
        return keys.map { key in
            let rows = grouped[key] ?? []
            let first = rows.first
            return TrackerRepo(
                id: key == "ungrouped" ? key : first?.repoIdentity ?? key,
                name: key == "ungrouped" ? "ungrouped" : first?.repoName ?? key,
                path: key == "ungrouped" ? "" : first?.repoPath ?? "",
                color: key == "ungrouped" ? "" : first?.repoColor ?? "",
                sessions: rows
            )
        }
    }
}

public struct TrackerSessionGroup: Decodable, Equatable {
    public var sessions: [TrackerSession]

    private enum CodingKeys: String, CodingKey {
        case master
        case workers
        case sessions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var rows: [TrackerSession] = []
        if let master = try container.decodeIfPresent(TrackerSession.self, forKey: .master) {
            rows.append(master)
        }
        rows.append(contentsOf: try container.decodeIfPresent([TrackerSession].self, forKey: .workers) ?? [])
        rows.append(contentsOf: try container.decodeIfPresent([TrackerSession].self, forKey: .sessions) ?? [])
        sessions = rows
    }
}

/// A message or report a session last exchanged. `kind` is `instructions` (a message from its master) or `report` (its
/// report to its master).
public struct TrackerExchange: Equatable {
    public var kind: String
    public var at: Date

    public init(kind: String, at: Date) {
        self.kind = kind
        self.at = at
    }
}

private struct WireExchange: Decodable {
    let kind: String
    let at: String
}

/// A compaction the agent is running now (`compacting` on a tracker row, omitted when none is). `trigger` is `manual` or `auto`; an
/// unknown value is kept, the app only names the two it knows. It overlays the row's state, which a compaction never touches
/// (`TrackerCompactingOverlay` decides what the plate shows).
public struct TrackerCompacting: Equatable {
    public var since: Date
    public var trigger: String

    public init(since: Date, trigger: String) {
        self.since = since
        self.trigger = trigger
    }
}

private struct WireCompacting: Decodable {
    let since: String
    let trigger: String?
}

/// A master's latest message to the user: the text it said and when. Unlike `narration`, it is the whole message, which
/// the Dashboard shows with its markdown stripped.
public struct TrackerMessage: Equatable {
    public var text: String
    public var at: Date
    /// True when the message is the agent's turn-end reply, false while it is a mid-turn message (the row's `last_message.final`; a
    /// daemon before it sends none, so every message reads as mid-turn).
    public var isFinal: Bool

    public init(text: String, at: Date, isFinal: Bool = false) {
        self.text = text
        self.at = at
        self.isFinal = isFinal
    }
}

private struct WireMessage: Decodable {
    let text: String
    let at: String
    /// Absent from a daemon that does not mark turn-end replies; the new one always sends it.
    let final: Bool?
}

/// The part of a row's `health` object the tracker reads; the rest of it is for other clients.
private struct WireHealth: Decodable {
    let score: Double?
    let score_reason: String?
    let created_at: String?
}

public struct TrackerSession: Decodable, Equatable {
    public var id: String
    public var title: String
    public var repoIdentity: String
    /// Whether the session is in a repo, which its Edit Repo needs.
    public var hasRepo: Bool { !repoIdentity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public var repoName: String
    public var repoPath: String
    public var repoColor: String
    public var displayColor: String
    public var sessionClass: String
    public var worktreePath: String
    public var agent: String
    public var role: String
    public var state: String
    public var lifecycle: String
    public var snippet: String
    public var lastKind: String
    public var parentID: String
    public var workerCount: Int
    public var pullRequestCounts: PullRequestCounts
    public var pullRequestsRev: String
    public var duration: String
    public var elapsedSince: Date?
    public var lastChatAt: Date?
    public var elapsedSeedMS: Int?
    public var artifacts: [ArtifactReference]
    /// The session's latest narration: its newest chat entry of kind say or message, empty when it has none.
    public var narration: String
    /// A short Pi summary heading while the current turn is working.
    public var piProgress: String
    /// The tool the session is running, nil when none is.
    public var cast: TrackerCast?
    /// The session's latest message from its master or report to its master, nil when it has none. Unlike `lastChatAt`,
    /// status and action entries don't change it.
    public var lastExchange: TrackerExchange?
    /// The master's latest message (text and time), nil when the row carries none: workers never do, and an older daemon
    /// sends none.
    public var lastMessage: TrackerMessage?
    /// The change signal of the session's conversation (socket method `conversation`): it moves forward with every entry the
    /// session records, so a reader asks again when it changes. Nil when the session has none, and from an older daemon.
    public var conversationAt: Date?
    /// The compaction the session is running, nil when none is. It overlays `state`, which stays as it was.
    public var compacting: TrackerCompacting?
    /// The sub-agents the session has running. Only Claude reports them; any other agent is 0.
    public var activeSubagents: Int
    /// The session's health, 0 (hand off) to 1 (fresh); nil when the row reports none.
    public var healthScore: Double?
    /// The larger term behind the score, like `context 180K of 250K`; empty when there is none.
    public var healthScoreReason: String
    /// When the session was created (the manifest's `created_at`, which the row's `health` carries); nil when the row reports none.
    public var createdAt: Date?
    /// How the agent runs: `headless` (no terminal UI) or `tui`. Empty for a plain terminal.
    public var mode: String
    /// The model a headless worker reported at start; empty otherwise.
    public var model: String
    /// The reasoning effort a headless worker reported at start; empty otherwise.
    public var reasoningEffort: String
    /// The harness's own display name for `model`, as it gave it; empty when it gave none.
    public var modelName: String
    /// The model the session was launched with on request; empty when the launch took its default.
    public var requestedModel: String
    /// The reasoning effort the session was launched with on request; empty when the launch took its default.
    public var requestedReasoningEffort: String

    public init(
        id: String,
        title: String,
        repoIdentity: String = "",
        repoName: String,
        repoPath: String = "",
        repoColor: String = "",
        displayColor: String = "",
        sessionClass: String = "",
        worktreePath: String = "",
        agent: String = "",
        role: String = "shell",
        state: String = "idle",
        lifecycle: String = "active",
        snippet: String = "",
        lastKind: String = "",
        parentID: String = "",
        workerCount: Int = 0,
        pullRequestsRev: String = "",
        pullRequestCounts: PullRequestCounts = PullRequestCounts(),
        duration: String = "",
        elapsedSince: Date? = nil,
        lastChatAt: Date? = nil,
        elapsedSeedMS: Int? = nil,
        artifacts: [ArtifactReference] = [],
        narration: String = "",
        piProgress: String = "",
        cast: TrackerCast? = nil,
        lastExchange: TrackerExchange? = nil,
        lastMessage: TrackerMessage? = nil,
        conversationAt: Date? = nil,
        compacting: TrackerCompacting? = nil,
        activeSubagents: Int = 0,
        healthScore: Double? = nil,
        healthScoreReason: String = "",
        createdAt: Date? = nil,
        mode: String = "",
        model: String = "",
        reasoningEffort: String = "",
        modelName: String = "",
        requestedModel: String = "",
        requestedReasoningEffort: String = ""
    ) {
        self.id = id
        self.title = title
        self.repoIdentity = repoIdentity
        self.repoName = repoName
        self.repoPath = repoPath
        self.repoColor = repoColor
        self.displayColor = displayColor
        self.sessionClass = sessionClass
        self.worktreePath = worktreePath
        self.agent = agent
        self.role = role
        self.state = state
        self.lifecycle = lifecycle
        self.snippet = snippet
        self.lastKind = lastKind
        self.parentID = parentID
        self.workerCount = workerCount
        self.pullRequestCounts = pullRequestCounts
        self.pullRequestsRev = pullRequestsRev
        self.duration = duration
        self.elapsedSince = elapsedSince
        self.lastChatAt = lastChatAt
        self.elapsedSeedMS = elapsedSeedMS
        self.artifacts = artifacts
        self.narration = narration
        self.piProgress = piProgress
        self.cast = cast
        self.lastExchange = lastExchange
        self.lastMessage = lastMessage
        self.conversationAt = conversationAt
        self.compacting = compacting
        self.activeSubagents = activeSubagents
        self.healthScore = healthScore
        self.healthScoreReason = healthScoreReason
        self.createdAt = createdAt
        self.mode = mode
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.modelName = modelName
        self.requestedModel = requestedModel
        self.requestedReasoningEffort = requestedReasoningEffort
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case repo
        case display_color
        case sessionClass = "class"
        case worktree_path
        case agent
        case session_type
        case state
        case status
        case latest_activity
        case last_kind
        case parent_id
        case worker_count
        case pull_request_counts
        case pull_requests_rev
        case elapsed_ms
        case elapsed_since
        case last_chat_at
        case artifacts
        case narration
        case pi_progress
        case cast
        case last_exchange
        case last_message
        case conversation_at
        case compacting
        case active_subagents
        case health
        case mode
        case model
        case reasoning_effort
        case model_name
        case requested_model
        case requested_reasoning_effort
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let repoRef = try? container.decode(RepoReference.self, forKey: .repo)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? id
        repoIdentity = repoRef?.identity ?? ""
        repoName = repoRef?.name ?? ""
        repoPath = repoRef?.path ?? ""
        let decodedDisplayColor = try container.decodeIfPresent(String.self, forKey: .display_color)
        repoColor = repoRef?.color ?? decodedDisplayColor ?? ""
        displayColor = decodedDisplayColor ?? ""
        sessionClass = try container.decodeIfPresent(String.self, forKey: .sessionClass) ?? ""
        worktreePath = try container.decodeIfPresent(String.self, forKey: .worktree_path) ?? ""
        agent = try container.decodeIfPresent(String.self, forKey: .agent) ?? ""
        let sessionType = try container.decodeIfPresent(String.self, forKey: .session_type) ?? ""
        parentID = try container.decodeIfPresent(String.self, forKey: .parent_id) ?? ""
		if !parentID.isEmpty {
			role = "worker"
		} else if AgentKind(name: agent) != .shell {
			role = "master"
        } else {
            switch sessionType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "tmux", "orphan":
                role = sessionType
            default:
                role = "shell"
            }
        }
        lifecycle = try container.decode(String.self, forKey: .status)
        state = try container.decodeIfPresent(String.self, forKey: .state)
            ?? (lifecycle == "stopped" ? "stopped" : "idle")
        snippet = try container.decodeIfPresent(String.self, forKey: .latest_activity) ?? ""
        lastKind = try container.decodeIfPresent(String.self, forKey: .last_kind) ?? ""
        workerCount = try container.decode(Int.self, forKey: .worker_count)
        pullRequestsRev = try container.decodeIfPresent(String.self, forKey: .pull_requests_rev) ?? ""
        pullRequestCounts = try container.decodeIfPresent(PullRequestCounts.self, forKey: .pull_request_counts) ?? PullRequestCounts()
        elapsedSeedMS = try container.decode(Int.self, forKey: .elapsed_ms)
        elapsedSince = TrackerSession.parseInstant(
            try container.decodeIfPresent(String.self, forKey: .elapsed_since)
        )
        lastChatAt = TrackerSession.parseInstant(
            try container.decodeIfPresent(String.self, forKey: .last_chat_at)
        )
        duration = TrackerSession.formatElapsed(elapsedSeedMS) ?? ""
        artifacts = try container.decodeIfPresent([ArtifactReference].self, forKey: .artifacts) ?? []
        narration = try container.decodeIfPresent(String.self, forKey: .narration) ?? ""
        piProgress = try container.decodeIfPresent(String.self, forKey: .pi_progress) ?? ""
        cast = try container.decodeIfPresent(TrackerCast.self, forKey: .cast)
        let wireExchange = try container.decodeIfPresent(WireExchange.self, forKey: .last_exchange)
        lastExchange = wireExchange.flatMap { wire in
            TrackerSession.parseInstant(wire.at).map { TrackerExchange(kind: wire.kind, at: $0) }
        }
        let wireMessage = try? container.decodeIfPresent(WireMessage.self, forKey: .last_message)
        lastMessage = wireMessage.flatMap { wire in
            TrackerSession.parseInstant(wire.at).map { TrackerMessage(text: wire.text, at: $0, isFinal: wire.final ?? true) }
        }
        conversationAt = TrackerSession.parseInstant(try? container.decodeIfPresent(String.self, forKey: .conversation_at))
        let wireCompacting = try? container.decodeIfPresent(WireCompacting.self, forKey: .compacting)
        compacting = wireCompacting.flatMap { wire in
            TrackerSession.parseInstant(wire.since).map { TrackerCompacting(since: $0, trigger: wire.trigger ?? "") }
        }
        activeSubagents = try container.decodeIfPresent(Int.self, forKey: .active_subagents) ?? 0
        let wireHealth = try? container.decodeIfPresent(WireHealth.self, forKey: .health)
        healthScore = wireHealth?.score
        healthScoreReason = wireHealth?.score_reason ?? ""
        createdAt = Self.parseInstant(wireHealth?.created_at)
        mode = try container.decodeIfPresent(String.self, forKey: .mode) ?? ""
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
        reasoningEffort = try container.decodeIfPresent(String.self, forKey: .reasoning_effort) ?? ""
        modelName = try container.decodeIfPresent(String.self, forKey: .model_name) ?? ""
        requestedModel = try container.decodeIfPresent(String.self, forKey: .requested_model) ?? ""
        requestedReasoningEffort = try container.decodeIfPresent(String.self, forKey: .requested_reasoning_effort) ?? ""
    }

    public func duration(at date: Date) -> String {
        TurnClock(self).duration(at: date)
    }

    public static func formatElapsed(_ milliseconds: Int?) -> String? {
        guard let milliseconds, milliseconds > 0 else {
            return nil
        }
        let totalSeconds = milliseconds / 1000
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds / 60) % 60
        let seconds = totalSeconds % 60
        let minuteText = minutes < 10 ? "0\(minutes)" : "\(minutes)"
        let secondText = seconds < 10 ? "0\(seconds)" : "\(seconds)"
        return "\(hours):\(minuteText):\(secondText)"
    }

    /// The plates' duration: `formatElapsed`'s "0:01:20" as "01m20s", and from an hour on as hours and minutes
    /// ("1:30:20" as "01h30m").
    public static func unitTime(_ duration: String) -> String {
        let parts = duration.split(separator: ":")
        guard parts.count == 3 else {
            return duration
        }
        guard parts[0] != "0" else {
            return "\(parts[1])m\(parts[2])s"
        }
        let hours = parts[0].count == 1 ? "0" + parts[0] : String(parts[0])
        return "\(hours)h\(parts[1])m"
    }

    private static let fractionalInstantFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plainInstantFormatter = ISO8601DateFormatter()

    static func parseInstant(_ value: String?) -> Date? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        if let date = fractionalInstantFormatter.date(from: value) {
            return date
        }
        return plainInstantFormatter.date(from: value)
    }

}
