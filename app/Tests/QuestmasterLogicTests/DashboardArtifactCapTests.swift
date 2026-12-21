import Foundation
import QuestmasterCore

/// With no workers a card's artifacts stand in a grid of two rows filled row by row: four cells wide when no pull request column stands beside it (eight
/// cells; a ninth artifact turns the eighth into a `+N`), two wide when one does (four cells; a fifth turns the fourth into the `+N`). Beside workers
/// they are four lines in the right column (a fifth turns the fourth into the `+N`). A cell drops its project and date when
/// they leave the title too little room. A click on the `+N` opens the Artifacts panel on the list.
struct DashboardArtifactCapTests {
    static func run() {
        aFullWidthGridHoldsEightCellsAndTheNinthArtifactMakesTheLastOneAPlusN()
        aGridBesideThePullRequestsHoldsFourCellsAndTheFifthArtifactMakesTheLastOneAPlusN()
        aColumnHoldsFourLinesAndTheFifthArtifactMakesTheLastOneAPlusN()
        aCardThatListsNoArtifactsHasNoPlusN()
        theArtifactsStandInAGridWithNoWorkersAndInTheColumnBesideThem()
        theGridFillsRowByRow()
        aGridUsesOnlyAsManyColumnsAsItHasCells()
        aCellKeepsItsProjectAndDateOnlyWhileTheTitleKeepsItsFloor()
        theGridsAreaFollowsTheListAndTheRightColumn()
        theSignatureCountsCellsPastWhichThePlusNAddsNone()
        thePaneCountsWhatItsSectionDoesNotList()
        aClickOnPlusNOpensTheListOnTheSessionsArtifacts()
        theWorkersFramesStandFiveInFromTheCardsEdges()
    }

    private static func columns(_ workers: Int, _ pulls: Int, _ artifacts: Int, shown: Bool = true) -> DashboardGroupColumns {
        DashboardGroupColumns(workerCount: workers, pullRequestCount: pulls, artifactCount: artifacts, columnShown: shown)
    }

    private static func aFullWidthGridHoldsEightCellsAndTheNinthArtifactMakesTheLastOneAPlusN() {
        let eight = columns(0, 0, 8)
        expect(eight.artifactGridColumns == 4 && eight.shownArtifacts == 8 && eight.hiddenArtifacts == 0 && eight.artifactCells == 8, "no workers, no pull requests, 8 artifacts: a grid four wide, all eight, no +N")
        let nine = columns(0, 0, 9)
        expect(nine.shownArtifacts == 7 && nine.hiddenArtifacts == 2 && nine.artifactCells == 8, "9 artifacts: seven and a +2 in the eighth cell, got \(nine.shownArtifacts) and \(nine.hiddenArtifacts)")
        let eleven = columns(0, 0, 11)
        expect(eleven.shownArtifacts == 7 && eleven.hiddenArtifacts == 4 && eleven.artifactCells == 8, "11 artifacts: seven and a +4 (the total less seven)")
        let three = columns(0, 0, 3)
        expect(three.shownArtifacts == 3 && three.hiddenArtifacts == 0 && three.artifactCells == 3, "3 artifacts: three cells")
    }

    private static func aGridBesideThePullRequestsHoldsFourCellsAndTheFifthArtifactMakesTheLastOneAPlusN() {
        let four = columns(0, 3, 4)
        expect(four.artifactGridColumns == 2 && four.shownArtifacts == 4 && four.hiddenArtifacts == 0 && four.artifactCells == 4, "no workers, pull requests, 4 artifacts: a grid two wide, all four, no +N")
        let five = columns(0, 3, 5)
        expect(five.shownArtifacts == 3 && five.hiddenArtifacts == 2 && five.artifactCells == 4, "5 artifacts: three and a +2 in the fourth cell, got \(five.shownArtifacts) and \(five.hiddenArtifacts)")
        let eleven = columns(0, 3, 11)
        expect(eleven.shownArtifacts == 3 && eleven.hiddenArtifacts == 8 && eleven.artifactCells == 4, "11 artifacts: three and a +8 (the total less three)")
        let three = columns(0, 3, 3)
        expect(three.shownArtifacts == 3 && three.hiddenArtifacts == 0, "3 artifacts: three cells")
        expect(columns(0, 0, 9).artifactGridColumns == 4 && columns(0, 3, 9).artifactGridColumns == 2, "the pull request column decides the width")
        expect(columns(0, 3, 9, shown: false).artifactGridColumns == 0, "no grid when the list is narrow")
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
        let four = G.fullWidthColumns
        expect(four == 4 && G.besidePullRequestsColumns == 2 && G.artifactRows == 2 && G.pullRequestColumns == 2, "four columns across the card, two beside the pull requests, always two rows")
        expect(G.rows(count: 8, columns: four) == [[0, 1, 2, 3], [4, 5, 6, 7]], "eight cells: two rows of four, 0 1 2 3 / 4 5 6 7, got \(G.rows(count: 8, columns: four))")
        expect(G.rows(count: 3, columns: four) == [[0, 1, 2]], "three cells: one row, the rest empty")
        expect(G.rows(count: 5, columns: four) == [[0, 1, 2, 3], [4]], "five cells: the fifth starts the second row")
        expect(G.rows(count: 0, columns: four).isEmpty, "none")
        expect(G.rows(count: 4, columns: G.besidePullRequestsColumns) == [[0, 1], [2, 3]], "beside the pull requests: 0 1 / 2 3")
        expect(G.rows(count: 3, columns: G.besidePullRequestsColumns) == [[0, 1], [2]], "three cells: the third starts the second row")
    }

