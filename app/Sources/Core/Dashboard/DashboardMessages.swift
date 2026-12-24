import Foundation

/// A read of one master's whole latest message: socket method `last_message`, request `{session_id}`. The rows carry a 1000-rune
/// preview; this returns up to 32,000 runes. `at` is the row's `last_message.at` the read is for, so a newer message asks again.
public struct LastMessageRequest: Equatable {
    public let sessionID: String
    let at: Date

    public func jsonObject(id: String) -> [String: Any] {
        ["id": id, "method": "last_message", "data": ["session_id": sessionID]]
    }
}

/// The daemon's reply: `{session_id, text, at}` (`at` RFC3339). A session that has said nothing yet gets only `session_id`.
public struct LastMessagePayload: Decodable, Equatable {
    public let sessionID: String
    public let text: String?
    public let at: String?

    private enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case text
        case at
    }

    public init(sessionID: String, text: String? = nil, at: String? = nil) {
        self.sessionID = sessionID
        self.text = text
        self.at = at
    }
}

/// The whole messages the pane shows for masters, and which reads are out. A master is read when the cursor first lands on it and again
/// when its row's `last_message.at` changes. While a read is pending, after one failed, or against a daemon that does not know the
/// method (`unsupported`), the pane shows the row's preview. A failed read is not retried for the same message, so a daemon that
/// keeps failing is asked once per message, and opening the page asks again.
struct DashboardMessageCache {
    private(set) var full: [String: TrackerMessage] = [:]
    private var requested: [String: Date] = [:]
    private(set) var unsupported = false

    /// A message and its row's that differ by less than this are the same message (the two reads format `at` alike; this only absorbs rounding).
    /// It stays far under the gap between a thought and the message said right after it.
    private static let sameInstant: TimeInterval = 0.01

    /// The read `session` needs now, if any: a master with a message whose whole text is not here and not asked for yet.
    mutating func next(for session: TrackerSession?) -> LastMessageRequest? {
        guard !unsupported, let session, SessionRoleKind(role: session.role) == .master,
              let at = session.lastMessage?.at, message(for: session) == nil, requested[session.id] != at else {
            return nil
        }
        requested[session.id] = at
        return LastMessageRequest(sessionID: session.id, at: at)
    }

    /// The whole message for `session`'s current row message; nil while it is not here yet (or a newer one has come).
    func message(for session: TrackerSession) -> TrackerMessage? {
        guard let held = full[session.id], let at = session.lastMessage?.at,
              abs(held.at.timeIntervalSince(at)) < Self.sameInstant else {
            return nil
        }
        return held
    }

    mutating func receive(_ payload: LastMessagePayload) {
        guard let text = payload.text, let at = TrackerSession.parseInstant(payload.at) else {
            return
        }
        full[payload.sessionID] = TrackerMessage(text: text, at: at)
    }

    mutating func fail(_ error: Error) {
        if let error = error as? ServeClientError, case .unknownMethod = error {
            unsupported = true
        }
    }

    /// The page opens: ask again for what failed, and try the daemon's method again.
    mutating func reset() {
        requested = [:]
        unsupported = false
    }

    /// Keeps the messages of the masters still listed.
    mutating func keep(_ ids: Set<String>) {
        full = full.filter { ids.contains($0.key) }
        requested = requested.filter { ids.contains($0.key) }
    }
}
