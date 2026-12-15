import Foundation
import Observation
import QuestmasterCore

/// The Battle Report's Status section and filter: the four buckets, the counts, the group rule, the chips, the keys, and the Attention rows the
/// extra statuses add.
struct DashboardStatusFilterTests {
    static func run() {
        theFourBucketsFoldTheTrackersStatuses()
        compactingCountsAsWorkingAndStoppedHasNoBucket()
        theSidebarListsOnlyTheStatusesThatHaveASession()
        aStatusThatLosesItsSessionsDropsOutOfTheFilter()
        countsAreSessionsAndFollowTheProjectFilterOnly()
        aGroupStaysForItsMasterOrAnyWorkerAndShowsOnlyMatchingWorkers()
        theStatusFilterCombinesWithTheProjectFilter()
        chipsShowOnlyForFiltersThatAreSet()
        spaceOnAStatusRowTogglesAndReturnDoesNothing()
        clicksToggleAStatusAndEscClearsBothFilters()
        chipClearsEmptyOneFilterEach()
        aHiddenSidebarClearsTheStatusFilterToo()
        attentionListsNeedsInputAndErrorMasters()
        print("DashboardStatusFilterTests: all tests passed")
    }

    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private static func session(_ id: String, project: String = "a", role: String = "master", state: String, parent: String = "", lifecycle: String = "active", lastKind: String = "") -> TrackerSession {
        var session = TrackerSession(
            id: id, title: id, repoIdentity: project, repoName: "A", sessionClass: "rogue", agent: "claude", role: role, state: state,
            parentID: parent, elapsedSince: t0
        )
        session.lifecycle = lifecycle
        session.lastKind = lastKind
        return session
    }

    private static func project(_ id: String, color: String = "green") -> TrackerProject {
        TrackerProject(id: id, name: id.uppercased(), path: "/p/\(id)", color: color)
    }

    private static func key(_ character: String?, keyCode: UInt16 = 0) -> Keymap.KeyPress {
        Keymap.KeyPress(keyCode: keyCode, character: character, modifiers: [])
    }

