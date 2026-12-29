import Foundation
import Observation

/// The reads the Dashboard wants run now: a worker feed pull per master that needs one and a pull-request pull per master whose
/// watched set changed. The App target runs each and hands the response back.
public struct DashboardRequests: Equatable {
    public var feeds: [WorkerFeedRequest] = []
    public var pullRequests: [PullRequestsRequest] = []

    public var isEmpty: Bool { feeds.isEmpty && pullRequests.isEmpty }

    public init(feeds: [WorkerFeedRequest] = [], pullRequests: [PullRequestsRequest] = []) {
        self.feeds = feeds
        self.pullRequests = pullRequests
    }
}

/// The Dashboard's data: the page it lists, built from the tracker and from one worker feed read and one pull-request read per
/// master. Each read is the Worker Log's and the Watcher's own store (`WorkerChatStore`, `PullRequestStore`), kept per master
/// beside the others, so cursors, hidden-worker budgets, revisions and retries are theirs and none is parsed twice. A master
/// that leaves the tracker takes its stores with it. Nothing is read while the page is hidden; showing it reads what moved
/// since, from the cursors the stores kept.
///
/// The Worker Log's Action ticks are app-wide, and the page sets them too: `appLog` is the app's own Worker Log store, whose ticks the
/// page's filter changes and its worker lines follow (`DashboardModel.excludedActions`). The page's filter dropdown (`filterMenu`) and View menu (`viewMenu`) are its own.
///
/// A rebuild is cheap when little changed: each worker's lines and each master's plain message are kept until what they are built from
/// changes (`DashboardWorkerLinesCache`, `DashboardPlainTextCache`), and the per-master feed stores keep records only (`WorkerChatStore`'s
/// `recordsOnly`), since the page never draws the Worker Log's history. A feed or pull-request reply marks the page dirty only when it
/// changed something, and the rebuild itself runs once per run-loop turn however many replies landed in it.
///
/// Not thread-safe; callers use it on the main thread.
@Observable
public final class DashboardStore {
    public private(set) var page = DashboardPage(groups: [])
    /// The detail pane: the session the pane shows (`DashboardNavigator.shownID`), nil on a page with no rows. Assigned only when it differs, so a view of it
    /// redraws for what it shows and no other push. It is made again when the page is rebuilt, the shown session changes, a conversation or whole
    /// message lands (or one fails) and the chat's pending sends change.
    public private(set) var pane: DashboardPane?
    /// The masters that need the user (the Needs You section), derived from the tracker's rows on each update. It only changes when the
    /// list does, so the page's rows do not read it and do not redraw for it.
    public private(set) var needsYou: [NeedsYouItem] = []
    /// The sidebar: the listed projects with their live masters, and the Attention rows. Derived on every update and assigned only when it
    /// changed, like `needsYou`, and read by the sidebar's own view alone, so the list's rows never redraw for it.
    public private(set) var sidebar = DashboardSidebar()
    /// Each account's plan usage as the daemon last sent it, for the sidebar's Limits section, which alone reads it.
    public private(set) var usageLimits: [AccountUsage] = []
    /// The click on a Limits row, which only that section reads.
    public let usageRefresh = DashboardUsageRefresh()
    /// The pauses that are out (`session.interrupt`).
    public let pause = DashboardPause()
    /// The projects the list is filtered to (listed projects' ids); empty for every project. Kept in memory only. The list, its summary and the
    /// pane's workers follow it; Attention does not.
    public private(set) var projectFilter: Set<String> = []
    /// The statuses the list is filtered to; empty for every status. It combines with `projectFilter` (both must hold) and, like it, is kept in
    /// memory only. The list and the pane's workers follow it; Attention does not.
    public private(set) var statusFilter: Set<DashboardStatusBucket> = []
    /// The chips above the list: one for each filter that is set, none when neither is.
    public var filterChips: [DashboardFilterChip] {
        DashboardFilterChip.chips(projects: sidebar.projects, projectFilter: projectFilter, statusFilter: statusFilter)
    }
    /// The kinds of content the list's cards draw (the View menu's ticks; `DashboardCardContent`). App-wide and kept across launches (`saveCardContent`), like the Worker
    /// Log's Full transcript. The cards, their height signature and the narrow list's chips follow it; the pane does not.
    public private(set) var cardContent: Set<DashboardCardContent>
    /// The form each of the list's cards takes, expanded or collapsed: the list-wide one (the summary bar's switch), kept across launches (`saveCardForm`), and the cards switched
    /// by themselves (`c`), kept for the app's run. The cards and their height signature follow it; the pane does not.
    public private(set) var cardForms: DashboardCardForms
    /// The list-wide form, which the summary bar's switch shows.
    public var cardForm: DashboardCardForm { cardForms.listWide }
    /// The user's own choice of sidebar (the header's button and ⌘\), kept across launches (`saveSidebarWanted`). A wanted sidebar still hides on a
    /// page too narrow for it (`sidebarShown`).
    public private(set) var sidebarWanted: Bool
    /// The runtime connection, as the tracker follows it: the page may be the first thing on screen, before any session is known.
    public private(set) var connection: ConnectionState = .connected
    /// Whether the sidebar is on screen (`DashboardPagePlan.sidebarShown`). While it is not, the navigator has no sidebar stops.
    public private(set) var sidebarShown = true
    /// The page's keyboard state: the focused area and the sessions list's cursor.
    public let navigator = DashboardNavigator()
    /// The message field at the pane's foot: drafts, the send in flight and the status line.
    public let compose = DashboardCompose()
    /// The questions masters wait on, which the message field answers.
    public let prompts = DashboardPrompts()
    /// Counts the times the page's view is to take the keyboard back from what stood in the message field's place.
    public private(set) var pageKeysRequest = 0
    /// The filter dropdown's open state and keyboard-less cursor (the row last ticked).
    public private(set) var filterMenu = WorkerLogMenu()
    /// The View menu's open state and keyboard cursor, a row for each `DashboardCardContent`. At most one of the two menus is open.
    public private(set) var viewMenu = WorkerLogMenu()
    /// The Worker Log's own filter, whose Action ticks are app-wide (its worker tab is the Worker Log's alone).
    public var filter: WorkerLogFilter { appLog.filter }
    public var actions: Set<WorkerLogAction> { appLog.filter.actions }

