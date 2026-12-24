import AppKit
import QuestmasterCore

@MainActor
final class ShellWindowController {
    struct Handles {
        let window: NSWindow
        let splitView: MainSplitView
        let trackerShell: TrackerShellView
        let terminalShell: TerminalShellView
        let dockColumn: DockColumnView
        let topDockShell: DockShellView
        let bottomDockShell: DockShellView
        let actionBar: ActionBarShellView
        let trackerKeyboardBridge: TrackerKeyboardBridge
        let trackerHosting: NSView
        let dockView: SwiftUIDockPane
        let watcherPane: WatcherDockPane
        let terminalHost: TerminalPaneHosting
        let dockChromeModel: DockChromeModel
        let trackerEffectExecutor: TrackerEffectExecutor
        let modalHost: InWindowModalHost
        let dashboardHosting: DashboardHostingView
    }

    private let runtimeStore: RuntimeStore
    private let workerChatStore: WorkerChatStore
    private let pullRequestStore: PullRequestStore
    private let navigation: NavigationStore
    private let newSessionPresenter: NewSessionSheetPresenter
    private let newQuestPresenter: NewQuestSheetPresenter
    private let settingsPresenter: SettingsSheetPresenter
    private let destructiveConfirmationPresenter: DestructiveConfirmationPresenter
    private let dashboard: DashboardWiring
    /// Which page shows (`MainSplitView.pages`): the views on a page follow it, and the app holds the stores under a page that is hidden.
    let pages: ShellPages

    private var handles: Handles?

    init(
        runtimeStore: RuntimeStore,
        workerChatStore: WorkerChatStore,
        pullRequestStore: PullRequestStore,
        navigation: NavigationStore,
        newSessionPresenter: NewSessionSheetPresenter,
        newQuestPresenter: NewQuestSheetPresenter,
        settingsPresenter: SettingsSheetPresenter,
        destructiveConfirmationPresenter: DestructiveConfirmationPresenter,
        dashboard: DashboardWiring,
        pages: ShellPages
    ) {
        self.pages = pages
        self.runtimeStore = runtimeStore
        self.workerChatStore = workerChatStore
        self.pullRequestStore = pullRequestStore
        self.navigation = navigation
        self.newSessionPresenter = newSessionPresenter
        self.newQuestPresenter = newQuestPresenter
        self.settingsPresenter = settingsPresenter
        self.destructiveConfirmationPresenter = destructiveConfirmationPresenter
        self.dashboard = dashboard
    }

