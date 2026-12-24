import AppKit
import Darwin
import Foundation
import QuestmasterCore

enum TerminalSessionChipResolver {
    static func cleanSessionID(_ id: String?) -> String? {
        QuestmasterCore.cleanSessionID(id)
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let config: LaunchConfiguration
    private let daemonConnection: DaemonConnection
    private var shellHandles: ShellWindowController.Handles?
    private var mutationClient: ServeMutationSending?
    private var directorySuggestionClient: ServeDirectorySuggesting?
    private var modelSuggestionClient: ServeModelSuggesting?
    private var reasoningEffortSuggestionClient: ServeReasoningEffortSuggesting?
    private var workerFeedClient: UnixSocketMutationClient?
    private let newSessionPresenter = NewSessionSheetPresenter()
    private let newQuestPresenter = NewQuestSheetPresenter()
    private let settingsPresenter = SettingsSheetPresenter()
    private let destructiveConfirmationPresenter = DestructiveConfirmationPresenter()
    private let caffeineController = CaffeineController()
    private var sessionCoordinator: SessionCoordinator?
    private let menuController = MenuController()
    private let signalHandler = SignalHandler()
    /// A signal (SIGINT, SIGTERM) ends the app without asking about unsaved instructions: nobody is there to answer. The close
    /// that follows an answered prompt sets it too, so the quit after the window closes does not ask again.
    private var quitsWithoutAsking = false
    private let runtimeStore: RuntimeStore
    private var didStartEnvironmentDependentServices = false
    private var isResolvingStartupSession = true
    /// The app opens on the Battle Report (decided 2026-12-24).
    private let navigation = NavigationStore(opensOnDashboard: true)
    private let dockCoordinator = DockCoordinator()
    private let workerChatStore = WorkerChatStore(
        isFullTranscript: WorkerLogTranscriptPreference.isOn(),
        saveFullTranscript: { WorkerLogTranscriptPreference.save($0) }
    )
    private let pullRequestStore = PullRequestStore()
    private var isOpeningPullRequestDiff = false
    private let questLogStore = QuestLogStore()
    private let questLogFilter = QuestLogFilter()
    private let questLogPageScroll = QuestLogPageScroll()
    private lazy var workerChatController = WorkerChatController(
        store: workerChatStore,
        feedClient: { [weak self] in self?.workerFeedClient }
    )
    private lazy var pullRequestController = PullRequestController(
        store: pullRequestStore,
        client: { [weak self] in self?.workerFeedClient }
    )
    /// Its filter sets the Worker Log's app-wide Action ticks, so it holds the log's own store.
    private lazy var dashboardStore = DashboardStore(
        appLog: workerChatStore,
        cardContent: DashboardCardContentPreference.load(),
        saveCardContent: { DashboardCardContentPreference.save($0) },
        cardForm: DashboardCardFormPreference.load(),
        saveCardForm: { DashboardCardFormPreference.save($0) },
        sidebarWanted: DashboardSidebarPreference.load(),
        saveSidebarWanted: { DashboardSidebarPreference.save($0) }
    )
    private lazy var dashboardController = DashboardController(
        store: dashboardStore,
        client: { [weak self] in self?.workerFeedClient },
        showToast: { [weak self] in self?.toastPresenter.show($0) }
    )
    private lazy var dashboardTerminal = DashboardTerminalController(
        store: dashboardStore,
        pageView: { [weak self] in self?.shellHandles?.dashboardHosting },
        mutationClient: { [weak self] in self?.mutationClient },
        // The terminal page's host (a `DeferredTerminalHost` until the engine is up), whose engine the second host shares.
        primaryHost: { [weak self] in self?.terminalSessionController.terminalHost },
        startDirectory: { [weak self] in self?.dashboardTerminalDirectory() ?? NSHomeDirectory() },
        focusPage: { [weak self] in self?.focusCoordinator.focusCurrentRegion() },
        showError: { [weak self] label, message in self?.errorPresenter.showMutationFailure(label: label, errorDescription: message) }
    )
    /// Which page shows. While the Battle Report covers the terminal page, the tracker, the Worker Log and the Watcher read nothing and
    /// catch up when it shows again (`catchUpTerminalPage`).
    private let shellPages = ShellPages()
    private var terminalPageObservation: PageVisibilityObservation?
    private lazy var shellWindowController = ShellWindowController(
        runtimeStore: runtimeStore,
        workerChatStore: workerChatStore,
        pullRequestStore: pullRequestStore,
        navigation: navigation,
        newSessionPresenter: newSessionPresenter,
        newQuestPresenter: newQuestPresenter,
        settingsPresenter: settingsPresenter,
        destructiveConfirmationPresenter: destructiveConfirmationPresenter,
        dashboard: DashboardWiring(
            navigation: navigation,
            store: dashboardStore,
            onJump: { [weak self] in self?.attachSession($0) },
            onEditQuest: { [weak self] in self?.editQuest(id: $0) },
            onSessionAction: { [weak self] in self?.runSessionAction($0, sessionID: $1) ?? false },
            onOpenPullRequest: { NSWorkspace.shared.open($0) },
            onPullRequestMenu: { [weak self] in self?.runDashboardPullRequestMenu($0, key: $1, url: $2) },
            onOpenArtifact: { [weak self] in self?.openArtifactInColumn($0) },
            onShowArtifacts: { [weak self] in self?.showArtifactsInColumn(of: $0) },
            onArtifactAction: { [weak self] in self?.runArtifactAction($0, artifactID: $1) },
            onFocusPage: { [weak self] in self?.focusCoordinator.focusCurrentRegion() },
            terminalView: dashboardTerminal.containerView,
            onTerminalVisible: { [weak self] in self?.dashboardTerminal.setVisible($0) }
        ),
        pages: shellPages
    )
    private var focusCoordinator: ShellFocusCoordinator!
    private var errorPresenter: ErrorPresentationController!
    private var toastPresenter: ToastPresentationController!
    private var terminalSessionController: TerminalSessionController!
    private var runtimeConnectionController: RuntimeConnectionController!
    private var snapshotRenderer: ShellSnapshotRenderer!
    private var lastSessionPersistence: RuntimeStoreObservation?
    /// Waits for the first tracker while launch restore picks a fallback session.
    private var startupTrackerObservation: RuntimeStoreObservation?
    private var lastPersistedSessionID: String?

    override init() {
        config = LaunchConfiguration.load()
        daemonConnection = DaemonConnection(config: config)
        AppBackendEnvironment.activate(config.backend)
        runtimeStore = RuntimeStore(
            sourceLabel: config.sourceLabel,
            currentTerminalSessionID: TerminalSessionChipResolver.cleanSessionID(config.tmuxSession)
        )
        super.init()
        lastPersistedSessionID = runtimeStore.currentTerminalSessionID
        lastSessionPersistence = runtimeStore.observe { [weak self] in
            guard let self, let sessionID = self.runtimeStore.currentTerminalSessionID,
                  sessionID != self.lastPersistedSessionID else {
                return
            }
            self.lastPersistedSessionID = sessionID
            LastSessionPreference.save(sessionID)
        }
        errorPresenter = ErrorPresentationController { [weak self] in
            self?.shellHandles?.window
        }
        toastPresenter = ToastPresentationController(window: { [weak self] in self?.shellHandles?.window })
        caffeineController.onActiveChanged = { [weak self] active in
            self?.shellWindowController.updateCaffeine(active)
        }
        terminalSessionController = TerminalSessionController(
            config: config,
            runtimeStore: runtimeStore,
            terminalShell: { [weak self] in self?.shellHandles?.terminalShell },
            updateWindowTitle: { [weak self] title in self?.shellWindowController.updateTitle(title) },
            focusTerminal: { [weak self] in self?.focusAttachedTerminal() },
            render: { [weak self] in self?.renderSnapshot() },
            showMutationFailure: { [weak self] label, description in
                self?.errorPresenter.showMutationFailure(label: label, errorDescription: description)
            },
            showMutationError: { [weak self] label, error in
                self?.errorPresenter.showMutationFailure(label: label, error: error)
            },
            showTerminalEngineFailure: { [weak self] message in
                self?.errorPresenter.showTerminalEngineFailure(message: message)
            },
            onFocusRequested: { [weak self] in
                self?.focusCoordinator.focus(.terminal)
            }
        )
        focusCoordinator = ShellFocusCoordinator(
            navigation: navigation,
            window: { [weak self] in self?.shellHandles?.window },
            splitView: { [weak self] in self?.shellHandles?.splitView },
            terminalShell: { [weak self] in self?.shellHandles?.terminalShell },
            topDockShell: { [weak self] in self?.shellHandles?.topDockShell },
            bottomDockShell: { [weak self] in self?.shellHandles?.bottomDockShell },
            dockColumn: { [weak self] in self?.shellHandles?.dockColumn },
            dockPanels: { [weak self] in self?.dockPanels ?? DockPanels() },
            actionBar: { [weak self] in self?.shellHandles?.actionBar },
            trackerHosting: { [weak self] in self?.shellHandles?.trackerHosting },
            dockView: { [weak self] in self?.shellHandles?.dockView },
            watcherPane: { [weak self] in self?.shellHandles?.watcherPane },
            terminalHost: { [weak self] in self?.terminalSessionController.terminalHost },
            modalHost: { [weak self] in self?.shellHandles?.modalHost },
            dashboardHosting: { [weak self] in self?.shellHandles?.dashboardHosting },
            dashboardTerminalFocus: { [weak self] in self?.dashboardTerminal.focusIfItHasTheKeys(in: $0) ?? false },
            updateDockTabs: { [weak self] in self?.updateDockTabs() }
        )
        runtimeConnectionController = RuntimeConnectionController(
            connection: daemonConnection,
            runtimeStore: runtimeStore,
            render: { [weak self] in self?.renderSnapshot() }
        )
        snapshotRenderer = ShellSnapshotRenderer(
            runtimeStore: runtimeStore,
            navigation: navigation,
            dockCoordinator: dockCoordinator,
            dockPanels: { [weak self] in self?.dockPanels ?? DockPanels() },
            dockView: { [weak self] in self?.shellHandles?.dockView },
            terminalShell: { [weak self] in self?.shellHandles?.terminalShell },
            splitView: { [weak self] in self?.shellHandles?.splitView },
            focusCoordinator: { [weak self] in self?.focusCoordinator },
            appIsActive: { [weak self] in
                NSApp.isActive ||
                    self?.shellHandles?.window.isKeyWindow == true ||
                    self?.shellHandles?.window.isMainWindow == true
            }
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = unsetenv("TMUX")
        _ = unsetenv("TMUX_PANE")
        NSApp.setActivationPolicy(.regular)
        PointerHighlight.install()
        signalHandler.install { [weak self] in
            self?.quitsWithoutAsking = true
            NSApp.terminate(nil)
        }
        menuController.installMainMenu(
            target: self,
            actions: MenuActions(
                openNewSession: #selector(openNewSession),
                openNewQuest: #selector(openNewQuest),
                openSettings: #selector(openSettings),
                openGhosttyConfig: #selector(openGhosttyConfig),
                openNewTerminal: #selector(openNewTerminal),
                openNewMasterSession: #selector(openNewMasterSession),
                editFocusedSession: #selector(editFocusedSession),
                editFocusedRepo: #selector(editFocusedRepo),
                deleteFocusedSession: #selector(deleteFocusedSession),
                selectSession: #selector(selectTrackerSession(_:)),
                returnToMaster: #selector(returnToMaster),
                toggleZenMode: #selector(toggleZenMode),
                toggleDashboard: #selector(toggleDashboard),
                toggleTracker: #selector(toggleTracker),
                focusTerminal: #selector(focusTerminal),
                toggleDock: #selector(toggleDock),
                toggleRightColumn: #selector(toggleRightColumn),
                toggleDashboardTerminal: #selector(toggleDashboardTerminal),
                toggleQuestLog: #selector(toggleQuestLog),
                toggleWorkerChatDock: #selector(toggleWorkerChatDock),
                previousWorkerTab: #selector(previousWorkerTab),
                nextWorkerTab: #selector(nextWorkerTab),
                toggleWatcherDock: #selector(toggleWatcherDock),
                focusDockTop: #selector(focusDockTopPanel),
                focusDockBottom: #selector(focusDockBottomPanel),
                widenDock: #selector(widenDock),
                narrowDock: #selector(narrowDock),
                toggleCaffeine: #selector(toggleCaffeine),
                copySessionID: #selector(copySessionID),
                focusRegionLeft: #selector(focusRegionLeft),
                focusRegionRight: #selector(focusRegionRight)
            )
        )
        menuController.installCommandKeyMonitor(CommandKeyActions(
            focusRegionLeft: CommandKeyAction(
                handles: { [weak self] in self?.takesShellChord(.left) == true },
                run: { [weak self] in self?.focusRegionLeft() }
            ),
            focusRegionRight: CommandKeyAction(
                handles: { [weak self] in self?.takesShellChord(.right) == true },
                run: { [weak self] in self?.focusRegionRight() }
            ),
            focusDockTop: dockPanelKeyAction(.top),
            focusDockBottom: dockPanelKeyAction(.bottom),
            toggleZenMode: .anywhere { [weak self] in self?.toggleZenMode() },
            toggleDashboard: .anywhere { [weak self] in self?.toggleDashboard() },
            toggleWatcherDock: .anywhere { [weak self] in self?.toggleWatcherDock() },
            returnToMaster: .anywhere { [weak self] in self?.returnToMaster() },
            previousWorkerTab: workerTabAction(.previous),
            nextWorkerTab: workerTabAction(.next),
            toggleDashboardTerminal: CommandKeyAction(
                handles: { [weak self] in self?.chordAction(.toggleDashboardTerminal) == .run },
                run: { [weak self] in self?.toggleDashboardTerminal() }
            )
        ))
        let serveMutationClient = UnixSocketMutationClient(connection: daemonConnection)
        terminalSessionController.setRouteClient(serveMutationClient)
        mutationClient = serveMutationClient
        directorySuggestionClient = serveMutationClient
        modelSuggestionClient = serveMutationClient
        reasoningEffortSuggestionClient = serveMutationClient
        workerFeedClient = serveMutationClient
        sessionCoordinator = makeSessionCoordinator(mutationClient: serveMutationClient)
        createWindow()
        showFirstPage()
        startEnvironmentDependentServicesWhenReady()
        renderSnapshot()
        shellHandles?.window.makeKeyAndOrderFront(nil)
        // The terminal is the region to come back to; the page has the keys while it shows.
        focusCoordinator.focusTerminal()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Puts the Battle Report on screen before the window is, so it is what the window opens with. Its cursor goes to the last viewed session,
    /// which launch restore attaches underneath (`chooseStartupRoute`), unless the user moves it first.
    private func showFirstPage() {
        // The connection starts once the login shell is read; until then the page is loading too, not empty.
        runtimeStore.apply(RuntimeUpdate(connection: .connecting))
        focusCoordinator.applyNavigationState()
        if let sessionID = TerminalSessionChipResolver.cleanSessionID(config.tmuxSession ?? LastSessionPreference.read()) {
            dashboardStore.selectWhenListed(sessionID)
        }
    }

    /// The terminal attached: it takes the keys, or the page that covers it does. A message being typed on the page keeps them.
    private func focusAttachedTerminal() {
        guard !(navigation.isDashboardMode && dashboardStore.navigator.area == .compose) else {
            return
        }
        focusCoordinator.focusTerminal()
    }

    /// Quit with unsaved instructions asks first (`QuitPromptSheetView`): the window is brought forward, and the quit waits on the
    /// answer. With no window to ask in (none, or one that is closed), or after a signal, it goes ahead.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let window = shellHandles?.window
        let gate = QuitGate.decide(
            hasDrafts: settingsPresenter.hasUnsavedInstructions(projects: instructionsProjects()),
            fromSignal: quitsWithoutAsking,
            windowCanShow: window.map { $0.isVisible || $0.isMiniaturized || NSApp.isHidden } ?? false
        )
        guard gate == .ask, let window else {
            return .terminateNow
        }
        guard settingsPresenter.quitPrompt == nil else {
            return .terminateCancel
        }
        askAboutUnsavedInstructions(in: window) { quit in NSApp.reply(toApplicationShouldTerminate: quit) }
        return .terminateLater
    }

    /// Closing the shell window quits the app, so it asks the same question first. Cancel keeps the window; Discard, or a Save all
    /// that succeeds, closes it, and the quit that follows has nothing left to ask.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let drafts = settingsPresenter.hasUnsavedInstructions(projects: instructionsProjects())
        guard QuitGate.decide(hasDrafts: drafts, fromSignal: quitsWithoutAsking, windowCanShow: true) == .ask else {
            return true
        }
        if settingsPresenter.quitPrompt == nil {
            askAboutUnsavedInstructions(in: sender) { [weak self, weak sender] close in
                guard close, let sender else {
                    return
                }
                self?.quitsWithoutAsking = true
                sender.close()
            }
        }
        return false
    }

    private func instructionsProjects() -> [InstructionsProjectRef] {
        runtimeStore.snapshot.tracker.projects.map { InstructionsProjectRef(id: $0.id, name: $0.name) }
    }

    /// Brings the window forward and raises the quit sheet; `decided` is told whether to go ahead. A Save all that leaves a slot
    /// unsaved says no and opens Settings on it.
    private func askAboutUnsavedInstructions(in window: NSWindow, decided: @escaping (Bool) -> Void) {
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        settingsPresenter.askBeforeQuit(
            projects: instructionsProjects(),
            reply: decided,
            reopen: { [weak self] slot in self?.presentSettings(landingOn: slot.slot) }
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        runtimeConnectionController.stop()
        caffeineController.stop()
        terminalSessionController.stop()
        dashboardTerminal.stop()
        cleanupTmuxStartupDirectories()
        menuController.stop()
        signalHandler.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func createWindow() {
        let handles = shellWindowController.createWindow { [unowned self] window in
            self.makeTrackerEffectExecutor(window: window)
        }
        shellHandles = handles
        handles.window.delegate = self
        terminalPageObservation = shellPages.terminal.onShow { [weak self] in
            self?.catchUpTerminalPage()
        }

        handles.splitView.onDockFractionCommitted = { [weak self] fraction in
            guard let self else {
                return
            }
            self.dockCoordinator.state.dockPreferredFraction = fraction
            DockWidthPreference.store(fraction: fraction)
        }
        handles.dockView.onControlDirection = { [weak self] direction in
            self?.focusCoordinator.handleNativeControlDirection(direction) ?? false
        }
        handles.dockView.onFocusRequested = { [weak self] in self?.focusCoordinator.focusDockPanel(.bottom) }
        handles.watcherPane.onFocusRequested = { [weak self] in self?.focusCoordinator.focusDockPanel(.top) }
        handles.watcherPane.onControlDirection = { [weak self] direction in
            self?.focusCoordinator.handleNativeControlDirection(direction) ?? false
        }
        handles.actionBar.onNewSession = { [weak self] in self?.openNewSession() }
        handles.actionBar.onShowTracker = { [weak self] in self?.toggleTracker() }
        handles.actionBar.onHideTracker = { [weak self] in self?.hideTracker() }
        handles.actionBar.onToggleDashboard = { [weak self] in self?.toggleDashboard() }
        handles.actionBar.dashboard = dashboardStore
        handles.splitView.onDashboardWillShow = { [weak self] in self?.syncDashboard() }
        handles.dashboardHosting.onPress = { [weak self] press in self?.handleDashboardPress(press) }
        handles.dashboardHosting.onViewerPress = { [weak self] press in
            // A click into the viewer's web view puts the keys with the column, whatever area the page had them in.
            self?.dashboardStore.navigator.focus(.detail)
            self?.handleDashboardPress(press)
        }
        handles.actionBar.onOpenArtifacts = { [weak self] in self?.openArtifactsFromHeader() }
        handles.actionBar.onToggleSidebar = { [weak self] in self?.toggleDashboardSidebar() }
        handles.actionBar.onToggleRightColumn = { [weak self] in self?.toggleRightColumn() }
        handles.actionBar.onToggleDashboardTerminal = { [weak self] in self?.toggleDashboardTerminal() }
        handles.actionBar.onOpenQuests = { [weak self] in self?.toggleQuestLog() }
        handles.actionBar.onOpenNewQuest = { [weak self] in self?.openNewQuest() }
        questLogFilter.onChange = { [weak self] in self?.syncQuestLog() }
        questLogFilter.onMoveSelection = { [weak self] command in _ = self?.questLogStore.handle(command) }
        questLogFilter.onLeave = { [weak window = handles.window] in window?.makeFirstResponder(nil) }
        handles.modalHost.onEmpty = { [weak self] in self?.focusCoordinator.focusCurrentRegion() }
        handles.modalHost.onDrawingChange = { [weak self] in self?.focusCoordinator.updateRegionKeys() }
        handles.actionBar.onOpenWorkerChat = { [weak self] in self?.showDockContent(.workerChat) }
        handles.actionBar.onOpenWatcher = { [weak self] in self?.toggleWatcherDock() }
        handles.watcherPane.onPullRequestEffect = { [weak self] effect in self?.runPullRequestEffect(effect) }
        handles.actionBar.onToggleCaffeine = { [weak self] in self?.caffeineController.toggle() }
        handles.actionBar.onOpenSettings = { [weak self] in self?.openSettings() }
        handles.topDockShell.onHideDock = { [weak self] in self?.hideWatcher() }
        handles.topDockShell.onDismissLogFilter = { [weak self] in self?.workerChatStore.closeMenu() }
        handles.bottomDockShell.onHideDock = { [weak self] in self?.hideBottomDock() }
        handles.bottomDockShell.onToggleLogFilter = { [weak self] in
            self?.focusCoordinator.focusDockPanel(.bottom)
            self?.workerChatStore.toggleMenu()
        }
        handles.bottomDockShell.onToggleFullTranscript = { [weak self] in
            self?.focusCoordinator.focusDockPanel(.bottom)
            // A top-bar click that isn't the filter's own button closes the dropdown, as the rule for the dock says.
            self?.workerChatStore.closeMenu()
            self?.workerChatStore.toggleFullTranscript()
        }
        handles.bottomDockShell.onDismissLogFilter = { [weak self] in self?.workerChatStore.closeMenu() }
        handles.bottomDockShell.onArtifactBack = { [weak self] in self?.showArtifactListFromDock() }
        handles.bottomDockShell.onCopyArtifactPath = { [weak self] in
            guard let self else {
                return
            }
            if self.shellHandles?.dockView.copySelectedArtifactPaths() != true {
                NSSound.beep()
            }
        }
        handles.bottomDockShell.onRefreshArtifact = { [weak self] in self?.shellHandles?.dockView.refreshCurrentArtifact() }
        handles.dockView.onShowArtifactListIntent = { [weak self] in self?.showArtifactListFromDock() }
        handles.dockView.onOpenArtifactIntent = { [weak self] artifactID in self?.openArtifactFromDock(artifactID) }
        handles.dockView.onAttachSession = { [weak self] sessionID in self?.attachWorkerFromLog(sessionID) }
        handles.dockView.onSessionAction = { [weak self] action, sessionID in
            self?.runSessionAction(action, sessionID: sessionID) ?? false
        }
        handles.terminalShell.onReturnToMaster = { [weak self] in self?.returnToMaster() }
        handles.dockView.onOpenArtifactExternal = { [weak self] artifact in self?.openArtifactExternally(artifact) }
        handles.dockView.onSetArtifactScope = { [weak self] scope in self?.setArtifactScope(scope) }
        handles.dockView.onSelectedArtifactChange = { [weak self] artifactID in
            guard let self else {
                return
            }
            self.dockCoordinator.state.selectedArtifactID = artifactID
        }
        handles.dockView.onDeleteArtifacts = { [weak self] artifacts in self?.deleteArtifacts(artifacts) }
        handles.dockView.onArtifactFilterChange = { [weak self] query, tokens in
            guard let self else {
                return
            }
            self.dockCoordinator.state.artifactFilterQuery = query
            self.dockCoordinator.state.artifactFilterTokens = tokens
        }
        handles.dockView.onCopyArtifact = { [weak self] message in
            self?.toastPresenter.show(message)
        }

        terminalSessionController.installPlaceholder(handles.terminalHost)
    }

    private func startEnvironmentDependentServicesWhenReady() {
        whenLoginShellEnvironmentReady {
            DispatchQueue.main.async { [weak self] in
                self?.startEnvironmentDependentServices()
            }
        }
    }

    private func startEnvironmentDependentServices() {
        guard !didStartEnvironmentDependentServices else {
            return
        }
        didStartEnvironmentDependentServices = true

        runtimeConnectionController.start { [weak self] daemonReady in
            guard let self else { return }
            let finishStartup = { [weak self] (sessionID: String?) in
                guard let self else { return }
                self.terminalSessionController.setAutoDetectedSession(sessionID)
                self.isResolvingStartupSession = false
                self.terminalSessionController.installTerminalHost()
                self.terminalSessionController.start()
                self.terminalSessionController.drainPendingTerminalAttachments()
                self.renderSnapshot()
                // The Battle Report has had the keys since the window opened.
                if !self.navigation.isDashboardMode, self.navigation.focusedRegion == .terminal {
                    self.focusCoordinator.focusCurrentRegion()
                }
            }
            guard daemonReady, !self.config.disableTmux, let routeClient = self.workerFeedClient else {
                finishStartup(nil)
                return
            }
            let explicit = self.config.tmuxSession
            let preferred = explicit ?? LastSessionPreference.read()
            routeClient.fetchTmuxRoutes(sessionIDs: explicit.map { [$0] } ?? [], live: true) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch result {
                    case .success(let routes):
                        self.terminalSessionController.rememberRoutes(routes)
                        self.chooseStartupRoute(preferred: preferred, routes: routes) { [weak self] selected in
                            guard let self else { return }
                            if let selected { self.terminalSessionController.rememberRoutes([selected]) }
                            if explicit != nil && selected?.sessionID != explicit {
                                self.errorPresenter.showMutationFailure(label: "terminal start", errorDescription: "Selected session is unavailable")
                                finishStartup(nil)
                            } else {
                                finishStartup(selected?.sessionID)
                            }
                        }
                    case .failure(let error):
                        if case TmuxRouteError.unsupportedDaemon = error {
                            self.errorPresenter.showMutationFailure(label: "terminal start", error: error)
                        }
                        finishStartup(nil)
                    }
                }
            }
        }
    }

    /// Picks the session launch restore attaches. The last-viewed one wins while it is live; otherwise the newest live
    /// master does, which needs the tracker's roles, so the pick waits for the first tracker while the connection is
    /// still waiting for it (the connection reads unavailable after `ConnectionState.waitingWindow`, and the pick then
    /// falls back to the newest live session). Restoring only attaches: it never switches a worker to its TUI.
    private func chooseStartupRoute(preferred: String?, routes: [TmuxRoute], completion: @escaping (TmuxRoute?) -> Void) {
        let choose = { [weak self] in
            guard let self else { return }
            let sessions = Array(self.runtimeStore.snapshot.tracker.repos.lazy.flatMap(\.sessions))
            completion(TmuxRoute.startupChoice(preferred: preferred, routes: routes, sessions: sessions))
        }
        guard TmuxRoute.startupChoiceNeedsSessions(preferred: preferred, routes: routes),
              runtimeStore.snapshot.connection == .connecting else {
            choose()
            return
        }
        startupTrackerObservation = runtimeStore.observe { [weak self] in
            guard let self, self.runtimeStore.snapshot.connection != .connecting else { return }
            self.startupTrackerObservation?.cancel()
            self.startupTrackerObservation = nil
            choose()
        }
    }

    private func makeTrackerEffectExecutor(window: NSWindow) -> TrackerEffectExecutor {
        TrackerEffectExecutor(dependencies: TrackerEffectExecutor.Dependencies(
            sendMutation: { [weak self] request, label, switchToSessionID, switchBeforeMutation, switchBeforeMutationIntent, clearTerminalOnSuccess in
                self?.sendMutation(
                    request,
                    label: label,
                    switchToSessionID: switchToSessionID,
                    switchBeforeMutation: switchBeforeMutation,
                    switchBeforeMutationIntent: switchBeforeMutationIntent,
                    clearTerminalOnSuccess: clearTerminalOnSuccess
                )
            },
            switchSession: { [weak self] sessionID in
                self?.sessionCoordinator?.activateTerminalSession(sessionID, intent: .switchSession) { _ in }
            },
            switchToTUI: { [weak self] sessionID in
                self?.sessionCoordinator?.switchToTUI(sessionID) { _ in }
            },
            focusTerminal: { [weak self] in
                self?.sessionCoordinator?.focusCurrentSession()
            },
            focusTracker: { [weak self] in
                self?.focusCoordinator.focus(.tracker)
            },
            focusDirection: { [weak self] direction in
                self?.focusCoordinator.handleNativeControlDirection(direction) ?? false
            },
            copySessionID: { [weak self] sessionID in
                self?.copySessionIDToPasteboard(sessionID)
            },
            showStatus: { [weak self] status in
                self?.showTrackerStatus(status)
            },
            confirmDelete: { [weak self] sessionID, completion in
                self?.destructiveConfirmationPresenter.present(
                    .deleteSession(sessionID: sessionID),
                    onDecision: completion
                )
            }
        ))
    }

    private func showTrackerStatus(_ status: String) {
        let lowercased = status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowercased.contains("mutation") || lowercased.contains("no color target") {
            errorPresenter.showTransientError(status)
        }
        renderSnapshot()
    }

    private func renderSnapshot() {
        snapshotRenderer.render()
        syncWorkerChat()
        // The worker log's attachment settles in the sync above, after the render updated the tabs.
        updateDockTabs()
        syncPullRequests()
        if questLogStore.isOpen {
            syncQuestLog()
        }
        syncDashboard()
    }

    /// Reads for the Dashboard while it shows.
    private func syncDashboard() {
        let isVisible = navigation.isDashboardMode
        dashboardStore.setConnection(runtimeStore.snapshot.connection)
        dashboardController.sync(
            tracker: runtimeStore.snapshot.tracker,
            isVisible: isVisible,
            attachedSessionID: runtimeStore.currentTerminalSessionID
        )
    }

    /// A plain key on the page: the navigator moves the cursor and says what is left for the app to do.
    private func handleDashboardPress(_ press: Keymap.KeyPress) {
        switch dashboardStore.handle(press) {
        case .none, .toggleFilter, .focusCompose:
            break
        case .toggleProjectFilter, .toggleStatusFilter:
            // `DashboardStore.handle` filters the list itself (project or status); nothing is left for the app.
            break
        case .toggleCardForm:
            // `DashboardStore.handle` switches the card itself.
            break
        case .sessionAction(let action, let sessionID):
            // The tracker's own action on the cursor's session; the sheets and the delete confirmation open over the page.
            runSessionAction(action, sessionID: sessionID)
        case .cancel:
            // `DashboardStore.handle` takes Esc (menus, filters); it never leaves the page.
            break
        case .jump(let sessionID):
            attachSession(sessionID)
        case .editQuest(let questID):
            editQuest(id: questID)
        case .artifactAction(let action, let artifactID):
            runArtifactAction(action, artifactID: artifactID)
        case .openPullRequest(let url):
            NSWorkspace.shared.open(url)
        case .openPullRequestDiff(let key, let url):
            openDashboardPullRequestDiff(key: key, url: url)
        case .copyPullRequest(let text):
            // The Watcher's own copy and its confirmation ("Copied <text>").
            runPullRequestEffect(.copy(text))
        }
    }

    /// The page the header and the chords are on.
    private var currentPage: HeaderPageSwitch.Page { navigation.isDashboardMode ? .battleReport : .terminal }

    /// What `chord` does on the page that shows (`PageChordPolicy`).
    private func chordAction(_ chord: PageChord) -> PageChordAction {
        PageChordPolicy.action(for: chord, on: currentPage)
    }

    /// The header's Artifacts button: the right column's panel on the Battle Report, the dock's list in the terminal view.
    private func openArtifactsFromHeader() {
        if chordAction(.toggleArtifacts) == .artifactsColumn {
            toggleArtifactsColumn()
        } else {
            showArtifactListFromDock()
        }
    }

    /// ⇧⌘A and the Artifacts button on the page: the column switches between the detail pane and the Artifacts panel, opening on it when closed.
    private func toggleArtifactsColumn() {
        guard InWindowModalStack.shared.isEmpty else {
            return
        }
        dashboardStore.navigator.toggleArtifacts()
        focusCoordinator.focusCurrentRegion()
    }

    /// ⇧⌘I and the header's column button: the right column opens or closes. Only the page has one.
    @objc private func toggleRightColumn() {
        guard chordAction(.toggleRightColumn) == .rightColumn, InWindowModalStack.shared.isEmpty else {
            return
        }
        dashboardStore.navigator.toggleColumn()
        focusCoordinator.focusCurrentRegion()
    }

    /// ⇧⌘S and the header's Terminal button: the Battle Report's own terminal opens, with the keys, or closes. Only the page has one.
    @objc private func toggleDashboardTerminal() {
        guard chordAction(.toggleDashboardTerminal) == .run, InWindowModalStack.shared.isEmpty else {
            return
        }
        dashboardTerminal.toggle()
    }

    /// A click on a row of the pane's Artifacts section: its viewer opens in the column's Artifacts panel, which takes the keys.
    private func openArtifactInColumn(_ artifactID: String) {
        guard InWindowModalStack.shared.isEmpty else {
            return
        }
        dashboardStore.navigator.openArtifact(artifactID)
        focusCoordinator.focusCurrentRegion()
    }

    /// A click on a `+N`: the Artifacts panel opens on the list of that session's artifacts, which takes the keys.
    private func showArtifactsInColumn(of sessionID: String) {
        guard InWindowModalStack.shared.isEmpty else {
            return
        }
        dashboardStore.navigator.showArtifacts(of: sessionID)
        focusCoordinator.focusCurrentRegion()
    }

    /// A pull request's context menu on the page: the Watcher's own effects, but for the diff, which opens in the page's terminal.
    private func runDashboardPullRequestMenu(_ action: PullRequestMenuAction, key: String, url: URL?) {
        switch action.effect(key: key, url: url) {
        case .openDiff(let key, let url)?: openDashboardPullRequestDiff(key: key, url: url)
        case let effect?: runPullRequestEffect(effect)
        case nil: break
        }
    }

    /// `d` on a pull request of the page, or its menu's Open Diff: the diff opens in the page's own terminal, not the attached session's (the
    /// Watcher's `openPullRequestDiff`).
    private func openDashboardPullRequestDiff(key: String, url: URL) {
        guard InWindowModalStack.shared.isEmpty else {
            return
        }
        dashboardTerminal.openDiff(key: key, url: url, directory: dashboardStore.pullRequestDirectory(forKey: key))
    }

    /// `o`, `y`, `Y` and `r` in the Artifacts panel, and its title bar's copy and refresh.
    private func runArtifactAction(_ action: DashboardArtifactAction, artifactID: String) {
        guard let artifact = dashboardStore.artifact(id: artifactID) else {
            return
        }
        switch action {
        case .openExternal:
            openArtifactExternally(artifact)
        case .copyID:
            copyToPasteboard(artifact.id, toast: "Copied artifact ID")
        case .copyPath:
            copyToPasteboard(artifact.path, toast: "Copied artifact path")
        case .refresh:
            dashboardStore.navigator.reloadViewer()
        }
    }

    private func copyToPasteboard(_ value: String, toast: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(value, forType: .string) else {
            NSSound.beep()
            return
        }
        toastPresenter.show(toast)
    }

    /// ⇧⌘H and ⇧⌘L on the page jump the keys to the list and to the pane, as in the terminal view they move them between regions;
    /// ⇧⌘K and ⇧⌘J move the cursor to the previous and next master's row.
    private func moveDashboardArea(_ direction: NavigationDirection) {
        guard navigation.isDashboardMode, InWindowModalStack.shared.isEmpty else {
            return
        }
        switch direction {
        case .left, .right: dashboardStore.navigator.moveArea(direction)
        case .up, .down: dashboardStore.navigator.moveMaster(direction)
        }
        focusCoordinator.focusCurrentRegion()
    }

    /// Shows the Dashboard, or leaves it for the layout it hid.
    @objc private func toggleDashboard() {
        guard navigation.toggleDashboard(topModal: InWindowModalStack.shared.top?.kind) else {
            return
        }
        focusCoordinator.focusCurrentRegion()
        syncDashboard()
    }

    /// Leaves the Dashboard if it shows, putting the panes as they were; reports whether it did.
    @discardableResult
    private func leaveDashboard() -> Bool {
        guard navigation.hideDashboard() else {
            return false
        }
        focusCoordinator.applyNavigationState()
        syncDashboard()
        return true
    }

    private func syncQuestLog() {
        let tracker = runtimeStore.snapshot.tracker
        questLogFilter.update(tracker: tracker)
        questLogStore.sync(
            quests: tracker.quests,
            repos: tracker.repos,
            projects: tracker.projects,
            filter: questLogFilter.search
        )
    }

    /// The terminal page starts to show: the Worker Log and the Watcher read what moved while the Battle Report covered them, from the
    /// cursors they kept. The tracker catches up on the same signal (`TrackerRootView.runtimeChanged`).
    private func catchUpTerminalPage() {
        syncWorkerChat()
        syncPullRequests()
    }

    private func syncWorkerChat() {
        let sessionID = runtimeStore.followedSessionID
        let reads = shellPages.dockReads(panelOpen: isChatDockOpen)
        workerChatController.sync(
            selectedSessionID: sessionID,
            sessions: reads ? runtimeStore.snapshot.tracker.repos.flatMap(\.sessions) : [],
            isVisible: reads
        )
    }

    /// Whether the bottom panel holds the Worker Log.
    private var isChatDockOpen: Bool {
        dockPanels.bottom && dockCoordinator.state.dockContent == .workerChat
    }

    /// Startup keeps the default panels in the first layout while the attached session is resolved.
    private var dockPanels: DockPanels {
        dockCoordinator.state.panels(
            hasSession: runtimeStore.currentTerminalSessionID != nil,
            isResolvingStartupSession: isResolvingStartupSession
        )
    }

    private func syncPullRequests() {
        pullRequestController.sync(
            selectedSessionID: runtimeStore.followedSessionID,
            sessions: runtimeStore.snapshot.tracker.repos.flatMap(\.sessions),
            isVisible: shellPages.dockReads(panelOpen: dockPanels.top)
        )
    }

    private func runPullRequestEffect(_ effect: PullRequestEffect) {
        switch effect {
        case .open(let url):
            NSWorkspace.shared.open(url)
        case .openDiff(let key, let url):
            openPullRequestDiff(key: key, url: url)
        case .copy(let text):
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setString(text, forType: .string) else {
                NSSound.beep()
                return
            }
            toastPresenter.show("Copied \(text)")
        case .refresh(let request):
            pullRequestController.refresh(request)
        }
    }

    private func openPullRequestDiff(key: String, url: URL) {
        guard !isOpeningPullRequestDiff else { return }
        guard let route = terminalSessionController.attachedRoute, route.label != "default",
              route.sessionID == runtimeStore.currentTerminalSessionID else {
            errorPresenter.showTransientError("Attach to the session's terminal to open a PR diff.")
            return
        }
        guard let tmuxPath = resolveExecutable("tmux") else {
            errorPresenter.showTransientError("tmux is required to open the PR reviewer.")
            return
        }
        let command = PullRequestReviewerPreference.command()
        let environment = appChildProcessEnvironment()
        isOpeningPullRequestDiff = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result {
                try TerminalTmuxClientProcess.openReviewWindow(
                    tmuxPath: tmuxPath, route: route, key: key, url: url,
                    command: command, environment: environment
                )
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isOpeningPullRequestDiff = false
                guard self.terminalSessionController.attachedRoute == route else { return }
                switch result {
                case .success:
                    if self.navigation.hasKeys(.top), NSApp.isActive, self.shellHandles?.window.isKeyWindow == true {
                        self.focusCoordinator.focusTerminal()
                    }
                case .failure(let error as TerminalTmuxCommandError):
                    let detail = error.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.errorPresenter.showMutationFailure(
                        label: "Open PR diff", errorDescription: detail.isEmpty ? "tmux exited \(error.status)" : detail
                    )
                case .failure(let error):
                    self.errorPresenter.showMutationFailure(label: "Open PR diff", error: error)
                }
            }
        }
    }