    @ObservationIgnored private let calendar: Calendar
    /// The avatar art the app has: the live entry's word follows the poses the master's class ships.
    @ObservationIgnored private let avatarCatalog: TrackerAvatarCatalog
    @ObservationIgnored private let homeDirectory: String
    @ObservationIgnored private let appLog: WorkerChatStore
    @ObservationIgnored private let saveCardContent: (Set<DashboardCardContent>) -> Void
    @ObservationIgnored private let saveCardForm: (DashboardCardForm) -> Void
    @ObservationIgnored private let saveSidebarWanted: (Bool) -> Void
    @ObservationIgnored private var feeds: [String: WorkerChatStore] = [:]
    @ObservationIgnored private var pullRequestStores: [String: PullRequestStore] = [:]
    @ObservationIgnored private var messages = DashboardMessageCache()
    @ObservationIgnored private var conversations = DashboardConversationCache()
    /// Runs a read of a master's whole message; the App sets it (`DashboardController`).
    @ObservationIgnored public var onMessageRequest: ((LastMessageRequest) -> Void)?
    /// Runs a read of a master's conversation; the App sets it (`DashboardController`).
    @ObservationIgnored public var onConversationRequest: ((ConversationRequest) -> Void)?
    /// Runs a `session.send` for the session's draft; the App sets it (`DashboardController`) and answers with `compose.finish`.
    @ObservationIgnored public var onSendRequest: ((String, ServeMutationRequest) -> Void)?
    /// Runs a `prompt.answer` for a session's prompt; the App sets it (`DashboardController`) and answers with `receivePromptAnswer`.
    @ObservationIgnored public var onAnswerRequest: ((String, String, ServeMutationRequest) -> Void)?
    /// A Return pressed in the message field's place is still held: its repeats do nothing on the page, wherever the keys have gone since.
    @ObservationIgnored private var returnHeld = false
    /// The key that jumped from the page, while no new press has come since (`dropsHeldJumpKey`).
    @ObservationIgnored private var jumpKeyCode: UInt16?
    /// The box on the page and since when: it takes no answer until it has stood there for `DashboardPrompts.seenAfter`.
    @ObservationIgnored private var drawn: (sessionID: String, promptID: String, since: TimeInterval)?
    /// Until when, on `uptime`, the page takes no key and the field's Return sends nothing: what the keys were on has just gone, and the
    /// next presses were typed for it. Each press starts the time over, so it ends at a pause in the typing; a click or Esc ends it at once
    /// (`endKeyHold`).
    @ObservationIgnored private var keysHeldUntil: TimeInterval?
    /// Whether a press starts that time over (`holdKeys`).
    @ObservationIgnored private var holdRestarts = true
    /// A press was held back, or answered the prompt the field came back from, so its repeats do nothing.
    @ObservationIgnored private var dropsRepeats = false
    /// The last rebuild kept the shown session's row for the field's keys, whatever the filter said.
    @ObservationIgnored private var holdsRow = false
    @ObservationIgnored private var repos: [TrackerRepo] = []
    /// What the last sync gave the sidebar besides the rows: the listed projects and the quests.
    @ObservationIgnored private var listedProjects: [TrackerProject] = []
    @ObservationIgnored private var quests: [QuestItem] = []
    /// The tracker's session rows while the page shows (none while it hides), whole, for the figure beside the message field: it plays the
    /// selected session's poses and, for a master, the cues of its workers' exchanges, as the tracker's avatar does. Observed by the figure alone.
    public private(set) var figureSessions: [TrackerSession] = []
    @ObservationIgnored private var sessionsByID: [String: TrackerSession] = [:]
    /// A project's name by its id, for the Artifacts section's project column: the listed projects', else the tracker's repos'.
    @ObservationIgnored private var projectNames: [String: String] = [:]
    @ObservationIgnored private var projectColors: [String: String] = [:]
    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var attachedSessionID: String?
    @ObservationIgnored private var plainMessages = DashboardPlainTextCache()
    @ObservationIgnored private var workerLines = DashboardWorkerLinesCache()
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let uptime: () -> TimeInterval
    @ObservationIgnored private let schedule: (@escaping () -> Void) -> Void
    @ObservationIgnored private var rebuildPending = false
    /// How many rebuilds ran, how many workers' lines they built and how many messages they stripped: what the caches save, for the tests.
    @ObservationIgnored public private(set) var rebuildCount = 0
    @ObservationIgnored public var lineBuildCount: Int { workerLines.builds }
    @ObservationIgnored public var stripCount: Int { plainMessages.strips }

    /// `now` is the clock the line cache's day comes from, `uptime` the monotonic one that times a box's stand on the page. `schedule` runs the coalesced rebuild a reply asks for: the main queue's next
    /// turn unless a test says otherwise (`flushPendingRebuild`).
    public init(
        calendar: Calendar = .autoupdatingCurrent,
        homeDirectory: String = NSHomeDirectory(),
        appLog: WorkerChatStore = WorkerChatStore(),
        cardContent: Set<DashboardCardContent> = DashboardCardContent.all,
        saveCardContent: @escaping (Set<DashboardCardContent>) -> Void = { _ in },
        cardForm: DashboardCardForm = .expanded,
        saveCardForm: @escaping (DashboardCardForm) -> Void = { _ in },
        sidebarWanted: Bool = true,
        saveSidebarWanted: @escaping (Bool) -> Void = { _ in },
        avatarCatalog: TrackerAvatarCatalog = TrackerAvatarCatalog(animations: [:]),
        now: @escaping () -> Date = Date.init,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        schedule: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
    ) {
        self.calendar = calendar
        self.avatarCatalog = avatarCatalog
        self.homeDirectory = homeDirectory
        self.appLog = appLog
        self.cardContent = cardContent
        self.saveCardContent = saveCardContent
        cardForms = DashboardCardForms(listWide: cardForm)
        self.saveCardForm = saveCardForm
        self.sidebarWanted = sidebarWanted
        self.saveSidebarWanted = saveSidebarWanted
        self.now = now
        self.uptime = uptime
        self.schedule = schedule
        navigator.onShownChange = { [weak self] in self?.shownChanged() }
        navigator.onBoxChange = { [weak self] in self?.boxChanged() }
        compose.onPendingChange = { [weak self] in self?.refreshPane() }
    }

    /// The tracker's latest row of a session on the page. The page's own rows hold what they draw; a reader of anything else (the
    /// conversation's change signal, the latest message's time) reads it here.
    public func session(for id: String) -> TrackerSession? {
        sessionsByID[id]
    }

    /// The session the pane shows changed: its Log is built and what it needs is read.
    private func shownChanged() {
        refreshBoxPrompt()
        requestReadsIfNeeded()
        refreshPane()
    }

