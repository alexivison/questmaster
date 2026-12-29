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
    /// The row is a master, and a worker's turn is running.
    public let workersRunning: Bool

    public init(session: Bool = false, group: Bool = false, hasWorkers: Bool = false, workersRunning: Bool = false) {
        self.session = session
        self.group = group
        self.hasWorkers = hasWorkers
        self.workersRunning = workersRunning
    }
}

/// The buttons in the message field's corner.
public struct DashboardComposeButtons: Equatable, Sendable {
    /// Pause stands in the quill's place: the session's turn is running and there is no text to send. A draft brings the quill back, so a click
    /// meant to send never stops the turn.
    public let pausesSession: Bool
    /// A second button, before the first, pauses the master and its workers: one of the workers is running.
    public let pausesGroup: Bool

    public init(pause: DashboardPauseOptions, draft: String) {
        pausesSession = pause.session && draft.allSatisfy(\.isWhitespace)
        pausesGroup = pause.workersRunning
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
        let workersRunning = members.contains(where: \.isTurnRunning)
        return DashboardPauseOptions(
            session: row.isTurnRunning, group: row.isTurnRunning || workersRunning, hasWorkers: !members.isEmpty, workersRunning: workersRunning
        )
    }
}

/// What one session's interrupt came to. `outcome` says what happened, never more.
public enum SessionInterruptOutcome: String, Decodable, Sendable {
    /// The turn was seen to end. Its reason, when it has one, is something the user should know, such as queued messages stopped with the turn.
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
    /// The user's unanswered message, taken out of the harness's input box: it joins the session's draft.
    public let restoredText: String?

    private enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case outcome, reason
        case restoredText = "restored_text"
    }

    public init(sessionID: String, outcome: SessionInterruptOutcome, reason: String? = nil, restoredText: String? = nil) {
        self.sessionID = sessionID
        self.outcome = outcome
        self.reason = reason
        self.restoredText = restoredText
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

/// What the user is told about a pause.
public struct DashboardPauseNotice: Equatable, Sendable {
    public let text: String
    /// Every line is about a turn that was stopped, so it is an ordinary notice and not a failure.
    public let isSuccess: Bool

    public init(_ text: String, isSuccess: Bool = false) {
        self.text = text
        self.isSuccess = isSuccess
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
    ) -> DashboardPauseNotice? {
        running.remove(request)
        switch result {
        case .success(let payload):
            return Self.notice(for: payload.results, name: name)
        case .failure(let error):
            let target = name(request.sessionID) + (request.includeWorkers ? " and its workers" : "")
            return DashboardPauseNotice(MutationFailureFeedback.message(label: "pause \(target)", errorDescription: error.localizedDescription))
        }
    }

    /// One message for all the sessions there is something to say about, a line for each outcome and reason, naming its sessions: the refused,
    /// the unconfirmed, and the interrupted that carry a reason. `idle`, and `interrupted` with no reason, are silent, as is `interrupted`
    /// with the message handed back: the user sees it in the field, and its reason is for an app that does not take the text.
    static func notice(for results: [SessionInterruptResult], name: (String) -> String) -> DashboardPauseNotice? {
        struct Line: Hashable {
            let outcome: SessionInterruptOutcome
            let reason: String
        }
        var lines: [Line] = []
        var names: [Line: [String]] = [:]
        for result in results where result.outcome != .idle {
            let line = Line(outcome: result.outcome, reason: result.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            if line.outcome == .interrupted && (line.reason.isEmpty || result.restoredText?.isEmpty == false) {
                continue
            }
            if names[line] == nil {
                lines.append(line)
            }
            names[line, default: []].append(name(result.sessionID))
        }
        guard !lines.isEmpty else {
            return nil
        }
        let text = lines.map { line in
            let sessions = names[line, default: []].joined(separator: ", ")
            switch line.outcome {
            case .interrupted:
                return "Paused \(sessions): \(line.reason)"
            case .refused:
                return MutationFailureFeedback.message(label: "pause \(sessions)", errorDescription: line.reason)
            case .requested, .idle:
                return line.reason.isEmpty ? "Pause requested for \(sessions)." : "Pause requested for \(sessions): \(line.reason)"
            }
        }.joined(separator: "\n")
        return DashboardPauseNotice(text, isSuccess: lines.allSatisfy { $0.outcome == .interrupted })
    }
}
