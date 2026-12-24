import Foundation
import Observation

/// One `worker_feed` pull. The cursors are the backend's own, sent back unchanged: the state log's, and the thinking
/// log's apart from them. Every pull asks for thinking (`include_thinking`); a backend that does not know the field
/// ignores it and sends none.
public struct WorkerFeedRequest: Equatable {
    public let masterID: String
    public let cursors: [String: WorkerFeedCursor]
    public let thinkingCursors: [String: WorkerFeedCursor]
    public let visibleWorkerIDs: [String]
    let generation: Int

    public func jsonObject(id: String) -> [String: Any] {
        [
            "id": id,
            "method": "worker_feed",
            "data": [
                "master_id": masterID,
                "cursors": Self.cursorObjects(cursors),
                "include_thinking": true,
                "thinking_cursors": Self.cursorObjects(thinkingCursors),
                "visible_worker_ids": visibleWorkerIDs,
            ] as [String: Any],
        ]
    }

    private static func cursorObjects(_ cursors: [String: WorkerFeedCursor]) -> [String: Any] {
        cursors.mapValues { cursor in
            ["offset": cursor.offset, "file_id": cursor.fileID ?? ""] as [String: Any]
        }
    }
}

/// The worker chat feed for an attached master and its workers. It owns the cursors, the bounded
/// history and the rendered `lines`; the app only executes requests and feeds responses back.
///
/// The log filter (the Action boxes and the selected worker tab) narrows the records before the runs and orders are folded,
/// so a line it hides never splits a fold: with Thinking hidden a Cast run folds across the thinking between its calls, and
/// with another worker's lines hidden a worker's run folds across them. The pairs (`WorkerChatPairs`) are folded before the
/// filter, so a paired line reads the same under any filter. The line trim still counts every built line,
/// shown or not, so a filter never changes what history is kept.
/// The Action ticks are app-wide: one selection shared by every master, kept when the attached master changes. The
/// selected worker tab names that master's workers, so each master remembers its own. Both live in memory only.
///
/// Pull policy: a request is handed out when the dock is visible and the attached master changed,
/// the dock just opened, a worker changed, or the last response said `has_more`. At most one
/// request is in flight; a change that arrives meanwhile is picked up by the next one.
///
/// A store made `recordsOnly` keeps the cursors and the bounded records and serves `recentLines`, but builds none of the history
/// above: `lines` stays empty. The Dashboard's per-master stores are these, since it draws a worker's newest few lines from the
/// records and never the Worker Log's history.
///
/// Not thread-safe; callers use it on the main thread.
@Observable
public final class WorkerChatStore {
    /// History grows to this many rendered lines, then trims back to `trimTarget` in one update. The feed lays out
    /// every line (a plain VStack, for exact heights), so a switch costs time in proportion to these.
    public static let maxLines = 200
    public static let trimTarget = 150
    /// Raw records kept for the visible feed. Folded actions keep their records, so a run can grow without
    /// adding lines; this bounds each rebuild even when no line trim fires. Twice `maxLines`, so one-line
    /// entries still reach the line trim first.
    public static let maxRecords = 2 * maxLines
    /// The hidden workers' share of one response's first reads, as the backend caps it (`workerfeed.InitialHiddenEntryLimit`).
    /// A response with fewer hidden entries lost none to that cap.
    static let initialHiddenEntryLimit = 150

