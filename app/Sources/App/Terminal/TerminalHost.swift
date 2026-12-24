import AppKit
import Darwin
import Foundation
import GhosttyKit
import QuestmasterCore

struct TerminalLaunchConfig {
    let tmuxSession: String?
    let disableTmux: Bool
    let workingDirectory: String
    let route: TmuxRoute?
    let sessionReappeared: Bool

    init(tmuxSession: String?, disableTmux: Bool, workingDirectory: String, route: TmuxRoute? = nil, sessionReappeared: Bool = false) {
        self.tmuxSession = tmuxSession
        self.disableTmux = disableTmux
        self.workingDirectory = workingDirectory
        self.route = route
        self.sessionReappeared = sessionReappeared
    }
}

@MainActor
protocol TerminalPaneHosting: AnyObject {
    var view: NSView { get }
    var onFocusRequested: (() -> Void)? { get set }
    var onDetach: (() -> Void)? { get set }
    /// The attached surface's current cell geometry — `.unavailable` before any surface has
    /// reported one (including this host's own placeholder states).
    var cellMetrics: TerminalCellMetrics { get }
    /// Fires whenever `cellMetrics` changes (surface attach, font size change) — the shell
    /// re-snaps the terminal pane's frame in response.
    var onCellMetricsChanged: (() -> Void)? { get set }
    func start()
    func stop()
    func focus(in window: NSWindow?)
    func connect(to config: TerminalLaunchConfig, completion: @escaping (Result<String?, Error>) -> Void)
    /// The terminal page is about to show (`true`): draw once so the first frame is current. The shell hides the pane under
    /// another page without removing it, so the surface stays attached.
    func terminalWillShow()
    /// The terminal page is fully hidden: the surface may stop drawing until `terminalWillShow`.
    func terminalDidHide()
}

extension TerminalPaneHosting {
    func terminalWillShow() {}
    func terminalDidHide() {}
}

@MainActor
func makeTerminalHost(
    config: TerminalLaunchConfig,
    onTitle: @escaping (String) -> Void
) throws -> TerminalPaneHosting {
    try GhosttyKitTerminalHost(config: config, onTitle: onTitle)
}

/// A second terminal on the engine of `primary` (the terminal page's host): one Ghostty app, two surfaces. Throws while `primary` has no engine.
@MainActor
func makeSecondaryTerminalHost(sharingEngineOf primary: TerminalPaneHosting?, config: TerminalLaunchConfig) throws -> TerminalPaneHosting {
    let installed = (primary as? DeferredTerminalHost)?.installedHost ?? primary
    guard let primaryHost = installed as? GhosttyKitTerminalHost else {
        throw TerminalHostConnectionError.unavailable("The terminal engine is not running yet.")
    }
    return try GhosttyKitTerminalHost(config: config, onTitle: { _ in }, engine: primaryHost.engine)
}

@MainActor
final class UnavailableTerminalHost: TerminalPaneHosting {
    let view: NSView
    var onFocusRequested: (() -> Void)? {
        didSet {
            terminalView.onFocusRequested = onFocusRequested
        }
    }
    var onDetach: (() -> Void)?
    let cellMetrics: TerminalCellMetrics = .unavailable
    var onCellMetricsChanged: (() -> Void)?

    private let terminalView: TerminalUnavailableView
    private let detail: String

    init(title: String, detail: String) {
        self.detail = detail
        terminalView = TerminalUnavailableView()
        terminalView.update(title: title, detail: detail)
        view = terminalView
    }

    func start() {}
    func stop() {}
    func focus(in window: NSWindow?) {
        window?.makeFirstResponder(nil)
    }
    func connect(to config: TerminalLaunchConfig, completion: @escaping (Result<String?, Error>) -> Void) {
        completion(.failure(TerminalHostConnectionError.unavailable(detail)))
    }
}

@MainActor
final class DeferredTerminalHost: TerminalPaneHosting {
    let view: NSView
    var isInstalled: Bool { host != nil }
    var installedHost: TerminalPaneHosting? { host }
    var onFocusRequested: (() -> Void)? {
        didSet {
            placeholder.onFocusRequested = onFocusRequested
            host?.onFocusRequested = onFocusRequested
        }
    }
    var onDetach: (() -> Void)? {
        didSet {
            host?.onDetach = onDetach
        }
    }
    var cellMetrics: TerminalCellMetrics { host?.cellMetrics ?? .unavailable }
    var onCellMetricsChanged: (() -> Void)? {
        didSet {
            host?.onCellMetricsChanged = onCellMetricsChanged
        }
    }