    private func updateDockTabs() {
        let dockView = shellHandles?.dockView
        shellHandles?.bottomDockShell.updateTabs(
            mode: dockView?.currentMode ?? .artifacts,
            artifactRoute: dockView?.currentArtifactRoute ?? .list,
            artifactTitle: dockView?.currentArtifactTitle,
            logAttached: workerChatStore.isAttached
        )
    }

    /// Activates by exact id, workers included though the tracker lists them only as circles. Uses the same
    /// switch, continue, and focus rules as a tracker row.
    private func attachSession(_ sessionID: String, onAttached: (() -> Void)? = nil) {
        guard shellHandles != nil, let sessionCoordinator else {
            return
        }
        // A switch of session cuts a running page switch short; then it leaves the page for the terminal, from the Dashboard's rows or a chord.
        focusCoordinator.cutTransitionShort()
        leaveDashboard()
        let rows = TrackerRenderer.flatSessions(in: TrackerRenderer.tracker(runtimeStore.snapshot))
        guard let session = TrackerActivationTarget.session(openedID: sessionID, selectedID: nil, sessions: rows) else {
            return
        }
        let action = TrackerActivationDecision.action(for: session, currentTerminalSessionID: runtimeStore.currentTerminalSessionID)
        if action == .focusCurrentSession {
            sessionCoordinator.focusCurrentSession()
            onAttached?()
            return
        }
        if action == .switchToTUI {
            sessionCoordinator.switchToTUI(sessionID) { attached in
                if attached {
                    onAttached?()
                }
            }
            return
        }
        let intent: TrackerActivationIntent = action == .continueSession ? .continueSession : .switchSession
        sessionCoordinator.activateTerminalSession(sessionID, intent: intent) { attached in
            if attached {
                onAttached?()
            }
        }
        if intent == .continueSession {
            focusTerminal()
        }
    }

