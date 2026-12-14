import Foundation

/// One pull request as a Battle Report group draws it: the git state icon, the CI mark when the pull request has checks, then `#number title`.
/// The git state is the Watcher's (open, draft, conflicting, merged); closed, inaccessible and not yet polled pull requests are not drawn.
public struct DashboardPullRequestLine: Equatable, Identifiable, Sendable {
    /// The git state icon: a conflicting open or draft pull request is `conflicting` and nothing else (the Watcher's rule).
    public enum Kind: Equatable, Sendable {
        case open, draft, conflicting, merged
    }

    /// The pull request's CI as a mark: passing, failing or still running. A pull request with no CI has no mark (`checks` is nil).
    public enum Checks: Equatable, Sendable {
        case passing, failing, pending
    }

    public let id: String
    public let kind: Kind
    public let checks: Checks?
    /// `#number`, then the title (the key while the status has none).
    public let label: String
    public let url: URL?

    public init(id: String, kind: Kind, checks: Checks?, label: String, url: URL?) {
        self.id = id
        self.kind = kind
        self.checks = checks
        self.label = label
        self.url = url
    }

    /// The line for `row`, nil when the row is not drawn (closed, inaccessible, not polled yet).
    public init?(row: PullRequestDisplayRow) {
        switch (row.gitState, row.gitLook) {
        case (.open, .conflicting), (.draft, .conflicting): kind = .conflicting
        case (.open, _): kind = .open
        case (.draft, _): kind = .draft
        case (.merged, _): kind = .merged
        case (.closed, _), (.unknown, _): return nil
        }
        switch row.ciLook {
        case .success: checks = .passing
        case .failure: checks = .failing
        case .pending: checks = .pending
        case .none: checks = nil
        }
        id = row.pullRequest.key
        label = "\(row.numberLabel) \(row.title)"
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
