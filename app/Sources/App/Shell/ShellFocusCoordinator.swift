import AppKit
import QuestmasterCore

@MainActor
final class ShellFocusCoordinator {
    private let navigation: NavigationStore
    private let window: () -> NSWindow?
    private let splitView: () -> MainSplitView?
    private let terminalShell: () -> TerminalShellView?
    private let topDockShell: () -> DockShellView?
    private let bottomDockShell: () -> DockShellView?
    private let dockColumn: () -> DockColumnView?
    private let dockPanels: () -> DockPanels
    private let actionBar: () -> ActionBarShellView?
    private let trackerHosting: () -> NSView?
    private let dockView: () -> SwiftUIDockPane?
    private let watcherPane: () -> WatcherDockPane?
    private let terminalHost: () -> TerminalPaneHosting?
    private let modalHost: () -> InWindowModalHost?
    private let dashboardHosting: () -> DashboardHostingView?
    /// Focuses the Battle Report's terminal and returns true when the page's keys are its own.
    private let dashboardTerminalFocus: (NSWindow?) -> Bool
    private let updateDockTabs: () -> Void

    init(
        navigation: NavigationStore,
        window: @escaping () -> NSWindow?,
        splitView: @escaping () -> MainSplitView?,
        terminalShell: @escaping () -> TerminalShellView?,
        topDockShell: @escaping () -> DockShellView?,
        bottomDockShell: @escaping () -> DockShellView?,
        dockColumn: @escaping () -> DockColumnView?,
        dockPanels: @escaping () -> DockPanels,
        actionBar: @escaping () -> ActionBarShellView?,
        trackerHosting: @escaping () -> NSView?,
        dockView: @escaping () -> SwiftUIDockPane?,
        watcherPane: @escaping () -> WatcherDockPane?,
        terminalHost: @escaping () -> TerminalPaneHosting?,
        modalHost: @escaping () -> InWindowModalHost?,
        dashboardHosting: @escaping () -> DashboardHostingView? = { nil },
        dashboardTerminalFocus: @escaping (NSWindow?) -> Bool = { _ in false },
        updateDockTabs: @escaping () -> Void
    ) {
        self.navigation = navigation
        self.window = window
        self.splitView = splitView
        self.terminalShell = terminalShell
        self.topDockShell = topDockShell
        self.bottomDockShell = bottomDockShell
        self.dockColumn = dockColumn
        self.dockPanels = dockPanels
        self.actionBar = actionBar
        self.trackerHosting = trackerHosting
        self.dockView = dockView
        self.watcherPane = watcherPane
        self.terminalHost = terminalHost
        self.modalHost = modalHost
        self.dashboardHosting = dashboardHosting
        self.dashboardTerminalFocus = dashboardTerminalFocus
        self.updateDockTabs = updateDockTabs
    }

    func focus(_ region: FocusRegion) {
        navigation.focus(region)
        focusCurrentRegion()
    }

    /// The keys go to one panel of the dock; the caller has checked that it shows.
    func focusDockPanel(_ panel: DockPanel) {
        applyNavigationOutcome(navigation.focusDockPanel(panel))
    }

    func focusTerminal() {
        focus(.terminal)
    }

    func focusRegionLeft() {
        applyNavigationOutcome(navigation.directionalRegionFocus(.left))
    }

    func focusRegionRight() {
        applyNavigationOutcome(navigation.directionalRegionFocus(.right))
    }

    /// The Dashboard's view takes the keyboard back from a control of its own that is going or has done its part. A change nobody made just
    /// now may ask for it, so it brings neither the app nor the window forward.
    func reclaimDashboardKeys() {
        guard let page = dashboardHosting(), !page.isHiddenOrHasHiddenAncestor, InWindowModalStack.shared.entries.isEmpty else {
            return
        }
        page.focus(in: page.window)
    }

    func focusCurrentRegion() {
        let window = window()
        // Only key/activate when actually needed. Re-keying an already-key window
        // forces an AppKit titlebar relayout that can reset the standard buttons.
        if window?.isKeyWindow != true {
            window?.makeKeyAndOrderFront(nil)
        }
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        applyNavigationState()
        // Every focus request lands here; under a modal it only moves where focus goes once the modals are gone.
        if modalHost()?.deferFocus() == true {
            return
        }

        switch navigation.focusedRegion {
        case .tracker:
            window?.makeFirstResponder(trackerHosting())
        case .terminal:
            if navigation.isDashboardMode {
                if !dashboardTerminalFocus(window) {
                    dashboardHosting()?.focus(in: window)
                }
            } else {
                terminalHost()?.focus(in: window)
            }
        case .dock:
            switch navigation.focusedDockPanel {
            case .top: watcherPane()?.focus(in: window)
            case .bottom: dockView()?.focusCurrentRoute(in: window)
            }
        }
    }

    /// A running page switch lands in its final state at once (a switch of session cuts it short).
    func cutTransitionShort() {
        splitView()?.cutTransitionShort()
    }

    func applyNavigationState() {
        splitView()?.isZenMode = navigation.isZenMode
        splitView()?.show(navigation.isDashboardMode ? .dashboard : .terminal)
        terminalShell()?.isZenMode = navigation.isZenMode
        splitView()?.trackerVisible = navigation.trackerVisible
        splitView()?.setDockVisible(navigation.dockVisible)
        dockColumn()?.setPanels(dockPanels())
        updateRegionKeys()
        actionBar()?.update(
            navigation: navigation.state,
            dockPanels: dockPanels(),
            dockContentMode: dockView()?.currentMode ?? .artifacts,
            isDashboardOpen: navigation.isDashboardMode
        )
        updateDockTabs()
        splitView()?.layoutCanonicalFrames()
    }

    /// A region has the keys while it is the focused region and no modal is drawn (`NavigationStore.hasKeys`): a
    /// focus request deferred under a modal doesn't light a dock panel's frame or the tracker's cursor until the modal is
    /// gone. Within the dock only the focused panel has them. Runs on every navigation change and whenever a modal
    /// starts or stops being drawn.
    func updateRegionKeys() {
        navigation.setModalDrawn(modalHost()?.isDrawing == true)
        let topHasKeys = navigation.hasKeys(DockPanel.top)
        let bottomHasKeys = navigation.hasKeys(DockPanel.bottom)
        topDockShell()?.setFocused(topHasKeys)
        watcherPane()?.setFocused(topHasKeys)
        bottomDockShell()?.setFocused(bottomHasKeys)
        dockView()?.setFocused(bottomHasKeys)
    }

    @discardableResult
    func handleNativeControlDirection(_ direction: NavigationDirection) -> Bool {
        let outcome = navigation.nativeControl(direction)
        applyNavigationOutcome(outcome)
        switch outcome {
        case .focused, .unchanged:
            return true
        case .intraRegion, .unsupported:
            return false
        }
    }

    func applyNavigationOutcome(_ outcome: NavigationOutcome) {
        switch outcome {
        case .focused:
            focusCurrentRegion()
        case .intraRegion, .unsupported, .unchanged:
            applyNavigationState()
        }
    }
}