    private func attachWorkerFromLog(_ workerID: String) {
        guard let masterID = runtimeStore.currentTerminalSessionID else {
            return
        }
        attachSession(workerID) { [weak self] in
            self?.runtimeStore.rememberWorkerLogJump(from: masterID, to: workerID)
        }
    }

    @objc private func focusTerminal() {
        // The menu's Focus Terminal is the user asking for the terminal: it leaves the Dashboard.
        leaveDashboard()
        focusCoordinator.focusTerminal()
    }

    @objc private func returnToMaster() {
        guard navigation.appCommandRoute(.app) == .allowed,
              let sessionID = runtimeStore.returnToMasterSessionID else {
            return
        }
        let restoreWorkerLog = runtimeStore.workerLogReturnMasterID == sessionID
        attachSession(sessionID) { [weak self] in
            guard let self, restoreWorkerLog, self.dockPanels.bottom,
                  self.dockCoordinator.state.dockContent == .workerChat else {
                return
            }
            self.focusCoordinator.focusDockPanel(.bottom)
        }
    }

    // Also reached from MenuController's key monitor, which runs before menu validation.
    @objc private func focusRegionLeft() {
        guard InWindowModalStack.shared.isEmpty else {
            return
        }
        if navigation.isDashboardMode {
            moveDashboardArea(.left)
            return
        }
        focusCoordinator.focusRegionLeft()
    }

