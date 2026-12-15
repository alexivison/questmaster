import Foundation
import QuestmasterCore

/// A card lists at most four artifacts and says how many more with a `+N`; with no workers they stand in a grid of two columns filled row by row, and
/// a cell drops its project and date when they leave the title too little room. A click on the `+N` opens the Artifacts panel on the list.
struct DashboardArtifactCapTests {
    static func run() {
        aCardListsFourArtifactsAndCountsTheRest()
        theArtifactsStandInAGridWithNoWorkersAndInTheColumnBesideThem()
        theGridFillsRowByRow()
        aCellKeepsItsProjectAndDateOnlyWhileTheTitleKeepsItsFloor()
        theGridsAreaFollowsTheListAndTheRightColumn()
        theCapChangesNoHeightPastFour()
        thePaneCountsWhatItsSectionDoesNotList()
        aClickOnPlusNOpensTheListOnTheSessionsArtifacts()
        theGapUnderTheLastWorkerIsTen()
    }

    private static func columns(_ workers: Int, _ pulls: Int, _ artifacts: Int, shown: Bool = true) -> DashboardGroupColumns {
        DashboardGroupColumns(workerCount: workers, pullRequestCount: pulls, artifactCount: artifacts, columnShown: shown)
    }

    private static func aCardListsFourArtifactsAndCountsTheRest() {
        for workers in [0, 2] {
            let two = columns(workers, 3, 2)
            expect(two.shownArtifacts == 2 && two.hiddenArtifacts == 0, "\(workers) workers, 2 artifacts: both listed, no +N")
            let four = columns(workers, 3, 4)
            expect(four.shownArtifacts == 4 && four.hiddenArtifacts == 0, "\(workers) workers, 4 artifacts: all four, no +N")
            let seven = columns(workers, 3, 7)
            expect(seven.shownArtifacts == 4 && seven.hiddenArtifacts == 3, "\(workers) workers, 7 artifacts: four listed, +3, got \(seven.shownArtifacts) and \(seven.hiddenArtifacts)")
        }
        expect(DashboardGroupColumns.artifactCap == 4, "the cap is four")
        expect(DashboardGroupColumns.moreLabel(hidden: 3) == "+3", "the mark reads +N")
        // A card that lists no artifacts has no +N: a narrow list drops the column, and the pane has them.
        let narrow = columns(0, 3, 7, shown: false)
        expect(narrow.artifactLayout == nil && narrow.shownArtifacts == 0 && narrow.hiddenArtifacts == 0, "a narrow list with no workers lists no artifacts and shows no +N")
        let narrowWorkers = columns(2, 3, 7, shown: false)
        expect(narrowWorkers.artifactLayout == nil && narrowWorkers.hiddenArtifacts == 0, "a narrow list with workers has no artifacts either")
        expect(columns(2, 3, 0).artifactLayout == nil && columns(0, 3, 0).hiddenArtifacts == 0, "no artifacts, no layout and no +N")
    }

    private static func theArtifactsStandInAGridWithNoWorkersAndInTheColumnBesideThem() {
        expect(columns(0, 3, 4).artifactLayout == .grid, "no workers: the artifacts are a grid, in the left column")
        expect(columns(0, 0, 4).artifactLayout == .grid, "no workers and no pull requests: still the grid")
        expect(columns(1, 3, 4).artifactLayout == .column, "with workers: the single column of the right column, no grid")
        expect(columns(1, 0, 7).artifactLayout == .column, "with workers and no pull requests: the column, alone")
    }

    private static func theGridFillsRowByRow() {
        typealias G = DashboardArtifactGrid
        expect(G.rows(count: 4) == [[0, 1], [2, 3]], "four cells: two rows of two, 0 1 / 2 3, got \(G.rows(count: 4))")
        expect(G.rows(count: 2) == [[0, 1]], "two cells: one row")
        expect(G.rows(count: 3) == [[0, 1], [2]], "three cells: the third starts the second row")
        expect(G.rows(count: 1) == [[0]] && G.rows(count: 0).isEmpty, "one cell, and none")
    }

