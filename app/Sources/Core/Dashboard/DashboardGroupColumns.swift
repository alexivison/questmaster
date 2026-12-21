import Foundation

/// What a Battle Report group draws under its master's row (the design `List Item`, 2026-12-14): a left column and a right one.
///
/// - Workers hold the left column; their pull requests and artifacts share the right one, the pull requests first.
/// - With no workers the artifacts take the left column (where the workers would stand) and the pull requests the right one. With no workers and no
///   artifacts the pull requests take the left column alone, in two equal columns across the card's width, filled row by row (decided 2026-12-15, the
///   user's reference frame); no right column stands then.
/// - A column with nothing to draw is not there: what is left takes the card's whole width. The workers are the exception in a wide list: a group with
///   workers and nothing for the column keeps its room empty (`reservesColumnRoom`), so its worker rows end at the health bar's end as beside a column.
/// - A card holds at most `capacity` cells of artifacts, newest first: with no workers a grid of two rows filled row by row, four cells wide when no
///   pull request column stands beside it (8 cells) and two wide when one does (4 cells; decided 2026-12-15), or four lines in the right column's single
///   column beside workers (`columnCapacity`). With more artifacts than that the last cell (or line) is the `+N` (`hiddenArtifacts`) and the cells
///   before it hold the newest (`shownArtifacts`), so 9 artifacts in the wide grid are 7 and a `+2`, 5 in the narrow one are 3 and a `+2`.
/// - A narrow list (`DashboardPageGeometry.groupColumnShown` false) has no right column: its pull requests are chips in the rows' headers and its
///   artifacts are not listed (the pane has them). The workers stay. With no workers the artifacts do not show either.
/// - **A collapsed card** (`DashboardCardForm.collapsed`, decided 2026-12-21) puts the right column beside the master's message whatever the workers are (`rightBesideMaster`): the
///   pull requests, then the artifacts as lines (`columnCapacity`, the `+N` the last), never the grid. Under the master stand the workers alone, as compact items across
///   the card's whole width (`DashboardCollapsedItems`), so no room is kept for the column (`reservesColumnRoom`, `hasColumnRoom` false) and a card with no workers is its master's row.
///   A wide list keeps the column's room beside the master's message even when the group has nothing for it (`masterReservesColumnRoom`), so the message wraps at one width on every card.
public struct DashboardGroupColumns: Equatable, Sendable {
    /// What the left column holds.
    public enum Left: Equatable, Sendable {
        case nothing, workers, artifacts, pullRequests
    }

    /// How the artifacts stand: a grid in the left column, or lines in the right one.
    public enum ArtifactLayout: Equatable, Sendable {
        case grid, column
    }

    /// The most cells a card's artifacts take, the `+N` included: two rows of the grid's columns with no workers, four lines beside them. A group with more
    /// artifacts gives the last cell to a `+N`; the Artifacts panel lists them all.
    public static let columnCapacity = 4

    public let left: Left
    /// Whether the right column lists the group's pull requests, and its artifacts (below them).
    public let rightPullRequests: Bool
    public let rightArtifacts: Bool
    /// How many artifacts the card lists (one less than the capacity when the `+N` takes the last cell), and how many the `+N` stands for: the group's total
    /// less the listed ones. Both zero when the card lists none; `hiddenArtifacts` is zero when the artifacts fit.
    public let shownArtifacts: Int
    public let hiddenArtifacts: Int
    /// The columns the artifacts' grid draws: as many as it has cells, up to four across the card's width or two when the pull request column stands beside
    /// it (`DashboardArtifactGrid.columns`; decided 2026-12-16, so one artifact spans the area). 0 when there is no grid.
    public let artifactGridColumns: Int
    /// Whether the card keeps the right column's room empty beside its workers: a wide list (`columnShown`) and a group with workers but nothing for the column
    /// (decided 2026-12-16: its worker rows stop where they stop beside a column, at the health bar's end, instead of running across the card).
    public let reservesColumnRoom: Bool

