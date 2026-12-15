import Foundation

/// One pull request as a Battle Report group draws it: the compact form of the Watcher's row. The git state icon, the review icon and `CI` in the CI
/// colour (the Watcher's second line, less the diff counter, author and watchers), then `#number title`. Every mark is the Watcher's
/// (`PullRequestDisplayRow.gitMark`, `reviewMark`, `ciTone`); the line decides none of them. Closed, inaccessible and not yet polled pull requests are
/// not drawn.
public struct DashboardPullRequestLine: Equatable, Identifiable, Sendable {
    public let id: String
    public let git: PullRequestMark
    public let review: PullRequestMark
    public let ci: PullRequestTone
    /// `#number`, then the title (the key while the status has none).
    public let label: String
    /// The label drops to the dimmed grey, as the marks do (`PullRequestDisplayRow.dimsTitle`).
    public let dimsLabel: Bool
    /// The state in words (`open, approved, CI passing`), for the tooltip and the accessibility label.
    public let summary: String
    public let url: URL?

    public init(id: String, git: PullRequestMark, review: PullRequestMark, ci: PullRequestTone, label: String, dimsLabel: Bool = false, summary: String = "", url: URL?) {
        self.id = id
        self.git = git
        self.review = review
        self.ci = ci
        self.label = label
        self.dimsLabel = dimsLabel
        self.summary = summary
        self.url = url
    }

    /// The line for `row`, nil when the row is not drawn (closed, inaccessible, not polled yet).
    public init?(row: PullRequestDisplayRow) {
        switch row.gitState {
        case .open, .draft, .merged: break
        case .closed, .unknown: return nil
        }
        guard let git = row.gitMark else { return nil }
        self.git = git
        review = row.reviewMark
        ci = row.ciTone
        id = row.pullRequest.key
        label = "\(row.numberLabel) \(row.title)"
        dimsLabel = row.dimsTitle
        summary = row.stateSummary
        url = row.url
    }
}

/// The pull requests a Battle Report group draws, one line each in the group's right column: the pull requests of the group's master and the workers
/// shown under it, those the Watcher would draw as open, draft, conflicting or merged, in the Watcher's order. There is no cap: a tall card is rare.
public struct DashboardPullRequestColumn: Equatable, Sendable {
    /// Every pull request drawn, in order.
    public let lines: [DashboardPullRequestLine]

    public init(lines: [DashboardPullRequestLine] = []) {
        self.lines = lines
    }

    public init(rows: [PullRequestDisplayRow]) {
        self.init(lines: rows.compactMap(DashboardPullRequestLine.init(row:)))
    }

    public var isEmpty: Bool { lines.isEmpty }
}
