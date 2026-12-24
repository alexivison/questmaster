import Darwin
import Foundation
import QuestmasterCore

/// An ok reply. One that came off the socket keeps its line, and `decoded` reads the payload from it in a single `JSONDecoder` pass;
/// `data` parses the line into objects, for the few callers that read loose keys. A stub holds its objects directly.
struct ServeMutationAck {
    private enum Source {
        case object(Any?)
        case line(Data)
    }

    private let source: Source

    init(data: Any?) {
        source = .object(data)
    }

    fileprivate init(line: Data) {
        source = .line(line)
    }

    /// The reply's `data` as parsed objects. A reply from the socket is parsed again on each read, so read it once.
    var data: Any? {
        switch source {
        case .object(let data):
            return data
        case .line(let line):
            return (try? JSONSerialization.jsonObject(with: line) as? [String: Any])?["data"]
        }
    }

    func decoded<Payload: Decodable>(_ type: Payload.Type) throws -> Payload {
        switch source {
        case .object(let data):
            guard let data, JSONSerialization.isValidJSONObject(data) else {
                throw ServeClientError.protocolError("response missing data")
            }
            return try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: data))
        case .line(let line):
            guard let payload = try JSONDecoder().decode(DataEnvelope<Payload>.self, from: line).data else {
                throw ServeClientError.protocolError("response missing data")
            }
            return payload
        }
    }

    private struct DataEnvelope<Payload: Decodable>: Decodable {
        let data: Payload?
    }

    var sessionID: String? {
        guard let data = data as? [String: Any] else {
            return nil
        }
        let value = data["session_id"] as? String ?? data["id"] as? String
        let clean = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean?.isEmpty == false ? clean : nil
    }
}

struct DirectorySuggestionResponse {
    let suggestions: [String]
    let recents: [String]
}

/// The serve `models` response: what the backend resolved for one agent and
/// role, plus the persisted role default (empty when nothing is configured —
/// Settings is the sole source of a default, so there is no other value to
/// fall back to).
struct ModelSuggestionResponse {
    let models: [SessionModelOption]
    let defaultModel: String
}

/// The serve `reasoning_efforts` response: the levels one agent/role/model
/// accepts, plus the persisted default level (empty when nothing is
/// configured).
struct ReasoningEffortSuggestionResponse {
    let efforts: [String]
    let defaultEffort: String
}

protocol ServeMutationSending: AnyObject {
    func send(_ request: ServeMutationRequest, completion: @escaping (Result<ServeMutationAck, Error>) -> Void)
}

protocol ServeDirectorySuggesting: AnyObject {
    func suggestDirectories(query: String, completion: @escaping (Result<DirectorySuggestionResponse, Error>) -> Void)
}

protocol ServeModelSuggesting: AnyObject {
    /// `refresh` forces the backend to bypass its catalog cache (models.dev is
    /// refetched even if the cached copy is still within its TTL). Pass it only
    /// for an explicit user refresh action — the sheet's normal resolves
    /// (opening, agent/role changes) leave it false and take the cache.
    func suggestModels(
        agent: String,
        role: String,
        refresh: Bool,
        completion: @escaping (Result<ModelSuggestionResponse, Error>) -> Void
    )
}

protocol ServeReasoningEffortSuggesting: AnyObject {
    func suggestReasoningEfforts(
        agent: String,
        role: String,
        model: String,
        completion: @escaping (Result<ReasoningEffortSuggestionResponse, Error>) -> Void
    )
}

protocol ServeTmuxRouting: AnyObject {
    func fetchTmuxRoutes(sessionIDs: [String], live: Bool, completion: @escaping (Result<[TmuxRoute], Error>) -> Void)
}

