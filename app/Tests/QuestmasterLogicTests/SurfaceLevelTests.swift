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
        // Where the ladder has the rungs, each piece has a rung of its own.
        for level in [SurfaceLevel.onWindow, .onPanel, .onItem] {
            expect(Set(pieces.map { level.rung($0) }).count == pieces.count, "the three pieces keep distinct rungs (rung \(level.rungs))")
        }
        // The chosen rungs are the nearest the ladder allows to the window's steps: on the lit card a pill is an item fill, the hairline and the rule `lineSoftSubtle`, the dot `line`.
        expect(SurfaceLevel.onPanel.rung(.panel) == .item && SurfaceLevel.onPanel.rung(.lineSoftSubtle) == .lineSoftSubtle && SurfaceLevel.onPanel.rung(.line) == .line, "the lit card's pieces")
        // A line is never as far above its surface as #847's control border on the highlight (+65 against the window's +32).
        expect(highlight.rung(.lineSoftSubtle) != .controlBorder, "a rule on the highlight fill is not the control border")
        expect(Set(pieces.map { highlight.rung($0) }).count == 2, "above `lineSoftSubtle` the ladder has two rungs for three pieces, so two share one")
        expect(highlight.rung(.panel) == .line && highlight.rung(.line) == .controlBorder, "the pill's fill is the line rung there and the dot the control border")
        expect(SurfaceLevel.onPanel.rung(.item) == .item && SurfaceLevel.onPanel.rung(.controlBorder) == .controlBorder, "a rung that is not a piece stays")
    }

    private static func aFillRaisesTheSurfaceItIsDrawnOn() {
        expect(SurfaceLevel.onWindow.under(fill: nil) == .onWindow && SurfaceLevel.onPanel.under(fill: nil) == .onPanel, "no fill leaves the surface as it is")
        expect(SurfaceLevel.onPanel.under(fill: .item) == .onItem && SurfaceLevel.onWindow.under(fill: .item) == .onItem, "an item fill is the item level")
        expect(SurfaceLevel.onItem.under(fill: .well) == .onItem, "a lower fill never lowers the surface")
        expect(SurfaceLevel(rungs: -3) == .onWindow, "a level is never below the window")
    }

    private static func theHighlightIsOneFillOnEveryCardAndNoOutlineLifts() {
        let fill = DashboardLook.highlightFill
        // The highlight is a fill, one colour on the window and on a lit card, not stepped by the surface.
        expect(fill.rawValue == SurfaceRung.lineSoftSubtle.hex, "the highlight is the rung above `item`")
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
