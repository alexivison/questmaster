import AppKit
import QuestmasterCore
import SwiftUI

final class TrackerKeyboardBridge {
    var handler: ((NSEvent) -> Bool)?
    var editSessionHandler: ((String) -> Bool)?
    var editRepoHandler: ((String) -> Bool)?

    func handle(_ event: NSEvent) -> Bool {
        handler?(event) ?? false
    }

    func editSession(sessionID: String) -> Bool {
        editSessionHandler?(sessionID) ?? false
    }

    func editRepo(sessionID: String) -> Bool {
        editRepoHandler?(sessionID) ?? false
    }
}

final class TrackerKeyboardHostingView<Content: View>: NSHostingView<Content> {
    private let keyboardBridge: TrackerKeyboardBridge

    required init(rootView: Content) {
        keyboardBridge = TrackerKeyboardBridge()
        super.init(rootView: rootView)
    }

    init(rootView: Content, keyboardBridge: TrackerKeyboardBridge) {
        self.keyboardBridge = keyboardBridge
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    @MainActor dynamic required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func keyDown(with event: NSEvent) {
        if keyboardBridge.handle(event) {
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard viewOwnsKeyFocus(self) else {
            return super.performKeyEquivalent(with: event)
        }
        // Ctrl+J/K move THIS region's selection and must act only when it is the
        // first responder (via keyDown). performKeyEquivalent is broadcast to
        // every sibling view, so consuming vertical nav here would steal it from
        // a focused terminal; decline it so the event falls through to tmux.
        if focusDirection(from: event, includeHorizontal: true) != nil {
            return super.performKeyEquivalent(with: event)
        }
        return keyboardBridge.handle(event) || super.performKeyEquivalent(with: event)
    }
}

private struct TrackerKeyboardHandlerUpdater: NSViewRepresentable {
    let bridge: TrackerKeyboardBridge?
    let onKeyDown: (NSEvent) -> Bool
    let onEditSession: (String) -> Bool
    let onEditRepo: (String) -> Bool

    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        bridge?.handler = onKeyDown
        bridge?.editSessionHandler = onEditSession
        bridge?.editRepoHandler = onEditRepo
    }
}

private struct TrackerCommandKeyMonitor: NSViewRepresentable {
    let navigation: NavigationStore
    let updateCommandLongPress: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(navigation: navigation)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.start()
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.updateCommandLongPress = updateCommandLongPress
        context.coordinator.scheduleInitialUpdate()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        private static let longPressDelay = DispatchTimeInterval.milliseconds(500)

        private let navigation: NavigationStore
        var updateCommandLongPress: ((Bool) -> Void)?
        private var monitor: Any?
        private var resignActiveObserver: NSObjectProtocol?
        private var becomeActiveObserver: NSObjectProtocol?
        private var needsInitialUpdate = true
        private var commandIsDown = false
        private var commandPressGeneration = 0
        private var longPressWorkItem: DispatchWorkItem?

        init(navigation: NavigationStore) {
            self.navigation = navigation
        }

        func start() {
            guard monitor == nil else {
                return
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.update(event.modifierFlags)
                return event
            }
            resignActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.reset()
            }
            becomeActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.update(NSEvent.modifierFlags)
            }
        }

        func scheduleInitialUpdate() {
            guard needsInitialUpdate else {
                return
            }
            needsInitialUpdate = false
            DispatchQueue.main.async { [weak self] in
                self?.update(NSEvent.modifierFlags)
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            if let resignActiveObserver {
                NotificationCenter.default.removeObserver(resignActiveObserver)
                self.resignActiveObserver = nil
            }
            if let becomeActiveObserver {
                NotificationCenter.default.removeObserver(becomeActiveObserver)
                self.becomeActiveObserver = nil
            }
            commandPressGeneration += 1
            commandIsDown = false
            longPressWorkItem?.cancel()
            longPressWorkItem = nil
        }

        func update(_ flags: NSEvent.ModifierFlags) {
            let commandIsDown = !navigation.isModalDrawn && flags.contains(.command)
            guard commandIsDown != self.commandIsDown else {
                return
            }
            self.commandIsDown = commandIsDown
            if commandIsDown {
                scheduleLongPress()
            } else {
                reset()
            }
        }

        private func scheduleLongPress() {
            commandPressGeneration += 1
            let generation = commandPressGeneration
            let workItem = DispatchWorkItem { [weak self] in
                guard let self,
                      self.commandIsDown,
                      !self.navigation.isModalDrawn,
                      self.commandPressGeneration == generation else {
                    return
                }
                self.updateCommandLongPress?(true)
            }
            longPressWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.longPressDelay, execute: workItem)
        }

        private func reset() {
            commandIsDown = false
            commandPressGeneration += 1
            longPressWorkItem?.cancel()
            longPressWorkItem = nil
            updateCommandLongPress?(false)
        }
    }
}

/// SwiftUI tracker pane.
///
/// This is the first real SwiftUI pane and the template the other panes follow: it observes the
/// `RuntimeStore`, reuses a cached session-derived `TrackerRenderer` projection, and styles itself
/// entirely from the shared `AppPalette` / `AppFonts` / `Token` design tokens via `.swiftUI` bridges.
///
/// Scope: rendering, selection, activation, editing, delete, and list keyboard movement/open.
/// Broader tracker relay/broadcast/spawn prompts were removed instead of ported.
struct TrackerRootView: View {
    let store: RuntimeStore
    let navigation: NavigationStore
    var onEffect: (TrackerEffect) -> Bool
    /// The terminal page, which the tracker is on. While the Battle Report covers it, the tracker holds its projection and catches
    /// up when the page shows again (`runtimeChanged`).
    private let page: PageVisibility

    /// Where the plates stand, for the page flight; nothing for a tracker built outside the shell.
    var plateRegistry: TrackerPlateRegistry?
    /// What the page flight holds back: a flying master's portrait on its plate. Nothing for a tracker built outside the shell.
    var flightState: DashboardFlightState?

    private let keyboardBridge: TrackerKeyboardBridge?
    @ObservedObject private var newSessionPresenter: NewSessionSheetPresenter
    @ObservedObject private var destructiveConfirmationPresenter: DestructiveConfirmationPresenter
    @AppStorage(TrackerSpriteSetting.attached.preferenceKey) private var attachedSpriteSize: TrackerSpriteSize?
    @AppStorage(TrackerSpriteSetting.legacyWorkerKey) private var legacyWorkerSpriteSize: TrackerSpriteSize?
    @Environment(\.displayScale) private var displayScale

    @State private var commandState = TrackerCommandState()
    @State private var listKeys = ListKeyResolver()
    @State private var commandLongPress = false
    @State private var editSession: TrackerEditSession?
    @State private var editRepo: TrackerEditRepo?
    @State private var connection: ConnectionState
    @State private var trackerProjection: TrackerRenderProjection
    @State private var currentTerminalSessionID: String?
    @State private var runtimeObservation: RuntimeStoreObservation?
    @State private var pageObservation: PageVisibilityObservation?
    @State private var followedSessionID: String?
    @State private var avatarStage = TrackerAvatarStage()

    init(
        store: RuntimeStore,
        navigation: NavigationStore = NavigationStore(state: AppNavigationState(focusedRegion: .tracker)),
        keyboardBridge: TrackerKeyboardBridge? = nil,
        page: PageVisibility = .alwaysShowing,
        newSessionPresenter: NewSessionSheetPresenter,
        destructiveConfirmationPresenter: DestructiveConfirmationPresenter,
        onEffect: @escaping (TrackerEffect) -> Bool = { _ in false }
    ) {
        self.page = page
        self.store = store
        self.navigation = navigation
        self.keyboardBridge = keyboardBridge
        self.onEffect = onEffect
        _newSessionPresenter = ObservedObject(wrappedValue: newSessionPresenter)
        _destructiveConfirmationPresenter = ObservedObject(wrappedValue: destructiveConfirmationPresenter)
        let snapshot = store.snapshot
        _connection = State(initialValue: snapshot.connection)
        _trackerProjection = State(initialValue: TrackerRenderProjection(snapshot: snapshot))
        _currentTerminalSessionID = State(initialValue: store.currentTerminalSessionID)
    }

    private var commandLongPressIsActive: Bool { commandLongPress && !navigation.isModalDrawn }

    var body: some View {
        GeometryReader { geometry in
            let sizing = TrackerAvatarMetrics.sizing(
                attached: attachedSpriteSize ?? legacyWorkerSpriteSize ?? .standard,
                displayScale: displayScale,
                height: geometry.size.height, shellCount: trackerProjection.tracker.shells.count
            )
            trackerContent(sizing: sizing)
        }
        // Under the full-size-content titlebar, the safe area would lower the Tracker relative to the action bar.
        .ignoresSafeArea()
        .environment(\.pageVisibility, page)
        .environment(\.trackerPlateRegistry, plateRegistry)
        .environment(\.dashboardFlight, flightState)
        .background(TrackerKeyboardHandlerUpdater(
            bridge: keyboardBridge,
            onKeyDown: { handleKeyDown($0) },
            onEditSession: { presentEditSession(sessionID: $0) },
            onEditRepo: { presentEditRepo(sessionID: $0) }
        ))
        .background(TrackerCommandKeyMonitor(navigation: navigation) { commandLongPress = $0 })
        .inWindowSheet(item: $newSessionPresenter.presentation) { presentation in
            NewSessionSheetView(
                presentation: presentation,
                dismiss: {
                    newSessionPresenter.dismiss()
                }
            )
        }
        .inWindowSheet(item: $destructiveConfirmationPresenter.presentation) { request in
            DestructiveConfirmationSheetView(spec: request.spec) { confirmed in
                destructiveConfirmationPresenter.dismiss()
                request.onDecision(confirmed)
            }
        }
        .inWindowSheet(item: $editSession) { session in
            TrackerEditSessionSheet(
                session: session,
                dismiss: { editSession = nil },
                save: { title, color, portrait in save(session, title: title, color: color, portrait: portrait) }
            )
        }
        .inWindowSheet(item: $editRepo) { repo in
            TrackerEditRepoSheet(
                repo: repo,
                dismiss: { editRepo = nil },
                save: { color in save(repo, color: color) }
            )
        }
        .onAppear(perform: installRuntimeObservation)
        .onDisappear(perform: removeRuntimeObservation)
    }

