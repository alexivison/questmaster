import Foundation
import QuestmasterCore
import Testing

/// A card lists its artifacts as lines in the right column, with or without workers: four lines, and a fifth artifact turns the fourth into the `+N`. A line drops
/// its project and date when they leave the title too little room. A click on the `+N` opens the Artifacts panel on the list.
/// On the main actor, as `DashboardNavigator` is.
@MainActor
struct DashboardArtifactCapTests {
    private static func columns(_ workers: Int, _ pulls: Int, _ artifacts: Int, shown: Bool = true) -> DashboardGroupColumns {
        DashboardGroupColumns(workerCount: workers, pullRequestCount: pulls, artifactCount: artifacts, columnShown: shown)
    }

    @Test static func aColumnHoldsFourLinesAndTheFifthArtifactMakesTheLastOneAPlusN() {
        for workers in [0, 2] {
            let four = columns(workers, 3, 4)
            expect(four.shownArtifacts == 4 && four.hiddenArtifacts == 0 && four.artifactCells == 4, "\(workers) workers, 4 artifacts: all four lines, no +N")
            let five = columns(workers, 3, 5)
            expect(five.shownArtifacts == 3 && five.hiddenArtifacts == 2 && five.artifactCells == 4, "\(workers) workers, 5 artifacts: three and a +2 on the fourth line, got \(five.shownArtifacts) and \(five.hiddenArtifacts)")
        }
        let seven = columns(1, 0, 7)
        expect(seven.shownArtifacts == 3 && seven.hiddenArtifacts == 4 && seven.artifactCells == 4, "7 artifacts: three and a +4 (the total less three)")
        expect(DashboardGroupColumns.columnCapacity == 4, "four lines")
        expect(DashboardGroupColumns.moreLabel(hidden: 3) == "+3", "the mark reads +N")
    }

    @Test static func aCardThatListsNoArtifactsHasNoPlusN() {
        // A narrow list drops the column, and the pane has the artifacts.
        for workers in [0, 2] {
            let narrow = columns(workers, 3, 12, shown: false)
            expect(!narrow.rightArtifacts && narrow.shownArtifacts == 0 && narrow.hiddenArtifacts == 0 && narrow.artifactCells == 0, "\(workers) workers: a narrow list lists no artifacts and shows no +N")
        }
        expect(!columns(2, 3, 0).rightArtifacts && columns(0, 3, 0).artifactCells == 0, "no artifacts, no lines and no +N")
    }

    @Test static func aLineKeepsItsProjectAndDateOnlyWhileTheTitleKeepsItsFloor() {
        typealias L = DashboardArtifactLine
        let meta = 156.0
        // A line's fixed part is its padding, the icon and the gap after it, and one more gap stands before the project.
        let enough = L.titleFloor + DashboardPageGeometry.groupLineFixed + DashboardPageGeometry.groupLineItemGap + meta
        expect(L.showsMeta(lineWidth: enough, metaWidth: meta), "a line with the title's floor to spare shows them")
        expect(!L.showsMeta(lineWidth: enough - 1, metaWidth: meta), "a line a point short drops both")
        expect(L.showsMeta(lineWidth: DashboardSideColumn.width(listWidth: 1200), metaWidth: 171), "the 1200 card's column holds a project and a date")
        expect(!L.showsMeta(lineWidth: DashboardSideColumn.width(listWidth: 1022), metaWidth: 171), "the 1022 list's 300 column drops them")
    }