    @objc private func focusRegionRight() {
        guard InWindowModalStack.shared.isEmpty else {
            return
        }
        if navigation.isDashboardMode {
            moveDashboardArea(.right)
            return
        }
        focusCoordinator.focusRegionRight()
    }

    @objc private func toggleDock() {
        // On the Battle Report the chord is the right column's Artifacts panel, not the dock's.
        if chordAction(.toggleArtifacts) == .artifactsColumn {
            toggleArtifactsColumn()
            return
        }
        if DockCommandRouting.shouldHideArtifactDock(isDockVisible: dockCoordinator.state.bottomVisible, content: dockCoordinator.state.dockContent) {
            hideBottomDock()
            return
        }
        showArtifactListFromDock()
    }

    @objc private func widenDock() {
        shellHandles?.splitView.nudgeDockWidth(by: DockWidthPreference.resizeStep)
    }

    @objc private func narrowDock() {
        shellHandles?.splitView.nudgeDockWidth(by: -DockWidthPreference.resizeStep)
    }

    /// Shows `content` in the bottom panel and moves the keys to it.
    private func showDockContent(_ content: DockContent) {
        guard DockContentRouting.canShow(content, sessionID: runtimeStore.currentTerminalSessionID) else {
            if content == .workerChat {
                NSSound.beep()
            }
            renderSnapshot()
            return
        }
        dockCoordinator.state.show(content)
        let outcome = navigation.focusDockPanel(.bottom)
        renderSnapshot()
        focusCoordinator.applyNavigationOutcome(outcome)
    }