    /// Whether the rows' headers show the pull request count chips: a narrow list that lists no pull request lines (the chips stand in for them), unless pull
    /// requests are hidden from the cards (`DashboardCardContent`, decided 2026-12-21: the chips go with the lines).
    public var showsPullRequestChips: Bool { Self.showsPullRequestChips(columnShown: columnShown, shown: shown) }
    private let columnShown: Bool
    private let shown: Set<DashboardCardContent>
    /// The card's form: collapsed puts the right column beside the master's message and the workers under it as items.
    public let form: DashboardCardForm

    /// The same, for a row that only knows its list's width and the kinds shown.
    public static func showsPullRequestChips(columnShown: Bool, shown: Set<DashboardCardContent>) -> Bool {
        !columnShown && shown.contains(.pullRequests)
    }

    /// `shown` is the kinds of content the card may draw (`DashboardCardContent`): a kind not in it counts as none, so the card lays out as if the group had no
    /// pull requests or no artifacts. With neither pull requests nor artifacts shown the card keeps no room for a column either: it is the master's row and its workers' rows, whose text
    /// takes the card's width.
    public init(
        workerCount: Int, pullRequestCount allPullRequests: Int, artifactCount allArtifacts: Int, columnShown: Bool,
        shown: Set<DashboardCardContent> = DashboardCardContent.all, form: DashboardCardForm = .expanded
    ) {
        let pullRequestCount = shown.contains(.pullRequests) ? allPullRequests : 0
        let artifactCount = shown.contains(.artifacts) ? allArtifacts : 0
        self.columnShown = columnShown
        self.shown = shown
        self.form = form
        if workerCount > 0 {
            left = .workers
        } else if form.isCollapsed {
            left = .nothing
        } else if columnShown, artifactCount > 0 {
            left = .artifacts
        } else if columnShown, pullRequestCount > 0 {
            left = .pullRequests
        } else {
            left = .nothing
        }
        rightPullRequests = columnShown && pullRequestCount > 0 && left != .pullRequests
        rightArtifacts = columnShown && (workerCount > 0 || form.isCollapsed) && artifactCount > 0
        reservesColumnRoom = !form.isCollapsed && columnShown && (shown.contains(.pullRequests) || shown.contains(.artifacts)) && workerCount > 0
            && !(rightPullRequests || rightArtifacts)
        // The capacity counts the cells of the widest layout; the columns drawn are as many as the cells, up to that width.
        let maxColumns = rightPullRequests ? DashboardArtifactGrid.besidePullRequestsColumns : DashboardArtifactGrid.fullWidthColumns
        let capacity = left == .artifacts ? maxColumns * DashboardArtifactGrid.artifactRows : (rightArtifacts ? Self.columnCapacity : 0)
        let overflows = capacity > 0 && artifactCount > capacity
        shownArtifacts = capacity == 0 ? 0 : (overflows ? capacity - 1 : artifactCount)
        hiddenArtifacts = overflows ? artifactCount - shownArtifacts : 0
        artifactGridColumns = left == .artifacts
            ? DashboardArtifactGrid.columns(count: shownArtifacts + (overflows ? 1 : 0), maxColumns: maxColumns) : 0
    }

    /// The cells the card's artifacts take, the `+N` included: what the layout draws, and what decides the card's height.
    public var artifactCells: Int { shownArtifacts + (hiddenArtifacts > 0 ? 1 : 0) }

    /// The `+N` that says how many artifacts a card (as its last cell or line) or the pane's Artifacts section does not list.
    public static func moreLabel(hidden: Int) -> String { "+\(hidden)" }

    /// Where the artifacts stand, nil when the card lists none.
    public var artifactLayout: ArtifactLayout? {
        left == .artifacts ? .grid : (rightArtifacts ? .column : nil)
    }

    public init(group: DashboardGroup, columnShown: Bool, shown: Set<DashboardCardContent> = DashboardCardContent.all, form: DashboardCardForm = .expanded) {
        self.init(
            workerCount: group.workers.count, pullRequestCount: group.pullRequestColumn.lines.count, artifactCount: group.artifacts.count,
            columnShown: columnShown, shown: shown, form: form
        )
    }

