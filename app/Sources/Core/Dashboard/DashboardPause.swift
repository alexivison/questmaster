import Foundation

// Pausing a session stops its running turn, as Esc in its terminal does (`session.interrupt`). There is no paused state and nothing to resume:
// the row turns idle from the daemon's own state.

/// What a Battle Report row can pause right now.
public struct DashboardPauseOptions: Equatable, Sendable {
    /// The row's own turn is running.
    public let session: Bool
    /// The row is a master, and its turn or one of its workers' is running.
    public let group: Bool
    /// The row is a master with workers: its menu offers the group as well as the session.
    public let hasWorkers: Bool

    public init(session: Bool = false, group: Bool = false, hasWorkers: Bool = false) {
        self.session = session
        self.group = group
        self.hasWorkers = hasWorkers
    }
}

extension DashboardRow {
    /// Mid-turn (working, or waiting on the user inside the turn) or compacting.
    var isTurnRunning: Bool { Self.isMidTurn(status.kind) || isCompacting }
}

extension DashboardGroup {
    /// The pauses the row `id` of this group offers. Workers a status filter hides count: the daemon pauses them too.
    public func pauseOptions(for id: String) -> DashboardPauseOptions {
        guard let row = rows.first(where: { $0.id == id }) else {
            return DashboardPauseOptions()
        }
        guard row.kind == .master else {
            return DashboardPauseOptions(session: row.isTurnRunning)
        }
        let members = workers + hiddenWorkers
        return DashboardPauseOptions(
            session: row.isTurnRunning, group: row.isTurnRunning || members.contains(where: \.isTurnRunning), hasWorkers: !members.isEmpty
        )
    }
}

/// What one session's interrupt came to. `outcome` says what happened, never more.
public enum SessionInterruptOutcome: String, Decodable, Sendable {
    /// The turn was seen to end.
    case interrupted
    /// Sent, its effect not confirmed. An outcome this app does not know reads as this.
    case requested
    /// No turn was running: nothing was sent.
    case idle
    /// Nothing was sent.
    case refused

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .requested
    }
}

public struct SessionInterruptResult: Decodable, Equatable, Sendable {
    public let sessionID: String
    public let outcome: SessionInterruptOutcome
    public let reason: String?

    private enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case outcome, reason
    }

    public init(sessionID: String, outcome: SessionInterruptOutcome, reason: String? = nil) {
        self.sessionID = sessionID
        self.outcome = outcome
        self.reason = reason
    }
}

/// The reply to `session.interrupt`: the named session first, then any workers.
public struct SessionInterruptPayload: Decodable, Equatable, Sendable {
    public let sessionID: String
    public let results: [SessionInterruptResult]

    private enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case results
    }

    public init(sessionID: String, results: [SessionInterruptResult]) {
        self.sessionID = sessionID
        self.results = results
    }
}

/// One pause the user asked for.
public struct DashboardPauseRequest: Hashable, Sendable {
    public let sessionID: String
    public let includeWorkers: Bool

    public init(sessionID: String, includeWorkers: Bool) {
        self.sessionID = sessionID
        self.includeWorkers = includeWorkers
    }
}

/// The pauses that are out. The same one is not sent again until its reply lands, so a second press never sends a second Esc.
public final class DashboardPause {
    /// Sends the request; the App sets it (`DashboardController`) and answers with `finish`.
    public var onRequest: ((DashboardPauseRequest, ServeMutationRequest) -> Void)?
    private var running: Set<DashboardPauseRequest> = []

    public init() {}

    public func start(_ request: DashboardPauseRequest) {
        guard let onRequest, !running.contains(request),
              let mutation = try? ServeMutationRequests.sessionInterrupt(sessionID: request.sessionID, includeWorkers: request.includeWorkers) else {
            return
        }
        running.insert(request)
        onRequest(request, mutation)
    }

    /// Ends the pause and returns what the user is told, nil when there is nothing to say. `name` is what a session is called.
    public func finish(
        _ request: DashboardPauseRequest, result: Result<SessionInterruptPayload, Error>, name: (String) -> String
    ) -> String? {
        running.remove(request)
        switch result {
        case .success(let payload):
            return Self.message(for: payload.results, name: name)
        case .failure(let error):
            let target = name(request.sessionID) + (request.includeWorkers ? " and its workers" : "")
            return MutationFailureFeedback.message(label: "pause \(target)", errorDescription: error.localizedDescription)
        }
    }

    /// One message for all the sessions that were refused or not confirmed, a line for each outcome and reason, naming its sessions.
    /// `interrupted` and `idle` are silent.
    static func message(for results: [SessionInterruptResult], name: (String) -> String) -> String? {
        struct Line: Hashable {
            let outcome: SessionInterruptOutcome
            let reason: String
        }
        var lines: [Line] = []
        var names: [Line: [String]] = [:]
        for result in results where result.outcome == .refused || result.outcome == .requested {
            let line = Line(outcome: result.outcome, reason: result.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            if names[line] == nil {
                lines.append(line)
            }
            names[line, default: []].append(name(result.sessionID))
        }
        guard !lines.isEmpty else {
            return nil
        }
        return lines.map { line in
            let sessions = names[line, default: []].joined(separator: ", ")
            if line.outcome == .refused {
                return MutationFailureFeedback.message(label: "pause \(sessions)", errorDescription: line.reason)
            }
            return line.reason.isEmpty ? "Pause requested for \(sessions)." : "Pause requested for \(sessions): \(line.reason)"
        }.joined(separator: "\n")
    }
}
