import Foundation
import QuestmasterCore
import Testing

struct ShellSplitLayoutTests {
    private static let metrics = ShellSplitLayoutMetrics(
        sideCardInset: 8,
        dockDividerHitWidth: 7,
        trackerMaxWidth: 300,
        trackerLeadingInset: 10,
        trackerTrailingGap: 0
    )

    @Test static func canonicalLayoutMatchesAppKitFrames() throws {
        let layout = try requireLayout(
            size: ShellSplitSize(width: 1520, height: 900),
            trackerVisible: true,
            dockVisible: true,
            preferredDockFraction: 641.0 / 1520,
            dockWidthMode: .standard
        )

        expect(layout.trackerFrame == ShellSplitRect(x: 10, y: 8, width: 300, height: 884), "tracker frame mismatch")
        expect(layout.terminalFrame == ShellSplitRect(x: 310, y: 0, width: 561, height: 892), "terminal frame mismatch")
        expect(layout.dockFrame == ShellSplitRect(x: 871, y: 8, width: 641, height: 884), "dock frame mismatch")
        expect(layout.secondDividerFrame == ShellSplitRect(x: 868, y: 8, width: 7, height: 884), "dock divider frame mismatch")
    }

    @Test static func hiddenDockGivesTerminalRemainingWidth() throws {
        let layout = try requireLayout(
            size: ShellSplitSize(width: 1520, height: 900),
            trackerVisible: true,
            dockVisible: false,
            preferredDockFraction: 640.0 / 1520,
            dockWidthMode: .standard
        )

        expect(layout.trackerFrame == ShellSplitRect(x: 10, y: 8, width: 300, height: 884), "hidden-dock tracker mismatch")
        expect(layout.terminalFrame == ShellSplitRect(x: 310, y: 0, width: 1210, height: 892), "hidden-dock terminal mismatch")
        expect(layout.dockFrame == ShellSplitRect(x: 1520, y: 8, width: 0, height: 884), "hidden dock frame mismatch")
        expect(layout.secondDividerFrame == ShellSplitRect(x: 1520, y: 8, width: 0, height: 884), "hidden divider mismatch")
    }

    @Test static func hiddenTrackerKeepsTerminalAtWindowEdge() throws {
        let layout = try requireLayout(
            size: ShellSplitSize(width: 1520, height: 900),
            trackerVisible: false,
            dockVisible: true,
            preferredDockFraction: nil,
            dockWidthMode: .standard
        )

        expect(layout.trackerFrame == ShellSplitRect(x: 0, y: 8, width: 0, height: 884), "hidden tracker frame mismatch")
        expect(layout.terminalFrame == ShellSplitRect(x: 0, y: 0, width: 872, height: 892), "hidden-tracker terminal mismatch")
        expect(layout.dockFrame == ShellSplitRect(x: 872, y: 8, width: 640, height: 884), "a viewer at 30% of a small window should keep the panels' width")
    }

    @Test static func panelDockUsesThePanelWidth() throws {
        let layout = try requireLayout(
            size: ShellSplitSize(width: 1520, height: 900),
            trackerVisible: true,
            dockVisible: true,
            preferredDockFraction: 0.6,
            dockWidthMode: .panel
        )

        expect(layout.dockWidth == DockWidthPreference.panelWidth, "a panel dock should ignore the preferred share, got \(layout.dockWidth)")
        expect(layout.terminalFrame.width == 562, "panel dock terminal width mismatch")
    }

    @Test static func panelDockKeepsTheMinimumTerminalWidth() throws {
        let layout = try requireLayout(
            size: ShellSplitSize(width: 1000, height: 900),
            trackerVisible: true,
            dockVisible: true,
            preferredDockFraction: nil,
            dockWidthMode: .panel
        )

        expect(layout.dockWidth < DockWidthPreference.minWidth, "a narrow window should clamp the panel dock below its floor, got \(layout.dockWidth)")
        expect(layout.terminalFrame.width == DockWidthPreference.minTerminalWidth, "a narrow window should keep the terminal at its minimum, got \(layout.terminalFrame.width)")
    }

    @Test static func panelsKeepTheirWidthAndTheViewerIsAShareOfTheWindow() {
        func dockWidth(windowWidth: Double, fraction: Double?, mode: RightDockWidthMode) throws -> Double {
            try requireLayout(
                size: ShellSplitSize(width: windowWidth, height: 900),
                trackerVisible: true,
                dockVisible: true,
                preferredDockFraction: fraction,
                dockWidthMode: mode
            ).dockWidth
        }

        expect(try dockWidth(windowWidth: 3000, fraction: nil, mode: .panel) == 640, "panels should not grow with the window")
        expect(try dockWidth(windowWidth: 3000, fraction: nil, mode: .standard) == 900, "the viewer should take 30% until resized")
        expect(try dockWidth(windowWidth: 3000, fraction: 0.4, mode: .standard) == 1200, "the viewer should take the user's share")
        expect(try dockWidth(windowWidth: 1500, fraction: nil, mode: .panel) == 640, "panels should not shrink while the terminal has room")
        expect(try dockWidth(windowWidth: 3000, fraction: 0.1, mode: .standard) == 640, "the viewer should never be narrower than the panels")
    }