    private func trackerContent(sizing: TrackerAvatarSizing) -> some View {
        let tracker = trackerProjection.tracker
        let repos = tracker.repos
        let rows = trackerProjection.selectableRows
        let selectedID = commandState.renderedSelectedID(in: rows, currentTerminalSessionID: store.currentTerminalSessionID)
        // The cursor shows while the tracker has the keys (focused, no modal drawn); otherwise the pointer only shows
        // the hover band (`PlateBand`).
        let areaFocused = navigation.hasKeys(.tracker)
        // Powers the row tooltip and delayed Command shortcut hints from the same Cmd+1..9 mapping.
        let shortcutNumbers = TrackerSessionShortcuts.numbersByID(rows)
        let tagContent = connection.awaitsFirstTracker ? nil : SelectedSessionTagContent.make(currentTerminalSessionID: currentTerminalSessionID, tracker: tracker)
        let showsShells = !tracker.shells.isEmpty && !connection.awaitsFirstTracker
        // The plates' list scrolls only to a plate: a cursor on a shell is not its row.
        let plateCursorID = TrackerShellSection.plateCursorID(selectedID, in: rows)
        let list = Group {
            if connection.awaitsFirstTracker {
                TrackerSkeletonPlaceholder(topInset: TrackerListMetrics.firstSectionTopInset)
            } else {
                if rows.isEmpty {
                    // A backend that doesn't fit says so; otherwise there is just nothing to list.
                    if let message = connection.blockingMessage {
                        StatusMessagePane(
                            message: message,
                            alignment: .center,
                            textAlignment: .center,
                            frameAlignment: .center
                        )
                    } else {
                        EmptyState()
                    }
                } else {
                    // The plates scroll independently of the avatar, banner and pinned shell section.
                    SectionedList(selectedID: plateCursorID) {
                        ForEach(Array(repos.enumerated()), id: \.offset) { index, repo in
                            TrackerRepoSection(
                                repo: repo,
                                selectedID: selectedID,
                                attachedID: currentTerminalSessionID,
                                areaFocused: areaFocused,
                                shortcutNumbers: shortcutNumbers,
                                commandLongPressIsActive: commandLongPressIsActive,
                                onSelect: select(_:),
                                onActivate: activate(_:),
                                onEditSession: presentEditSession(_:)
                            )
                            .equatable()
                            .padding(.leading, TrackerListMetrics.sidePadding)
                            .padding(.top, index == 0 ? TrackerListMetrics.firstSectionTopInset : TrackerListMetrics.spacing)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // An attached plate reserves the avatar; otherwise the list fills its room, clear of the pinned shells.
        .padding(.bottom, connection.awaitsFirstTracker ? 0 : tagContent != nil ? TrackerListMetrics.avatarClearance : Space.section)
        let content = VStack(alignment: .leading, spacing: 0) {
            list
            if let tagContent {
                avatarBlock(sizing: sizing)
                SelectedSessionTag(content: tagContent, onCopyID: copySessionID)
                    .padding(.leading, TrackerListMetrics.sidePadding)
                    // Last in the column, the tag's bottom sits on the column's own inset, level with the dock's bottom.
                    .padding(.bottom, showsShells ? Space.section : 0)
                    .zIndex(2)
            }
            if showsShells {
                TrackerShellRows(
                    shells: tracker.shells,
                    selectedID: selectedID,
                    viewedID: TerminalSessionChipResolver.cleanSessionID(currentTerminalSessionID),
                    areaFocused: areaFocused,
                    shortcutNumbers: shortcutNumbers,
                    commandLongPressIsActive: commandLongPressIsActive,
                    onSelect: select(_:),
                    onActivate: activate(_:),
                    onEditSession: presentEditSession(_:)
                )
                .padding(.leading, TrackerListMetrics.sidePadding)
                .padding(.bottom, TrackerListMetrics.verticalPadding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // The last tracker from a dropped connection stays, dimmed, until a fresh one arrives.
        .opacity(connection.showsLastTracker ? Token.Opacity.dimmed : 1)
        // The header is static chrome above everything the tracker lists: it neither scrolls nor dims.
        return VStack(alignment: .leading, spacing: 0) {
            TrackerHeader()
                .padding(.leading, TrackerListMetrics.sidePadding)
                .zIndex(1)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The avatar's sole stands `avatarBannerGap` above the banner, above the pinned shell section.
    private func avatarBlock(sizing: TrackerAvatarSizing) -> some View {
        TrackerAvatarSlot(
            pose: avatarStage.pose,
            sprites: avatarStage.sprites,
            fidget: avatarStage.fidget,
            beat: avatarStage.beat,
            finish: avatarStage.finish,
            enter: avatarStage.enter,
            scale: avatarStage.sprites?.kind == .familiar ? sizing.workerPixel : sizing.masterPixel,
            slotHeight: TrackerAvatarMetrics.slotHeight(for: sizing)
        )
        .padding(.leading, TrackerListMetrics.sidePadding)
        .padding(.bottom, TrackerListMetrics.avatarBannerGap)
        // Tall poses reach over the scrolling plates; the banner above this layer covers art below the sole.
        .zIndex(1)
    }

    private func copySessionID(_ sessionID: String) {
        _ = dispatchEffect(.copySessionID(sessionID))
    }

    private func select(_ id: String) {
        // A row click selects, then onActivate immediately focuses the terminal.
        // Don't dispatch .focusTracker here: it would make the tracker first
        // responder for one run-loop turn before activation hops focus to the
        // terminal -- a visible flicker. Keyboard navigation uses moveSelection,
        // not this path, so arrow-key selection still keeps focus in the tracker.
        commandState.select(id)
    }

    /// Feeds the class avatar the tracker's sessions and the avatar's session: the switch in flight, which the slot follows at once, else
    /// the attached session.
    private func feedAvatar() {
        let sessions = trackerProjection.sessions
        let attachedID = TerminalSessionChipResolver.cleanSessionID(store.followedSessionID)
        avatarStage.observe(sessions: sessions, attachedID: attachedID)
        TrackerAvatarLibrary.prefetch(for: sessions, attachedID: attachedID, attachedPose: avatarStage.pose)
    }

    private func installRuntimeObservation() {
        let snapshot = store.snapshot
        if connection != snapshot.connection {
            connection = snapshot.connection
        }
        currentTerminalSessionID = store.currentTerminalSessionID
        updateTrackerProjection(snapshot: snapshot)
        feedAvatar()
        guard runtimeObservation == nil else {
            return
        }
        followedSessionID = store.currentTerminalSessionID
        runtimeObservation = store.observe { runtimeChanged() }
        pageObservation = page.onShow { runtimeChanged() }
    }

    /// A runtime update while the terminal page shows, or the catch-up when it starts to show again: the tracker held its projection
    /// while the Battle Report covered it, and takes the latest snapshot at once, before the page's first frame.
    private func runtimeChanged() {
        guard page.isShowing else {
            return
        }
        let previousRows = trackerProjection.selectableRows
        let snapshot = store.snapshot
        if connection != snapshot.connection {
            connection = snapshot.connection
        }
        currentTerminalSessionID = store.currentTerminalSessionID
        updateTrackerProjection(snapshot: snapshot)
        feedAvatar()
        let rows = trackerProjection.selectableRows
        commandState.recoverStaleSelection(previousRows: previousRows, rows: rows, currentTerminalSessionID: store.currentTerminalSessionID)

        // The highlight should follow the active session by any path -- a click already
        // sets selectedID itself, but a keyboard/menu-driven switch (e.g. Cmd+N) only
        // ever changes store.currentTerminalSessionID, so resync here too. Gated on the
        // active session actually changing, so arrow-key browsing of a different row
        // survives an unrelated snapshot refresh.
        let currentSessionID = store.currentTerminalSessionID
        if let resyncID = TrackerSelection.followCurrentSessionID(
            previousCurrentSessionID: followedSessionID,
            currentSessionID: currentSessionID,
            sessions: rows
        ) {
            commandState.select(resyncID)
            followedSessionID = currentSessionID
        } else if currentSessionID == nil || currentSessionID == followedSessionID {
            // A newly spawned session's row may not exist in `rows` yet on the tick the
            // ID first changes -- don't advance here, so the next snapshot (once the row
            // appears) still sees the ID as "changed" and resyncs instead of silently
            // giving up.
            followedSessionID = currentSessionID
        }
    }

    private func updateTrackerProjection(snapshot: RuntimeSnapshot) {
        var projection = trackerProjection
        if projection.update(snapshot: snapshot) {
            trackerProjection = projection
        }
    }

    private func removeRuntimeObservation() {
        runtimeObservation?.cancel()
        runtimeObservation = nil
        pageObservation?.cancel()
        pageObservation = nil
        keyboardBridge?.handler = nil
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        if isNativeRegionTabEvent(event) {
            return true
        }
        guard let command = listKeys.command(for: event.keymapPress, in: .tracker) else {
            return handoffFocus(event)
        }

        let rows = trackerProjection.selectableRows
        switch command {
        case .move(let delta):
            return moveSelection(delta: delta, rows: rows)
        case .jumpToTopPrefix:
            return true
        case .jumpToTop:
            return moveSelectionToEdge(last: false, rows: rows)
        case .jumpToBottom:
            return moveSelectionToEdge(last: true, rows: rows)
        case .open:
            return dispatch(.activate(openedID: nil), rows: rows)
        case .copyID:
            guard let sessionID = commandState.selectedSession(in: rows, currentTerminalSessionID: store.currentTerminalSessionID)?.id else {
                return false
            }
            return dispatchEffect(.copySessionID(sessionID))
        case .edit:
            guard let session = commandState.selectedSession(in: rows, currentTerminalSessionID: store.currentTerminalSessionID) else {
                return false
            }
            presentEditSession(session)
            return true
        case .editRepo:
            guard let session = commandState.selectedSession(in: rows, currentTerminalSessionID: store.currentTerminalSessionID) else {
                return false
            }
            return presentEditRepo(session)
        case .delete:
            // Planned over every session: deleting a master takes its workers, and one of them may be attached.
            guard let session = commandState.selectedSession(in: rows, currentTerminalSessionID: store.currentTerminalSessionID) else {
                return false
            }
            return dispatch(.delete(sessionID: session.id), rows: trackerProjection.sessions)
        default:
            return false
        }
    }

    /// ⌃h and ⌃l hand focus to the next region. The tracker takes no other ⌃ chord.
    private func handoffFocus(_ event: NSEvent) -> Bool {
        guard let direction = focusDirection(from: event) else {
            return false
        }
        return dispatchEffect(.focusDirection(direction))
    }

    private func moveSelection(delta: Int, rows: [TrackerSession]) -> Bool {
        commandState.moveSelection(delta: delta, rows: rows, currentTerminalSessionID: store.currentTerminalSessionID)
    }

    private func moveSelectionToEdge(last: Bool, rows: [TrackerSession]) -> Bool {
        commandState.moveSelectionToEdge(last: last, rows: rows)
    }

    private func activate(_ session: TrackerSession) {
        let rows = trackerProjection.selectableRows
        _ = dispatch(.activate(openedID: session.id), rows: rows)
    }

    private func presentEditSession(_ session: TrackerSession) {
        commandState.select(session.id)
        editSession = TrackerEditSession(
            sessionID: session.id,
            title: session.title,
            color: session.displayColor,
            allowsColor: SessionRoleKind(role: session.role) != .worker,
            portrait: EditSessionPortrait(session: session)
        )
    }

    /// The session `sessionID` names, a worker too, though it has no row. While the Battle Report covers the page the projection is held, so
    /// the latest snapshot is read instead: a sheet must show the session as it is.
    private func latestSession(withID sessionID: String) -> TrackerSession? {
        let sessions = page.isShowing ? trackerProjection.sessions : TrackerRenderer.flatSessions(in: TrackerRenderer.tracker(store.snapshot))
        return sessions.first { $0.id == sessionID }
    }

    /// By id, for the Session menu (which edits the attached session) and the Battle Report's rows: a worker too, though it has no row.
    private func presentEditSession(sessionID: String) -> Bool {
        guard let session = latestSession(withID: sessionID) else {
            return false
        }
        presentEditSession(session)
        return true
    }

    private func presentEditRepo(_ session: TrackerSession) -> Bool {
        let identity = session.repoIdentity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identity.isEmpty else {
            return false
        }
        commandState.select(session.id)
        editRepo = TrackerEditRepo(identity: identity, name: session.repoName, color: session.repoColor)
        return true
    }

    private func presentEditRepo(sessionID: String) -> Bool {
        guard let session = latestSession(withID: sessionID) else {
            return false
        }
        return presentEditRepo(session)
    }

    private func save(_ session: TrackerEditSession, title: String, color: String, portrait: EditSessionPortrait) -> Bool {
        var effects: [TrackerEffect] = []
        if title != session.title {
            guard let request = try? ServeMutationRequests.renameSession(sessionID: session.sessionID, title: title) else {
                return false
            }
            effects.append(.sendMutation(TrackerMutationDispatch(request: request, label: "rename \(session.sessionID)")))
        }
        if session.allowsColor && color != session.color {
            guard let request = try? ServeMutationRequests.recolorSession(sessionID: session.sessionID, color: color) else {
                return false
            }
            effects.append(.sendMutation(TrackerMutationDispatch(request: request, label: "recolor session \(session.sessionID)")))
        }
        do {
            if let request = try portrait.reclassRequest(sessionID: session.sessionID, since: session.portrait) {
                effects.append(.sendMutation(TrackerMutationDispatch(request: request, label: "reclass session \(session.sessionID)")))
            }
        } catch {
            return false
        }
        return effects.isEmpty || dispatchEffects(effects)
    }

    private func save(_ repo: TrackerEditRepo, color: String) -> Bool {
        guard color != repo.color else {
            return true
        }
        guard let request = try? ServeMutationRequests.recolorRepo(repoIdentity: repo.identity, color: color) else {
            return false
        }
        return dispatchEffect(.sendMutation(TrackerMutationDispatch(request: request, label: "recolor repo \(repo.identity)")))
    }

    private func dispatch(_ command: TrackerCommand, rows: [TrackerSession]) -> Bool {
        guard let effects = commandState.effects(
            for: command,
            rows: rows,
            currentTerminalSessionID: store.currentTerminalSessionID
        ) else {
            return false
        }
        return dispatchEffects(effects)
    }

    @discardableResult
    private func dispatchEffect(_ effect: TrackerEffect) -> Bool {
        onEffect(effect)
    }

    private func dispatchEffects(_ effects: [TrackerEffect]) -> Bool {
        var handled = false
        for effect in effects {
            handled = dispatchEffect(effect) || handled
        }
        return handled
    }
}

struct TrackerEditSession: Identifiable {
    let sessionID: String
    let title: String
    let color: String
    let allowsColor: Bool
    /// The class portrait the sheet opens with (a master's, a worker's familiar), or none for a shell.
    var portrait = EditSessionPortrait.none

    var id: String { sessionID }
}

struct TrackerEditRepo: Identifiable {
    let identity: String
    let name: String
    let color: String

    var id: String { identity }
}

/// Equal while what it draws (the project's name and its plates) is equal, whatever its callbacks: a tracker update
/// draws only the sections that changed.
private struct TrackerRepoSection: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.repo.repo.name == rhs.repo.repo.name && lhs.repo.groups == rhs.repo.groups
            && lhs.selectedID == rhs.selectedID && lhs.attachedID == rhs.attachedID
            && lhs.areaFocused == rhs.areaFocused && lhs.shortcutNumbers == rhs.shortcutNumbers
            && lhs.commandLongPressIsActive == rhs.commandLongPressIsActive
    }

    let repo: TrackerRenderedRepo
    let selectedID: String?
    let attachedID: String?
    let areaFocused: Bool
    let shortcutNumbers: [String: Int]
    let commandLongPressIsActive: Bool
    var onSelect: (String) -> Void
    var onActivate: (TrackerSession) -> Void
    var onEditSession: (TrackerSession) -> Void

    private var projectName: String { repo.repo.name.isEmpty ? "ungrouped" : repo.repo.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(repo.groups.enumerated()), id: \.offset) { index, group in
                let gapAbove = index == 0 ? 0 : TrackerListMetrics.spacing
                HStack(alignment: .top, spacing: Space.row) {
                    plateRow(group)
                    TrackerPRBadges(badges: TrackerPullRequestBadge.make(for: group.root.session))
                        .offset(y: TrackerPRBadgeMetrics.topInset)
                }
                .padding(.top, gapAbove)
            }
        }
    }

    /// A master's plate, its workers as circles under it. A worker whose master isn't listed has no plate to hang from, so
    /// it is a circle on its own. A row with no plate (a shell) draws nothing: the shell rows have it.
    @ViewBuilder
    private func plateRow(_ group: TrackerRenderGroup) -> some View {
        switch SessionRoleKind(role: group.root.session.role) {
        case .master:
            TrackerSessionRow(
                rendered: group.root,
                projectName: projectName,
                selectedID: selectedID,
                attachedID: attachedID,
                areaFocused: areaFocused,
                shortcutNumber: shortcutNumbers[group.root.session.id],
                commandLongPressIsActive: commandLongPressIsActive,
                workers: group.workers,
                onSelect: onSelect,
                onActivate: onActivate,
                onEditSession: onEditSession
            )
            .equatable()
            .frame(width: TrackerMasterPlate.canvasSize.width)
        case .worker:
            TrackerWorkerSummaryRow(workers: [group.root])
                .padding(.leading, TrackerMasterPlate.circlesX)
                .frame(width: TrackerMasterPlate.canvasSize.width, alignment: .leading)
        case .shell, .tmux, .orphan:
            EmptyView()
        }
    }
}

/// A master's workers, one circle each under its plate, in the workers' order, each with the agent's logo and, while the
/// worker's status is active, the status ring and glow. Past what fits, the first (fit - 1) show and a "+N" circle counts
/// the workers in the rest.
struct TrackerWorkerSummaryRow: View {
    let workers: [TrackerRenderedSession]

    var body: some View {
        HStack(alignment: .top, spacing: TrackerPlateDesign.workerCircleGap) {
            ForEach(Array(TrackerWorkerSummary.circles(for: workers).enumerated()), id: \.offset) { _, circle in
                switch circle {
                case .worker(let worker):
                    TrackerWorkerCircle(status: worker.status) {
                        TrackerAgentMark(
                            agent: worker.session.agent,
                            shortcutNumber: nil,
                            diameter: TrackerPlateDesign.workerCircleDiameter,
                            logoSide: TrackerPlateDesign.workerCircleLogoSide
                        )
                    }
                case .overflow(let hiddenWorkers):
                    TrackerWorkerCircle(status: nil) {
                        TrackerPlateLine(
                            text: "+\(hiddenWorkers)",
                            font: AppFonts.monoSmall,
                            color: AppPalette.muted,
                            x: 0,
                            width: TrackerPlateDesign.workerCircleDiameter,
                            baseline: TrackerPlateDesign.workerCircleCountBaseline,
                            alignment: .center
                        )
                    }
                }
            }
        }
    }
}

enum TrackerWorkerSummary {
    /// How many circles fit between the row's left edge and the plate's right edge.
    static let maxCircles = Int(
        (TrackerPlateDesign.plateWidth - TrackerMasterPlate.circlesX + TrackerPlateDesign.workerCircleGap)
            / (TrackerPlateDesign.workerCircleDiameter + TrackerPlateDesign.workerCircleGap)
    )

    enum Entry {
        case worker(TrackerRenderedSession)
        case overflow(hiddenWorkers: Int)
    }

    static func circles(for workers: [TrackerRenderedSession]) -> [Entry] {
        guard workers.count > maxCircles else {
            return workers.map(Entry.worker)
        }
        let shown = workers.prefix(maxCircles - 1).map(Entry.worker)
        return shown + [.overflow(hiddenWorkers: workers.count - shown.count)]
    }
}

/// A worker's circle from the list SVG: the plate's panel colour inside a 1.5 border in the border colour. An active
/// worker's status ring and glow sit between the two, under the border. The border is centred on a circle 0.75 inside the
/// frame.
private struct TrackerWorkerCircle<Content: View>: View {
    let status: TrackerStatusStyle?
    @ViewBuilder let content: Content

    var body: some View {
        let side = TrackerPlateDesign.workerCircleDiameter
        let stroke = TrackerPlateDesign.workerCircleStroke
        ZStack(alignment: .topLeading) {
            let circle = Path(ellipseIn: CGRect(x: stroke / 2, y: stroke / 2, width: side - stroke, height: side - stroke))
            Canvas { context, _ in
                context.fill(circle, with: .color(AppPalette.panel.swiftUI))
            }
            .frame(width: side, height: side)
            if let status {
                TrackerPortraitStatus(
                    geometry: TrackerPlateDesign.workerCircleStatus,
                    color: status.color,
                    ring: status.ring,
                    finishColor: status.finishColor
                )
            }
            Canvas { context, _ in
                context.stroke(circle, with: .color(AppPalette.lineSoftSubtle.swiftUI), lineWidth: stroke)
            }
            .frame(width: side, height: side)
            content
        }
        .frame(width: side, height: side, alignment: .topLeading)
    }
}

/// The master plate's geometry in row points: the row is the disc's outer diameter tall, with the crown pieces and ring
/// drawn past it. The worker's plate is `WorkerItemView`'s.
enum TrackerMasterPlate {
    static let artwork = TrackerPlateDesign.topLevel
    /// The row's size.
    static let canvasSize = TrackerPlateDesign.topLevelSize
    /// How far the row's hit and hover shape reaches past the row, above and below.
    static let hitOutset = TrackerPlateDesign.topLevelHitOutset
    /// The disc's own centre in row points, and the portrait's frame: the disc's outer diameter, centred on it. The
    /// diameter is even and the centre sits on whole points, so the frame's origin does too. A frame on a half point
    /// snaps to a whole pixel at 1x, which moves the logo half a pixel off the disc.
    static let portraitCenter = TrackerPlateDesign.topLevelPortraitCenter
    static let portraitDiameter = TrackerPlateDesign.topLevelDiscDiameter
    static let logoSide = TrackerPlateDesign.topLevelLogoSide
    static let portraitOrigin = CGPoint(x: portraitCenter.x - portraitDiameter / 2, y: portraitCenter.y - portraitDiameter / 2)
    /// The agent badge's frame origin: its left edge `badgeOverhang` outside the disc's, its bottom edge the same below the
    /// disc's.
    static let badgeOrigin = CGPoint(
        x: portraitOrigin.x - TrackerPlateDesign.badgeOverhang,
        y: portraitOrigin.y + portraitDiameter + TrackerPlateDesign.badgeOverhang - TrackerPlateDesign.badgeDiameter
    )
    /// The badge's circle in row points. It hangs `badgeOverhang` past the disc's left edge and bottom, past the row's frame
    /// on the left and under the plate, so the row's hit and hover shape takes it in (`RowHitShape`). The plate's band
    /// doesn't follow it.
    static var badgeHitShape: Path {
        let side = TrackerPlateDesign.badgeDiameter
        return Path(ellipseIn: CGRect(origin: badgeOrigin, size: CGSize(width: side, height: side)))
    }

    /// The text column in canvas points, past the disc (`TrackerPlateDesign.textX`): 55 (the disc spans 0-50). Every line
    /// stops at the column's right edge, where the elapsed time right-aligns. The project name sits in the plate's tab, the
    /// title and time on the title strip, and the snippet on the band below.
    static let textX = TrackerPlateDesign.textX(afterDisc: artwork.discEdge)
    static let textRightEdge = TrackerPlateDesign.plateWidth - Space.item
    static let projectBaseline = TrackerPlateDesign.topLevelProjectBaseline
    static let snippetBaseline = TrackerPlateDesign.topLevelSnippetBaseline
    static let textLayout = TrackerPlateTextLayout(
        titleX: textX,
        rightEdge: textRightEdge,
        titleBaseline: TrackerPlateDesign.topLevelTitleBaseline,
        timeBaseline: TrackerPlateDesign.topLevelTimeBaseline
    )

    /// The workers' circles start 15 in from the row's left edge, and sit `Space.row` below the disc or the open cast row.
    static let circlesX: CGFloat = 15
    /// The top of the circles with the cast row closed.
    static let circlesY = canvasSize.height + Space.row

    /// Include the circles and the gap above them in the row height.
    static func rowHeight(showsCircles: Bool) -> CGFloat {
        guard showsCircles else { return canvasSize.height }
        return circlesY + TrackerPlateDesign.workerCircleDiameter
    }
}

/// Where a plate's title and time stand: the title's column from `titleX` to `rightEdge`, and the time right-aligned on
/// the title strip's row, its baseline half a point above the title's. Shared by the master plate and the worker item.
struct TrackerPlateTextLayout {
    let titleX: CGFloat
    /// The text column's right edge, where the time right-aligns.
    let rightEdge: CGFloat
    let titleBaseline: CGFloat
    let timeBaseline: CGFloat

    static let titleTimeGap = Space.row

    /// The time column's width: one monospaced cell per glyph of the string, rounded up so the text never truncates.
    /// Hours have no upper bound, so a long run reads `100h00m`, wider than the usual six glyphs.
    static func timeWidth(for time: String) -> CGFloat {
        (CGFloat(time.count) * AppFonts.trackerTime.maximumAdvancement.width).rounded(.up)
    }

    /// The title's box: the column's width, shortened to clear the time while there is one.
    func titleWidth(time: String) -> CGFloat {
        guard !time.isEmpty else { return rightEdge - titleX }
        return rightEdge - Self.timeWidth(for: time) - Self.titleTimeGap - titleX
    }
}

enum TrackerNameplateColor {
    /// Every coloured bar in the tracker (the plates' project bars, the selected-session panel's, and the cast bar's
    /// amber fill) ships at this fraction of its colour's brightness: full brightness reads too loud against the flat
    /// terminal chrome (90% from 2026-10-02, 80% from 2026-10-21). Hue and saturation are untouched.
    static let barBrightness: CGFloat = 0.8

    static func barLightness(_ color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        return NSColor(
            hue: rgb.hueComponent,
            saturation: rgb.saturationComponent,
            brightness: rgb.brightnessComponent * barBrightness,
            alpha: rgb.alphaComponent
        )
    }
}

/// A low-rate clock shared by every view that counts in the list: `durations` ticks the live elapsed times once a
/// second. Views that read `time` redraw at the clock's rate instead of at display rate. Each clock has one timer, however many views read it, and it runs
/// only while some view is on screen and using it, so the redraw cost the terminal shares the main thread with stays
/// small and flat.
@MainActor @Observable
final class TrackerPulseClock {
    static let durations = TrackerPulseClock(framesPerSecond: 1)

    let framesPerSecond: Double
    private(set) var time: TimeInterval = Date.now.timeIntervalSinceReferenceDate
    /// How many ticks the clock has fired and how many timers it has started. Tests read them to check that the rate
    /// does not grow with the number of subscribers.
    @ObservationIgnored private(set) var ticks = 0
    @ObservationIgnored private(set) var timersStarted = 0
    @ObservationIgnored private var subscribers = 0
    @ObservationIgnored private var timer: Timer?

    var isRunning: Bool { timer != nil }

    init(framesPerSecond: Double) {
        self.framesPerSecond = framesPerSecond
    }

    func subscribe() {
        subscribers += 1
        guard timer == nil else { return }
        // Common modes keep the clock running while the user scrolls the list or drags a split.
        let timer = Timer(timeInterval: 1 / framesPerSecond, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick(at: .now)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        timersStarted += 1
    }

    func tick(at date: Date) {
        ticks += 1
        time = date.timeIntervalSinceReferenceDate
    }

    func unsubscribe() {
        subscribers = max(0, subscribers - 1)
        guard subscribers == 0 else { return }
        timer?.invalidate()
        timer = nil
    }
}

/// The page a view is on, for what it does only while that page shows: the shell sets it on the roots of the tracker, the dock
/// and the Battle Report. A view built outside the shell sees a page that always shows.
private struct PageVisibilityKey: EnvironmentKey {
    static let defaultValue = PageVisibility.alwaysShowing
}

extension EnvironmentValues {
    var pageVisibility: PageVisibility {
        get { self[PageVisibilityKey.self] }
        set { self[PageVisibilityKey.self] = newValue }
    }
}

/// A view that reads a clock only while it is on screen, its page shows and it has something to show on it. Not private: the
/// worker tag's turn time counts on the same clock. A hidden page's views never get `onDisappear`, so the page's own flag
/// (`PageVisibility`) stops the clock for them.
struct TrackerPulseSubscription: ViewModifier {
    let isActive: Bool
    let clock: TrackerPulseClock
    @Environment(\.pageVisibility) private var page
    @State private var onScreen = false
    @State private var gate = ClockSubscriptionGate()

    func body(content: Content) -> some View {
        content
            .onAppear {
                onScreen = true
                follow(pageShows: page.isShowing, onScreen: true)
            }
            .onDisappear {
                onScreen = false
                follow(pageShows: page.isShowing, onScreen: false)
            }
            .onChange(of: page.isShowing) { _, shows in
                follow(pageShows: shows, onScreen: onScreen)
            }
    }

    private func follow(pageShows: Bool, onScreen: Bool) {
        switch gate.update(wantsClock: isActive, onScreen: onScreen, pageShows: pageShows) {
        case .subscribe: clock.subscribe()
        case .unsubscribe: clock.unsubscribe()
        case nil: break
        }
    }
}

/// The plate's art, in the SVG's order: the master's project tab, the body over its drop shadow, the title strip, and the
/// band under it (the snippet strip), each strip with its inner shadow. The project colour shows only on the master's
/// project name and the disc's side diamonds; a working session shows on its portrait's ring.
/// Equatable, as the disc and the outline are: a plate whose text changed keeps its drawn art.
private struct TrackerPlateArt: View, Equatable {
    let artwork: TrackerPlateArtwork
    /// The health pips on the narration row; nil draws none.
    var healthPips: TrackerHealthPipsDraw?

    var body: some View {
        Canvas { context, _ in
            context.translateBy(x: TrackerPlateDesign.silhouetteMargin, y: TrackerPlateDesign.silhouetteMargin)
            if let tab = artwork.tab {
                if let interior = artwork.tabInterior {
                    // The border is the tab in the body's border colour with its interior over it; the body draws the bottom edge.
                    context.fill(tab, with: .color(AppPalette.lineSoftSubtle.swiftUI))
                    context.fill(interior, with: .color(AppPalette.panel.swiftUI))
                } else {
                    context.fill(tab, with: .color(AppPalette.panel.swiftUI))
                }
            }
            context.fillDropShadow(artwork.body, .raised)
            context.fill(artwork.body, with: .color(AppPalette.lineSoftSubtle.swiftUI))
            context.fill(artwork.titleStrip, with: .color(AppPalette.panel.swiftUI))
            context.fillInnerShadow(artwork.titleStrip, .strip)
            if let bar = artwork.bar {
                context.fill(bar, with: .color(AppPalette.panel.swiftUI))
                context.fillHealthPips(healthPips, in: bar)
                context.fillInnerShadow(bar, .strip)
            }
            if let snippetStrip = artwork.snippetStrip {
                context.fill(snippetStrip, with: .color(AppPalette.panel.swiftUI))
                context.fillHealthPips(healthPips, in: snippetStrip)
                context.fillInnerShadow(snippetStrip, .strip)
            }
        }
        .silhouetteFrame(artwork.size)
    }
}

/// The health pips a plate draws: how many are filled, and where the run starts on the narration row (the disc's right edge).
struct TrackerHealthPipsDraw: Equatable {
    let filled: Int
    let startX: CGFloat
}

private extension GraphicsContext {
    /// The pips over a narration row, clipped to its shape, in the plate's health colour: ten equal pips from the disc's
    /// edge to the row's end, and before them the reserve pip under the disc, lit even at 0. The disc and the text draw
    /// over them.
    func fillHealthPips(_ pips: TrackerHealthPipsDraw?, in strip: Path) {
        guard let pips else { return }
        let row = strip.boundingRect
        let gap = TrackerHealthPipsMetrics.gap
        let frames = TrackerHealthPips.frames(start: pips.startX, end: row.maxX.rounded(), gap: gap)
        guard let first = frames.first else { return }
        let reserve = (x: row.minX.rounded(.down), width: first.x - gap - row.minX.rounded(.down))
        drawLayer { clipped in
            clipped.clip(to: strip)
            clipped.drawHealthPips(
                frames, filled: pips.filled, color: AppPalette.health.swiftUI, rowY: row.minY, height: row.height,
                reserve: reserve.width > 0 ? reserve : nil
            )
        }
    }
}

extension GraphicsContext {
    /// A run of health pips, shared by the plates and the session banner: the run's slits in the well, the darkest,
    /// then filled pips in `color` and empty ones in the panel colour, so the slits show across the whole run. A
    /// `reserve` pip before the run is always filled.
    func drawHealthPips(
        _ frames: [(x: CGFloat, width: CGFloat)], filled: Int, color: Color, rowY: CGFloat, height: CGFloat,
        reserve: (x: CGFloat, width: CGFloat)? = nil
    ) {
        guard let first = frames.first, let last = frames.last else { return }
        let runStart = reserve?.x ?? first.x
        fill(Path(CGRect(x: runStart, y: rowY, width: last.x + last.width - runStart, height: height)), with: .color(AppPalette.well.swiftUI))
        if let reserve {
            fill(Path(CGRect(x: reserve.x, y: rowY, width: reserve.width, height: height)), with: .color(color))
        }
        for (index, frame) in frames.enumerated() {
            let fillColor = index < filled ? color : AppPalette.panel.swiftUI
            fill(Path(CGRect(x: frame.x, y: rowY, width: frame.width, height: height)), with: .color(fillColor))
        }
    }
}

/// The disc's fill and its portrait over the plate, over its drop shadow and under its inner shadow, so it sits above
/// the bar's pulse. The status ring and glow go over it.
struct TrackerPortraitDisc: View, Equatable {
    let artwork: TrackerPlateArtwork
    let portrait: SessionPortrait?

    var body: some View {
        Canvas { context, _ in
            context.translateBy(x: TrackerPlateDesign.silhouetteMargin, y: TrackerPlateDesign.silhouetteMargin)
            context.fillDropShadow(artwork.discEdge, .raised)
            Self.drawDisc(&context, artwork: artwork, portrait: portrait)
        }
        .silhouetteFrame(artwork.size)
    }

    /// The disc itself, in the artwork's coordinates: its fill, the picture washed to the plates' strength, and the inner shadow. The page flight draws
    /// its portraits through this too, so what flies is what the page draws.
    static func drawDisc(_ context: inout GraphicsContext, artwork: TrackerPlateArtwork, portrait: SessionPortrait?) {
        context.fill(artwork.discEdge, with: .color(TrackerPlateDesign.discFill.swiftUI))
        if let portrait {
            context.drawPortrait(portrait, in: artwork.discEdge, strength: TrackerPlateDesign.portraitStrength)
        }
        context.fillInnerShadow(artwork.discEdge, .discInner)
    }
}

/// The disc's stroke and the ornaments, over the status ring. The stroke takes the disc's inner shadow where it covers
/// it, so the ring under it keeps its own colour. The stroke and every outline-role ornament are the plate's border
/// colour.
private struct TrackerPortraitOutline: View, Equatable {
    let artwork: TrackerPlateArtwork
    let barColor: NSColor

    var body: some View {
        Canvas { context, _ in
            context.translateBy(x: TrackerPlateDesign.silhouetteMargin, y: TrackerPlateDesign.silhouetteMargin)
            context.drawLayer { ring in
                ring.clip(to: artwork.discRing)
                ring.stroke(artwork.disc, with: .color(AppPalette.lineSoftSubtle.swiftUI), lineWidth: artwork.discStroke)
                ring.fillInnerShadow(artwork.discEdge, .discInner)
            }
            for ornament in artwork.ornaments {
                context.fill(ornament.path, with: .color(color(for: ornament.role)), style: FillStyle(eoFill: true))
            }
        }
        .silhouetteFrame(artwork.size)
    }

    private func color(for role: TrackerPlateShapes.Role) -> Color {
        switch role {
        case .outline: AppPalette.lineSoftSubtle.swiftUI
        case .panel: AppPalette.panel.swiftUI
        case .project: barColor.swiftUI
        }
    }
}

/// A plate: its band (`PlateBand`: the cursor, the hover band, or the recolour hint), then the art, the portrait's disc with its status ring and glow, and the text over it. The canvas is the SVG's, so it starts above a master's row by the crown pieces' reach. The portrait's
/// logo is drawn over it in the row's content layer. The master plate and the worker item (`WorkerItemView`) both draw through it.
struct TrackerNameplateBackground<Text: View>: View {
    /// The plate's paths (`TrackerMasterPlate.artwork`, `WorkerPlateDesign.artwork(plateWidth:)`), and the row's height: the disc's outer diameter.
    let artwork: TrackerPlateArtwork
    let rowHeight: CGFloat
    let color: NSColor
    let showsCursor: Bool
    var pointerOver = false
    let isRecoloring: Bool
    let statusColor: NSColor?
    /// What the portrait's ring shows: a spinner while working, a still ring for the other active statuses.
    let ring: TrackerPortraitRing
    var finishColor: NSColor? = nil
    /// The class portrait or familiar on the disc; nil leaves the disc to the agent's logo, drawn over it.
    var portrait: SessionPortrait? = nil
    /// Whether the attached-session dot sits left of the disc: in the project colour, as the master's project name and side
    /// diamonds are. It draws outside the plate's silhouette, so it never moves the band, the hit shape or the layout.
    var showsAttachedDot = false
    /// The session's health score; nil (no score) draws no pips.
    var healthScore: Double? = nil
    /// The page flight's probe: set on a master's plate, it reports the circle the portrait's picture shows in (`TrackerPlateArtwork.pictureFrame`).
    var portraitProbe: TrackerPlateProbe? = nil
    /// The session whose picture the page flight holds back while it flies (`DashboardFlightHeld`), so the plate keeps no copy of it behind the layer. Set on
    /// a master's plate; the disc's stroke, the ring and the plate stay and fade with the tracker.
    var flightID: String? = nil
    let text: Text

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let band = PlateBand.color(showsCursor: showsCursor, pointerOver: pointerOver, recoloring: isRecoloring) {
                TrackerGlowView(path: artwork.glow, color: band.color)
                    .silhouetteFrame(artwork.size)
            }
            TrackerPlateArt(
                artwork: artwork,
                healthPips: healthScore.map { TrackerHealthPipsDraw(filled: TrackerHealthPips.filled(score: $0), startX: artwork.discEdge.boundingRect.maxX) }
            )
            .equatable()
            if let flightID {
                DashboardFlightHeld(sessionID: flightID) {
                    TrackerPortraitDisc(artwork: artwork, portrait: portrait)
                        .equatable()
                }
            } else {
                TrackerPortraitDisc(artwork: artwork, portrait: portrait)
                    .equatable()
            }
            if let portraitProbe {
                // In the plate's own coordinates, where `TrackerPortraitDisc` draws the picture.
                let picture = artwork.pictureFrame
                portraitProbe
                    .frame(width: picture.width, height: picture.height)
                    .offset(x: picture.minX, y: picture.minY)
                    .allowsHitTesting(false)
            }
            if let statusColor {
                TrackerPortraitStatus(geometry: artwork.statusGeometry, color: statusColor, ring: ring, finishColor: finishColor)
            }
            TrackerPortraitOutline(artwork: artwork, barColor: TrackerNameplateColor.barLightness(color))
                .equatable()
            if showsAttachedDot {
                artwork.attachedDot
                    .fill(TrackerNameplateColor.barLightness(color).swiftUI)
                    .allowsHitTesting(false)
            }
            text
        }
        .frame(width: artwork.size.width, height: artwork.size.height, alignment: .topLeading)
        .offset(y: -TrackerPlateDesign.svgDiscInset)
        .frame(width: artwork.plateWidth, height: rowHeight, alignment: .topLeading)
    }
}

/// A session's round portrait alone, with no plate: the disc, its class portrait, the status ring and glow, and the ornaments, then the agent's
/// badge on it (or, with no class portrait, the agent's logo on the disc). The frame is the disc's outer diameter; the badge hangs
/// `badgeOverhang` past its left edge and bottom, and the ring and glow draw past it, so a caller leaves that room round it.
struct TrackerPortraitOnly: View {
    let portrait: SessionPortrait?
    let agent: String
    let status: TrackerStatusStyle
    let isMaster: Bool
    let barColor: NSColor
    /// The disc's outer diameter: the plate's own, or larger where the row wants a bigger portrait (the art scales whole, the badge does not).
    var diameter: CGFloat?
    /// Whether the agent's badge hangs on the disc (a worker's plate in the Battle Report's Workers section has none).
    var showsBadge = true
    /// The page flight's probe: it reports the circle the picture shows in (`TrackerPlateArtwork.pictureFrame`, scaled with the art).
    var probe: TrackerPlateProbe? = nil

    /// A master's disc and ring are the old selected-session panel's (`TrackerPlateDesign.panelPortrait`); a worker's are its plate's.
    private var artwork: TrackerPlateArtwork {
        isMaster ? TrackerPlateDesign.panelPortrait : WorkerPlateDesign.portraitArtwork
    }
    /// The disc's outer edge in the artwork's coordinates: where the portrait's frame starts, and how wide it is before scaling.
    private var discFrame: CGRect { artwork.discEdge.boundingRect }
    private var badgeDiameter: CGFloat { isMaster ? TrackerPlateDesign.badgeDiameter : WorkerItemMetrics.badgeDiameter }

    var body: some View {
        let nativeDiameter = discFrame.width
        let side = diameter ?? nativeDiameter
        let scale = side / nativeDiameter
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                TrackerPortraitDisc(artwork: artwork, portrait: portrait)
                    .equatable()
                TrackerPortraitStatus(geometry: artwork.statusGeometry, color: status.color, ring: status.ring, finishColor: status.finishColor)
                TrackerPortraitOutline(artwork: artwork, barColor: barColor)
                    .equatable()
            }
            .frame(width: artwork.size.width, height: artwork.size.height, alignment: .topLeading)
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: -discFrame.minX * scale, y: -discFrame.minY * scale)
            if let probe {
                let picture = artwork.pictureFrame
                probe
                    .frame(width: picture.width * scale, height: picture.height * scale)
                    .offset(x: (picture.minX - discFrame.minX) * scale, y: (picture.minY - discFrame.minY) * scale)
                    .allowsHitTesting(false)
            }
            if portrait == nil {
                TrackerAgentMark(agent: agent, shortcutNumber: nil, diameter: side, logoSide: side * TrackerPlateDesign.logoShare)
            } else if showsBadge {
                // Its left edge and bottom edge hang `badgeOverhang` outside the disc's.
                TrackerAgentBadge(agent: agent, diameter: badgeDiameter)
                    .offset(x: -TrackerPlateDesign.badgeOverhang, y: side + TrackerPlateDesign.badgeOverhang - badgeDiameter)
            }
        }
        .frame(width: side, height: side, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

private extension View {
    /// Sizes a silhouette layer to its canvas plus the margin on every side, offset so the canvas origin stays put.
    func silhouetteFrame(_ canvas: CGSize) -> some View {
        let margin = TrackerPlateDesign.silhouetteMargin
        return frame(width: canvas.width + 2 * margin, height: canvas.height + 2 * margin)
            .offset(x: -margin, y: -margin)
    }
}

/// The plate band: a solid Core Animation shape in the silhouette path's shape, so it hugs the whole plate and portrait.
private struct TrackerGlowView: NSViewRepresentable {
    let path: CGPath
    let color: NSColor

    func makeNSView(context: Context) -> TrackerGlowNSView {
        TrackerGlowNSView()
    }

    func updateNSView(_ view: TrackerGlowNSView, context: Context) {
        view.configure(path: path, color: color)
    }
}

/// The band is a filled shape layer with no shadow or blur, so its edge is hard. It holds one opacity, with no animation.
final class TrackerGlowNSView: NSView {
    static let bandOpacity: Float = 0.6

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeBackingLayer() -> CALayer {
        CAShapeLayer()
    }

    func configure(path: CGPath, color: NSColor) {
        guard let shape = layer as? CAShapeLayer else { return }
        shape.isGeometryFlipped = true
        shape.path = path
        shape.fillColor = color.cgColor
        shape.opacity = Self.bandOpacity
    }
}

/// One line of plate text. `baseline` is the y its glyphs stand on, snapped to the display's pixels, and `x` and
/// `width` set the box it aligns within. A baseline half a pixel off the grid snaps up: the SVGs centre each line's
/// cap height in its strip on half points, and the half pixel up keeps the lowercase that fills most lines from
/// sitting on the strip's bottom edge at 1x. The text hangs off a zero-size anchor, so it never grows its container. A line
/// that `castsShadow` has the SVGs' text drop shadow under it.
struct TrackerPlateLine: View {
    let text: String
    let font: NSFont
    let color: NSColor
    let x: CGFloat
    let width: CGFloat
    let baseline: CGFloat
    var alignment: Alignment = .leading
    var castsShadow = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .overlay(alignment: .topLeading) {
                label
                    .frame(width: width, alignment: alignment)
                    .alignmentGuide(.top) { $0[.firstTextBaseline] }
            }
            .offset(x: x, y: pixelBaseline)
    }

    /// The baseline on the first whole pixel at or below it.
    private var pixelBaseline: CGFloat {
        (baseline * displayScale - 0.5).rounded(.up) / displayScale
    }

    @ViewBuilder private var label: some View {
        let line = Text(text)
            .font(font.swiftUI)
            .foregroundStyle(color.swiftUI)
            .lineLimit(1)
            .truncationMode(.tail)
        if castsShadow {
            line.shadow(
                color: AppPalette.shadow.swiftUI.opacity(TrackerPlateShadow.textOpacity),
                radius: TrackerPlateShadow.textBlur,
                y: TrackerPlateShadow.textDrop
            )
        } else {
            line
        }
    }
}

/// The elapsed time of a working session as `01m20s`, as the SVGs set it. `content` gets the string, empty when the
/// session has no time to show. A time that counts from an instant redraws once a second on the shared duration clock
/// while it is on screen; a fixed or empty one is drawn once, with no clock.
struct TrackerElapsedTime<Content: View>: View {
    /// The turn's clock, nil while the session does not work: no other state shows a time.
    let clock: TurnClock?
    @ViewBuilder let content: (String) -> Content

    init(clock: TurnClock?, @ViewBuilder content: @escaping (String) -> Content) {
        self.clock = clock
        self.content = content
    }

    init(session: TrackerSession, @ViewBuilder content: @escaping (String) -> Content) {
        self.init(clock: TrackerRenderer.status(for: session).kind == .working ? TurnClock(session) : nil, content: content)
    }

    /// Whether the string changes as time passes: the session counts from an instant and shows a time.
    static func isLive(session: TrackerSession) -> Bool {
        isLive(clock: TrackerRenderer.status(for: session).kind == .working ? TurnClock(session) : nil)
    }

    static func isLive(clock: TurnClock?) -> Bool {
        guard case .since = clock else {
            return false
        }
        return !TrackerRenderer.durationLabel(clock: clock).isEmpty
    }

    var body: some View {
        if Self.isLive(clock: clock) {
            TrackerLiveElapsedTime(clock: clock, content: content)
        } else {
            content(TrackerSession.unitTime(TrackerRenderer.durationLabel(clock: clock)))
        }
    }
}

/// A time that counts. It reads the duration clock, so it redraws once a second, and holds a subscription on it while on
/// screen. The string comes from the instant of the redraw, so a stale tick never shows an old time.
private struct TrackerLiveElapsedTime<Content: View>: View {
    let clock: TurnClock?
    let content: (String) -> Content

    @Environment(\.pageVisibility) private var page

    var body: some View {
        // A hidden page reads no tick, so the shared clock does not redraw it. Reading the flag redraws it on show, from the instant of
        // that redraw: the time is current on the first frame, with no tick waited for.
        if page.isShowing {
            let _ = TrackerPulseClock.durations.time
        }
        content(TrackerSession.unitTime(TrackerRenderer.durationLabel(clock: clock)))
            .modifier(TrackerPulseSubscription(isActive: true, clock: .durations))
    }
}

/// The master plate's text, drawn in the background over the portrait: the project name in its tab, the title and
/// the elapsed time on the title strip, and the snippet on the band below, as the SVG sets them. The Dashboard's plate leaves
/// the snippet and the time out (its row shows both beside the plate) and puts the session id in the tab, right-aligned.
struct TrackerPlateText: View {
    let rendered: TrackerRenderedSession
    let projectName: String
    let look: RowLook
    let showSessionID: Bool
    var showsSnippet = true
    var showsTime = true
    var showsIDInTab = false
    /// The project name's and id's baseline in the tab.
    var projectBaseline = TrackerMasterPlate.projectBaseline
    /// The plate's right edge from its left, where the Dashboard's pane stretches it; the tracker's is the design's.
    var plateWidth = TrackerPlateDesign.plateWidth

    private var session: TrackerSession { rendered.session }
    private var title: String { showSessionID ? session.id : (session.title.isEmpty ? session.id : session.title) }
    private var snippet: String { TrackerRenderer.snippet(for: session) }
    private var titleColor: NSColor { look.text.color }
    private var textRightEdge: CGFloat { plateWidth - Space.item }
    private var textLayout: TrackerPlateTextLayout {
        TrackerPlateTextLayout(
            titleX: TrackerMasterPlate.textX,
            rightEdge: textRightEdge,
            titleBaseline: TrackerPlateDesign.topLevelTitleBaseline,
            timeBaseline: TrackerPlateDesign.topLevelTimeBaseline
        )
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            TrackerPlateLine(
                text: projectName,
                font: AppFonts.monoSmall,
                color: TrackerNameplateColor.barLightness(rendered.groupColor),
                x: TrackerMasterPlate.textX,
                width: textRightEdge - TrackerMasterPlate.textX,
                baseline: projectBaseline
            )
            if showsIDInTab {
                TrackerPlateLine(
                    text: session.id,
                    font: AppFonts.monoSmall,
                    color: AppPalette.textMeta,
                    x: TrackerMasterPlate.textX,
                    width: textRightEdge - TrackerMasterPlate.textX,
                    baseline: projectBaseline,
                    alignment: .trailing
                )
            }
            TrackerElapsedTime(session: session) { time in
                TrackerPlateTitleRow(title: title, time: showsTime ? time : "", layout: textLayout, color: titleColor)
            }
            if showsSnippet, !snippet.isEmpty {
                TrackerPlateLine(
                    text: snippet,
                    font: AppFonts.trackerSummary,
                    color: AppPalette.textMeta,
                    x: TrackerMasterPlate.textX,
                    width: textRightEdge - TrackerMasterPlate.textX,
                    baseline: TrackerMasterPlate.snippetBaseline,
                    castsShadow: true
                )
            }
        }
    }
}

/// The title on a plate's title strip, and the time right-aligned on its row while there is one. The time's column fits its string. Shared by the
/// master plate and the worker item, which draws the worker plate at its own width (`layout.rightEdge`).
struct TrackerPlateTitleRow: View {
    let title: String
    let time: String
    let layout: TrackerPlateTextLayout
    let color: NSColor
    /// Where the title must end at the latest, short of something else on the strip (the worker item's TUI badge); nil for the layout's own end.
    var titleEnd: CGFloat?
    /// The tracker's plates cast a soft shadow under the title; the Battle Report's flat ones do not.
    var castsShadow = true

    var body: some View {
        let timeWidth = TrackerPlateTextLayout.timeWidth(for: time)
        let titleWidth = min(layout.titleWidth(time: time), titleEnd.map { $0 - layout.titleX } ?? .infinity)
        return ZStack(alignment: .topLeading) {
            TrackerPlateLine(
                text: title,
                font: AppFonts.trackerTitle,
                color: color,
                x: layout.titleX,
                width: max(titleWidth, 0),
                baseline: layout.titleBaseline,
                castsShadow: castsShadow
            )
            if !time.isEmpty {
                TrackerPlateLine(
                    text: time,
                    font: AppFonts.trackerTime,
                    color: AppPalette.textMeta,
                    x: layout.rightEdge - timeWidth,
                    width: timeWidth,
                    baseline: layout.timeBaseline,
                    alignment: .trailing
                )
            }
        }
    }
}

/// The agent's mark on the portrait, and under the plate its workers' circles. Drawn over the plate's
/// background. A disc with a class portrait carries the agent's logo in a badge at its bottom-left; one without (a row
/// with no known class) shows the logo on the disc itself.
private struct TrackerSessionRowContent: View {
    let rendered: TrackerRenderedSession
    let portrait: SessionPortrait?
    let shortcutNumber: Int?
    let workers: [TrackerRenderedSession]
    let cast: TrackerSessionRow.CastRowState

    @Environment(\.trackerPlateRegistry) private var plateRegistry
    private typealias Plate = TrackerMasterPlate
    private var session: TrackerSession { rendered.session }
    private var showsCircles: Bool { !workers.isEmpty }
    /// How far the cast row has pushed the row's bottom (and the circles) down: all the way while it is open.
    private var castExtra: CGFloat { cast.isOpen ? TrackerCastLayout.extraHeight : 0 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if portrait == nil {
                TrackerAgentMark(
                    agent: session.agent,
                    shortcutNumber: shortcutNumber,
                    diameter: Plate.portraitDiameter,
                    logoSide: Plate.logoSide
                )
                .offset(x: Plate.portraitOrigin.x, y: Plate.portraitOrigin.y)
            } else {
                if let shortcutNumber {
                    TrackerShortcutNumber(number: shortcutNumber, diameter: Plate.portraitDiameter, side: Plate.logoSide)
                        .offset(x: Plate.portraitOrigin.x, y: Plate.portraitOrigin.y)
                }
                TrackerAgentBadge(agent: session.agent)
                    .offset(x: Plate.badgeOrigin.x, y: Plate.badgeOrigin.y)
            }
            if let bar = cast.bar {
                TrackerCastRow(cast: bar.cast, isFinishing: bar.isFinishing)
                    .opacity(cast.isBarVisible ? 1 : 0)
                    .offset(x: TrackerCastLayout.squareX, y: TrackerCastLayout.top)
            }
            if showsCircles {
                TrackerWorkerSummaryRow(workers: workers)
                    .background(TrackerPlateProbe(key: TrackerPlateRegistry.circlesKey(session.id), registry: plateRegistry))
                    .offset(x: Plate.circlesX, y: Plate.circlesY + castExtra)
            }
        }
        .frame(width: Plate.canvasSize.width, height: Plate.rowHeight(showsCircles: showsCircles) + castExtra, alignment: .topLeading)
    }
}

/// Equal while what it draws is equal, whatever its callbacks, which act on the row's own session: a tracker update
/// draws only the plates that changed, and a moved cursor only the two plates it left and reached.
private struct TrackerSessionRow: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rendered == rhs.rendered && lhs.projectName == rhs.projectName && lhs.isSelected == rhs.isSelected
            && lhs.showsAttachedDot == rhs.showsAttachedDot && lhs.areaFocused == rhs.areaFocused
            && lhs.shortcutNumber == rhs.shortcutNumber && lhs.commandLongPressIsActive == rhs.commandLongPressIsActive
            && lhs.workers == rhs.workers
    }

