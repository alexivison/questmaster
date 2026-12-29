@testable import QuestmasterCore
import Testing

@Suite struct QuestLogPageTypeTests {
    @Test static func theDescriptionGrowsAPointAtATimeWithThePage() {
        let sizes = [400.0, 699, 700, 899, 900, 1100, 1600].map { QuestLogPageType(pageWidth: $0).bodySize }
        expect(sizes == [13, 13, 14, 14, 15, 16, 16], "13pt on a narrow page, a point per further 200, 16 at most, got \(sizes)")
    }

    @Test static func theTitleDatesAndLinesFollowTheDescription() {
        let narrow = QuestLogPageType(pageWidth: 400)
        expect(narrow.titleSize == 15 && narrow.footerSize == 11, "got \(narrow.titleSize) and \(narrow.footerSize)")
        expect(narrow.bodyLineHeight == 18 && narrow.footerLineHeight == 15, "got \(narrow.bodyLineHeight) and \(narrow.footerLineHeight)")
        let wide = QuestLogPageType(pageWidth: 1100)
        expect(wide.titleSize == 18 && wide.footerSize == 14, "got \(wide.titleSize) and \(wide.footerSize)")
        expect(wide.bodyLineHeight == 22 && wide.footerLineHeight == 20, "got \(wide.bodyLineHeight) and \(wide.footerLineHeight)")
        expect(wide.scaled(36) == 48, "a design baseline grows by the same share, got \(wide.scaled(36))")
    }
}