    @Test static func dockResizeClampsFromDragDelta() {
        func resized(startWidth: Double, deltaX: Double, dockVisible: Bool = true) -> Double? {
            ShellSplitLayoutPlanner.resizedDockFraction(
                startWidth: startWidth,
                deltaX: deltaX,
                windowWidth: 1520,
                metrics: metrics,
                trackerVisible: true,
                dockVisible: dockVisible
            )
        }

        expect(resized(startWidth: 800, deltaX: 80) == 720.0 / 1520, "positive delta should narrow the dock")
        expect(resized(startWidth: 641, deltaX: -1000) == 842.0 / 1520, "negative delta should clamp to the max dock width")
        expect(resized(startWidth: 641, deltaX: 400) == 640.0 / 1520, "the viewer should not narrow past the panels")
        expect(resized(startWidth: 641, deltaX: 80, dockVisible: false) == nil, "a hidden dock has no share to resize")
    }

    @Test static func zeroWidthDoesNotProduceLayout() {
        let layout = ShellSplitLayoutPlanner.layout(
            size: ShellSplitSize(width: 0, height: 900),
            metrics: metrics,
            trackerVisible: true,
            dockVisible: true,
            preferredDockFraction: nil,
            dockWidthMode: .standard
        )
        expect(layout == nil, "zero-width split should not produce a layout")
    }

    /// The header spans the terminal column, `sideCardInset` from the window's top edge (level with
    /// the tracker and the dock) and from the dock or the window's edges, and `headerTrackerGap`
    /// past the tracker column. The terminal fills the column under it, `terminalVerticalInset`
    /// from the header and from the window's bottom edge; the tracker and dock keep the full height.
    /// Frames are non-flipped: `y` is a rect's BOTTOM edge.
    @Test static func headerSitsLevelWithTheSideCardsOverTheTerminal() throws {
        let metricsWithHeader = ShellSplitLayoutMetrics(
            sideCardInset: 20,
            dockDividerHitWidth: 10,
            trackerMaxWidth: 300,
            trackerLeadingInset: 0,
            trackerTrailingGap: 8,
            terminalToDockGap: 10,
            terminalVerticalInset: 10,
            headerHeight: 50,
            headerTrackerGap: 18
        )
        func layout(trackerVisible: Bool, dockVisible: Bool) throws -> ShellSplitLayout {
            guard let layout = ShellSplitLayoutPlanner.layout(
                size: ShellSplitSize(width: 1520, height: 900),
                metrics: metricsWithHeader,
                trackerVisible: trackerVisible,
                dockVisible: dockVisible,
                preferredDockFraction: 640.0 / 1520,
                dockWidthMode: .standard
            ) else {
                throw TestFailure("expected layout")
            }
            return layout
        }

        let both = try layout(trackerVisible: true, dockVisible: true)
        expect(both.headerFrame == ShellSplitRect(x: 318, y: 830, width: 522, height: 50), "header should span the terminal column, got \(both.headerFrame)")
        expect(both.headerFrame.maxY == both.trackerFrame.maxY && both.headerFrame.maxY == both.dockFrame.maxY, "header's top should be level with the tracker's and the dock's")
        expect(both.dockFrame.x - both.headerFrame.maxX == 20, "header should stop sideCardInset short of the dock, got \(both.dockFrame.x - both.headerFrame.maxX)")
        expect(both.terminalFrame == ShellSplitRect(x: 308, y: 10, width: 542, height: 810), "terminal should fill the column under the header, got \(both.terminalFrame)")
        expect(both.headerFrame.y - both.terminalFrame.maxY == 10, "terminal's top should sit terminalVerticalInset under the header")
        expect(both.trackerFrame == ShellSplitRect(x: 0, y: 20, width: 300, height: 860), "tracker should keep the full height, got \(both.trackerFrame)")

        let trackerHidden = try layout(trackerVisible: false, dockVisible: true)
        expect(trackerHidden.headerFrame.x == 20, "with the tracker hidden the header sits sideCardInset from the window's edge, got \(trackerHidden.headerFrame.x)")
        expect(trackerHidden.headerFrame.maxX == trackerHidden.dockFrame.x - 20, "header should still stop short of the dock")

        let dockHidden = try layout(trackerVisible: true, dockVisible: false)
        expect(dockHidden.headerFrame.maxX == 1500, "with the dock hidden the header stops sideCardInset short of the window's edge, got \(dockHidden.headerFrame.maxX)")
    }

