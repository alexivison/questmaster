import Foundation

/// A master's latest message as the detail pane shows it: the plain-text paragraphs, none clamped, and the time it was said.
public struct DashboardPaneMessage: Equatable {
    public let paragraphs: [String]
    public let time: String

    public init(paragraphs: [String], time: String) {
        self.paragraphs = paragraphs
        self.time = time
    }
}

/// What a kind of session shows under its header in the pane: a master its latest message, a worker its Worker Log.
public enum DashboardPaneBody: Equatable {
    /// A master's latest message; nil when it has said nothing.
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
    /// The session's own pull requests, as its row lists them.
    public var pullRequests: [PullRequestDisplayRow] { row.pullRequests }
    public var pullRequestCount: Int { row.pullRequests.count }

    /// The pane for `entry`: a master shows its latest message (`fullMessage` when the daemon has sent the whole one) and its `workers`, a
    /// worker the `workerLines` it was given (the store reads them).
    public static func make(
        entry: DashboardRowEntry, workerLines: [WorkerChatLine], workers: [DashboardRow] = [], fullMessage: TrackerMessage? = nil,
        calendar: Calendar
    ) -> DashboardPane {
        switch entry.row.kind {
        case .master:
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