    /// Makes the pane for the shown session and assigns it when it differs from the one held.
    private func refreshPane() {
        guard isVisible else {
            return
        }
        let next = makePane()
        if next != pane {
            pane = next
        }
        // The Artifacts panel lists what the shown session's group registered, and follows the shown session with it.
        navigator.update(artifacts: next?.artifacts.listed.map(\.id) ?? [])
        navigator.update(paneStops: next.map(DashboardPaneStops.make(pane:)) ?? .none, for: next?.entry.id)
        if let id = navigator.column.viewerArtifactID, artifact(id: id) == nil {
            navigator.viewerGone()
        }
    }

    /// The right column: open or closed, which panel shows, and the Artifacts panel's route.
    public var column: DashboardColumn { navigator.column }

    /// Whether the page's terminal column is open.
    public var terminalOpen: Bool { navigator.terminalOpen }

    /// The page's width now does or does not hold the right column beside the terminal.
    public func setColumnFits(_ fits: Bool) {
        navigator.setColumnFits(fits)
    }

    /// Where a pull request's diff opens: the worktree of the session that owns it on the page, else the shown session's. Nil when neither has one.
    public func pullRequestDirectory(forKey key: String) -> String? {
        let owner = page.groups.lazy
            .flatMap { [$0.master] + $0.workers + $0.hiddenWorkers }
            .first { row in row.pullRequests.contains { $0.pullRequest.key == key } }
        return [owner?.id, navigator.shownID]
            .compactMap { $0.flatMap { session(for: $0) }?.worktreePath.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    /// An artifact of any session on the page by its ID: the viewer keeps an artifact the shown session does not list, as the dock's does.
    public func artifact(id: String) -> ArtifactReference? {
        for session in sessionsByID.values {
            if let found = session.artifacts.first(where: { $0.id == id }) {
                return found
            }
        }
        return nil
    }

    /// What the Artifacts panel's viewer shows for `id`: the artifact, or nothing when it is gone.
    public func viewerState(for id: String) -> ArtifactViewerDisplayState {
        guard let artifact = artifact(id: id) else {
            return .noCurrentSession
        }
        return ArtifactDisplayState.displayState(sessionID: artifact.sessionID, artifacts: [artifact], selectedArtifactID: artifact.id)
    }

    private func makePane() -> DashboardPane? {
        guard let id = navigator.shownID, var entry = page.entries.first(where: { $0.id == id }) else {
            return nil
        }
        // The page's row may hold an older tracker row, in fields it does not draw; the pane reads the latest.
        let session = sessionsByID[id] ?? entry.row.session
        entry = DashboardRowEntry(
            row: entry.row.replacing(session: session), projectName: entry.projectName, groupID: entry.groupID,
            isFirstInGroup: entry.isFirstInGroup, isLastInGroup: entry.isLastInGroup
        )
        let group = entry.row.kind == .master ? page.groups.first { $0.id == entry.groupID } : nil
        // The artifacts of the sessions the pane speaks for: a master's group, a worker itself. Few and cheap.
        let artifacts = DashboardPaneArtifacts.make(
            sessions: group.map { group in group.rows.map { sessionsByID[$0.id] ?? $0.session } } ?? [session],
            projectNames: projectNames, projectColors: projectColors, fallbackProjectName: entry.projectName
        )
        var lines: [WorkerChatLine] = []
        if entry.row.kind == .worker {
            lines = feeds[session.parentID]?.recentLines(
                forWorker: id, limit: DashboardPane.workerLineLimit, excluding: DashboardModel.excludedActions(ticked: actions)
            ) ?? []
        }
        // A daemon that does not know the conversation shows the latest message, which has no bubbles.
        let sends = conversations.unsupported ? [] : compose.pending(for: id)
        let pane = DashboardPane.make(
            entry: entry, workerLines: lines, group: group, fullMessage: messages.message(for: session),
            conversation: conversations.entries(for: session), pending: sends, answers: prompts.answers(for: id),
            artifacts: artifacts, calendar: calendar, avatarCatalog: avatarCatalog
        )
        // A master whose first conversation read is out shows the Log as a skeleton, not the message it falls back on.
        return entry.row.kind == .master && conversations.isAwaiting(session) ? pane.with(logPhase: .awaitingConversation) : pane
    }

    /// A master's whole-message read came back.
    public func receive(_ payload: LastMessagePayload, for request: LastMessageRequest) {
        messages.receive(payload)
        refreshPane()
    }

    /// A whole-message read failed; the pane keeps the row's preview (a daemon that does not know the method is not asked again).
    public func fail(_ request: LastMessageRequest, error: Error) {
        messages.fail(error)
        refreshPane()
    }

    /// A master's conversation read came back.
    public func receive(_ payload: ConversationPayload, for request: ConversationRequest) {
        conversations.receive(payload, for: request)
        compose.reconcile(sessionID: payload.sessionID, entries: payload.entries)
        refreshPane()
    }

    /// A conversation read failed; the pane keeps what it held, or falls back to the latest message (a daemon that does not know the method
    /// is not asked again).
    public func fail(_ request: ConversationRequest, error: Error) {
        conversations.fail(error, for: request)
        refreshPane()
        requestReadsIfNeeded()
    }

    /// Asks for what the selected master needs: its conversation when its row says it has one, and the whole latest message only where the
    /// conversation is not to be had (a daemon without the method, or a row with no conversation yet).
    private func requestReadsIfNeeded() {
        guard isVisible, let id = navigator.shownID, let session = sessionsByID[id], page.rowIDs.contains(id) else {
            return
        }
        if let request = conversations.next(for: session) {
            onConversationRequest?(request)
        }
        if conversations.unsupported || session.conversationAt == nil, let request = messages.next(for: session) {
            onMessageRequest?(request)
        }
    }

    /// A plain key on the page. An open filter menu takes its own keys first, as the Worker Log's does (`WorkerLogFilterKey`): j and k
    /// (and the arrows) move its cursor, Return and Space tick the row, Esc and `f` close it, so none of them reaches the list. Otherwise
    /// the navigator decides it, and this adds what touches the filter menu: `f` opens it. What is left for the App comes back (`none`
    /// for those). `isRepeat` is a key held down: the prompt box acts on no repeat of a pick or a Return, and a Return that began in the field's
    /// place does nothing anywhere on the page until it is let go, so the last answer's never jumps to a session.
    public func handle(_ press: Keymap.KeyPress, isRepeat: Bool = false) -> DashboardKeyAction {
        let isReturn = Keymap.matches(press, .submit)
        if !isRepeat {
            returnHeld = isReturn && navigator.area == .compose
        } else if isReturn, returnHeld {
            return .none
        }
        if Keymap.matches(press, .cancel) {
            endKeyHold()
        }
        if !isRepeat {
            dropsRepeats = false
        }
        if holdsPress() {
            dropsRepeats = true
        }
        if dropsRepeats {
            return .none
        }
        let action = take(press, isRepeat: isRepeat)
        if case .jump = action {
            jumpKeyCode = press.keyCode
        }
        return action
    }

    /// Every key press in the app passes here before anything takes it; true drops it. The key that jumped from the page, Return on the list
    /// or Return or `1` on the box's Open Terminal, is still held: in the terminal its repeats would answer Claude's own dialog, where both
    /// mean yes. The next new press types as ever. No other key is touched.
    public func dropsHeldJumpKey(_ press: Keymap.KeyPress, isRepeat: Bool) -> Bool {
        if !isRepeat {
            jumpKeyCode = nil
        }
        // The key whatever modifiers have joined it.
        return press.keyCode == jumpKeyCode
    }

    /// What `handle` does with a press that is not held back.
    private func take(_ press: Keymap.KeyPress, isRepeat: Bool) -> DashboardKeyAction {
        if navigator.awaitsTerminal {
            // Typed for the terminal, so no open menu takes it either.
            return .none
        }
        if filterMenu.isOpen, handleFilterMenuKey(press) {
            return .none
        }
        if viewMenu.isOpen, handleViewMenuKey(press) {
            return .none
        }
        if navigator.promptHasKeys, let id = navigator.shownID {
            // An open menu keeps the keys it does not use.
            if filterMenu.isOpen || viewMenu.isOpen {
                return .none
            }
            if navigator.scrollPrompt(press) || !promptSeen && DashboardPrompts.answers(press) {
                return .none
            }
            return apply(prompts.handle(press, isRepeat: isRepeat, for: id), for: id)
        }
        if navigator.area == .compose {
            // Meant for the message field, which has the keys but not the keyboard: a modal was open when it got them. Not the list's.
            if Keymap.matches(press, .cancel) {
                navigator.leaveCompose()
            } else {
                compose.requestFocus()
            }
            return .none
        }
        switch navigator.handle(press) {
        case .toggleFilter:
            toggleFilterMenu()
            return .none
        case .focusCompose:
            focusComposeField()
            return .none
        case .toggleProjectFilter(let id):
            toggleProjectFilter(id)
            return .none
        case .toggleStatusFilter(let bucket):
            toggleStatusFilter(bucket)
            return .none
        case .toggleCardForm(let masterID):
            toggleCursorCard(masterID)
            return .none
        case .pause(let id, let includeWorkers):
            // A held key pauses once.
            if !isRepeat {
                pauseTurn(of: id, includeWorkers: includeWorkers)
            }
            return .none
        case .cancel:
            // Esc closes an open menu, or with the keys on the sidebar clears both filters; it never leaves the page.
            if filterMenu.isOpen || viewMenu.isOpen {
                closeFilterMenu()
                closeViewMenu()
            } else if navigator.area == .sidebar && (!projectFilter.isEmpty || !statusFilter.isEmpty) {
                clearFilters()
            }
            return .none
        case let action:
            return action
        }
    }

    /// An item of a row's context menu. The row is selected as a first click selects it (the pane follows, the list has the keys), then the
    /// item does what its key does there. What is left for the App comes back, as from `handle`. A row that left the list does nothing.
    public func runRowMenu(_ action: DashboardRowMenuAction, on id: String) -> DashboardKeyAction {
        guard let entry = page.entries.first(where: { $0.id == id }) else {
            return .none
        }
        _ = navigator.click(id, count: 1)
        switch action {
        case .session(.open):
            return .jump(id)
        case .session(.run(let action)):
            return .sessionAction(action, id)
        case .message:
            if navigator.composeInDetail() == .focusCompose {
                focusComposeField()
                if navigator.promptHasKeys {
                    pageKeysRequest &+= 1
                }
            }
            return .none
        case .toggleCard:
            toggleCursorCard(entry.groupID)
            return .none
        case .pause(let includeWorkers):
            pauseTurn(of: id, includeWorkers: includeWorkers)
            return .none
        }
    }

    /// A pause button in the message field, or Esc in it: the session the pane shows, or that master and its workers. The cursor and the keys stay where they are.
    public func pauseShown(includeWorkers: Bool) {
        if let id = composeSessionID {
            pauseTurn(of: id, includeWorkers: includeWorkers)
        }
    }

    /// Asks the daemon to stop the running turn of the row `id`, or of a master and its workers. Nothing when none is running.
    private func pauseTurn(of id: String, includeWorkers: Bool) {
        guard let group = page.groups.first(where: { group in group.rows.contains { $0.id == id } }) else {
            return
        }
        let options = group.pauseOptions(for: id)
        guard includeWorkers ? options.group : options.session else {
            return
        }
        pause.start(DashboardPauseRequest(sessionID: id, includeWorkers: includeWorkers))
    }

    /// Ends a pause, and returns what the user is told: nil when there is nothing to say. A message the pause took back joins its session's draft.
    public func finishPause(_ request: DashboardPauseRequest, result: Result<SessionInterruptPayload, Error>) -> DashboardPauseNotice? {
        for paused in (try? result.get())?.results ?? [] {
            compose.takeBack(paused.restoredText ?? "", for: paused.sessionID)
        }
        return pause.finish(request, result: result) { id in
            let title = sessionsByID[id]?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return title.isEmpty ? id : title
        }
    }

    /// The card grows or shrinks round the cursor's row, which may leave the viewport with it.
    private func toggleCursorCard(_ masterID: String) {
        toggleCardForm(of: masterID)
        navigator.revealCursorGroup()
    }

    // MARK: - The message field

    /// The session the field sends to: the one the pane shows (its plate and the
    /// field are the shown session's), so `i` and a send never target another session than the pane's header names.
    public var composeSessionID: String? { navigator.shownID }

    /// A press in the field: the navigator says whether Return sends, Esc pauses, or the text takes the key. A held Return or Esc does
    /// nothing, and neither does one pressed while the keys are held back: that Esc was for the prompt that went, and only ends the hold.
    public func composeKey(_ press: Keymap.KeyPress, isRepeat: Bool = false) -> DashboardComposeKey {
        if !isRepeat {
            dropsRepeats = false
        } else if dropsRepeats {
            return .ignore
        }
        // Asked of every press: typing on starts the time over, though the text takes it.
        let held = holdsPress()
        let key = navigator.composeKey(press)
        switch key {
        case .type, .ignore:
            return key
        case .send:
            returnHeld = true
        case .pause:
            endKeyHold()
        }
        return isRepeat || held ? .ignore : key
    }

    /// Whether the keys are held back from a press that has just arrived, which starts the time over.
    private func holdsPress() -> Bool {
        guard let keysHeldUntil, uptime() < keysHeldUntil else {
            return false
        }
        if holdRestarts {
            holdKeys()
        }
        return true
    }

    /// A click anywhere, or Esc: the user has looked, so the next key is taken.
    public func endKeyHold() {
        keysHeldUntil = nil
    }

    /// `restarts` is whether each press starts the time over, for someone who may still be typing.
    private func holdKeys(restarts: Bool = true) {
        keysHeldUntil = uptime() + DashboardPrompts.seenAfter
        holdRestarts = restarts
    }

    /// The session the field's place had the keys for is gone: they leave it, and what was still being typed acts on nothing.
    private func dropComposeKeys() {
        holdKeys()
        navigator.leaveCompose()
        pageKeysRequest &+= 1
    }

    /// Sends the pane's session its draft, if it has one and none is already out. The field clears when the daemon says it went.
    public func send() {
        guard let id = composeSessionID,
              let request = compose.begin(sessionID: id, showsBubble: page.entries.first(where: { $0.id == id })?.row.kind == .master) else {
            return
        }
        onSendRequest?(id, request)
    }

    /// The field gained or lost the keyboard (a click, `i`, ⇧⌘H, another view taking it). Returns true when the keys came back to the
    /// page by it, so the page's view takes the keyboard back: a field that lost it for any other reason must not leave the page dead.
    @discardableResult
    public func composeFocusChanged(_ focused: Bool) -> Bool {
        if focused {
            navigator.enterCompose()
            return false
        }
        // A prompt that took the field's place took the field with it: the keys are the prompt's now, not lost.
        guard navigator.area == .compose, !navigator.promptHasKeys else {
            return false
        }
        navigator.leaveCompose()
        return true
    }

    /// `i`, Return on the field's stop or a row's Send Message: the field takes the keyboard. A prompt in its place has no field, and the
    /// page's view keeps it; one not seen yet holds the keys, since what follows was meant as a message.
    private func focusComposeField() {
        if !navigator.promptHasKeys {
            compose.requestFocus()
        } else if !promptSeen {
            holdKeys()
        }
    }

    // MARK: - The prompt

    /// What the message field's place draws instead of the field, nil while the field shows.
    public var promptBox: DashboardPromptBox? {
        guard let id = navigator.shownID else {
            return nil
        }
        return prompts.box(for: id)
    }

    /// Whether the box on the page has stood there long enough to have been seen.
    private var promptSeen: Bool {
        guard let drawn, drawn.sessionID == navigator.shownID, drawn.promptID == navigator.boxPromptID else {
            return false
        }
        return uptime() - drawn.since >= DashboardPrompts.seenAfter
    }

    /// Something that decides what the field's place shows changed: the box's time on the page starts afresh when another one stands there,
    /// and a text row no field is left for stops being typed in.
    private func boxChanged() {
        prompts.endEditing(unlessShown: navigator.promptHasKeys ? navigator.shownID : nil)
        if holdsRow, navigator.area != .compose {
            holdsRow = false
            rebuildSoon()
        }
        guard isVisible, navigator.column.showsDetail, let id = navigator.shownID, let promptID = navigator.boxPromptID else {
            drawn = nil
            return
        }
        if drawn?.sessionID != id || drawn?.promptID != promptID {
            drawn = (id, promptID, uptime())
        }
    }

    /// The window came to the front: what it shows has to be seen again, so the click that brought it forward acts on no row.
    public func windowCameForward() {
        drawn?.since = uptime()
    }

    /// A click on the box, its text included: it takes the keys. A click on a box that has them moves nothing, so a selection in its text
    /// keeps the keyboard.
    public func focusPrompt() {
        guard let id = navigator.shownID, navigator.boxPromptID != nil else {
            return
        }
        let moves = !navigator.promptHasKeys || prompts.isEditingText(id)
        guard navigator.enterCompose() else {
            return
        }
        prompts.endText(id)
        if moves {
            pageKeysRequest &+= 1
        }
    }

    /// A click on a row of the box, as the row was drawn: one drawn for another prompt or question, or on a box not yet seen, does nothing.
    /// `clickCount` is the event's, so a double click acts once.
    public func clickPromptRow(_ index: Int, promptID: String, questionIndex: Int, clickCount: Int = 1) -> DashboardKeyAction {
        guard promptSeen, let box = promptBox, box.promptID == promptID, box.questionIndex == questionIndex,
              let id = navigator.shownID, navigator.enterCompose() else {
            return .none
        }
        let effect = prompts.click(on: index, count: clickCount, id)
        if !prompts.isEditingText(id) {
            pageKeysRequest &+= 1
        }
        return apply(effect, for: id)
    }

    /// The text row gained or lost the keyboard.
    public func promptTextFocusChanged(_ focused: Bool, sessionID: String) {
        if !focused {
            prompts.endText(sessionID)
        } else if sessionID == navigator.shownID, !prompts.isEditingText(sessionID), navigator.enterCompose() {
            prompts.beginText(sessionID, takesFocus: false)
        }
    }

    public func setPromptText(_ text: String, sessionID: String) {
        prompts.setText(text, sessionID)
    }

    /// Return or Esc in the text row: true when the box took it.
    public func promptTextKey(_ press: Keymap.KeyPress, isRepeat: Bool = false, sessionID: String) -> Bool {
        if Keymap.matches(press, .cancel) {
            prompts.endText(sessionID)
        } else if Keymap.matches(press, .submit) {
            // A Return held down must not send the next question's text.
            guard !isRepeat else {
                return true
            }
            returnHeld = true
            guard promptSeen else {
                return true
            }
            _ = apply(prompts.submitText(sessionID), for: sessionID)
            if prompts.isEditingText(sessionID) {
                return true
            }
        } else {
            return false
        }
        pageKeysRequest &+= 1
        return true
    }

    /// The daemon's answer to a `prompt.answer`, or its failure.
    public func receivePromptAnswer(sessionID: String, promptID: String, result: Result<PromptAnswerPayload, Error>) {
        if let missed = prompts.finish(sessionID: sessionID, promptID: promptID, result: result, at: now()) {
            compose.append(missed.typed, for: sessionID)
            compose.report(missed.outcome, for: sessionID, standsAlone: true)
        }
        refreshBoxPrompt()
        refreshPane()
    }

    private func apply(_ effect: DashboardPromptEffect, for sessionID: String) -> DashboardKeyAction {
        defer { refreshBoxPrompt() }
        switch effect {
        case .none: return .none
        case .leave:
            navigator.leaveCompose()
            return .none
        case .openTerminal: return .jump(sessionID)
        case .send(let promptID, let request):
            onAnswerRequest?(sessionID, promptID, request)
            return .none
        }
    }

    /// Tells the navigator which prompt stands for the shown session, and moves the keyboard with the keys. A box that arrives under them
    /// holds them: what is still being typed was for the message, and answers nothing.
    private func refreshBoxPrompt() {
        let had = navigator.promptHasKeys
        let before = navigator.boxPromptID
        navigator.setBoxPrompt(navigator.shownID.flatMap { prompts.box(for: $0)?.promptID })
        if navigator.promptHasKeys {
            if navigator.boxPromptID != before {
                holdKeys()
                pageKeysRequest &+= 1
            }
        } else if had {
            if navigator.area == .compose {
                compose.requestFocus()
                // The key that answered, held or pressed once more, must not send the draft or type in it. A message typed right after does send.
                dropsRepeats = true
                if !(keysHeldUntil.map { uptime() < $0 } ?? false) {
                    holdKeys(restarts: false)
                }
            } else {
                pageKeysRequest &+= 1
            }
        }
    }

    /// Prompts went with nothing sent for them. What was typed moves into the session's message, and where the text row had the keyboard the
    /// field takes it; where the box had the keys alone, the page holds back the presses still coming for it.
    private func keep(_ lost: [DashboardLostPrompt], shown: String?, hadKeys: Bool) {
        for prompt in lost {
            compose.append(prompt.text, for: prompt.sessionID)
            let fieldTakesKeys = prompt.wasEditing && prompt.sessionID == shown && navigator.area == .compose
            if fieldTakesKeys {
                navigator.returnKeysToField()
                compose.requestFocus()
                holdKeys()
            } else if hadKeys, !prompt.answered, prompt.sessionID == shown {
                holdKeys()
            }
            if fieldTakesKeys || !prompt.text.isEmpty {
                compose.report(.promptGone(textKept: !prompt.text.isEmpty), for: prompt.sessionID, standsAlone: true)
            }
        }
    }

    public func setConnection(_ connection: ConnectionState) {
        if connection != self.connection {
            self.connection = connection
        }
    }

    /// What stands in the list's place.
    public var listContent: DashboardListContent {
        if connection.awaitsFirstTracker {
            return .loading
        }
        guard page.isEmpty else {
            return .sessions
        }
        return connection.blockingMessage.map(DashboardListContent.message) ?? .empty
    }

    /// The header's Sidebar button and ⌘\ on the page. The page hides or shows it and says so through `setSidebarShown`, which clears the filters of a hidden sidebar.
    /// A wanted sidebar the page is too narrow for stays wanted: the button says "Show Sidebar" there, and must not turn it off unseen.
    public func toggleSidebar() {
        guard !sidebarWanted || sidebarShown else {
            return
        }
        sidebarWanted.toggle()
        saveSidebarWanted(sidebarWanted)
    }

    /// The page's width or the user's choice changed what shows: a hidden sidebar has no stops, so no key lands in it.
    public func setSidebarShown(_ shown: Bool) {
        guard shown != sidebarShown else {
            return
        }
        sidebarShown = shown
        navigator.update(sidebar: shown ? sidebar.stops : [])
        // The filters are set from the sidebar, so a hidden sidebar must not leave the list filtered where nothing says so.
        if !shown {
            clearFilters()
        }
    }

    /// Toggles a project in or out of the filter: the list shows the projects in the set, every project while it is empty. Only a project a
    /// shown sidebar lists can be added. The cursor stays on its row when the filtered list has it, else it lands on the filtered list's first row.
    public func toggleProjectFilter(_ projectID: String) {
        if projectFilter.contains(projectID) {
            projectFilter.remove(projectID)
        } else if sidebarShown, sidebar.projects.contains(where: { $0.id == projectID }) {
            projectFilter.insert(projectID)
        } else {
            return
        }
        applyFilterChange()
    }

    /// Derives the sidebar from the last sync's rows and quests under the current filter, assigns it only when it changed, and hands the
    /// navigator its stops. Run by a sync and by a change of the filter (the Unrated Quests follow it).
    private func refreshSidebar() {
        let sessions = repos.flatMap { $0.sessions }
        let next = DashboardSidebar.make(
            projects: listedProjects, sessions: sessions, needsYou: needsYou, quests: quests, projectFilter: projectFilter,
            statusCounts: DashboardModel.statusCounts(repos: repos, projectIDs: projectFilter)
        )
        if next != sidebar {
            sidebar = next
        }
        // A status with no session left drops out of the filter, as a project that left the list does; an emptied filter shows every status.
        let present = Set(next.statuses.map(\.bucket))
        if !statusFilter.isSubset(of: present) {
            statusFilter.formIntersection(present)
        }
        navigator.update(sidebar: sidebarShown ? next.stops : [])
    }

    /// Toggles a status in or out of the filter: the list shows the groups with a session in one of them (the master as the header, the
    /// matching workers under it), every group while it is empty. Only a shown sidebar sets it. The cursor lands as a project's toggle does.
    public func toggleStatusFilter(_ bucket: DashboardStatusBucket) {
        if statusFilter.contains(bucket) {
            statusFilter.remove(bucket)
        } else if sidebarShown, sidebar.statuses.contains(where: { $0.bucket == bucket }) {
            statusFilter.insert(bucket)
        } else {
            return
        }
        applyFilterChange()
    }

    public func clearProjectFilter() {
        guard !projectFilter.isEmpty else {
            return
        }
        projectFilter = []
        applyFilterChange()
    }

    public func clearStatusFilter() {
        guard !statusFilter.isEmpty else {
            return
        }
        statusFilter = []
        applyFilterChange()
    }

    /// Clears the project and the status filter together (Esc in the sidebar, a hidden sidebar).
    public func clearFilters() {
        guard !projectFilter.isEmpty || !statusFilter.isEmpty else {
            return
        }
        projectFilter = []
        statusFilter = []
        applyFilterChange()
    }

    private func applyFilterChange() {
        refreshSidebar()
        rebuild(landingOnFirst: true)
        navigator.revealCursorGroup()
    }

    /// A click on a sidebar row: a project's filters the list, an Attention row's selects its master (and a double click jumps, which is left to
    /// the caller).
    public func clickSidebar(_ stop: DashboardSidebarStop, count: Int) -> DashboardKeyAction {
        switch navigator.clickSidebar(stop, count: count) {
        case .toggleProjectFilter(let id):
            toggleProjectFilter(id)
            return .none
        case .toggleStatusFilter(let bucket):
            toggleStatusFilter(bucket)
            return .none
        case let action:
            return action
        }
    }

    public func toggleFilterMenu() {
        closeViewMenu()
        filterMenu.toggleOpen()
        menuKeys = ListKeyResolver()
    }

    /// Opens or closes the View menu, closing the Action menu if it was open.
    public func toggleViewMenu() {
        closeFilterMenu()
        viewMenu.toggleOpen()
        menuKeys = ListKeyResolver()
    }

    public func closeViewMenu() {
        guard viewMenu.isOpen else {
            return
        }
        viewMenu.close()
    }

    /// Whether the open View menu took the press: the filter dropdown's keys (`WorkerLogFilterKey`), j and k (and the arrows) move the cursor, Return and Space tick the row,
    /// Esc closes it. `f` is not its key: it passes through and opens the Action menu, which closes this one.
    private func handleViewMenuKey(_ press: Keymap.KeyPress) -> Bool {
        let command = menuKeys.command(for: press, in: ListCapabilities.workerLogMenu)
        let rowCount = DashboardCardContent.allCases.count
        switch WorkerLogFilterKey.resolve(press, command: command, menuIsOpen: true) {
        case .close?:
            closeViewMenu()
        case .moveUp?:
            viewMenu.moveCursor(by: -1, rowCount: rowCount)
        case .moveDown?:
            viewMenu.moveCursor(by: 1, rowCount: rowCount)
        case .toggleRow?:
            toggleCardContent(at: viewMenu.cursor)
        case .toggleMenu?, .toggleTranscript?, .previousTab?, .nextTab?, nil:
            return false
        }
        return true
    }

    /// Ticks or unticks the View menu's row at `index`, puts the cursor on it and keeps the choice.
    public func toggleCardContent(at index: Int) {
        let all = DashboardCardContent.allCases
        guard all.indices.contains(index) else {
            return
        }
        viewMenu.setCursor(index, rowCount: all.count)
        if cardContent.contains(all[index]) {
            cardContent.remove(all[index])
        } else {
            cardContent.insert(all[index])
        }
        saveCardContent(cardContent)
    }

    /// Switches every card of the list between the expanded and the collapsed form, clears the cards' own choices and keeps the form. No menu closes: the switch is a button of the
    /// summary bar beside them.
    public func toggleCardForm() {
        cardForms.toggleAll()
        saveCardForm(cardForm)
    }

    /// Switches one master's card, which keeps its form until the list-wide switch is pressed.
    public func toggleCardForm(of masterID: String) {
        cardForms.toggle(masterID)
    }

    /// Resolves the open menu's presses (its own resolver, so a `g` there never arms the list's `gg`).
    @ObservationIgnored private var menuKeys = ListKeyResolver()

    /// Whether the open filter menu took the press.
    private func handleFilterMenuKey(_ press: Keymap.KeyPress) -> Bool {
        let command = menuKeys.command(for: press, in: ListCapabilities.workerLogMenu)
        let rowCount = WorkerLogAction.allCases.count
        switch WorkerLogFilterKey.resolve(press, command: command, menuIsOpen: true) {
        case .toggleMenu?, .close?:
            closeFilterMenu()
        case .moveUp?:
            filterMenu.moveCursor(by: -1, rowCount: rowCount)
        case .moveDown?:
            filterMenu.moveCursor(by: 1, rowCount: rowCount)
        case .toggleRow?:
            toggleAction(at: filterMenu.cursor)
        case .toggleTranscript?, .previousTab?, .nextTab?, nil:
            return false
        }
        return true
    }

    public func closeFilterMenu() {
        guard filterMenu.isOpen else {
            return
        }
        filterMenu.close()
    }

    /// Ticks or unticks the Action box at `index` of the dropdown (the Worker Log's own list), puts the cursor on it and
    /// rebuilds the page's lines. The ticks are the Worker Log's, so they hold there too.
    public func toggleAction(at index: Int) {
        let all = WorkerLogAction.allCases
        guard all.indices.contains(index) else {
            return
        }
        filterMenu.setCursor(index, rowCount: all.count)
        appLog.toggleAction(all[index])
        rebuild()
    }

    /// Call on every runtime update and whenever the page shows or hides. Returns the reads to run now. `attachedSessionID` is the
    /// session the terminal shows: the cursor lands on its row when the page opens. `projects` are the listed projects, in the user's order.
    /// `quests` are the tracker's quests, for the sidebar's Unrated Quests.
    public func sync(
        repos: [TrackerRepo], projects: [TrackerProject] = [], quests: [QuestItem] = [], usageLimits: [AccountUsage] = [], isVisible: Bool,
        attachedSessionID: String? = nil
    ) -> DashboardRequests {
        let opens = isVisible && !self.isVisible
        self.repos = repos
        self.listedProjects = projects
        self.quests = quests
        if usageLimits != self.usageLimits {
            self.usageLimits = usageLimits
        }
        sessionsByID = Dictionary(repos.flatMap { $0.sessions }.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        projectNames = Dictionary(repos.map { ($0.id, $0.name) } + projects.map { ($0.id, $0.name) }, uniquingKeysWith: { _, latest in latest })
        projectColors = Dictionary(
            (repos.map { ($0.id, $0.color) } + projects.map { ($0.id, $0.color) }).filter { !$0.1.isEmpty }, uniquingKeysWith: { _, latest in latest }
        )
        self.attachedSessionID = attachedSessionID
        self.isVisible = isVisible
        if !isVisible {
            closeFilterMenu()
            closeViewMenu()
            navigator.leaveCompose()
        }
        let sessions = repos.flatMap { $0.sessions }
        // The figure beside the message field follows the sessions' rows while the page shows, and has none while it is hidden: a figure that
        // shows again starts from the rows of that moment, not from the ones it last saw.
        let figure = isVisible ? sessions : []
        if figure != figureSessions {
            figureSessions = figure
        }
        let items = NeedsYou.items(sessions: sessions)
        if items != needsYou {
            needsYou = items
        }
        refreshSidebar()
        let listed = Set(sidebar.projects.map(\.id))
        if !projectFilter.isSubset(of: listed) {
            // A project left the list (hidden or deleted): it drops out of the filter, and an emptied filter shows every project.
            projectFilter.formIntersection(listed)
            refreshSidebar()
        }
        let present = Set(sessions.map(\.id))
        compose.keep(present)
        if navigator.area == .compose, let shown = navigator.shownID, !present.contains(shown) {
            dropComposeKeys()
        }
        let shown = navigator.shownID
        let hadKeys = navigator.promptHasKeys
        // Before the box's prompt is told to the navigator, which takes back the keys a lost one held.
        keep(prompts.sync(sessions).filter { present.contains($0.sessionID) }, shown: shown, hadKeys: hadKeys)
        refreshBoxPrompt()
        let masterIDs = sessions.filter { SessionRoleKind(role: $0.role) == .master }.map(\.id)
        let live = Set(masterIDs)
        var forms = cardForms
        forms.keep(live)
        if forms != cardForms {
            cardForms = forms
        }
        feeds = feeds.filter { live.contains($0.key) }
        messages.keep(live)
        conversations.keep(live)
        plainMessages.keep(live)
        workerLines.keep(masters: live)
        pullRequestStores = pullRequestStores.filter { live.contains($0.key) }

        var requests = DashboardRequests()
        for id in masterIDs {
            let feed = feeds[id] ?? WorkerChatStore(calendar: calendar, homeDirectory: homeDirectory, recordsOnly: true)
            let pulls = pullRequestStores[id] ?? PullRequestStore()
            feeds[id] = feed
            pullRequestStores[id] = pulls
            if let request = feed.sync(selectedSessionID: id, sessions: sessions, isVisible: isVisible) {
                requests.feeds.append(request)
            }
            if let request = pulls.sync(selectedSessionID: id, sessions: sessions, isVisible: isVisible) {
                requests.pullRequests.append(request)
            }
        }
        // A hidden page isn't read, so it isn't rebuilt either; showing it rebuilds.
        if isVisible {
            if opens {
                messages.reset()
                conversations.reset()
                compose.resetPending()
            }
            rebuild()
            if opens {
                navigator.open(attachedSessionID: attachedSessionID)
            }
        }
        boxChanged()
        return requests
    }

    /// A master's feed read came back; returns its follow-up. A response for a master that has gone is dropped.
    public func receive(_ payload: WorkerFeedPayload, for request: WorkerFeedRequest) -> WorkerFeedRequest? {
        guard let feed = feeds[request.masterID] else {
            return nil
        }
        let before = feed.recordsRevision
        let followUp = feed.receive(payload, for: request)
        if feed.recordsRevision != before {
            rebuildSoon()
        }
        return followUp
    }

    /// A feed read failed; the next `sync` retries it.
    public func fail(_ request: WorkerFeedRequest) {
        feeds[request.masterID]?.fail(request)
    }

    /// A master's pull-request read came back; returns its follow-up.
    public func apply(_ response: [PullRequestRow], for request: PullRequestsRequest) -> PullRequestsRequest? {
        guard let store = pullRequestStores[request.sessionID] else {
            return nil
        }
        let before = store.rows
        let followUp = store.apply(response: response, for: request)
        if store.rows != before {
            rebuildSoon()
        }
        return followUp
    }

    /// A pull-request read failed; the rows stay as they were, and a later revision or showing the page tries again.
    public func fail(error: Error, for request: PullRequestsRequest) -> PullRequestsRequest? {
        pullRequestStores[request.sessionID]?.fail(error: error, for: request)
    }

    /// Marks the page dirty and asks for one rebuild on the next run-loop turn, however many replies ask in this one. A hidden page is not
    /// rebuilt; showing it is.
    private func rebuildSoon() {
        guard isVisible, !rebuildPending else {
            return
        }
        rebuildPending = true
        schedule { [weak self] in self?.flushPendingRebuild() }
    }

    /// A session was just started from the page: the cursor, and so the pane, moves to its row as soon as the page lists it
    /// (`DashboardNavigator.select(whenListed:now:)`), and the page stays open. Nothing happens while the page is hidden: opening lands on
    /// the attached session, which a started session is.
    public func selectWhenListed(_ sessionID: String) {
        guard isVisible else {
            return
        }
        navigator.select(whenListed: sessionID, now: now())
    }

    /// Runs the rebuild a reply asked for, now. The scheduled turn calls it; so may a test.
    public func flushPendingRebuild() {
        if rebuildPending {
            rebuild()
        }
    }

    /// `landingOnFirst`: the list's rows were just narrowed or widened by the filter, so a cursor that lost its row lands on the first row of the
    /// list, not on the attached session's.
    private func rebuild(landingOnFirst: Bool = false) {
        rebuildPending = false
        guard isVisible else {
            return
        }
        rebuildCount += 1
        var lines: [String: [WorkerChatLine]] = [:]
        var workerIDs = Set<String>()
        let excluded = DashboardModel.excludedActions(ticked: actions)
        let day = calendar.startOfDay(for: now())
        let pullRequests = pullRequestStores.values.flatMap(\.rows)
        for session in repos.flatMap({ $0.sessions }) where SessionRoleKind(role: session.role) == .worker {
            workerIDs.insert(session.id)
            guard let feed = feeds[session.parentID] else {
                continue
            }
            let limit = DashboardModel.workerEntryLimit
            let key = DashboardWorkerLinesCache.Key(
                masterID: session.parentID, recordsRevision: feed.recordsRevision, excluded: excluded, day: day, limit: limit
            )
            let recent = workerLines.lines(for: session.id, key: key) {
                feed.recentLines(forWorker: session.id, limit: limit, excluding: excluded)
            }
            if !recent.isEmpty {
                lines[session.id] = recent
            }
        }
        workerLines.keep(workers: workerIDs)
        var next = DashboardModel.build(
            repos: repos,
            pullRequests: pullRequests,
            workerLines: lines,
            projectNames: projectNames,
            projectColors: projectColors,
            plainMessage: { plainMessages.plain($1, for: $0) }
        )
        // While the field's place has the keys the shown session does not change by itself: a status it moves to hides it only once they leave.
        let held = navigator.area == .compose ? navigator.shownID : nil
        holdsRow = held != nil
        if !projectFilter.isEmpty {
            next = next.filtered(toProjects: projectFilter)
        }
        if !statusFilter.isEmpty {
            next = next.filtered(toStatuses: statusFilter, keeping: held)
        }
        if next != page {
            page = next
        }
        // Still tracked and no longer listed (a worker whose master has gone) is gone as well.
        if let held, !next.rowIDs.contains(held) {
            dropComposeKeys()
        }
        navigator.update(rows: next.navRows, attachedSessionID: landingOnFirst ? nil : attachedSessionID, neighbourOnLoss: !landingOnFirst, now: now())
        // The selected master may have said something new since its conversation or whole message was read. Asked before the pane is made,
        // so a master waiting for its first conversation shows its Log's skeleton from the first frame.
        requestReadsIfNeeded()
        refreshPane()
    }
}
