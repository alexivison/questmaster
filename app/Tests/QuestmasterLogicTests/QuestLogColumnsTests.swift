import QuestmasterCore
import Testing

struct QuestLogColumnsTests {
    @Test static func theListAndPageShareTheRestOneToTwo() {
        let columns = QuestLogColumns(sheetWidth: 1380, inset: 20, gap: 20)
        expect(columns.listWidth == 355 && columns.pageWidth == 705, "the design's sheet gives the list a third on the grid, got \(columns)")
    }

    @Test static func aNarrowSheetKeepsTheListsMinimum() {
        let columns = QuestLogColumns(sheetWidth: 1000, inset: 20, gap: 20)
        expect(columns.listWidth == QuestLogColumns.minListWidth && columns.pageWidth == 400, "the page gives way at the minimum size, got \(columns)")
    }
}
