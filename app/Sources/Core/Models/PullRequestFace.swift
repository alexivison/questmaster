import Foundation

/// The icon shapes a pull request row draws: the git state icons and the rings the Watcher uses for a review (the empty amber ring, the check ring,
/// the red X ring) and the neutral speech bubble of a commented review. The App target holds the art (`PullRequestIcon`).
public enum PullRequestGlyph: Equatable, Sendable {
    case gitOpen, gitDraft, gitMerged, gitClosed
    case ringApproved, ringChanges, ringWaiting
    case comment
}

/// The semantic colour of an icon or the `CI` word. The App target maps it to a colour; `rowDim` is the row look's own icon colour, which a stale
/// or inaccessible row draws in place of the semantic ones.
public enum PullRequestTone: Equatable, Sendable {
    case green, red, amber, merged
    /// The outline grey of a draft's icon and a commented review's bubble.
    case outline
    /// The design's dim grey: a pull request with no CI. No state changes it.
    case line
    case rowDim
}

public struct PullRequestMark: Equatable, Sendable {
    public let glyph: PullRequestGlyph
    public let tone: PullRequestTone

    public init(glyph: PullRequestGlyph, tone: PullRequestTone) {
        self.glyph = glyph
        self.tone = tone
    }
}

extension PullRequestGitState {
    /// The design's icon and colour for a state, nil while it is unknown. The tracker's badges draw the same.
    public var mark: PullRequestMark? {
        switch self {
        case .open: PullRequestMark(glyph: .gitOpen, tone: .green)
        case .draft: PullRequestMark(glyph: .gitDraft, tone: .outline)
        case .merged: PullRequestMark(glyph: .gitMerged, tone: .merged)
        case .closed: PullRequestMark(glyph: .gitClosed, tone: .red)
        case .unknown: nil
        }
    }
}

/// What a pull request's marks are, decided once for every surface that draws them: the Watcher's rows, the Battle Report's detail pane (the same
/// `WatcherRow`) and the Battle Report's list lines. The Watcher is the reference; a surface draws these and reinterprets none of them.
extension PullRequestDisplayRow {
    /// The git state icon, nil while the state is unknown (inaccessible, or not polled yet). A conflicting open or draft pull request takes the red X
    /// ring in the git icon's place, as GitHub marks merge conflicts, so it can't be mistaken for the closed icon.
    public var gitMark: PullRequestMark? {
        guard let semantic = gitState.mark else { return nil }
        return current(gitLook == .conflicting ? PullRequestMark(glyph: .ringChanges, tone: .red) : semantic)
    }

    /// The review's icon: a check ring (approved), a red X ring (changes requested), the neutral bubble (a commented review is no verdict), and an
    /// empty amber ring for a review still required or none yet.
    public var reviewMark: PullRequestMark {
        let mark: PullRequestMark
        switch reviewLook {
        case .approved: mark = PullRequestMark(glyph: .ringApproved, tone: .green)
        case .changesRequested: mark = PullRequestMark(glyph: .ringChanges, tone: .red)
        case .commented: mark = PullRequestMark(glyph: .comment, tone: .outline)
        case .reviewRequired, .none: mark = PullRequestMark(glyph: .ringWaiting, tone: .amber)
        }
        return current(mark)
    }

    /// The colour of the `CI` word: green, red or amber for a result or a running check; no CI is the dim grey, which a stale row keeps too.
    public var ciTone: PullRequestTone {
        switch ciLook {
        case .success: current(.green)
        case .failure: current(.red)
        case .pending: current(.amber)
        case .none: .line
        }
    }

    /// Whether `#number title` drops to the look's dimmed text colour: the same rule that dims the marks (a stale or inaccessible row can't be trusted; one not polled yet has nothing to trust).
    /// A current row's title keeps the surface's own resting colour.
    public var dimsTitle: Bool { rowLook != .normal || isLoading }

    /// What a row says in words, for a tooltip or an accessibility label: `open, approved, CI passing`.
    public var stateSummary: String {
        let git: String
        switch gitState {
        case .open: git = gitLook == .conflicting ? "open, has merge conflicts" : "open"
        case .draft: git = gitLook == .conflicting ? "draft, has merge conflicts" : "draft"
        case .merged: git = "merged"
        case .closed: git = "closed"
        case .unknown: git = "unavailable"
        }
        let review: String
        switch reviewLook {
        case .approved: review = "approved"
        case .changesRequested: review = "changes requested"
        case .commented: review = "commented"
        case .reviewRequired: review = "review required"
        case .none: review = "no review yet"
        }
        let ci: String
        switch ciLook {
        case .success: ci = "CI passing"
        case .failure: ci = "CI failing"
        case .pending: ci = "CI running"
        case .none: ci = "no CI"
        }
        return "\(git), \(review), \(ci)"
    }

    /// The semantic tone while the row's data is current; the row look's own once it is stale or inaccessible.
    private func current(_ tone: PullRequestTone) -> PullRequestTone {
        rowLook == .normal ? tone : .rowDim
    }

    private func current(_ mark: PullRequestMark) -> PullRequestMark {
        PullRequestMark(glyph: mark.glyph, tone: current(mark.tone))
    }
}