    /// The lines of the records `filter` allows, folded as if the others did not exist.
    public private(set) var lines: [WorkerChatLine] = []
    public private(set) var isAttached = false
    /// Whether the current master's first read has come back whole: no worker's log failed and nothing is left to read. A
    /// reset clears it, so a switch to a master with activity never reads as empty while its first reply is on its way.
    private var hasLoaded = false
    /// The feed is known to have nothing in it: a whole read came back and added no lines. Before that (a read pending,
    /// failed or partial) the chat is blank rather than empty, and `readNotice` says what went wrong. A filter that hides
    /// every line leaves nothing to list too, and the feed has lines then, so it needs no whole read.
    public var isKnownEmpty: Bool { lines.isEmpty && (hasLoaded || !allLines.isEmpty) }
    /// Why the feed shows nothing, once `isKnownEmpty`: the filter hid every built line, or nothing has been read yet.
    public var emptyReason: ListEmptyReason { ListEmptyReason.of(total: allLines.count, shown: lines.count) }
    public private(set) var filter = WorkerLogFilter()
    public private(set) var menu = WorkerLogMenu()
    /// The attached master's workers, in the order the tracker shows them: the tab row's tabs after All.
    public private(set) var workers: [WorkerLogWorker] = []
    /// The attached master's worker rows as the last sync saw them, in the tracker's order: the tag and the familiars draw from them. Kept
    /// only when a row changed, so a sync that changes nothing invalidates nothing.
    public private(set) var workerRows: [TrackerSession] = []
    /// Whether the tab row shows: from two workers on. The view, the dropdown's room and the tab keys all follow this.
    public var showsTabs: Bool { WorkerLogFilter.showsTabs(for: workers) }
    /// The All tab's marker: one disc per agent with workers under the attached master, each with its count.
    public var agentStack: [WorkerLogAgentStack.Entry] { WorkerLogAgentStack.entries(agents: workerRows.map(\.agent)) }
    /// The worker tag under the Action chip: the selected tab's worker, or a master's only worker. Nil on the All tab, and
    /// with no worker attached. It follows the worker's row, so it changes as the worker's state, model and turn do.
    public private(set) var tag: WorkerTag?
    /// A single muted notice naming the workers whose log the last pull couldn't read; cleared by a clean pull.
    public private(set) var readNotice: String?
    /// Changes with every replacement of `lines` and every re-layout of them (`isFullTranscript`, `openedLineIDs`), so a view
    /// can tell one update from the next.
    public private(set) var revision = 0
    /// Counts the updates that trimmed or replaced `lines` (a filter change) or re-laid them out, so a view can tell those
    /// from an arrival.
    public private(set) var trimCount = 0
    /// Whether the last update only added lines at the end, so the new ones sit below the old ones.
    public private(set) var lastUpdateAppended = false
    /// Whether the log shows every line in full. Off is the compact view, where each line is cut to its kind's
    /// `WorkerChatLineKind.compactLimit`. `saveFullTranscript` gets each change.
    public private(set) var isFullTranscript: Bool
    /// The cut lines the user opened, by line id. In memory only; an id leaves the set with its line.
    public private(set) var openedLineIDs: Set<String> = []

    /// Counts the changes `recentLines` depends on: records arriving, trimmed or dropped, the workers' names and agents, and a reset.
    /// A reader that keeps `recentLines` output compares this to know when to ask again. Not tracked: reading it observes nothing.
    @ObservationIgnored public private(set) var recordsRevision = 0
    @ObservationIgnored private let recordsOnly: Bool
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let homeDirectory: String
    @ObservationIgnored private let saveFullTranscript: (Bool) -> Void
    @ObservationIgnored private var masterID: String?
    /// The attached master whose workers the log shows, nil with none.
    public var attachedMasterID: String? { isAttached ? masterID : nil }
    @ObservationIgnored private var selectedSessionID: String?
    @ObservationIgnored private var readErrorWorkerIDs: [String] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var cursors: [String: WorkerFeedCursor] = [:]
    /// The position in each worker's thinking log, kept apart from `cursors` as the backend does.
    @ObservationIgnored private var thinkingCursors: [String: WorkerFeedCursor] = [:]
    @ObservationIgnored private var records: [WorkerChatRecord] = []
    /// Workers first read as hidden that were still hidden when merged. One that is visible when a response arrives is read
    /// again, since the hidden cap and the client's own hidden trim may have cut its history.
    @ObservationIgnored private var hiddenInitialWorkers: Set<String> = []
    /// The records behind each line of `allLines`, in line order.
    @ObservationIgnored private var lineSources: [[Int]] = []
    /// The records behind each line of `lines`, in line order, so a rebuild can tell when a shown line is gone.
    @ObservationIgnored private var shownSources: [[Int]] = []
    /// Every line built from all the records, before the filter; `lineSources` runs parallel to it. The line trim and the
    /// empty reason count these. Tracked, since `isKnownEmpty` reads it.
    private var allLines: [WorkerChatLine] = []
    /// Each master's selected worker tab, by master id; a master on the All tab has no entry.
    @ObservationIgnored private var savedWorkerTabs: [String: String] = [:]
    @ObservationIgnored private var workerOrder: [String] = []
    @ObservationIgnored private var nextSequence = 0
    @ObservationIgnored private var trackerNames: [String: String] = [:]
    @ObservationIgnored private var feedNames: [String: String] = [:]
    @ObservationIgnored private var agents: [String: String] = [:]
    @ObservationIgnored private var fingerprint = ""
    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var pullWanted = false
    @ObservationIgnored private var inFlight = false

