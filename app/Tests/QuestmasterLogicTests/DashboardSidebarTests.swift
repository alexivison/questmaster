import Foundation
import Observation
import QuestmasterCore
import Testing

/// On the main actor: a `DashboardStore` rebuilds on the main queue, and a test holds that queue until it is done.
@MainActor
struct DashboardSidebarTests {
    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private static func session(
        _ id: String, project: String = "", title: String? = nil, role: String = "master", state: String = "idle", lifecycle: String = "active",
        score: Double? = nil
    ) -> TrackerSession {
        var session = TrackerSession(
            id: id, title: title ?? id, repoIdentity: project, repoName: "A", sessionClass: "rogue", agent: "claude", role: role, state: state,
            parentID: role == "worker" ? "m" : "", elapsedSince: t0, healthScore: score
        )
        session.lifecycle = lifecycle
        return session
    }

    private static let statusStops: [DashboardSidebarStop] = DashboardStatusBucket.allCases.map { .status($0) }
    /// A session in every status, so the Status section lists all four rows (a status with none has no row).
    private static let statusCounts: [DashboardStatusBucket: Int] = Dictionary(uniqueKeysWithValues: DashboardStatusBucket.allCases.map { ($0, 1) })

    nonisolated private static func project(_ id: String, color: String = "green") -> TrackerProject {
        TrackerProject(id: id, name: id.uppercased(), path: "/p/\(id)", color: color)
    }

    private static func make(_ projects: [TrackerProject], _ sessions: [TrackerSession]) -> DashboardSidebar {
        DashboardSidebar.make(projects: projects, sessions: sessions, needsYou: NeedsYou.items(sessions: sessions), statusCounts: statusCounts)
    }

    private static func key(_ character: String?, _ modifiers: Set<Keymap.Modifier> = [], keyCode: UInt16 = 0) -> Keymap.KeyPress {
        Keymap.KeyPress(keyCode: keyCode, character: character, modifiers: modifiers)
    }

    private static func navRows(_ ids: [String]) -> [DashboardNavRow] {
        ids.map { DashboardNavRow(id: $0, isMaster: true, groupID: $0) }
    }

    /// A navigator on a page of the masters `ids` with a sidebar of projects `a` and `b` and the Attention rows `attention`.
    private static func navigator(_ ids: [String] = ["m1", "m2"], attention: [String] = ["m2"]) -> DashboardNavigator {
        let nav = DashboardNavigator()
        nav.update(rows: navRows(ids), attachedSessionID: nil)
        nav.update(sidebar: [.project("a"), .project("b")] + attention.map { .attention($0) })
        nav.open(attachedSessionID: nil)
        return nav
    }

    @Test static func projectsKeepSettingsOrderAndCountLiveMasters() {
        let sessions = [
            session("m1", project: "b"), session("m2", project: "b"), session("dead", project: "b", state: "stopped", lifecycle: "stopped"),
            session("w1", project: "b", role: "worker"), session("m3", project: "a"), session("loose"),
        ]
        let sidebar = make([project("b", color: "orange"), project("a"), project("empty")], sessions)
        expect(sidebar.projects.map(\.id) == ["b", "a"], "projects keep the order they were given (Settings'), and one with no live master is left out, got \(sidebar.projects.map(\.id))")
        expect(sidebar.projects.map(\.masterCount) == [2, 1], "the count is live masters only: no workers, stopped masters or unlisted sessions, got \(sidebar.projects.map(\.masterCount))")
        expect(sidebar.projects.first?.color == "orange" && sidebar.projects.first?.name == "B", "a row carries its project's name and colour")
        expect(make([], sessions).projects.isEmpty, "no listed projects, no rows")
        expect(sidebar.showsProjects, "projects with sessions show the section")
        let stopped = make([project("a"), project("b")], [session("dead", project: "a", state: "stopped", lifecycle: "stopped"), session("w", project: "b", role: "worker")])
        expect(stopped.projects.isEmpty && !stopped.showsProjects, "no project holds a live master: no rows, and the section is left out, header and all")
    }

    @Test static func anEmptyAttentionSectionIsLeftOut() {
        let calm = make([project("a")], [session("ok", project: "a", score: 0.9)])
        expect(calm.attention.isEmpty && !calm.showsAttention, "with nothing needing the user the Attention section is left out, header and all")
        let blocked = make([project("a")], [session("b", project: "a", state: "blocked", score: 0.9)])
        expect(blocked.showsAttention, "one master needing the user shows the section")
    }

