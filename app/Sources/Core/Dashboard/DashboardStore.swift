import Foundation
import Observation

/// The reads the Dashboard wants run now: a worker feed pull per master that needs one and a pull-request pull per master whose
/// watched set changed. The App target runs each and hands the response back.
public struct DashboardRequests: Equatable {
    public var feeds: [WorkerFeedRequest] = []
    public var pullRequests: [PullRequestsRequest] = []

    public var isEmpty: Bool { feeds.isEmpty && pullRequests.isEmpty }

    public init(feeds: [WorkerFeedRequest] = [], pullRequests: [PullRequestsRequest] = []) {
        self.feeds = feeds
        self.pullRequests = pullRequests
    }
}

/// The Dashboard's data: the page it lists, built from the tracker and from one worker feed read and one pull-request read per
/// master. Each read is the Worker Log's and the Watcher's own store (`WorkerChatStore`, `PullRequestStore`), kept per master
/// beside the others, so cursors, hidden-worker budgets, revisions and retries are theirs and none is parsed twice. A master
/// that leaves the tracker takes its stores with it. Nothing is read while the page is hidden; showing it reads what moved
/// since, from the cursors the stores kept.
///
/// Not thread-safe; callers use it on the main thread.
@Observable
public final class DashboardStore {
    public private(set) var page = DashboardPage(groups: [])

    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let homeDirectory: String
    @ObservationIgnored private var feeds: [String: WorkerChatStore] = [:]
    @ObservationIgnored private var pullRequestStores: [String: PullRequestStore] = [:]
    @ObservationIgnored private var repos: [TrackerRepo] = []
    @ObservationIgnored private var isVisible = false

    public init(calendar: Calendar = .autoupdatingCurrent, homeDirectory: String = NSHomeDirectory()) {
        self.calendar = calendar
        self.homeDirectory = homeDirectory
    }

    /// Call on every runtime update and whenever the page shows or hides. Returns the reads to run now.
    public func sync(repos: [TrackerRepo], isVisible: Bool) -> DashboardRequests {
        self.repos = repos
        self.isVisible = isVisible
        let sessions = repos.flatMap { $0.sessions }
        let masterIDs = sessions.filter { SessionRoleKind(role: $0.role) == .master }.map(\.id)
        let live = Set(masterIDs)
        feeds = feeds.filter { live.contains($0.key) }
        pullRequestStores = pullRequestStores.filter { live.contains($0.key) }

        var requests = DashboardRequests()
        for id in masterIDs {
            let feed = feeds[id] ?? WorkerChatStore(calendar: calendar, homeDirectory: homeDirectory)
            let pulls = pullRequestStores[id] ?? PullRequestStore()
            feeds[id] = feed
            pullRequestStores[id] = pulls
            if let request = feed.sync(selectedSessionID: id, sessions: sessions, isVisible: isVisible) {
                requests.feeds.append(request)
            }
            if let request = pulls.sync(selectedSessionID: id, sessions: sessions, isVisible: isVisible) {
                requests.pullRequests.append(request)
            }
        }
        // A hidden page isn't read, so it isn't rebuilt either; showing it rebuilds.
        if isVisible {
            rebuild()
        }
        return requests
    }

    /// A master's feed read came back; returns its follow-up. A response for a master that has gone is dropped.
    public func receive(_ payload: WorkerFeedPayload, for request: WorkerFeedRequest) -> WorkerFeedRequest? {
        guard let feed = feeds[request.masterID] else {
            return nil
        }
        let followUp = feed.receive(payload, for: request)
        rebuild()
        return followUp
    }

    /// A feed read failed; the next `sync` retries it.
    public func fail(_ request: WorkerFeedRequest) {
        feeds[request.masterID]?.fail(request)
    }

    /// A master's pull-request read came back; returns its follow-up.
    public func apply(_ response: [PullRequestRow], for request: PullRequestsRequest) -> PullRequestsRequest? {
        guard let store = pullRequestStores[request.sessionID] else {
            return nil
        }
        let followUp = store.apply(response: response, for: request)
        rebuild()
        return followUp
    }

    /// A pull-request read failed; the rows stay as they were, and a later revision or showing the page tries again.
    public func fail(error: Error, for request: PullRequestsRequest) -> PullRequestsRequest? {
        pullRequestStores[request.sessionID]?.fail(error: error, for: request)
    }

    private func rebuild() {
        guard isVisible else {
            return
        }
        var workerLines: [String: [WorkerChatLine]] = [:]
        for session in repos.flatMap({ $0.sessions }) where SessionRoleKind(role: session.role) == .worker {
            let lines = feeds[session.parentID]?.recentLines(
                forWorker: session.id, limit: DashboardModel.workerEntryLimit, excluding: [.thinking]
            ) ?? []
            if !lines.isEmpty {
                workerLines[session.id] = lines
            }
        }
        let next = DashboardModel.build(
            repos: repos,
            pullRequests: pullRequestStores.values.flatMap(\.rows),
            workerLines: workerLines,
            calendar: calendar
        )
        if next != page {
            page = next
        }
    }
}
