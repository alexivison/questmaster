import Foundation
import QuestmasterCore
import Testing

/// An artifact line of a card drops its project and date when they leave the title too little room; the pane's section counts what it does not list; a
/// click on a `+N` opens the Artifacts panel on the list.
/// On the main actor, as `DashboardNavigator` is.
@MainActor
struct DashboardArtifactCapTests {
    @Test static func aLineKeepsItsProjectAndDateOnlyWhileTheTitleKeepsItsFloor() {
        typealias L = DashboardArtifactLine
        let meta = 156.0
        // A line's fixed part is its padding, the icon and the gap after it, and one more gap stands before the project.
        let enough = L.titleFloor + DashboardPageGeometry.groupLineFixed + DashboardPageGeometry.groupLineItemGap + meta
        expect(L.showsMeta(lineWidth: enough, metaWidth: meta), "a line with the title's floor to spare shows them")
        expect(!L.showsMeta(lineWidth: enough - 1, metaWidth: meta), "a line a point short drops both")
        expect(L.showsMeta(lineWidth: DashboardPageGeometry.groupSectionColumnWidth(listWidth: 1002), metaWidth: 171), "a column of the 1002 list holds a project and a date")
        expect(!L.showsMeta(lineWidth: DashboardPageGeometry.groupSectionColumnWidth(listWidth: 630), metaWidth: 171), "the narrowest list's 300 column drops them")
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
