import Foundation

/// What became of a message the user sent to a master, as the chat's user bubble says under it. The words are what happened: the
/// daemon's reply ("sent" is the harness's socket or the screen taking it, never the agent having read it), the agent's state when it
/// arrived ("queued": the agent was mid-turn, so it waits), and the harness's own sign that the agent pulled it into a turn ("taken").
public enum DashboardReceipt: Equatable, Sendable {
    /// The request is out; the daemon has not answered.
    case sending
    /// The daemon delivered it (`accepted` or `submitted`); the conversation does not hold it yet.
    case sent
    /// The agent was in the middle of a turn when it arrived, so it waits for the agent to take it.
    case queued
    /// The agent pulled it into a turn.
    case taken
    /// Nothing was sent: the screen was not at its prompt. The reason is the daemon's.
    case held(String)
    /// The send itself failed (no daemon, an unknown or stopped session, a bad request).
    case failed(String)

    /// The mark under the bubble.
    public var text: String {
        switch self {
        case .sending: "sending"
        case .sent: "sent"
        case .queued: "queued"
        case .taken: "taken"
        case .held(let reason): "held: \(reason)"
        case .failed(let message): "not sent: \(message)"
        }
    }

    /// Whether the line says the word at all: a taken message shows only its time and avatar (taken is the settled state, nothing left to say).
    public var showsMark: Bool {
        switch self {
        case .taken: false
        case .sending, .sent, .queued, .held, .failed: true
        }
    }

    /// Whether the message did not go: its bubble and mark take the Blocked colour, and the draft stays in the field.
    public var isRefused: Bool {
        switch self {
        case .held, .failed: true
        case .sending, .sent, .queued, .taken: false
        }
    }

    /// Whether the bubble's text is dimmer, as Claude Code's TUI dims a message it has not taken: the send is still out (`sending`), waits
    /// for the agent to take it (`queued`) or did not go (`held`, `failed`). A delivered or taken message (`sent`, `taken`) is full.
    public var dimsText: Bool {
        switch self {
        case .sending, .queued, .held, .failed: true
        case .sent, .taken: false
        }
    }

    /// The status kind whose colour tints a refused send's bubble and mark; the others are plain.
    public var statusKind: TrackerStatusKind? {
        isRefused ? .blocked : nil
    }
}

/// A send of the user's to a master that the conversation does not hold yet: the optimistic bubble. It is made when Return sends, moves
/// from sending to sent (or held, or failed) with the daemon's answer, and goes when the conversation holds the message as an entry
/// (`DashboardChat.unmatched`), which carries the receipts from then on.
public struct DashboardPendingSend: Equatable, Identifiable, Sendable {
    public enum State: Equatable, Sendable {
        case sending
        case sent
        case held(String)
        case failed(String)

        /// Whether the daemon delivered the message, or may have: a refused one never reaches the conversation.
        public var isDelivered: Bool {
            switch self {
            case .sending, .sent: true
            case .held, .failed: false
            }
        }
    }

    public let id: Int
    public let text: String
    public let at: Date
    public internal(set) var state: State

    public init(id: Int, text: String, at: Date, state: State) {
        self.id = id
        self.text = text
        self.at = at
        self.state = state
    }

    public var receipt: DashboardReceipt {
        switch state {
        case .sending: .sending
        case .sent: .sent
        case .held(let reason): .held(reason)
        case .failed(let message): .failed(message)
        }
    }
}
