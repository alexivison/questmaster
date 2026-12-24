import Foundation
import QuestmasterCore
import Testing

struct TrackerTagLayoutTests {
    /// The bundled classes' idle art, as their `animation.json` and first frame give it: every canvas has two clear rows above
    /// the head, so the top opaque row is 2, except the bard's, whose hat starts at row 11.
    private static let bundledClasses: [(name: String, topRow: Int, footRow: Int, figure: Int)] = [
        ("bard", 11, 162, 152),
        ("cleric", 2, 156, 155),
        ("paladin", 2, 172, 171),
        ("wizard", 2, 151, 150),
    ]

    @Test static func theFigureRunsFromItsFootToItsTopRow() {
        expect(TrackerTagLayout.figureHeight(topRow: 2, footRow: 172) == 171, "the paladin's figure should run 171 px above its sole")
        expect(TrackerTagLayout.figureHeight(topRow: 0, footRow: 0) == 1, "a figure in one row should be 1 px tall")
    }

    @Test static func theReservedHeightRoundsUpToTheStep() {
        expect(TrackerTagLayout.reservedHeight(tallestFigure: 171, step: 5) == 175, "171 should reserve 175 on the 5 pt step")
        expect(TrackerTagLayout.reservedHeight(tallestFigure: 175, step: 5) == 175, "a figure on the step should reserve itself")
        expect(TrackerTagLayout.reservedHeight(tallestFigure: 0, step: 5) == 0, "no figure should reserve nothing")
    }

    @Test static func eachBundledClassMeasuresItsFigure() {
        for sprite in bundledClasses {
            let figure = TrackerTagLayout.figureHeight(topRow: sprite.topRow, footRow: sprite.footRow)
            expect(figure == sprite.figure, "the \(sprite.name)'s figure should run \(sprite.figure) px, got \(figure)")
        }
        let reserved = TrackerTagLayout.reservedHeight(tallestFigure: bundledClasses.map(\.figure).max() ?? 0, step: 5)
        expect(reserved == 175, "the bundled classes should reserve 175, got \(reserved)")
    }
}