    /// The lines a card's artifacts take decide the height signature: a fifth artifact turns a line into the `+N` and adds none, so the list does not animate
    /// for it; one that adds a line does.
    @Test static func theSignatureCountsLinesPastWhichThePlusNAddsNone() {
        func signature(workers: Int, artifacts count: Int) -> [DashboardHeightKey] {
            let artifacts = (0..<count).map { ArtifactReference(kind: "markdown", path: "/tmp/a\($0).md", label: "a\($0)", sessionID: "m1", projectID: "p1", addedAt: String(format: "2026-12-%02dT09:00:00Z", $0 + 1)) }
            let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working", artifacts: artifacts)
            let rows = [master] + (0..<workers).map { TrackerSession(id: "w\($0)", title: "w\($0)", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1") }
            return DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: rows)], pullRequests: [], workerLines: [:]).heightSignature()
        }
        for workers in [0, 2] {
            expect(signature(workers: workers, artifacts: 3) != signature(workers: workers, artifacts: 4), "a fourth artifact adds a line (\(workers) workers)")
            expect(signature(workers: workers, artifacts: 4) == signature(workers: workers, artifacts: 5) && signature(workers: workers, artifacts: 5) == signature(workers: workers, artifacts: 9), "a fifth or a ninth makes the fourth line a +N and adds none (\(workers) workers)")
            expect(!DashboardHeightMotion.animates(from: signature(workers: workers, artifacts: 5), to: signature(workers: workers, artifacts: 9)), "and the list does not animate it (\(workers) workers)")
        }
        expect(DashboardHeightMotion.animates(from: signature(workers: 0, artifacts: 1), to: signature(workers: 0, artifacts: 9)), "one to nine does")
    }

    @Test static func thePaneCountsWhatItsSectionDoesNotList() {
        func pane(_ total: Int) -> DashboardPaneArtifacts {
            let rows = (0..<total).map {
                DashboardPaneArtifact(artifact: ArtifactReference(kind: "markdown", path: "/tmp/a\($0).md", label: "a\($0)", addedAt: ""), date: "", projectName: "P")
            }
            return DashboardPaneArtifacts(rows: Array(rows.prefix(DashboardPaneArtifacts.rowLimit)), total: total, listed: rows)
        }
        expect(pane(5).hidden == 0 && pane(2).hidden == 0 && DashboardPaneArtifacts.none.hidden == 0, "five or fewer: no +N")
        expect(pane(7).hidden == 2 && pane(6).hidden == 1, "seven: +2; six: +1 (the total less the five the section lists)")
    }

    @Test static func aClickOnPlusNOpensTheListOnTheSessionsArtifacts() {
        func navigator() -> DashboardNavigator {
            let nav = DashboardNavigator()
            nav.update(rows: [
                DashboardNavRow(id: "m1", isMaster: true, groupID: "m1"), DashboardNavRow(id: "m1-a", isMaster: false, groupID: "m1"),
                DashboardNavRow(id: "m2", isMaster: true, groupID: "m2"),
            ], attachedSessionID: nil)
            nav.open(attachedSessionID: "m1")
            return nav
        }
        // Another group's card: its master becomes the shown session, so the panel lists what the +N counted.
        let nav = navigator()
        expect(nav.shownID == "m1", "the page opens on the attached session")
        let changed = nav.showArtifacts(of: "m2")
        expect(changed && nav.shownID == "m2" && nav.cursorID == "m2", "a +N of another group shows its master, as a click on its row does")
        expect(nav.column.showsArtifacts && nav.column.route == .list && nav.area == .detail, "and the Artifacts panel opens on its list, with the keys")
        // The card of the group already shown: nothing changes but the panel.
        let same = navigator()
        let sameChanged = same.showArtifacts(of: "m1")
        expect(!sameChanged && same.shownID == "m1", "the shown group's +N leaves the shown session as it is")
        expect(same.column.showsArtifacts && same.column.route == .list, "and opens the list")
        // The viewer it left, and a closed column: the list shows either way, as the +N asks for all of them.
        let viewing = navigator()
        viewing.openArtifact("x")
        viewing.toggleColumn()
        _ = viewing.showArtifacts(of: "m1")
        expect(viewing.column.isOpen && viewing.column.showsArtifacts && viewing.column.route == .list, "a closed column opens, on the list, not on the viewer it left")
        // The pane's +N names the shown session: a worker's stays the worker (the pane speaks for its own artifacts).
        let worker = navigator()
        worker.select("m1-a")
        _ = worker.showArtifacts(of: "m1-a")
        expect(worker.shownID == "m1-a" && worker.column.showsArtifacts, "the pane's +N on a worker leaves the worker shown")
        // A session the page does not list is left alone.
        let unknown = navigator()
        expect(!unknown.showArtifacts(of: "gone") && !unknown.column.showsArtifacts && unknown.shownID == "m1", "an unlisted session changes nothing")
        // Toggling still works as before: ⇧⌘A from the opened list goes back to the detail pane.
        nav.toggleArtifacts()
        expect(nav.column.showsDetail, "⇧⌘A from the list opens the detail pane again")
    }

    /// The workers start under the master's title (decided 2026-12-24), in both forms; one inset is the room at their right and under the last one.
    @Test static func theWorkersPortraitsStartAtTheMastersTitle() {
        expect(DashboardPageGeometry.workerInset == 10, "the frames stop 10 from the card's right edge, and the last one stands 10 above its bottom")
        let title = 70.0 // the card's 10, the master's 50 portrait and 10
        expect(DashboardPageGeometry.workerIndent + 10 == title, "an expanded worker's portrait, 10 inside its frame, starts at the title")
        expect(DashboardCollapsedItems.inset + DashboardCollapsedItems.padding == title, "and so does a collapsed one's")
    }
}