    let rendered: TrackerRenderedSession
    let projectName: String
    let selectedID: String?
    /// The session open in the terminal, whose plate carries the dot (`TrackerAttachedDot`).
    let attachedID: String?
    let areaFocused: Bool
    let shortcutNumber: Int?
    let commandLongPressIsActive: Bool
    /// The master's workers, drawn as circles under its plate.
    let workers: [TrackerRenderedSession]
    var onSelect: (String) -> Void
    var onActivate: (TrackerSession) -> Void
    var onEditSession: (TrackerSession) -> Void
    @Environment(\.trackerPlateRegistry) private var plateRegistry

    /// The cast row's state: what it shows, whether the row has opened for it, and whether the bar has faded in.
    struct CastRowState {
        var phase = TrackerCastPhase.hidden
        var bar: TrackerCastBar?
        var isOpen = false
        var isBarVisible = false
    }

    @State private var cast = CastRowState()
    /// Bumped on every cast change, so a finish scheduled for an earlier cast does nothing.
    @State private var castGeneration = 0

    private typealias Plate = TrackerMasterPlate
    private var session: TrackerSession { rendered.session }
    private var portrait: SessionPortrait? { SessionPortrait(session: session) }
    private var isSelected: Bool { selectedID == session.id }
    private var showsAttachedDot: Bool {
        TrackerAttachedDot.isShown(onPlate: session.id, workerIDs: workers.map(\.session.id), attachedID: attachedID)
    }

