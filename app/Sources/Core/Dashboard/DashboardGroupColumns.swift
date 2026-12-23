import Foundation

/// What a Battle Report group draws under its master's row (the v2 designs, 2026-12-23): the workers at the left (rows in an expanded card, items in a
/// collapsed one) and at the right the group's column (`DashboardSideColumn`): its pull requests, then its artifacts as lines. Both forms lay out by this.
///
/// - The column stands whether or not the card has workers, so its left edge is one for every card of the list. A column with nothing to draw is not there, but the
///   workers' rows still stop where it starts (`besideColumn`).
/// - The column lists at most `columnCapacity` artifact lines, newest first. With more artifacts than that the last line is the `+N` (`hiddenArtifacts`) and the lines
///   before it hold the newest (`shownArtifacts`).
/// - A narrow list (`DashboardPageGeometry.groupColumnShown` false) has no right column: its pull requests are chips on the rows and its artifacts are not listed
///   (the pane has them). The workers take the card's width.
public struct DashboardGroupColumns: Equatable, Sendable {
    /// The most lines a card's artifacts take, the `+N` included. The Artifacts panel lists them all.
    public static let columnCapacity = 4

    public let hasWorkers: Bool
    /// Whether the right column lists the group's pull requests, and its artifacts (below them).
    public let rightPullRequests: Bool
    public let rightArtifacts: Bool
    /// How many artifacts the card lists (one less than the capacity when the `+N` takes the last line), and how many the `+N` stands for: the group's total
    /// less the listed ones. Both zero when the card lists none; `hiddenArtifacts` is zero when the artifacts fit.
    public let shownArtifacts: Int
    public let hiddenArtifacts: Int
    /// Whether the list keeps the column's place at the right of the workers: a wide list (`columnShown`) with pull requests or artifacts not hidden from the
    /// cards, whether or not this card has any.
    public let besideColumn: Bool

    /// Whether the rows show the pull request count chips: a narrow list, which lists no pull request lines (the chips stand in for them), unless pull
    /// requests are hidden from the cards (`DashboardCardContent`, decided 2026-12-21: the chips go with the lines).
    public var showsPullRequestChips: Bool { Self.showsPullRequestChips(columnShown: columnShown, shown: shown) }
    private let columnShown: Bool
    private let shown: Set<DashboardCardContent>

    /// The same, for a row that only knows its list's width and the kinds shown.
    public static func showsPullRequestChips(columnShown: Bool, shown: Set<DashboardCardContent>) -> Bool {
        !columnShown && shown.contains(.pullRequests)
    }

    /// `shown` is the kinds of content the card may draw (`DashboardCardContent`): a kind not in it counts as none, so the card lays out as if the group had no
    /// pull requests or no artifacts. With neither shown the card keeps no room for a column either.
    public init(
        workerCount: Int, pullRequestCount allPullRequests: Int, artifactCount allArtifacts: Int, columnShown: Bool,
        shown: Set<DashboardCardContent> = DashboardCardContent.all
    ) {
        let pullRequestCount = shown.contains(.pullRequests) ? allPullRequests : 0
        let artifactCount = shown.contains(.artifacts) ? allArtifacts : 0
        self.columnShown = columnShown
        self.shown = shown
        hasWorkers = workerCount > 0
        rightPullRequests = columnShown && pullRequestCount > 0
        rightArtifacts = columnShown && artifactCount > 0
        besideColumn = columnShown && (shown.contains(.pullRequests) || shown.contains(.artifacts))
        let overflows = rightArtifacts && artifactCount > Self.columnCapacity
        shownArtifacts = !rightArtifacts ? 0 : (overflows ? Self.columnCapacity - 1 : artifactCount)
        hiddenArtifacts = overflows ? artifactCount - shownArtifacts : 0
    }

    /// The lines the card's artifacts take, the `+N` included: what the layout draws, and what decides the card's height.
    public var artifactCells: Int { shownArtifacts + (hiddenArtifacts > 0 ? 1 : 0) }

    /// The `+N` that says how many artifacts a card (as its last line) or the pane's Artifacts section does not list.
    public static func moreLabel(hidden: Int) -> String { "+\(hidden)" }

    public init(group: DashboardGroup, columnShown: Bool, shown: Set<DashboardCardContent> = DashboardCardContent.all) {
        self.init(
            workerCount: group.workers.count, pullRequestCount: group.pullRequestColumn.lines.count, artifactCount: group.artifacts.count,
            columnShown: columnShown, shown: shown
        )
    }

    /// Whether the right column is drawn at all.
    public var hasRight: Bool { rightPullRequests || rightArtifacts }

    /// Whether anything stands under the master's row; the master's row is the whole card when nothing does.
    public var hasLower: Bool { hasWorkers || hasRight }
}

/// An artifact line of a card: the title always, the artifact's project and the day it was added only while the title keeps `titleFloor` beside them. All the
/// lines of a card decide together (`showsMeta` is asked once, with the widest pair), so no line shows less than its neighbour.
public enum DashboardArtifactLine {
    /// The title's least width for the project and the date to show beside it (about 17 characters at 12pt).
    public static let titleFloor = 120.0

    /// Whether a line `lineWidth` wide shows the project and the date, `metaWidth` wide with the gap between them, after the line's padding, icon and
    /// the gaps around the pair.
    public static func showsMeta(lineWidth: Double, metaWidth: Double) -> Bool {
        lineWidth - DashboardPageGeometry.groupLineFixed - DashboardPageGeometry.groupLineItemGap - metaWidth >= titleFloor
    }
}
