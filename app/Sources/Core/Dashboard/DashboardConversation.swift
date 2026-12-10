import Foundation

/// A read of one session's conversation (socket method `conversation`, request `{session_id, limit?}`): what the user said to a master
/// and the agent's final reply of each turn, newest last. `at` is the row's `conversation_at` the read is for, so a newer entry asks again.
public struct ConversationRequest: Equatable {
    public let sessionID: String
    /// How many entries to ask for; nil takes the daemon's default (20). The daemon caps it at 50.
    public let limit: Int?
    let at: Date

    public func jsonObject(id: String) -> [String: Any] {
        var data: [String: Any] = ["session_id": sessionID]
        if let limit {
            data["limit"] = limit
        }
        return ["id": id, "method": "conversation", "data": data]
    }
}

public enum ConversationRole: String, Equatable {
    case user
    case agent
}

/// One entry of a conversation: the user's own words or the agent's final reply, text as written (line breaks kept, credentials redacted).
/// A user entry says what the agent did with it: `queued` (the agent was mid-turn when it arrived, so it waited) and `takenAt` (when the
/// agent pulled it into a turn, as the harness showed it). Neither is the entry of a daemon that predates receipts, or of a harness that
/// showed no take: nothing is claimed for it.
public struct ConversationEntry: Equatable {
    public let role: ConversationRole
    public let text: String
    public let at: Date
    public let queued: Bool
    public let takenAt: Date?

    public init(role: ConversationRole, text: String, at: Date, queued: Bool = false, takenAt: Date? = nil) {
        self.role = role
        self.text = text
        self.at = at
        self.queued = queued
        self.takenAt = takenAt
    }

    /// What the agent did with a user entry: taken, or still queued; nil when the daemon claimed neither, and for an agent entry.
    public var receipt: DashboardReceipt? {
        guard role == .user else {
            return nil
        }
        if takenAt != nil {
            return .taken
        }
        return queued ? .queued : nil
    }
}

/// The daemon's reply: `{session_id, entries: [{role, text, at, queued?, taken_at?}], truncated?}`. Entries are oldest first; at most 50, their text at most
/// 64,000 runes in all, the newest whole. `truncated` says older entries were left out. An entry with a role this app does not know, or a
/// time it cannot read, is dropped, so a daemon that adds a role does not break the read.
public struct ConversationPayload: Decodable, Equatable {
    public let sessionID: String
    public let entries: [ConversationEntry]
    public let truncated: Bool

    private enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case entries
        case truncated
    }

    private struct WireEntry: Decodable {
        let role: String
        let text: String
        let at: String
        let queued: Bool?
        let takenAt: String?

        private enum CodingKeys: String, CodingKey {
            case role, text, at, queued
            case takenAt = "taken_at"
        }
    }

    public init(sessionID: String, entries: [ConversationEntry] = [], truncated: Bool = false) {
        self.sessionID = sessionID
        self.entries = entries
        self.truncated = truncated
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(String.self, forKey: .sessionID)
        let wire = try container.decodeIfPresent([WireEntry].self, forKey: .entries) ?? []
        entries = wire.compactMap { entry in
            guard let role = ConversationRole(rawValue: entry.role), let at = TrackerSession.parseInstant(entry.at) else {
                return nil
            }
            return ConversationEntry(
                role: role, text: entry.text, at: at, queued: entry.queued ?? false, takenAt: TrackerSession.parseInstant(entry.takenAt)
            )
        }
        truncated = try container.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    }
}

/// The conversations the Battle Report shows for masters, and which reads are out. A master is read when its row carries a
/// `conversation_at` the held conversation was not read for, and again whenever that changes. While a read is pending, after one failed,
/// or against a daemon that does not know the method (`unsupported`), what was held stays; a failed read is not retried for the same
/// `conversation_at`, and opening the page asks again.
public struct DashboardConversationCache {
    private struct Held {
        let entries: [ConversationEntry]
        let truncated: Bool
        let at: Date
    }

    private var held: [String: Held] = [:]
    private var requested: [String: Date] = [:]
    /// The masters whose read is out: asked for and neither answered nor failed.
    private var pending: Set<String> = []
    public private(set) var unsupported = false

    public init() {}

    /// The read `session` needs now, if any: a master whose row has a conversation newer than the one held and not asked for yet.
    public mutating func next(for session: TrackerSession?, limit: Int? = nil) -> ConversationRequest? {
        guard !unsupported, let session, SessionRoleKind(role: session.role) == .master,
              let at = session.conversationAt, !isCurrent(session), requested[session.id] != at else {
            return nil
        }
        requested[session.id] = at
        pending.insert(session.id)
        return ConversationRequest(sessionID: session.id, limit: limit, at: at)
    }

    /// The entries held for `session`, oldest first: the last ones read, which a newer row may already be replacing.
    public func entries(for session: TrackerSession) -> [ConversationEntry] {
        held[session.id]?.entries ?? []
    }

    /// Whether older entries were left out of what is held.
    public func isTruncated(for session: TrackerSession) -> Bool {
        held[session.id]?.truncated ?? false
    }

    /// Whether what is held was read for `session`'s current `conversation_at`.
    public func isCurrent(_ session: TrackerSession) -> Bool {
        guard let held = held[session.id], let at = session.conversationAt else {
            return false
        }
        return held.at == at
    }

    /// Whether `session`'s conversation is still to come: its first read is out and nothing has been held for it. A master that has
    /// entries held keeps showing them while a newer read is out, and one whose read failed or whose conversation came back empty is not
    /// waiting: those show what they have.
    public func isAwaiting(_ session: TrackerSession) -> Bool {
        !unsupported && held[session.id] == nil && pending.contains(session.id)
    }

    public mutating func receive(_ payload: ConversationPayload, for request: ConversationRequest) {
        held[payload.sessionID] = Held(entries: payload.entries, truncated: payload.truncated, at: request.at)
        pending.remove(payload.sessionID)
    }

    /// A read of `request` failed: its master is no longer waited for.
    public mutating func fail(_ error: Error, for request: ConversationRequest) {
        pending.remove(request.sessionID)
        fail(error)
    }

    public mutating func fail(_ error: Error) {
        if let error = error as? ServeClientError, case .unknownMethod = error {
            unsupported = true
        }
    }

    /// The page opens: ask again for what failed, and try the daemon's method again.
    public mutating func reset() {
        requested = [:]
        pending = []
        unsupported = false
    }

    /// Keeps the conversations of the masters still listed.
    public mutating func keep(_ ids: Set<String>) {
        held = held.filter { ids.contains($0.key) }
        requested = requested.filter { ids.contains($0.key) }
        pending = pending.filter(ids.contains)
    }
}
