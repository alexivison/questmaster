import Foundation
import QuestmasterCore

struct SurfaceLevelTests {
    static func run() {
        theLadderRisesFromTheWindowToTheTopBorder()
        contentStepsUpWithItsSurface()
        aFillRaisesTheSurfaceItIsDrawnOn()
        theHighlightIsOneFillOnEveryCardAndNoOutlineLifts()
        print("SurfaceLevelTests: all tests passed")
    }

    private static func theLadderRisesFromTheWindowToTheTopBorder() {
        let hexes = SurfaceRung.allCases.map(\.hex)
        expect(hexes.first == ThemePalette.window && hexes[1] == ThemePalette.panel, "the ladder starts at the window, then the panel")
        expect(hexes.last == StateColor.controlBorder.rawValue, "the ladder ends at the control border")
        let luminances = SurfaceRung.allCases.map { StateColor(rawValue: $0.hex)?.luminance }
        let known = luminances.compactMap { $0 }
        expect(known == known.sorted() && Set(known).count == known.count, "every rung with a state colour is lighter than the one below")
        let lightnesses = SurfaceRung.allCases.map(\.lightness)
        expect(lightnesses == lightnesses.sorted() && Set(lightnesses).count == lightnesses.count, "and so is every rung by its measured lightness")
    }

    private static func contentStepsUpWithItsSurface() {
        let all = SurfaceRung.allCases
        for rung in all {
            expect(SurfaceLevel.onWindow.fillRung(rung) == rung && SurfaceLevel.onWindow.lineRung(rung) == rung, "the window moves nothing (\(rung))")
        }
        // Fills keep the nearest step above the surface.
        expect(SurfaceLevel.onPanel.fillRung(.window) == .panel, "a recessed well on the panel is the panel rung")
        expect(SurfaceLevel.onPanel.fillRung(.panel) == .item, "a pill's fill on the panel is the item rung")
        expect(SurfaceLevel.onItem.fillRung(.panel) == .lineSoftSubtle, "a pill's fill on an item fill is the next rung up")
        // Lines are never further above the surface than on the window, and keep the highest rung that fits.
        expect(SurfaceLevel.onPanel.lineRung(.lineSoftSubtle) == .lineSoftSubtle, "a hairline on the panel stays: the next rung would stand further above it than on the window")
        expect(SurfaceLevel.onPanel.lineRung(.line) == .line, "a dot on the panel stays")
        let highlight = SurfaceLevel(rungs: SurfaceRung.lineSoftSubtle.rawValue)
        expect(highlight.lineRung(.lineSoftSubtle) == .line, "a hairline on the highlight fill is the line rung, not the control border's far brighter one")
        expect(highlight.lineRung(.line) == .line, "a dot on the highlight fill is the line rung")
        expect(highlight.fillRung(.panel) == .line && highlight.fillRung(.window) == .lineSoftSubtle, "a pill's fill stands off the highlight and a disc is the highlight's own colour")
        for level in [SurfaceLevel.onWindow, .onPanel, .onItem, highlight] {
            for rung in all {
                let lineStep = level.lineRung(rung).lightness - level.background.lightness
                let windowStep = rung.lightness - SurfaceRung.window.lightness
                expect(lineStep <= windowStep + 0.001 && lineStep >= 0, "a line is never further above its surface than on the window (\(rung) on rung \(level.rungs))")
            }
            // A piece never reads as the surface it sits on, bar the recessed one (a well and a disc are the surface's own colour by design).
            expect(level.fillRung(.panel).rawValue > level.rungs, "a raised pill's fill stands above the surface it is on (rung \(level.rungs))")
            expect(level.fillRung(.window) == level.background, "a well is the surface's own colour")
        }
    }

    private static func aFillRaisesTheSurfaceItIsDrawnOn() {
        expect(SurfaceLevel.onWindow.under(fill: nil) == .onWindow && SurfaceLevel.onPanel.under(fill: nil) == .onPanel, "no fill leaves the surface as it is")
        expect(SurfaceLevel.onPanel.under(fill: .item) == .onItem && SurfaceLevel.onWindow.under(fill: .item) == .onItem, "an item fill is the item level")
        expect(SurfaceLevel.onItem.under(fill: .well) == .onItem, "a lower fill never lowers the surface")
        expect(SurfaceLevel(rungs: -3) == .onWindow, "a level is never below the window")
    }

    private static func theHighlightIsOneFillOnEveryCardAndNoOutlineLifts() {
        let fill = DashboardLook.highlightFill
        // The highlight is a fill, one colour on the window and on a lit card: the lit card's `item` fill (one step up from it on the window), not stepped again.
        expect(StateColor(rawValue: SurfaceLevel.onPanel.fillRung(.item).hex) == fill, "the highlight is an `item` fill raised to the lit card")
        for lit in [false, true] {
            let level = DashboardLook.groupSurface(isLit: lit)
            expect(DashboardLook.row(isCursor: false, isShown: true, areaFocused: true).fill == fill, "the shown row wears the one fill (lit: \(lit), level \(level.rungs))")
            expect(DashboardLook.row(isCursor: true, isShown: false, areaFocused: true).fill == fill, "so does the cursor row (lit: \(lit))")
            expect(DashboardLook.row(isCursor: false, isShown: false, areaFocused: true).underPointer(true).fill == fill, "and the row under the pointer (lit: \(lit))")
        }
        // Its outline is the shared one at every level: nothing lifts it.
        expect(DashboardLook.row(isCursor: true, isShown: false, areaFocused: true).outline == .line, "the cursor's outline is the shared `line`")
        expect(DashboardLook.row(isCursor: false, isShown: false, areaFocused: true).underPointer(true).outline == .line, "so is the pointer's")
        expect(DashboardLook.groupSurface(isLit: true) == .onPanel && DashboardLook.groupSurface(isLit: false) == .onWindow, "a card is on the panel while lit, else on the window")
        // Content on a highlighted row stands on the fill's rung, whatever its card.
        for lit in [false, true] {
            let row = DashboardLook.rowSurface(group: DashboardLook.groupSurface(isLit: lit), look: RowLook.highlighted.filled(fill))
            expect(row.rungs == SurfaceRung.lineSoftSubtle.rawValue, "a highlighted row is on the fill's rung whatever its card (lit: \(lit))")
        }
        expect(DashboardLook.rowSurface(group: .onPanel, look: .rest) == .onPanel, "a row with no fill is on its card")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("SurfaceLevelTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