    private func showArtifactListFromDock() {
        showDockContent(.artifactList)
    }

    private func openArtifactFromDock(_ artifactID: String) {
        guard runtimeStore.currentTerminalSessionID != nil else {
            renderSnapshot()
            return
        }
        dockCoordinator.state.showArtifact(artifactID)
        let outcome = navigation.focusDockPanel(.bottom)
        renderSnapshot()
        focusCoordinator.applyNavigationOutcome(outcome)
    }

    private func openArtifactExternally(_ artifact: ArtifactReference) {
        let attachedRoute = terminalSessionController.attachedRoute
        let tmuxPath = resolveExecutable("tmux")
        let environment = appChildProcessEnvironment()
        if ArtifactExternalRoute.classify(path: artifact.path) == .editor {
            ArtifactExternalOpener.dispatchEditorWindow { [weak self] in
                do {
                    try ArtifactExternalOpener.open(
                        artifact: artifact,
                        attachedRoute: attachedRoute,
                        tmuxPath: tmuxPath,
                        environment: environment
                    )
                } catch {
                    DispatchQueue.main.async { self?.errorPresenter.showTransientError(error.localizedDescription) }
                }
            }
            return
        }
        do {
            try ArtifactExternalOpener.open(
                artifact: artifact,
                attachedRoute: attachedRoute,
                tmuxPath: tmuxPath,
                environment: environment
            )
        } catch {
            errorPresenter.showTransientError(error.localizedDescription)
        }
    }

    private func setArtifactScope(_ scope: ArtifactScope) {
        dockCoordinator.state.setArtifactScope(scope)
        renderSnapshot()
    }

    /// Global modal commands (shortcuts, menus, the action bar) never stack an unrelated modal: see
    /// `ModalCommandRouting`. Modals a modal opens itself skip this.
    private func modalCommandRoute(_ command: GlobalModalCommand) -> ModalCommandRoute {
        InWindowModalStack.shared.route(command)
    }

    private func globalModalCommand(for action: Selector) -> GlobalModalCommand? {
        switch action {
        case #selector(toggleQuestLog): return .toggleQuestLog
        case #selector(openNewQuest): return .newQuest
        case #selector(openNewSession), #selector(openNewMasterSession): return .newSession
        case #selector(openSettings): return .settings
        case #selector(editFocusedSession): return .editSession
        case #selector(editFocusedRepo): return .editRepo
        case #selector(deleteFocusedSession): return .deleteSession
        default: return nil
        }
    }

    @objc private func toggleQuestLog() {
        guard modalCommandRoute(.toggleQuestLog) != .ignored else {
            return
        }
        if questLogStore.isOpen {
            closeQuestLog()
            return
        }
        syncQuestLog()
        presentQuestLog()
    }

    private func presentQuestLog() {
        questLogStore.open()
        InWindowModalStack.shared.presentQuestLog(QuestLogModal(
            store: questLogStore,
            filter: questLogFilter,
            pageScroll: questLogPageScroll,
            onCommand: { [weak self] in self?.handleQuestLogCommand($0) },
            onEffect: { [weak self] in self?.runQuestLogEffect($0) }
        ))
    }

    /// The modal host hands focus back as the log closes.
    private func closeQuestLog() {
        questLogStore.close()
        InWindowModalStack.shared.dismiss(id: QuestLogModal.stackID)
    }

