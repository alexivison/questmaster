import Foundation
import QuestmasterCore

struct WorkerLogFilterTests {
    private static let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tokyo
        return calendar
    }

    static func run() {
        defaultShowsEverything()
        actionBoxesAreAlphabetical()
        feedKindsMapToTheActionBoxes()
        summonBoxShowsSummonAndDismissLines()
        guardBlocksFileUnderStatus()
        possessionBoxShowsOnlyTheModeLines()
        thinkingBoxShowsOnlyTheThinkingLines()
        thinkingShowsByDefaultAndIsHiddenByAnyOtherBox()
        statusBoxShowsOrdersReportsAndStatuses()
        actionsAreORedWithinTheSection()
        actionAndWorkerTabAreANDed()
        tickingEveryBoxIsAnOrdinarySelection()
        aWorkerTabShowsOnlyItsLines()
        aNewWorkerShowsUnderAllAndItsOwnTab()
        aGoneWorkerFallsBackToAll()
        selectingAnUnknownWorkerDoesNothing()
        filtersAreKeptPerMaster()
        actionSummaryNamesTheTicksInTheDropdownsOrder()
        clearingTheActionsKeepsTheWorkerTab()
        workersListInTrackerOrder()
        tabsShowFromTwoWorkersOn()
        theSelectionFallsBackToAllWhenTheRowGoesAway()
        tabsMoveAndWrapLikeTheSettingsTabs()
        menuCursorMovesAndClamps()
        keysDriveTheMenu()
        tabKeysSwitchTabsWithTheMenuOpenOrClosed()
        windowTabChordStepsOnlyWhileTheLogShowsItsRow()
        filterKeysResolveOnlyWhatTheMenuStateAllows()
        returnAttachesTheOnlyOrSelectedWorkerOutsideTheMenu()
        sessionKeysActOnTheSelectedWorkerTabOnly()
        aTabMenuActsOnItsOwnLiveWorker()
        aWorkersOwnTabDropsTheNameAndTheLogoFromItsLines()
        returningToTheMasterRestoresItsWorkerTab()
        hiddenThinkingNeverSplitsACastRun()
        shownThinkingAndCastLinesAlternateInOrder()
        ordersStillAbsorbTheirWorkingUnderAStatusFilter()
        aHiddenOtherWorkerLineNoLongerSplitsARunInItsTab()
        aFoldedLineKeepsItsIdAsItsRunGrowsThroughHiddenLines()
        theLineTrimStillCountsHiddenLinesWhenFoldingIgnoresThem()
        hiddenLinesStillCountTowardsTheLineTrim()
        filterChangesAreNeitherAppendsNorArrivals()
        filterHidingEveryLineLeavesNothingToList()
        print("WorkerLogFilterTests: all tests passed")
    }

    // MARK: - Selection rules

    private static func defaultShowsEverything() {
        let (store, _) = openStore(entries: sampleEntries)
        expect(store.lines.count == 5, "an empty filter should show every line, got \(store.lines.count)")
        expect(!narrows(store.filter) && store.filter.actionSummary == nil && store.filter.workerID == nil, "no selection means no filter, no chip and the All tab")
        expect(store.menu == WorkerLogMenu(), "the dropdown starts closed with its cursor on the first row")
    }

    /// Cast = tool calls; Status = status + report + instructions + guard; Summon = summon + dismiss; Message = say + message;
    /// Possession = mode; Thinking = a worker's thinking. The boxes are alphabetical, in the dropdown and so on the chip.
    private static func actionBoxesAreAlphabetical() {
        let titles = WorkerLogAction.allCases.map(\.title)
        expect(titles == ["Cast", "Message", "Possession", "Status", "Summon", "Thinking"], "the boxes should be listed Cast, Message, Possession, Status, Summon, Thinking, got \(titles)")
        expect(titles == titles.sorted(), "and in alphabetical order")
    }

    private static func feedKindsMapToTheActionBoxes() {
        let kinds: [(String, WorkerLogAction)] = [
            ("action", .cast), ("status", .status), ("summon", .summon), ("dismiss", .summon), ("mode", .possession), ("say", .message), ("message", .message), ("report", .status), ("instructions", .status), ("guard", .status), ("thinking", .thinking),
        ]
        for (index, (kind, expected)) in kinds.enumerated() {
            let text = kind == "status" ? "working" : kind == "mode" ? "tui" : "text"
            let (store, _) = openStore(entries: [entry(TimeInterval(index * 60), "w1", kind, text)])
            expect(store.lines.first?.action == expected, "\(kind) should file under \(expected), got \(String(describing: store.lines.first?.action))")
            expect(store.lines.first?.workerID == "w1", "a line should carry its worker id")
        }
    }

    /// A blocked call files under Status: the Status box shows it, and the Cast box, which holds tool calls, does not.
    private static func guardBlocksFileUnderStatus() {
        let entries = sampleEntries + [entry(400, "w1", "guard", "pkill node")]
        let (store, _) = openStore(entries: entries)
        store.toggleAction(at: row(.status))
        expect(
            store.lines.filter { $0.segments.contains { $0.text == "[Guard]" } }.count == 1,
            "Status should show the blocked call, got \(store.lines.map(\.action))"
        )
        store.toggleAction(at: row(.status))
        store.toggleAction(at: row(.cast))
        expect(
            store.lines.count == 1 && store.lines.allSatisfy { $0.action == .cast },
            "Cast alone should hide the blocked call and keep the folded tool calls, got \(store.lines.map(\.action))"
        )
    }

    private static func summonBoxShowsSummonAndDismissLines() {
        let entries = sampleEntries + [entry(300, "w1", "summon", "Explore"), entry(360, "w1", "dismiss", "Explore")]
        let (store, _) = openStore(entries: entries)
        store.toggleAction(at: row(.summon))
        expect(store.lines.map(\.action) == [.summon, .summon], "Summon alone should show the summon and the dismiss line, got \(store.lines.map(\.action))")
        expect(store.filter.actionSummary == "Summon", "and name itself on the chip, got \(String(describing: store.filter.actionSummary))")
    }

    /// A worker's switch between headless and a TUI has its own box, apart from the sub-agents' Summon box: Possession
    /// shows the mode lines and only them, any other box hides them, and the worker tab narrows them like every other line.
    private static func possessionBoxShowsOnlyTheModeLines() {
        let entries = sampleEntries + [
            entry(300, "w1", "mode", "tui"),
            entry(360, "w2", "mode", "headless"),
            entry(420, "w1", "summon", "Explore"),
        ]
        let (store, _) = openStore(entries: entries)
        store.toggleAction(at: row(.possession))
        expect(store.lines.map(\.action) == [.possession, .possession], "Possession alone should show the two mode lines and not the summon line, got \(store.lines.map(\.action))")
        expect(store.filter.actionSummary == "Possession", "and name itself on the chip, got \(String(describing: store.filter.actionSummary))")
        store.selectWorker("w2")
        expect(store.lines.map(\.workerID) == ["w2"], "Worker Two's tab should show only its own mode line, got \(store.lines.map(\.workerID))")
        store.selectWorker(nil)
        store.toggleAction(at: row(.possession))
        store.toggleAction(at: row(.summon))
        expect(store.lines.map(\.action) == [.summon], "Summon alone should show the summon line and not the mode lines, got \(store.lines.map(\.action))")
        store.toggleAction(at: row(.summon))
        expect(store.lines.contains { $0.action == .possession }, "with no tick the mode lines show with every other line")
    }

    /// A worker's thinking has its own box, apart from Message (what it says): Thinking shows the thinking lines and only
    /// them, as plain muted text with no verb or tag, and the worker tab narrows them like every other line.
    private static func thinkingBoxShowsOnlyTheThinkingLines() {
        let entries = sampleEntries + [
            entry(300, "w1", "thinking", "The test failed on the second case."),
            entry(360, "w2", "thinking", "Reading the diff first."),
            entry(420, "w1", "say", "Reading the failing test."),
        ]
        let (store, _) = openStore(entries: entries)
        store.toggleAction(at: row(.thinking))
        expect(store.lines.map(\.action) == [.thinking, .thinking], "Thinking alone should show the two thinking lines and not the say line, got \(store.lines.map(\.action))")
        expect(store.filter.actionSummary == "Thinking", "and name itself on the chip, got \(String(describing: store.filter.actionSummary))")
        expect(
            store.lines[0].segments == [WorkerChatSegment("Worker One:", .name), WorkerChatSegment(" The test failed on the second case.", .thinking)],
            "a thinking line should be the name and the text in thinking style, with no verb or tag, got \(store.lines[0].segments)"
        )
        store.selectWorker("w2")
        expect(store.lines.map(\.workerID) == ["w2"], "Worker Two's tab should show only its own thinking line, got \(store.lines.map(\.workerID))")
        store.selectWorker(nil)
        store.toggleAction(at: row(.thinking))
        store.toggleAction(at: row(.message))
        expect(store.lines.map(\.action) == [.message, .message], "Message alone should not show the thinking lines, got \(store.lines.map(\.action))")
        store.toggleAction(at: row(.thinking))
        expect(store.lines.contains { $0.action == .thinking } && store.lines.contains { $0.action == .message }, "Message and Thinking together should show both")
    }

    /// With no box ticked the log shows everything, thinking included; a tick on any other box leaves it out.
    private static func thinkingShowsByDefaultAndIsHiddenByAnyOtherBox() {
        let entries = sampleEntries + [entry(300, "w1", "thinking", "The test failed on the second case.")]
        let (store, _) = openStore(entries: entries)
        expect(store.lines.count == 6 && store.lines.contains { $0.action == .thinking }, "an empty filter should show the thinking line with every other line, got \(store.lines.map(\.action))")
        expect(!narrows(store.filter), "and the default is no filter")
        for other in WorkerLogAction.allCases where other != .thinking {
            store.clearActions()
            store.toggleAction(at: row(other))
            expect(store.lines.allSatisfy { $0.action != .thinking }, "\(other) alone should leave the thinking line out, got \(store.lines.map(\.action))")
        }
    }

    /// Status is the one box for status lines, the orders a worker receives and the reports it sends: it shows all three and
    /// nothing else, and an orders line that absorbed its Working status is still one Status line. Worker One's Cast between
    /// its orders and its Working is hidden, so it no longer keeps them apart.
    private static func statusBoxShowsOrdersReportsAndStatuses() {
        let entries = [
            entry(0, "w1", "instructions", "Write the migration first."),
            entry(1, "w1", "action", "Bash"),
            entry(2, "w1", "status", "working"),
            entry(3, "w1", "say", "on it"),
            entry(4, "w1", "report", "Migration written."),
            entry(5, "w2", "instructions", "Review it."),
            entry(6, "w2", "status", "working"),
            entry(7, "w2", "status", "done"),
        ]
        let (store, _) = openStore(entries: entries)
        expect(store.lines.count == 7, "the orders and Working of Worker Two should fold into one line, got \(store.lines.count)")
        store.toggleAction(at: row(.status))
        expect(store.lines.allSatisfy { $0.action == .status }, "Status alone should show only Status lines, got \(store.lines.map(\.action))")
        let tails = store.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        expect(
            tails == [
                " Received [Scroll of Orders]",
                " Used [Debriefing Stone]: Migration written.",
                " Received [Scroll of Orders]",
                " Became [Done]",
            ],
            "Status should show the orders (with the Working the hidden Cast no longer cuts off), the report and the statuses, got \(tails)"
        )
        expect(store.filter.actionSummary == "Status", "and name itself on the chip, got \(String(describing: store.filter.actionSummary))")
        store.toggleAction(at: row(.status))
        store.toggleAction(at: row(.message))
        expect(store.lines.map(\.action) == [.message], "Message alone should not show orders or reports, got \(store.lines.map(\.action))")
    }

    private static func actionsAreORedWithinTheSection() {
        let (store, _) = openStore(entries: sampleEntries)
        store.toggleAction(at: row(.cast))
        store.toggleAction(at: row(.status))
        let actions = Set(store.lines.map(\.action))
        expect(actions == [.cast, .status], "Cast and Status together should show both kinds, got \(actions)")
        expect(store.lines.count == 4, "one Cast run, Worker One's Working and Worker Two's report and Done should show, got \(store.lines.count)")
    }

    /// The Action ticks and the worker tab both have to allow a line.
    private static func actionAndWorkerTabAreANDed() {
        let (store, _) = openStore(entries: sampleEntries)
        store.toggleAction(at: row(.status))
        store.selectWorker("w1")
        expect(store.lines.allSatisfy { $0.action == .status && $0.workerID == "w1" }, "Status on Worker One's tab should show only Worker One's status lines")
        expect(store.lines.count == 1, "Worker One has one status line, got \(store.lines.count)")
        store.selectWorker("w2")
        expect(store.lines.map(\.workerID) == ["w2", "w2"] && store.lines.allSatisfy { $0.action == .status }, "Worker Two's tab shows its own report and status line, not Worker One's")
        store.selectWorker(nil)
        expect(store.lines.count == 3, "the All tab shows every worker's status lines again, got \(store.lines.count)")
        expect(store.filter.actions == [.status], "and the tab change leaves the Action ticks alone")
    }

    /// Ticking every box is no clear: the ticks stay, the chip counts them, and only its x ends the selection.
    private static func tickingEveryBoxIsAnOrdinarySelection() {
        let (store, _) = openStore(entries: sampleEntries, workers: 3)
        WorkerLogAction.allCases.indices.forEach(store.toggleAction)
        expect(store.filter.actions == Set(WorkerLogAction.allCases) && narrows(store.filter), "every Action box ticked should keep all six ticks, got \(store.filter.actions)")
        expect(store.filter.actionSummary == "Cast, Message, Possession, Status, Summon, Thinking", "and name them all on the chip, got \(String(describing: store.filter.actionSummary))")
        expect(store.lines.count == 5, "all six Actions still show every line, got \(store.lines.count)")

        store.toggleAction(at: row(.cast))
        expect(store.filter.actions.count == WorkerLogAction.allCases.count - 1, "a tick can still come off")
        store.clearActions()
        expect(!narrows(store.filter) && store.filter.actionSummary == nil, "the chip's x clears the ticks")
    }

    /// One tab at a time: a worker's tab shows only that worker's lines, a second selection replaces the first, All shows everyone.
    private static func aWorkerTabShowsOnlyItsLines() {
        let (store, _) = openStore(entries: sampleEntries)
        store.selectWorker("w1")
        expect(store.filter.workerID == "w1" && narrows(store.filter), "Worker One's tab should be selected")
        expect(store.lines.map(\.workerID) == ["w1", "w1", "w1"], "Worker One's tab shows its three lines, got \(store.lines.map(\.workerID))")
        store.selectWorker("w2")
        expect(store.filter.workerID == "w2" && store.lines.map(\.workerID) == ["w2", "w2"], "Worker Two's tab replaces the first and shows its two lines")
        store.selectWorker(nil)
        expect(store.filter.workerID == nil && !narrows(store.filter) && store.lines.count == 5, "the All tab shows every line and is no filter")
    }

    /// A tab selects one worker, so a worker that spawns later is under All and its own tab, and not under another's.
    private static func aNewWorkerShowsUnderAllAndItsOwnTab() {
        let (store, request) = openStore(entries: [], workers: 2)
        store.selectWorker("w1")
        _ = store.sync(selectedSessionID: "m", sessions: tracker(workers: 3), isVisible: true)
        let cursors = ["w1", "w2", "w3"].reduce(into: [String: WorkerFeedCursor]()) { $0[$1] = WorkerFeedCursor(offset: 10, fileID: "\($1)-file") }
        _ = store.receive(WorkerFeedPayload(entries: [entry(0, "w1", "say", "from one"), entry(1, "w3", "say", "from three")], cursors: cursors), for: request)
        expect(store.lines.map(\.workerID) == ["w1"], "the new worker is not under another worker's tab, got \(store.lines.map(\.workerID))")
        expect(store.workers.map(\.id) == ["w1", "w2", "w3"], "but it has a tab")
        store.selectWorker("w3")
        expect(store.lines.map(\.workerID) == ["w3"], "its own tab shows it, got \(store.lines.map(\.workerID))")
        store.selectWorker(nil)
        expect(store.lines.map(\.workerID) == ["w1", "w3"], "and All shows it, got \(store.lines.map(\.workerID))")
    }

    /// The selected worker going away falls back to All; any other worker going away leaves the tab alone.
    private static func aGoneWorkerFallsBackToAll() {
        let (store, _) = openStore(entries: sampleEntries, workers: 3)
        store.selectWorker("w2")
        _ = store.sync(selectedSessionID: "m", sessions: tracker(workers: 3).filter { $0.id != "w3" }, isVisible: true)
        expect(store.filter.workerID == "w2", "another worker going away should leave the selected tab, got \(String(describing: store.filter.workerID))")
        _ = store.sync(selectedSessionID: "m", sessions: tracker(workers: 3).filter { $0.id == "m" || $0.id == "w1" }, isVisible: true)
        expect(store.filter.workerID == nil && !narrows(store.filter), "the selected worker going away should fall back to All, got \(String(describing: store.filter.workerID))")
        expect(store.lines.map(\.workerID).allSatisfy { $0 == "w1" } && store.lines.count == 3, "and show what is left, got \(store.lines.map(\.workerID))")

        let (ticked, _) = openStore(entries: sampleEntries, workers: 2)
        ticked.toggleAction(at: row(.status))
        ticked.selectWorker("w1")
        _ = ticked.sync(selectedSessionID: "m", sessions: tracker(workers: 2).filter { $0.id != "w1" }, isVisible: true)
        expect(ticked.filter.workerID == nil && ticked.filter.actions == [.status], "falling back to All keeps the Action ticks")
    }

    private static func selectingAnUnknownWorkerDoesNothing() {
        let (store, _) = openStore(entries: sampleEntries)
        let revision = store.revision
        store.selectWorker("gone")
        expect(store.filter.workerID == nil && store.revision == revision, "a worker that isn't the master's selects nothing")
        let detached = makeStore()
        detached.selectWorker("w1")
        detached.moveTab(by: 1)
        expect(!narrows(detached.filter), "nothing attached has no tab to select")
    }

    /// The Action ticks are app-wide: every master shares one selection, and switching masters keeps it. The worker tab names
    /// one master's workers, so each master has its own.
    private static func filtersAreKeptPerMaster() {
        let store = makeStore()
        let both = tracker(workers: 2) + [
            TrackerSession(id: "m2", title: "Master Two", repoName: "Repo", role: "master"),
            TrackerSession(id: "x1", title: "Other One", repoName: "Repo", agent: "codex", role: "worker", parentID: "m2"),
            TrackerSession(id: "x2", title: "Other Two", repoName: "Repo", agent: "claude", role: "worker", parentID: "m2"),
            TrackerSession(id: "sh", title: "Shell", repoName: "Repo", role: "shell"),
        ]
        _ = store.sync(selectedSessionID: "m", sessions: both, isVisible: true)
        store.toggleAction(at: row(.status))
        store.selectWorker("w2")

        _ = store.sync(selectedSessionID: "m2", sessions: both, isVisible: true)
        expect(store.filter.actions == [.status], "another master keeps the Action ticks, got \(store.filter.actions)")
        expect(store.filter.workerID == nil, "but starts on the All tab, got \(String(describing: store.filter.workerID))")
        store.toggleAction(at: row(.summon))
        store.selectWorker("x1")
        expect(store.filter.actions == [.status, .summon] && store.filter.workerID == "x1", "the second master adds to the shared ticks and picks its own tab")

        _ = store.sync(selectedSessionID: "m", sessions: both, isVisible: true)
        expect(store.filter.actions == [.status, .summon], "switching back keeps the ticks made meanwhile, got \(store.filter.actions)")
        expect(store.filter.workerID == "w2", "and restores the first master's tab, got \(String(describing: store.filter.workerID))")
        store.clearActions()
        _ = store.sync(selectedSessionID: "m2", sessions: both, isVisible: true)
        expect(store.filter.actions.isEmpty && store.filter.workerID == "x1", "clearing the ticks clears them for every master, and the second master's tab is still there")

        store.toggleAction(at: row(.cast))
        _ = store.sync(selectedSessionID: "sh", sessions: both, isVisible: true)
        expect(!store.isAttached && store.filter.actions == [.cast] && store.filter.workerID == nil, "attaching to a non-master keeps the ticks and has no tab")
        _ = store.sync(selectedSessionID: "m", sessions: both, isVisible: true)
        expect(store.filter.actions == [.cast] && store.filter.workerID == "w2", "coming back restores the master's tab with the ticks as they are")
        _ = store.sync(selectedSessionID: "m2", sessions: both, isVisible: true)
        expect(store.filter.actions == [.cast] && store.filter.workerID == "x1", "and the other master's tab too")

        let tabOnly = makeStore()
        _ = tabOnly.sync(selectedSessionID: "m", sessions: both, isVisible: true)
        tabOnly.selectWorker("w1")
        _ = tabOnly.sync(selectedSessionID: "m2", sessions: both, isVisible: true)
        _ = tabOnly.sync(selectedSessionID: "m", sessions: both, isVisible: true)
        expect(tabOnly.filter.workerID == "w1", "a selected tab alone is remembered")

        let fresh = makeStore()
        _ = fresh.sync(selectedSessionID: "m", sessions: both, isVisible: true)
        expect(fresh.filter.actions.isEmpty, "a new store has no ticks: nothing is kept past the store")
    }

    // MARK: - Chip and tabs

    /// The chip names the ticked actions, comma-separated in `WorkerLogAction.allCases` order, whatever order they were ticked in.
    private static func actionSummaryNamesTheTicksInTheDropdownsOrder() {
        var filter = WorkerLogFilter()
        expect(filter.actionSummary == nil, "no ticks, no chip")
        filter.toggle(.status)
        expect(filter.actionSummary == "Status", "one action shows its name")
        filter.toggle(.cast)
        filter.toggle(.message)
        let ticked: Set<WorkerLogAction> = [.status, .cast, .message]
        let inDropdownOrder = WorkerLogAction.allCases.filter(ticked.contains).map(\.title).joined(separator: ", ")
        expect(filter.actionSummary == inDropdownOrder, "several actions list their names in the dropdown's order, got \(String(describing: filter.actionSummary))")
        expect(filter.actionSummary == "Cast, Message, Status", "which is alphabetical: Cast, Message, Status")
        filter.toggle(.status)
        expect(filter.actionSummary == "Cast, Message", "unticking one drops its name")
        WorkerLogAction.allCases.forEach { action in
            if !filter.actions.contains(action) {
                filter.toggle(action)
            }
        }
        expect(filter.actionSummary == WorkerLogAction.allCases.map(\.title).joined(separator: ", "), "every action ticked lists all five")
        filter.clearActions()
        expect(filter.actionSummary == nil, "clearing the ticks takes the chip away")
        filter.toggle(.cast)
        filter.selectWorker("w1")
        expect(filter.actionSummary == "Cast", "the worker tab is no part of the chip")
    }

    private static func clearingTheActionsKeepsTheWorkerTab() {
        let (store, _) = openStore(entries: sampleEntries)
        store.toggleAction(at: row(.status))
        store.selectWorker("w1")
        store.clearActions()
        expect(store.filter.actions.isEmpty && store.filter.workerID == "w1", "the chip's x clears only the Action ticks")
        expect(narrows(store.filter) && store.lines.count == 3, "the tab still narrows the log, got \(store.lines.count) lines")
        store.selectWorker(nil)
        expect(!narrows(store.filter) && store.lines.count == 5, "the All tab ends the filter")
    }

    private static func workersListInTrackerOrder() {
        let (store, _) = openStore(entries: [], workers: 3)
        expect(store.workers.map(\.name) == ["Worker One", "Worker Two", "Worker Three"], "the tabs after All should be the workers in tracker order, got \(store.workers.map(\.name))")
        expect(store.workers.map(\.id) == ["w1", "w2", "w3"], "with their ids")
        let alone = makeStore()
        _ = alone.sync(selectedSessionID: "m", sessions: [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")], isVisible: true)
        expect(alone.workers.isEmpty && !alone.showsTabs, "a master with no workers has no tabs")
    }

    /// All plus one worker's tab adds nothing, so the row shows from two workers on. Below that there is no tab to select or step,
    /// and the keys are not the log's.
    private static func tabsShowFromTwoWorkersOn() {
        for (workers, shows) in [(0, false), (1, false), (2, true), (3, true)] {
            let (store, _) = openStore(entries: sampleEntries, workers: workers)
            expect(store.showsTabs == shows, "\(workers) workers should \(shows ? "show" : "not show") the tab row")
        }
        let (one, _) = openStore(entries: sampleEntries, workers: 1)
        let lines = one.lines
        one.selectWorker("w1")
        expect(one.filter.workerID == nil && one.lines == lines, "the one worker's tab can't be selected: there is no row for it")
        one.moveTab(by: 1)
        expect(one.filter.workerID == nil, "and the tabs don't move")
        expect(!one.handle(.nextTab) && !one.handle(.previousTab), "[ and ] are not the log's with one worker, so they pass through")
        expect(one.handle(.toggleMenu) && one.menu.isOpen, "the filter's own keys are unaffected")

        let (two, _) = openStore(entries: sampleEntries, workers: 2)
        expect(two.handle(.nextTab) && two.filter.workerID == "w1", "with two workers the keys step the tabs")
        expect(two.workers.map(\.id) == ["w1", "w2"], "and the row lists both")

        var filter = WorkerLogFilter()
        let a = WorkerLogWorker(id: "a", name: "Alpha")
        let b = WorkerLogWorker(id: "b", name: "Beta")
        filter.selectWorker("a")
        filter.reconcile(with: [a, b])
        expect(filter.workerID == "a", "a selected worker stays selected while the row shows")
        filter.reconcile(with: [a])
        expect(filter.workerID == nil, "and falls back to All once it is the only worker, though it is still there")
        filter.moveTab(1, in: [a])
        expect(filter.workerID == nil, "a lone worker is no tab to step to")
    }

    /// When the row goes away (the workers drop to one) the log is back on All, so it never stays narrowed to a worker with no
    /// tab to say so; a master's remembered tab is dropped the same way, and the row coming back doesn't bring it back.
    private static func theSelectionFallsBackToAllWhenTheRowGoesAway() {
        let (store, request) = openStore(entries: sampleEntries, workers: 2)
        store.toggleAction(at: row(.status))
        store.selectWorker("w1")
        expect(store.lines.count == 1, "Worker One's status line is all the tab shows")
        _ = store.sync(selectedSessionID: "m", sessions: tracker(workers: 2).filter { $0.id != "w2" }, isVisible: true)
        expect(!store.showsTabs && store.filter.workerID == nil, "the row going away should put the log back on All, got \(String(describing: store.filter.workerID))")
        expect(store.filter.actions == [.status], "the Action ticks stay")
        expect(store.lines.map(\.workerID) == ["w1"], "and the log shows what is left of Worker One's status, got \(store.lines.map(\.workerID))")
        _ = store.sync(selectedSessionID: "m", sessions: tracker(workers: 2), isVisible: true)
        _ = store.receive(WorkerFeedPayload(entries: [entry(300, "w2", "status", "working")]), for: request)
        expect(store.showsTabs && store.filter.workerID == nil, "the row coming back starts on All")
        expect(Set(store.lines.map(\.workerID)) == ["w1", "w2"], "showing both workers' status lines")

        let both = tracker(workers: 2) + [
            TrackerSession(id: "m2", title: "Master Two", repoName: "Repo", role: "master"),
            TrackerSession(id: "x1", title: "Other One", repoName: "Repo", agent: "codex", role: "worker", parentID: "m2"),
            TrackerSession(id: "x2", title: "Other Two", repoName: "Repo", agent: "claude", role: "worker", parentID: "m2"),
        ]
        let kept = makeStore()
        _ = kept.sync(selectedSessionID: "m", sessions: both, isVisible: true)
        kept.selectWorker("w2")
        _ = kept.sync(selectedSessionID: "m2", sessions: both, isVisible: true)
        _ = kept.sync(selectedSessionID: "m", sessions: both.filter { $0.id != "w1" }, isVisible: true)
        expect(!kept.showsTabs && kept.filter.workerID == nil, "a remembered tab on a master that now has one worker is dropped, got \(String(describing: kept.filter.workerID))")
        _ = kept.sync(selectedSessionID: "m2", sessions: both, isVisible: true)
        _ = kept.sync(selectedSessionID: "m", sessions: both, isVisible: true)
        expect(kept.showsTabs && kept.filter.workerID == nil, "and is not back when the master has two workers again, got \(String(describing: kept.filter.workerID))")
    }

    /// The Settings tabs' `moveTab`: one step, wrapping past either end. All is the first tab.
    private static func tabsMoveAndWrapLikeTheSettingsTabs() {
        let workers = [WorkerLogWorker(id: "a", name: "Alpha"), WorkerLogWorker(id: "b", name: "Beta")]
        var filter = WorkerLogFilter()
        expect(filter.tabIndex(in: workers) == 0, "nothing selected is the All tab")
        filter.moveTab(1, in: workers)
        expect(filter.workerID == "a" && filter.tabIndex(in: workers) == 1, "next from All is the first worker")
        filter.moveTab(1, in: workers)
        expect(filter.workerID == "b" && filter.tabIndex(in: workers) == 2, "next again is the second")
        filter.moveTab(1, in: workers)
        expect(filter.workerID == nil, "next past the last wraps to All")
        filter.moveTab(-1, in: workers)
        expect(filter.workerID == "b", "previous from All wraps to the last worker")
        filter.moveTab(-1, in: workers)
        expect(filter.workerID == "a", "previous steps back")
        filter.moveTab(-1, in: workers)
        expect(filter.workerID == nil, "previous from the first worker is All")

        var empty = WorkerLogFilter()
        empty.moveTab(1, in: [])
        expect(empty.workerID == nil, "no workers, no tabs to move")
        var stale = WorkerLogFilter()
        stale.selectWorker("gone")
        expect(stale.tabIndex(in: workers) == 0, "a selection that is not among the workers counts as All")
    }

    // MARK: - Dropdown

    private static func menuCursorMovesAndClamps() {
        var menu = WorkerLogMenu()
        menu.moveCursor(by: -1, rowCount: 5)
        expect(menu.cursor == 0, "the cursor stops at the first row")
        (0..<10).forEach { _ in menu.moveCursor(by: 1, rowCount: 5) }
        expect(menu.cursor == 4, "the cursor stops at the last row, got \(menu.cursor)")
        menu.setCursor(9, rowCount: 5)
        expect(menu.cursor == 4, "a row that isn't there takes no cursor")
        menu.toggleOpen()
        expect(menu.isOpen && menu.cursor == 0, "opening puts the cursor on the first row")
        menu.moveCursor(by: 0, rowCount: 0)
        menu.close()
        expect(!menu.isOpen, "close closes")
    }

    private static func keysDriveTheMenu() {
        let (store, _) = openStore(entries: sampleEntries)
        expect(!store.handle(.moveDown) && !store.handle(.toggleRow) && !store.handle(.close), "a closed dropdown takes no cursor, toggle or close keys")
        expect(store.handle(.toggleMenu) && store.menu.isOpen, "f opens the dropdown")
        expect(store.handle(.moveDown) && store.menu.cursor == 1, "j moves the cursor down")
        expect(store.handle(.toggleRow), "Space toggles")
        expect(store.filter.actions == [.message], "the row under the cursor toggled, got \(store.filter.actions)")
        expect(store.menu.isOpen, "the dropdown stays open while toggling")
        expect(store.handle(.moveUp) && store.menu.cursor == 0, "k moves the cursor up")
        expect(store.handle(.toggleRow) && store.filter.actions == [.message, .cast], "Return toggles the next row too, got \(store.filter.actions)")
        store.toggleAction(at: row(.status))
        expect(store.menu.cursor == row(.status), "a click puts the cursor on its row")
        expect(store.filter.actions == [.message, .cast, .status], "and toggles it")
        (0..<10).forEach { _ in _ = store.handle(.moveDown) }
        expect(store.menu.cursor == WorkerLogAction.allCases.count - 1, "the cursor stops at the last Action row, got \(store.menu.cursor)")
        expect(store.handle(.close) && !store.menu.isOpen, "Esc closes")
        expect(narrows(store.filter), "closing keeps the filter")
        expect(store.handle(.toggleMenu) && store.menu.isOpen && store.menu.cursor == 0, "f reopens with the cursor on the first row")
        expect(store.handle(.toggleMenu) && !store.menu.isOpen, "f closes it again")

        let detached = makeStore()
        _ = detached.sync(selectedSessionID: "shell", sessions: [TrackerSession(id: "shell", title: "Shell", repoName: "Repo", role: "shell")], isVisible: true)
        expect(!detached.handle(.toggleMenu) && !detached.menu.isOpen, "a session with no workers to log has no filter to open")
    }

    /// `[` and `]` step the tabs whether the dropdown is open or not, leaving it as it is; with fewer than two workers there is
    /// no tab row, so they are not the log's keys.
    private static func tabKeysSwitchTabsWithTheMenuOpenOrClosed() {
        let (store, _) = openStore(entries: sampleEntries)
        expect(store.handle(.nextTab) && store.filter.workerID == "w1", "] selects the first worker with the dropdown closed")
        expect(store.handle(.nextTab) && store.filter.workerID == "w2", "] again selects the next")
        expect(store.lines.map(\.workerID) == ["w2", "w2"], "the log follows the tab, got \(store.lines.map(\.workerID))")
        expect(store.handle(.nextTab) && store.filter.workerID == nil, "] wraps from the last worker to All")
        expect(store.handle(.previousTab) && store.filter.workerID == "w2", "[ wraps from All to the last worker")
        expect(!store.menu.isOpen, "the tab keys don't open the dropdown")

        _ = store.handle(.toggleMenu)
        expect(store.handle(.previousTab) && store.filter.workerID == "w1", "[ still steps the tabs with the dropdown open")
        expect(store.menu.isOpen && store.menu.cursor == 0, "and leaves the dropdown open where it was")

        let alone = makeStore()
        _ = alone.sync(selectedSessionID: "m", sessions: [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")], isVisible: true)
        expect(!alone.handle(.nextTab) && !alone.handle(.previousTab), "a master with no workers has no tabs to step")
        let single = makeStore()
        _ = single.sync(selectedSessionID: "m", sessions: tracker(workers: 1), isVisible: true)
        expect(!single.handle(.nextTab) && !single.handle(.previousTab), "nor has a master with one worker")
        let detached = makeStore()
        expect(!detached.handle(.nextTab), "nothing attached has none either")
    }

    private static func filterKeysResolveOnlyWhatTheMenuStateAllows() {
        func resolve(_ keyCode: UInt16, _ character: String?, open: Bool) -> WorkerLogFilterKey? {
            let press = Keymap.KeyPress(keyCode: keyCode, character: character)
            var keys = ListKeyResolver()
            let command = keys.command(for: press, in: open ? .workerLogMenu : .workerLogFeed)
            return WorkerLogFilterKey.resolve(press, command: command, menuIsOpen: open)
        }
        expect(resolve(3, "f", open: false) == .toggleMenu && resolve(3, "f", open: true) == .toggleMenu, "f toggles in both states")
        expect(resolve(33, "[", open: false) == .previousTab && resolve(33, "[", open: true) == .previousTab, "[ steps back in both states")
        expect(resolve(30, "]", open: false) == .nextTab && resolve(30, "]", open: true) == .nextTab, "] steps forward in both states")
        expect(resolve(38, "j", open: false) == nil && resolve(126, nil, open: false) == nil, "the cursor keys mean nothing while closed")
        expect(resolve(38, "j", open: true) == .moveDown && resolve(125, nil, open: true) == .moveDown, "j and ↓ move down")
        expect(resolve(40, "k", open: true) == .moveUp && resolve(126, nil, open: true) == .moveUp, "k and ↑ move up")
        expect(resolve(49, " ", open: true) == .toggleRow && resolve(36, "\r", open: true) == .toggleRow && resolve(76, nil, open: true) == .toggleRow, "Space and Return toggle")
        expect(resolve(53, nil, open: true) == .close && resolve(53, nil, open: false) == nil, "Esc closes an open dropdown only")
        expect(resolve(0, "a", open: true) == nil, "other keys are not the filter's")
    }

    // MARK: - Feed behaviour

    private static func returnAttachesTheOnlyOrSelectedWorkerOutsideTheMenu() {
        let (store, _) = openStore(entries: [])
        expect(store.workerSessionIDToAttach(for: .open) == nil, "All has no worker to attach")
        store.selectWorker("w2")
        for keyCode: UInt16 in [36, 76] {
            var keys = ListKeyResolver()
            let command = keys.command(for: Keymap.KeyPress(keyCode: keyCode, character: nil), in: .workerLogFeed)
            expect(store.workerSessionIDToAttach(for: command) == "w2", "Return and keypad Enter attach the selected worker even with no feed lines")
            for modifier in Keymap.Modifier.allCases {
                let modified = keys.command(for: Keymap.KeyPress(keyCode: keyCode, character: nil, modifiers: [modifier]), in: .workerLogFeed)
                expect(store.workerSessionIDToAttach(for: modified) == nil, "modified Return is not an attachment key")
            }
        }
        expect(store.workerSessionIDToAttach(for: .nextTab) == nil, "tab keys only change the filter")
        store.toggleMenu()
        expect(store.workerSessionIDToAttach(for: .open) == nil, "an open Action dropdown keeps Return for its checkbox")
        store.closeMenu()
        _ = store.sync(selectedSessionID: "m", sessions: tracker(workers: 1), isVisible: true)
        expect(!store.showsTabs && store.filter.workerID == nil, "one worker clears the tab selection")
        expect(store.workerSessionIDToAttach(for: .open) == "w1", "Return attaches the only worker without a tab")
        store.toggleMenu()
        expect(store.workerSessionIDToAttach(for: .open) == nil, "the Action dropdown takes Return even with one worker")
        store.closeMenu()
        _ = store.sync(selectedSessionID: "m", sessions: tracker(workers: 0), isVisible: true)
        expect(store.workerSessionIDToAttach(for: .open) == nil, "a log with no workers has no attachment target")
    }

    /// e, d and y are the tracker's edit, delete and copy-ID, run on the worker the log shows: the selected tab, or a master's only
    /// worker. The All tab of several workers and an open dropdown have no target, so the press passes on.
    private static func sessionKeysActOnTheSelectedWorkerTabOnly() {
        func action(_ character: String, _ keyCode: UInt16, in store: WorkerChatStore, capabilities: ListCapabilities = .workerLogFeed) -> String? {
            var keys = ListKeyResolver()
            return store.sessionAction(for: keys.command(for: Keymap.KeyPress(keyCode: keyCode, character: character), in: capabilities))
                .map { "\($0.action) \($0.sessionID)" }
        }
        let (store, _) = openStore(entries: [])
        expect(action("e", 14, in: store) == nil && action("d", 2, in: store) == nil && action("y", 16, in: store) == nil, "the All tab has no worker to act on")
        store.selectWorker("w2")
        expect(action("e", 14, in: store) == "edit w2", "e edits the selected worker")
        expect(action("d", 2, in: store) == "delete w2", "d deletes the selected worker")
        expect(action("y", 16, in: store) == "copyID w2", "y copies the selected worker's ID")
        expect(store.sessionAction(for: .open) == nil && store.sessionAction(for: nil) == nil, "only the session keys are actions")
        store.selectWorker("w1")
        expect(action("e", 14, in: store) == "edit w1", "the action follows the selected tab")
        store.toggleMenu()
        expect(store.sessionAction(for: .edit) == nil && store.sessionAction(for: .delete) == nil, "an open dropdown has no session action")
        expect(action("e", 14, in: store, capabilities: .workerLogMenu) == nil, "the dropdown's keys do not include the session keys")
        store.closeMenu()
        _ = store.sync(selectedSessionID: "m", sessions: tracker(workers: 1), isVisible: true)
        expect(store.sessionAction(for: .delete)?.sessionID == "w1", "a master's only worker is the target without a tab")
        _ = store.sync(selectedSessionID: "m", sessions: tracker(workers: 0), isVisible: true)
        expect(store.sessionAction(for: .edit) == nil, "a log with no workers has no target")
        _ = store.sync(selectedSessionID: "w1", sessions: tracker(workers: 1), isVisible: true)
        expect(store.sessionAction(for: .edit) == nil, "while viewing a worker the log has no target")
    }

    /// On a worker's own tab every line is that worker's, so a line shows its time and its text: no name segment, no logo, and the text's first
    /// run loses the space the name would have been followed by. The All tab keeps both, and so does a lone worker's log (no tab selected).
    private static func aWorkersOwnTabDropsTheNameAndTheLogoFromItsLines() {
        let entries = [
            entry(0, "w1", "status", "working"),
            entry(60, "w1", "say", "Reading the failing test."),
            entry(120, "w1", "action", "Bash"),
            entry(180, "w2", "say", "Checking the API."),
        ]
        let (store, _) = openStore(entries: entries)
        expect(store.lines.allSatisfy(\.showsName), "the All tab shows every line's name and logo")
        expect(store.lines.allSatisfy { $0.segments.first?.style == .name }, "and leads each line with the name, got \(store.lines.map(\.segments))")
        store.selectWorker("w1")
        expect(store.lines.count == 3 && store.lines.allSatisfy { !$0.showsName }, "a worker's tab shows its three lines with no name or logo, got \(store.lines.map(\.showsName))")
        expect(
            store.lines.map(\.segments) == [
                [WorkerChatSegment("Started ", .muted), WorkerChatSegment("[Working]", .working)],
                [WorkerChatSegment("Reading the failing test.", .normal)],
                [WorkerChatSegment("Cast ", .muted), WorkerChatSegment("[Bash]", .rarity(.common))],
            ],
            "the lines lead with their verb or text, not a space, got \(store.lines.map(\.segments))"
        )
        store.selectWorker(nil)
        expect(store.lines.allSatisfy(\.showsName), "back on All the names and logos return")
        expect(store.lines.allSatisfy { $0.segments.first?.style == .name }, "with the name leading each line again")
    }

    /// A right-click on a tab acts on that tab's worker, whichever tab is selected; the All tab and a leaving tab have none.
    private static func aTabMenuActsOnItsOwnLiveWorker() {
        expect(WorkerLogSessionAction.contextMenuTarget(tabID: "w2", isLeaving: false) == "w2", "a worker's tab targets its worker")
        expect(WorkerLogSessionAction.contextMenuTarget(tabID: nil, isLeaving: false) == nil, "the All tab has no menu")
        expect(WorkerLogSessionAction.contextMenuTarget(tabID: "w2", isLeaving: true) == nil, "a leaving tab has no menu")
    }

    private static func returningToTheMasterRestoresItsWorkerTab() {
        let (store, _) = openStore(entries: sampleEntries)
        store.selectWorker("w2")
        store.toggleAction(at: row(.status))
        _ = store.sync(selectedSessionID: "w2", sessions: tracker(workers: 2), isVisible: true)
        expect(!store.isAttached && store.workerSessionIDToAttach(for: .open) == nil, "while viewing a worker the log has no attachment target")
        _ = store.sync(selectedSessionID: "m", sessions: tracker(workers: 2), isVisible: true)
        expect(store.filter.workerID == "w2" && store.filter.actions == [.status], "returning to the master restores its tab and Action ticks")
        expect(store.workerSessionIDToAttach(for: .open) == "w2", "Return can revisit that worker")
    }

    /// The filter cuts the records before they are folded, so a line it hides never splits a fold: Cast, thinking, Cast with
    /// Thinking hidden is one Cast line of two calls, and showing Thinking again splits it. A hidden message cuts nothing
    /// either.
    private static func hiddenThinkingNeverSplitsACastRun() {
        let entries = [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "thinking", "The first call failed, so I will try again."),
            entry(2, "w1", "action", "Bash"),
            entry(3, "w1", "say", "narration"),
            entry(4, "w1", "action", "Edit"),
        ]
        let (store, _) = openStore(entries: entries)
        expect(store.lines.map(\.action) == [.cast, .thinking, .cast, .message, .cast], "unfiltered: a run is cut by each line between its calls, got \(store.lines.map(\.action))")
        store.toggleAction(at: row(.cast))
        let tools = store.lines.compactMap { $0.segments.last?.text }
        expect(tools == ["[Bash](x2) [Edit]"], "with the thinking and the message hidden the calls fold into one line, got \(tools)")
        expect(store.lines.map(\.action) == [.cast], "and it is a Cast line, got \(store.lines.map(\.action))")

        let bash = [entry(0, "w1", "action", "Bash"), entry(1, "w1", "thinking", "Again."), entry(2, "w1", "action", "Bash")]
        let (counted, _) = openStore(entries: bash)
        counted.toggleAction(at: row(.cast))
        expect(counted.lines.count == 1 && counted.lines[0].segments.last?.text == "[Bash](x2)", "Cast, thinking, Cast with Thinking hidden should be one Cast line with count 2, got \(counted.lines.map(\.segments))")
    }

    /// With Thinking shown, Cast and thinking lines alternate in the order they happened, and the Thinking tick alone shows
    /// the thinking lines.
    private static func shownThinkingAndCastLinesAlternateInOrder() {
        let entries = [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "thinking", "The first call failed, so I will try again."),
            entry(2, "w1", "action", "Bash"),
        ]
        let (store, _) = openStore(entries: entries)
        expect(store.lines.map(\.action) == [.cast, .thinking, .cast], "Cast, thinking, Cast with Thinking shown should stay three lines in order, got \(store.lines.map(\.action))")
        expect(store.lines.compactMap { $0.segments.last?.text } == ["[Bash]", " The first call failed, so I will try again.", "[Bash]"], "and each keeps its own text, got \(store.lines.map(\.segments))")
        store.toggleAction(at: row(.cast))
        store.toggleAction(at: row(.thinking))
        expect(store.lines.map(\.action) == [.cast, .thinking, .cast], "Cast and Thinking ticked together keep the same three lines, got \(store.lines.map(\.action))")
        store.toggleAction(at: row(.cast))
        expect(store.lines.map(\.action) == [.thinking], "Thinking alone shows the thinking line, got \(store.lines.map(\.action))")
    }

    /// The orders line absorbs the Working status that follows it under a Status-only filter, and also when a hidden line
    /// of the same worker sits between them, which unfiltered cuts the fold.
    private static func ordersStillAbsorbTheirWorkingUnderAStatusFilter() {
        let plain = [entry(0, "w1", "instructions", "Write the migration first."), entry(1, "w1", "status", "working")]
        let (store, _) = openStore(entries: plain)
        store.toggleAction(at: row(.status))
        expect(store.lines.count == 1, "orders and Working should still fold into one line under Status, got \(store.lines.count)")
        expect(store.lines[0].segments.dropFirst().map(\.text).joined() == " Received [Scroll of Orders]", "and read as the orders, got \(store.lines[0].segments)")

        let between = [entry(0, "w1", "instructions", "Write the migration first."), entry(1, "w1", "thinking", "Start with the schema."), entry(2, "w1", "status", "working")]
        let (cut, _) = openStore(entries: between)
        expect(cut.lines.count == 3, "unfiltered, a thinking line between the orders and Working keeps them apart, got \(cut.lines.count)")
        cut.toggleAction(at: row(.status))
        expect(cut.lines.count == 1 && cut.lines[0].id == "e0", "Status alone hides the thinking line and so folds them, keeping the orders' id, got \(cut.lines.map(\.id))")
    }

    /// A worker's tab leaves out the other workers' lines before folding, so one of them between this worker's calls no
    /// longer splits its run; on the All tab it still does.
    private static func aHiddenOtherWorkerLineNoLongerSplitsARunInItsTab() {
        let entries = [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w2", "say", "from the other worker"),
            entry(2, "w1", "action", "Bash"),
        ]
        let (store, _) = openStore(entries: entries)
        expect(store.lines.map(\.workerID) == ["w1", "w2", "w1"], "on the All tab the other worker's line splits the run, got \(store.lines.map(\.workerID))")
        store.selectWorker("w1")
        expect(store.lines.count == 1 && store.lines[0].segments.last?.text == "[Bash](x2)", "on Worker One's tab its two calls fold into one line, got \(store.lines.map(\.segments))")
        store.selectWorker("w2")
        expect(store.lines.map(\.workerID) == ["w2"], "Worker Two's tab shows its own line, got \(store.lines.map(\.workerID))")
        store.selectWorker(nil)
        expect(store.lines.map(\.workerID) == ["w1", "w2", "w1"], "and All splits the run again, got \(store.lines.map(\.workerID))")
    }

    /// A folded line's id is the sequence of its first record whether or not the lines between were hidden, and it
    /// keeps that id as later calls join it.
    private static func aFoldedLineKeepsItsIdAsItsRunGrowsThroughHiddenLines() {
        let (store, request) = openStore(entries: [entry(0, "w1", "action", "Bash"), entry(1, "w1", "thinking", "Hmm.")])
        store.toggleAction(at: row(.cast))
        expect(store.lines.map(\.id) == ["e0"], "the Cast line is its first record's, got \(store.lines.map(\.id))")
        _ = store.receive(WorkerFeedPayload(entries: [entry(2, "w1", "action", "Bash")]), for: request)
        expect(store.lines.map(\.id) == ["e0"] && store.lines[0].segments.last?.text == "[Bash](x2)", "a later call should join the same line through the hidden one, got \(store.lines.map(\.id)) \(store.lines.map(\.segments))")
        store.clearActions()
        expect(store.lines.map(\.id) == ["e0", "e1", "e2"], "unfiltered, each record is its own line again, got \(store.lines.map(\.id))")
    }

    /// Folding ignores what the filter hides but the line trim does not: thinking between calls still makes lines, so the
    /// history kept is the same with or without a filter, and the Cast tick shows the calls of those kept lines.
    private static func theLineTrimStillCountsHiddenLinesWhenFoldingIgnoresThem() {
        let pairs = WorkerChatStore.maxLines
        let entries = (0..<pairs).flatMap { index in
            [entry(TimeInterval(index * 120), "w1", "action", "Bash"), entry(TimeInterval(index * 120 + 60), "w1", "thinking", "Round \(index).")]
        }
        let (store, request) = openStore(entries: [], workers: 2)
        store.toggleAction(at: row(.cast))
        _ = store.receive(WorkerFeedPayload(entries: entries), for: request)
        expect(store.lines.count == WorkerChatStore.trimTarget / 2, "the Cast lines of the 150 kept lines are half of them, got \(store.lines.count)")
        store.clearActions()
        expect(store.lines.count == WorkerChatStore.trimTarget, "unfiltered, the history was trimmed to the same 150 lines, got \(store.lines.count)")
        expect(store.lines.last?.segments.last?.text == " Round \(pairs - 1).", "and ends on the newest, got \(String(describing: store.lines.last?.segments.last?.text))")
    }

    /// The line trim counts every built line, shown or not, so a filter never changes what history is kept, and a
    /// trim of hidden lines changes nothing on screen.
    private static func hiddenLinesStillCountTowardsTheLineTrim() {
        let entries = (0...WorkerChatStore.maxLines).map { entry(TimeInterval($0 * 60), "w1", "action", "Bash") }
        let (store, request) = openStore(entries: [], workers: 2)
        store.toggleAction(at: row(.status))
        let revision = store.revision
        _ = store.receive(WorkerFeedPayload(entries: entries), for: request)
        expect(store.lines.isEmpty, "the Status filter hides every Cast line")
        expect(store.trimCount == 0, "a trim that only dropped hidden lines should not count, got \(store.trimCount)")
        expect(store.revision == revision, "and the screen didn't change, so neither did the revision")

        store.clearActions()
        expect(store.lines.count == WorkerChatStore.trimTarget, "the history was trimmed as if unfiltered: \(store.lines.count) lines")
        let oldestKept = WorkerChatTests.clock(minutes: WorkerChatStore.maxLines + 1 - WorkerChatStore.trimTarget)
        expect(store.lines.first?.time == oldestKept, "the oldest kept line should be \(oldestKept), got \(String(describing: store.lines.first?.time))")
    }

    private static func filterChangesAreNeitherAppendsNorArrivals() {
        let (store, request) = openStore(entries: [entry(0, "w1", "say", "one")], workers: 2)
        let revision = store.revision
        let trims = store.trimCount
        store.toggleAction(at: row(.status))
        expect(store.revision == revision + 1, "a filter change replaces the lines")
        expect(!store.lastUpdateAppended, "a filter change is no append, so nothing fades in")
        expect(store.trimCount == trims + 1, "and it glides no more than a trim does")
        store.selectWorker("w2")
        expect(store.revision == revision + 1, "a tab that leaves the same (no) lines on screen changes nothing")
        store.selectWorker(nil)

        let hidden = store.revision
        _ = store.receive(WorkerFeedPayload(entries: [entry(10, "w1", "say", "hidden arrival")]), for: request)
        expect(store.revision == hidden, "an arrival the filter hides changes nothing on screen")

        _ = store.receive(WorkerFeedPayload(entries: [entry(20, "w1", "status", "working")]), for: request)
        expect(store.lastUpdateAppended && store.lines.count == 1, "an arrival it shows is an append")
    }

    /// The panel draws its empty icon when `isKnownEmpty`: a feed that has lines but none the filter shows is empty to the
    /// reader, while a first read still on its way is blank, filter or not. The tab row stays under the icon either way.
    private static func filterHidingEveryLineLeavesNothingToList() {
        let (store, request) = openStore(entries: [entry(0, "w1", "say", "one")])
        expect(!store.isKnownEmpty, "a feed showing a line is not empty")
        store.toggleAction(at: row(.status))
        expect(store.lines.isEmpty && store.isKnownEmpty, "a filter that hides every line leaves nothing to list")
        expect(store.filter.actionSummary != nil, "and the chip that did it stays, so its x can clear it")
        _ = store.receive(WorkerFeedPayload(entries: [entry(10, "w1", "say", "also hidden")]), for: request)
        expect(store.isKnownEmpty, "a hidden arrival changes nothing")
        store.clearActions()
        expect(!store.isKnownEmpty && store.lines.count == 2, "clearing the filter shows the lines again")

        store.selectWorker("w2")
        expect(store.lines.isEmpty && store.isKnownEmpty, "a tab whose worker has no lines leaves nothing to list")
        expect(store.workers.count == 2 && store.filter.workerID == "w2", "and the tabs stay, with the selection on it")
        store.selectWorker("w1")
        expect(!store.isKnownEmpty && store.lines.count == 2, "another tab shows its lines")

        let partial = makeStore()
        let partialRequest = partial.sync(selectedSessionID: "m", sessions: tracker(workers: 2), isVisible: true)
        _ = partial.receive(WorkerFeedPayload(entries: [entry(0, "w1", "say", "one")], hasMore: ["w1": true]), for: partialRequest!)
        partial.toggleAction(at: row(.status))
        expect(partial.lines.isEmpty && partial.isKnownEmpty, "a feed with lines the filter hides is empty to the reader even with more to read")

        let pending = makeStore()
        _ = pending.sync(selectedSessionID: "m", sessions: tracker(workers: 2), isVisible: true)
        pending.toggleAction(at: row(.status))
        expect(narrows(pending.filter) && !pending.isKnownEmpty, "a filter set while the first read is pending is blank, not empty")
        let pendingTab = makeStore()
        _ = pendingTab.sync(selectedSessionID: "m", sessions: tracker(workers: 2), isVisible: true)
        pendingTab.selectWorker("w2")
        expect(narrows(pendingTab.filter) && !pendingTab.isKnownEmpty, "so is a tab picked while the first read is pending")
    }

    /// ⇧⌘[ and ⇧⌘] work from anywhere, so the store decides whether they act: only while the Worker Log is on screen and the
    /// attached master has a tab row. A step is the log's own `[` or `]`, and it wraps the same way.
    private static func windowTabChordStepsOnlyWhileTheLogShowsItsRow() {
        let (store, _) = openStore(entries: sampleEntries)
        expect(store.windowTabStep(for: .next, logShown: true) == 1, "⇧⌘] should step forward with the log on screen")
        expect(store.windowTabStep(for: .previous, logShown: true) == -1, "⇧⌘[ should step back with the log on screen")
        expect(
            store.windowTabStep(for: .next, logShown: false) == nil && store.windowTabStep(for: .previous, logShown: false) == nil,
            "with the Worker Log hidden, neither chord does anything"
        )

        // All, then w1, w2 and All again; back from All wraps to w2.
        let walk: [(WorkerLogTabChord, String?)] = [(.next, "w1"), (.next, "w2"), (.next, nil), (.previous, "w2")]
        for (chord, workerID) in walk {
            guard let step = store.windowTabStep(for: chord, logShown: true) else {
                fail("the chord should step with two workers, at \(String(describing: store.filter.workerID))")
            }
            store.moveTab(by: step)
            expect(store.filter.workerID == workerID, "\(chord) should select \(workerID ?? "All"), got \(String(describing: store.filter.workerID))")
        }

        let (one, _) = openStore(entries: sampleEntries, workers: 1)
        expect(one.windowTabStep(for: .next, logShown: true) == nil, "a master with one worker has no tab row to step")
        let alone = makeStore()
        _ = alone.sync(selectedSessionID: "m", sessions: [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")], isVisible: true)
        expect(alone.windowTabStep(for: .previous, logShown: true) == nil, "nor has a master with no workers")
        expect(makeStore().windowTabStep(for: .next, logShown: true) == nil, "nor does a log with no master attached")
    }

    // MARK: - Helpers

    /// Worker One: say, status, Bash x2. Worker Two: report, status.
    private static var sampleEntries: [WorkerFeedEntry] {
        [
            entry(0, "w1", "say", "hello"),
            entry(60, "w1", "status", "working"),
            entry(120, "w1", "action", "Bash"),
            entry(121, "w1", "action", "Bash"),
            entry(180, "w2", "report", "done"),
            entry(240, "w2", "status", "done"),
        ]
    }

    /// Whether the filter narrows the log at all: an Action ticked or a worker tab selected.
    private static func narrows(_ filter: WorkerLogFilter) -> Bool {
        !filter.actions.isEmpty || filter.workerID != nil
    }

    /// The row index of an Action box.
    private static func row(_ action: WorkerLogAction) -> Int {
        WorkerLogAction.allCases.firstIndex(of: action) ?? -1
    }

    private static func makeStore() -> WorkerChatStore {
        WorkerChatStore(calendar: calendar)
    }

    private static func tracker(workers count: Int) -> [TrackerSession] {
        let names = ["Worker One", "Worker Two", "Worker Three"]
        let agents = ["codex", "claude", "codex"]
        return [TrackerSession(id: "m", title: "Master", repoName: "Repo", agent: "claude", role: "master")]
            + (0..<count).map { index in
                TrackerSession(id: "w\(index + 1)", title: names[index], repoName: "Repo", agent: agents[index], role: "worker", parentID: "m")
            }
    }

    /// A store attached to master `m` with `workers` workers and `entries` applied. Later payloads can answer the same
    /// request, as the other worker chat tests do.
    private static func openStore(entries: [WorkerFeedEntry], workers: Int = 2) -> (WorkerChatStore, WorkerFeedRequest) {
        let store = makeStore()
        guard let request = store.sync(selectedSessionID: "m", sessions: tracker(workers: workers), isVisible: true) else {
            fail("opening the dock should have produced a request")
        }
        _ = store.receive(WorkerFeedPayload(entries: entries), for: request)
        return (store, request)
    }

    private static func base(_ seconds: TimeInterval) -> Date {
        DateComponents(calendar: calendar, timeZone: tokyo, year: 2026, month: 10, day: 7, hour: 9).date!.addingTimeInterval(seconds)
    }

    private static func entry(_ seconds: TimeInterval, _ worker: String, _ kind: String, _ text: String) -> WorkerFeedEntry {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return WorkerFeedEntry(
            timestamp: formatter.string(from: base(seconds)),
            workerID: worker,
            workerTitle: worker == "w1" ? "Worker One" : "Worker Two",
            kind: kind,
            text: text
        )
    }

    private static func fail(_ message: String) -> Never {
        fputs("WorkerLogFilterTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }
}