    /// Decided 2026-12-16: a grid draws one column per cell up to its widest layout, so a lone artifact or pull request spans the area; the capacity
    /// and the `+N` still follow the widest layout, and the single column beside workers is untouched.
    private static func aGridUsesOnlyAsManyColumnsAsItHasCells() {
        typealias G = DashboardArtifactGrid
        expect([0, 1, 2, 3, 4, 5, 8].map { G.columns(count: $0, maxColumns: 4) } == [1, 1, 2, 3, 4, 4, 4], "four at most, one per cell, never under one")
        expect([1, 2, 3].map { G.columns(count: $0, maxColumns: 2) } == [1, 2, 2], "two at most: the pull requests' grid, and the artifacts beside them")
        expect(G.rows(count: 2, columns: 0) == [[0], [1]], "a zero column count cannot make a zero stride")
        // No pull request column (up to four wide): 1, 2, 3 and 4 artifacts take 1, 2, 3 and 4 columns; 5 and a +N fill four; 9 fill eight cells in four.
        expect((1...4).map { columns(0, 0, $0).artifactGridColumns } == [1, 2, 3, 4], "no pull requests: one column per artifact up to four")
        expect(columns(0, 0, 5).artifactGridColumns == 4 && columns(0, 0, 8).artifactGridColumns == 4 && columns(0, 0, 9).artifactGridColumns == 4, "five or more: four, as before")
        // Beside the pull requests (up to two wide): capacity stays four cells with the `+N`.
        expect((1...3).map { columns(0, 3, $0).artifactGridColumns } == [1, 2, 2], "beside the pull requests: one, then two")
        let five = columns(0, 3, 5)
        expect(five.artifactGridColumns == 2 && five.artifactCells == 4 && five.hiddenArtifacts == 2, "five artifacts beside the pull requests: two columns, three and a +2")
        // The cells share the whole area: one spans it, two take half each, three a third.
        let area = 982.0
        expect(G.cellWidth(areaWidth: area, columns: 1) == area, "one artifact spans the area")
        expect(G.cellWidth(areaWidth: area, columns: 2) == 486 && abs(G.cellWidth(areaWidth: area, columns: 3) - 320.67) < 0.01, "two take half each (less the gap), three a third")
        // The wider cell shows the project and the date where the title keeps its floor.
        expect(!G.showsMeta(cellWidth: G.cellWidth(areaWidth: area, columns: 4), metaWidth: 141) && G.showsMeta(cellWidth: G.cellWidth(areaWidth: area, columns: 1), metaWidth: 141), "a lone artifact shows its meta where a quarter did not")
        // The cell count, and so the height signature, does not depend on the columns drawn.
        expect(columns(0, 0, 1).artifactCells == 1 && columns(0, 0, 3).artifactCells == 3 && columns(0, 0, 9).artifactCells == 8, "cells are the artifacts up to the capacity")
        expect(columns(0, 0, 0).artifactGridColumns == 0 && columns(1, 3, 3).artifactGridColumns == 0, "no grid with no artifacts or beside workers")
    }

