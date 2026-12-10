import Foundation

/// The pull request counts a Battle Report row draws as chips in place of its pull requests: open, draft, conflicting and merged, and how many
/// have CI failing. A master's are the daemon's `pull_request_counts` (its live watch scope, its workers' watches included); a worker's are
/// counted the same way over the pull requests it owns on the page. CI failing is not in the daemon's counts, so it is counted from the Watcher
/// rows of the master's group or the worker's own. Closed pull requests are not drawn.
public struct DashboardPullRequestChips: Equatable, Sendable {
    public let open: Int
    public let draft: Int
    public let conflicts: Int
    public let merged: Int
    public let ciFailing: Int

    public init(open: Int = 0, draft: Int = 0, conflicts: Int = 0, merged: Int = 0, ciFailing: Int = 0) {
        self.open = open
        self.draft = draft
        self.conflicts = conflicts
        self.merged = merged
        self.ciFailing = ciFailing
    }

    /// A master's: the daemon's counts, and the CI failures counted from its group's rows.
    public init(counts: PullRequestCounts, ciFailing: Int) {
        self.init(open: counts.open, draft: counts.draft, conflicts: counts.conflicts, merged: counts.merged, ciFailing: ciFailing)
    }

    /// A worker's: its own rows, one chip count per pull request by the daemon's rule (a conflicting open or draft one counts only under
    /// conflicts; an inaccessible or closed one counts nowhere), and the rows whose CI is failing.
    public init(rows: [PullRequestDisplayRow]) {
        var open = 0, draft = 0, conflicts = 0, merged = 0
        for row in rows {
            switch (row.gitState, row.gitLook) {
            case (.open, .conflicting), (.draft, .conflicting): conflicts += 1
            case (.open, _): open += 1
            case (.draft, _): draft += 1
            case (.merged, _): merged += 1
            default: break
            }
        }
        self.init(open: open, draft: draft, conflicts: conflicts, merged: merged, ciFailing: Self.ciFailing(in: rows))
    }

    /// How many of `rows` have a failing CI.
    public static func ciFailing(in rows: [PullRequestDisplayRow]) -> Int {
        rows.filter { $0.ciLook == .failure }.count
    }

    /// No chip to draw.
    public var isEmpty: Bool { open + draft + conflicts + merged + ciFailing == 0 }

    /// A count as a chip shows it: a number up to 9, then `9+`.
    public static func label(_ count: Int) -> String {
        count > 9 ? "9+" : "\(count)"
    }
}
