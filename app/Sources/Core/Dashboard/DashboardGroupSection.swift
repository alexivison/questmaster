import Foundation

/// What a Battle Report group draws under its master's row (decided 2026-12-28): a section of the group's pull requests and artifacts across the card, then the
/// workers at the card's width. Both forms of a card lay out by this.
///
/// - The section has two equal columns at every list width that shows it (`DashboardPageGeometry.groupSectionShown`), however few lines there are.
/// - With both kinds, the pull requests stand in the left column and the artifacts in the right. One kind alone fills both, row by row: the first item left,
///   the second right, the third left on the next row.
/// - Every pull request has its line. The artifacts take `sharedArtifactCells` beside pull requests and `loneArtifactCells` alone, newest first; with more
///   artifacts than that the last cell is the `+N`, which is therefore always the right column's last.
/// - With nothing to list there is no section.
/// - A narrow list has none: its pull requests are chips on the rows and its artifacts are not listed (the pane has them).
public struct DashboardGroupSection: Equatable, Sendable {
    /// The most cells the artifacts take beside pull requests and alone, the `+N` included. The Artifacts panel lists them all.
    public static let sharedArtifactCells = 4
    public static let loneArtifactCells = 8

    /// One cell of a column: the group's pull request or artifact at that index, or the `+N`.
    public enum Line: Equatable, Sendable {
        case pullRequest(Int)
        case artifact(Int)
        case moreArtifacts
    }

    public let hasWorkers: Bool
    /// The columns' cells, top to bottom. Every line is one height, so the two columns' rows line up.
    public let left: [Line]
    public let right: [Line]
    /// How many artifacts the section lists (one less than the cells when the `+N` takes the last), and how many the `+N` stands for: the group's total less
    /// the listed ones. Both zero when it lists none; `hiddenArtifacts` is zero when the artifacts fit.
    public let shownArtifacts: Int
    public let hiddenArtifacts: Int

    /// Whether the rows show the pull request count chips: a narrow list, which lists no pull request lines (the chips stand in for them), unless pull
    /// requests are hidden from the cards (`DashboardCardContent`, decided 2026-12-21: the chips go with the lines).
    public var showsPullRequestChips: Bool { Self.showsPullRequestChips(sectionShown: sectionShown, shown: shown) }
    private let sectionShown: Bool
    private let shown: Set<DashboardCardContent>

    /// The same, for a row that only knows its list's width and the kinds shown.
    public static func showsPullRequestChips(sectionShown: Bool, shown: Set<DashboardCardContent>) -> Bool {
        !sectionShown && shown.contains(.pullRequests)
    }

    /// `shown` is the kinds of content the card may draw (`DashboardCardContent`): a kind not in it counts as none, so the other kind fills both columns.
    public init(
        workerCount: Int, pullRequestCount allPullRequests: Int, artifactCount allArtifacts: Int, sectionShown: Bool,
        shown: Set<DashboardCardContent> = DashboardCardContent.all
    ) {
        let pullRequestCount = sectionShown && shown.contains(.pullRequests) ? allPullRequests : 0
        let artifactCount = sectionShown && shown.contains(.artifacts) ? allArtifacts : 0
        self.sectionShown = sectionShown
        self.shown = shown
        hasWorkers = workerCount > 0

        let cells = pullRequestCount > 0 ? Self.sharedArtifactCells : Self.loneArtifactCells
        let overflows = artifactCount > cells
        shownArtifacts = overflows ? cells - 1 : artifactCount
        hiddenArtifacts = artifactCount - shownArtifacts

        let pullRequests = (0..<pullRequestCount).map(Line.pullRequest)
        let artifacts = (0..<shownArtifacts).map(Line.artifact) + (overflows ? [Line.moreArtifacts] : [])
        if !pullRequests.isEmpty, !artifacts.isEmpty {
            left = pullRequests
            right = artifacts
        } else {
            let lines = pullRequests + artifacts
            left = stride(from: 0, to: lines.count, by: 2).map { lines[$0] }
            right = stride(from: 1, to: lines.count, by: 2).map { lines[$0] }
        }
    }

