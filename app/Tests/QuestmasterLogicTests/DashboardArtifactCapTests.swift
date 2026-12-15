import Foundation
import QuestmasterCore

/// With no workers a card's artifacts stand in a grid of two rows of four cells filled row by row (eight at most, the ninth artifact turns the eighth cell
/// into a `+N`); beside workers they are four lines in the right column (a fifth turns the fourth into the `+N`). A cell drops its project and date when
/// they leave the title too little room. A click on the `+N` opens the Artifacts panel on the list.
struct DashboardArtifactCapTests {
    static func run() {
        aGridHoldsEightCellsAndTheNinthArtifactMakesTheLastOneAPlusN()
        aColumnHoldsFourLinesAndTheFifthArtifactMakesTheLastOneAPlusN()
        aCardThatListsNoArtifactsHasNoPlusN()
        theArtifactsStandInAGridWithNoWorkersAndInTheColumnBesideThem()
        theGridFillsRowByRow()
        aCellKeepsItsProjectAndDateOnlyWhileTheTitleKeepsItsFloor()
        theGridsAreaFollowsTheListAndTheRightColumn()
        theSignatureCountsCellsPastWhichThePlusNAddsNone()
        thePaneCountsWhatItsSectionDoesNotList()
        aClickOnPlusNOpensTheListOnTheSessionsArtifacts()
        theGapUnderTheLastWorkerIsTen()
    }

    private static func columns(_ workers: Int, _ pulls: Int, _ artifacts: Int, shown: Bool = true) -> DashboardGroupColumns {
        DashboardGroupColumns(workerCount: workers, pullRequestCount: pulls, artifactCount: artifacts, columnShown: shown)
    }

    private static func aGridHoldsEightCellsAndTheNinthArtifactMakesTheLastOneAPlusN() {
        let eight = columns(0, 3, 8)
        expect(eight.shownArtifacts == 8 && eight.hiddenArtifacts == 0 && eight.artifactCells == 8, "no workers, 8 artifacts: all eight, no +N")
        let nine = columns(0, 3, 9)
        expect(nine.shownArtifacts == 7 && nine.hiddenArtifacts == 2 && nine.artifactCells == 8, "no workers, 9 artifacts: seven and a +2 in the eighth cell, got \(nine.shownArtifacts) and \(nine.hiddenArtifacts)")
        let eleven = columns(0, 0, 11)
        expect(eleven.shownArtifacts == 7 && eleven.hiddenArtifacts == 4 && eleven.artifactCells == 8, "no workers, 11 artifacts: seven and a +4 (the total less seven)")
        let three = columns(0, 3, 3)
        expect(three.shownArtifacts == 3 && three.hiddenArtifacts == 0 && three.artifactCells == 3, "no workers, 3 artifacts: three cells")
        expect(DashboardGroupColumns.gridCapacity == 8, "two rows of four")
    }

    private static func aColumnHoldsFourLinesAndTheFifthArtifactMakesTheLastOneAPlusN() {
        let four = columns(2, 3, 4)
        expect(four.shownArtifacts == 4 && four.hiddenArtifacts == 0 && four.artifactCells == 4, "workers, 4 artifacts: all four lines, no +N")
        let five = columns(2, 3, 5)
        expect(five.shownArtifacts == 3 && five.hiddenArtifacts == 2 && five.artifactCells == 4, "workers, 5 artifacts: three and a +2 on the fourth line, got \(five.shownArtifacts) and \(five.hiddenArtifacts)")
        let seven = columns(1, 0, 7)
        expect(seven.shownArtifacts == 3 && seven.hiddenArtifacts == 4 && seven.artifactCells == 4, "workers, 7 artifacts: three and a +4 (the total less three)")
        expect(DashboardGroupColumns.columnCapacity == 4, "four lines")
        expect(DashboardGroupColumns.moreLabel(hidden: 3) == "+3", "the mark reads +N")
    }

