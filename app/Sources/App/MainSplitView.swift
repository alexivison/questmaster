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
            applyCanonicalLayout()
        }
    }

    /// Whether the Dashboard page shows: it covers the terminal, and the tracker and the dock are hidden. The panes keep their
    /// own layout, so leaving the page restores it exactly.
    var isDashboardMode = false {
        didSet {
            guard isDashboardMode != oldValue else {
                return
            }
            applyCanonicalLayout()
        }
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
        if animated, !isZenMode, !isDashboardMode, window != nil {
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
        let page = ShellSplitLayoutPlanner.layout(
            size: ShellSplitSize(width: Double(bounds.width), height: Double(bounds.height)),
            metrics: ShellMetrics.splitLayoutMetrics,
            trackerVisible: false,
            dockVisible: false,
            preferredDockFraction: preferredDockFraction,
            dockWidthMode: dockWidthMode
        )

        return CanonicalLayout(
            trackerFrame: nsRect(layout.trackerFrame),
            headerFrame: nsRect(isDashboardMode ? (page?.headerFrame ?? layout.headerFrame) : layout.headerFrame),
            terminalFrame: nsRect(layout.terminalFrame),
            dockFrame: nsRect(layout.dockFrame),
            firstDividerFrame: nsRect(layout.firstDividerFrame),
            secondDividerFrame: nsRect(layout.secondDividerFrame),
            dockWidth: CGFloat(layout.dockWidth),
            dashboardFrame: nsRect(page?.terminalFrame ?? layout.terminalFrame)
        )
    }

    private func apply(_ layout: CanonicalLayout) {
        layoutAnimationGeneration += 1
        isAnimatingCanonicalLayout = false
        let showTracker = trackerVisible && !isZenMode && !isDashboardMode
        let showDock = dockVisible && !isZenMode && !isDashboardMode
        header?.isHidden = isZenMode
        dashboard?.isHidden = !isDashboardMode
        panes[0].isHidden = !showTracker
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