    /// `homeDirectory` is the folder every line shows as `~`. `recordsOnly` is explained on the type.
    public init(
        calendar: Calendar = .autoupdatingCurrent,
        homeDirectory: String = NSHomeDirectory(),
        isFullTranscript: Bool = false,
        recordsOnly: Bool = false,
        saveFullTranscript: @escaping (Bool) -> Void = { _ in }
    ) {
        self.recordsOnly = recordsOnly
        self.calendar = calendar
        self.homeDirectory = homeDirectory
        self.isFullTranscript = isFullTranscript
        self.saveFullTranscript = saveFullTranscript
    }

    public func toggleMenu() {
        guard isAttached else {
            return
        }
        menu.toggleOpen()
    }

    public func closeMenu() {
        guard menu.isOpen else {
            return
        }
        menu.close()
    }

    /// Switches between the compact view and the full transcript. Both show the same lines, so only their drawing changes.
    public func toggleFullTranscript() {
        isFullTranscript.toggle()
        saveFullTranscript(isFullTranscript)
        relayout()
    }

    /// Opens a cut line, or closes an open one, on a click. Only a line the compact view can cut takes a click, so a click
    /// does nothing in the full transcript or on a line that is never cut.
    public func toggleLineOpen(_ id: String) {
        guard let line = lines.first(where: { $0.id == id }), line.opensOnClick(fullTranscript: isFullTranscript) else {
            return
        }
        if !openedLineIDs.insert(id).inserted {
            openedLineIDs.remove(id)
        }
        relayout()
    }

    /// Toggles the Action box at `index` and puts the cursor on it.
    public func toggleAction(at index: Int) {
        let actions = WorkerLogAction.allCases
        guard isAttached, actions.indices.contains(index) else {
            return
        }
        menu.setCursor(index, rowCount: actions.count)
        toggleAction(actions[index])
    }

    /// Toggles an Action box with or without a master attached: the ticks are app-wide, so another surface (the Dashboard)
    /// ticks them too, and the log shows them when it next attaches.
    public func toggleAction(_ action: WorkerLogAction) {
        filter.toggle(action)
        refilter()
    }

    public func clearActions() {
        filter.clearActions()
        refilter()
    }

    /// Selects a worker's tab, or All with nil. Without a tab row, or for a worker that isn't the master's, a worker
    /// selects nothing.
    public func selectWorker(_ id: String?) {
        guard isAttached, id == nil || (showsTabs && workers.contains(where: { $0.id == id })) else {
            return
        }
        filter.selectWorker(id)
        refilter()
    }

    /// Moves the selected tab by `delta`, wrapping. Without a tab row there is nothing to move.
    public func moveTab(by delta: Int) {
        guard isAttached, showsTabs else {
            return
        }
        filter.moveTab(delta, in: workers)
        refilter()
    }

    /// The step a window-wide tab chord takes, or nil when it does nothing. The chords work from anywhere, so they step only
    /// while the Worker Log is on screen (`logShown`: its panel is open and Zen Mode is off) and the attached master has a tab
    /// row. Otherwise the press passes on untouched.
    public func windowTabStep(for chord: WorkerLogTabChord, logShown: Bool) -> Int? {
        guard logShown, isAttached, showsTabs else {
            return nil
        }
        return chord.delta
    }

    /// Return opens the only worker or the selected worker. The Action dropdown uses Return to tick its rows.
    public func workerSessionIDToAttach(for command: ListCommand?) -> String? {
        guard command == .open else {
            return nil
        }
        return selectedWorkerID
    }

    /// The session action a key asks for, and the worker it acts on: the only worker, or the selected tab's. The All tab of
    /// several workers has none, so the press passes on, and so does any press while the dropdown is open.
    public func sessionAction(for command: ListCommand?) -> (action: WorkerLogSessionAction, sessionID: String)? {
        guard let action = WorkerLogSessionAction(command), let sessionID = selectedWorkerID else {
            return nil
        }
        return (action, sessionID)
    }

    /// The worker the log's keys act on: a master's only worker (its tabs are hidden), else the selected tab's worker.
    private var selectedWorkerID: String? {
        guard isAttached, !menu.isOpen else {
            return nil
        }
        return workers.count == 1 ? workers.first?.id : filter.workerID
    }

