import Foundation
import QuestmasterCore

struct SurfaceLevelTests {
    static func run() {
        theLadderRisesFromTheWindowToTheTopBorder()
        contentStepsUpWithItsSurface()
        aFillRaisesTheSurfaceItIsDrawnOn()
        theShownRowWearsTheFillAndHoverAndCursorOnlyTheOutline()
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
        let highlight = SurfaceLevel(rungs: SurfaceRung.lineSoftSubtle.rawValue)
        let pieces: [SurfaceRung] = [.panel, .lineSoftSubtle, .line]
        for rung in SurfaceRung.allCases {
            expect(SurfaceLevel.onWindow.rung(rung) == rung, "the window moves nothing (\(rung))")
        }
        for level in [SurfaceLevel.onWindow, .onPanel, .onItem, highlight] {
            expect(level.rung(.window) == level.background, "a well or a disc is the surface's own colour (rung \(level.rungs))")
            let chosen = pieces.map { level.rung($0) }
            expect(chosen.allSatisfy { $0.rawValue > level.rungs }, "every piece stands above the surface (rung \(level.rungs))")
            expect(chosen == chosen.sorted { $0.rawValue < $1.rawValue }, "the pieces keep their order: pill fill, hairline and rule, dot (rung \(level.rungs))")
        }
        // Each piece has a rung of its own on every surface (the palette's `lineStrong`, `lineStronger` and `lineStrongest` are the rungs that make room).
        for level in [SurfaceLevel.onWindow, .onPanel, .onItem, highlight] {
            expect(Set(pieces.map { level.rung($0) }).count == pieces.count, "the three pieces keep distinct rungs (rung \(level.rungs))")
        }
        // The chosen rungs are the nearest the ladder has to the window's steps (+9, +32, +46 in lightness): each stays within a few units of its step on every surface.
        let steps = pieces.map { $0.lightness - SurfaceRung.window.lightness }
        for level in [SurfaceLevel.onPanel, .onItem, highlight] {
            for (rung, step) in zip(pieces, steps) {
                let here = level.rung(rung).lightness - level.background.lightness
                expect(abs(here - step) <= 6, "a piece keeps its step above the surface (\(rung) on rung \(level.rungs): \(here) against \(step))")
            }
        }
        expect(SurfaceLevel.onPanel.rung(.panel) == .item && SurfaceLevel.onPanel.rung(.lineSoftSubtle) == .line && SurfaceLevel.onPanel.rung(.line) == .lineStrong, "the lit card's pieces")
        expect(highlight.rung(.panel) == .line && highlight.rung(.lineSoftSubtle) == .lineStronger && highlight.rung(.line) == .lineStrongest, "the highlighted row's pieces")
        expect(SurfaceLevel.onPanel.rung(.item) == .item && SurfaceLevel.onPanel.rung(.controlBorder) == .controlBorder, "a rung that is not a piece stays")
    }

    private static func aFillRaisesTheSurfaceItIsDrawnOn() {
        expect(SurfaceLevel.onWindow.under(fill: nil) == .onWindow && SurfaceLevel.onPanel.under(fill: nil) == .onPanel, "no fill leaves the surface as it is")
        expect(SurfaceLevel.onPanel.under(fill: .item) == .onItem && SurfaceLevel.onWindow.under(fill: .item) == .onItem, "an item fill is the item level")
        expect(SurfaceLevel.onItem.under(fill: .well) == .onItem, "a lower fill never lowers the surface")
        expect(SurfaceLevel(rungs: -3) == .onWindow, "a level is never below the window")
    }

    private static func theShownRowWearsTheFillAndHoverAndCursorOnlyTheOutline() {
        let fill = DashboardLook.highlightFill
        // The shown row's highlight is a fill, one colour on the window and on a lit card, not stepped by the surface.
        expect(fill.rawValue == SurfaceRung.lineSoftSubtle.hex, "the highlight is the rung above `item`")
        for lit in [false, true] {
            let level = DashboardLook.groupSurface(isLit: lit)
            expect(DashboardLook.row(isCursor: false, isShown: true, areaFocused: true).fill == fill, "the shown row wears the one fill (lit: \(lit), level \(level.rungs))")
            expect(DashboardLook.row(isCursor: true, isShown: false, areaFocused: true).fill == nil, "the cursor row wears no fill (lit: \(lit))")
            expect(DashboardLook.row(isCursor: false, isShown: false, areaFocused: true).underPointer(true).fill == nil, "nor does the row under the pointer (lit: \(lit))")
            expect(DashboardLook.row(isCursor: true, isShown: true, areaFocused: true).fill == fill, "a shown row under the cursor keeps the fill (lit: \(lit))")
            for look in [DashboardLook.row(isCursor: true, isShown: false, areaFocused: true), DashboardLook.row(isCursor: false, isShown: false, areaFocused: true).underPointer(true)] {
                expect(DashboardLook.rowSurface(group: DashboardLook.groupSurface(isLit: lit), look: look) == DashboardLook.groupSurface(isLit: lit), "a cursor or hovered row's content stays on its card's surface (lit: \(lit))")
            }
        }
        // Its outline is the shared one at every level: nothing lifts it.
        expect(DashboardLook.row(isCursor: true, isShown: false, areaFocused: true).outline == .controlBorder, "the cursor's outline is the shared `controlBorder`")
        expect(DashboardLook.row(isCursor: false, isShown: false, areaFocused: true).underPointer(true).outline == .controlBorder, "so is the pointer's")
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