    private static func aCellKeepsItsProjectAndDateOnlyWhileTheTitleKeepsItsFloor() {
        typealias G = DashboardArtifactGrid
        let meta = 156.0
        // A line's fixed part is its padding, the icon and the gap after it (35), and 10 more stand before the project.
        let enough = G.titleFloor + DashboardPageGeometry.groupLineFixed + DashboardPageGeometry.groupLineItemGap + meta
        expect(G.showsMeta(cellWidth: enough, metaWidth: meta), "a cell with the title's floor to spare shows them")
        expect(!G.showsMeta(cellWidth: enough - 1, metaWidth: meta), "a cell a point short drops both")
        func cell(_ listWidth: Double, rightColumn: Bool) -> Double {
            let columns = rightColumn ? G.besidePullRequestsColumns : G.fullWidthColumns
            return G.cellWidth(areaWidth: DashboardPageGeometry.artifactGridWidth(listWidth: listWidth, hasRightColumn: rightColumn), columns: columns)
        }
        // Beside the pull requests (two columns): the cells are about 300 wide at a 1122 list.
        expect(cell(1122, rightColumn: true) == 306 && G.showsMeta(cellWidth: 306, metaWidth: 140) && !G.showsMeta(cellWidth: 306, metaWidth: 142), "a 1122 list beside the pull requests: cell 306, a pair up to 141 wide shows")
        expect(cell(1002, rightColumn: true) == 246 && !G.showsMeta(cellWidth: 246, metaWidth: 100), "a 1002 list beside the pull requests: cell 246, none")
        expect(!G.showsMeta(cellWidth: cell(805, rightColumn: true), metaWidth: 100), "the narrowest list that keeps the column drops them")
        // With no pull requests (four columns) the cells are too narrow for the pair at the usual lists.
        expect(cell(1002, rightColumn: false) == 238 && !G.showsMeta(cellWidth: 238, metaWidth: 141), "a 1002 list with no pull requests: cell 238, none")
        expect(cell(1122, rightColumn: false) == 268 && !G.showsMeta(cellWidth: 268, metaWidth: 141), "a 1122 list with no pull requests: cell 268, none")
        expect(G.showsMeta(cellWidth: cell(1400, rightColumn: false), metaWidth: 141), "a 1400 list with no pull requests shows them (cell 343)")
    }

    private static func theGridsAreaFollowsTheListAndTheRightColumn() {
        typealias P = DashboardPageGeometry
        typealias G = DashboardArtifactGrid
        expect(P.artifactGridWidth(listWidth: 1002, hasRightColumn: false) == 982, "no right column: the list less the card's padding on both sides")
        expect(P.artifactGridWidth(listWidth: 1002, hasRightColumn: true) == 502, "beside the pull requests: less the gap, the 470 column and its margin as well")
        expect(G.cellWidth(areaWidth: 502, columns: 2) == 246, "two cells and a gap of 10 share it")
        expect(G.cellWidth(areaWidth: 982, columns: 4) == 238, "four cells and three gaps of 10 share 982")
        expect(G.cellWidth(areaWidth: 982, columns: G.pullRequestColumns) == 486, "the pull requests' two columns keep their 486")
    }

    /// The cells a card's artifacts take decide the height signature: a ninth artifact in the grid and a fifth in the column turn a cell into the `+N` and
    /// add none, so the list does not animate for them; one that adds a cell does.
    private static func theSignatureCountsCellsPastWhichThePlusNAddsNone() {
        func signature(workers: Int, artifacts count: Int) -> [DashboardHeightKey] {
            let artifacts = (0..<count).map { ArtifactReference(kind: "markdown", path: "/tmp/a\($0).md", label: "a\($0)", sessionID: "m1", projectID: "p1", addedAt: String(format: "2026-12-%02dT09:00:00Z", $0 + 1)) }
            let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working", artifacts: artifacts)
            let rows = [master] + (0..<workers).map { TrackerSession(id: "w\($0)", title: "w\($0)", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1") }
            return DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: rows)], pullRequests: [], workerLines: [:]).heightSignature()
        }
        // No workers (and no pull requests here): the grid takes eight cells.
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

    /// The one inset is the room at a worker's sides and under the last worker (no separate bottom constant: the rendered gaps are checked by the app's
    /// `testDashboardOutlineStaysInItsOwnFrame`).
    private static func theWorkersFramesStandFiveInFromTheCardsEdges() {
        expect(DashboardPageGeometry.workerInset == 5, "the frames stand 5 in from the card's edges, and the last one stands 5 above its bottom")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardArtifactCapTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
