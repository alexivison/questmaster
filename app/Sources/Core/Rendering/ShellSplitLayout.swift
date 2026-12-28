import Foundation

public enum RightDockWidthMode: Equatable {
    /// The artifact viewer: the user's resizable share of the window.
    case standard
    /// Everything else (Watcher, the artifact list, worker chat): one fixed width, the Battle Report's right column's.
    case panel
}

public struct ShellSplitLayoutMetrics: Equatable {
    /// Vertical inset for the tracker/dock side cards, and the horizontal gap on the dock's
    /// outer (window-facing) edge only — its terminal-facing edge sits flush, with Ghostty's own
    /// padding providing the visible gap there. The tracker's own horizontal gaps are
    /// `trackerLeadingInset`/`trackerTrailingGap` below, so its two sides can differ from the dock's.
    public let sideCardInset: Double
    public let dockDividerHitWidth: Double
    public let trackerMaxWidth: Double
    /// Window edge to the tracker plates.
    public let trackerLeadingInset: Double
    /// Tracker plates to the terminal pane — 0 when Ghostty's own horizontal padding already
    /// reaches `G` on its own, otherwise the shortfall (`ShellGapDerivation.flushGap`).
    public let trackerTrailingGap: Double
    /// Terminal pane to the dock's inner (terminal-facing) edge when the dock is visible, or to
    /// the window's trailing edge when it's hidden — same derivation as `trackerTrailingGap`, on
    /// the same axis, so all three stay equal.
    public let terminalToDockGap: Double
    /// Terminal pane to the header above it and to the window's bottom edge — the vertical
    /// analogue of `terminalToDockGap`. The tracker and dock don't use this: they reach the
    /// window's top and bottom via `sideCardInset`.
    public let terminalVerticalInset: Double
    /// The action bar header over the terminal column. Its top sits `sideCardInset` below the
    /// window's top edge, level with the tracker's and the dock's, and the terminal starts
    /// `terminalVerticalInset` under it.
    public let headerHeight: Double
    /// The tracker column's trailing edge to the header's leading edge, while the tracker shows.
    /// Hidden, the header sits `sideCardInset` in from the window's leading edge.
    public let headerTrackerGap: Double

    public init(
        sideCardInset: Double,
        dockDividerHitWidth: Double,
        trackerMaxWidth: Double,
        trackerLeadingInset: Double,
        trackerTrailingGap: Double,
        terminalToDockGap: Double = 0,
        terminalVerticalInset: Double = 0,
        headerHeight: Double = 0,
        headerTrackerGap: Double = 0
    ) {
        self.sideCardInset = sideCardInset
        self.dockDividerHitWidth = dockDividerHitWidth
        self.trackerMaxWidth = trackerMaxWidth
        self.trackerLeadingInset = trackerLeadingInset
        self.trackerTrailingGap = trackerTrailingGap
        self.terminalToDockGap = terminalToDockGap
        self.terminalVerticalInset = terminalVerticalInset
        self.headerHeight = headerHeight
        self.headerTrackerGap = headerTrackerGap
    }

    /// The window height the terminal pane doesn't get: the header band above it and its own
    /// insets. It doesn't vary with the window's size.
    public var terminalReservedHeight: Double {
        sideCardInset + headerHeight + 2 * terminalVerticalInset
    }
}

public struct ShellSplitSize: Equatable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public struct ShellSplitRect: Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double {
        x + width
    }

    public var maxY: Double {
        y + height
    }
}

public struct ShellSplitLayout: Equatable {
    public let trackerFrame: ShellSplitRect
    public let headerFrame: ShellSplitRect
    public let terminalFrame: ShellSplitRect
    public let dockFrame: ShellSplitRect
    public let firstDividerFrame: ShellSplitRect
    public let secondDividerFrame: ShellSplitRect
    public let dockWidth: Double

