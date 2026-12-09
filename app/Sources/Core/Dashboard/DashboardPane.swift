import Foundation

/// A master's latest message as the detail pane shows it: the plain-text paragraphs, none clamped, and the time it was said.
public struct DashboardPaneMessage: Equatable {
    public let paragraphs: [String]
    public let time: String
    /// Whether it is the turn-end reply (upright, the body grey) and not a mid-turn message or the narration (italic, dimmer).
    public let isFinal: Bool

    public init(paragraphs: [String], time: String, isFinal: Bool = false) {
        self.paragraphs = paragraphs
        self.time = time
        self.isFinal = isFinal
    }
}

/// What a kind of session shows under its header in the pane: a master its chat with the user, a worker its Worker Log.
public enum DashboardPaneBody: Equatable {
    /// A master's conversation with the user: the user's words and the agent's final reply of each turn.
    case conversation(DashboardPaneChat)
    /// A master's latest message, when its conversation is not there (an older daemon, or one not read yet); nil when it has said nothing.
    case message(DashboardPaneMessage?)
    /// A worker's newest feed lines, oldest first, as the Worker Log draws them.
    case workerLog([WorkerChatLine])
}

/// The detail pane: the session the keyboard cursor is on, what it shows by kind, and the pull requests it owns. The pane follows the
/// cursor and never the pointer. The App draws it and decides nothing.
public struct DashboardPane: Equatable {
    /// The selected row with its group's name: the plate, the state line and the pill are drawn from it.
    public let entry: DashboardRowEntry
    public let body: DashboardPaneBody
    /// A master's workers, in the group's order, for the pane's Workers section; empty for a worker.
    public let workers: [DashboardRow]

    /// A worker's pane keeps this many of its newest lines at most (the store reads `WorkerChatStore.recentRecordLimit` records).
    public static let workerLineLimit = 40

    public init(entry: DashboardRowEntry, body: DashboardPaneBody, workers: [DashboardRow] = []) {
        self.entry = entry
        self.body = body
        self.workers = workers
    }

    public var row: DashboardRow { entry.row }
    public var isMaster: Bool { row.kind == .master }
    /// Whether the pane shows a chat: its sends' outcomes are bubbles' marks, so the message field has no status line of its own.
    public var showsChat: Bool {
        if case .conversation = body {
            return true
        }
        return false
    }
    /// The session's own pull requests, as its row lists them.
    public var pullRequests: [PullRequestDisplayRow] { row.pullRequests }
    public var pullRequestCount: Int { row.pullRequests.count }

    /// The pane for `entry`: a master shows its `conversation` once it has one, else its latest message (`fullMessage` when the daemon has
    /// sent the whole one), and its `workers`; a worker the `workerLines` it was given (the store reads them). A master's `pending` are
    /// the user's sends its conversation does not hold yet; they show in the chat as bubbles.
    public static func make(
        entry: DashboardRowEntry, workerLines: [WorkerChatLine], workers: [DashboardRow] = [], fullMessage: TrackerMessage? = nil,
        conversation: [ConversationEntry] = [], pending: [DashboardPendingSend] = [], calendar: Calendar
    ) -> DashboardPane {
        switch entry.row.kind {
        case .master:
            let thinking = DashboardChat.thinking(of: entry.row.session, full: fullMessage)
            if let chat = DashboardChat.make(entries: conversation, pending: pending, thinking: thinking, calendar: calendar) {
                return DashboardPane(entry: entry, body: .conversation(chat), workers: workers)
            }
            return DashboardPane(
                entry: entry,
                body: .message(DashboardModel.masterMessage(of: entry.row.session, full: fullMessage, calendar: calendar)),
                workers: workers
            )
        case .worker:
            return DashboardPane(entry: entry, body: .workerLog(workerLines))
        }
    }
}
