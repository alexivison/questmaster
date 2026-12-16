import Foundation
import QuestmasterCore

struct SurfaceLevelTests {
    static func run() {
        theLadderRisesFromTheWindowToTheTopBorder()
        contentStepsUpWithItsSurface()
        aFillRaisesTheSurfaceItIsDrawnOn()
        anOutlineStaysVisibleOnARaisedSurface()
        print("SurfaceLevelTests: all tests passed")
    }

    private static func theLadderRisesFromTheWindowToTheTopBorder() {
        let hexes = SurfaceRung.allCases.map(\.hex)
        expect(hexes.first == ThemePalette.window && hexes[1] == ThemePalette.panel, "the ladder starts at the window, then the panel")
        expect(hexes.last == StateColor.controlBorder.rawValue, "the ladder ends at the control border")
        let luminances = SurfaceRung.allCases.map { StateColor(rawValue: $0.hex)?.luminance }
        let known = luminances.compactMap { $0 }
        expect(known == known.sorted() && Set(known).count == known.count, "every rung with a state colour is lighter than the one below")
    }

    private static func contentStepsUpWithItsSurface() {
        expect(SurfaceLevel.onWindow.lifting(.panel) == .panel && SurfaceLevel.onWindow.lifting(.lineSoftSubtle) == .lineSoftSubtle, "the window moves nothing")
        expect(SurfaceLevel.onPanel.lifting(.panel) == .item, "a panel fill on the panel is the item rung")
        expect(SurfaceLevel.onPanel.lifting(.lineSoftSubtle) == .line, "a soft border on the panel is the line rung")
        expect(SurfaceLevel.onPanel.lifting(.window) == .panel, "a recessed well on the panel is the panel rung")
        expect(SurfaceLevel.onItem.lifting(.panel) == .lineSoftSubtle && SurfaceLevel.onItem.lifting(.lineSoftSubtle) == .controlBorder, "two levels up moves two rungs")
        expect(SurfaceLevel.onItem.lifting(.controlBorder) == .controlBorder && SurfaceLevel.onPanel.lifting(.line) == .controlBorder, "the top rung holds")
        // The hierarchy between two parts survives while both have room above them.
        for level in [SurfaceLevel.onWindow, .onPanel] {
            expect(level.lifting(.panel).rawValue < level.lifting(.lineSoftSubtle).rawValue, "a pill's fill stays under its border at every level")
        }
        // A piece never reads as the surface it sits on: its fill is above the surface at every level.
        for level in [SurfaceLevel.onWindow, .onPanel, .onItem] {
            expect(level.lifting(.panel).rawValue > level.rungs, "a raised pill's fill stands above the surface it is on")
        }
    }

    private static func aFillRaisesTheSurfaceItIsDrawnOn() {
        expect(SurfaceLevel.onWindow.under(fill: nil) == .onWindow && SurfaceLevel.onPanel.under(fill: nil) == .onPanel, "no fill leaves the surface as it is")
        expect(SurfaceLevel.onPanel.under(fill: .item) == .onItem && SurfaceLevel.onWindow.under(fill: .item) == .onItem, "an item fill is the item level")
        expect(SurfaceLevel.onItem.under(fill: .well) == .onItem, "a lower fill never lowers the surface")
        expect(SurfaceLevel(rungs: -3) == .onWindow, "a level is never below the window")
    }

    private static func anOutlineStaysVisibleOnARaisedSurface() {
        expect(RowLook.hovered.onSurface(.onWindow) == .hovered, "on the window the hover outline is the plain `line`")
        for level in [SurfaceLevel.onPanel, .onItem] {
            let look = RowLook.hovered.onSurface(level)
            expect(look.outline == .controlBorder, "the hover outline on a raised surface is controlBorder")
            expect(look.outline?.luminance ?? 0 > StateColor.line.luminance, "the lifted outline is brighter than the card's own `line` border")
            expect(look.fill == nil && look.text == RowLook.hovered.text, "lifting an outline leaves fill and text alone")
        }
        expect(RowLook.shownCursor.onSurface(.onItem).outline == .controlBorder && RowLook.shownCursor.onSurface(.onItem).fill == .item, "the shown row's cursor keeps its fill and lifts its outline")
        expect(RowLook.rest.onSurface(.onPanel).hoverOutline == .controlBorder, "a resting row's pointer outline lifts too")
        expect(RowLook.rest.onSurface(.onPanel).underPointer(true).outline == .controlBorder, "a resting row under the pointer on a raised surface is outlined in controlBorder")
        expect(RowLook.rest.onSurface(.onPanel).outline == nil, "a resting row shows no outline on any surface")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("SurfaceLevelTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