    private let containerView = TerminalHostContainerView()
    private let placeholder: UnavailableTerminalHost
    private var host: TerminalPaneHosting?
    private var shouldStartHost = false
    /// Whether another page covers the terminal, kept for a host installed meanwhile (the app opens on the Battle Report).
    private var pageHidden = false

    init(title: String, detail: String, placeholderView: NSView? = nil) {
        placeholder = UnavailableTerminalHost(title: title, detail: detail)
        view = containerView
        containerView.setTerminalView(placeholderView ?? placeholder.view)
    }

    func install(_ host: TerminalPaneHosting) {
        self.host?.stop()
        self.host = host
        host.onFocusRequested = onFocusRequested
        host.onDetach = onDetach
        host.onCellMetricsChanged = onCellMetricsChanged
        containerView.setTerminalView(host.view)
        if pageHidden {
            host.terminalDidHide()
        }
        if shouldStartHost {
            host.start()
        }
    }

    func start() {
        shouldStartHost = true
        host?.start()
    }

    func stop() {
        shouldStartHost = false
        host?.stop()
    }

    func focus(in window: NSWindow?) {
        (host ?? placeholder).focus(in: window)
    }

    func terminalWillShow() {
        pageHidden = false
        host?.terminalWillShow()
    }

    func terminalDidHide() {
        pageHidden = true
        host?.terminalDidHide()
    }

    func connect(to config: TerminalLaunchConfig, completion: @escaping (Result<String?, Error>) -> Void) {
        (host ?? placeholder).connect(to: config, completion: completion)
    }
}

private final class TerminalUnavailableView: NSView {
    private static let detailMaxWidth: CGFloat = 500
    var onFocusRequested: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = AppPalette.terminal.cgColor

        titleLabel.font = AppFonts.monospaced(size: 18, weight: .semibold)
        titleLabel.textColor = AppPalette.text
        titleLabel.alignment = .center

        detailLabel.font = AppFonts.body
        detailLabel.textColor = AppPalette.muted
        detailLabel.alignment = .center
        detailLabel.maximumNumberOfLines = 4
        detailLabel.lineBreakMode = .byWordWrapping

        let stackView = NSStackView(views: [titleLabel, detailLabel])
        stackView.orientation = .vertical
        stackView.alignment = .centerX
        stackView.spacing = Space.item
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)

        NSLayoutConstraint.activate([
            stackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            stackView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Space.section),
            stackView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Space.section),
            detailLabel.widthAnchor.constraint(lessThanOrEqualToConstant: Self.detailMaxWidth),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        onFocusRequested?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onFocusRequested?()
        super.rightMouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        onFocusRequested?()
        super.otherMouseDown(with: event)
    }

    func update(title: String, detail: String) {
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        toolTip = detail
    }
}

private struct TmuxSessionKey: Hashable {
    let label: String
    let sessionID: String
}

private struct TrackedTmuxClient {
    let key: TmuxSessionKey
    let name: String
}

private enum PreparedTerminalAttach {
    case switched(clientName: String, route: TmuxRoute, didSync: Bool)
    case surface(config: TerminalLaunchConfig, launch: GhosttyTerminalLaunchConfiguration,
                 title: String, sessionID: String?, tmuxPath: String?, baseline: Set<String>)
}

@MainActor
final class GhosttyKitTerminalHost: TerminalPaneHosting {
    private static let clientPollQueue = DispatchQueue(label: "questmaster.terminal.client-poll", qos: .userInitiated)

    private let onTitle: (String) -> Void
    private let host: GhosttyTerminalHost
    private let containerView = TerminalHostContainerView()
    private var currentTitle: String
    private var session: GhosttyTerminalSession?
    private var terminalView: GhosttyTerminalView?
    /// Whether another page covers the terminal, kept so a surface created meanwhile starts occluded too.
    private var pageHidden = false
    private var focusClickMonitor: Any?
    private var embeddedClient: TrackedTmuxClient?
    private var attachedRoute: TmuxRoute?
    private var embeddedClientBaselineNames: Set<String> = []
    private var embeddedClientTarget: TmuxSessionKey?
    private var syncedTmuxSessions: Set<TmuxSessionKey> = []
    private var clientTrackGeneration = 0
    private var isStarted = false
    private var lastSurfaceLaunchConfig: TerminalLaunchConfig?
    private var surfaceAttachRetriesRemaining = GhosttyKitTerminalHost.maxSurfaceAttachRetries
    private var attachVeil: NSView?
    private let attach = AsyncTerminalAttach<PreparedTerminalAttach>()

