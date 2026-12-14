import AppKit
import QuestmasterCore

private final class DockResizeDividerView: NSView {
    var onDragBegan: (() -> Void)?
    var onDragDelta: ((CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?

    private var dragStartX: CGFloat?

    override var acceptsFirstResponder: Bool {
        true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        dragStartX = xInSuperview(for: event)
        onDragBegan?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStartX,
              let currentX = xInSuperview(for: event) else {
            return
        }
        onDragDelta?(currentX - dragStartX)
    }

    override func mouseUp(with event: NSEvent) {
        dragStartX = nil
        onDragEnded?()
    }

    private func xInSuperview(for event: NSEvent) -> CGFloat? {
        superview?.convert(event.locationInWindow, from: nil).x
    }
}

final class MainSplitView: NSView {
    private let firstDivider = NSView()
    private let secondDividerGrab = DockResizeDividerView()
    private var panes: [NSView] = []
    /// The action bar header over the terminal column, laid out and animated with the panes.
    private var header: NSView?
    /// The Dashboard page, over the panes and under the header.
    private var dashboard: NSView?
    private let defaultPreferredDockFraction = DockWidthPreference.storedFraction()
    private var preferredDockFraction = DockWidthPreference.storedFraction()
    private var dockWidthMode: RightDockWidthMode = .standard
    private var dockDragStartWidth: CGFloat = 0
    private var currentDockWidth: CGFloat = 0
    private var isAnimatingCanonicalLayout = false
    private var layoutAnimationGeneration = 0
    /// The page switch's layers: above the panes and the Battle Report, under the header.
    private let flightOverlay = PageFlightOverlayView()
    /// What a flight reads from the two pages. Without it (a fixture, a render) a page switch is immediate.
    var flightBridge: PageFlightBridge?
    /// Brings the Battle Report's data up to date once it is about to show, before its row frames are read.
    var onDashboardWillShow: (() -> Void)?
    private var transition = PageTransition()
    /// The switch that is running between takeoff and landing, with the window size it was planned for.
    private var running: (size: CGSize, target: ShellPage, hasLayers: Bool)?
    private var landingToken = 0
    var onDockFractionCommitted: ((Double) -> Void)?
    /// Reports the terminal surface's current cell size so the canonical layout can snap the
    /// terminal pane to whole columns/rows — `nil`, or `.unavailable`, before any surface has
    /// reported one, in which case the layout is used exactly as planned.
    var cellMetricsProvider: (() -> TerminalCellMetrics)?

    private struct CanonicalLayout {
        let trackerFrame: NSRect
        let headerFrame: NSRect
        let terminalFrame: NSRect
        let dockFrame: NSRect
        let firstDividerFrame: NSRect
        let secondDividerFrame: NSRect
        let dockWidth: CGFloat
        /// Where the Dashboard stands while it shows: the area under the header with no tracker and no dock. The header takes the
        /// full width then (`headerFrame`). The panes keep their own frames, so the terminal isn't resized under the page and
        /// leaving it puts everything back as it was.
        let dashboardFrame: NSRect
    }

    var isZenMode = false {
        didSet {
            guard isZenMode != oldValue else {
                return
            }
            cutTransitionShort()
            applyCanonicalLayout()
        }
    }

    /// The page that shows. Set only through `show(_:)`, the one place a page switch goes through, so a later transition
    /// (a crossfade, a slide) has one method to wrap. Both pages' views stay alive: a switch hides one and shows the other,
    /// never removes or recreates either.
    private(set) var currentPage: ShellPage = .terminal

    /// Which page shows, for the views on each page. Set at the start of every switch, before the terminal is told, so what a page
    /// held while hidden catches up before its first frame.
    var pages = ShellPages()

    private var isDashboardMode: Bool { currentPage == .dashboard }

    /// Called just before the terminal page starts to show, so the terminal can be ready (visible to its renderer, drawn once)
    /// by the first frame the user sees of it.
    var onTerminalWillShow: (() -> Void)?
    /// Called once the terminal page is fully hidden, so the terminal can stop drawing what nobody can see.
    var onTerminalDidHide: (() -> Void)?

    /// Shows a page: the Dashboard covers the layout (the tracker and the dock hide, the terminal pane hides under it, the
    /// header takes the full width); the terminal page puts the panes back as they were. The panes keep their own frames in
    /// both, so the terminal is never resized by a switch.
    ///
    /// With a `flightBridge` the switch is a transition (`PageTransition` decides how it plays): the masters' portraits fly between their plates
    /// and their rows while the list rises or sinks, or the pages fade (the first open after launch, and a switch with no session to fly), or, under Reduce Motion,
    /// nothing animates. It runs in two phases. Prepare: the page that is coming is laid out under the one that is leaving (the
    /// frames of both are read, and nothing is hidden yet). Takeoff and landing: the layers fly and the pages fade, and only when
    /// they land are the panes that left hidden (`onTerminalDidHide` runs then, not before) and the layers removed. Closing,
    /// `onTerminalWillShow` runs first, so the terminal has drawn by the time it fades in. A request while one runs lands it first.
    func show(_ page: ShellPage) {
        switch transition.request(page, shown: transition.target ?? currentPage, reduceMotion: Motion.reducesMotion()) {
        case .ignored:
            return
        case .start(let style):
            begin(page, style: style)
        case .landThenStart(let style):
            cutTransitionShort()
            begin(page, style: style)
        }
    }

    /// Lands a running switch in its final state at once: Esc, a second toggle, a resize, a switch of session or Zen Mode cut it short.
    func cutTransitionShort() {
        guard transition.hasSomethingToCutShort else {
            return
        }
        land(softly: false)
    }

    private func begin(_ page: ShellPage, style requested: PageSwitchStyle) {
        guard requested != .instant, let bridge = flightBridge, window != nil, !isZenMode, panes.count == 3, let dashboard else {
            switchAtOnce(page)
            return
        }
        let opening = page == .dashboard
        flightOverlay.frame = bounds
        // A soft landing's fading portraits belong to the switch before.
        flightOverlay.clear()
        // Closing flies from where the rows stand now, so they are read before the switch moves anything.
        var closingRows: [FlightRow] = []
        var rowViewport = CGRect.null
        if !opening, requested == .flight {
            closingRows = bridge.rows(in: flightOverlay)
            rowViewport = bridge.rowViewport(in: flightOverlay)
        }

        transition.began(to: page)
        pages.show(page)
        if opening {
            onDashboardWillShow?()
        } else {
            onTerminalWillShow?()
        }
        currentPage = page
        guard let layout = canonicalLayout() else {
            transition.landed()
            transition.settled()
            applyCanonicalLayout()
            return
        }

        // Prepare: both pages laid out, the old one still showing.
        layoutAnimationGeneration += 1
        isAnimatingCanonicalLayout = false
        running = (bounds.size, page, false)
        flightOverlay.isHidden = false
        if opening {
            bridge.state.place(present: false)
            dashboard.alphaValue = 0
        } else {
            panes[0].isHidden = !trackerVisible
            panes[1].isHidden = false
            panes[2].isHidden = !dockVisible
            panes.forEach { $0.alphaValue = 0 }
            secondDividerGrab.isHidden = !dockVisible
        }
        dashboard.isHidden = false
        setPaneFrame(panes[0], layout.trackerFrame)
        setPaneFrame(panes[1], layout.terminalFrame)
        setPaneFrame(panes[2], layout.dockFrame)
        setPaneFrame(dashboard, layout.dashboardFrame)
        secondDividerGrab.frame = layout.secondDividerFrame
        layoutSubtreeIfNeeded()

        var style = requested
        var legs: [FlightLeg] = []
        var portraits: [String: FlightPortrait] = [:]
        let scale = window?.backingScaleFactor ?? 2
        if style == .flight {
            let plates = bridge.plateFrames(in: flightOverlay)
            let plateViewport = bridge.plateViewport(in: flightOverlay)
            if opening {
                legs = PageFlightPlanner.open(
                    rows: bridge.rows(in: flightOverlay), rowViewport: bridge.rowViewport(in: flightOverlay), plates: plates, plateViewport: plateViewport
                )
            } else {
                legs = PageFlightPlanner.close(rows: closingRows, rowViewport: rowViewport, plates: plates, plateViewport: plateViewport)
            }
            // A master whose disc could not be drawn stays with its row.
            portraits = bridge.portraits(for: legs.map(\.id), scale: scale)
            legs = legs.filter { portraits[$0.id] != nil }
            style = transition.style(afterPlanning: legs.count, was: style)
        }

        // Takeoff.
        let fast = MotionStep.fast
        if let header {
            NSAnimationContext.runAnimationGroup { context in
                Motion.configure(context, .standard)
                header.animator().frame = layout.headerFrame
            }
        }
        var landsAfter = Motion.duration(fast)
        if style == .flight {
            landsAfter = max(landsAfter, flightOverlay.start(legs, portraits: portraits, scale: scale))
            running?.hasLayers = true
            PageRise.run(bridge.listView, rising: opening)
        }
        let tracker = panes[0]
        let leaving: [NSView] = opening ? panes.filter { !$0.isHidden } : [dashboard]
        let arriving: [NSView] = opening ? [dashboard] : panes.filter { !$0.isHidden && ($0 !== tracker || style != .flight) }
        bridge.state.held = opening ? Set(legs.map(\.id)) : []
        for view in leaving + arriving { view.alphaValue = 1 }
        leaving.forEach { PageFade.run($0, from: 1, to: 0, step: fast, holdingEnd: true) }
        arriving.forEach { PageFade.run($0, from: 0, to: 1, step: fast) }
        bridge.state.slide(present: opening)
        transition.tookOff()

        landingToken += 1
        let token = landingToken
        DispatchQueue.main.asyncAfter(deadline: .now() + landsAfter) { [weak self] in
            guard let self, self.landingToken == token else {
                return
            }
            self.land(softly: true)
        }
    }

    /// The switch with nothing to animate: the pages swap in one pass.
    private func switchAtOnce(_ page: ShellPage) {
        transition.began(to: page)
        pages.show(page)
        if page == .terminal {
            onTerminalWillShow?()
        }
        currentPage = page
        applyCanonicalLayout()
        if page == .dashboard {
            onTerminalDidHide?()
        }
        flightBridge?.state.held = []
        flightBridge?.state.place(present: true)
        transition.landed()
        transition.settled()
    }

    /// Landing: the pages are put in the state the switch leaves them in, the hold on the Battle Report's own portraits is released (the layers'
    /// pictures stand exactly over them), the list's rise is taken off and the layers go. Softly, the portraits fade out over the real ones beneath; cut
    /// short, everything goes at once.
    private func land(softly: Bool) {
        guard let finished = running else {
            return
        }
        running = nil
        landingToken += 1
        let opening = finished.target == .dashboard
        ([dashboard].compactMap { $0 } + panes).forEach { PageFade.remove(from: $0) }
        PageRise.remove(from: flightBridge?.listView)
        if let layout = canonicalLayout() {
            apply(layout)
        }
        panes[1].alphaValue = 1
        dashboard?.alphaValue = 1
        flightBridge?.state.held = []
        if !opening {
            flightBridge?.state.place(present: true)
        }
        if opening {
            onTerminalDidHide?()
        }
        if softly, finished.hasLayers {
            if !opening, !panes[0].isHidden {
                PageFade.run(panes[0], from: 0, to: 1, step: .fast)
            }
            flightOverlay.landSoftly()
        } else {
            flightOverlay.clear()
        }
        transition.landed()
        transition.settled()
    }

    var trackerVisible = true {
        didSet {
            guard trackerVisible != oldValue else {
                return
            }
            applyCanonicalLayout(animated: true)
        }
    }

    private(set) var dockVisible = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = AppPalette.window.cgColor
        configure(divider: firstDivider)
        secondDividerGrab.onDragBegan = { [weak self] in
            self?.beginDockResize()
        }
        secondDividerGrab.onDragDelta = { [weak self] deltaX in
            self?.resizeDock(deltaX: deltaX)
        }
        secondDividerGrab.onDragEnded = { [weak self] in
            self?.commitDockResize()
        }
        addSubview(firstDivider)
        addSubview(secondDividerGrab)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func addArrangedSubview(_ view: NSView) {
        panes.append(view)
        addSubview(view, positioned: .below, relativeTo: nil)
        needsLayout = true
    }

    /// Adds the Dashboard page above the panes. Call before `setHeader`, which stays above it.
    func setDashboard(_ view: NSView) {
        dashboard?.removeFromSuperview()
        dashboard = view
        view.isHidden = true
        addSubview(view)
        flightOverlay.removeFromSuperview()
        addSubview(flightOverlay)
        needsLayout = true
    }

    /// Adds the header above every pane, so its shadow falls on the terminal.
    func setHeader(_ view: NSView) {
        header?.removeFromSuperview()
        header = view
        addSubview(view)
        needsLayout = true
    }

    /// Both side cards must render above the terminal, or the terminal's frame
    /// growing into a closing card's space visually covers the card's own
    /// close animation mid-flight (only the tracker happened to end up above
    /// the terminal from insertion order; the dock did not).
    func sendTerminalToBack() {
        guard panes.count == 3 else {
            return
        }
        addSubview(panes[1], positioned: .below, relativeTo: nil)
    }

    func applyCanonicalLayout(animated: Bool = false) {
        guard let layout = canonicalLayout() else {
            return
        }
        currentDockWidth = layout.dockWidth
        if animated, !isZenMode, !isDashboardMode, running == nil, window != nil {
            animate(to: layout)
        } else {
            apply(layout)
        }
    }

    func layoutCanonicalFramesIfIdle() {
        guard !isAnimatingCanonicalLayout else {
            return
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func setDockVisible(_ visible: Bool, animated: Bool = true) {
        guard dockVisible != visible else {
            return
        }
        dockVisible = visible
        applyCanonicalLayout(animated: animated)
    }

    func setDockPreferredFraction(_ fraction: Double?, animated: Bool = false) {
        let nextFraction = fraction ?? defaultPreferredDockFraction
        guard preferredDockFraction != nextFraction else {
            return
        }
        preferredDockFraction = nextFraction
        if dockWidthMode == .standard {
            applyCanonicalLayout(animated: animated)
        }
    }

    /// Widens (or, negative, narrows) the viewer by `step`, a share of the window.
    func nudgeDockWidth(by step: Double) {
        guard !isZenMode, !isDashboardMode, dockVisible, dockWidthMode == .standard else {
            return
        }
        preferredDockFraction = ShellSplitLayoutPlanner.resizedDockFraction(
            startWidth: Double(currentDockWidth),
            deltaX: -step * Double(bounds.width),
            windowWidth: Double(bounds.width),
            metrics: ShellMetrics.splitLayoutMetrics,
            trackerVisible: trackerVisible,
            dockVisible: dockVisible
        )
        applyCanonicalLayout(animated: true)
        commitDockFraction()
    }

    func setDockWidthMode(_ mode: RightDockWidthMode, animated: Bool = true) {
        guard dockWidthMode != mode else {
            return
        }
        dockWidthMode = mode
        applyCanonicalLayout(animated: animated)
    }

    private func canonicalLayout() -> CanonicalLayout? {
        guard panes.count == 3 else {
            return nil
        }
        if isZenMode {
            return CanonicalLayout(
                trackerFrame: .zero,
                headerFrame: .zero,
                terminalFrame: bounds,
                dockFrame: .zero,
                firstDividerFrame: .zero,
                secondDividerFrame: .zero,
                dockWidth: 0,
                dashboardFrame: .zero
            )
        }
        guard let planned = ShellSplitLayoutPlanner.layout(
            size: ShellSplitSize(width: Double(bounds.width), height: Double(bounds.height)),
            metrics: ShellMetrics.splitLayoutMetrics,
            trackerVisible: trackerVisible,
            dockVisible: dockVisible,
            preferredDockFraction: preferredDockFraction,
            dockWidthMode: dockWidthMode
        ) else {
            return nil
        }

        let cell = cellMetricsProvider?() ?? .unavailable
        let layout = TerminalCellSnapping.applying(to: planned, cell: cell, dockVisible: dockVisible)
        let pageLayout = ShellSplitLayoutPlanner.layout(
            size: ShellSplitSize(width: Double(bounds.width), height: Double(bounds.height)),
            metrics: ShellMetrics.splitLayoutMetrics,
            trackerVisible: false,
            dockVisible: false,
            preferredDockFraction: preferredDockFraction,
            dockWidthMode: dockWidthMode
        )

        return CanonicalLayout(
            trackerFrame: nsRect(layout.trackerFrame),
            headerFrame: nsRect(isDashboardMode ? (pageLayout?.headerFrame ?? layout.headerFrame) : layout.headerFrame),
            terminalFrame: nsRect(layout.terminalFrame),
            dockFrame: nsRect(layout.dockFrame),
            firstDividerFrame: nsRect(layout.firstDividerFrame),
            secondDividerFrame: nsRect(layout.secondDividerFrame),
            dockWidth: CGFloat(layout.dockWidth),
            dashboardFrame: nsRect(pageLayout?.terminalFrame ?? layout.terminalFrame)
        )
    }

    private func apply(_ layout: CanonicalLayout) {
        // A running switch owns the panes' visibility and alpha until it lands.
        guard running == nil else {
            return
        }
        layoutAnimationGeneration += 1
        isAnimatingCanonicalLayout = false
        let showTracker = trackerVisible && !isZenMode && !isDashboardMode
        let showDock = dockVisible && !isZenMode && !isDashboardMode
        header?.isHidden = isZenMode
        dashboard?.isHidden = !isDashboardMode
        panes[0].isHidden = !showTracker
        // The terminal pane hides under the Dashboard but stays in the hierarchy, so its surface lives on and nothing re-attaches.
        panes[1].isHidden = isDashboardMode
        panes[2].isHidden = !showDock
        firstDivider.isHidden = true
        secondDividerGrab.isHidden = !showDock
        panes[0].alphaValue = showTracker ? 1 : 0
        panes[2].alphaValue = showDock ? 1 : 0
        secondDividerGrab.alphaValue = showDock ? 1 : 0
        firstDivider.frame = layout.firstDividerFrame
        secondDividerGrab.frame = layout.secondDividerFrame
        setPaneFrame(panes[0], layout.trackerFrame)
        setPaneFrame(panes[1], layout.terminalFrame)
        setPaneFrame(panes[2], layout.dockFrame)
        if let header {
            setPaneFrame(header, layout.headerFrame)
        }
        if let dashboard {
            setPaneFrame(dashboard, layout.dashboardFrame)
        }
    }

    private func animate(to layout: CanonicalLayout) {
        layoutAnimationGeneration += 1
        let generation = layoutAnimationGeneration
        let trackerWasHidden = panes[0].isHidden
        let dockWasHidden = panes[2].isHidden
        prepareAnimatedPane(panes[0], isVisible: trackerVisible, wasHidden: trackerWasHidden)
        prepareAnimatedPane(panes[2], isVisible: dockVisible, wasHidden: dockWasHidden)
        firstDivider.isHidden = true
        let dockDividerParticipates = dockVisible || !dockWasHidden
        secondDividerGrab.isHidden = !dockDividerParticipates
        if dockVisible, dockWasHidden {
            secondDividerGrab.alphaValue = 0
        }
        isAnimatingCanonicalLayout = true
        NSAnimationContext.runAnimationGroup { context in
            Motion.configure(context, .standard)
            animatePane(panes[0], to: layout.trackerFrame, isVisible: trackerVisible)
            panes[1].animator().frame = layout.terminalFrame
            animatePane(panes[2], to: layout.dockFrame, isVisible: dockVisible)
            header?.animator().frame = layout.headerFrame
            if dockDividerParticipates {
                secondDividerGrab.animator().frame = layout.secondDividerFrame
                secondDividerGrab.animator().alphaValue = dockVisible ? 1 : 0
            }
        } completionHandler: { [weak self] in
            guard let self, self.layoutAnimationGeneration == generation else {
                return
            }
            self.isAnimatingCanonicalLayout = false
            self.apply(layout)
        }
    }

    private func prepareAnimatedPane(_ pane: NSView, isVisible: Bool, wasHidden: Bool) {
        guard isVisible || !wasHidden else {
            return
        }
        pane.isHidden = false
        if isVisible, wasHidden {
            pane.alphaValue = 0
        }
    }

    private func animatePane(_ pane: NSView, to frame: NSRect, isVisible: Bool) {
        pane.animator().frame = frame
        pane.animator().alphaValue = isVisible ? 1 : 0
    }

    /// Sets a pane's frame and re-lays out its subtree only when the frame
    /// actually changed. Skipping unchanged panes avoids a spurious terminal
    /// resize (and tmux pane reflow) on session switches, which force a
    /// canonical relayout without changing any geometry. Genuine geometry
    /// changes (window resize, tracker/dock toggle) still resize normally.
    private func setPaneFrame(_ pane: NSView, _ frame: NSRect) {
        let changed = pane.frame != frame
        pane.frame = frame
        guard changed else {
            return
        }
        pane.needsLayout = true
        pane.layoutSubtreeIfNeeded()
    }

    private func nsRect(_ rect: ShellSplitRect) -> NSRect {
        NSRect(
            x: CGFloat(rect.x),
            y: CGFloat(rect.y),
            width: CGFloat(rect.width),
            height: CGFloat(rect.height)
        )
    }

    #if DEBUG
    func debugPaneFrames() -> [NSRect] {
        panes.map(\.frame)
    }
    #endif

    override func layout() {
        guard !isAnimatingCanonicalLayout else {
            return
        }
        super.layout()
        if let running, running.size != bounds.size {
            cutTransitionShort()
        }
        flightOverlay.frame = bounds
        applyCanonicalLayout()
    }

    private func configure(divider: NSView) {
        divider.wantsLayer = true
        divider.layer?.backgroundColor = AppPalette.lineSoftSubtle.cgColor
    }

    private func beginDockResize() {
        guard !isZenMode, !isDashboardMode, dockVisible, dockWidthMode == .standard else {
            return
        }
        dockDragStartWidth = currentDockWidth
    }

    private func resizeDock(deltaX: CGFloat) {
        guard !isZenMode, !isDashboardMode, dockVisible, dockWidthMode == .standard else {
            return
        }
        preferredDockFraction = ShellSplitLayoutPlanner.resizedDockFraction(
            startWidth: Double(dockDragStartWidth),
            deltaX: Double(deltaX),
            windowWidth: Double(bounds.width),
            metrics: ShellMetrics.splitLayoutMetrics,
            trackerVisible: trackerVisible,
            dockVisible: dockVisible
        )
        applyCanonicalLayout()
    }

    private func commitDockResize() {
        guard !isZenMode, !isDashboardMode, dockVisible, dockWidthMode == .standard else {
            return
        }
        commitDockFraction()
    }

    private func commitDockFraction() {
        guard let preferredDockFraction else {
            return
        }
        onDockFractionCommitted?(preferredDockFraction)
    }
}
