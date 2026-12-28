import Foundation
import QuestmasterCore
import Testing

/// A card's section of pull requests and artifacts (decided 2026-12-28): two equal columns across the card, between the master's row and the workers.
/// What stands in which cell, the artifacts' cap and `+N`, the narrow list that drops it, the line that names a project, and the height it takes.
struct DashboardGroupSectionTests {
    private typealias Line = DashboardGroupSection.Line

    private static func section(
        pulls: Int = 0, artifacts: Int = 0, workers: Int = 0, shown: Bool = true, content: Set<DashboardCardContent> = DashboardCardContent.all
    ) -> DashboardGroupSection {
        DashboardGroupSection(workerCount: workers, pullRequestCount: pulls, artifactCount: artifacts, sectionShown: shown, shown: content)
    }

    @Test static func withBothKindsThePullRequestsStandLeftAndTheArtifactsRight() {
        for workers in [0, 2] {
            let both = section(pulls: 3, artifacts: 2, workers: workers)
            expect(both.left == [.pullRequest(0), .pullRequest(1), .pullRequest(2)], "\(workers) workers: every pull request in the left column, got \(both.left)")
            expect(both.right == [.artifact(0), .artifact(1)] && both.rows == 3, "the artifacts in the right, got \(both.right)")
        }
        let many = section(pulls: 10, artifacts: 1)
        expect(many.left == (0..<10).map(Line.pullRequest) && many.right == [.artifact(0)], "pull requests never spill into the artifacts' column, and have no cap")
    }

    @Test static func oneKindAloneFillsBothColumnsRowByRow() {
        for kind in [Line.pullRequest, Line.artifact] {
            func alone(_ count: Int) -> DashboardGroupSection {
                kind(0) == .pullRequest(0) ? section(pulls: count) : section(artifacts: count)
            }
            let one = alone(1)
            expect(one.left == [kind(0)] && one.right.isEmpty && one.rows == 1, "a single item takes the left column only, got \(one.left) \(one.right)")
            let two = alone(2)
            expect(two.left == [kind(0)] && two.right == [kind(1)] && two.rows == 1, "two share a row, got \(two.left) \(two.right)")
            let three = alone(3)
            expect(three.left == [kind(0), kind(2)] && three.right == [kind(1)] && three.rows == 2, "the third is left on the next row, got \(three.left) \(three.right)")
        }
        let ten = section(pulls: 10)
        expect(ten.left == [0, 2, 4, 6, 8].map(Line.pullRequest) && ten.right == [1, 3, 5, 7, 9].map(Line.pullRequest) && ten.rows == 5, "ten pull requests take five rows, got \(ten.left) \(ten.right)")
        let tenArtifacts = section(artifacts: 10)
        expect(tenArtifacts.left == [0, 2, 4, 6].map(Line.artifact), "ten artifacts: the newest eight cells, the left column, got \(tenArtifacts.left)")
        expect(tenArtifacts.right == [.artifact(1), .artifact(3), .artifact(5), .moreArtifacts] && tenArtifacts.rows == 4, "and the right, the +N the last cell, got \(tenArtifacts.right)")
        expect(tenArtifacts.shownArtifacts == 7 && tenArtifacts.hiddenArtifacts == 3, "seven listed and a +3")
    }

    @Test static func theArtifactsTakeFourCellsBesidePullRequestsAndEightAlone() {
        expect(DashboardGroupSection.sharedArtifactCells == 4 && DashboardGroupSection.loneArtifactCells == 8, "four shared, eight alone")
        let four = section(pulls: 1, artifacts: 4)
        expect(four.right == (0..<4).map(Line.artifact) && four.hiddenArtifacts == 0, "four beside pull requests: no +N, got \(four.right)")
        let five = section(pulls: 1, artifacts: 5)
        expect(five.right == [.artifact(0), .artifact(1), .artifact(2), .moreArtifacts], "five: three and the +N on the fourth line, got \(five.right)")
        expect(five.shownArtifacts == 3 && five.hiddenArtifacts == 2, "a +2")
        let eight = section(artifacts: 8)
        expect(eight.shownArtifacts == 8 && eight.hiddenArtifacts == 0 && eight.rows == 4 && !eight.right.contains(.moreArtifacts), "eight alone: all eight, no +N")
        let nine = section(artifacts: 9)
        expect(nine.shownArtifacts == 7 && nine.hiddenArtifacts == 2 && nine.right.last == .moreArtifacts && nine.rows == 4, "nine: seven and a +2 on the eighth cell")
        expect(DashboardGroupSection.moreLabel(hidden: 3) == "+3", "the mark reads +N")
    }

