import AppKit
import QuestmasterCore
import SwiftUI

#if DEBUG
extension RenderPreview {
    @MainActor
    private static func workerChatStore(rounds: Int = 0, entryLimit: Int? = nil) -> WorkerChatStore {
        let workers = [
            PreviewSamples.logWorker("w1", "Implement ABC-123", agent: "codex"),
            PreviewSamples.logWorker("w2", "Fix UI Bug", agent: "claude"),
            PreviewSamples.logWorker("w3", "A worker title that is far too long", agent: "pi"),
        ]
        var entries = [
            entry(20, 0, "w1", "status", "working"),
            entry(20, 5, "w1", "say", "Understood. I will start by looking at the ticket and the related files."),
            entry(20, 9, "w2", "status", "working"),
            entry(22, 1, "w2", "say", "I see the problem. I will spin two sub-agents to debug the problem to see why the first round did not fix the issue. I will report back to the master as instructed."),
            entry(22, 20, "w1", "action", "Bash"), entry(22, 21, "w1", "action", "Edit"), entry(22, 22, "w1", "action", "Bash"),
            entry(22, 23, "w3", "action", "Read"),
            entry(25, 40, "w1", "message", "Found a contradiction in the referenced files, I should confirm this with the master."),
            entry(31, 2, "w2", "report", "The fix is in and the tests pass."),
            entry(31, 3, "w2", "status", "done"),
            entry(31, 9, "w3", "status", "blocked"),
            entry(31, 10, "w3", "guard", "pkill node", reason: "process-kill"),
        ]
        for round in 0..<rounds {
            entries.append(entry(40 + round, 1, "w2", "say", "Round \(round): a long narration line that wraps across several rows of the dock so the feed has to measure every wrapped row correctly."))
        }
        if let entryLimit {
            entries = Array(entries.prefix(entryLimit))
        }
        return PreviewSamples.attachedLogStore(workers, entries: entries)
    }

    /// Ticks `actions` by their dropdown rows, so a fixture keeps its ticks when a box is added.
    @MainActor
    private static func tick(_ actions: [WorkerLogAction], in store: WorkerChatStore) {
        actions.compactMap(WorkerLogAction.allCases.firstIndex(of:)).forEach(store.toggleAction)
    }

    private static func entry(_ minute: Int, _ second: Int, _ worker: String, _ kind: String, _ text: String, reason: String? = nil) -> WorkerFeedEntry {
        WorkerFeedEntry(timestamp: String(format: "2026-10-07T08:%02d:%02dZ", minute, second), workerID: worker, kind: kind, text: text, reason: reason)
    }

    /// The worker log as `Worker Chat.png` draws it: four workers under one master, the Action filter on Message,
    /// Status and Cast, and the All tab selected. With more `workers` the extra ones are named "Worker 06" on.
    @MainActor
    private static func workerLogStore(workers: Int = 4, filtered: Bool = true, familiars: Bool = false, health: Double? = nil, tui: Bool = false, classID: String = "wizard") -> WorkerChatStore {
        let named = [("Fix UI Bug", "claude"), ("Implement-ABC-123", "codex"), ("Review API", "codex"), ("Add Tests", "claude"), ("Update Docs", "codex")]
        let rows = (1...workers).map { index in
            let (title, agent) = index <= named.count ? named[index - 1] : (String(format: "Worker %02d", index), index.isMultiple(of: 2) ? "claude" : "codex")
            // With familiars the workers are wizards in different states, so the sprites play their poses.
            let states = ["working", "idle", "done", "blocked", "working"]
            return TrackerSession(
                id: "w\(index)", title: title, repoName: "Repo", sessionClass: familiars ? classID : "", agent: agent, role: "worker",
                state: familiars ? states[(index - 1) % states.count] : "idle", parentID: "m",
                elapsedSince: familiars ? Date().addingTimeInterval(-776) : nil, healthScore: health,
                mode: tui && index == 1 ? "tui" : "", model: familiars ? "claude-haiku-5-5" : "", reasoningEffort: familiars ? "max" : ""
            )
        }
        let entries = [
            entry(20, 0, "w2", "status", "working"),
            entry(20, 5, "w2", "say", "Understood. I will start by looking at the ticket and the related files."),
            entry(20, 9, "w1", "status", "working"),
            entry(20, 12, "w1", "action", "Bash"),
            entry(21, 1, "w1", "say", "I see the problem. I will spin two sub-agents to debug the problem to see why the first round did not fix the issue."),
            entry(21, 5, "w1", "summon", "Explore"),
            entry(21, 8, "w1", "summon", "general-purpose"),
            entry(21, 30, "w2", "message", "Found a contradiction in the referenced files, I should confirm this with the master."),
            entry(22, 2, "w3", "status", "working"),
            entry(22, 20, "w3", "say", "I will check ABC-123 against the API contract and flag any breaking changes."),
            entry(23, 0, "w4", "status", "working"),
            entry(23, 10, "w4", "action", "Edit"),
            entry(24, 0, "w5", "say", "I will document the new behavior and update the migration notes for ABC-123."),
            entry(25, 0, "w3", "report", "The response format is unchanged."),
            entry(25, 30, "w2", "status", "done"),
            entry(25, 50, "w1", "dismiss", "Explore"),
            entry(25, 55, "w1", "dismiss", "general-purpose"),
            entry(26, 0, "w1", "status", "done"),
            entry(26, 10, "w1", "mode", "tui", reason: "jump"),
            entry(26, 20, "w1", "mode", "headless", reason: "idle"),
            entry(26, 30, "w4", "say", "The regression suite passes. Both the UI fix and the previous patch are covered."),
        ]
        let store = PreviewSamples.attachedLogStore(rows, entries: entries)
        // The design's ticks: Message, Status and Cast, by their dropdown rows.
        if filtered {
            tick([.message, .status, .cast], in: store)
        }
        return store
    }

