import Foundation

public struct PullRequestsResponse: Decodable {
    public let data: [PullRequestRow]
}

public struct PullRequestRow: Decodable, Equatable {
    public struct Watcher: Decodable, Equatable {
        public let sessionID: String
        public let addedAt: String

        private enum CodingKeys: String, CodingKey {
            case sessionID = "session_id", addedAt = "added_at"
        }
    }

    public let key: String
    public let host: String
    public let owner: String
    public let repo: String
    public let number: Int
    public let watchers: [Watcher]
    public let status: PullRequestStatus?
}

public struct PullRequestStatus: Decodable, Equatable {
    public let title: String?
    public let url: String?
    /// The PR author's login; nil when the authenticated viewer wrote the PR.
    public let author: String?
    public let state: PullRequestState?
    public let draft: Bool
    public let conflicts: Bool?
    public let headSHA: String?
    public let updatedAt: String?
    public let additions: Int
    public let deletions: Int
    public let review: PullRequestReview?
    public let ci: PullRequestCI?
    public let changedAt: String?
    public let inaccessibleReason: PullRequestInaccessibleReason?
    public let stale: Bool

    private enum CodingKeys: String, CodingKey {
        case title, url, author, state, draft, conflicts, additions, deletions, review, ci, stale
        case headSHA = "head_sha", updatedAt = "updated_at", changedAt = "changed_at"
        case inaccessibleReason = "inaccessible_reason"
    }
}