    // Surfaces created in roughly the first seconds of the process spawn
    // their child with the configured command silently dropped inside
    // libghostty (default login shell instead of the tmux attach), so a cold
    // start showed a bare shell until the user switched sessions away and
    // back. The tmux client poll observes that failure; when it exhausts
    // without finding a client, recreate the surface. A healthy attach lands
    // in ~0.4s, so the poll window is short and the retry budget covers the
    // longest observed warm-up (~12s). A skeleton veil hides the doomed
    // surface until the client is confirmed.
    private static let surfaceAttachPollAttempts = 10
    private static let maxSurfaceAttachRetries = 10

    /// The current surface's own cell pixel size, as last reported by `GHOSTTY_ACTION_CELL_SIZE`
    /// — reset on every new surface, since a fresh one hasn't reported its own yet.
    private var latestCellSizePx: GhosttyTerminalGridSize?

    var onFocusRequested: (() -> Void)?
    var onDetach: (() -> Void)?
    var onCellMetricsChanged: (() -> Void)?

    var cellMetrics: TerminalCellMetrics {
        guard let latestCellSizePx else {
            return .unavailable
        }
        let scale = terminalView?.window?.backingScaleFactor ?? 1
        let padding = GhosttyWindowPadding.resolved
        return TerminalCellMetrics(
            cellWidth: Double(latestCellSizePx.width) / scale,
            cellHeight: Double(latestCellSizePx.height) / scale,
            paddingX: padding.x,
            paddingY: padding.y
        )
    }

    var view: NSView {
        containerView
    }

    var engine: GhosttyTerminalHost { host }

    init(config: TerminalLaunchConfig, onTitle: @escaping (String) -> Void, engine: GhosttyTerminalHost? = nil) throws {
        let host = try engine ?? GhosttyTerminalHost(loadDefaultTheme: false)
        if engine == nil {
            logGhosttyConfiguration(host: host)
        }

        self.onTitle = onTitle
        self.host = host
        self.currentTitle = ""
        lastSurfaceLaunchConfig = config
        if config.tmuxSession != nil && !config.disableTmux { showAttachVeil() }
        installFocusClickMonitor()
        containerView.onFilesDropped = { [weak self] urls in
            self?.insertDroppedPaths(urls)
        }
    }

    deinit {
        // Safety net for any release that bypasses stop(): removeFocusClickMonitor()
        // is @MainActor-isolated, so inline the removeMonitor call here.
        if let focusClickMonitor {
            NSEvent.removeMonitor(focusClickMonitor)
        }
    }

    func start() {
        isStarted = true
        onTitle(currentTitle)
    }

    func stop() {
        attach.stop()
        isStarted = false
        clientTrackGeneration += 1
        embeddedClient = nil
        attachedRoute = nil
        embeddedClientBaselineNames = []
        embeddedClientTarget = nil
        syncedTmuxSessions = []
        attachVeil?.removeFromSuperview()
        attachVeil = nil
        removeFocusClickMonitor()
        session?.actionHandler = nil
        session?.closeHandler = nil
        containerView.setTerminalView(nil)
        terminalView = nil
        session = nil
        latestCellSizePx = nil
        onCellMetricsChanged?()
    }

    func focus(in window: NSWindow?) {
        terminalView?.requestFocus()
    }

    func terminalWillShow() {
        pageHidden = false
        session?.hiddenByHost = false
        terminalView?.requestRender()
    }

    func terminalDidHide() {
        pageHidden = true
        session?.hiddenByHost = true
    }

    func connect(to config: TerminalLaunchConfig, completion: @escaping (Result<String?, Error>) -> Void) {
        connect(to: config, forceSurface: false, completion: completion)
    }