    /// Whether the key was the Worker Log's: the dropdown's keys are only while it is open, and the tab keys only while
    /// there is a tab row, so they pass through otherwise (the dropdown stays open when they switch the tab).
    public func handle(_ key: WorkerLogFilterKey) -> Bool {
        guard isAttached else {
            return false
        }
        switch key {
        case .toggleMenu:
            toggleMenu()
        case .toggleTranscript:
            toggleFullTranscript()
        case .previousTab, .nextTab:
            guard showsTabs else {
                return false
            }
            moveTab(by: key == .nextTab ? 1 : -1)
        case .close, .moveUp, .moveDown, .toggleRow:
            guard menu.isOpen else {
                return false
            }
            handleMenuKey(key)
        }
        return true
    }

    private func handleMenuKey(_ key: WorkerLogFilterKey) {
        let rowCount = WorkerLogAction.allCases.count
        switch key {
        case .close: closeMenu()
        case .moveUp: menu.moveCursor(by: -1, rowCount: rowCount)
        case .moveDown: menu.moveCursor(by: 1, rowCount: rowCount)
        case .toggleRow: toggleAction(at: menu.cursor)
        case .toggleMenu, .toggleTranscript, .previousTab, .nextTab: break
        }
    }

    /// The most records of one worker `recentLines` draws lines from: enough that a run of tool calls folds into its few lines.
    /// The pairs are folded over all the worker's records first, so a turn longer than this keeps its time.
    public static let recentRecordLimit = 40

    /// A worker's newest `limit` lines, folded as its own tab folds them (no other worker's line splits a run, none leads with
    /// its name), from the records the store holds. A log action in `excluding` is left out before the fold, as the filter
    /// leaves one out. Oldest first. Empty for a worker the store holds nothing for.
    public func recentLines(forWorker id: String, limit: Int, excluding: Set<WorkerLogAction> = []) -> [WorkerChatLine] {
        let mine = records.filter { $0.workerID == id }
        guard !mine.isEmpty, limit > 0 else {
            return []
        }
        let names = feedNames.merging(trackerNames) { _, tracker in tracker }
        let build = WorkerChatLineBuilder.build(
            from: mine, showing: { !excluding.contains($0.kind.logAction) }, newestRecords: Self.recentRecordLimit,
            names: names, agents: agents, calendar: calendar, home: homeDirectory, showsNames: false
        )
        return Array(build.lines.suffix(limit))
    }

    /// Call on every runtime update and dock change. Returns the pull to run now, if any.
    public func sync(selectedSessionID: String?, sessions: [TrackerSession], isVisible: Bool) -> WorkerFeedRequest? {
        guard isVisible else {
            self.selectedSessionID = selectedSessionID
            self.isVisible = false
            return nil
        }
        let nextMasterID = Self.masterID(selectedSessionID: selectedSessionID, sessions: sessions)
        if nextMasterID != masterID {
            reset(to: nextMasterID)
        }
        let attachmentChanged = selectedSessionID != self.selectedSessionID
        self.selectedSessionID = selectedSessionID
        if (isVisible && !self.isVisible)
            || (attachmentChanged && nextMasterID != nil)
            || readErrorWorkerIDs.contains(where: { agents[$0] != nil }) {
            pullWanted = true
        }
        self.isVisible = isVisible

        let group = masterID.map { id in sessions.filter { $0.parentID == id } } ?? []
        let nextFingerprint = Self.fingerprint(of: group)
        if nextFingerprint != fingerprint {
            fingerprint = nextFingerprint
            pullWanted = masterID != nil
        }
        if group != workerRows {
            workerRows = group
        }
        updateWorkerInfo(group)
        refreshTag()
        return nextRequest()
    }