    @discardableResult
    func createWindow(makeTrackerEffectExecutor: (NSWindow) -> TrackerEffectExecutor) -> Handles {
        let frame = NSRect(x: 0, y: 0, width: 1520, height: 900)
        let window = ShellWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Questmaster"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.minSize = NSSize(width: 1050, height: 600)
        window.center()

        let splitView = MainSplitView(frame: frame)
        splitView.pages = pages
        splitView.wantsLayer = true
        splitView.layer?.backgroundColor = AppPalette.window.cgColor

        let trackerEffectExecutor = makeTrackerEffectExecutor(window)
        let keyboardBridge = TrackerKeyboardBridge()
        // The page switch moves the Battle Report's list and slides its sidebar and pane: it reads the list's scroll view and sets the slide.
        let listScroller = DashboardListScroller()
        let dashboardSlide = DashboardSlideState()
        let trackerRoot = TrackerRootView(
            store: runtimeStore,
            navigation: navigation,
            keyboardBridge: keyboardBridge,
            page: pages.terminal,
            newSessionPresenter: newSessionPresenter,
            destructiveConfirmationPresenter: destructiveConfirmationPresenter,
            onEffect: { [weak trackerEffectExecutor] effect in
                trackerEffectExecutor?.execute(effect) ?? false
            }
        )
        let trackerContent = TrackerKeyboardHostingView(rootView: trackerRoot, keyboardBridge: keyboardBridge)
        let watcherPane = WatcherDockPane(store: pullRequestStore)
        let dockView = SwiftUIDockPane(store: runtimeStore, workerChatStore: workerChatStore, newQuestPresenter: newQuestPresenter, settingsPresenter: settingsPresenter, page: pages.terminal)
        let terminalHost = DeferredTerminalHost(
            title: "Terminal starting",
            detail: "Preparing terminal environment.",
            placeholderView: TerminalSkeletonHostingView(rootView: TerminalAttachSkeleton())
        )

        let dockChromeModel = DockChromeModel(isFullTranscript: { [store = workerChatStore] in store.isFullTranscript })
        let trackerShell = TrackerShellView(body: trackerContent)
        let terminalShell = TerminalShellView(body: terminalHost.view)
        let bottomDockShell = DockShellView(body: dockView, model: dockChromeModel)
        let topDockShell = DockShellView(
            body: watcherPane,
            model: DockChromeModel(topBar: .watcher, isRefreshing: { [store = pullRequestStore] in store.isRefreshing })
        )
        let dockColumn = DockColumnView(top: topDockShell, bottom: bottomDockShell)
        let actionBar = ActionBarShellView()

        splitView.addArrangedSubview(trackerShell)
        splitView.addArrangedSubview(terminalShell)
        splitView.addArrangedSubview(dockColumn)
        splitView.sendTerminalToBack()
        splitView.trackerVisible = navigation.trackerVisible
        splitView.setDockVisible(navigation.dockVisible, animated: false)

        TrackerAvatarLibrary.load()
        DashboardFigureLibrary.warm()
        let dashboardHosting = DashboardHostingView(rootView: DashboardRootView(
            navigation: dashboard.navigation,
            store: dashboard.store,
            onJump: dashboard.onJump,
            onEditQuest: dashboard.onEditQuest,
            onSessionAction: dashboard.onSessionAction,
            onOpenPullRequest: dashboard.onOpenPullRequest,
            onOpenPullRequestDiff: dashboard.onOpenPullRequestDiff,
            onOpenArtifact: dashboard.onOpenArtifact,
            onShowArtifacts: dashboard.onShowArtifacts,
            onArtifactAction: dashboard.onArtifactAction,
            onFocusPage: dashboard.onFocusPage,
            page: pages.dashboard,
            slide: dashboardSlide,
            scroller: listScroller,
            terminalView: dashboard.terminalView,
            onCloseTerminal: dashboard.onCloseTerminal,
            onTerminalVisible: dashboard.onTerminalVisible
        ))
        // The split view sets the page's frame; its content mustn't push back on it.
        dashboardHosting.sizingOptions = []
        splitView.setDashboard(dashboardHosting)
        splitView.setHeader(actionBar)
        splitView.dashboardMotion = PageSwitchDashboard(slide: dashboardSlide, scroller: listScroller)

        let root = ShellRootContainerView(splitView: splitView)
        let modalHost = InWindowModalHost(stack: .shared)
        root.addOverlay(modalHost)
        window.modalHost = modalHost
        window.contentView = root

        splitView.onTerminalWillShow = { [weak terminalHost] in terminalHost?.terminalWillShow() }
        splitView.onTerminalDidHide = { [weak terminalHost] in terminalHost?.terminalDidHide() }
        splitView.cellMetricsProvider = { [weak terminalHost] in terminalHost?.cellMetrics ?? .unavailable }
        terminalHost.onCellMetricsChanged = { [weak self, weak splitView, weak terminalHost] in
            guard let terminalHost else { return }
            let cell = terminalHost.cellMetrics
            self?.applyResizeIncrements(cell: cell)
            splitView?.applyCanonicalLayout()
        }

        let handles = Handles(
            window: window,
            splitView: splitView,
            trackerShell: trackerShell,
            terminalShell: terminalShell,
            dockColumn: dockColumn,
            topDockShell: topDockShell,
            bottomDockShell: bottomDockShell,
            actionBar: actionBar,
            trackerKeyboardBridge: keyboardBridge,
            trackerHosting: trackerContent,
            dockView: dockView,
            watcherPane: watcherPane,
            terminalHost: terminalHost,
            dockChromeModel: dockChromeModel,
            trackerEffectExecutor: trackerEffectExecutor,
            modalHost: modalHost,
            dashboardHosting: dashboardHosting
        )
        self.handles = handles

        DispatchQueue.main.async { [weak self] in
            self?.handles?.splitView.applyCanonicalLayout()
        }
        return handles
    }

    func updateTitle(_ title: String) {
        handles?.window.title = title
    }

    func updateCaffeine(_ active: Bool) {
        handles?.actionBar.updateCaffeine(active)
    }

    /// Sets the window's row-height resize increment from a zero-leftover baseline, so ordinary
    /// interactive resizing itself keeps the gap under the terminal at a constant `G` instead of
    /// drifting up to a whole row's worth of slack. The one-time nudge only runs if the baseline
    /// isn't already snapped, so it doesn't fight whatever the user is actively doing with the
    /// window. Fullscreen/zoom/tiling ignore resize increments entirely — `MainSplitView`'s own
    /// `TerminalCellSnapping.applying` fallback (leftover parked below the terminal) still covers
    /// those, unaffected by this.
    private func applyResizeIncrements(cell: TerminalCellMetrics) {
        guard let window = handles?.window else {
            return
        }
        guard cell.cellHeight > 0 else {
            window.contentResizeIncrements = NSSize(width: 1, height: 1)
            return
        }
        guard let contentView = window.contentView else {
            return
        }
        let constantReservedHeight = ShellMetrics.splitLayoutMetrics.terminalReservedHeight
        let currentHeight = Double(contentView.bounds.height)
        let snappedHeight = TerminalCellSnapping.snappedContentHeight(
            contentHeight: currentHeight,
            constantReservedHeight: constantReservedHeight,
            cell: cell
        )
        if abs(snappedHeight - currentHeight) > 0.5 {
            window.setContentSize(NSSize(width: contentView.bounds.width, height: CGFloat(snappedHeight)))
        }
        window.contentResizeIncrements = NSSize(width: 1, height: cell.cellHeight)
    }
}

/// Restricts AppKit's two keyboard delivery paths to the modal while it covers the shell.
class ShellWindow: NSWindow {
    weak var modalHost: InWindowModalHost?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let modalHost, modalHost.isDrawing else {
            return super.performKeyEquivalent(with: event)
        }
        guard modalHost.keepKeyFocus() else {
            return true
        }
        // AppKit searches the view hierarchy for shortcuts, including views without focus.
        return modalHost.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if let modalHost, modalHost.isDrawing {
            switch event.type {
            case .keyDown, .keyUp, .flagsChanged:
                guard modalHost.keepKeyFocus() else { return }
            default:
                break
            }
        }
        super.sendEvent(event)
    }
}