    private func connect(
        to config: TerminalLaunchConfig,
        forceSurface: Bool,
        completion: @escaping (Result<String?, Error>) -> Void
    ) {
        clientTrackGeneration += 1
        let priorClient = embeddedClient
        let priorRoute = attachedRoute
        let priorBaseline = embeddedClientBaselineNames
        let priorTarget = embeddedClientTarget?.sessionID
        let synced = syncedTmuxSessions
        attach.request(work: {
            do {
                let tmuxPath = config.disableTmux ? nil : resolveExecutable("tmux")
                let environment = ghosttyEnvironment()
                var discoveredClientsForSurface: Result<[TerminalTmuxClient], Error>?
                if !forceSurface, !config.sessionReappeared,
                   let route = config.route, let tmuxPath,
                   cleanTerminalSessionID(config.tmuxSession) == route.sessionID,
                   let priorRoute, priorRoute.label == route.label {
                    let trackedClientName = priorClient.flatMap { tracked in
                        tracked.key == TmuxSessionKey(label: priorRoute.label, sessionID: priorRoute.sessionID)
                            ? tracked.name : nil
                    }
                    let key = TmuxSessionKey(label: route.label, sessionID: route.sessionID)
                    var didSync = false
                    let outcome = EmbeddedTmuxClientSwitcher.switchClient(
                        trackedClientName: trackedClientName,
                        baselineClientNames: priorBaseline,
                        targetSessionID: priorTarget,
                        discoverClients: {
                            TerminalTmuxClientProcess.listClientsSnapshot(tmuxPath: tmuxPath, route: route, environment: environment)
                        },
                        attemptSwitch: { clientName in
                            if !synced.contains(key), !didSync {
                                try? TerminalTmuxClientProcess.syncSessionEnvironment(
                                    tmuxPath: tmuxPath, route: route, environment: environment
                                )
                                didSync = true
                            }
                            do {
                                try TerminalTmuxClientProcess.switchClient(
                                    tmuxPath: tmuxPath, route: route, clientName: clientName, environment: environment
                                )
                                return true
                            } catch {
                                terminalDebugLog("same-server switch failed server=\(route.label) session=\(route.sessionID) client=\(clientName) error=\(error.localizedDescription)")
                                return false
                            }
                        }
                    )
                    switch outcome {
                    case .switched(let clientName):
                        if TmuxRoute.surfaceDecision(
                            attachedLabel: priorRoute.label,
                            targetLabel: route.label,
                            clientAttached: true,
                            sessionReappeared: config.sessionReappeared
                        ) == .reuseClient {
                            return .success(.switched(clientName: clientName, route: route, didSync: didSync))
                        }
                    case .createSurface(let clientDiscovery):
                        discoveredClientsForSurface = clientDiscovery
                    }
                }
                if !config.disableTmux, let route = config.route, let tmuxPath,
                   !(try TerminalTmuxClientProcess.sessionExists(tmuxPath: tmuxPath, route: route, environment: environment)) {
                    throw TerminalHostConnectionError.unavailable("Session \(route.sessionID) is unavailable on tmux server \(route.label)")
                }
                let launch = ghosttyLaunchConfiguration(for: config)
                if !config.disableTmux, cleanTerminalSessionID(config.tmuxSession) != nil,
                   launch.tmuxSessionID == nil { throw TerminalHostConnectionError.tmuxUnavailable }
                let launchTmuxPath = launch.tmuxSessionID.flatMap { _ in resolveExecutable("tmux") }
                let baseline = try TerminalTmuxClientBaseline.names(from: discoveredClientsForSurface) {
                    guard let route = config.route else {
                        if case .failure(let error)? = discoveredClientsForSurface { return .failure(error) }
                        return .success([])
                    }
                    guard let launchTmuxPath else { return .failure(TerminalHostConnectionError.tmuxUnavailable) }
                    return TerminalTmuxClientProcess.listClientsSnapshot(
                        tmuxPath: launchTmuxPath, route: route, environment: launch.configuration.environment
                    )
                }
                return .success(.surface(
                    config: config, launch: launch.configuration, title: launch.title,
                    sessionID: launch.tmuxSessionID, tmuxPath: launchTmuxPath, baseline: baseline
                ))
            } catch {
                return .failure(error)
            }
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error): completion(.failure(error))
            case .success(let prepared):
                do {
                    let sessionID = try self.apply(prepared)
                    completion(.success(sessionID))
                } catch { completion(.failure(error)) }
            }
        }
    }

    private func apply(_ prepared: PreparedTerminalAttach) throws -> String? {
        switch prepared {
        case .switched(let clientName, let route, let didSync):
            let key = TmuxSessionKey(label: route.label, sessionID: route.sessionID)
            embeddedClient = TrackedTmuxClient(key: key, name: clientName)
            embeddedClientTarget = key
            attachedRoute = route
            if didSync { syncedTmuxSessions.insert(TmuxSessionKey(label: route.label, sessionID: route.sessionID)) }
            currentTitle = "tmux session \(route.sessionID)"
            hideAttachVeil()
            if isStarted { onTitle(currentTitle) }
            return route.sessionID
        case .surface(let config, let launch, let title, let sessionID, let tmuxPath, let baseline):
            try createSurface(config: config, launch: launch, title: title,
                              sessionID: sessionID, tmuxPath: tmuxPath, baseline: baseline)
            return sessionID
        }
    }

    private func createSurface(
        config: TerminalLaunchConfig,
        launch: GhosttyTerminalLaunchConfiguration,
        title: String,
        sessionID: String?,
        tmuxPath: String?,
        baseline: Set<String>
    ) throws {
        lastSurfaceLaunchConfig = config
        session?.actionHandler = nil
        session?.closeHandler = nil
        latestCellSizePx = nil
        applyGhosttyProcessEnvironment(launch.environment)
        terminalDebugLog("createSurface target=\(terminalDebugValue(sessionID)) baseline=\(terminalDebugNames(baseline))")
        let session = host.makeSession(configuration: launch)
        session.hiddenByHost = pageHidden
        let terminalView = session.makeView()
        configure(session: session)
        containerView.setTerminalView(terminalView)
        if sessionID != nil {
            showAttachVeil()
        } else {
            hideAttachVeil()
        }
        self.session = session
        self.terminalView = terminalView
        currentTitle = title
        attachedRoute = config.route
        syncedTmuxSessions = Set(config.route.map { [TmuxSessionKey(label: $0.label, sessionID: $0.sessionID)] } ?? [])
        trackEmbeddedClient(
            targetSessionID: sessionID,
            baselineClientNames: baseline,
            tmuxPath: tmuxPath,
            route: config.route,
            environment: launch.environment
        )
        if isStarted {
            onTitle(currentTitle)
        }
    }

    private func handle(_ action: GhosttyTerminalAction) {
        switch action {
        case .setTitle(let title), .setTabTitle(let title):
            guard let title, !title.isEmpty else {
                return
            }
            if TerminalDetachSignal.isDetachMarker(title) {
                handleEmbeddedDetach()
                return
            }
            onTitle(title)
        case .childExited(let exitCode):
            onTitle("exit \(exitCode)")
        case .commandFinished(let exitCode, _):
            guard let exitCode else {
                return
            }
            onTitle("command exit \(exitCode)")
        case .cellSize(let size):
            guard size != latestCellSizePx else {
                return
            }
            latestCellSizePx = size
            onCellMetricsChanged?()
        default:
            break
        }
    }

    private func handleEmbeddedDetach() {
        attach.detach()
        clientTrackGeneration += 1
        embeddedClient = nil
        attachedRoute = nil
        embeddedClientBaselineNames = []
        embeddedClientTarget = nil
        hideAttachVeil()
        self.onDetach?()
        onTitle("detached")
    }

    private func installFocusClickMonitor() {
        removeFocusClickMonitor()
        focusClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            self?.requestFocusIfClickIsInside(event)
            return event
        }
    }

    private func removeFocusClickMonitor() {
        if let focusClickMonitor {
            NSEvent.removeMonitor(focusClickMonitor)
            self.focusClickMonitor = nil
        }
    }

    private func requestFocusIfClickIsInside(_ event: NSEvent) {
        // A page over the terminal hides its pane, so a hidden ancestor counts as hidden.
        guard let terminalView,
              !terminalView.isHiddenOrHasHiddenAncestor,
              let window = terminalView.window,
              event.window === window,
              terminalView.bounds.contains(terminalView.convert(event.locationInWindow, from: nil)) else {
            return
        }
        // A click on a modal drawn over the terminal belongs to the modal.
        guard InWindowModalStack.shared.entries.isEmpty else {
            return
        }
        onFocusRequested?()
    }

    private func configure(session: GhosttyTerminalSession) {
        session.actionHandler = { [weak self] action in
            Task { @MainActor in
                self?.handle(action)
            }
        }
        session.closeHandler = { [weak self] processAlive in
            Task { @MainActor in
                self?.onTitle(processAlive ? "terminal close requested" : "process ended")
            }
        }
    }

    private func trackEmbeddedClient(
        targetSessionID: String?,
        baselineClientNames: Set<String>,
        tmuxPath: String?,
        route: TmuxRoute?,
        environment: [String: String]
    ) {
        clientTrackGeneration += 1
        embeddedClient = nil
        embeddedClientBaselineNames = baselineClientNames
        embeddedClientTarget = route.map { TmuxSessionKey(label: $0.label, sessionID: $0.sessionID) }
        guard let tmuxPath, let route else {
            return
        }
        pollEmbeddedClient(
            targetSessionID: targetSessionID,
            baselineClientNames: baselineClientNames,
            tmuxPath: tmuxPath,
            route: route,
            environment: environment,
            generation: clientTrackGeneration,
            attemptsRemaining: Self.surfaceAttachPollAttempts
        )
    }

    private func pollEmbeddedClient(
        targetSessionID: String?,
        baselineClientNames: Set<String>,
        tmuxPath: String,
        route: TmuxRoute,
        environment: [String: String],
        generation: Int,
        attemptsRemaining: Int
    ) {
        guard generation == clientTrackGeneration else {
            return
        }
        Self.clientPollQueue.async { [weak self] in
            let clients = TerminalTmuxClientProcess.listClients(tmuxPath: tmuxPath, route: route, environment: environment)
            Task { @MainActor in
                self?.handlePolledClients(
                    clients,
                    targetSessionID: targetSessionID,
                    baselineClientNames: baselineClientNames,
                    tmuxPath: tmuxPath,
                    route: route,
                    environment: environment,
                    generation: generation,
                    attemptsRemaining: attemptsRemaining
                )
            }
        }
    }

    private func handlePolledClients(
        _ clients: [TerminalTmuxClient],
        targetSessionID: String?,
        baselineClientNames: Set<String>,
        tmuxPath: String,
        route: TmuxRoute,
        environment: [String: String],
        generation: Int,
        attemptsRemaining: Int
    ) {
        guard generation == clientTrackGeneration else {
            return
        }
        let newClients = clients.filter { !baselineClientNames.contains($0.name) }
        let attempt = Self.surfaceAttachPollAttempts + 1 - attemptsRemaining
        if let clientName = EmbeddedTmuxClientResolver.embeddedClientName(
            baselineClientNames: baselineClientNames,
            targetSessionID: targetSessionID,
            clients: clients
        ) {
            terminalDebugLog("poll attempt=\(attempt) newSinceBaseline=\(terminalDebugClientNames(newClients)) chosen=\(clientName)")
            embeddedClient = TrackedTmuxClient(
                key: TmuxSessionKey(label: route.label, sessionID: route.sessionID), name: clientName
            )
            surfaceAttachRetriesRemaining = Self.maxSurfaceAttachRetries
            hideAttachVeil()
            return
        }
        guard attemptsRemaining > 0 else {
            retrySurfaceAttach()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            Task { @MainActor in
                self?.pollEmbeddedClient(
                    targetSessionID: targetSessionID,
                    baselineClientNames: baselineClientNames,
                    tmuxPath: tmuxPath,
                    route: route,
                    environment: environment,
                    generation: generation,
                    attemptsRemaining: attemptsRemaining - 1
                )
            }
        }
    }

    private func retrySurfaceAttach() {
        guard surfaceAttachRetriesRemaining > 0, let config = lastSurfaceLaunchConfig else {
            terminalDebugLog("surface attach retries exhausted")
            hideAttachVeil()
            return
        }
        surfaceAttachRetriesRemaining -= 1
        terminalDebugLog("surface attach retry remaining=\(surfaceAttachRetriesRemaining)")
        connect(to: config, forceSurface: true) { _ in }
    }

    private func showAttachVeil() {
        attachVeil?.removeFromSuperview()
        attachVeil = TerminalVeil.raise(over: containerView)
    }

    private func hideAttachVeil() {
        guard let veil = attachVeil else {
            return
        }
        attachVeil = nil
        TerminalVeil.lower(veil)
    }

    private func insertDroppedPaths(_ urls: [URL]) {
        guard InWindowModalStack.shared.entries.isEmpty, let session, !urls.isEmpty else {
            return
        }
        terminalView?.requestFocus()
        session.insertText(urls.map { shellQuoted($0.path) }.joined(separator: " ") + " ")
    }
}