    private static func aCardThatListsNoArtifactsHasNoPlusN() {
        // A narrow list drops the column, and the pane has the artifacts.
        let narrow = columns(0, 3, 12, shown: false)
        expect(narrow.artifactLayout == nil && narrow.shownArtifacts == 0 && narrow.hiddenArtifacts == 0 && narrow.artifactCells == 0, "a narrow list with no workers lists no artifacts and shows no +N")
        let narrowWorkers = columns(2, 3, 7, shown: false)
        expect(narrowWorkers.artifactLayout == nil && narrowWorkers.hiddenArtifacts == 0 && narrowWorkers.artifactCells == 0, "a narrow list with workers has no artifacts either")
        expect(columns(2, 3, 0).artifactLayout == nil && columns(0, 3, 0).artifactCells == 0, "no artifacts, no layout and no +N")
    }

    private static func theArtifactsStandInAGridWithNoWorkersAndInTheColumnBesideThem() {
        expect(columns(0, 3, 4).artifactLayout == .grid, "no workers: the artifacts are a grid, in the left column")
        expect(columns(0, 0, 4).artifactLayout == .grid, "no workers and no pull requests: still the grid")
        expect(columns(1, 3, 4).artifactLayout == .column, "with workers: the single column of the right column, no grid")
        expect(columns(1, 0, 7).artifactLayout == .column, "with workers and no pull requests: the column, alone")
    }

    private static func theGridFillsRowByRow() {
        typealias G = DashboardArtifactGrid
        let four = G.artifactColumns
        expect(four == 4 && G.artifactRows == 2 && G.pullRequestColumns == 2, "artifacts in four columns, two rows; pull requests in two columns")
        expect(G.rows(count: 8, columns: four) == [[0, 1, 2, 3], [4, 5, 6, 7]], "eight cells: two rows of four, 0 1 2 3 / 4 5 6 7, got \(G.rows(count: 8, columns: four))")
        expect(G.rows(count: 3, columns: four) == [[0, 1, 2]], "three cells: one row, the rest empty")
        expect(G.rows(count: 5, columns: four) == [[0, 1, 2, 3], [4]], "five cells: the fifth starts the second row")
        expect(G.rows(count: 0, columns: four).isEmpty, "none")
        expect(G.rows(count: 4, columns: G.pullRequestColumns) == [[0, 1], [2, 3]], "the pull requests' grid keeps two columns: 0 1 / 2 3")
        expect(G.rows(count: 3, columns: G.pullRequestColumns) == [[0, 1], [2]], "three pull requests: the third starts the second row")
    }

    private static func aCellKeepsItsProjectAndDateOnlyWhileTheTitleKeepsItsFloor() {
        typealias G = DashboardArtifactGrid
        let meta = 156.0
        // A line's fixed part is its padding, the icon and the gap after it (35), and 10 more stand before the project.
        let enough = G.titleFloor + DashboardPageGeometry.groupLineFixed + DashboardPageGeometry.groupLineItemGap + meta
        expect(G.showsMeta(cellWidth: enough, metaWidth: meta), "a cell with the title's floor to spare shows them")
        expect(!G.showsMeta(cellWidth: enough - 1, metaWidth: meta), "a cell a point short drops both")
        // Four columns: the cells of the usual lists are all too narrow for the pair, so they show the icon and the title alone.
        let four = G.artifactColumns
        func cell(_ listWidth: Double, rightColumn: Bool) -> Double {
            G.cellWidth(areaWidth: DashboardPageGeometry.artifactGridWidth(listWidth: listWidth, hasRightColumn: rightColumn), columns: four)
        }
        expect(cell(1122, rightColumn: true) == 148 && !G.showsMeta(cellWidth: 148, metaWidth: 100), "a 1122 list beside the pull requests: cell 148, no project or date")
        expect(cell(1002, rightColumn: true) == 118 && !G.showsMeta(cellWidth: 118, metaWidth: 100), "a 1002 list beside the pull requests: cell 118, none")
        expect(cell(1002, rightColumn: false) == 238 && !G.showsMeta(cellWidth: 238, metaWidth: 141), "a 1002 list with no pull requests: cell 238, none")
        expect(cell(1122, rightColumn: false) == 268 && !G.showsMeta(cellWidth: 268, metaWidth: 141), "a 1122 list with no pull requests: cell 268, none")
        expect(!G.showsMeta(cellWidth: cell(805, rightColumn: true), metaWidth: 100), "the narrowest list that keeps the column drops them")
        // They come back once a cell has the room: with no pull requests from a 1354 list (cell 326, for a pair 141 wide).
        expect(G.showsMeta(cellWidth: cell(1400, rightColumn: false), metaWidth: 141), "a 1400 list with no pull requests shows them")
    }

