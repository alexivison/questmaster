import Foundation
import Testing
import QuestmasterCore

struct WindowSheetSizeTests {
    @Test static func sheetTakesItsShareOfTheWindow() {
        let size = WindowSheetSize.fitting(room: CGSize(width: 1960, height: 1160), margin: 20)
        expect(size == CGSize(width: 1420, height: 1056), "71% x 88% of a 2000 x 1200 window, got \(size)")
    }

    @Test static func sheetKeepsItsMinimumAndAnUnknownRoomIsTheMinimum() {
        expect(WindowSheetSize.fitting(room: CGSize(width: 900, height: 600), margin: 20) == WindowSheetSize.minimum, "a small window keeps the minimum")
        expect(WindowSheetSize.fitting(room: nil, margin: 20) == WindowSheetSize.minimum, "no room is the minimum")
    }

    @Test static func sheetNeverPassesARoomThatHoldsTheMinimum() {
        let size = WindowSheetSize.fitting(room: CGSize(width: 1100, height: 800), margin: 200)
        expect(size == CGSize(width: 1065, height: 800), "the width is the window's share, the height is capped at the room, got \(size)")
    }
}
