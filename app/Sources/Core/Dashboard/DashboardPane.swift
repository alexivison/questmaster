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

/// Whether the pane's Log can be drawn yet. Until it can, the pane shows a skeleton in its place and everything above it (the plate, the
/// state line, the pull requests) is already the selected session's.
public enum DashboardLogPhase: Equatable {
    /// The Log's entries show.
    case ready
    /// The cursor moved by a key and has not rested (`DashboardPaneSettle`): the Log is not built until it does.
    case settling
    /// A master's first read of its conversation is out and nothing is held yet.
    case awaitingConversation
}

/// The detail pane: the session the keyboard cursor is on, what it shows by kind, and the pull requests it owns. The pane follows the
/// cursor and never the pointer. The App draws it and decides nothing.
public struct DashboardPane: Equatable {
    /// The selected row with its group's name: the plate, the state line and the pill are drawn from it.
    public let entry: DashboardRowEntry
    public let body: DashboardPaneBody
    /// The pull requests the pane lists: a master's pane lists every one of its group (its own and its workers'), each tagged with the session
    /// whose it is, in the Watcher's order; a worker's pane lists its own, untagged.
    public let pullRequests: [PullRequestDisplayRow]
    /// The artifacts registered to the sessions the pane speaks for: a master's pane its group's, a worker's its own.
    public let artifacts: DashboardPaneArtifacts
    public let logPhase: DashboardLogPhase

    /// A worker's pane keeps this many of its newest lines at most (the store reads `WorkerChatStore.recentRecordLimit` records).
    public static let workerLineLimit = 40

    public init(
        entry: DashboardRowEntry, body: DashboardPaneBody, pullRequests: [PullRequestDisplayRow],
        artifacts: DashboardPaneArtifacts = .none, logPhase: DashboardLogPhase = .ready
    ) {
        self.entry = entry
        self.body = body
        self.pullRequests = pullRequests
        self.artifacts = artifacts
        self.logPhase = logPhase
    }

    public var row: DashboardRow { entry.row }
    public var isMaster: Bool { row.kind == .master }
    /// Whether the pane shows a chat: its sends' outcomes are bubbles' marks, so the message field has no status line of its own. A master
    /// whose Log is not drawn yet (settling, or its conversation on the way) is one, so the field does not change with it.
    public var showsChat: Bool {
        if case .conversation = body {
            return true
        }
        return isMaster && logPhase != .ready
    }
    public var pullRequestCount: Int { pullRequests.count }

    /// The pane for `entry` while its cursor has not rested: the cheap parts, the session's own, and no Log. Nothing is built for it, so a
    /// pane made again for each press of a held key costs next to nothing.
    public static func settling(entry: DashboardRowEntry, group: DashboardGroup? = nil, artifacts: DashboardPaneArtifacts = .none) -> DashboardPane {
        switch entry.row.kind {
        case .master:
            return DashboardPane(
                entry: entry, body: .message(nil), pullRequests: group?.allPullRequests ?? entry.row.pullRequests, artifacts: artifacts, logPhase: .settling
            )
        case .worker:
            return DashboardPane(entry: entry, body: .workerLog([]), pullRequests: entry.row.pullRequests, artifacts: artifacts, logPhase: .settling)
        }
    }

    /// The same pane with its Log's phase set (a master whose conversation is still to come).
    public func with(logPhase: DashboardLogPhase) -> DashboardPane {
        DashboardPane(entry: entry, body: body, pullRequests: pullRequests, artifacts: artifacts, logPhase: logPhase)
    }

    /// The pane for `entry`: a master shows its `conversation` once it has one, else its latest message (`fullMessage` when the daemon has
    /// sent the whole one), and the pull requests of its whole `group`; a worker the `workerLines` it was given (the store reads them). A master's `pending` are
    /// the user's sends its conversation does not hold yet; they show in the chat as bubbles.
    public static func make(
        entry: DashboardRowEntry, workerLines: [WorkerChatLine], group: DashboardGroup? = nil, fullMessage: TrackerMessage? = nil,
        conversation: [ConversationEntry] = [], pending: [DashboardPendingSend] = [], artifacts: DashboardPaneArtifacts = .none, calendar: Calendar
    ) -> DashboardPane {
        switch entry.row.kind {
        case .master:
            let pullRequests = group?.allPullRequests ?? entry.row.pullRequests
            let thinking = DashboardChat.thinking(of: entry.row.session, full: fullMessage)
            if let chat = DashboardChat.make(entries: conversation, pending: pending, thinking: thinking, calendar: calendar) {
                return DashboardPane(entry: entry, body: .conversation(chat), pullRequests: pullRequests, artifacts: artifacts)
            }
            return DashboardPane(
                entry: entry,
                body: .message(DashboardModel.masterMessage(of: entry.row.session, full: fullMessage, calendar: calendar)),
                pullRequests: pullRequests,
                artifacts: artifacts
            )
        case .worker:
            return DashboardPane(entry: entry, body: .workerLog(workerLines), pullRequests: entry.row.pullRequests, artifacts: artifacts)
        }
    }
}