    /// Edit, Abandon's confirmation and Send forth's New Session open as modals over the Quest Log, which
    /// stays open underneath; a started session closes it.
    private func handleQuestLogCommand(_ command: ListCommand) {
        if let effect = questLogStore.handle(command) {
            runQuestLogEffect(effect)
        }
    }

    private func runQuestLogEffect(_ effect: QuestLogEffect) {
        switch effect {
        case .close:
            closeQuestLog()
        case .start(let quests):
            startFromQuests(quests) { [weak self] in self?.closeQuestLog() }
        case .edit(let quest):
            editQuest(quest)
        case .delete(let quests):
            deleteQuests(quests)
        case .copy(let quests):
            copyQuests(quests)
        case .focusFilter:
            questLogFilter.focus()
        case .scrollPage(let pages):
            questLogPageScroll.scroll(byPages: pages)
        case .openAttachment(let attachment):
            openQuestAttachment(attachment)
        case .removeAttachment(let quest, let attachment):
            removeQuestAttachment(quest, attachment: attachment)
        }
    }

    private func openQuestAttachment(_ attachment: QuestAttachment) {
        if !NSWorkspace.shared.open(URL(fileURLWithPath: attachment.path)) {
            errorPresenter.showTransientError("Could not open attachment: \(attachment.name)")
        }
    }

    private func removeQuestAttachment(_ quest: QuestItem, attachment: QuestAttachment) {
        destructiveConfirmationPresenter.present(.removeQuestAttachment(attachment)) { [weak self] confirmed in
            guard confirmed, let self else { return }
            do {
                let request = try ServeMutationRequests.questDetachAttachment(questID: quest.id, attachmentID: attachment.id)
                self.sendMutation(request, label: "remove quest attachment") {
                    self.toastPresenter.show("Removed attachment")
                }
            } catch {
                self.errorPresenter.showTransientError(error.localizedDescription)
            }
        }
    }

    private func copyQuests(_ quests: [QuestItem]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(QuestLogCopyText.text(for: quests), forType: .string) else {
            NSSound.beep()
            return
        }
        toastPresenter.show(Self.questToastMessage(verb: "Copied", count: quests.count))
    }

    @objc private func toggleWorkerChatDock() {
        // The Worker Log is covered by the Battle Report: the chord does nothing there (`PageChordPolicy`).
        guard chordAction(.toggleWorkerLog) == .run else {
            return
        }
        if dockCoordinator.state.bottomVisible && dockCoordinator.state.dockContent == .workerChat {
            hideBottomDock()
            return
        }
        showDockContent(.workerChat)
    }

    @objc private func previousWorkerTab() {
        stepWorkerTab(.previous)
    }

    @objc private func nextWorkerTab() {
        stepWorkerTab(.next)
    }

    /// Shows or hides the top panel without touching the bottom one. Showing it takes the keys.
    @objc private func toggleWatcherDock() {
        // Also reached from MenuController's key monitor, which runs before menu validation.
        guard navigation.appCommandRoute(.shellChrome) == .allowed, chordAction(.toggleWatcher) == .run else {
            return
        }
        if dockCoordinator.state.topVisible {
            hideWatcher()
            return
        }
        guard runtimeStore.currentTerminalSessionID != nil else {
            NSSound.beep()
            return
        }
        dockCoordinator.state.topVisible = true
        let outcome = navigation.focusDockPanel(.top)
        renderSnapshot()
        focusCoordinator.applyNavigationOutcome(outcome)
    }

    @objc private func focusDockTopPanel() {
        focusDockPanel(.top)
    }

    @objc private func focusDockBottomPanel() {
        focusDockPanel(.bottom)
    }

    private func dockPanelKeyRoute(_ panel: DockPanel) -> DockPanelKeyRoute {
        navigation.dockPanelKeyRoute(panel, panels: dockPanels)
    }

    private func commandChordRoute(_ direction: NavigationDirection) -> CommandChordRoute {
        navigation.commandChordRoute(direction, panels: dockPanels)
    }

    /// Whether ⇧⌘K or ⇧⌘J is the dock's or the Dashboard's rather than the terminal's.
    private func takesPanelChord(_ direction: NavigationDirection) -> Bool {
        switch commandChordRoute(direction) {
        case .dock, .dashboard: return true
        case .modal, .shell, .passThrough: return false
        }
    }

    /// Whether ⇧⌘H or ⇧⌘L is the shell's (a region focus) or the Dashboard's (an area focus) rather than the terminal's.
    private func takesShellChord(_ direction: NavigationDirection) -> Bool {
        let route = commandChordRoute(direction)
        return route == .shell || route == .dashboard
    }

    /// The key monitor's entry for a panel's chord: Core decides whether the press is the dock's; if not, it goes on.
    private func dockPanelKeyAction(_ panel: DockPanel) -> CommandKeyAction {
        let direction: NavigationDirection = panel == .top ? .up : .down
        return CommandKeyAction(
            handles: { [weak self] in
                guard let self else {
                    return false
                }
                switch self.commandChordRoute(direction) {
                case .dock, .dashboard: return true
                case .modal, .shell, .passThrough: return false
                }
            },
            run: { [weak self] in self?.focusDockPanel(panel) }
        )
    }

    /// The key monitor's entry for a window-wide tab chord: it takes the press only when it steps the Worker Log's tab.
    private func workerTabAction(_ chord: WorkerLogTabChord) -> CommandKeyAction {
        CommandKeyAction(
            handles: { [weak self] in self?.workerTabStep(chord) != nil },
            run: { [weak self] in self?.stepWorkerTab(chord) }
        )
    }

    private func stepWorkerTab(_ chord: WorkerLogTabChord) {
        guard let step = workerTabStep(chord) else {
            return
        }
        workerChatController.moveTab(by: step)
    }

    /// The step a window-wide tab chord takes now, or nil. Zen Mode hides the dock, so the Worker Log is not on screen then.
    private func workerTabStep(_ chord: WorkerLogTabChord) -> Int? {
        let page: PageChord = chord == .previous ? .previousWorkerTab : .nextWorkerTab
        guard chordAction(page) == .run else {
            return nil
        }
        return workerChatController.windowTabStep(for: chord, logShown: isChatDockOpen && !navigation.isZenMode)
    }

    /// Moves the keys to `panel`, when the press is the dock's (`NavigationStore.dockPanelKeyRoute`).
    private func focusDockPanel(_ panel: DockPanel) {
        // On the Dashboard the same chords step the cursor over the masters' rows.
        if navigation.isDashboardMode {
            moveDashboardArea(panel == .top ? .up : .down)
            return
        }
        guard dockPanelKeyRoute(panel) == .focus else {
            return
        }
        focusCoordinator.focusDockPanel(panel)
    }

    @objc private func toggleZenMode() {
        guard navigation.toggleZenMode(topModal: InWindowModalStack.shared.top?.kind) else {
            return
        }
        focusCoordinator.focusCurrentRegion()
    }

    /// ⌘\: the tracker in the terminal view, the sidebar on the Battle Report (`PageChordPolicy`).
    @objc private func toggleTracker() {
        switch chordAction(.toggleTracker) {
        case .run:
            focusCoordinator.applyNavigationOutcome(navigation.toggleTracker())
        case .sidebar:
            toggleDashboardSidebar()
        case .ignore, .artifactsColumn, .rightColumn:
            break
        }
    }

    /// ⌘\ on the page and the header's Sidebar button: the Battle Report's sidebar hides or shows.
    private func toggleDashboardSidebar() {
        guard InWindowModalStack.shared.isEmpty else {
            return
        }
        dashboardStore.toggleSidebar()
        focusCoordinator.focusCurrentRegion()
    }

    /// Where the page's shell starts: as ⌘S (`SessionCoordinator.startShellSession`), with the page's shown session in place of the tracker's selection.
    private func dashboardTerminalDirectory() -> String {
        NewTerminalLogic.plan(
            selectedWorktreePath: dashboardStore.navigator.shownID.flatMap { dashboardStore.session(for: $0)?.worktreePath },
            configWorkingDirectory: config.workingDirectory,
            homeDirectory: NSHomeDirectory()
        ).cwd
    }

    @objc private func selectTrackerSession(_ sender: NSMenuItem) {
        let rows = TrackerSessionShortcuts.selectableSessions(
            TrackerRenderer.flatSessions(in: TrackerRenderer.tracker(runtimeStore.snapshot))
        )
        guard let sessionID = TrackerSessionShortcuts.sessionID(atPosition: sender.tag, in: rows) else {
            return
        }
        attachSession(sessionID)
    }

    @objc private func deleteFocusedSession() {
        runSessionAction(.delete, sessionID: TerminalSessionChipResolver.cleanSessionID(runtimeStore.currentTerminalSessionID))
    }

    @objc private func editFocusedSession() {
        runSessionAction(.edit, sessionID: TerminalSessionChipResolver.cleanSessionID(runtimeStore.currentTerminalSessionID))
    }

    /// The tracker's session actions on `sessionID`, which the Session menu takes from the attached session and the Worker Log's keys
    /// and pill menu from a worker's tab. Beeps when the action cannot run.
    @discardableResult
    private func runSessionAction(_ action: WorkerLogSessionAction, sessionID: String?) -> Bool {
        let succeeded = performSessionAction(action, sessionID: sessionID)
        if !succeeded {
            NSSound.beep()
        }
        return succeeded
    }