    /// Project `a`: master m1 (working) with workers w1 (done), w2 (blocked), w3 (idle). Project `b`: master m2 (done) with worker w4 (error), and
    /// master m3 (needs input) with no workers.
    private static func store(projects: [TrackerProject] = [project("a"), project("b")]) -> DashboardStore {
        let store = DashboardStore()
        let sessions = [
            session("m1", state: "working"), session("w1", role: "worker", state: "done", parent: "m1"),
            session("w2", role: "worker", state: "blocked", parent: "m1"), session("w3", role: "worker", state: "idle", parent: "m1"),
            session("m2", project: "b", state: "done"), session("w4", project: "b", role: "worker", state: "error", parent: "m2"),
            session("m3", project: "b", state: "needs-input"),
        ]
        _ = store.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: sessions)], projects: projects, isVisible: true)
        return store
    }

    private static func theFourBucketsFoldTheTrackersStatuses() {
        let cases: [(TrackerStatusKind, DashboardStatusBucket?)] = [
            (.blocked, .blocked), (.needsInput, .blocked), (.error, .blocked), (.working, .working), (.done, .done), (.idle, .idle), (.stopped, nil),
        ]
        for (kind, bucket) in cases {
            expect(DashboardStatusBucket.bucket(of: kind) == bucket, "\(kind) falls in \(String(describing: bucket))")
        }
        expect(DashboardStatusBucket.allCases.map(\.label) == ["Blocked", "Working", "Done", "Idle"], "the rows are Blocked, Working, Done, Idle")
    }

    private static func compactingCountsAsWorkingAndStoppedHasNoBucket() {
        var compacting = session("c", state: "working")
        compacting.compacting = TrackerCompacting(since: t0, trigger: "auto")
        expect(DashboardStatusBucket.bucket(of: compacting) == .working, "a compacting session is Working")
        expect(DashboardStatusBucket.bucket(of: session("s", state: "stopped", lifecycle: "stopped")) == nil, "a stopped session is in no bucket")
        expect(DashboardStatusBucket.bucket(of: session("i", state: "unknown")) == .idle, "an unknown state is Idle, as the tracker classifies it")
    }

    private static func theSidebarListsOnlyTheStatusesThatHaveASession() {
        let empty = DashboardSidebar.make(projects: [], sessions: [], needsYou: [])
        expect(empty.statuses.isEmpty && !empty.showsStatuses, "with no session in any status the section is left out")
        expect(DashboardStatusRow.rows(counts: [.idle: 2, .blocked: 0, .done: 1]).map(\.bucket) == [.done, .idle], "rows follow the fixed order and leave out a status at count 0")
        let full = store()
        expect(full.sidebar.stops == [.project("a"), .project("b"), .status(.blocked), .status(.working), .status(.done), .status(.idle), .attention("m3")],
               "the Status rows sit between the projects and Attention in the keys' walk, got \(full.sidebar.stops)")
    }

    private static func counts(_ store: DashboardStore) -> [DashboardStatusBucket: Int] {
        Dictionary(uniqueKeysWithValues: store.sidebar.statuses.map { ($0.bucket, $0.count) })
    }

    private static func countsAreSessionsAndFollowTheProjectFilterOnly() {
        let store = store()
        expect(counts(store) == [.blocked: 3, .working: 1, .done: 2, .idle: 1], "masters and workers are counted, Needs input and Error in Blocked, got \(counts(store))")
        store.toggleProjectFilter("b")
        expect(counts(store) == [.blocked: 2, .done: 1], "the project filter narrows them, and a status left with none has no row, got \(counts(store))")
        store.toggleStatusFilter(.done)
        expect(counts(store) == [.blocked: 2, .done: 1], "the status filter does not narrow its own counts, got \(counts(store))")
    }

    private static func aStatusThatLosesItsSessionsDropsOutOfTheFilter() {
        let store = store()
        store.toggleProjectFilter("b")
        store.toggleStatusFilter(.idle)
        expect(store.statusFilter.isEmpty, "a status with no row cannot be ticked")
        store.toggleProjectFilter("b")
        store.toggleStatusFilter(.working)
        expect(store.statusFilter == [.working], "Working has m1 in project a")
        store.toggleProjectFilter("b")
        expect(store.statusFilter.isEmpty, "project b has no Working session: its tick drops out, as a project's does when it leaves the list")
        expect(store.page.rowIDs == ["m2", "w4", "m3"], "and the emptied filter shows every status, got \(store.page.rowIDs)")
    }

    private static func aGroupStaysForItsMasterOrAnyWorkerAndShowsOnlyMatchingWorkers() {
        let store = store()
        store.toggleStatusFilter(.done)
        expect(store.page.rowIDs == ["m1", "w1", "m2"], "m1 stays for its done worker w1 (master as header, w2 and w3 hidden), m2 for itself; got \(store.page.rowIDs)")
        expect(store.page.groups[0].workers.map(\.id) == ["w1"] && store.page.entries.first?.workerCount == 1, "a shown group lists the matching workers only")
        store.toggleStatusFilter(.idle)
        expect(store.page.rowIDs == ["m1", "w1", "w3", "m2"], "statuses are a multi-toggle, got \(store.page.rowIDs)")
        store.clearStatusFilter()
        store.toggleStatusFilter(.blocked)
        expect(store.page.rowIDs == ["m1", "w2", "m2", "w4", "m3"], "Blocked takes Error and Needs input in; m2's master is done but its worker w4 errs, got \(store.page.rowIDs)")
        store.clearStatusFilter()
        store.toggleStatusFilter(.working)
        expect(store.page.rowIDs == ["m1"], "a group with only its master matching shows the master alone, got \(store.page.rowIDs)")
    }

    private static func theStatusFilterCombinesWithTheProjectFilter() {
        let store = store()
        store.toggleStatusFilter(.blocked)
        store.toggleProjectFilter("a")
        expect(store.page.rowIDs == ["m1", "w2"], "both must hold, got \(store.page.rowIDs)")
        store.toggleProjectFilter("a")
        expect(store.page.rowIDs == ["m1", "w2", "m2", "w4", "m3"], "dropping the project filter leaves the status one, got \(store.page.rowIDs)")
    }

    private static func chipsShowOnlyForFiltersThatAreSet() {
        let store = store(projects: [project("a", color: "orange"), project("b", color: "green")])
        expect(store.filterChips.isEmpty, "no filter, no chip")
        store.toggleStatusFilter(.idle)
        store.toggleStatusFilter(.blocked)
        expect(store.filterChips.map(\.label) == ["Status:"] && store.filterChips[0].values.map(\.text) == ["Blocked", "Idle"], "a status chip names the statuses in the Status section's order, got \(store.filterChips)")
        expect(store.filterChips[0].values.map(\.tint) == [.status(.blocked), .status(.idle)], "each value takes its status's colour")
        store.toggleProjectFilter("b")
        store.toggleProjectFilter("a")
        expect(store.filterChips.map(\.label) == ["Project:", "Status:"], "Project leads")
        expect(store.filterChips[0].values == [
            DashboardFilterChip.Value(text: "A", tint: .display("orange")), DashboardFilterChip.Value(text: "B", tint: .display("green")),
        ], "projects in the sidebar's order, each in its colour, got \(store.filterChips[0].values)")
    }

    private static func spaceOnAStatusRowTogglesAndReturnDoesNothing() {
        let store = store()
        store.navigator.open(attachedSessionID: nil)
        store.navigator.focus(.sidebar)
        for _ in 0..<2 { _ = store.handle(key("j")) }
        expect(store.navigator.sidebarCursor == .status(.blocked), "the cursor walks onto the Status rows, got \(String(describing: store.navigator.sidebarCursor))")
        expect(store.handle(key(nil, keyCode: 36)) == .none && store.statusFilter.isEmpty, "Return on a status does nothing")
        expect(store.handle(key(" ")) == .none && store.statusFilter == [.blocked], "Space adds it")
        _ = store.handle(key("j"))
        expect(store.handle(key(" ")) == .none && store.statusFilter == [.blocked, .working], "Space on another adds it too")
        _ = store.handle(key("k"))
        expect(store.handle(key(" ")) == .none && store.statusFilter == [.working], "and Space on a ticked one takes it out")
        store.navigator.update(sidebar: [.project("a"), .attention("m1")])
        store.navigator.focus(.sidebar)
        _ = store.handle(key("j"))
        expect(store.handle(key(" ")) == .none && store.statusFilter == [.working], "Space elsewhere in the sidebar leaves the status filter alone")
    }

    private static func clicksToggleAStatusAndEscClearsBothFilters() {
        let store = store()
        expect(store.clickSidebar(.status(.done), count: 1) == .none && store.statusFilter == [.done], "a click ticks a status")
        expect(store.navigator.area == .sidebar && store.navigator.sidebarCursor == .status(.done), "and puts the keys and the cursor on it")
        expect(store.clickSidebar(.status(.done), count: 1) == .none && store.statusFilter.isEmpty && store.page.rowIDs.count == 7, "a click on a ticked one clears it, and the whole list is back")
        _ = store.clickSidebar(.status(.done), count: 1)
        store.toggleProjectFilter("a")
        expect(store.handle(key(nil, keyCode: 53)) == .none && store.statusFilter.isEmpty && store.projectFilter.isEmpty, "Esc with the keys on the sidebar clears both filters and stays on the page")
        expect(store.handle(key(nil, keyCode: 53)) == .leave, "and the next Esc leaves the page")
        store.toggleStatusFilter(.idle)
        store.navigator.focus(.sidebar)
        expect(store.handle(key(nil, keyCode: 53)) == .none && store.statusFilter.isEmpty, "a status filter alone is cleared by Esc as well")
    }

    private static func chipClearsEmptyOneFilterEach() {
        let store = store()
        store.toggleProjectFilter("a")
        store.toggleStatusFilter(.blocked)
        store.clearStatusFilter()
        expect(store.statusFilter.isEmpty && store.projectFilter == ["a"] && store.filterChips.map(\.kind) == [.project], "the status chip's x clears the whole status filter only")
        store.clearProjectFilter()
        expect(store.filterChips.isEmpty && store.page.rowIDs.count == 7, "the project chip's x clears the project filter, and only the funnel is left")
    }

    private static func aHiddenSidebarClearsTheStatusFilterToo() {
        let store = store()
        store.toggleStatusFilter(.done)
        store.setSidebarShown(false)
        expect(store.statusFilter.isEmpty && store.page.rowIDs.count == 7, "a hidden sidebar clears it, so the list is never filtered invisibly")
        store.toggleStatusFilter(.done)
        expect(store.statusFilter.isEmpty, "and picks nothing")
    }

    private static func attentionListsNeedsInputAndErrorMasters() {
        let sessions = [
            session("low", state: "working"), session("err", state: "error"), session("in", state: "needs-input"), session("blk", state: "blocked"),
            session("w", role: "worker", state: "error", parent: "err"),
        ]
        var withHealth = sessions
        withHealth[0].healthScore = 0.1
        let items = NeedsYou.items(sessions: withHealth)
        expect(items.map(\.sessionID) == ["blk", "in", "err", "low"], "blocked, needing input, error, then low health; workers never; got \(items.map(\.sessionID))")
        expect(items.map(\.kind) == [.blocked, .needsInput, .error, .lowHealth], "each with its own kind")
        let sidebar = DashboardSidebar.make(projects: [], sessions: withHealth, needsYou: items)
        expect(sidebar.attention.map(\.tag) == ["Blocked", "Needs Input", "Error", "Low Health"], "labelled as the existing rows are, got \(sidebar.attention.map(\.tag))")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardStatusFilterTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