@MainActor
private final class TerminalHostContainerView: NSView {
    var onFilesDropped: (([URL]) -> Void)?

    private var terminalView: NSView?
    private var terminalConstraints: [NSLayoutConstraint] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = AppPalette.terminal.cgColor
        let promisedTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        registerForDraggedTypes([.fileURL] + promisedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setTerminalView(_ newView: NSView?) {
        NSLayoutConstraint.deactivate(terminalConstraints)
        terminalConstraints = []
        terminalView?.removeFromSuperview()
        terminalView = newView
        guard let newView else {
            return
        }
        newView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(newView)
        terminalConstraints = [
            newView.topAnchor.constraint(equalTo: topAnchor),
            newView.leadingAnchor.constraint(equalTo: leadingAnchor),
            newView.trailingAnchor.constraint(equalTo: trailingAnchor),
            newView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ]
        NSLayoutConstraint.activate(terminalConstraints)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = dragOperation(for: sender)
        terminalDebugLog("draggingEntered types=\(sender.draggingPasteboard.types ?? []) operation=\(operation)")
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragOperation(for: sender)
    }

    private func dragOperation(for sender: NSDraggingInfo) -> NSDragOperation {
        guard InWindowModalStack.shared.entries.isEmpty else { return [] }
        return droppedFileURLs(from: sender) != nil || filePromiseReceivers(from: sender) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard InWindowModalStack.shared.entries.isEmpty else { return false }
        if let urls = droppedFileURLs(from: sender) {
            onFilesDropped?(urls)
            return true
        }
        if let receivers = filePromiseReceivers(from: sender) {
            receiveFilePromises(receivers)
            return true
        }
        return false
    }

    private func droppedFileURLs(from sender: NSDraggingInfo) -> [URL]? {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
              !urls.isEmpty else {
            return nil
        }
        return urls
    }

    private func filePromiseReceivers(from sender: NSDraggingInfo) -> [NSFilePromiseReceiver]? {
        guard let receivers = sender.draggingPasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver],
              !receivers.isEmpty else {
            return nil
        }
        return receivers
    }

