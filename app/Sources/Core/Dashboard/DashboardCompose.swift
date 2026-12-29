import Foundation
import Observation

/// What the message field does with a press while it has the keys: Return sends, Esc pauses, and everything else (Shift-Return
/// among it, which makes a new line) is the text's own.
public enum DashboardComposeKey: Equatable, Sendable {
    case type
    case send
    /// Esc, and with `includeWorkers` ⇧Esc. The field keeps the keys.
    case pause(includeWorkers: Bool)
    /// A Return or an Esc held back: it does nothing.
    case ignore
}

/// The daemon's reply to `session.send`: `{session_id, delivery, reason?}`. `delivery` is `accepted` (the agent's socket took the message),
/// `submitted` (it was typed into the pane) or empty (held: nothing was sent, `reason` says why).
public struct SessionSendPayload: Decodable, Equatable {
    public let sessionID: String
    public let delivery: String
    public let reason: String?

    private enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case delivery
        case reason
    }

    public init(sessionID: String, delivery: String, reason: String? = nil) {
        self.sessionID = sessionID
        self.delivery = delivery
        self.reason = reason
    }
}

/// What a send came to, as the status line near the field says it. The labels are what happened: never "received".
public enum DashboardSendOutcome: Equatable, Sendable {
    case accepted
    case submitted
    /// Nothing was sent: the screen was not at its prompt. The reason is the daemon's.
    case held(String)
    /// The send itself failed (no daemon, an unknown or stopped session, a bad request).
    case failed(String)
    /// The prompt being answered went away; `textKept` when what was typed for it is in the message now.
    case promptGone(textKept: Bool)

    public init(_ payload: SessionSendPayload) {
        switch payload.delivery {
        case "accepted": self = .accepted
        case "submitted": self = .submitted
        case "": self = .held(payload.reason ?? "the session did not take it")
        default: self = .failed("unexpected delivery \"\(payload.delivery)\"")
        }
    }

    /// Whether the message went, so the field clears; a held or failed send keeps its text.
    public var sent: Bool {
        switch self {
        case .accepted, .submitted: true
        case .held, .failed, .promptGone: false
        }
    }

    /// The status line's text.
    public var text: String {
        switch self {
        case .accepted: "Accepted"
        case .submitted: "Submitted"
        case .held(let reason): "Held: \(reason)"
        case .failed(let message): "Not sent: \(message)"
        case .promptGone(let textKept): textKept ? "The prompt is gone. Your text is in the message." : "The prompt is gone."
        }
    }

    /// The status kind whose colour tints the line: a send that did not go is the Blocked colour; the others are plain.
    public var statusKind: TrackerStatusKind? {
        sent ? nil : .blocked
    }

    /// How long the line stays: a sent message's is a short flash, a refusal's is long enough to read.
    public var lifetime: TimeInterval {
        sent ? 3 : 8
    }
}

/// The outcome the field shows, and the send it belongs to. `serial` tells one send's line from another's, so a late expiry never clears
/// a newer line.
public struct DashboardComposeStatus: Equatable, Sendable {
    public let sessionID: String
    public let outcome: DashboardSendOutcome
    public let serial: Int
    /// No bubble of the chat carries it (a refused prompt answer whose prompt is gone), so it shows above the field even where there is a chat.
    public var standsAlone = false
}

/// The Battle Report's message field, as a store: a draft per session (so a half-written message never goes to another session when the
/// cursor moves), the send in flight, and the last outcome. A send is one-shot: Return sends the draft and the field clears at once (decided
/// 2026-12-10); the text waits in `sending`, and a send that was held or failed puts it back, unless the user has written something since.
/// Replies are not here; they show in the pane as they do now.
///
/// A send to a master also makes a bubble of the chat (`pending(for:)`, a `DashboardPendingSend`) that shows its state until the
/// conversation holds the message: the status line is for sessions that have no chat.
///
/// Not thread-safe; callers use it on the main thread.
@Observable
public final class DashboardCompose {
    /// The line near the field, for the session it belongs to; nil when none shows.
    public private(set) var status: DashboardComposeStatus?
    /// Counts focus requests, so the field takes the keyboard when it changes (`i`).
    public private(set) var focusRequest = 0
    /// The sends of each session's chat that its conversation does not hold yet, oldest first. Observed: the pane reads it.
    public private(set) var pendingSends: [String: [DashboardPendingSend]] = [:] {
        didSet { onPendingChange?() }
    }