final class UnixSocketMutationClient: ServeMutationSending {
    private let connection: DaemonConnection
    private let queue = DispatchQueue(label: "Questmaster.UnixSocketMutationClient")
    /// Model resolution can ask a harness to enumerate its own models, which
    /// means waiting on a subprocess. It gets its own queue so a slow harness
    /// never delays the mutation the user is actually waiting on.
    private let modelQueue = DispatchQueue(label: "Questmaster.UnixSocketMutationClient.models")
    /// Feed pulls read log files and can chain on `has_more`; their own queue keeps them from
    /// delaying a mutation.
    private let feedQueue = DispatchQueue(label: "Questmaster.UnixSocketMutationClient.workerFeed")
    /// Pull request pulls and refreshes reach GitHub through the daemon; their own queue keeps them from delaying a
    /// mutation.
    private let pullRequestQueue = DispatchQueue(label: "Questmaster.UnixSocketMutationClient.pullRequests")
    /// A refresh holds its socket until the daemon has fetched (up to 28s), so the pull its own change asks for must not
    /// queue behind it.
    private let pullRequestRefreshQueue = DispatchQueue(label: "Questmaster.UnixSocketMutationClient.pullRequestRefreshes")
    /// A jump to a headless worker waits for the reply up to `ServeMutationTimeout.tui`. Its own concurrent queue keeps
    /// that wait from holding up the other mutations, and a later jump from queueing behind an earlier one.
    private let jumpQueue = DispatchQueue(label: "Questmaster.UnixSocketMutationClient.jumps", attributes: .concurrent)
    /// A usage read waits for a subprocess that talks to the account, so it has its own queue.
    private let usageQueue = DispatchQueue(label: "Questmaster.UnixSocketMutationClient.usage")
    /// A one-shot request may race daemon startup or an upgrade. Retry only
    /// before writing bytes, so a mutation in flight is never repeated.
    static let connectRetryDelays: [TimeInterval] = [0, 0.15, 0.3, 0.6, 1.0]

    init(connection: DaemonConnection) {
        self.connection = connection
    }

    func send(_ request: ServeMutationRequest, completion: @escaping (Result<ServeMutationAck, Error>) -> Void) {
        let responseTimeout = Int(request.responseTimeout)
        let target = switch request.method {
        case "tui": jumpQueue
        case "usage.refresh": usageQueue
        default: queue
        }
        target.async { [connection] in
            do {
                let id = UUID().uuidString
                let ack = try Self.sendObject(request.jsonObject(id: id), connection: connection, responseTimeoutSeconds: responseTimeout)
                completion(.success(ack))
            } catch {
                completion(.failure(error))
            }
        }
    }

