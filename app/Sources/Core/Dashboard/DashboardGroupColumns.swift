import Foundation

/// What a Battle Report group draws under its master's row (the design `List Item`, 2026-12-14): a left column and a right one.
///
/// - Workers hold the left column; their pull requests and artifacts share the right one, the pull requests first.
/// - With no workers the artifacts take the left column (where the workers would stand) and the pull requests the right one. With no workers and no
///   artifacts the pull requests take the left column alone, in two equal columns across the card's width, filled row by row (decided 2026-12-15, the
///   user's reference frame); no right column stands then.
/// - A column with nothing to draw is not there: what is left takes the card's whole width, so a group with no pull requests and no artifacts keeps
///   its workers full width.
/// - A card lists at most `artifactCap` artifacts, newest first, and says how many more there are as a `+N` (`hiddenArtifacts`). With no workers they
///   stand in a grid, two cells to a row filled row by row; beside workers they stand in the right column's single column.
/// - A narrow list (`DashboardPageGeometry.groupColumnShown` false) has no right column: its pull requests are chips in the rows' headers and its
///   artifacts are not listed (the pane has them). The workers stay. With no workers the artifacts do not show either.
public struct DashboardGroupColumns: Equatable, Sendable {
    /// What the left column holds.
    public enum Left: Equatable, Sendable {
        case nothing, workers, artifacts, pullRequests
    }

    /// How the artifacts stand: a grid in the left column, or lines in the right one.
    public enum ArtifactLayout: Equatable, Sendable {
        case grid, column
    }

    /// The most artifacts a card lists; a group with more says how many with a `+N`, and the Artifacts panel lists them all.
    public static let artifactCap = 4

    public let left: Left
    /// Whether the right column lists the group's pull requests, and its artifacts (below them).
    public let rightPullRequests: Bool
    public let rightArtifacts: Bool
    /// How many artifacts the card lists (`artifactCap` at most), and how many more the group has: the `+N`'s number. Both zero when the card lists none.
    public let shownArtifacts: Int
    public let hiddenArtifacts: Int

    public init(workerCount: Int, pullRequestCount: Int, artifactCount: Int, columnShown: Bool) {
        if workerCount > 0 {
            left = .workers
        } else if columnShown, artifactCount > 0 {
            left = .artifacts
        } else if columnShown, pullRequestCount > 0 {
            left = .pullRequests
        } else {
            left = .nothing
        }
        rightPullRequests = columnShown && pullRequestCount > 0 && left != .pullRequests
        rightArtifacts = columnShown && workerCount > 0 && artifactCount > 0
        let listsArtifacts = left == .artifacts || rightArtifacts
        shownArtifacts = listsArtifacts ? min(artifactCount, Self.artifactCap) : 0
        hiddenArtifacts = listsArtifacts ? max(0, artifactCount - Self.artifactCap) : 0
    }

    /// The `+N` that says how many artifacts a card (or the pane's Artifacts section) does not list.
    public static func moreLabel(hidden: Int) -> String { "+\(hidden)" }

    /// Where the artifacts stand, nil when the card lists none.
    public var artifactLayout: ArtifactLayout? {
        left == .artifacts ? .grid : (rightArtifacts ? .column : nil)
    }

    public init(group: DashboardGroup, columnShown: Bool) {
        self.init(
            workerCount: group.workers.count, pullRequestCount: group.pullRequestColumn.lines.count, artifactCount: group.artifacts.count,
            columnShown: columnShown
        )
    }

    /// Whether the right column is drawn at all.
    public var hasRight: Bool { rightPullRequests || rightArtifacts }

    /// Whether anything stands under the master's row; the master's row is the whole card when nothing does.
    public var hasLower: Bool { left != .nothing || hasRight }
}

/// The artifacts of a card that has no workers (and likewise its pull requests when it has no artifacts either): a grid of two columns, filled row by row, in the left column. What a cell shows follows its width: the
/// icon and the title (cut at its tail) always, the artifact's project and the day it was added only while the title keeps `titleFloor` beside them.
/// All the cells of a card decide together (`showsMeta` is asked once, with the widest pair), so no cell of a grid shows less than its neighbour.
public enum DashboardArtifactGrid {
    public static let columns = 2
    /// Between a row's two cells.
    public static let columnGap = 10.0
    /// The title's least width for the project and the date to show beside it (about 17 characters at 12pt).
    public static let titleFloor = 120.0

    /// The cells of `count` artifacts as rows of indexes, filled row by row: 0 1 / 2 3.
    public static func rows(count: Int) -> [[Int]] {
        stride(from: 0, to: max(0, count), by: columns).map { start in Array(start..<min(start + columns, count)) }
    }

    /// A cell's width in an area `areaWidth` wide.
    public static func cellWidth(areaWidth: Double) -> Double {
        (areaWidth - columnGap * Double(columns - 1)) / Double(columns)
    }

    /// Whether a cell `cellWidth` wide shows the project and the date, `metaWidth` wide with the gap between them, after the line's padding, icon and
    /// the gaps around the pair.
    public static func showsMeta(cellWidth: Double, metaWidth: Double) -> Bool {
        cellWidth - DashboardPageGeometry.groupLineFixed - DashboardPageGeometry.groupLineItemGap - metaWidth >= titleFloor
    }
}