    public init(
        trackerFrame: ShellSplitRect,
        headerFrame: ShellSplitRect,
        terminalFrame: ShellSplitRect,
        dockFrame: ShellSplitRect,
        firstDividerFrame: ShellSplitRect,
        secondDividerFrame: ShellSplitRect,
        dockWidth: Double
    ) {
        self.trackerFrame = trackerFrame
        self.headerFrame = headerFrame
        self.terminalFrame = terminalFrame
        self.dockFrame = dockFrame
        self.firstDividerFrame = firstDividerFrame
        self.secondDividerFrame = secondDividerFrame
        self.dockWidth = dockWidth
    }
}

public enum ShellSplitLayoutPlanner {
    /// Where a page that covers the panes stands (the Battle Report): everything under the header, out to the window's edges. The page keeps its own
    /// margin inside it, so it takes none of the terminal's insets, which leave room for Ghostty's own padding.
    public static func pageFrame(size: ShellSplitSize, metrics: ShellSplitLayoutMetrics) -> ShellSplitRect {
        pointAligned(ShellSplitRect(x: 0, y: 0, width: size.width, height: max(0, size.height - metrics.sideCardInset - metrics.headerHeight)))
    }

    public static func layout(
        size: ShellSplitSize,
        metrics: ShellSplitLayoutMetrics,
        trackerVisible: Bool,
        dockVisible: Bool,
        preferredDockFraction: Double?,
        dockWidthMode: RightDockWidthMode
    ) -> ShellSplitLayout? {
        guard size.width > 0 else {
            return nil
        }

        let availableWidth = max(0, size.width - sideCardHorizontalInsets(
            metrics: metrics,
            trackerVisible: trackerVisible,
            dockVisible: dockVisible
        ))
        let trackerWidth = trackerVisible ? min(metrics.trackerMaxWidth, availableWidth) : 0
        let dockWidth = dockVisible
            ? DockWidthPreference.clampedWidth(
                proposedDockWidth(
                    preferredDockFraction: preferredDockFraction,
                    dockWidthMode: dockWidthMode,
                    windowWidth: size.width
                ),
                availableWidth: availableWidth,
                trackerWidth: trackerWidth
            )
            : 0
        let terminalWidth = max(0, availableWidth - trackerWidth - dockWidth)

        // NSView frames are non-flipped (y=0 is the window's bottom edge, so a rect's `y` is its
        // BOTTOM edge, and only `height` controls where its top edge lands). The tracker and the
        // dock reach the full window height via `sideCardInset` top and bottom. The header sits at
        // the side cards' top, and the terminal fills the column under it, `terminalVerticalInset`
        // from the header and from the window's bottom edge.
        let headerY = size.height - metrics.sideCardInset - metrics.headerHeight
        let paneAreaY = metrics.terminalVerticalInset
        let paneAreaHeight = max(0, size.height - metrics.terminalReservedHeight)
        let sideCardY = metrics.sideCardInset
        let sideCardHeight = max(0, size.height - (metrics.sideCardInset * 2))
        var x = 0.0
        let trackerFrame: ShellSplitRect
        let firstDividerFrame: ShellSplitRect
        if trackerVisible {
            trackerFrame = ShellSplitRect(
                x: metrics.trackerLeadingInset,
                y: sideCardY,
                width: trackerWidth,
                height: sideCardHeight
            )
            x = trackerFrame.maxX + metrics.trackerTrailingGap
            firstDividerFrame = ShellSplitRect(x: trackerFrame.maxX, y: sideCardY, width: 0, height: sideCardHeight)
        } else {
            trackerFrame = ShellSplitRect(x: 0, y: sideCardY, width: 0, height: sideCardHeight)
            firstDividerFrame = ShellSplitRect(x: 0, y: 0, width: 0, height: 0)
        }

        let terminalFrame = ShellSplitRect(x: x, y: paneAreaY, width: terminalWidth, height: paneAreaHeight)
        x += terminalWidth

        let headerMinX = trackerVisible ? trackerFrame.maxX + metrics.headerTrackerGap : metrics.sideCardInset
        let headerMaxX: Double
        let secondDividerFrame: ShellSplitRect
        let dockFrame: ShellSplitRect
        if dockVisible {
            // `terminalToDockGap` is 0 (flush) whenever Ghostty's own padding already reaches
            // `G` on its own; `sideCardInset` only guards the dock's outer (window-facing) edge.
            let dockCardMinX = x + metrics.terminalToDockGap
            headerMaxX = dockCardMinX - metrics.sideCardInset
            secondDividerFrame = ShellSplitRect(
                x: dockCardMinX - (metrics.dockDividerHitWidth / 2),
                y: sideCardY,
                width: metrics.dockDividerHitWidth,
                height: sideCardHeight
            )
            dockFrame = ShellSplitRect(
                x: dockCardMinX,
                y: sideCardY,
                width: dockWidth,
                height: sideCardHeight
            )
        } else {
            headerMaxX = size.width - metrics.sideCardInset
            secondDividerFrame = ShellSplitRect(x: size.width, y: sideCardY, width: 0, height: sideCardHeight)
            dockFrame = ShellSplitRect(x: size.width, y: sideCardY, width: 0, height: sideCardHeight)
        }

        let headerFrame = ShellSplitRect(x: headerMinX, y: headerY, width: max(0, headerMaxX - headerMinX), height: metrics.headerHeight)

        return ShellSplitLayout(
            trackerFrame: pointAligned(trackerFrame),
            headerFrame: pointAligned(headerFrame),
            terminalFrame: pointAligned(terminalFrame),
            dockFrame: pointAligned(dockFrame),
            firstDividerFrame: pointAligned(firstDividerFrame),
            secondDividerFrame: pointAligned(secondDividerFrame),
            dockWidth: pointAligned(dockWidth)
        )
    }