    /// The most sends one session's chat keeps: a refused send's bubble goes with the next edit or send, a delivered one with its entry.
    public static let maxPending = 8

    /// Observed: the field's view reads `draft(for:)`, so a draft cleared by a send, or put back by a refused one, redraws it.
    private var drafts: [String: String] = [:]
    /// The text of each session's send in flight. Observed: the field's view reads `isInputDisabled(for:)`, so a reply re-enables it.
    private var sending: [String: String] = [:]
    @ObservationIgnored private var serial = 0
    @ObservationIgnored private var pendingSerial = 0
    @ObservationIgnored private var trackedSends: [String: Int] = [:]
    @ObservationIgnored private let now: () -> Date
    /// Asked to run when a line shows, with its serial and how long it stays; the App schedules `expire`.
    @ObservationIgnored public var onStatus: ((Int, TimeInterval) -> Void)?
    /// Called whenever `pendingSends` is set, for the store, which makes the pane's chat again.
    @ObservationIgnored public var onPendingChange: (() -> Void)?

    public init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    public func draft(for sessionID: String) -> String {
        drafts[sessionID] ?? ""
    }

    /// The user typed. A held or failed line goes: it was about the text as it stood.
    public func setDraft(_ text: String, for sessionID: String) {
        guard text != draft(for: sessionID) else {
            return
        }
        drafts[sessionID] = text.isEmpty ? nil : text
        if status?.sessionID == sessionID, status?.outcome.sent == false {
            status = nil
        }
        // A refused send's bubble was about the text as it stood.
        dropRefused(for: sessionID)
    }

    /// The sends the chat of `sessionID` shows besides its conversation, oldest first.
    public func pending(for sessionID: String) -> [DashboardPendingSend] {
        pendingSends[sessionID] ?? []
    }

    public func isSending(_ sessionID: String) -> Bool {
        sending[sessionID] != nil
    }

    /// Text typed somewhere else joins the session's draft, on a line of its own.
    public func append(_ text: String, for sessionID: String) {
        guard !text.isEmpty else {
            return
        }
        let held = draft(for: sessionID)
        setDraft(held.isEmpty ? text : "\(held)\n\(text)", for: sessionID)
    }

