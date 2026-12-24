import AppKit
import QuestmasterCore

/// What the page shows for the terminal (`DashboardTerminalSurface`). It lives as long as the app; the host's view comes and goes inside it.
final class DashboardTerminalContainerView: NSView {
    /// SwiftUI put the column on screen or took it off.
    var onWindowChanged: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChanged?()
    }
}

struct DashboardTerminalError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The Battle Report's own terminal: the app's second embedded terminal, attached to the page's tmux session (`dashboard.terminal`).
/// It never touches the terminal page's terminal, the runtime store or the window title.
@MainActor
final class DashboardTerminalController {
    let containerView = DashboardTerminalContainerView()

    private let store: DashboardStore
    private let pageView: () -> NSView?
    private let mutationClient: () -> ServeMutationSending?
    private let primaryHost: () -> TerminalPaneHosting?
    private let startDirectory: () -> String
    private let focusPage: () -> Void
    private let showError: (String, String) -> Void

    private var host: TerminalPaneHosting?
    private var lifecycle = DashboardTerminalLifecycle()
    private(set) var route: TmuxRoute?
    /// Callers waiting for the start that is running (`open(focus:then:)`).
    private var waiting: [(Result<TmuxRoute, Error>) -> Void] = []
    private var visible = false
    private var clickMonitor: Any?
    /// A pull request's diff is on its way into the session: one at a time, so two presses cannot make two windows for one pull request.
    private var isOpeningDiff = false

    init(
        store: DashboardStore,
        pageView: @escaping () -> NSView?,
        mutationClient: @escaping () -> ServeMutationSending?,
        primaryHost: @escaping () -> TerminalPaneHosting?,
        startDirectory: @escaping () -> String,
        focusPage: @escaping () -> Void,
        showError: @escaping (String, String) -> Void
    ) {
        self.store = store
        self.pageView = pageView
        self.mutationClient = mutationClient
        self.primaryHost = primaryHost
        self.startDirectory = startDirectory
        self.focusPage = focusPage
        self.showError = showError
        containerView.onWindowChanged = { [weak self] in self?.containerWindowChanged() }
        installPageClickMonitor()
    }

    // MARK: Open and close

    func toggle() {
        if store.navigator.terminalOpen {
            close()
        } else {
            open(focus: true)
        }
    }

    /// Opens the column and attaches the terminal if it is not attached. `then` gets the session's route once it is, or the failure.
    /// `focus` gives the terminal the keys now, attached or not: what is typed during a start is meant for it (`awaitsTerminal`).
    func open(focus: Bool, then: ((Result<TmuxRoute, Error>) -> Void)? = nil) {
        store.navigator.openTerminal()
        let step = lifecycle.requestOpen()
        // A column closed and opened again before SwiftUI removed it has no window change to report it by.
        reportReady()
        if focus {
            takeKeys()
        }
        switch step {
        case .ready:
            guard let route else {
                then?(.failure(DashboardTerminalError(message: "The terminal has no session.")))
                return
            }
            then?(.success(route))
        case .wait:
            if let then {
                waiting.append(then)
            }
        case .start(let generation):
            if let then {
                waiting.append(then)
            }
            start(generation: generation)
        }
    }