    /// The dock under its top bar; `menuOpen` adds the dropdown with its cursor on row `cursor`, and `selected` picks a
    /// worker's tab.
    @MainActor
    static func workerLogDockView(menuOpen: Bool, workers: Int = 4, cursor: Int = 0, filtered: Bool = true, selected: String? = nil, fullTranscript: Bool = false, familiars: Bool = false, health: Double? = nil, tui: Bool = false, classID: String = "wizard", stage: WorkerLogSpriteStage? = nil) -> DockShellView {
        let store = workerLogStore(workers: workers, filtered: filtered, familiars: familiars, health: health, tui: tui, classID: classID)
        store.selectWorker(selected)
        if fullTranscript {
            store.toggleFullTranscript()
        }
        if menuOpen {
            store.toggleMenu()
            (0..<cursor).forEach { _ in _ = store.handle(.moveDown) }
        }
        return PreviewSamples.workerLogDock(store, stage: stage)
    }

    /// The All tab with a familiar of `classID` `ticks` entrance ticks into the entrance it plays on its landed pill: the first three workers
    /// stand, the fourth joins. The stage's clock is held where the entrance is, before the dock first shows, so the render is that frame.
    @MainActor
    static func workerLogEntranceDockView(classID: String, ticks: Int) -> DockShellView {
        final class Clock { var now: TimeInterval = 1_000 }
        let clock = Clock()
        let stage = WorkerLogSpriteStage(clock: { clock.now })
        let store = workerLogStore(workers: 4, familiars: true, classID: classID)
        stage.observe(master: store.attachedMasterID, workers: Array(store.workerRows.prefix(3)), tabs: Array(store.workers.prefix(3)), selectedID: nil)
        stage.observe(master: store.attachedMasterID, workers: store.workerRows, tabs: store.workers, selectedID: nil)
        clock.now += MotionStep.standard.seconds + Double(ticks) * TrackerAvatarEntrance.playbackTickSeconds
        return workerLogDockView(menuOpen: false, workers: 4, familiars: true, classID: classID, stage: stage)
    }

    /// The lone worker's entrance ticks to render for a class's focus-size art: the start, the tick whose parts reach highest, the middle, the
    /// last, and one past the end, where the familiar rests.
    @MainActor
    static func loneEntranceTicks(classID: String) -> [(label: String, ticks: Int)] {
        guard let entrance = TrackerAvatarLibrary.workerLogSprites(for: classID, size: .focus)?.animation.entrance else {
            return []
        }
        let reach = (0..<entrance.steps).map { tick in
            entrance.parts.compactMap { $0.steps[tick] }.map { $0.dy + ($0.window?.y0 ?? 0) }.min() ?? 0
        }
        let tallest = reach.indices.min { reach[$0] < reach[$1] } ?? 0
        return [("start", 0), ("tall", tallest), ("mid", entrance.steps / 2), ("end", entrance.steps - 1), ("rest", entrance.steps)]
    }