    private static func aCellKeepsItsProjectAndDateOnlyWhileTheTitleKeepsItsFloor() {
        typealias G = DashboardArtifactGrid
        let meta = 156.0
        // A line's fixed part is its padding, the icon and the gap after it (35), and 10 more stand before the project.
        let enough = G.titleFloor + DashboardPageGeometry.groupLineFixed + DashboardPageGeometry.groupLineItemGap + meta
        expect(G.showsMeta(cellWidth: enough, metaWidth: meta), "a cell with the title's floor to spare shows them")
        expect(!G.showsMeta(cellWidth: enough - 1, metaWidth: meta), "a cell a point short drops both")
        expect(G.showsMeta(cellWidth: 486, metaWidth: meta), "the cell of a 1002 list with no pull requests (486) shows them")
        // The column is as wide as the Item Section (470), so a cell beside it is 35 narrower than it was beside the old 400.
        expect(G.showsMeta(cellWidth: 306, metaWidth: 140) && !G.showsMeta(cellWidth: 306, metaWidth: 142), "the cell of a 1122 list beside the pull requests (306) shows a pair up to 141 wide")
        expect(!G.showsMeta(cellWidth: 246, metaWidth: 100), "the cell of a 1002 list beside the pull requests (246) drops them")
        expect(!G.showsMeta(cellWidth: 147.5, metaWidth: 100), "the narrowest list that keeps the column (805, cell 147.5) drops them")
    }

    private static func theGridsAreaFollowsTheListAndTheRightColumn() {
        typealias P = DashboardPageGeometry
        expect(P.artifactGridWidth(listWidth: 1002, hasRightColumn: false) == 982, "no right column: the list less the card's padding on both sides")
        expect(P.artifactGridWidth(listWidth: 1002, hasRightColumn: true) == 502, "beside the pull requests: less the gap, the 470 column and its margin as well")
        expect(DashboardArtifactGrid.cellWidth(areaWidth: 502) == 246, "two cells and a gap of 10 share it")
        expect(DashboardArtifactGrid.cellWidth(areaWidth: 982) == 486, "and 982 gives 486")
    }

    /// An artifact past the cap moves no height, so the list does not animate for it; one inside the cap does.
    private static func theCapChangesNoHeightPastFour() {
        func signature(_ count: Int) -> [DashboardHeightKey] {
            let artifacts = (0..<count).map { ArtifactReference(kind: "markdown", path: "/tmp/a\($0).md", label: "a\($0)", sessionID: "m1", projectID: "p1", addedAt: "2026-12-0\($0 + 1)T09:00:00Z") }
            let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working", artifacts: artifacts)
            return DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master])], pullRequests: [], workerLines: [:]).heightSignature
        }
        expect(signature(3) != signature(4), "a fourth artifact adds a cell, so it changes the signature")
        expect(signature(4) == signature(5) && signature(5) == signature(8), "a fifth or an eighth adds a +N and no height, so it does not")
        expect(!DashboardHeightMotion.animates(from: signature(5), to: signature(8)), "and the list does not animate it")
        expect(DashboardHeightMotion.animates(from: signature(2), to: signature(5)), "two to five does")
    }

    private static func thePaneCountsWhatItsSectionDoesNotList() {
        func pane(_ total: Int) -> DashboardPaneArtifacts {
            let rows = (0..<total).map {
                DashboardPaneArtifact(artifact: ArtifactReference(kind: "markdown", path: "/tmp/a\($0).md", label: "a\($0)", addedAt: ""), date: "", projectName: "P")
            }
            return DashboardPaneArtifacts(rows: Array(rows.prefix(DashboardPaneArtifacts.rowLimit)), total: total, listed: rows)
        }
        expect(pane(5).hidden == 0 && pane(2).hidden == 0 && DashboardPaneArtifacts.none.hidden == 0, "five or fewer: no +N")
        expect(pane(7).hidden == 2 && pane(6).hidden == 1, "seven: +2; six: +1 (the total less the five the section lists)")
    }

    private static func aClickOnPlusNOpensTheListOnTheSessionsArtifacts() {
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

    private static func theGapUnderTheLastWorkerIsTen() {
        expect(DashboardPageGeometry.workerBottomGap == 10, "the room under a card's last worker is 10")
        expect(DashboardPageGeometry.workerInset == 5, "the frames still stand 5 in from the card's edges")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardArtifactCapTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