    @Test static func attentionRowsCarryTheItemsReasonAndTheirMastersTitle() {
        let sessions = [
            session("b", title: "Blocked One", state: "blocked", score: 0.1), session("l", title: "Low One", score: 0.05), session("ok", score: 0.9),
            session("w", role: "worker", state: "blocked"),
        ]
        let sidebar = make([], sessions)
        expect(sidebar.attention.map(\.id) == ["b", "l"], "Attention is the Needs You list in its order, got \(sidebar.attention.map(\.id))")
        expect(sidebar.attention.map(\.tag) == ["Blocked", "Low Health"], "a blocked and low master shows one item, as Blocked; got \(sidebar.attention.map(\.tag))")
        expect(sidebar.attention.map(\.title) == ["Blocked One", "Low One"], "rows carry the master's title")
        expect(sidebar.attention.allSatisfy { $0.portrait == .master(.rogue) }, "and its class portrait")
        expect(make([], [session("b", title: "", state: "blocked")]).attention.first?.title == "b", "an untitled master shows its id")
        expect(sidebar.stops == statusStops + [.attention("b"), .attention("l")], "the keys walk the projects, the statuses, then the Attention rows")
        expect(make([project("a")], sessions + [session("pm", project: "a")]).stops == [.project("a")] + statusStops + [.attention("b"), .attention("l")], "projects first")
    }

    private static func quest(
        _ id: String, _ content: String? = nil, project: String = "", size: String = "", types: [String] = [], created: String = "2026-12-01T10:00:00Z"
    ) -> QuestItem {
        QuestItem(id: id, content: content ?? "Title \(id)", types: types, size: size, projectID: project, createdAt: created)
    }