    /// `d` on a pull request, or its menu's Open Diff: the reviewer opens as a window of the page's terminal, which opens first if it is closed.
    /// The terminal has the keys from the press on, as for `open(focus: true)`: left where they are, they would fall to the sessions list when a narrow
    /// page's pane gives way, and a second `d` and Return there delete a session.
    func openDiff(key: String, url: URL, directory: String?) {
        guard !isOpeningDiff else {
            // The diff on its way shows in the terminal, which this press asks for too.
            open(focus: true)
            return
        }
        guard let tmuxPath = resolveExecutable("tmux") else {
            showError("Open PR diff", "tmux is required to open the PR reviewer.")
            return
        }
        let command = PullRequestReviewerPreference.command()
        let environment = appChildProcessEnvironment()
        isOpeningDiff = true
        open(focus: true) { [weak self] opened in
            guard let self else {
                return
            }
            guard case .success(let route) = opened else {
                // The open showed its own error, or the session ended and the column closed.
                self.isOpeningDiff = false
                return
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = Result {
                    try TerminalTmuxClientProcess.openReviewWindow(
                        tmuxPath: tmuxPath, route: route, key: key, url: url,
                        command: command, environment: environment, directory: directory
                    )
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else {
                        return
                    }
                    self.isOpeningDiff = false
                    switch result {
                    case .success:
                        // The keys went to the terminal at the press. If the user has moved them since, they stay there.
                        self.settleKeys()
                    case .failure(let error as TerminalTmuxCommandError):
                        let detail = error.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                        self.showError("Open PR diff", detail.isEmpty ? "tmux exited \(error.status)" : detail)
                    case .failure(let error):
                        self.showError("Open PR diff", error.localizedDescription)
                    }
                }
            }
        }
    }

    /// Hides the column. The host stays attached and the session keeps running.
    func close() {
        store.navigator.closeTerminal()
        focusPage()
    }

    /// A user gesture gives the terminal the keys (a click in it, ⇧⌘S opening it).
    func takeKeys() {
        store.navigator.focusTerminal()
        focusPage()
    }

    /// For `ShellFocusCoordinator`: focuses the terminal and returns true only when the navigator says it has the keys and it can take the keyboard.
    /// Else the page's view takes it, and swallows what is typed while the terminal is not ready.
    func focusIfItHasTheKeys(in window: NSWindow?) -> Bool {
        guard store.navigator.area == .terminal, store.navigator.terminalReady, let host, let window, containerView.window === window else {
            return false
        }
        host.focus(in: window)
        return true
    }

    /// The page reports whether the column shows on a showing page (occlusion).
    func setVisible(_ visible: Bool) {
        guard visible != self.visible else {
            return
        }
        self.visible = visible
        if visible {
            host?.terminalWillShow()
        } else {
            host?.terminalDidHide()
        }
    }

    /// App termination.
    func stop() {
        lifecycle.detached()
        tearDownHost()
        store.navigator.closeTerminal()
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
    }

    // MARK: Start

    private func start(generation: Int) {
        let cwd = startDirectory()
        guard let client = mutationClient() else {
            fail(generation: generation, message: "serve mutation client is not configured")
            return
        }
        let request: ServeMutationRequest
        do {
            request = try ServeMutationRequests.dashboardTerminal(cwd: cwd)
        } catch {
            fail(generation: generation, message: error.localizedDescription)
            return
        }
        client.send(request) { [weak self] result in
            DispatchQueue.main.async {
                self?.sessionReady(result, cwd: cwd, generation: generation)
            }
        }
    }

    private func sessionReady(_ result: Result<ServeMutationAck, Error>, cwd: String, generation: Int) {
        // A reply to a start that was superseded (the session ended, the app is stopping) is dropped before anything is built.
        guard lifecycle.phase == .starting, lifecycle.generation == generation else {
            return
        }
        do {
            let route = try result.get().decoded(TmuxRoute.self)
            let config = TerminalLaunchConfig(tmuxSession: route.sessionID, disableTmux: false, workingDirectory: cwd, route: route)
            let made = try makeSecondaryTerminalHost(sharingEngineOf: primaryHost(), config: config)
            // Each callback acts only for the host that is current: a late one from a host torn down must not touch its successor.
            made.onFocusRequested = { [weak self, weak made] in
                guard let self, let made, self.host === made else {
                    return
                }
                self.takeKeys()
            }
            made.onDetach = { [weak self, weak made] in
                guard let self, let made, self.host === made else {
                    return
                }
                self.sessionEnded()
            }
            host = made
            made.view.frame = containerView.bounds
            made.view.autoresizingMask = [.width, .height]
            containerView.addSubview(made.view)
            made.start()
            if visible {
                made.terminalWillShow()
            } else {
                made.terminalDidHide()
            }
            made.connect(to: config) { [weak self, weak made] result in
                guard let self, let made, self.host === made else {
                    return
                }
                switch result {
                case .success:
                    self.attached(route, generation: generation)
                case .failure(let error):
                    self.fail(generation: generation, message: error.localizedDescription)
                }
            }
        } catch {
            fail(generation: generation, message: error.localizedDescription)
        }
    }