    var body: some View {
        #if DEBUG
        let _ = RenderBodyCount.trackerPlates += 1
        #endif
        ListRow(
            selected: isSelected,
            leadingInset: 0,
            hitOutset: Plate.hitOutset,
            hitOverhang: portrait == nil ? Path() : Plate.badgeHitShape,
            onTap: {
                onSelect(session.id)
                onActivate(session)
            },
            onHighlight: {
                // Hover moves the tracker's cursor only while the tracker has the keys.
                guard areaFocused else {
                    return
                }
                PointerHighlight.cursor.pointerMoved(to: session.id)
                onSelect(session.id)
            },
            leadingDecoration: { EmptyView() },
            background: { selected, pointerOver in
                let showsCursor = PlateBand.showsCursor(highlighted: selected, areaFocused: areaFocused)
                TrackerNameplateBackground(
                    artwork: Plate.artwork,
                    rowHeight: Plate.canvasSize.height,
                    color: rendered.groupColor,
                    showsCursor: showsCursor,
                    pointerOver: pointerOver,
                    isRecoloring: rendered.recolorEditHint != nil,
                    statusColor: rendered.status.color,
                    ring: rendered.status.ring,
                    finishColor: rendered.status.finishColor,
                    portrait: portrait,
                    showsAttachedDot: showsAttachedDot,
                    healthScore: session.healthScore,
                    portraitProbe: portrait == nil ? nil : TrackerPlateProbe(key: TrackerPlateRegistry.portraitKey(session.id), registry: plateRegistry),
                    flightID: portrait == nil ? nil : session.id,
                    text: TrackerPlateText(
                        rendered: rendered,
                        projectName: projectName,
                        look: RowLook.pick(highlighted: showsCursor, areaFocused: true),
                        showSessionID: commandLongPressIsActive
                    )
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            },
            content: {
                TrackerSessionRowContent(
                    rendered: rendered,
                    portrait: portrait,
                    shortcutNumber: commandLongPressIsActive ? shortcutNumber : nil,
                    workers: workers,
                    cast: cast
                )
            }
        )
        .onAppear { showCastAtOnce() }
        .onChange(of: session.cast) { updateCast() }
        .onChange(of: rendered.status.kind) { updateCast() }
        .modifier(TrackerStoppedDimming(isStopped: rendered.status.kind == .stopped))
        .help(tooltip)
        .accessibilityLabel("\(session.title.isEmpty ? session.id : session.title), \(rendered.status.classification.label)")
        .contextMenu {
            Button("Edit Session…") {
                onEditSession(session)
            }
        }
        .background(TrackerPlateProbe(key: rendered.session.id, registry: plateRegistry))
        .id(session.id)
    }

    /// A row that appears mid-cast shows it already open, with nothing to animate.
    private func showCastAtOnce() {
        let phase = TrackerCastPhase.hidden.next(cast: session.cast, status: rendered.status.kind)
        guard phase.isOpen else { return }
        cast = CastRowState(phase: phase, bar: TrackerCastPhase.bar(after: phase, holding: nil), isOpen: true, isBarVisible: true)
    }

    /// Moves the cast row on as the payload's cast changes. A cast opens the row on the standard motion step
    /// animation and fades the bar in once it is open; an ended cast flashes, fades the bar, then closes the row. A new
    /// cast takes over at once; a blocked or needs-input status hides the cast with no flash. Reduce motion skips the
    /// flash and every animation.
    private func updateCast() {
        let next = cast.phase.next(cast: session.cast, status: rendered.status.kind)
        guard next != cast.phase else { return }
        castGeneration += 1
        let generation = castGeneration
        cast.phase = next
        cast.bar = TrackerCastPhase.bar(after: next, holding: cast.bar)
        switch next {
        case .casting:
            let opensRow = !cast.isOpen
            withAnimation(Motion.animation(.standard)) { cast.isOpen = true }
            withAnimation(Motion.animation(.fast, after: opensRow ? .standard : nil)) { cast.isBarVisible = true }
        case .finishing:
            closeCastRow(after: Motion.duration(.standard), generation: generation)
        case .hidden:
            closeCastRow(after: 0, generation: generation)
        }
    }

    /// Fades the cast bar after `delay`, then closes the row, unless a newer cast update took over meanwhile.
    private func closeCastRow(after delay: TimeInterval, generation: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard generation == castGeneration else { return }
            withAnimation(Motion.animation(.fast)) { cast.isBarVisible = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.duration(.fast)) {
                guard generation == castGeneration else { return }
                withAnimation(Motion.animation(.standard)) {
                    cast.isOpen = false
                    cast.phase = .hidden
                    cast.bar = nil
                }
            }
        }
    }

