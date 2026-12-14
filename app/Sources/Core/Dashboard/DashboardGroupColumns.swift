import Foundation

/// What a Battle Report group draws under its master's row (the design `List Item`, 2026-12-14): a left column and a right one.
///
/// - Workers hold the left column; their pull requests and artifacts share the right one, the pull requests first.
/// - With no workers the artifacts take the left column (where the workers would stand) and the pull requests the right one.
/// - A column with nothing to draw is not there: what is left takes the card's whole width, so a group with no pull requests and no artifacts keeps
///   its workers full width.
/// - A narrow list (`DashboardPageGeometry.groupColumnShown` false) has no right column: its pull requests are chips in the rows' headers and its
///   artifacts are not listed (the pane has them). The workers stay. With no workers the artifacts do not show either.
public struct DashboardGroupColumns: Equatable, Sendable {
    /// What the left column holds.
    public enum Left: Equatable, Sendable {
        case nothing, workers, artifacts
    }

    public let left: Left
    /// Whether the right column lists the group's pull requests, and its artifacts (below them).
    public let rightPullRequests: Bool
    public let rightArtifacts: Bool

    public init(workerCount: Int, pullRequestCount: Int, artifactCount: Int, columnShown: Bool) {
        if workerCount > 0 {
            left = .workers
        } else if columnShown, artifactCount > 0 {
            left = .artifacts
        } else {
            left = .nothing
        }
        rightPullRequests = columnShown && pullRequestCount > 0
        rightArtifacts = columnShown && workerCount > 0 && artifactCount > 0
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