    /// Applies a response and returns the follow-up pull (`has_more`, or a change seen meanwhile).
    public func receive(_ payload: WorkerFeedPayload, for request: WorkerFeedRequest) -> WorkerFeedRequest? {
        guard request.generation == generation else {
            return nil
        }
        inFlight = false
        // A worker's first read draws on the backend's shared history budget: 400 entries across the visible workers
        // read beside it, 150 across the hidden ones. Each result holds that worker's own newest entries and the client
        // trims to the same caps after every merge, so separate first reads give what one joint read would. Only a
        // worker read under the hidden budget that is visible now can have got less than it is owed. It is read again
        // when the hidden cap may have cut its history: this response's hidden entries reached it, or the worker was
        // read hidden and stayed hidden (the client trims hidden records too).
        let visibleWorkers = Set(workerOrder)
        let visibleAtRequest = Set(request.visibleWorkerIDs)
        let readFromStart = Set(payload.cursors.filter { workerID, cursor in
            Self.isInitial(request.cursors[workerID]) && !Self.isInitial(cursor)
        }.keys)
        let hiddenEntries = payload.entries.reduce(0) { visibleAtRequest.contains($1.workerID) ? $0 : $0 + 1 }
        var initialWorkersToReread = hiddenInitialWorkers.intersection(visibleWorkers)
        if hiddenEntries >= Self.initialHiddenEntryLimit {
            initialWorkersToReread.formUnion(readFromStart.subtracting(visibleAtRequest).intersection(visibleWorkers))
        }
        hiddenInitialWorkers.subtract(initialWorkersToReread)
        for workerID in readFromStart.subtracting(initialWorkersToReread) {
            if visibleAtRequest.contains(workerID) || visibleWorkers.contains(workerID) {
                hiddenInitialWorkers.remove(workerID)
            } else {
                hiddenInitialWorkers.insert(workerID)
            }
        }
        if !initialWorkersToReread.isEmpty {
            cursors = cursors.filter { !initialWorkersToReread.contains($0.key) }
            thinkingCursors = thinkingCursors.filter { !initialWorkersToReread.contains($0.key) }
            records.removeAll { initialWorkersToReread.contains($0.workerID) }
            hasLoaded = false
            pullWanted = true
            rebuild()
        }
        for (workerID, cursor) in payload.cursors {
            if !initialWorkersToReread.contains(workerID) {
                cursors[workerID] = cursor
            }
        }
        for (workerID, cursor) in payload.thinkingCursors {
            if !initialWorkersToReread.contains(workerID) {
                thinkingCursors[workerID] = cursor
            }
        }
        let hasMore = payload.hasMore.contains { workerID, hasMore in
            hasMore && !initialWorkersToReread.contains(workerID)
        }
        if hasMore {
            pullWanted = true
        }
        let previousErrors = readErrorWorkerIDs
        readErrorWorkerIDs = (payload.errors ?? [:]).keys.sorted()
        if readErrorWorkerIDs.isEmpty && !hasMore && initialWorkersToReread.isEmpty {
            hasLoaded = true
        }
        let entries = payload.entries.filter { !initialWorkersToReread.contains($0.workerID) }
        if !entries.isEmpty {
            merge(entries)
        } else if previousErrors != readErrorWorkerIDs {
            updateReadNotice()
        }
        return nextRequest()
    }

    private static func isInitial(_ cursor: WorkerFeedCursor?) -> Bool {
        cursor?.fileID?.isEmpty ?? true
    }

    /// A failed pull is retried by the next `sync`.
    public func fail(_ request: WorkerFeedRequest) {
        guard request.generation == generation else {
            return
        }
        inFlight = false
        pullWanted = true
    }

    private func nextRequest() -> WorkerFeedRequest? {
        guard let masterID, isVisible, pullWanted, !inFlight else {
            return nil
        }
        pullWanted = false
        inFlight = true
        return WorkerFeedRequest(masterID: masterID, cursors: cursors, thinkingCursors: thinkingCursors, visibleWorkerIDs: workerOrder, generation: generation)
    }

    private func reset(to nextMasterID: String?) {
        if let masterID {
            savedWorkerTabs[masterID] = filter.workerID
        }
        masterID = nextMasterID
        isAttached = nextMasterID != nil
        hasLoaded = false
        filter.selectWorker(nextMasterID.flatMap { savedWorkerTabs[$0] })
        menu = WorkerLogMenu()
        workers = []
        workerOrder = []
        workerRows = []
        tag = nil
        allLines = []
        openedLineIDs = []
        generation += 1
        recordsRevision &+= 1
        cursors = [:]
        thinkingCursors = [:]
        records = []
        hiddenInitialWorkers = []
        feedNames = [:]
        readErrorWorkerIDs = []
        readNotice = nil
        fingerprint = ""
        pullWanted = false
        inFlight = false
        lineSources = []
        shownSources = []
        setLines([])
    }

