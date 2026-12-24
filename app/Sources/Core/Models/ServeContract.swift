import Foundation

public enum ServeContract {
    public static let protocolVersion = 4

    public static func requireProtocolVersion(_ version: Int?) throws {
        guard let version else {
            throw ServeClientError.protocolMismatch("serve protocol incompatible: missing protocol_version")
        }
        guard version == protocolVersion else {
            throw ServeClientError.protocolMismatch("serve protocol incompatible: expected protocol_version \(protocolVersion), got \(version)")
        }
    }

    private static let decoder = JSONDecoder()

    public static func update(fromLine line: Data) throws -> RuntimeUpdate? {
        guard !line.isEmpty else {
            return nil
        }
        return try decoder.decode(ServeEnvelope.self, from: line).update
    }
}

/// Advisory signals to reread live tmux state. Multiple firings can be coalesced.
public struct TmuxHookUpdate: Decodable, Equatable {
    public struct Notification: Decodable, Equatable {
        public let server: String
        public let name: String
    }

    /// Recheck all relevant state on connect or if the stream fell behind.
    public let refresh: Bool
    public let notifications: [Notification]

    private enum CodingKeys: String, CodingKey {
        case refresh, notifications
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        refresh = try container.decodeIfPresent(Bool.self, forKey: .refresh) ?? false
        notifications = try container.decodeIfPresent([Notification].self, forKey: .notifications) ?? []
    }
}

public struct WorkerFeedPayload: Decodable, Equatable {
    public var entries: [WorkerFeedEntry]
    public var cursors: [String: WorkerFeedCursor]
    /// The position in each worker's thinking log, which the next pull sends back beside `cursors`. A backend that
    /// does not send thinking leaves it empty.
    public var thinkingCursors: [String: WorkerFeedCursor]
    public var hasMore: [String: Bool]
    public var errors: [String: String]?

    public init(
        entries: [WorkerFeedEntry] = [],
        cursors: [String: WorkerFeedCursor] = [:],
        thinkingCursors: [String: WorkerFeedCursor] = [:],
        hasMore: [String: Bool] = [:],
        errors: [String: String]? = nil
    ) {
        self.entries = entries
        self.cursors = cursors
        self.thinkingCursors = thinkingCursors
        self.hasMore = hasMore
        self.errors = errors
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        entries = try container.decode([WorkerFeedEntry].self, forKey: .entries)
        cursors = try container.decode([String: WorkerFeedCursor].self, forKey: .cursors)
        thinkingCursors = try container.decodeIfPresent([String: WorkerFeedCursor].self, forKey: .thinkingCursors) ?? [:]
        hasMore = try container.decode([String: Bool].self, forKey: .hasMore)
        errors = try container.decodeIfPresent([String: String].self, forKey: .errors)
    }

    enum CodingKeys: String, CodingKey {
        case entries, cursors, errors
        case thinkingCursors = "thinking_cursors"
        case hasMore = "has_more"
    }
}

public struct WorkerFeedEntry: Decodable, Equatable {
    public var timestamp: String
    public var workerID: String
    public var workerTitle: String?
    public var kind: String
    public var text: String
    /// What an `action` entry's call was doing ("Bash: go test ./..."), or the task a `summon` entry's sub-agent was given
    /// when its start said it; absent on every other kind, and from a daemon that does not send it.
    public var summary: String?
    /// Ties a `summon` entry, its `dismiss` and its `task` entry; absent on every other kind and on entries written before
    /// sub-agents had ids.
    public var subagentID: String?
    /// What a `blocked` status waits on, why a `mode` entry happened (`jump`, `manual` or `idle`), the rule a `guard` entry
    /// broke, or what started a `compact` one (`manual` or `auto`); absent on every other kind, and from a harness that names none.
    public var reason: String?
    /// How long a compaction took, on a `compact` entry that says `compacted` or `failed`; absent on every other entry.
    public var durationMS: Int?

    public init(
        timestamp: String,
        workerID: String,
        workerTitle: String? = nil,
        kind: String,
        text: String,
        summary: String? = nil,
        reason: String? = nil,
        durationMS: Int? = nil,
        subagentID: String? = nil
    ) {
        self.timestamp = timestamp
        self.workerID = workerID
        self.workerTitle = workerTitle
        self.kind = kind
        self.text = text
        self.summary = summary
        self.reason = reason
        self.durationMS = durationMS
        self.subagentID = subagentID
    }