    private func performSessionAction(_ action: WorkerLogSessionAction, sessionID: String?) -> Bool {
        guard let sessionID, !sessionID.isEmpty else {
            return false
        }
        switch action {
        case .copyID:
            copySessionIDToPasteboard(sessionID)
            return true
        case .edit:
            return modalCommandRoute(.editSession) != .ignored
                && shellHandles?.trackerKeyboardBridge.editSession(sessionID: sessionID) == true
        case .editRepo:
            return modalCommandRoute(.editRepo) != .ignored
                && shellHandles?.trackerKeyboardBridge.editRepo(sessionID: sessionID) == true
        case .delete:
            guard modalCommandRoute(.deleteSession) != .ignored, let window = shellHandles?.window else {
                return false
            }
            let rows = TrackerRenderer.flatSessions(in: TrackerRenderer.tracker(runtimeStore.snapshot))
            var commandState = TrackerCommandState()
            guard let effects = commandState.effects(
                for: .delete(sessionID: sessionID),
                rows: rows,
                currentTerminalSessionID: runtimeStore.currentTerminalSessionID
            ) else {
                return false
            }
            makeTrackerEffectExecutor(window: window).execute(effects)
            return true
        }
    }

    @objc private func editFocusedRepo() {
        guard modalCommandRoute(.editRepo) != .ignored else {
            return
        }
        guard let sessionID = TerminalSessionChipResolver.cleanSessionID(runtimeStore.currentTerminalSessionID),
              shellHandles?.trackerKeyboardBridge.editRepo(sessionID: sessionID) == true else {
            NSSound.beep()
            return
        }
    }

    @objc private func toggleCaffeine() {
        caffeineController.toggle()
    }

    @objc private func copySessionID() {
        guard let sessionID = runtimeStore.currentTerminalSessionID, !sessionID.isEmpty else {
            NSSound.beep()
            return
        }
        copySessionIDToPasteboard(sessionID)
    }

    private func copySessionIDToPasteboard(_ sessionID: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(sessionID, forType: .string) else {
            NSSound.beep()
            return
        }
        toastPresenter.show("Copied session ID")
    }

    private func hideTracker() {
        let outcome: NavigationOutcome
        if navigation.trackerVisible {
            outcome = navigation.toggleTracker()
        } else {
            outcome = navigation.focus(.terminal)
        }
        focusCoordinator.applyNavigationOutcome(outcome)
    }

    /// Hides the bottom panel only; Watcher stays, and fills the dock. If the bottom panel had the keys they go
    /// to the top panel, or to the terminal when it was the dock's last one (`NavigationStore.settleDock`).
    private func hideBottomDock() {
        dockCoordinator.state.bottomVisible = false
        renderSnapshot()
    }

    private func hideWatcher() {
        dockCoordinator.state.topVisible = false
        renderSnapshot()
    }

    private func sendMutation(
        _ request: ServeMutationRequest,
        label: String,
        switchToSessionID: String? = nil,
        switchBeforeMutation: Bool = false,
        switchBeforeMutationIntent: TrackerActivationIntent = .switchSession,
        clearTerminalOnSuccess: Bool = false,
        onSuccess: (() -> Void)? = nil
    ) {
        sessionCoordinator?.sendMutation(
            request,
            label: label,
            switchToSessionID: switchToSessionID,
            switchBeforeMutation: switchBeforeMutation,
            switchBeforeMutationIntent: switchBeforeMutationIntent,
            clearTerminalOnSuccess: clearTerminalOnSuccess,
            onSuccess: onSuccess
        )
    }

    private func makeSessionCoordinator(mutationClient: ServeMutationSending?) -> SessionCoordinator {
        SessionCoordinator(
            store: runtimeStore,
            mutationClient: mutationClient,
            dependencies: SessionCoordinator.Dependencies(
                switchTerminal: { [weak self] sessionID, completion in
                    self?.terminalSessionController.switchTerminal(to: sessionID, completion: completion)
                },
                showMutationFailure: { [weak self] label, errorDescription in
                    self?.errorPresenter.showMutationFailure(label: label, errorDescription: errorDescription)
                },
                clearTerminalEnded: { [weak self] in
                    self?.shellHandles?.terminalShell.clearEnded()
                },
                showTerminalEnded: { [weak self] in
                    self?.shellHandles?.terminalShell.showEnded()
                },
                render: { [weak self] in
                    self?.renderSnapshot()
                },
                didContinueSession: { [weak self] sessionID in
                    self?.terminalSessionController.markSessionReappeared(sessionID)
                },
                showTerminalVeil: { [weak self] in
                    self?.shellHandles?.terminalShell.showSwitchVeil()
                },
                hideTerminalVeil: { [weak self] in
                    self?.shellHandles?.terminalShell.hideSwitchVeil()
                },
                focusTerminal: { [weak self] in
                    self?.focusCoordinator.focusTerminal()
                }
            )
        )
    }

    @objc private func openNewSession() {
        guard modalCommandRoute(.newSession) != .ignored else {
            return
        }
        presentNewSession()
    }

    @objc private func openSettings() {
        guard modalCommandRoute(.settings) != .ignored else {
            return
        }
        presentSettings()
    }

    private func presentSettings(landingOn landing: InstructionsSlot? = nil) {
        guard let mutationClient else {
            renderSnapshot()
            return
        }
        settingsPresenter.present(
            mutationClient: mutationClient,
            modelClient: modelSuggestionClient,
            effortClient: reasoningEffortSuggestionClient,
            runtime: runtimeStore,
            openTmuxConfig: { [weak self] path, completion in
                guard let self else {
                    completion(.failure(ArtifactExternalOpenError.missingSession))
                    return
                }
                let route = self.terminalSessionController.attachedRoute
                let tmuxPath = resolveExecutable("tmux")
                let environment = appChildProcessEnvironment()
                ArtifactExternalOpener.dispatchEditorWindow {
                    do {
                        try ArtifactExternalOpener.openEditor(path: path, attachedRoute: route, tmuxPath: tmuxPath, environment: environment)
                        completion(.success(()))
                    } catch {
                        completion(.failure(error))
                    }
                }
            },
            landingOn: landing
        )
    }

    @objc private func openGhosttyConfig() {
        var paths = GhosttyConfigFiles.loadedPaths()
        if paths.isEmpty, let defaultPath = ghosttyConfigOpenPath() {
            paths = [defaultPath]
        }
        guard !paths.isEmpty else {
            return
        }
        for path in paths {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        }
    }

    @objc private func openNewQuest() {
        guard modalCommandRoute(.newQuest) != .ignored else {
            return
        }
        guard let mutationClient else {
            renderSnapshot()
            return
        }
        let selectedSession = runtimeStore.snapshot.tracker.repos.flatMap(\.sessions)
            .first { $0.id == runtimeStore.currentTerminalSessionID }
        newQuestPresenter.present(
            projects: questProjectOptions(),
            initialProject: questProject(id: selectedSession?.repoIdentity ?? ""),
            sessionID: runtimeStore.currentTerminalSessionID,
            mutationClient: mutationClient,
            directoryClient: directorySuggestionClient,
            onSuccess: { [weak self] in
                self?.toastPresenter.show(Self.questToastMessage(verb: "Created", count: 1))
            }
        )
    }

    @objc private func openNewTerminal() {
        guard chordAction(.newTerminal) == .run else {
            return
        }
        sessionCoordinator?.startShellSession(
            configWorkingDirectory: config.workingDirectory,
            homeDirectory: NSHomeDirectory()
        )
    }

    @objc private func openNewMasterSession() {
        guard modalCommandRoute(.newSession) != .ignored else {
            return
        }
        presentNewSession()
    }

    private func presentNewSession(
        initialPath: String? = nil,
        initialTitle: String = "",
        initialPrompt: String = "",
        initialFocus: NewSessionField = .path,
        onCreated: (() -> Void)? = nil
    ) {
        guard let mutationClient else {
            renderSnapshot()
            return
        }
        newSessionPresenter.present(
            initialPath: initialPath ?? config.workingDirectory,
            initialTitle: initialTitle,
            initialPrompt: initialPrompt,
            initialFocus: initialFocus,
            mutationClient: mutationClient,
            directoryClient: directorySuggestionClient,
            modelClient: modelSuggestionClient,
            effortClient: reasoningEffortSuggestionClient,
            onSuccess: { [weak self] sessionID in
                guard let self else {
                    return
                }
                onCreated?()
                if let sessionID {
                    // On the Battle Report the page stays: its cursor, and so the pane, moves to the new row once the page lists it.
                    self.dashboardStore.selectWhenListed(sessionID)
                    self.sessionCoordinator?.activateTerminalSession(sessionID, intent: .switchSession) { _ in }
                } else {
                    self.renderSnapshot()
                }
            }
        )
    }

    private func deleteQuests(_ quests: [QuestItem]) {
        guard !quests.isEmpty else {
            return
        }
        destructiveConfirmationPresenter.present(.deleteQuests(count: quests.count)) { [weak self] confirmed in
            guard confirmed, let self else {
                return
            }
            self.sendQuestMutations(quests, labelVerb: "delete quest", toastVerb: "Deleted") { quest in
                try ServeMutationRequests.questDelete(questID: quest.id)
            }
        }
    }

    private func deleteArtifacts(_ artifacts: [ArtifactReference]) {
        guard !artifacts.isEmpty else {
            return
        }
        let confirmation = artifacts.count == 1
            ? DestructiveConfirmation.deleteArtifact(artifacts[0])
            : .deleteArtifacts(artifacts)
        destructiveConfirmationPresenter.present(confirmation) { [weak self] confirmed in
            guard confirmed, let self else {
                return
            }
            var requests: [(artifact: ArtifactReference, request: ServeMutationRequest)] = []
            for artifact in artifacts {
                do {
                    requests.append((artifact, try ServeMutationRequests.artifactDelete(id: artifact.id)))
                } catch {
                    self.errorPresenter.showTransientError(error.localizedDescription)
                    return
                }
            }
            var succeeded = 0
            for (artifact, request) in requests {
                self.sendMutation(request, label: "delete artifact \(artifact.path)") {
                    self.runtimeStore.removeArtifact(artifact)
                    succeeded += 1
                    if succeeded == requests.count {
                        self.toastPresenter.show(requests.count == 1 ? "Deleted artifact" : "Deleted \(requests.count) artifacts")
                    }
                }
            }
        }
    }

