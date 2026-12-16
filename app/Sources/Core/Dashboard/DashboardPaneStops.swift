import Foundation

/// One stop of the detail pane's keyboard cursor. The stops run top to bottom as the pane draws them: each pull request, the Artifacts section's
/// `+N` (in its header) and each of its rows and the message field (one stop). The Log is no stop: it never takes the cursor, and its scroll keys work wherever the cursor is.
public enum DashboardPaneStop: Hashable, Sendable {
    /// A row of the Pull Requests section, by the pull request's key.
    case pullRequest(String)
    /// The Artifacts section's `+N`, shown when the pane lists more artifacts than its section draws.
    case moreArtifacts
    /// A row of the Artifacts section, by the artifact's ID.
    case artifact(String)
    case compose
}

/// The stops of the pane for one session, in order, and where Return on a pull request goes. Built by the store when the pane is, so Core owns the
/// cursor's walk and the view draws it.
public struct DashboardPaneStops: Equatable {
    public let stops: [DashboardPaneStop]
    /// A pull request's page, by its key; a pull request with none has no entry (Return does nothing on it).
    public let urls: [String: URL]

    public static let none = DashboardPaneStops(stops: [], urls: [:])

    public init(stops: [DashboardPaneStop], urls: [String: URL]) {
        self.stops = stops
        self.urls = urls
    }

    public static func make(pane: DashboardPane) -> DashboardPaneStops {
        var stops = pane.pullRequests.map { DashboardPaneStop.pullRequest($0.pullRequest.key) }
        if pane.artifacts.hidden > 0 {
            stops.append(.moreArtifacts)
        }
        stops += pane.artifacts.rows.map { .artifact($0.id) }
        stops.append(.compose)
        var urls: [String: URL] = [:]
        for pull in pane.pullRequests {
            urls[pull.pullRequest.key] = pull.url
        }
        return DashboardPaneStops(stops: stops, urls: urls)
    }
}