    /// The plate's hover text: the health reason, then the switch shortcut, each on its own line.
    private var tooltip: String {
        [TrackerHealthPips.tooltip(for: session), shortcutTooltip].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private var shortcutTooltip: String? {
        guard let shortcutNumber else { return nil }
        return "Switch to session \(shortcutNumber)  \(Keymap.Command.selectSession[shortcutNumber - 1].displayGlyph)"
    }
}

/// Dims a stopped row after compositing it, so the plate and its contents fade as one. Other rows
/// stay out of an offscreen group, which would re-composite the whole row on every ring and bar frame.
struct TrackerStoppedDimming: ViewModifier {
    let isStopped: Bool

    func body(content: Content) -> some View {
        if isStopped {
            content.compositingGroup().opacity(0.65)
        } else {
            content
        }
    }
}

/// The Command-held shortcut number, on a dimmed circle of `side` at the centre of a disc `diameter` across.
struct TrackerShortcutNumber: View {
    let number: Int
    let diameter: CGFloat
    let side: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .fill(AppPalette.window.withAlphaComponent(0.86).swiftUI)
                .frame(width: side, height: side)
            Text("\(number)")
                .font(AppFonts.monoBold.swiftUI)
                .foregroundStyle(AppPalette.text.swiftUI)
        }
        .frame(width: diameter, height: diameter)
    }
}