    /// The viewer's share of the window after a drag or a widen/narrow step of `deltaX` (positive narrows),
    /// clamped as the layout clamps it.
    public static func resizedDockFraction(
        startWidth: Double,
        deltaX: Double,
        windowWidth: Double,
        metrics: ShellSplitLayoutMetrics,
        trackerVisible: Bool,
        dockVisible: Bool
    ) -> Double? {
        guard dockVisible, windowWidth > 0 else {
            return nil
        }
        let availableWidth = max(0, windowWidth - sideCardHorizontalInsets(
            metrics: metrics,
            trackerVisible: trackerVisible,
            dockVisible: dockVisible
        ))
        let trackerWidth = trackerVisible ? min(metrics.trackerMaxWidth, availableWidth) : 0
        let width = DockWidthPreference.clampedWidth(
            max(startWidth - deltaX, DockWidthPreference.panelWidth),
            availableWidth: availableWidth,
            trackerWidth: trackerWidth
        )
        return width / windowWidth
    }

    private static func sideCardHorizontalInsets(
        metrics: ShellSplitLayoutMetrics,
        trackerVisible: Bool,
        dockVisible: Bool
    ) -> Double {
        let trackerInsets = trackerVisible ? metrics.trackerLeadingInset + metrics.trackerTrailingGap : 0
        // `terminalToDockGap` reserves the terminal's own trailing inset either way — against the
        // dock's inner edge when visible, or the window's trailing edge when it's hidden.
        // `sideCardInset` additionally guards the dock's outer (window-facing) edge, only when visible.
        let dockInsets = (dockVisible ? metrics.sideCardInset : 0) + metrics.terminalToDockGap
        return trackerInsets + dockInsets
    }

    private static func proposedDockWidth(
        preferredDockFraction: Double?,
        dockWidthMode: RightDockWidthMode,
        windowWidth: Double
    ) -> Double {
        switch dockWidthMode {
        case .standard:
            return DockWidthPreference.viewerWidth(fraction: preferredDockFraction, windowWidth: windowWidth)
        case .panel:
            return DockWidthPreference.panelWidth
        }
    }

    private static func pointAligned(_ rect: ShellSplitRect) -> ShellSplitRect {
        ShellSplitRect(
            x: pointAligned(rect.x),
            y: pointAligned(rect.y),
            width: pointAligned(rect.width),
            height: pointAligned(rect.height)
        )
    }

    private static func pointAligned(_ value: Double) -> Double {
        value.rounded()
    }
}