    private func sendQuestMutations(
        _ quests: [QuestItem],
        labelVerb: String,
        toastVerb: String,
        makeRequest: (QuestItem) throws -> ServeMutationRequest
    ) {
        let requests = quests.compactMap { quest -> (quest: QuestItem, request: ServeMutationRequest)? in
            guard let request = try? makeRequest(quest) else {
                return nil
            }
            return (quest, request)
        }
        let total = requests.count
        var succeeded = 0
        for (quest, request) in requests {
            sendMutation(request, label: "\(labelVerb) \(quest.id)") { [weak self] in
                self?.runtimeStore.removeQuest(id: quest.id)
                succeeded += 1
                if succeeded == total {
                    self?.toastPresenter.show(Self.questToastMessage(verb: toastVerb, count: succeeded))
                }
            }
        }
    }

    private static func questToastMessage(verb: String, count: Int) -> String {
        count == 1 ? "\(verb) quest" : "\(verb) \(count) quests"
    }

    private func startFromQuests(_ quests: [QuestItem], onCreated: @escaping () -> Void) {
        do {
            let request = try ServeMutationRequests.startFromQuests(quests, title: nil, agent: NewSessionFormModel.defaultAgents[0])
            presentNewSession(
                initialPath: request.data["cwd"],
                initialPrompt: request.data["prompt"] ?? "",
                initialFocus: .title,
                onCreated: onCreated
            )
        } catch {
            errorPresenter.showTransientError(error.localizedDescription)
        }
    }

    /// A quest of the Battle Report's sidebar: its edit form opens as the sheet over the page, which stays open underneath.
    private func editQuest(id: String) {
        if let quest = runtimeStore.snapshot.tracker.quests.first(where: { $0.id == id }) {
            editQuest(quest)
        }
    }

    private func editQuest(_ quest: QuestItem) {
        guard let mutationClient else {
            renderSnapshot()
            return
        }
        let ownProject = quest.projectPath.isEmpty
            ? nil
            : NewQuestProjectOption(projectID: quest.projectID, projectPath: quest.projectPath, projectName: quest.projectName)
        newQuestPresenter.present(
            projects: questProjectOptions(),
            initialProject: ownProject ?? questProject(id: quest.projectID),
            initialContent: quest.content,
            initialTypes: quest.types,
            initialSize: quest.size,
            initialAttachments: quest.attachments,
            questID: quest.id,
            sessionID: runtimeStore.currentTerminalSessionID,
            mutationClient: mutationClient,
            directoryClient: directorySuggestionClient,
            onSuccess: {}
        )
    }

    /// The tracker's project, repo, or quest project with this id: the quest form's opening project.
    private func questProject(id: String) -> NewQuestProjectOption? {
        guard !id.isEmpty, id != "ungrouped" else {
            return nil
        }
        return questProjectOptions().first { $0.projectID == id }
    }

    /// Every project the app knows, for the quest form's search: the tracker's projects and repos, then
    /// the projects existing quests belong to, one per path.
    private func questProjectOptions() -> [NewQuestProjectOption] {
        let tracker = runtimeStore.snapshot.tracker
        let projects = tracker.projects
            .filter { $0.id != "ungrouped" }
            .map { NewQuestProjectOption(projectID: $0.id, projectPath: $0.path, projectName: $0.name) }
        let repos = tracker.repos
            .filter { $0.id != "ungrouped" }
            .map { repo in
                NewQuestProjectOption(projectID: repo.id, projectPath: repo.path.isEmpty ? repo.sessions.first?.worktreePath ?? "" : repo.path, projectName: repo.name)
            }
        let quests = tracker.quests.map { NewQuestProjectOption(projectID: $0.projectID, projectPath: $0.projectPath, projectName: $0.projectName) }
        return NewQuestProjectOption.deduplicated(projects + repos + quests)
    }

}

extension AppDelegate: NSMenuItemValidation {
    /// While a modal is drawn, only Quit and standard text editing menu actions remain available.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let action = menuItem.action else {
            return true
        }
        let route = navigation.appCommandRoute(
            appCommandKind(for: action),
            topModal: InWindowModalStack.shared.top?.kind
        )
        if action == #selector(toggleZenMode) {
            menuItem.state = navigation.isZenMode ? .on : .off
        }
        guard route == .allowed || route == .child else {
            return false
        }
        if action == #selector(returnToMaster) {
            return runtimeStore.returnToMasterSessionID != nil
        }
        // The panel focus keys are the dock's alone, as in the key monitor: a disabled item's shortcut does nothing.
        if action == #selector(focusDockTopPanel) {
            return takesPanelChord(.up)
        }
        if action == #selector(focusDockBottomPanel) {
            return takesPanelChord(.down)
        }
        // The tab chords work only while the Worker Log shows its row, as in the key monitor.
        if action == #selector(previousWorkerTab) {
            return workerTabStep(.previous) != nil
        }
        if action == #selector(nextWorkerTab) {
            return workerTabStep(.next) != nil
        }
        // The chords of what the Battle Report covers do nothing there, and their items are disabled with them.
        if let chord = Self.pageChord(for: action), chordAction(chord) == .ignore {
            return false
        }
        if action == #selector(focusRegionLeft) {
            return takesShellChord(.left)
        }
        if action == #selector(focusRegionRight) {
            return takesShellChord(.right)
        }
        return true
    }

    /// The page-dependent chord a menu action is, if it is one.
    private static func pageChord(for action: Selector) -> PageChord? {
        switch action {
        case #selector(toggleTracker): return .toggleTracker
        case #selector(toggleDock): return .toggleArtifacts
        case #selector(toggleWorkerChatDock): return .toggleWorkerLog
        case #selector(toggleWatcherDock): return .toggleWatcher
        case #selector(widenDock): return .widenDock
        case #selector(narrowDock): return .narrowDock
        case #selector(toggleRightColumn): return .toggleRightColumn
        case #selector(toggleDashboardTerminal): return .toggleDashboardTerminal
        case #selector(openNewTerminal): return .newTerminal
        default: return nil
        }
    }

    private func appCommandKind(for action: Selector) -> AppCommandKind {
        // On the Battle Report ⌘\ is the sidebar's, which is not shell chrome.
        if action == #selector(toggleTracker), chordAction(.toggleTracker) == .sidebar {
            return .app
        }
        if action == #selector(NSApplication.terminate(_:)) {
            return .quit
        }
        if Self.textEditingActions.contains(action) {
            return .textEditing
        }
        if let command = globalModalCommand(for: action) {
            return .globalModal(command)
        }
        switch action {
        case #selector(toggleTracker), #selector(toggleDock), #selector(toggleWorkerChatDock),
             #selector(previousWorkerTab), #selector(nextWorkerTab),
             #selector(toggleWatcherDock), #selector(widenDock), #selector(narrowDock):
            return .shellChrome
        case #selector(toggleRightColumn), #selector(toggleDashboardTerminal):
            return .app
        default:
            return .app
        }
    }

    private static let textEditingActions: Set<Selector> = [
        #selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:)), #selector(NSText.selectAll(_:)),
        NSSelectorFromString("undo:"), NSSelectorFromString("redo:"),
    ]
}

enum DockCommandRouting {
    static func shouldHideArtifactDock(isDockVisible: Bool, content: DockContent) -> Bool {
        isDockVisible && (content == .artifactList || content == .artifactViewer)
    }
}

enum DockContentRouting {
    static func canShow(_ content: DockContent, sessionID: String?) -> Bool {
        let hasSession = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        switch content {
        case .artifactList, .artifactViewer, .workerChat:
            return hasSession
        }
    }
}

@main
private enum QuestmasterMain {
    @MainActor
    static func main() {
        // A removed flag, refused by name in every build: an ignored flag opens the real app on the real state root,
        // and agents and older checkouts still pass this one.
        if CommandLine.arguments.contains("--run-logic-tests") {
            fputs("Questmaster: the app self-tests were removed; use swift test --package-path app, or --run-benchmarks for the benchmarks\n", stderr)
            exit(64)
        }
        let headlessModes = ["--run-benchmarks", "--render-preview", "--render-ring-preview"]
        let headlessMode = CommandLine.arguments.first(where: headlessModes.contains)
        #if !DEBUG
        // The benchmarks and renders are DEBUG-only. A build without them stops here: carrying on would open the
        // real app, on the real state root, for a caller that asked for a headless run.
        if let headlessMode {
            fputs("Questmaster: \(headlessMode) needs a DEBUG build (swift build, or -c release -Xswiftc -DDEBUG)\n", stderr)
            exit(64)
        }
        #endif
        preloadLoginShellEnvironment()
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
        // The shared application first, on every path: the headless runners below host SwiftUI views.
        let app = NSApplication.shared
        #if DEBUG
        // A benchmark measures the same widths on every machine, whatever Ghostty config it reads: the system mono.
        if headlessMode == "--run-benchmarks" {
            GhosttyFontFamily.pinnedForBenchmarks = .init(family: nil)
        }
        // Benchmarks and renders draw in off-screen HeadlessWindows: no Dock icon, never the active app.
        if headlessMode != nil {
            app.setActivationPolicy(.prohibited)
        }
        #endif
        #if DEBUG
        BenchmarkRunner.runIfRequested()
        _ = RenderPreview.runIfRequested()
        _ = RingPreview.runIfRequested()
        // A headless run ends here, whatever its runner returned: going on would open the real app, as a regular app on the real
        // state root, in front of the user. A runner that returns has finished its work.
        if headlessMode != nil {
            exit(0)
        }
        #endif
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