    /// A master's first worker, `ticks` entrance ticks after it joined: the block opened with its plate and its familiar beside it, as one
    /// worker at the focus size. The stage's clock is held where the entrance is, before the dock first shows, so the render is that frame.
    @MainActor
    static func workerLogLoneEntranceDockView(classID: String, ticks: Int) -> DockShellView {
        final class Clock { var now: TimeInterval = 1_000 }
        let clock = Clock()
        let stage = WorkerLogSpriteStage(clock: { clock.now })
        let store = workerLogStore(workers: 1, familiars: true, classID: classID)
        stage.observe(master: store.attachedMasterID, workers: [], tabs: [], selectedID: nil)
        stage.observe(master: store.attachedMasterID, workers: store.workerRows, tabs: store.workers, selectedID: nil)
        clock.now += (Double(ticks) + 0.5) * TrackerAvatarEntrance.playbackTickSeconds
        return workerLogDockView(menuOpen: false, workers: 1, familiars: true, classID: classID, stage: stage)
    }

    /// A master whose first read is still on its way, with the filter's chip: nothing is under it yet, and it stays
    /// under the top bar.
    @MainActor
    static func workerLogPendingView() -> DockShellView {
        let workers = (1...2).map { PreviewSamples.logWorker("w\($0)", "Worker \($0)", agent: "codex") }
        let store = PreviewSamples.attachedLogStore(workers, entries: nil)
        tick([.message, .status], in: store)
        return PreviewSamples.workerLogDock(store)
    }

    /// Scrolls the first scroll view under `root` to its top, as a user who scrolled all the way up leaves it.
    @MainActor
    static func scrollFeedToTop(_ root: NSView) {
        guard let scrollView = firstScrollView(in: root) else {
            return
        }
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    @MainActor
    static func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView {
            return scrollView
        }
        return view.subviews.lazy.compactMap { firstScrollView(in: $0) }.first
    }

    /// A filter that hides every line of a feed that has some: Cast on the tab of the one worker that never ran a tool.
    /// The chip stays over the empty icon, so its x can clear it, and the tabs stay under it.
    @MainActor
    static func workerLogNothingMatchesView() -> DockShellView {
        let store = workerLogStore(workers: 5)
        store.clearActions()
        store.toggleAction(at: 0)
        store.selectWorker("w5")
        return PreviewSamples.workerLogDock(store)
    }

    /// A worker row as the tag draws it: working for 12m56s on a model and effort the harness reported, the familiar of a
    /// wizard's company on its disc. `elapsedSince` is the instant the turn began.
    static func workerTagRow(
        title: String = "Implement ABC-123",
        state: String = "working",
        lifecycle: String = "active",
        model: String = "claude-haiku-5-5",
        effort: String = "max",
        requestedModel: String = "",
        requestedEffort: String = "",
        sessionClass: String = "wizard",
        mode: String = "tui",
        healthScore: Double? = nil,
        compacting: Bool = false
    ) -> TrackerSession {
        TrackerSession(
            id: "w1", title: title, repoName: "Repo", sessionClass: sessionClass, agent: "claude", role: "worker", state: state,
            lifecycle: lifecycle, parentID: "m", elapsedSince: Date().addingTimeInterval(-775), elapsedSeedMS: 775_000,
            compacting: compacting ? TrackerCompacting(since: Date().addingTimeInterval(-20), trigger: "auto") : nil,
            healthScore: healthScore, mode: mode, model: model, reasoningEffort: effort, requestedModel: requestedModel,
            requestedReasoningEffort: requestedEffort
        )
    }

    /// The worker item as the Worker Log draws it: `model · effort` on the narration strip.
    @MainActor
    static func workerItem(_ row: TrackerSession, title: String) -> some View {
        WorkerItemView(worker: row, title: title, strip: WorkerTag(worker: row, title: title).runtime.joined(separator: " \u{00B7} "))
    }