/// The agent's badge at a portrait's bottom-left, from `Portrait.svg`: the disc's fill, a 1pt `lineSoftSubtle` border and the
/// agent's logo in the mark tint (Claude's and Pi's keep their own colours).
/// A master's badge is `TrackerPlateDesign.badgeDiameter` across; the worker item's is smaller (`WorkerItemMetrics`) and the Worker Log's agent
/// stack draws the same disc with its own ring.
struct TrackerAgentBadge: View {
    let agent: String
    var diameter = TrackerPlateDesign.badgeDiameter
    var border = AppPalette.lineSoftSubtle
    /// Pi's side where it differs: its mark is a solid block inset in its box, so at `logoShare` of the disc it reads far smaller than the
    /// line-drawn marks.
    var piLogoSide: CGFloat?

    /// The logo's side: `TrackerPlateDesign.logoShare` of the diameter.
    private var logoSide: CGFloat {
        (AgentKind(name: agent) == .pi ? piLogoSide : nil) ?? diameter * TrackerPlateDesign.logoShare
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(TrackerPlateDesign.discFill.swiftUI)
            Circle()
                .strokeBorder(border.swiftUI, lineWidth: Token.Size.divider)
            if let image = TrackerAgentMark.image(for: agent, side: logoSide, tint: AppPalette.agentMarkTint) {
                Image(nsImage: image)
            }
        }
        .frame(width: diameter, height: diameter)
    }
}