    /// Calls `connect` until it succeeds or the retry delays run out, then throws the last error.
    static func connectWithRetry(
        socketPath: String,
        connect: (String) throws -> Int32
    ) throws -> Int32 {
        var lastError: Error = ServeClientError.connect("unknown connection failure")
        for delay in connectRetryDelays {
            if delay > 0 {
                Thread.sleep(forTimeInterval: delay)
            }
            do {
                return try connect(socketPath)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func sendObject(
        _ object: [String: Any],
        connection: DaemonConnection,
        userInitiated: Bool = true,
        responseTimeoutSeconds: Int = Int(ServeMutationTimeout.standard)
    ) throws -> ServeMutationAck {
        var firstAttempt = true
        let fd = try connectWithRetry(socketPath: "daemon", connect: { _ in
            defer { firstAttempt = false }
            return try connection.connect(userInitiated: userInitiated && firstAttempt)
        })
        defer {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }

        var data = try JSONSerialization.data(withJSONObject: object, options: [])
        data.append(0x0a)
        try UnixSocketIO.setReadTimeout(on: fd, seconds: responseTimeoutSeconds)
        try UnixSocketIO.write(data, to: fd)
        let line = try UnixSocketIO.readLine(from: fd)
        return try decodeAck(line)
    }

    /// The reply's envelope without its payload (`ServeMutationAck.decoded` reads that from the same line). Each field a daemon of another
    /// version might send in another type reads as absent, so it falls to the same errors as a missing one.
    private struct Header: Decodable {
        let protocolVersion: Int?
        let type: String?
        let ok: Bool?
        let error: String?
        let errorCode: String?

        private enum CodingKeys: String, CodingKey {
            case protocolVersion = "protocol_version"
            case type, ok, error
            case errorCode = "error_code"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            protocolVersion = try? container.decodeIfPresent(Int.self, forKey: .protocolVersion)
            type = try? container.decodeIfPresent(String.self, forKey: .type)
            ok = try? container.decodeIfPresent(Bool.self, forKey: .ok)
            error = try? container.decodeIfPresent(String.self, forKey: .error)
            errorCode = try? container.decodeIfPresent(String.self, forKey: .errorCode)
        }
    }

    static func decodeAck(_ line: Data) throws -> ServeMutationAck {
        guard !line.isEmpty, let header = try? JSONDecoder().decode(Header.self, from: line) else {
            throw ServeClientError.protocolError("mutation response is not a JSON object")
        }
        try ServeContract.requireProtocolVersion(header.protocolVersion)
        if header.type == "response", header.ok == false {
            let message = header.error ?? "mutation failed"
            if let code = header.errorCode, !code.isEmpty {
                throw ServeClientError.coded(message: message, code: code)
            }
            throw ServeClientError.mutationResponseError(message)
        }
        guard header.type == "response", header.ok == true else {
            throw ServeClientError.protocolError("mutation response was not an ok response")
        }
        return ServeMutationAck(line: line)
    }
}

extension UnixSocketMutationClient: ServeDirectorySuggesting {
    func suggestDirectories(query: String, completion: @escaping (Result<DirectorySuggestionResponse, Error>) -> Void) {
        queue.async { [connection] in
            do {
                let ack = try Self.sendObject([
                    "id": UUID().uuidString,
                    "method": "dir_suggest",
                    "data": ["query": query],
                ], connection: connection)
                guard let data = ack.data as? [String: Any] else {
                    throw ServeClientError.protocolError("dir_suggest response missing data")
                }
                completion(.success(DirectorySuggestionResponse(
                    suggestions: Self.stringArray(data["suggestions"]),
                    recents: Self.stringArray(data["recents"])
                )))
            } catch {
                completion(.failure(error))
            }
        }
    }

    private static func stringArray(_ value: Any?) -> [String] {
        (value as? [Any])?.compactMap { $0 as? String } ?? []
    }
}

extension UnixSocketMutationClient: ServeModelSuggesting {
    /// Catalog suggestions stay ranked and limited. The picker's local search
    /// uses the full available inventory for harnesses with a native-only list.
    private static let modelSuggestionLimit = 20

    func suggestModels(
        agent: String,
        role: String,
        refresh: Bool,
        completion: @escaping (Result<ModelSuggestionResponse, Error>) -> Void
    ) {
        modelQueue.async { [connection] in
            do {
                let ack = try Self.sendObject([
                    "id": UUID().uuidString,
                    "method": "models",
                    "data": [
                        "agent": agent,
                        "role": role,
                        "limit": Self.modelSuggestionLimit,
                        "all_native": true,
                        "refresh": refresh,
                    ] as [String: Any],
                ], connection: connection)
                guard let data = ack.data as? [String: Any] else {
                    throw ServeClientError.protocolError("models response missing data")
                }
                completion(.success(ModelSuggestionResponse(
                    models: Self.modelOptions(data["models"]),
                    defaultModel: data["default"] as? String ?? ""
                )))
            } catch {
                completion(.failure(error))
            }
        }
    }

    private static func modelOptions(_ value: Any?) -> [SessionModelOption] {
        guard let rows = value as? [Any] else {
            return []
        }
        return rows.compactMap { row in
            guard let row = row as? [String: Any],
                  let id = (row["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else {
                return nil
            }
            return SessionModelOption(
                modelID: id,
                reportedName: row["name"] as? String ?? "",
                note: row["note"] as? String ?? ""
            )
        }
    }
}

extension UnixSocketMutationClient: ServeReasoningEffortSuggesting {
    func suggestReasoningEfforts(
        agent: String,
        role: String,
        model: String,
        completion: @escaping (Result<ReasoningEffortSuggestionResponse, Error>) -> Void
    ) {
        modelQueue.async { [connection] in
            do {
                let ack = try Self.sendObject([
                    "id": UUID().uuidString,
                    "method": "reasoning_efforts",
                    "data": [
                        "agent": agent,
                        "role": role,
                        "model": model,
                    ] as [String: Any],
                ], connection: connection)
                guard let data = ack.data as? [String: Any] else {
                    throw ServeClientError.protocolError("reasoning_efforts response missing data")
                }
                completion(.success(ReasoningEffortSuggestionResponse(
                    efforts: Self.stringArray(data["efforts"]),
                    defaultEffort: data["default"] as? String ?? ""
                )))
            } catch {
                completion(.failure(error))
            }
        }
    }
}

extension UnixSocketMutationClient {
    func fetchTmuxRoutes(sessionIDs: [String], live: Bool, completion: @escaping (Result<[TmuxRoute], Error>) -> Void) {
        queue.async { [connection] in
            do {
                let ack = try Self.sendObject([
                    "id": UUID().uuidString,
                    "method": "tmux.routes",
                    "data": ["session_ids": sessionIDs, "live": live],
                ], connection: connection)
                completion(.success(try ack.decoded([TmuxRoute].self)))
            } catch {
                completion(.failure(Self.tmuxRouteError(error)))
            }
        }
    }

    static func tmuxRouteError(_ error: Error) -> Error {
        if let serveError = error as? ServeClientError,
           case .unknownMethod("tmux.routes") = serveError {
            return TmuxRouteError.unsupportedDaemon
        }
        return error
    }
}

extension UnixSocketMutationClient: ServeTmuxRouting {}

extension UnixSocketMutationClient {
    func fetchWorkerFeed(_ request: WorkerFeedRequest, completion: @escaping (Result<WorkerFeedPayload, Error>) -> Void) {
        feedQueue.async { [connection] in
            do {
                let ack = try Self.sendObject(request.jsonObject(id: UUID().uuidString), connection: connection, userInitiated: false)
                completion(.success(try ack.decoded(WorkerFeedPayload.self)))
            } catch {
                completion(.failure(error))
            }
        }
    }
}

extension UnixSocketMutationClient {
    /// A master's whole latest message (`last_message`). An older daemon answers with the unknown-method error, which the caller reads as
    /// "show the row's preview".
    func fetchLastMessage(_ request: LastMessageRequest, completion: @escaping (Result<LastMessagePayload, Error>) -> Void) {
        feedQueue.async { [connection] in
            do {
                let ack = try Self.sendObject(request.jsonObject(id: UUID().uuidString), connection: connection, userInitiated: false)
                completion(.success(try ack.decoded(LastMessagePayload.self)))
            } catch {
                completion(.failure(error))
            }
        }
    }
}

extension UnixSocketMutationClient {
    /// A session's conversation (`conversation`). An older daemon answers with the unknown-method error.
    func fetchConversation(_ request: ConversationRequest, completion: @escaping (Result<ConversationPayload, Error>) -> Void) {
        feedQueue.async { [connection] in
            do {
                let ack = try Self.sendObject(request.jsonObject(id: UUID().uuidString), connection: connection, userInitiated: false)
                completion(.success(try ack.decoded(ConversationPayload.self)))
            } catch {
                completion(.failure(error))
            }
        }
    }
}

extension UnixSocketMutationClient {
    func fetchPullRequests(_ request: PullRequestsRequest, completion: @escaping (Result<[PullRequestRow], Error>) -> Void) {
        pullRequestQueue.async { [connection] in
            do {
                let ack = try Self.sendObject(request.jsonObject(id: UUID().uuidString), connection: connection, userInitiated: false)
                completion(.success(try ack.decoded([PullRequestRow].self)))
            } catch {
                completion(.failure(error))
            }
        }
    }

    func refreshPullRequests(_ request: PullRequestRefreshRequest, completion: @escaping (Result<Void, Error>) -> Void) {
        pullRequestRefreshQueue.async { [connection] in
            do {
                _ = try Self.sendObject(request.jsonObject(id: UUID().uuidString), connection: connection, userInitiated: false)
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
    }
}