    public init(group: DashboardGroup, sectionShown: Bool, shown: Set<DashboardCardContent> = DashboardCardContent.all) {
        self.init(
            workerCount: group.workers.count, pullRequestCount: group.pullRequestColumn.lines.count, artifactCount: group.artifacts.count,
            sectionShown: sectionShown, shown: shown
        )
    }

    /// The rows the section takes: what decides its height.
    public var rows: Int { max(left.count, right.count) }

    /// Whether the section is drawn at all.
    public var hasLines: Bool { rows > 0 }

    /// Whether anything stands under the master's row; the master's row is the whole card when nothing does.
    public var hasLower: Bool { hasWorkers || hasLines }

    /// The `+N` that says how many artifacts a card (as its last cell) or the pane's Artifacts section does not list.
    public static func moreLabel(hidden: Int) -> String { "+\(hidden)" }

    /// An artifact line's padding at its left. In the left column its title starts where the master's title and the pull request numbers do,
    /// the icon before it; in the right column the line keeps a line's padding.
    public static func artifactLeadingPadding(inLeftColumn: Bool) -> Double {
        inLeftColumn
            ? DashboardPageGeometry.workerIndent - DashboardPageGeometry.groupLineIcon - DashboardPageGeometry.groupLineItemGap
            : DashboardPageGeometry.groupLinePadding
    }

    /// The width the section's tightest artifact line has, as a line with the plain padding: all of them decide together whether to show their meta
    /// (`DashboardArtifactLine.showsMeta`), and a line in the left column gives up its deeper padding.
    public func artifactLineWidth(listWidth: Double) -> Double {
        let inLeft = left.contains { if case .artifact = $0 { true } else { false } }
        return DashboardPageGeometry.groupSectionColumnWidth(listWidth: listWidth)
            - (Self.artifactLeadingPadding(inLeftColumn: inLeft) - DashboardPageGeometry.groupLinePadding)
    }
}

/// An artifact line of a card: the title always, the day the artifact was added (and its project, when that is not the card's,
/// `DashboardGroup.namesProject`) only while the title keeps `titleFloor` beside them. All the lines of a card decide together (`showsMeta` is asked once,
/// with the widest of them), so no line shows less than its neighbour.
public enum DashboardArtifactLine {
    /// The title's least width for the project and the date to show beside it (about 17 characters at 12pt).
    public static let titleFloor = 120.0

    /// Whether a line `lineWidth` wide shows the project and the date, `metaWidth` wide with the gap between them, after the line's padding, icon and
    /// the gaps around the pair.
    public static func showsMeta(lineWidth: Double, metaWidth: Double) -> Bool {
        lineWidth - DashboardPageGeometry.groupLineFixed - DashboardPageGeometry.groupLineItemGap - metaWidth >= titleFloor
    }
}

extension DashboardGroup {
    /// Whether a card's artifact line names the artifact's project: only one that differs from the card's own (the master's). An artifact of a project
    /// that is not listed takes the card's own name, so it names none either.
    public func namesProject(of artifact: DashboardPaneArtifact) -> Bool {
        artifact.artifact.projectID != master.session.repoIdentity && artifact.projectName != projectName
    }
}

/// A cell of a group's section with what it draws, so a line keeps its identity when it changes place.
public enum DashboardSectionItem: Equatable, Identifiable {
    case pullRequest(DashboardPullRequestLine)
    case artifact(DashboardPaneArtifact)
    case moreArtifacts(Int)

    public var id: String {
        switch self {
        case .pullRequest(let line): "pr:\(line.id)"
        case .artifact(let artifact): "artifact:\(artifact.id)"
        case .moreArtifacts: "more"
        }
    }
}

extension DashboardGroupSection {
    /// The items of one of the section's columns, from the group it was laid out for.
    public func items(_ lines: [Line], of group: DashboardGroup) -> [DashboardSectionItem] {
        lines.map { line in
            switch line {
            case .pullRequest(let index): .pullRequest(group.pullRequestColumn.lines[index])
            case .artifact(let index): .artifact(group.artifacts[index])
            case .moreArtifacts: .moreArtifacts(hiddenArtifacts)
            }
        }
    }
}