/// Not private: the worker chat dock reuses `image(for:side:tint:)` for the same per-agent mark
/// the tracker draws, rather than re-deriving it.
struct TrackerAgentMark: View {
    let agent: String
    let shortcutNumber: Int?
    /// The disc's outer diameter. The frame is this wide, so the logo sits at a whole-point offset from the frame's
    /// whole-point origin. The plate's canvas draws the disc itself.
    let diameter: CGFloat
    /// The logo's side, as the SVGs size it for each disc.
    let logoSide: CGFloat

    var body: some View {
        ZStack {
            if let image = Self.image(for: agent, side: logoSide, tint: AppPalette.muted) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: logoSide, height: logoSide)
                    .clipShape(Circle())
            }
            if let shortcutNumber {
                TrackerShortcutNumber(number: shortcutNumber, diameter: diameter, side: logoSide)
            }
        }
        .frame(width: diameter, height: diameter)
    }

    static func image(for agentName: String, side: CGFloat = 12, tint: NSColor = AppPalette.text) -> NSImage? {
        let canvasSize = NSSize(width: side, height: side)
        switch AgentKind(name: agentName) {
        case .claude:
            return AppSymbolStyle.resourceImage(
                name: "claude",
                fileExtension: "svg",
                subdirectory: "AgentLogos",
                canvasSize: canvasSize
            )
        case .codex:
            return AppSymbolStyle.resourceImage(
                name: "codex-openai-color",
                fileExtension: "svg",
                subdirectory: "AgentLogos",
                canvasSize: canvasSize,
                tintColor: tint
            )
        case .pi:
            if let image = AppSymbolStyle.resourceImage(
                name: "pi",
                fileExtension: "svg",
                subdirectory: "AgentLogos",
                canvasSize: canvasSize
            ) {
                return image
            }
            return AppSymbolStyle.glyphImage(
                "π",
                font: AppFonts.monospaced(size: side * 0.58, weight: .semibold),
                color: AppPalette.pi,
                canvasSize: canvasSize
            )
        // A disc glyph fills the logo square: its ink then matches the SF symbol it replaced, which was fitted into that square
        // (the terminal 24 x 19 on the 30pt logo, 19 x 15 on 24pt, 11.5 x 9 on 15pt, where 0.58 of the side gave half that).
        case .shell:
            return AppIcon.discShellTerminal.image(glyphSide: side, canvasSide: side, tint: AppPalette.muted)
        case .unknown:
            return AppIcon.discUnknownMask.image(glyphSide: side, canvasSide: side, tint: AppPalette.muted)
        }
    }
}