    /// The tag alone on the dock's fill, 4 clear of the plate at each side and 2 above it, as the PNG is.
    @MainActor
    static func workerTagDesignView(mode: String = "tui") -> some View {
        let row = workerTagRow(title: "worker-title", mode: mode)
        return workerItem(row, title: row.title)
            .padding(.horizontal, 4)
            .padding(.top, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(AppPalette.panel.swiftUI)
    }

    /// One tag per state it can hold: working with a time, idle with none, a worker that reported nothing and shows the
    /// request, one with neither, a stopped one, and a title too long for its line.
    @MainActor
    static func workerTagStatesView() -> some View {
        let rows = [
            workerTagRow(),
            workerTagRow(title: "Idle, no time", state: "idle"),
            workerTagRow(title: "Asked for a model", model: "", effort: "", requestedModel: "claude-haiku-5-5", requestedEffort: "high"),
            workerTagRow(title: "Nothing known, no class", model: "", effort: "", sessionClass: ""),
            workerTagRow(title: "Stopped", state: "stopped", lifecycle: "stopped"),
            workerTagRow(title: "Headless, no badge", mode: "headless"),
            workerTagRow(title: "A model name too long to share its line with the badge", model: "claude-haiku-5-5-with-a-very-long-suffix", effort: "max"),
        ]
        return VStack(alignment: .leading, spacing: Space.item) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                workerItem(row, title: row.title)
            }
            workerItem(workerTagRow(), title: "A worker title that is far too long for its line to hold")
        }
        .padding(Space.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.panel.swiftUI)
    }

    /// A compaction on the worker item: "compacting" where the turn's time stands, beside the TUI badge, on a working worker, an idle one (a manual
    /// compaction), a headless one and one that is not compacting.
    @MainActor
    static func workerTagCompactingView() -> some View {
        let rows = [
            workerTagRow(title: "Compacting while working", compacting: true),
            workerTagRow(title: "Compacting while idle", state: "idle", compacting: true),
            workerTagRow(title: "Compacting, headless", state: "idle", mode: "headless", compacting: true),
            workerTagRow(title: "Compacting, done", state: "done", mode: "headless", compacting: true),
            workerTagRow(title: "Working, not compacting"),
            workerTagRow(title: "Idle, not compacting", state: "idle"),
        ]
        return VStack(alignment: .leading, spacing: Space.item) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                workerItem(row, title: row.title)
            }
        }
        .padding(Space.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.panel.swiftUI)
    }

    /// The Worker Log as `Worker Chat (Worker Focus).png` draws it: the Action chip on Message, Status and Cast, then
    /// the tag of the selected worker's tab, its lines under it and the tabs at the bottom.
    @MainActor
    static func workerLogFocusView(compacting: Bool = false) -> DockShellView {
        let titles = ["Implement ABC-123", "Fix UI Bug", "Review API", "Add Tests", "Update Docs"]
        let workers = titles.enumerated().map { index, title in
            index == 0
                ? workerTagRow(title: title, state: compacting ? "idle" : "working", compacting: compacting)
                : TrackerSession(id: "w\(index + 1)", title: title, repoName: "Repo", sessionClass: "wizard", agent: "claude", role: "worker", parentID: "m")
        }
        let entries = [
            entry(20, 0, "w1", "status", "working"),
            entry(20, 5, "w1", "say", "Understood. I will start by looking at the ticket and the related files."),
            entry(20, 28, "w1", "message", "Found a contradiction in the referenced files, I should confirm this with the master."),
            entry(20, 40, "w1", "report", "Found a contradiction in the referenced files. Waiting for the master to confirm."),
            entry(20, 52, "w1", "say", "Sent a message to the master. Awaiting response."),
            entry(20, 59, "w1", "status", "done"),
        ] + (compacting ? [
            entry(21, 5, "w1", "compact", "compacting", reason: "auto"),
            WorkerFeedEntry(timestamp: "2026-10-07T08:21:46Z", workerID: "w1", kind: "compact", text: "compacted", reason: "auto", durationMS: 41_000),
            entry(22, 10, "w1", "compact", "compacting", reason: "manual"),
            WorkerFeedEntry(timestamp: "2026-10-07T08:22:13Z", workerID: "w1", kind: "compact", text: "failed", reason: "manual", durationMS: 3_000),
            entry(23, 0, "w1", "compact", "compacting", reason: "auto"),
            entry(23, 30, "w1", "compact", "ended", reason: "auto"),
            entry(24, 0, "w1", "compact", "compacting", reason: "manual"),
        ] : [])
        let store = PreviewSamples.attachedLogStore(workers, entries: entries)
        // The design's ticks: Message, Status and Cast, by their dropdown rows.
        tick([.message, .status, .cast], in: store)
        store.selectWorker("w1")
        return PreviewSamples.workerLogDock(store)
    }

    /// The Worker Log as the v3 design draws it: five workers of a Sorcerer's company on three agents (two Claude, two Codex, one Pi), the first
    /// on Claude Sonnet at xhigh with a health score, their lines under the Action chip, and either the All tab or the first worker's.
    @MainActor
    static func workerLogV3View(selectsWorker: Bool) -> DockShellView {
        let named = [("Implement ABC-123", "codex"), ("Fix UI Bug", "claude"), ("Review API", "codex"), ("Add Tests", "claude"), ("Update Docs", "pi")]
        let ids = (1...named.count).map { "qm-12345678\(90 + $0)" }
        let workers = named.enumerated().map { index, worker in
            TrackerSession(
                id: ids[index], title: worker.0, repoName: "Repo", sessionClass: "sorcerer", agent: worker.1, role: "worker",
                state: index == 0 ? "working" : "idle", parentID: "m", elapsedSince: Date().addingTimeInterval(-80),
                healthScore: index == 0 ? 0.55 : nil, mode: "headless", model: index == 0 ? "claude-sonnet-5-5" : "", reasoningEffort: index == 0 ? "xhigh" : ""
            )
        }
        let entries = [
            entry(20, 0, ids[0], "status", "working"),
            entry(20, 5, ids[0], "say", "Understood. I will start by looking at the ticket and the related files."),
            entry(20, 10, ids[1], "say", "Hmm, it seems the changes would revert the previous fix from yesterday. I will confirm with the master."),
            entry(20, 20, ids[0], "message", "Found a contradiction in the referenced files, I should confirm this with the master."),
            entry(20, 30, ids[2], "say", "I will check ABC-123 against the API contract and flag any breaking changes."),
            entry(20, 40, ids[4], "say", "I will document the new behavior and update the migration notes for ABC-123."),
            entry(20, 45, ids[0], "report", "Found a contradiction in the referenced files."),
            entry(20, 52, ids[3], "status", "working"),
            entry(20, 55, ids[0], "say", "Sent a message to the master. Awaiting response."),
            entry(20, 59, ids[0], "status", "done"),
            entry(21, 5, ids[1], "action", "Bash"),
            entry(21, 9, ids[1], "action", "Read"),
            entry(21, 30, ids[4], "status", "done"),
        ]
        let store = PreviewSamples.attachedLogStore(workers, entries: entries)
        tick([.message, .status, .cast], in: store)
        if selectsWorker {
            store.selectWorker(ids[0])
        }
        return PreviewSamples.workerLogDock(store)
    }

    /// The dropdown of `Chat Filter.svg` without its worker section: the keyboard cursor on the first row, every Action
    /// box checked but Cast and Thinking (the design predates Thinking, which sits last).
    @MainActor
    static func workerLogPanelDesignView(hovering: Int? = nil) -> some View {
        var filter = WorkerLogFilter()
        [WorkerLogAction.status, .message].forEach { filter.toggle($0) }
        return WorkerLogFilterPanel(filter: filter, cursor: 0, previewHoveredRow: hovering, onToggle: { _ in })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppPalette.window.swiftUI)
    }

    /// The Action chip of `Selected Filter Item.svg` at its coordinates, with one action ticked and with four, worded as Core
    /// words them.
    @MainActor
    static func workerLogChipsDesignView() -> some View {
        var one = WorkerLogFilter()
        one.toggle(.status)
        var four = WorkerLogFilter()
        [WorkerLogAction.cast, .status, .thinking, .message].forEach { four.toggle($0) }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach([one, four].compactMap(\.actionSummary), id: \.self) { summary in
                WorkerLogChipRow(summary: summary, onClear: {})
            }
        }
        // Each row pads 20 in and 5 down; the design's chips sit 11 in and start 11 down.
        .offset(x: 11 - WorkerChatMetrics.inset, y: 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// One wizard's familiar entering on its pill, at `ticks` playback ticks from the pill landing, left to right: the same figure and pill in each.
    @MainActor
    static func workerLogEntranceView() -> some View {
        let familiar = WorkerLogSpriteStage.Familiar(id: "w1", classID: "wizard", pose: .idle, beat: 0, finish: nil, enter: nil)
        let tick = TrackerAvatarEntrance.playbackTickSeconds
        let ticks = [0, 2, 4, 6, 8, 10, 14]
        return HStack(alignment: .bottom, spacing: Space.item) {
            ForEach(ticks, id: \.self) { count in
                VStack(spacing: WorkerLogTabMetrics.bandGap) {
                    ZStack(alignment: .bottom) {
                        WorkerLogFamiliarView(familiar: familiar, size: .tab, displayScale: 2, entrance: Double(count) * tick)
                    }
                    .frame(width: 80, height: 100, alignment: .bottom)
                    PillTab(title: "tick \(count)", icon: nil, look: .tab(selected: false, areaFocused: true), selected: false, help: "", accessibilityLabel: "", width: 80)
                }
            }
        }
        .padding(Space.item)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .background(AppPalette.panel.swiftUI)
    }

    /// The chat feed's rows (static, so the off-screen renderer sees them all) over the dock's panel fill.
    @MainActor
    static func workerChatView() -> some View {
        let store = workerChatStore()
        return VStack(alignment: .leading, spacing: 0) { WorkerChatRows(lines: store.lines) }
            .padding(WorkerChatMetrics.inset)
            .frame(maxHeight: .infinity, alignment: .top)
            .frame(width: DockWidthPreference.panelWidth)
            .background(AppPalette.panel.swiftUI)
    }

    /// The real scrolling feed at the dock's width, for checking the bottom anchor.
    @MainActor
    static func workerChatFeedView(rounds: Int, entryLimit: Int? = nil) -> some View {
        let store = workerChatStore(rounds: rounds, entryLimit: entryLimit)
        return WorkerChatFeedView(lines: store.lines, revision: store.revision, trimCount: store.trimCount, appended: store.lastUpdateAppended)
            .frame(width: DockWidthPreference.panelWidth)
            .background(AppPalette.panel.swiftUI)
    }

    /// One item in the frame of `Chat Item.svg`: time, logo, bold name, text. No padding, so the
    /// geometry lands on the SVG's own coordinates.
    @MainActor
    static func chatItemDesignView() -> some View {
        WorkerChatRows(lines: [
            WorkerChatLine(id: "design", time: "08:20", agent: "codex", segments: [
                WorkerChatSegment("Worker name:", .name),
                WorkerChatSegment(" Finished the task given and reported to the master.", .normal),
            ]),
        ])
        .frame(width: 480, height: 32, alignment: .topLeading)
    }

    /// The five text variants of `Chat Item Text.svg`. The artboard has no time column, so the item's left
    /// edge (where the time would start) sits at its 1pt border: the name lands at x 62 and wrapped lines
    /// start at x 11, under the time. The plain item still wraps after "and": its first line is as wide as before.
    @MainActor
    static func chatItemTextDesignView() -> some View {
        let plain = [WorkerChatSegment("Worker name:", .name), WorkerChatSegment(" Finished the task given and reported to the master.", .normal)]
        return WorkerChatRows(lines: [
            WorkerChatLine(id: "plain", time: "", agent: "", segments: plain),
            WorkerChatLine(id: "status", time: "", agent: "", segments: [
                WorkerChatSegment("Worker Name:", .name),
                WorkerChatSegment(" [Awoken]", .working),
            ]),
            WorkerChatLine(id: "cast", time: "", agent: "", segments: [
                WorkerChatSegment("Worker Name:", .name),
                WorkerChatSegment(" [Bash](x2) [Edit](x4)", .rarity(.common)),
                WorkerChatSegment(" swift test", .normal),
            ]),
            WorkerChatLine(id: "used", time: "", agent: "", segments: [
                WorkerChatSegment("Worker Name:", .name),
                WorkerChatSegment(" [\(WorkerChatLineBuilder.reportItem)]", .rarity(.rare)),
                WorkerChatSegment(" The fix is in.", .normal),
            ]),
            WorkerChatLine(id: "received", time: "", agent: "", segments: [
                WorkerChatSegment("Worker Name:", .name),
                WorkerChatSegment(" [\(WorkerChatLineBuilder.ordersItem)]", .rarity(.epic)),
                WorkerChatSegment(" Fix the failing test.", .normal),
            ]),
        ])
        .padding(WorkerChatMetrics.inset)
        .frame(width: 441, alignment: .leading)
        .offset(x: 1 - WorkerChatMetrics.inset, y: 1)
        .frame(width: 441, height: 174, alignment: .topLeading)
    }

    /// One item with its time, three lines long at the worker chat dock's width: wrapped lines should run under the time.
    @MainActor
    static func chatItemWrappedView() -> some View {
        WorkerChatRows(lines: [
            WorkerChatLine(id: "wrapped", time: "08:20", agent: "codex", segments: [
                WorkerChatSegment("Worker name:", .name),
                WorkerChatSegment(" Finished the task given and reported to the master, then waited for the review while the tests ran again on the branch and the merge completed.", .normal),
            ]),
        ])
        .padding(WorkerChatMetrics.inset)
        .frame(width: DockWidthPreference.panelWidth, alignment: .leading)
        .background(AppPalette.panel.swiftUI)
    }
}
#endif