    private func attached(_ route: TmuxRoute, generation: Int) {
        guard lifecycle.attached(generation: generation) else {
            return
        }
        self.route = route
        let waiters = takeWaiters()
        reportReady()
        settleKeys()
        waiters.forEach { $0(.success(route)) }
    }

    private func fail(generation: Int, message: String) {
        guard lifecycle.failed(generation: generation) else {
            return
        }
        tearDownHost()
        let waiters = takeWaiters()
        store.navigator.closeTerminal()
        settleKeys()
        showError("Open terminal", message)
        waiters.forEach { $0(.failure(DashboardTerminalError(message: message))) }
    }

    /// The tmux client detached: the session ended (`exit` in its last window, the server stopped). The column closes; the next open starts afresh.
    /// Left alone, the detached surface would live on as a plain login shell outside tmux.
    private func sessionEnded() {
        lifecycle.detached()
        tearDownHost()
        route = nil
        let waiters = takeWaiters()
        store.navigator.closeTerminal()
        settleKeys()
        waiters.forEach { $0(.failure(DashboardTerminalError(message: "The terminal's session ended."))) }
    }

    private func takeWaiters() -> [(Result<TmuxRoute, Error>) -> Void] {
        let waiters = waiting
        waiting = []
        return waiters
    }

    /// A stopped host is never reused: the next open makes a new one.
    private func tearDownHost() {
        guard let host else {
            return
        }
        self.host = nil
        host.onDetach = nil
        host.onFocusRequested = nil
        host.stop()
        host.view.removeFromSuperview()
    }

    // MARK: Keys

    /// The navigator swallows the page's keys while the terminal has them and cannot take the keyboard, so it is told when that may change.
    private func reportReady() {
        store.navigator.setTerminalReady(lifecycle.phase == .attached && containerView.window != nil)
    }

    /// After a change that no user gesture made just now (a reply, the session ending, the column coming back on screen): the keyboard goes
    /// where the navigator says. `focusPage` brings the app and the window forward, so it runs only when they already are; otherwise only the
    /// first responder moves, which activates nothing.
    private func settleKeys() {
        // A message being typed keeps the keyboard: focusing the page's view would take it out of the field.
        guard store.navigator.area != .compose,
              let page = pageView(), let window = page.window, !page.isHiddenOrHasHiddenAncestor else {
            return
        }
        if NSApp.isActive, window.isKeyWindow {
            focusPage()
        } else if InWindowModalStack.shared.entries.isEmpty, !focusIfItHasTheKeys(in: window) {
            window.makeFirstResponder(page)
        }
    }

    /// SwiftUI removes the container when the column closes and puts it back when it opens. A reopen asks for the keys before the container is
    /// back, so the request is honoured here, once it is.
    private func containerWindowChanged() {
        guard containerView.window != nil else {
            reportReady()
            return
        }
        // A turn later, when the surface can be made first responder: ready and the keyboard move together.
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }
            self.reportReady()
            if self.store.navigator.area == .terminal {
                self.settleKeys()
            }
        }
    }

    /// A click on the page outside the terminal takes the keys back. (A click inside it is the host's own monitor: `onFocusRequested`.)
    private func installPageClickMonitor() {
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            self?.pageClicked(event)
            return event
        }
    }

    private func pageClicked(_ event: NSEvent) {
        guard store.navigator.area == .terminal, InWindowModalStack.shared.entries.isEmpty,
              let page = pageView(), let window = page.window, event.window === window, !page.isHiddenOrHasHiddenAncestor,
              page.bounds.contains(page.convert(event.locationInWindow, from: nil)) else {
            return
        }
        let inTerminal = containerView.window === window
            && containerView.bounds.contains(containerView.convert(event.locationInWindow, from: nil))
        guard !inTerminal else {
            return
        }
        store.navigator.pageTookKeys()
        focusPage()
    }
}