    // The screenshot-thumbnail overlay (and similar sources like Photos/Safari)
    // drag a lazy "file promise" instead of a file URL — the sender only
    // writes the actual file once we give it a destination.
    // ponytail: no explicit cleanup of the temp copy, matches how Mail/Notes
    // accept these drops; the OS temp reaper clears it out eventually.
    private func receiveFilePromises(_ receivers: [NSFilePromiseReceiver]) {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("questmaster-drop-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        var resolvedURLs: [URL] = []
        let group = DispatchGroup()
        for receiver in receivers {
            terminalDebugLog("receiveFilePromises fileNames=\(receiver.fileNames) fileTypes=\(receiver.fileTypes)")
            group.enter()
            receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: .main) { url, error in
                terminalDebugLog("receivePromisedFiles url=\(url.path) error=\(terminalDebugValue(error?.localizedDescription))")
                if error == nil {
                    resolvedURLs.append(url)
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            terminalDebugLog("receiveFilePromises resolved=\(resolvedURLs.count)/\(receivers.count)")
            guard !resolvedURLs.isEmpty else {
                return
            }
            self?.onFilesDropped?(resolvedURLs)
        }
    }
}

private enum TerminalHostConnectionError: LocalizedError {
    case unavailable(String)
    case tmuxUnavailable

    var errorDescription: String? {
        switch self {
        case .unavailable(let detail):
            return detail
        case .tmuxUnavailable:
            return "tmux is not available, so the embedded terminal could not attach to the session"
        }
    }
}

private func shellQuoted(_ value: String) -> String {
    "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
}

private func cleanTerminalSessionID(_ value: String?) -> String? {
    let clean = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return clean.isEmpty ? nil : clean
}

func terminalDebugLog(_ message: @autoclosure () -> String) {
    guard ProcessInfo.processInfo.environment["QUESTMASTER_TERMINAL_DEBUG"] == "1" else {
        return
    }
    FileHandle.standardError.write(Data("[qm-term] \(message())\n".utf8))
}

func terminalDebugValue(_ value: String?) -> String {
    value ?? "<none>"
}

private func terminalDebugNames(_ names: Set<String>) -> String {
    terminalDebugList(names.sorted())
}

private func terminalDebugClientNames(_ clients: [TerminalTmuxClient]) -> String {
    terminalDebugList(clients.map(\.name).sorted())
}

private func terminalDebugList(_ values: [String]) -> String {
    values.isEmpty ? "[]" : "[\(values.joined(separator: ","))]"
}