    @Test static func aHiddenKindCountsAsNoneSoTheOtherFillsBothColumns() {
        let noPulls = section(pulls: 5, artifacts: 9, content: [.artifacts])
        expect(noPulls.left == section(artifacts: 9).left && noPulls.right == section(artifacts: 9).right, "pull requests hidden: the artifacts fill both columns, with their eight cells")
        let noArtifacts = section(pulls: 3, artifacts: 9, content: [.pullRequests])
        expect(noArtifacts.left == [.pullRequest(0), .pullRequest(2)] && noArtifacts.right == [.pullRequest(1)] && noArtifacts.hiddenArtifacts == 0, "artifacts hidden: the pull requests fill both, with no +N")
        let neither = section(pulls: 3, artifacts: 9, workers: 1, content: [])
        expect(!neither.hasLines && neither.rows == 0 && neither.hasLower, "both hidden: no section, the workers stay")
    }

    @Test static func withNothingToListThereIsNoSection() {
        expect(!section().hasLines && !section().hasLower, "no workers, nothing to list: the master's row is the whole card")
        expect(!section(workers: 2).hasLines && section(workers: 2).hasLower, "workers stand alone under the master")
        expect(section(pulls: 1).hasLower && section(artifacts: 1).hasLower, "a section stands with no workers")
    }

    @Test static func theSectionShowsWhileEachColumnKeeps300() {
        typealias G = DashboardPageGeometry
        expect(G.groupSectionColumnMinWidth == 300 && G.groupSectionMinListWidth == 630, "two columns of 300, the gap and the card's padding: 630")
        expect(G.groupSectionShown(listWidth: 630) && !G.groupSectionShown(listWidth: 629), "the section drops one point below it")
        expect(G.groupSectionColumnWidth(listWidth: 630) == 300, "each column is 300 there")
        expect(G.groupSectionColumnWidth(listWidth: 1002) == 486 && G.groupSectionColumnWidth(listWidth: 805) == 387, "and half the room less the gap on a wider card, whole points")
        let narrow = section(pulls: 5, artifacts: 5, workers: 2, shown: false)
        expect(!narrow.hasLines && narrow.shownArtifacts == 0 && narrow.hiddenArtifacts == 0, "a narrow list has no section and lists no artifacts")
        expect(narrow.hasLower && narrow.showsPullRequestChips, "the workers stand, and chips stand in for the pull requests")
    }

    /// Measured from the card's left edge: the master's title and the pull request numbers start at 70.
    @Test static func theLeftColumnsArtifactsStartAtTheMastersTitle() {
        let title = 70.0, columnLeft = 10.0
        let left = DashboardGroupSection.artifactLeadingPadding(inLeftColumn: true)
        expect(columnLeft + left + DashboardPageGeometry.groupLineIcon + DashboardPageGeometry.groupLineItemGap == title, "the title starts at 70, the icon 10 before it, got padding \(left)")
        expect(DashboardGroupSection.artifactLeadingPadding(inLeftColumn: false) == DashboardPageGeometry.groupLinePadding, "the right column's lines keep the plain padding")
        let alone = section(artifacts: 2), shared = section(pulls: 1, artifacts: 2)
        expect(alone.artifactLineWidth(listWidth: 630) == 270, "a left line's deeper padding leaves the meta 30 less room, got \(alone.artifactLineWidth(listWidth: 630))")
        expect(shared.artifactLineWidth(listWidth: 630) == 300, "artifacts in the right column have the whole line")
    }