    private static func theGridsAreaFollowsTheListAndTheRightColumn() {
        typealias P = DashboardPageGeometry
        typealias G = DashboardArtifactGrid
        expect(P.artifactGridWidth(listWidth: 1002, hasRightColumn: false) == 982, "no right column: the list less the card's padding on both sides")
        expect(P.artifactGridWidth(listWidth: 1002, hasRightColumn: true) == 502, "beside the pull requests: less the gap, the 470 column and its margin as well")
        expect(G.cellWidth(areaWidth: 502, columns: 4) == 118, "four cells and three gaps of 10 share it")
        expect(G.cellWidth(areaWidth: 982, columns: 4) == 238, "and 982 gives 238")
        expect(G.cellWidth(areaWidth: 982, columns: G.pullRequestColumns) == 486, "the pull requests' two columns keep their 486")
    }

    /// The cells a card's artifacts take decide the height signature: a ninth artifact in the grid and a fifth in the column turn a cell into the `+N` and
    /// add none, so the list does not animate for them; one that adds a cell does.
    private static func theSignatureCountsCellsPastWhichThePlusNAddsNone() {
        func signature(workers: Int, artifacts count: Int) -> [DashboardHeightKey] {
            let artifacts = (0..<count).map { ArtifactReference(kind: "markdown", path: "/tmp/a\($0).md", label: "a\($0)", sessionID: "m1", projectID: "p1", addedAt: String(format: "2026-12-%02dT09:00:00Z", $0 + 1)) }
            let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working", artifacts: artifacts)
            let rows = [master] + (0..<workers).map { TrackerSession(id: "w\($0)", title: "w\($0)", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1") }
            return DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: rows)], pullRequests: [], workerLines: [:]).heightSignature
        }
        // No workers: the grid takes eight cells.
        expect(signature(workers: 0, artifacts: 7) != signature(workers: 0, artifacts: 8), "an eighth artifact adds a cell")
        expect(signature(workers: 0, artifacts: 8) == signature(workers: 0, artifacts: 9) && signature(workers: 0, artifacts: 9) == signature(workers: 0, artifacts: 20), "a ninth or a twentieth makes the eighth cell a +N and adds none")
        expect(!DashboardHeightMotion.animates(from: signature(workers: 0, artifacts: 9), to: signature(workers: 0, artifacts: 20)), "and the list does not animate it")
        expect(DashboardHeightMotion.animates(from: signature(workers: 0, artifacts: 2), to: signature(workers: 0, artifacts: 9)), "two to nine does")
        // Workers: the column takes four lines.
        expect(signature(workers: 2, artifacts: 3) != signature(workers: 2, artifacts: 4), "a fourth artifact adds a line")
        expect(signature(workers: 2, artifacts: 4) == signature(workers: 2, artifacts: 5) && signature(workers: 2, artifacts: 5) == signature(workers: 2, artifacts: 9), "a fifth or a ninth makes the fourth line a +N and adds none")
        expect(!DashboardHeightMotion.animates(from: signature(workers: 2, artifacts: 5), to: signature(workers: 2, artifacts: 9)), "and the list does not animate it")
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