    private func updateWorkerInfo(_ group: [TrackerSession]) {
        var names: [String: String] = [:]
        var nextAgents: [String: String] = [:]
        for worker in group {
            let title = worker.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                names[worker.id] = title
            }
            nextAgents[worker.id] = worker.agent
        }
        let nextOrder = group.map(\.id)
        guard names != trackerNames || nextAgents != agents || nextOrder != workerOrder else {
            return
        }
        trackerNames = names
        agents = nextAgents
        workerOrder = nextOrder
        rebuild()
    }

    private func merge(_ entries: [WorkerFeedEntry]) {
        var changed = false
        for entry in entries {
            guard let timestamp = Self.parseTimestamp(entry.timestamp),
                  let kind = Self.recordKind(for: entry) else {
                continue
            }
            changed = true
            if let title = entry.workerTitle, !title.isEmpty {
                feedNames[entry.workerID] = title
            }
            var record = WorkerChatRecord(
                sequence: nextSequence,
                timestamp: timestamp,
                workerID: entry.workerID,
                kind: kind,
                text: entry.text
            )
            record.subagentID = entry.subagentID ?? ""
            switch kind {
            case .action(let tool):
                record.detail = WorkerChatLineBuilder.castDetail(summary: entry.summary ?? "", tool: tool)
            case .status(.blocked):
                record.detail = (entry.reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            case .summon:
                record.detail = (entry.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            default:
                break
            }
            records.append(record)
            nextSequence += 1
        }
        // Entries that were all skipped (no kind, no time) leave the records as they were.
        guard changed else {
            return
        }
        records.sort { ($0.timestamp, $0.sequence) < ($1.timestamp, $1.sequence) }
        rebuild()
    }

    private func rebuild() {
        recordsRevision &+= 1
        let names = feedNames.merging(trackerNames) { _, tracker in tracker }
        let filterChanged = refreshWorkers(names: names)
        if recordsOnly {
            trimRecords()
            updateReadNotice()
            refreshTag()
            return
        }
        let visible = records.filter { agents[$0.workerID] != nil }
        var visibleKept = Array(visible.suffix(Self.maxRecords))
        let hiddenKept = Array(records.filter { agents[$0.workerID] == nil }.suffix(Self.trimTarget))
        var build = WorkerChatLineBuilder.build(from: visibleKept, names: names, agents: agents, calendar: calendar, home: homeDirectory)
        var didTrim = capRemovedShownLine(from: visible, keeping: visibleKept.count)
        if build.lines.count > Self.maxLines {
            // A trim of hidden lines changes nothing on screen, so it doesn't count.
            didTrim = didTrim || build.lines.dropLast(Self.trimTarget).contains(where: filter.allows)
            build = build.newest(Self.trimTarget)
            // A trimmed line's records go with it, even ones that sort after the kept lines.
            let kept = Set(build.sources.joined())
            visibleKept = visibleKept.filter { kept.contains($0.sequence) }
            // Built again from what is kept, so a line never notes something (a Done's turn start) the next build cannot.
            build = WorkerChatLineBuilder.build(from: visibleKept, names: names, agents: agents, calendar: calendar, home: homeDirectory)
        }
        if didTrim {
            trimCount += 1
        }
        // ponytail: visible history is bounded by maxRecords and the line trim; hidden history keeps trimTarget records.
        records = (visibleKept + hiddenKept).sorted { ($0.timestamp, $0.sequence) < ($1.timestamp, $1.sequence) }
        lineSources = build.sources
        allLines = build.lines
        setShown(from: visibleKept, names: names, replaced: filterChanged)
        pruneOpenedLines()
        updateReadNotice()
        refreshTag()
    }

    /// The bounded history of a `recordsOnly` store: the same record caps as `rebuild`, with no line trim, since there are no lines.
    private func trimRecords() {
        let visible = records.filter { agents[$0.workerID] != nil }
        let hidden = records.filter { agents[$0.workerID] == nil }
        guard visible.count > Self.maxRecords || hidden.count > Self.trimTarget else {
            return
        }
        records = (visible.suffix(Self.maxRecords) + hidden.suffix(Self.trimTarget)).sorted { ($0.timestamp, $0.sequence) < ($1.timestamp, $1.sequence) }
    }

    /// Brings `workers` up to date with the tracker and falls back to All when the selected worker is gone. Returns
    /// whether that changed the filter.
    private func refreshWorkers(names: [String: String]) -> Bool {
        let nextWorkers = workerOrder.map { id in
            WorkerLogWorker(id: id, name: WorkerChatLineBuilder.displayName(names[id] ?? id))
        }
        if nextWorkers != workers {
            workers = nextWorkers
        }
        let before = filter
        filter.reconcile(with: workers)
        return filter != before
    }

    private func refilter() {
        let names = feedNames.merging(trackerNames) { _, tracker in tracker }
        setShown(from: records.filter { agents[$0.workerID] != nil }, names: names, replaced: true)
        pruneOpenedLines()
        refreshTag()
    }

    /// Sets the lines on screen from the visible workers' `kept` records. With nothing narrowed they are the lines already
    /// built; otherwise they are built again with the filter, so the fold rules run over what is shown and a hidden record
    /// leaves a run, or an orders line and its Working status, whole. A line's id is still its first record's sequence.
    private func setShown(from kept: [WorkerChatRecord], names: [String: String], replaced: Bool) {
        guard filter.narrows else {
            shownSources = lineSources
            setLines(allLines, replaced: replaced)
            return
        }
        let shown = WorkerChatLineBuilder.build(
            from: kept, showing: filter.allows, names: names, agents: agents, calendar: calendar, home: homeDirectory, showsNames: filter.workerID == nil
        )
        shownSources = shown.sources
        setLines(shown.lines, replaced: replaced)
    }

    /// Sets the tag only when it changed, so a sync that changes nothing the tag shows invalidates nothing.
    private func refreshTag() {
        let next = WorkerTag.resolve(workers: workers, selectedID: filter.workerID, rows: workerRows)
        if next != tag {
            tag = next
        }
    }

    /// True when the raw-record cap dropped every record of a line on screen. The cap drops the oldest
    /// records, so this is an eviction at the top, which the follower must not glide. Partly evicted runs
    /// keep their line and don't count.
    private func capRemovedShownLine(from visible: [WorkerChatRecord], keeping kept: Int) -> Bool {
        let evicted = Set(visible.prefix(visible.count - kept).map(\.sequence))
        guard !evicted.isEmpty else {
            return false
        }
        return shownSources.contains { sources in
            sources.allSatisfy(evicted.contains)
        }
    }

    /// `replaced` marks a change of the filter: its lines are no arrival, and no trim either, but the view treats
    /// them alike (no fade-in, no glide).
    private func setLines(_ next: [WorkerChatLine], replaced: Bool = false) {
        guard next != lines else {
            return
        }
        lastUpdateAppended = !replaced && next.starts(with: lines)
        if replaced {
            trimCount += 1
        }
        lines = next
        revision += 1
    }

    /// Re-lays out the lines on screen without changing them: the mode switch, or a cut line opened or closed. The view
    /// treats it as a replacement (no fade-in, no glide), as it does a filter change.
    private func relayout() {
        revision += 1
        trimCount += 1
        lastUpdateAppended = false
    }

    /// Drops the opened lines that are in neither the history nor the lines on screen, so the set is no bigger than the
    /// lines it can name. A filter hides a line without dropping it, so its opened state survives the filter.
    private func pruneOpenedLines() {
        guard !openedLineIDs.isEmpty else {
            return
        }
        let live = Set(allLines.map(\.id)).union(lines.map(\.id))
        let kept = openedLineIDs.intersection(live)
        if kept != openedLineIDs {
            openedLineIDs = kept
        }
    }

    private func updateReadNotice() {
        let names = feedNames.merging(trackerNames) { _, tracker in tracker }
        let currentErrors = readErrorWorkerIDs.filter { agents[$0] != nil }
        let notice = Self.readNotice(for: currentErrors.map { WorkerChatLineBuilder.displayName(names[$0] ?? $0) })
        if notice != readNotice {
            readNotice = notice
        }
    }

    private static let maxNamedInReadNotice = 2

    private static func readNotice(for names: [String]) -> String? {
        guard let first = names.first else {
            return nil
        }
        guard names.count > 1 else {
            return "Couldn't read \(first)'s activity"
        }
        let listed = names.prefix(maxNamedInReadNotice).joined(separator: ", ")
        let hidden = names.count - maxNamedInReadNotice
        return "Couldn't read activity for \(listed)" + (hidden > 0 ? " (+\(hidden))" : "")
    }

    private static func masterID(selectedSessionID: String?, sessions: [TrackerSession]) -> String? {
        guard let selectedSessionID,
              let selected = sessions.first(where: { $0.id == selectedSessionID }) else {
            return nil
        }
        switch SessionRoleKind(role: selected.role) {
        case .master:
            return selected.id
        case .worker, .shell, .tmux, .orphan:
            return nil
        }
    }

    private static func fingerprint(of workers: [TrackerSession]) -> String {
        workers
            .sorted { $0.id < $1.id }
            .map { "\($0.id)|\($0.lastChatAt.map { String($0.timeIntervalSince1970) } ?? "nil")" }
            .joined(separator: "\n")
    }

    private static func recordKind(for entry: WorkerFeedEntry) -> WorkerChatRecord.Kind? {
        let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return nil
        }
        switch entry.kind {
        case "status":
            switch text.lowercased() {
            case "working": return .status(.working)
            case "done": return .done(closing: "")
            case "blocked": return .status(.blocked)
            default: return nil
            }
        case "action": return .action(tool: text)
        case "say": return .say
        case "message": return .message
        case "thinking": return .thinking
        case "report": return .report
        case "instructions": return .instructions
        case "summon": return .summon
        case "dismiss": return .dismiss
        case "task": return .subagentTask
        case "mode":
            switch text {
            case HeadlessJump.tuiMode: return .mode(toTUI: true, idle: false)
            case HeadlessJump.headlessMode: return .mode(toTUI: false, idle: entry.reason == "idle")
            default: return nil
            }
        case "guard": return .guardBlock(rule: entry.reason ?? "")
        case "compact":
            return WorkerCompactPhase(entryText: text).map {
                .compact(phase: $0, trigger: entry.reason ?? "", durationMS: entry.durationMS)
            }
        default: return nil
        }
    }

    private static let fractionalTimestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plainTimestampFormatter = ISO8601DateFormatter()
    private static let fractionalTimestampStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plainTimestampStyle = Date.ISO8601FormatStyle()

    private static func parseTimestamp(_ raw: String) -> Date? {
        fastTimestamp(raw) ?? fractionalTimestampFormatter.date(from: raw) ?? plainTimestampFormatter.date(from: raw)
    }

    /// Go's RFC3339 timestamps are common. Leave noncanonical and malformed forms to the old formatters, whose
    /// leniency differs from the format style (and which also cover older persisted entries).
    private static func fastTimestamp(_ raw: String) -> Date? {
        let utf8 = raw.utf8
        guard (20...35).contains(utf8.count) else { return nil }
        let bytes = Array(utf8)
        func number(_ index: Int) -> Int? {
            let first = bytes[index], second = bytes[index + 1]
            guard (48...57).contains(first), (48...57).contains(second) else { return nil }
            return Int(first - 48) * 10 + Int(second - 48)
        }
        guard bytes[4] == 45, bytes[7] == 45, bytes[10] == 84, bytes[13] == 58, bytes[16] == 58,
              let century = number(0), let yearPart = number(2), let month = number(5), let day = number(8),
              let hour = number(11), let minute = number(14), let second = number(17),
              (1...12).contains(month), hour <= 23, minute <= 59, second <= 59 else { return nil }
        let year = century * 100 + yearPart
        let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let daysInMonth: Int
        switch month {
        case 2: daysInMonth = leap ? 29 : 28
        case 4, 6, 9, 11: daysInMonth = 30
        default: daysInMonth = 31
        }
        guard year >= 1, (1...daysInMonth).contains(day) else { return nil }

        var zone = 19
        if bytes[zone] == 46 { // "."
            zone += 1
            while zone < bytes.count, (48...57).contains(bytes[zone]) { zone += 1 }
            guard (1...9).contains(zone - 20) else { return nil }
        }
        guard zone < bytes.count else { return nil }
        if bytes[zone] == 90 { // "Z"
            guard zone + 1 == bytes.count else { return nil }
        } else {
            guard zone + 6 == bytes.count, bytes[zone] == 43 || bytes[zone] == 45,
                  bytes[zone + 3] == 58, let zoneHour = number(zone + 1), let zoneMinute = number(zone + 4),
                  zoneHour <= 23, zoneMinute <= 59 else { return nil }
        }

        let hasFraction = zone > 19
        var shortened = bytes
        if zone > 23 { shortened.removeSubrange(23..<zone) }
        let value = zone > 23 ? String(decoding: shortened, as: UTF8.self) : raw
        guard let parsed = try? (hasFraction ? fractionalTimestampStyle : plainTimestampStyle).parse(value) else {
            return nil
        }
        // ISO8601DateFormatter truncates to milliseconds and constructs its Date from Unix milliseconds. Recreate
        // that representation so equivalent timestamps tie even when the format style rounds differently.
        return hasFraction ? Date(timeIntervalSince1970: (parsed.timeIntervalSince1970 * 1_000).rounded() / 1_000) : parsed
    }
}
