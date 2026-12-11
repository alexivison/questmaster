import Foundation

/// One pull request as a Battle Report row draws it: the git state icon, `#number title`, and, when the pull request has checks, their mark.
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

/// The pull requests a Battle Report row draws, one line each in the row's pull request column: the pull requests its session watches (a pull
/// request shows once, on the row of the session that watches it), those the Watcher would draw as open, draft, conflicting or merged, in
/// the Watcher's order. The column holds `lineLimit` lines: with more pull requests than that the last line reads `+n more`. A folded
/// worker's chip shows only each pull request's marks, up to the same limit.
public struct DashboardPullRequestColumn: Equatable, Sendable {
    /// The most lines a row's column draws, the `+n more` line included.
    public static let lineLimit = 5

    /// Every pull request the row draws, in order.
    public let all: [DashboardPullRequestLine]

    public init(all: [DashboardPullRequestLine] = []) {
        self.all = all
    }

    public init(rows: [PullRequestDisplayRow]) {
        self.init(all: rows.compactMap(DashboardPullRequestLine.init(row:)))
    }

    public var isEmpty: Bool { all.isEmpty }

    /// The pull request lines the column draws: all of them up to `lineLimit`, else the first `lineLimit - 1` and a `+n more` line after them.
    public var lines: [DashboardPullRequestLine] {
        all.count > Self.lineLimit ? Array(all.prefix(Self.lineLimit - 1)) : all
    }

    /// How many pull requests the `+n more` line stands for; zero when every one has its line.
    public var more: Int {
        all.count > Self.lineLimit ? all.count - (Self.lineLimit - 1) : 0
    }

    /// The `+n more` line's text, nil when there is none.
    public var moreLabel: String? {
        more > 0 ? "+\(more) more" : nil
    }

    /// The lines the column occupies, the `+n more` line included.
    public var lineCount: Int { lines.count + (more > 0 ? 1 : 0) }

    /// What a quiet line's chip draws for the worker's pull requests: one mark each, at most `lineLimit`.
    public var chipMarks: [DashboardPullRequestLine] { Array(all.prefix(Self.lineLimit)) }
}
