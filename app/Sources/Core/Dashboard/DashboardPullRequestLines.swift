import Foundation

/// One pull request as a Battle Report group draws it: the compact form of the Watcher's row. The git state icon, the review icon and `CI` in the CI
/// colour (the Watcher's second line, less the diff counter, author and watchers), then `#number title`. Every mark is the Watcher's
/// (`PullRequestDisplayRow.gitMark`, `reviewMark`, `ciTone`); the line decides none of them. It draws every pull request the Watcher lists (decided
/// 2026-12-16, the user, quest qst-1797393295: "The watcher, the list and the dock should show the same things"): a closed one with the Watcher's closed
/// mark, and an inaccessible or not yet polled one with no marks and its label dimmed, as the Watcher dims it.
public struct DashboardPullRequestLine: Equatable, Identifiable, Sendable {
    public let id: String
    /// The marks, nil on a row whose state is unknown (inaccessible, or not polled yet): its slots stay empty and no `CI` word is drawn.
    public let git: PullRequestMark?
    public let review: PullRequestMark?
    public let ci: PullRequestTone?
    /// `#number`, then the title (the key while the status has none).
    public let label: String
    /// The label drops to the dimmed grey, as the marks do (`PullRequestDisplayRow.dimsTitle`).
    public let dimsLabel: Bool
    /// The state in words (`open, approved, CI passing`), for the tooltip and the accessibility label.
    public let summary: String
    public let url: URL?

    public init(
        id: String, git: PullRequestMark?, review: PullRequestMark?, ci: PullRequestTone?, label: String, dimsLabel: Bool = false, summary: String = "", url: URL?
    ) {
        self.id = id
        self.git = git
        self.review = review
        self.ci = ci
        self.label = label
        self.dimsLabel = dimsLabel
        self.summary = summary
        self.url = url
    }

    /// The line for `row`: every row has one.
    public init(row: PullRequestDisplayRow) {
        let known = row.gitMark != nil
        git = row.gitMark
        review = known ? row.reviewMark : nil
        ci = known ? row.ciTone : nil
        id = row.pullRequest.key
        label = "\(row.numberLabel) \(row.title)"
        dimsLabel = row.dimsTitle
        summary = row.isLoading ? "not polled yet" : (row.inaccessibleLabel ?? row.stateSummary)
        url = row.url
    }
}

/// The pull requests a Battle Report group draws, one line each in the group's right column: the pull requests of the group's master and the workers
/// shown under it, every one the Watcher lists, in the Watcher's order. There is no cap: a tall card is rare.
public struct DashboardPullRequestColumn: Equatable, Sendable {
    /// Every pull request drawn, in order.
    public let lines: [DashboardPullRequestLine]

    public init(lines: [DashboardPullRequestLine] = []) {
        self.lines = lines
    }

    public init(rows: [PullRequestDisplayRow]) {
        self.init(lines: rows.map(DashboardPullRequestLine.init(row:)))
    }

    public var isEmpty: Bool { lines.isEmpty }
}