public enum PullRequestState: String, Decodable {
    case open, closed, merged, unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public enum PullRequestReview: String, Decodable {
    case approved, changesRequested = "changes_requested", commented, reviewRequired = "review_required", none, unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public enum PullRequestCI: String, Decodable {
    case success, failure, pending, none, unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public enum PullRequestInaccessibleReason: String, Decodable {
    case notFound = "not_found", forbidden, saml, unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public enum ReviewLook: Equatable {
    case approved, changesRequested, commented, reviewRequired, none
}

public enum CILook: Equatable {
    case success, failure, pending, none
}

public enum PullRequestRowLook: Equatable {
    case normal, stale, inaccessible
}

/// The git state icon: a draft is an open pull request marked as one. Unknown also covers an inaccessible row.
public enum PullRequestGitState: Equatable {
    case open, draft, merged, closed, unknown
}

public enum PullRequestGitLook: Equatable {
    case normal, conflicting
}

/// The worker a master's row is tagged with: its title, and its agent for the logo.
public struct PullRequestWatcherTag: Equatable {
    public let title: String
    public let agent: String

    public init(title: String, agent: String) {
        self.title = title
        self.agent = agent
    }
}

/// How a master's row shows its watchers: nothing, the one worker's logo and title, or the logos of two or more, stacked,
/// with the count of the watchers past the stack.
public enum PullRequestWatcherLayout: Equatable {
    case none
    case titled(PullRequestWatcherTag)
    case stacked(logos: [PullRequestWatcherTag], overflow: Int)
}

/// A row's text and semantic looks; the App target supplies icons and colours.
public struct PullRequestDisplayRow: Equatable {
    public let pullRequest: PullRequestRow
    public let watcherTags: [PullRequestWatcherTag]

    public var numberLabel: String { "#\(pullRequest.number)" }
    public var repoLabel: String {
        let path = "\(pullRequest.owner)/\(pullRequest.repo)"
        return pullRequest.host == "github.com" ? path : "\(pullRequest.host)/\(path)"
    }
    public var title: String {
        let value = pullRequest.status?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? pullRequest.key : value
    }
    /// Plain digits, as the design sets them: "+1250" and "-540".
    public var additionsLabel: String? {
        accessibleStatus.map { "+\($0.additions)" }
    }
    public var deletionsLabel: String? {
        accessibleStatus.map { "-\($0.deletions)" }
    }
    /// The most logos a row stacks; the watchers past them show as "+N".
    public static let stackedWatcherLimit = 4
    public var watcherLayout: PullRequestWatcherLayout {
        switch watcherTags.count {
        case 0: return .none
        case 1: return .titled(watcherTags[0])
        default:
            return .stacked(
                logos: Array(watcherTags.prefix(Self.stackedWatcherLimit)),
                overflow: max(0, watcherTags.count - Self.stackedWatcherLimit)
            )
        }
    }
    /// Every watcher's title, one per line, for the tooltip; nil when no worker watches the row.
    public var watcherTooltip: String? {
        guard !watcherTags.isEmpty else { return nil }
        return watcherTags.map(\.title).joined(separator: "\n")
    }
    /// The PR author's login, as the backend sends it: it omits the viewer's own pull requests. Nil on an inaccessible row.
    public var authorLabel: String? {
        guard let author = accessibleStatus?.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty else {
            return nil
        }
        return author
    }
    public var inaccessibleLabel: String? {
        switch pullRequest.status?.inaccessibleReason {
        case .notFound: return "Not found"
        case .forbidden: return "No access"
        case .saml: return "SSO required"
        case .unknown: return "Unavailable"
        case nil: return nil
        }
    }
    public var gitState: PullRequestGitState {
        guard let status = accessibleStatus else { return .unknown }
        switch status.state {
        case .open: return status.draft ? .draft : .open
        case .merged: return .merged
        case .closed: return .closed
        case .unknown, nil: return .unknown
        }
    }
    public var gitLook: PullRequestGitLook {
        guard let status = accessibleStatus, status.state == .open, status.conflicts == true else { return .normal }
        return .conflicting
    }
    public var gitTooltip: String? {
        gitLook == .conflicting ? "Has merge conflicts" : nil
    }
    /// The pull request's page: GitHub's own link, or the one its ref implies while no status has loaded.
    public var url: URL? {
        if let raw = pullRequest.status?.url, let url = Self.webURL(raw) { return url }
        return Self.webURL("https://\(pullRequest.host)/\(pullRequest.owner)/\(pullRequest.repo)/pull/\(pullRequest.number)")
    }
    public var reviewLook: ReviewLook {
        switch pullRequest.status?.review {
        case .approved: return .approved
        case .changesRequested: return .changesRequested
        case .commented: return .commented
        case .reviewRequired: return .reviewRequired
        case .some(.none), .unknown, nil: return .none
        }
    }
    public var ciLook: CILook {
        switch pullRequest.status?.ci {
        case .success: return .success
        case .failure: return .failure
        case .pending: return .pending
        case .some(.none), .unknown, nil: return .none
        }
    }
    public var rowLook: PullRequestRowLook {
        if pullRequest.status?.inaccessibleReason != nil { return .inaccessible }
        return pullRequest.status?.stale == true ? .stale : .normal
    }

    /// The row's look: the cursor's while the panel has the keys, else the resting look, dimmed while stale and warned when
    /// inaccessible. The cursor hides with the keys (`RowLook.cursor`); the list remembers where it was.
    public func look(isCursor: Bool, areaFocused: Bool) -> RowLook {
        look(base: RowLook.cursor(highlighted: isCursor, areaFocused: areaFocused))
    }

    /// The row's look over `base`, the look its state gives it (a surface with a cursor look of its own, as the Battle Report's pane, passes that).
    public func look(base: RowLook) -> RowLook {
        switch rowLook {
        case .normal: return base
        case .stale: return base.dimmed
        case .inaccessible: return base.dimmed.warned
        }
    }

    /// Watched but not polled yet: the daemon has no status for it, so the row knows only its ref. It draws as a skeleton
    /// until the first poll lands. An inaccessible PR has a status (its reason) and is not loading.
    public var isLoading: Bool { pullRequest.status == nil }

    private var accessibleStatus: PullRequestStatus? {
        guard let status = pullRequest.status, status.inaccessibleReason == nil else { return nil }
        return status
    }

    private static func webURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.host != nil, ["http", "https"].contains(url.scheme?.lowercased()) else {
            return nil
        }
        return url
    }

    public static func make(
        from rows: [PullRequestRow], selectedSessionID: String?, sessions: [TrackerSession]
    ) -> [Self] {
        let selected = sessions.first { $0.id == selectedSessionID }
        let workers = Dictionary(sessions.filter { $0.parentID == selectedSessionID }.map { session in
            let title = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return (session.id, PullRequestWatcherTag(title: title.isEmpty ? session.id : title, agent: session.agent))
        }, uniquingKeysWith: { _, latest in latest })
        return sorted(rows.map { row in
            let tags = selected?.role == "master"
                ? row.watchers.compactMap { workers[$0.sessionID] }
                : []
            return Self(pullRequest: row, watcherTags: tags)
        })
    }

    /// The row tagged with one session as its watcher, replacing whatever tags it had.
    public func labelled(by tag: PullRequestWatcherTag) -> Self {
        Self(pullRequest: pullRequest, watcherTags: [tag])
    }

    /// The Watcher's order: open, then closed, merged and the rest, newest update first, by key at a tie.
    public static func sorted(_ rows: [Self]) -> [Self] {
        rows.sorted { lhs, rhs in
            let left = lhs.pullRequest
            let right = rhs.pullRequest
            let leftGroup = sortGroup(left)
            let rightGroup = sortGroup(right)
            if leftGroup != rightGroup { return leftGroup < rightGroup }
            let leftDate = sortDate(left.status?.updatedAt)
            let rightDate = sortDate(right.status?.updatedAt)
            if leftDate != rightDate { return leftDate > rightDate }
            return left.key < right.key
        }
    }

    private static func sortGroup(_ row: PullRequestRow) -> Int {
        guard let status = row.status else { return 4 }
        guard status.inaccessibleReason == nil else { return 3 }
        switch status.state {
        case .open: return 0
        case .closed: return 1
        case .merged: return 2
        case .unknown, nil: return 3
        }
    }

    private static let fractionalDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plainDateFormatter = ISO8601DateFormatter()

    private static func sortDate(_ raw: String?) -> Date {
        guard let raw else { return .distantPast }
        return fractionalDateFormatter.date(from: raw) ?? plainDateFormatter.date(from: raw) ?? .distantPast
    }
}