    /// A pause took the stopped message back out of the harness: it returns to the draft for an edit, before whatever has joined the draft since,
    /// as a refused send's text does. The chat's own bubble of it goes, since the message is in the field now and the agent has dropped it.
    public func takeBack(_ text: String, for sessionID: String) {
        guard !text.isEmpty else {
            return
        }
        let held = draft(for: sessionID)
        setDraft(held.isEmpty ? text : "\(text)\n\(held)", for: sessionID)
        if let sends = pendingSends[sessionID] {
            let left = sends.filter { $0.state != .sent || !text.contains($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            if left != sends {
                pendingSends[sessionID] = left.isEmpty ? nil : left
            }
        }
    }

    /// Whether the field of `sessionID` takes no typing: while its send is in flight (Return pressed, no reply yet) the field is empty and
    /// disabled, and Return sends nothing. The reply (sent, held or failed, and a send that got no reply fails when the socket's read times out,
    /// 35 s) enables it again; a held or failed send puts the text back. Per session: another session's field is its own.
    public func isInputDisabled(for sessionID: String) -> Bool {
        isSending(sessionID)
    }

    public func requestFocus() {
        focusRequest &+= 1
    }

    /// Starts a send of `sessionID`'s draft: the request to run, or nil when there is nothing to send (an empty draft) or one is already out.
    /// `showsBubble` is for a session whose chat shows the send (a master): it gets a bubble in the sending state.
    public func begin(sessionID: String, showsBubble: Bool = false) -> ServeMutationRequest? {
        let text = draft(for: sessionID)
        guard sending[sessionID] == nil, let request = try? ServeMutationRequests.sessionSend(sessionID: sessionID, text: text) else {
            return nil
        }
        sending[sessionID] = text
        drafts[sessionID] = nil
        dropRefused(for: sessionID)
        if showsBubble {
            pendingSerial &+= 1
            trackedSends[sessionID] = pendingSerial
            var sends = pending(for: sessionID)
            sends.append(DashboardPendingSend(id: pendingSerial, text: text, at: now(), state: .sending))
            pendingSends[sessionID] = Array(sends.suffix(Self.maxPending))
        }
        return request
    }

    /// The daemon answered, or the send failed. A message that went needs nothing more (the draft cleared at `begin`); one that was held or
    /// failed puts its text back for an edit and a resend, before whatever has joined the draft since: nothing is overwritten.
    public func finish(sessionID: String, result: Result<SessionSendPayload, Error>) {
        let sentText = sending.removeValue(forKey: sessionID)
        let outcome: DashboardSendOutcome
        switch result {
        case .success(let payload): outcome = DashboardSendOutcome(payload)
        case .failure(let error): outcome = .failed(Self.message(for: error))
        }
        if !outcome.sent, let sentText {
            let joined = draft(for: sessionID)
            drafts[sessionID] = joined.isEmpty ? sentText : "\(sentText)\n\(joined)"
        }
        if let id = trackedSends.removeValue(forKey: sessionID), var sends = pendingSends[sessionID], let index = sends.firstIndex(where: { $0.id == id }) {
            switch outcome {
            case .accepted, .submitted: sends[index].state = .sent
            case .held(let reason): sends[index].state = .held(reason)
            case .failed(let message): sends[index].state = .failed(message)
            case .promptGone: break
            }
            pendingSends[sessionID] = sends
        }
        report(outcome, for: sessionID)
    }

    /// Says `outcome` in the line near the field, for its lifetime.
    public func report(_ outcome: DashboardSendOutcome, for sessionID: String, standsAlone: Bool = false) {
        serial &+= 1
        status = DashboardComposeStatus(sessionID: sessionID, outcome: outcome, serial: serial, standsAlone: standsAlone)
        onStatus?(serial, outcome.lifetime)
    }

    /// The line's lifetime is up: it goes, unless a newer one has replaced it.
    public func expire(serial: Int) {
        if status?.serial == serial {
            status = nil
        }
    }

    /// The conversation of `sessionID` was read: the sends it holds are its entries now and leave the chat's own list.
    public func reconcile(sessionID: String, entries: [ConversationEntry]) {
        guard let sends = pendingSends[sessionID] else {
            return
        }
        let left = DashboardChat.unmatched(sends, entries: entries)
        if left != sends {
            pendingSends[sessionID] = left.isEmpty ? nil : left
        }
    }

    /// The page opens: a delivered send the conversation never held (a harness that records no entry for it) does not stay for ever.
    public func resetPending() {
        let kept = pendingSends.mapValues { $0.filter { $0.state == .sending } }.filter { !$0.value.isEmpty }
        if kept != pendingSends {
            pendingSends = kept
        }
    }

    private func dropRefused(for sessionID: String) {
        guard let sends = pendingSends[sessionID], sends.contains(where: { !$0.state.isDelivered }) else {
            return
        }
        let left = sends.filter { $0.state.isDelivered }
        pendingSends[sessionID] = left.isEmpty ? nil : left
    }

    /// Keeps the drafts of the sessions still listed.
    public func keep(_ ids: Set<String>) {
        drafts = drafts.filter { ids.contains($0.key) }
        sending = sending.filter { ids.contains($0.key) }
        trackedSends = trackedSends.filter { ids.contains($0.key) }
        if pendingSends.contains(where: { !ids.contains($0.key) }) {
            pendingSends = pendingSends.filter { ids.contains($0.key) }
        }
        if let status, !ids.contains(status.sessionID) {
            self.status = nil
        }
    }

    private static func message(for error: Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return text.isEmpty ? "the send failed" : text
    }
}