    /// A page over the panes reaches the window's edges and the header, whatever the terminal's insets are: with its own margin of
    /// `sideCardInset` it stands as far from the window's bottom and side edges as the tracker, the dock and the header do.
    @Test static func aPageTakesNoneOfTheTerminalsInsets() {
        func frame(terminalInset: Double) -> ShellSplitRect {
            ShellSplitLayoutPlanner.pageFrame(
                size: ShellSplitSize(width: 1520, height: 900),
                metrics: ShellSplitLayoutMetrics(
                    sideCardInset: 20,
                    dockDividerHitWidth: 10,
                    trackerMaxWidth: 300,
                    trackerLeadingInset: 0,
                    trackerTrailingGap: 8,
                    terminalToDockGap: terminalInset,
                    terminalVerticalInset: terminalInset,
                    headerHeight: 50
                )
            )
        }
        expect(frame(terminalInset: 10) == ShellSplitRect(x: 0, y: 0, width: 1520, height: 830), "page should fill the window under the header, got \(frame(terminalInset: 10))")
        expect(frame(terminalInset: 0) == frame(terminalInset: 10), "the terminal's insets should not move the page")
    }

    /// A nonzero `terminalToDockGap` (the G=20/padding=10 case) should shrink the terminal and
    /// open a gap before the dock, while leaving the dock's own position/width — and so its outer
    /// margin from the window's right edge — exactly as it was with no gap at all.
    @Test static func terminalToDockGapInsetsTheDockWithoutMovingItsOuterEdge() {
        let metricsWithGap = ShellSplitLayoutMetrics(
            sideCardInset: 8,
            dockDividerHitWidth: 7,
            trackerMaxWidth: 300,
            trackerLeadingInset: 10,
            trackerTrailingGap: 0,
            terminalToDockGap: 10
        )
        guard let layout = ShellSplitLayoutPlanner.layout(
            size: ShellSplitSize(width: 1520, height: 900),
            metrics: metricsWithGap,
            trackerVisible: true,
            dockVisible: true,
            preferredDockFraction: 641.0 / 1520,
            dockWidthMode: .standard
        ) else {
            return fail("expected layout")
        }

        expect(layout.terminalFrame.width == 551, "terminal should shrink by the gap, got \(layout.terminalFrame.width)")
        expect(layout.dockFrame == ShellSplitRect(x: 871, y: 8, width: 641, height: 884), "dock should keep its no-gap position, got \(layout.dockFrame)")
        expect(layout.secondDividerFrame.x == 868, "divider should keep its no-gap position, got \(layout.secondDividerFrame.x)")
        expect(layout.terminalFrame.maxX + 10 == layout.dockFrame.x, "the gap should sit exactly between the terminal and the dock, got terminal maxX \(layout.terminalFrame.maxX) vs dock x \(layout.dockFrame.x)")
    }

    /// With the dock hidden, `terminalToDockGap` reserves the same gap at the window's trailing
    /// edge instead of before the dock.
    @Test static func terminalToDockGapInsetsTheWindowEdgeWhenDockIsHidden() {
        let metricsWithGap = ShellSplitLayoutMetrics(
            sideCardInset: 8,
            dockDividerHitWidth: 7,
            trackerMaxWidth: 300,
            trackerLeadingInset: 10,
            trackerTrailingGap: 0,
            terminalToDockGap: 10
        )
        guard let layout = ShellSplitLayoutPlanner.layout(
            size: ShellSplitSize(width: 1520, height: 900),
            metrics: metricsWithGap,
            trackerVisible: true,
            dockVisible: false,
            preferredDockFraction: nil,
            dockWidthMode: .standard
        ) else {
            return fail("expected layout")
        }

        expect(layout.terminalFrame.maxX == 1510, "terminal should stop 10pt short of the window edge, got \(layout.terminalFrame.maxX)")
    }

    private static func requireLayout(
        size: ShellSplitSize,
        trackerVisible: Bool,
        dockVisible: Bool,
        preferredDockFraction: Double?,
        dockWidthMode: RightDockWidthMode
    ) throws -> ShellSplitLayout {
        guard let layout = ShellSplitLayoutPlanner.layout(
            size: size,
            metrics: metrics,
            trackerVisible: trackerVisible,
            dockVisible: dockVisible,
            preferredDockFraction: preferredDockFraction,
            dockWidthMode: dockWidthMode
        ) else {
            throw TestFailure("expected layout")
        }
        return layout
    }
}