    enum CodingKeys: String, CodingKey {
        case timestamp, kind, text, summary, reason
        case subagentID = "subagent_id"
        case durationMS = "duration_ms"
        case workerID = "worker_id"
        case workerTitle = "worker_title"
    }
}

/// Opaque to the app: whatever the backend returned for a worker is sent back unchanged.
public struct WorkerFeedCursor: Codable, Equatable {
    public var offset: Int64
    public var fileID: String?

    public init(offset: Int64, fileID: String? = nil) {
        self.offset = offset
        self.fileID = fileID
    }

    enum CodingKeys: String, CodingKey {
        case offset
        case fileID = "file_id"
    }
}

private struct ServeEnvelope: Decodable {
    var update: RuntimeUpdate?

    private enum CodingKeys: String, CodingKey {
        case protocol_version
        case type
        case ok
        case topic
        case data
        case error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try ServeContract.requireProtocolVersion(container.decodeIfPresent(Int.self, forKey: .protocol_version))
        let type = try container.decodeIfPresent(String.self, forKey: .type)
        if type == "response", try container.decodeIfPresent(Bool.self, forKey: .ok) == false {
            let message = try container.decodeIfPresent(String.self, forKey: .error) ?? "unknown serve error"
            throw ServeClientError.responseError(message)
        }
        guard let topic = try container.decodeIfPresent(String.self, forKey: .topic),
              container.contains(.data) else {
            update = nil
            return
        }

        let payload = try container.superDecoder(forKey: .data)
        switch topic {
        case "tracker":
            let observed = try ObservedPayload(from: payload).observedLabel
            update = RuntimeUpdate(tracker: try TrackerSnapshot(from: payload), observedLabel: observed)
        case "tmux_hooks":
            update = RuntimeUpdate(tmuxHooks: try TmuxHookUpdate(from: payload))
        default:
            update = nil
        }
    }
}

private struct ObservedPayload: Decodable {
    var observedLabel: String

    private enum CodingKeys: String, CodingKey {
        case observed_at
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        observedLabel = try container.decodeIfPresent(String.self, forKey: .observed_at) ?? ""
    }
}

public enum ServeClientError: LocalizedError {
    case connect(String)
    case protocolError(String)
    /// The backend returned a valid response envelope with `ok: false`.
    case serverRejected(String)
    case unknownMethod(String)
    /// The backend speaks another protocol version.
    case protocolMismatch(String)
    case write(String)
    /// The backend rejected a request and named the failure in `error_code`, for a client that acts on it (an instructions
    /// save refused because the file changed).
    case coded(message: String, code: String)

    public var errorDescription: String? {
        switch self {
        case .connect(let message), .protocolError(let message), .serverRejected(let message), .protocolMismatch(let message), .write(let message):
            return message
        case .coded(let message, _):
            return message
        case .unknownMethod(let method):
            return "unknown method \"\(method)\""
        }
    }

    public static func responseError(_ message: String) -> ServeClientError {
        let prefix = "unknown method \""
        guard message.hasPrefix(prefix), message.hasSuffix("\"") else {
            return .protocolError(message)
        }
        let method = String(message.dropFirst(prefix.count).dropLast())
        guard !method.isEmpty, !method.contains("\"") else {
            return .protocolError(message)
        }
        return .unknownMethod(method)
    }

    /// The `error_code` a rejection carried, or nil for any other error.
    public var code: String? {
        if case .coded(_, let code) = self {
            return code
        }
        return nil
    }

    /// Mutation responses use `ok: false` to report a definite rejection.
    /// Keep stream-envelope protocol errors on `responseError`'s stricter path.
    public static func mutationResponseError(_ message: String) -> ServeClientError {
        let responseError = responseError(message)
        if case .unknownMethod = responseError {
            return responseError
        }
        return .serverRejected(message)
    }

    /// A well-formed negative response proves the requested mutation was
    /// rejected. Transport and protocol failures do not prove whether it ran.
    public var isDefiniteServerRejection: Bool {
        switch self {
        case .serverRejected, .unknownMethod, .coded:
            return true
        case .connect, .protocolError, .protocolMismatch, .write:
            return false
        }
    }
}