private enum TrackerSkeletonMetrics {
    /// The ghost breathes between these, dimmer than a stopped plate (`TrackerStoppedDimming`, 0.65).
    static let pulseFrom = 0.4
    static let pulseTo = 0.5
    static let shellTitleWidth: CGFloat = 100
}

/// The tracker while the service starts, as ghosts of its own plates: a master plate drawn from the real artwork with no
/// text, status or portrait, its workers' circles under it, and a shell row under them. All of
/// it breathes together (`SkeletonPulse`).
private struct TrackerSkeletonPlaceholder: View {
    private typealias Metrics = TrackerSkeletonMetrics
    let topInset: CGFloat

    var body: some View {
        SkeletonPulse(from: Metrics.pulseFrom, to: Metrics.pulseTo) {
            VStack(alignment: .leading, spacing: TrackerListMetrics.spacing) {
                VStack(alignment: .leading, spacing: Space.row) {
                    plate
                    HStack(spacing: TrackerPlateDesign.workerCircleGap) {
                        ForEach(0..<2, id: \.self) { _ in
                            TrackerWorkerCircle(status: nil) { EmptyView() }
                        }
                    }
                    .padding(.leading, TrackerMasterPlate.circlesX)
                }
                Spacer(minLength: TrackerListMetrics.avatarClearance)
                shellRow
            }
            // Where the real list will put its first plate and its pinned shell section.
            .padding(.leading, TrackerListMetrics.sidePadding)
            .padding(.top, topInset)
            .padding(.bottom, TrackerListMetrics.verticalPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// The plate as it rests with nothing to say: its art over an empty disc, the diamonds in the colour of an idle session.
    private var plate: some View {
        TrackerNameplateBackground(
            artwork: TrackerMasterPlate.artwork,
            rowHeight: TrackerMasterPlate.canvasSize.height,
            color: AppPalette.inert,
            showsCursor: false,
            isRecoloring: false,
            statusColor: nil,
            ring: .none,
            text: EmptyView()
        )
    }

    /// A shell row at rest: its disc and glyph, and a ghost of its title.
    private var shellRow: some View {
        ZStack(alignment: .leading) {
            ShellRowDisc(glyphColor: AppPalette.textMeta, borderColor: AppPalette.item)
                .padding(.leading, TrackerShellMetrics.discLead)
            SkeletonBar(width: Metrics.shellTitleWidth)
                .padding(.leading, TrackerShellMetrics.titleLead)
        }
        .frame(width: TrackerShellMetrics.rowWidth, height: TrackerShellMetrics.rowHeight, alignment: .leading)
    }
}