    /// Whether the right column is drawn at all.
    public var hasRight: Bool { rightPullRequests || rightArtifacts }

    /// Whether the workers' rows stand beside the column's room, drawn or reserved: their frames end the column's room before the card's edge. A narrow list
    /// has none (the workers take the card's width, and the chips take the header's).
    public var hasColumnRoom: Bool { !form.isCollapsed && (hasRight || reservesColumnRoom) }

    /// Whether the right column stands in the master's row, beside its message (a collapsed card), rather than under it beside the workers.
    public var rightBesideMaster: Bool { form.isCollapsed && hasRight }

    /// Whether a collapsed card's master keeps the column's room empty beside its message when the group has nothing for the column, in a wide list (decided 2026-12-21: the design's
    /// `List.png` wraps the message at one width on every card, the card with no pull requests included, as the expanded card keeps its workers' rows ending at the
    /// health bar's end). Not while both kinds are hidden from the cards: nothing would ever stand there, and the message takes the width.
    public var masterReservesColumnRoom: Bool {
        form.isCollapsed && columnShown && (shown.contains(.pullRequests) || shown.contains(.artifacts)) && !hasRight
    }

    /// Whether the master's row has the column's room beside its message, drawn or kept empty (a collapsed card).
    public var hasMasterColumnRoom: Bool { rightBesideMaster || masterReservesColumnRoom }

    /// Whether anything stands under the master's row; the master's row is the whole card when nothing does. In a collapsed card only the workers do.
    public var hasLower: Bool { form.isCollapsed ? left == .workers : left != .nothing || hasRight }
}

/// The artifacts of a card that has no workers: a grid of two rows filled row by row, in the left column, at most four cells wide with the card's width to itself
/// and two wide beside the pull request column (and the pull requests of a card that has no artifacts either: at most two columns, `pullRequestColumns`).
/// **A grid uses only as many columns as it has cells** (`columns(count:maxColumns:)`, decided 2026-12-16, the user: one artifact's title was cut though the
/// card had room), and its cells share the area's whole width equally. What an artifact cell shows follows its width: the icon and the title (cut at its tail)
/// always, the artifact's project and the day it was added only while the title keeps `titleFloor` beside them. All the cells of a card decide together
/// (`showsMeta` is asked once, with the widest pair), so no cell of a grid shows less than its neighbour.
public enum DashboardArtifactGrid {
    public static let fullWidthColumns = 4
    public static let besidePullRequestsColumns = 2
    public static let artifactRows = 2
    public static let pullRequestColumns = 2
    /// Between two cells of a row.
    public static let columnGap = 10.0
    /// The title's least width for the project and the date to show beside it (about 17 characters at 12pt).
    public static let titleFloor = 120.0

    /// The columns a grid of `count` cells draws: one per cell, up to `maxColumns` (never under 1, so a row's stride is never zero).
    public static func columns(count: Int, maxColumns: Int) -> Int {
        max(1, min(count, maxColumns))
    }

    /// The cells of `count` items as rows of indexes, filled row by row: with two columns 0 1 / 2 3, with four 0 1 2 3 / 4 5 6 7.
    public static func rows(count: Int, columns: Int) -> [[Int]] {
        let width = max(1, columns)
        return stride(from: 0, to: max(0, count), by: width).map { start in Array(start..<min(start + width, count)) }
    }

    /// A cell's width in an area `areaWidth` wide with `columns` cells to a row.
    public static func cellWidth(areaWidth: Double, columns: Int) -> Double {
        (areaWidth - columnGap * Double(columns - 1)) / Double(columns)
    }

    /// Whether a cell `cellWidth` wide shows the project and the date, `metaWidth` wide with the gap between them, after the line's padding, icon and
    /// the gaps around the pair.
    public static func showsMeta(cellWidth: Double, metaWidth: Double) -> Bool {
        cellWidth - DashboardPageGeometry.groupLineFixed - DashboardPageGeometry.groupLineItemGap - metaWidth >= titleFloor
    }
}