    @Test static func anArtifactLineNamesOnlyAProjectThatDiffersFromTheCards() throws {
        func artifact(_ name: String, project: String) -> ArtifactReference {
            ArtifactReference(kind: "markdown", path: "/tmp/\(name).md", label: name, sessionID: "m1", projectID: project, addedAt: "2026-12-10T09:00:00Z")
        }
        var master = TrackerSession(
            id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working",
            artifacts: [artifact("own", project: "p1"), artifact("other", project: "p2"), artifact("unknown", project: "gone")]
        )
        master.repoIdentity = "p1"
        let group = try DashboardModel.build(
            repos: [TrackerRepo(id: "p1", name: "A", sessions: [master])], pullRequests: [], workerLines: [:], projectNames: ["p1": "Renamed", "p2": "Dotfiles"]
        ).groups.at(0)
        let named = Dictionary(group.artifacts.map { ($0.artifact.label, group.namesProject(of: $0)) }, uniquingKeysWith: { first, _ in first })
        expect(named == ["own": false, "other": true, "unknown": false], "only another project is named, got \(named)")
    }

    @Test static func aColumnsItemsCarryTheirOwnIdentity() throws {
        let artifacts = (0..<9).map { ArtifactReference(kind: "markdown", path: "/tmp/a\($0).md", label: "a\($0)", sessionID: "m1", addedAt: "2026-12-0\($0 + 1)T09:00:00Z") }
        let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working", artifacts: artifacts)
        let group = try DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master])], pullRequests: [], workerLines: [:]).groups.at(0)
        let layout = DashboardGroupSection(group: group, sectionShown: true)
        let right = layout.items(layout.right, of: group)
        expect(try right.at(0) == .artifact(group.artifacts.at(1)), try "the right column's first cell is the second newest artifact")
        expect(right.last == .moreArtifacts(2), "and its last the +2")
        expect(Set((layout.items(layout.left, of: group) + right).map(\.id)).count == 8, "every cell has its own id")
    }

    /// The signature counts the section's rows, so an item that adds no row animates no height.
    @Test static func theHeightSignatureCountsTheSectionsRows() throws {
        func signature(pulls: Int, artifacts count: Int) throws -> [DashboardHeightKey] {
            let artifacts = (0..<count).map { ArtifactReference(kind: "markdown", path: "/tmp/a\($0).md", label: "a\($0)", sessionID: "m1", addedAt: String(format: "2026-12-%02dT09:00:00Z", $0 + 1)) }
            let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working", artifacts: artifacts)
            let rows = try (0..<pulls).map { try pullRequestRow($0 + 1, watchers: [("m1", "2026-12-01T10:00:00Z")], status: nil) }
            return DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master])], pullRequests: rows, workerLines: [:]).heightSignature()
        }
        expect(try signature(pulls: 0, artifacts: 0).at(0).sectionRows == 0, "no section, no rows")
        expect(try signature(pulls: 0, artifacts: 1) == signature(pulls: 0, artifacts: 2), "a second artifact alone fills the same row")
        expect(try signature(pulls: 0, artifacts: 2) != signature(pulls: 0, artifacts: 3), "a third starts a row")
        expect(try signature(pulls: 3, artifacts: 1) == signature(pulls: 3, artifacts: 3), "artifacts beside more pull requests add no row")
        expect(try signature(pulls: 1, artifacts: 1) == signature(pulls: 2, artifacts: 0), "one row is one row, whatever stands in it")
        expect(try signature(pulls: 1, artifacts: 4) == signature(pulls: 1, artifacts: 9), "past the cap the +N adds none")
        expect(try signature(pulls: 0, artifacts: 8) == signature(pulls: 0, artifacts: 20), "alone too")
        expect(try !DashboardHeightMotion.animates(from: signature(pulls: 1, artifacts: 4), to: signature(pulls: 1, artifacts: 9)), "and the list does not animate it")
        expect(try DashboardHeightMotion.animates(from: signature(pulls: 0, artifacts: 0), to: signature(pulls: 0, artifacts: 1)), "a section appearing does")
    }
}