    private static let now: Date = {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 11; parts.hour = 10
        parts.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: parts) ?? Date()
    }()

    private static func unratedQuests(_ quests: [QuestItem], projects: [TrackerProject] = [project("a", color: "orange")], filter: Set<String> = []) -> DashboardSidebar {
        DashboardSidebar.make(projects: projects, sessions: [], needsYou: [], quests: quests, projectFilter: filter, statusCounts: statusCounts, now: now)
    }

    @Test static func unratedQuestsAreTheOldestWithNeitherSizeNorTypeUpToTen() {
        let quests = [
            quest("new", "# New one\nbody", project: "a", created: "2026-12-10T10:00:00Z"),
            quest("old", "Old one", project: "a", created: "2026-12-01T10:00:00Z"),
            quest("sized", size: "S"), quest("typed", types: ["bug"]), quest("both", size: "M", types: ["feature"]),
            quest("loose", "No project", created: "2026-12-06T10:00:00Z"),
        ]
        let sidebar = unratedQuests(quests)
        expect(sidebar.unrated.map(\.id) == ["old", "loose", "new"], "a quest with a size or a type is rated; the rest are oldest first, got \(sidebar.unrated.map(\.id))")
        expect(sidebar.unrated.map(\.title) == ["Old one", "No project", "New one"], "the title is the Quest Log's: the first line without its #, got \(sidebar.unrated.map(\.title))")
        expect(sidebar.unrated.map(\.color) == ["orange", "", "orange"], "the bar takes the project's colour; no project or an unlisted one has none, got \(sidebar.unrated.map(\.color))")
        expect(sidebar.unrated.map(\.age) == ["1w", "5d", "1d"], "each row carries its age in the short form, got \(sidebar.unrated.map(\.age))")
        expect(sidebar.unratedTotal == 3 && sidebar.showsUnrated, "the count is the total")
        expect(unratedQuests([quest("x", project: "elsewhere")]).unrated.first?.color == "", "a project the sidebar does not list has no colour")
        let many = (0..<14).map { quest(String(format: "q%02d", $0), created: String(format: "2026-12-%02dT10:00:00Z", $0 + 1)) }
        let capped = unratedQuests(many)
        expect(capped.unrated.count == DashboardSidebar.unratedLimit && capped.unrated.first?.id == "q00" && capped.unrated.last?.id == "q09", "at most ten rows, the oldest, got \(capped.unrated.map(\.id))")
        expect(capped.unratedTotal == 14, "the header counts them all, got \(capped.unratedTotal)")
        expect(capped.stops == statusStops + capped.unrated.map { .quest($0.id) }, "with no project holding a session the keys walk the statuses and the quests")
        let tie = unratedQuests([quest("b", created: "2026-12-01T10:00:00Z"), quest("a", created: "2026-12-01T10:00:00Z")])
        expect(tie.unrated.map(\.id) == ["a", "b"], "equal times fall back to the id")
        expect(unratedQuests([quest("n", created: "garbage")]).unrated.first?.age == "", "an unreadable creation time has no age")
    }

    @Test static func theUnratedSectionIsLeftOutWhenThereIsNone() {
        expect(!unratedQuests([]).showsUnrated, "no quests, no section, header and all")
        expect(!unratedQuests([quest("s", size: "L"), quest("t", types: ["bug"])]).showsUnrated, "only rated quests, no section")
        expect(unratedQuests([quest("u")]).showsUnrated, "one unrated quest shows it")
    }

    @Test static func questAgesUseOneShortUnit() {
        func age(_ seconds: Double) -> String { DashboardQuestAge.label(since: now.addingTimeInterval(-seconds), now: now) }
        expect(age(30) == "0m" && age(5 * 60) == "5m" && age(3 * 3600) == "3h" && age(26 * 3600) == "1d", "minutes, hours, days")
        expect(age(6 * 86400) == "6d" && age(7 * 86400) == "1w" && age(20 * 86400) == "2w", "a week from seven days")
        expect(DashboardQuestAge.label(since: now.addingTimeInterval(60), now: now) == "0m", "a time ahead of now is 0m")
    }

    @Test static func keysAndClicksOnUnratedQuestsOpenTheQuestLog() {
        let nav = DashboardNavigator()
        nav.update(rows: navRows(["m1"]), attachedSessionID: nil)
        nav.update(sidebar: [.project("a"), .attention("m1"), .quest("q1"), .quest("q2")])
        nav.open(attachedSessionID: nil)
        nav.focus(.sidebar)
        _ = nav.handle(key("G"))
        expect(nav.sidebarCursor == .quest("q2"), "G reaches the last quest row")
        _ = nav.handle(key("j"))
        expect(nav.sidebarCursor == .project("a"), "j wraps from the last quest to the first project")
        _ = nav.handle(key("k"))
        _ = nav.handle(key("k"))
        expect(nav.sidebarCursor == .quest("q1"), "k walks back through the quests")
        expect(nav.handle(key(nil, keyCode: 36)) == .editQuest("q1"), "Return opens the quest's edit form")
        expect(nav.handle(key(nil, keyCode: 76)) == .editQuest("q1"), "the keypad's Enter too")
        expect(nav.handle(key(" ")) == .none, "Space on a quest row does nothing")
        nav.focus(.sessions)
        expect(nav.clickSidebar(.quest("q2"), count: 1) == .editQuest("q2"), "a click opens it")
        expect(nav.sidebarCursor == .quest("q2") && nav.area == .sidebar, "and puts the cursor on its row")
        expect(nav.clickSidebar(.quest("gone"), count: 1) == .none, "a quest the sidebar does not list does nothing")
    }

    @Test static func unratedQuestsFollowTheProjectFilter() {
        let store = DashboardStore()
        let quests = [quest("qa", project: "a", created: "2026-12-01T10:00:00Z"), quest("qb", project: "b", created: "2026-12-02T10:00:00Z"), quest("qn", created: "2026-12-03T10:00:00Z")]
        _ = store.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: [session("m1", project: "a"), session("m2", project: "b")])], projects: [project("a"), project("b")], quests: quests, isVisible: true)
        expect(store.sidebar.unrated.map(\.id) == ["qa", "qb", "qn"] && store.sidebar.unratedTotal == 3, "unfiltered, every project's unrated quests, got \(store.sidebar.unrated.map(\.id))")
        store.toggleProjectFilter("b")
        expect(store.sidebar.unrated.map(\.id) == ["qb"] && store.sidebar.unratedTotal == 1, "a filtered list shows that project's unrated quests only, count included, got \(store.sidebar.unrated.map(\.id))")
        _ = store.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: [session("m1", project: "a"), session("m2", project: "b")])], projects: [project("a"), project("b")], quests: quests, isVisible: true)
        expect(store.sidebar.unrated.map(\.id) == ["qb"], "a sync keeps the filter's quests")
        store.navigator.focus(.sidebar)
        store.navigator.update(sidebar: store.sidebar.stops)
        store.toggleProjectFilter("a")
        expect(store.sidebar.unrated.map(\.id) == ["qa", "qb"] && store.sidebar.unratedTotal == 2, "another project adds its quests: the union, oldest first, got \(store.sidebar.unrated.map(\.id))")
        store.toggleProjectFilter("b")
        expect(store.sidebar.unrated.map(\.id) == ["qa"], "toggling one off leaves the other's")
        store.toggleProjectFilter("b")
        store.clearProjectFilter()
        expect(store.sidebar.unrated.count == 3, "clearing the filter brings the others back")
        store.toggleProjectFilter("b")
        _ = store.sync(repos: [], projects: [project("a"), project("b")], quests: [quest("qb", project: "b", size: "S")], isVisible: true)
        expect(!store.sidebar.showsUnrated, "a quest that gets rated leaves the section, which then draws nothing")
    }

    @Test static func keysWalkProjectsThenAttentionAndWrap() {
        let nav = navigator()
        expect(nav.area == .sessions && nav.sidebarCursor == .project("a"), "the page opens on the list; the sidebar's cursor waits on its first stop")
        nav.focus(.sidebar)
        expect(nav.hasKeys(.sidebar, modalDrawn: false) && !nav.hasKeys(.sessions, modalDrawn: false), "the sidebar takes the keys")
        expect(!nav.hasKeys(.sidebar, modalDrawn: true), "a modal takes them from it")
        _ = nav.handle(key("j"))
        expect(nav.sidebarCursor == .project("b"), "j moves down the projects")
        _ = nav.handle(key("j"))
        expect(nav.sidebarCursor == .attention("m2"), "and on into Attention")
        _ = nav.handle(key("j"))
        expect(nav.sidebarCursor == .project("a"), "past the last it wraps, as the list's j does")
        _ = nav.handle(key("k"))
        expect(nav.sidebarCursor == .attention("m2"), "k wraps back")
        _ = nav.handle(key("g"))
        _ = nav.handle(key("g"))
        expect(nav.sidebarCursor == .project("a"), "gg goes to the first stop")
        _ = nav.handle(key("G"))
        expect(nav.sidebarCursor == .attention("m2"), "G to the last")
        _ = nav.handle(key(nil, keyCode: 125))
        expect(nav.sidebarCursor == .project("a"), "the down arrow is j")
        expect(nav.cursorID == "m1" && nav.area == .sidebar, "the list's cursor does not move")
        expect(nav.handle(key("x")) == .none && nav.handle(key("i")) == .none && nav.area == .sidebar, "any other key is taken and does nothing, i included: there is no session to write to")
        expect(nav.handle(key(nil, keyCode: 53)) == .cancel && nav.area == .sidebar, "Esc is the store's cancel, and the keys stay on the sidebar")
    }

    @Test static func spaceTogglesAProjectAndReturnJumpsToAnAttentionMaster() {
        let nav = navigator()
        nav.focus(.sidebar)
        expect(nav.handle(key(" ")) == .toggleProjectFilter("a"), "Space on a project filters the list to it (or clears the filter)")
        expect(nav.handle(key(nil, keyCode: 36)) == .none, "Return on a project does nothing")
        expect(nav.handle(key(nil, keyCode: 76)) == .none, "the keypad's Enter too")
        _ = nav.handle(key("j"))
        _ = nav.handle(key("j"))
        expect(nav.handle(key(" ")) == .none, "Space on an Attention row does nothing")
        expect(nav.handle(key(nil, keyCode: 36)) == .jump("m2"), "Return on an Attention row jumps to its master, as Return on a list row does")
        expect(nav.cursorID == "m1", "and moves no list cursor itself")
        let gone = navigator(["m1"], attention: ["elsewhere"])
        gone.focus(.sidebar)
        _ = gone.handle(key("G"))
        expect(gone.handle(key(nil, keyCode: 36)) == .none, "an Attention master the list does not show has nothing to jump to")
    }

    @Test static func lSelectsAnAttentionMasterAndMovesToTheList() {
        let nav = navigator(["m1", "m2", "m3"], attention: ["m3"])
        nav.focus(.sidebar)
        nav.moveArea(.right)
        expect(nav.area == .sessions && nav.cursorID == "m1", "⇧⌘L from a project goes to the list and leaves its cursor")
        nav.focus(.sidebar)
        _ = nav.handle(key("G"))
        nav.moveArea(.right)
        expect(nav.area == .sessions && nav.cursorID == "m3" && nav.shownID == "m3", "⇧⌘L from an Attention row selects its master in the list and shows it in the pane, and moves there")
        expect(nav.sidebarCursor == .attention("m3"), "the sidebar remembers where it was")
    }

    @Test static func hAndLChainThroughTheSidebar() {
        let nav = navigator()
        expect(nav.handle(key("h")) == .none && nav.area == .sessions, "h on a master does not cross to the sidebar")
        nav.moveArea(.left)
        expect(nav.area == .sidebar, "⇧⌘H goes there")
        expect(nav.handle(key("h")) == .none && nav.area == .sidebar, "h on the sidebar does nothing")
        _ = nav.handle(key("j"))
        expect(nav.handle(key("l")) == .none && nav.area == .sidebar, "l on the sidebar does nothing either")
        expect(nav.handle(key(nil, keyCode: 124)) == .none && nav.area == .sidebar, "nor does the right arrow")
        nav.moveArea(.right)
        expect(nav.area == .sessions, "⇧⌘L goes back to the list")
        nav.moveArea(.left)
        expect(nav.sidebarCursor == .project("b"), "⇧⌘H returns to the stop the cursor left")
        let bare = DashboardNavigator()
        bare.update(rows: navRows(["m1"]), attachedSessionID: nil)
        bare.open(attachedSessionID: nil)
        _ = bare.handle(key("h"))
        expect(bare.area == .sessions, "with nothing in the sidebar h stays on the list")
        bare.focus(.sidebar)
        expect(bare.area == .sessions, "and nothing sends the keys there")
    }

    @Test static func areaChordsStepOneAreaAtATime() {
        let nav = navigator()
        nav.moveArea(.left)
        expect(nav.area == .sidebar, "⇧⌘H from the list steps to the sidebar")
        nav.moveArea(.left)
        expect(nav.area == .sidebar, "and stays there at the end")
        nav.moveArea(.right)
        expect(nav.area == .sessions, "⇧⌘L steps back to the list")
        nav.focus(.detail)
        expect(nav.area == .detail, "the pane takes the keys by focus, not by ⇧⌘L")
        nav.moveArea(.right)
        expect(nav.area == .detail, "⇧⌘L in the pane stays there")
        nav.moveArea(.left)
        expect(nav.area == .sessions, "⇧⌘H from the pane goes to the list, as before")
        nav.focus(.sidebar)
        nav.moveMaster(.down)
        expect(nav.area == .sidebar && nav.cursorID == "m2", "⇧⌘J steps the masters from the sidebar and the sidebar keeps the keys")
        nav.enterCompose()
        nav.moveArea(.left)
        expect(nav.area == .sessions, "from the message field ⇧⌘H goes to the list")
    }

    @Test static func clicksOpenAProjectAndSelectOrJumpToAMaster() {
        let nav = navigator(["m1", "m2"], attention: ["m2"])
        expect(nav.clickSidebar(.project("b"), count: 1) == .toggleProjectFilter("b"), "a click on a project filters the list to it")
        expect(nav.sidebarCursor == .project("b") && nav.area == .sidebar, "and puts the sidebar's cursor on it")
        expect(nav.clickSidebar(.project("b"), count: 2) == .none, "the second click of a double click does not open it again")
        expect(nav.clickSidebar(.project("zzz"), count: 1) == .none, "a project the sidebar does not list does nothing")
        expect(nav.clickSidebar(.attention("m2"), count: 1) == .none, "a click on an Attention row selects")
        expect(nav.cursorID == "m2" && nav.area == .sessions, "the master's row in the list (and so the pane) and the list takes the keys, as a click on the row does")
        expect(nav.clickSidebar(.attention("m2"), count: 2) == .jump("m2"), "the second click of a double click jumps")
        let other = navigator(["m1"], attention: ["m9"])
        expect(other.clickSidebar(.attention("m9"), count: 1) == .none && other.cursorID == "m1", "a master the list does not show is left alone")
    }

    /// A click on an Attention row moves the cursor into the master's group, so the whole group comes into view, not only the master's row.
    @Test static func anAttentionClickRevealsTheMastersWholeGroup() {
        let nav = navigator(["m1", "m2"], attention: ["m2"])
        nav.update(rows: [
            DashboardNavRow(id: "m1", isMaster: true, groupID: "m1"), DashboardNavRow(id: "w1", isMaster: false, groupID: "m1"),
            DashboardNavRow(id: "m2", isMaster: true, groupID: "m2"), DashboardNavRow(id: "w2", isMaster: false, groupID: "m2"),
            DashboardNavRow(id: "w3", isMaster: false, groupID: "m2"),
        ], attachedSessionID: nil)
        var intents: [DashboardScrollIntent] = []
        nav.onScrollAnchor = { intents.append($0) }
        _ = nav.clickSidebar(.attention("m2"), count: 1)
        let expected: [DashboardScrollIntent] = [.revealGroup(first: "m2", last: "w3")]
        expect(intents == expected, "the click reveals the master's group down to its last worker, got \(intents)")
        expect(nav.cursorID == "m2" && nav.area == .sessions, "and the sessions list takes the keys")
        expect(nav.clickSidebar(.attention("m2"), count: 2) == .jump("m2"), "a double click still jumps")
    }

    @Test static func theCursorSurvivesUpdatesAndLandsAgain() {
        let nav = navigator()
        nav.focus(.sidebar)
        _ = nav.handle(key("j"))
        nav.update(sidebar: [.project("a"), .project("b"), .project("c"), .attention("m2")])
        expect(nav.sidebarCursor == .project("b"), "an update keeps the cursor on its stop while it is listed")
        nav.update(sidebar: [.project("a"), .attention("m2")])
        expect(nav.sidebarCursor == .project("a"), "and lands on the first when the stop is gone")
        nav.update(sidebar: [])
        expect(nav.sidebarCursor == nil && nav.area == .sessions, "with no stops the keys leave the sidebar")
    }

    /// A visible store over two projects: `a` holds master m1 with worker w1, `b` holds m2 and the blocked m3.
    private static func filterStore(attached: String? = nil) -> DashboardStore {
        let store = DashboardStore()
        syncFilterStore(store, attached: attached)
        return store
    }

    private static func syncFilterStore(_ store: DashboardStore, projects: [TrackerProject] = [project("a"), project("b")], attached: String? = nil) {
        let sessions = [
            session("m1", project: "a", state: "working"), session("w1", project: "a", role: "worker", state: "working"),
            session("m2", project: "b", state: "done"), session("m3", project: "b", state: "blocked"),
        ]
        var workers = sessions
        workers[1].parentID = "m1"
        _ = store.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: workers)], projects: projects, isVisible: true, attachedSessionID: attached)
    }

    private static func listed(_ store: DashboardStore) -> [String] { store.page.rowIDs }

    @Test static func aProjectRowFiltersTheListAndItsSummary() {
        let store = filterStore()
        expect(listed(store) == ["m1", "w1", "m2", "m3"] && store.projectFilter.isEmpty, "no filter lists every project's sessions, got \(listed(store))")
        expect(store.page.summary.totalLabel == "4 sessions", "the summary counts them all, got \(store.page.summary.totalLabel)")
        store.toggleProjectFilter("a")
        expect(store.projectFilter == ["a"] && listed(store) == ["m1", "w1"], "a project's masters and their workers, got \(listed(store))")
        expect(store.page.summary.totalLabel == "2 sessions", "the summary counts the filtered list, got \(store.page.summary.totalLabel)")
        store.toggleProjectFilter("b")
        expect(store.projectFilter == ["a", "b"] && listed(store) == ["m1", "w1", "m2", "m3"], "picking another adds it, got \(listed(store))")
        expect(store.page.summary.totalLabel == "4 sessions", "the summary counts both, got \(store.page.summary.totalLabel)")
        store.toggleProjectFilter("a")
        expect(store.projectFilter == ["b"] && listed(store) == ["m2", "m3"], "toggling the first off leaves the other, got \(listed(store))")
        store.toggleProjectFilter("nowhere")
        expect(store.projectFilter == ["b"], "a project the sidebar does not list cannot be picked")
        store.toggleProjectFilter("b")
        expect(store.projectFilter.isEmpty && listed(store) == ["m1", "w1", "m2", "m3"], "removing the last project clears the filter, got \(listed(store))")
        expect(DashboardLook.sidebarRow(isActive: true, isCursor: false, areaFocused: true) == .selected, "the active row is the lasting selection: fill and bold")
        expect(DashboardLook.sidebarRow(isActive: true, isCursor: true, areaFocused: false) == .selected, "and keeps it when the keys are elsewhere")
        expect(DashboardLook.sidebarRow(isActive: false, isCursor: true, areaFocused: true) == .shellCursor, "another row shows the cursor as an outline, as a shell row does")
        expect(DashboardLook.sidebarRow(isActive: true, isCursor: true, areaFocused: true) == .shellSelectedCursor, "the cursor on the active row shows both")
        expect(DashboardLook.sidebarRow(isActive: false, isCursor: true, areaFocused: false) == .shellRest, "the cursor shows only while the sidebar has the keys")
        expect(RowLook.shellCursor.fill == nil && RowLook.shellCursor.outline == .controlBorder && !RowLook.shellCursor.bold, "the outline look has no fill and no bold")
    }

    @Test static func theFilterClearsByTheSameRowByEscAndWhenTheSidebarHides() {
        let store = filterStore()
        store.navigator.focus(.sidebar)
        expect(store.handle(key(nil, keyCode: 36)) == .none && store.projectFilter.isEmpty, "Return on a project does nothing")
        expect(store.handle(key(" ")) == .none && store.projectFilter == ["a"], "Space on the first project filters to it")
        expect(listed(store) == ["m1", "w1"], "and the list follows")
        expect(store.handle(key(" ")) == .none && store.projectFilter.isEmpty && listed(store).count == 4, "Space on the active project clears the filter")
        _ = store.handle(key(" "))
        _ = store.handle(key("j"))
        expect(store.handle(key(" ")) == .none && store.projectFilter == ["a", "b"], "Space on another project adds it")
        expect(store.handle(key(nil, keyCode: 53)) == .none && store.projectFilter.isEmpty, "Esc with the keys on the sidebar clears the whole set and stays on the page")
        expect(store.handle(key(nil, keyCode: 53)) == .none && store.navigator.area == .sidebar, "with none set, Esc does nothing: it never leaves the page")
        expect(store.clickSidebar(.project("b"), count: 1) == .none && store.projectFilter == ["b"], "a click on a project filters too")
        expect(store.clickSidebar(.project("a"), count: 1) == .none && store.projectFilter == ["a", "b"], "and another click adds a project")
        expect(store.clickSidebar(.project("b"), count: 1) == .none && store.projectFilter == ["a"], "clicking an active one takes it out")
        expect(store.clickSidebar(.project("a"), count: 1) == .none && store.projectFilter.isEmpty, "and the last one out clears the filter")
        store.toggleProjectFilter("a")
        store.toggleProjectFilter("b")
        store.setSidebarShown(false)
        expect(store.projectFilter.isEmpty && listed(store).count == 4, "a hidden sidebar clears the filter, so the list is never filtered invisibly")
        store.toggleProjectFilter("a")
        expect(store.projectFilter.isEmpty, "and a hidden sidebar picks nothing")
        store.setSidebarShown(true)
        store.toggleProjectFilter("a")
        store.toggleProjectFilter("b")
        syncFilterStore(store, projects: [project("b")])
        expect(store.projectFilter == ["b"] && listed(store) == ["m2", "m3"], "a project that leaves the list drops out of the filter, got \(listed(store))")
        syncFilterStore(store, projects: [project("a")])
        expect(store.projectFilter.isEmpty && listed(store).count == 4, "and the filter clears when that leaves it empty")
        let empty = DashboardStore()
        _ = empty.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: [session("m", project: "a")])], projects: [project("a"), project("z")], isVisible: true)
        expect(empty.sidebar.projects.map(\.id) == ["a"], "a project with no sessions is not listed")
        empty.toggleProjectFilter("z")
        expect(empty.projectFilter.isEmpty && empty.page.rowIDs == ["m"], "and cannot be picked")
        _ = empty.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: [session("m", project: "a"), session("n", project: "z")])], projects: [project("a"), project("z")], isVisible: true)
        empty.toggleProjectFilter("z")
        expect(empty.projectFilter == ["z"] && empty.page.rowIDs == ["n"], "a project with a session can")
        _ = empty.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: [session("m", project: "a")])], projects: [project("a"), project("z")], isVisible: true)
        expect(empty.projectFilter.isEmpty && empty.page.rowIDs == ["m"], "a project that loses its last session drops out of the filter, and the emptied filter shows everything")
    }

    @Test static func theCursorLandsOnTheFilteredListsFirstRow() {
        let store = filterStore(attached: "m3")
        expect(store.navigator.cursorID == "m3", "the page opens on the attached session's row")
        store.toggleProjectFilter("b")
        expect(store.navigator.cursorID == "m3", "a cursor still in the filtered list stays")
        store.navigator.select("m3")
        store.toggleProjectFilter("a")
        expect(store.navigator.cursorID == "m3", "adding a project keeps a cursor the list still has")
        store.toggleProjectFilter("b")
        expect(store.navigator.cursorID == "m1", "a cursor the filter drops lands on the first row of the filtered list, not the attached session's, got \(store.navigator.cursorID ?? "none")")
        store.navigator.select("w1")
        store.toggleProjectFilter("a")
        expect(store.navigator.cursorID == "w1", "clearing the filter keeps the cursor where it is")
        let rows = store.pane
        expect(rows?.entry.id == "w1", "and the pane shows it")
    }

    @Test static func attentionIsNeverFiltered() {
        let store = filterStore()
        let before = store.sidebar.attention.map(\.id)
        expect(before == ["m3"], "the blocked master is listed, got \(before)")
        store.toggleProjectFilter("a")
        expect(store.sidebar.attention.map(\.id) == ["m3"], "filtering to another project leaves Attention alone")
        expect(store.sidebar.projects.map(\.masterCount) == [1, 2], "and the projects' counts, got \(store.sidebar.projects.map(\.masterCount))")
    }

    @Test static func theSidebarHidesBelowTheMinimumWidth() {
        let minimum = DashboardPageGeometry.minPageWidthWithSidebar
        expect(terminallessPlan(minimum).sidebarShown && terminallessPlan(1962).sidebarShown, "it shows from the minimum up")
        expect(!terminallessPlan(minimum - 1).sidebarShown && !terminallessPlan(1050).sidebarShown, "and hides below it")
        let store = DashboardStore()
        _ = store.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: [session("m", project: "a")])], projects: [project("a")], isVisible: false)
        store.navigator.focus(.sidebar)
        expect(store.navigator.area == .sidebar, "a shown sidebar takes the keys")
        store.setSidebarShown(false)
        expect(store.navigator.area == .sessions, "hiding it takes the keys back to the list")
        store.navigator.focus(.sidebar)
        expect(store.navigator.area == .sessions, "a hidden sidebar has no stops to take the keys")
        _ = store.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: [session("m", project: "a")])], projects: [project("a")], isVisible: false)
        store.navigator.focus(.sidebar)
        expect(store.navigator.area == .sessions, "an update leaves it hidden")
        store.setSidebarShown(true)
        store.navigator.focus(.sidebar)
        expect(store.navigator.area == .sidebar, "showing it again gives the stops back")
    }

    @Test static func theSidebarPreferenceIsWantedUntilTheUserHidesIt() throws {
        let suite = "questmaster.dashboard-sidebar-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        expect(DashboardSidebarPreference.load(in: defaults), "the sidebar is wanted until the user hides it")
        DashboardSidebarPreference.save(false, in: defaults)
        expect(!DashboardSidebarPreference.load(in: defaults), "a hidden sidebar is kept")
        DashboardSidebarPreference.save(true, in: defaults)
        expect(DashboardSidebarPreference.load(in: defaults), "and a shown one")
        expect(DashboardSidebarPreference.hiddenKey == "Questmaster.DashboardSidebarHidden", "under its own key")
    }

    @Test static func theStoreTogglesTheUsersSidebarChoiceAndSavesIt() {
        var saved: [Bool] = []
        let store = DashboardStore(saveSidebarWanted: { saved.append($0) })
        expect(store.sidebarWanted, "a store with no kept choice wants the sidebar")
        store.toggleSidebar()
        expect(!store.sidebarWanted && saved == [false], "a toggle hides it and saves")
        store.toggleSidebar()
        expect(store.sidebarWanted && saved == [false, true], "and another brings it back")
        expect(!DashboardStore(sidebarWanted: false).sidebarWanted, "a store starts from the kept choice")
    }

    @Test static func aPageTooNarrowForTheSidebarKeepsTheUsersChoice() {
        var saved: [Bool] = []
        let store = DashboardStore(saveSidebarWanted: { saved.append($0) })
        store.setSidebarShown(false)
        store.toggleSidebar()
        expect(store.sidebarWanted && saved.isEmpty, "a wanted sidebar with no room is not turned off unseen")
        store.setSidebarShown(true)
        store.toggleSidebar()
        expect(!store.sidebarWanted && saved == [false], "with room again, a toggle hides it")
        store.setSidebarShown(false)
        store.toggleSidebar()
        expect(store.sidebarWanted && saved == [false, true], "a hidden one can be asked for at any width")
    }

    @Test static func theStoreDerivesTheSidebarAndPublishesOnlyChanges() {
        let store = DashboardStore()
        func repos(_ sessions: [TrackerSession]) -> [TrackerRepo] { [TrackerRepo(id: "r", name: "A", sessions: sessions)] }
        expect(store.sidebar.projects.isEmpty && store.sidebar.attention.isEmpty, "nothing to start")
        let blocked = session("m", project: "a", state: "blocked")
        _ = store.sync(repos: repos([blocked]), projects: [project("a")], isVisible: false)
        expect(store.sidebar.projects.map(\.masterCount) == [1] && store.sidebar.attention.map(\.id) == ["m"], "a hidden page already has its sidebar")
        let changes = ObservationCount()
        withObservationTracking({ _ = store.sidebar }, onChange: { changes.value += 1 })
        var chatty = blocked
        chatty.narration = "a new line of narration"
        _ = store.sync(repos: repos([chatty]), projects: [project("a")], isVisible: true)
        expect(changes.value == 0, "an update that changes only what the sidebar does not draw does not publish it")
        _ = store.sync(repos: repos([session("m", project: "a", state: "idle"), session("n", project: "a")]), projects: [project("a")], isVisible: true)
        expect(changes.value == 1 && store.sidebar.projects.first?.masterCount == 2 && store.sidebar.attention.isEmpty, "a new count and a cleared item publish once")
    }
}
