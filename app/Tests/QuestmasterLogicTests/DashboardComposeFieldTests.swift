import Foundation
import QuestmasterCore

struct DashboardComposeFieldTests {
    static func run() {
        heightIsOneForEveryClassFromTheTallestSlot()
        heightKeepsItsMinimumWithoutArt()
        textStartsAGapRightOfTheSlot()
    }

    private static func heightIsOneForEveryClassFromTheTallestSlot() {
        let tall = DashboardComposeField.height(slotHeights: [120, 190, 85], padding: 15, step: 5, minimum: 90)
        expect(tall == 220, "the tallest slot 190 and 15 above and below, got \(tall)")
        let order = DashboardComposeField.height(slotHeights: [85, 120, 190], padding: 15, step: 5, minimum: 90)
        expect(order == tall, "the order of the slots does not matter")
        let rounded = DashboardComposeField.height(slotHeights: [187], padding: 15, step: 5, minimum: 90)
        expect(rounded == 220, "217 rounds up to the next 5, got \(rounded)")
        let exact = DashboardComposeField.height(slotHeights: [190], padding: 15, step: 5, minimum: 90)
        expect(exact == 220, "an exact multiple stays, got \(exact)")
        let short = DashboardComposeField.height(slotHeights: [30], padding: 15, step: 5, minimum: 90)
        expect(short == 90, "never below the minimum, got \(short)")
    }

    private static func heightKeepsItsMinimumWithoutArt() {
        expect(DashboardComposeField.height(slotHeights: [], padding: 15, step: 5, minimum: 90) == 90, "no slots, the minimum")
        expect(DashboardComposeField.height(slotHeights: [0, 0], padding: 15, step: 5, minimum: 90) == 90, "empty slots, the minimum")
    }

    private static func textStartsAGapRightOfTheSlot() {
        let inset = DashboardComposeField.textLeadingInset(slotWidth: 90, padding: 15, gap: 20, textInset: 12)
        expect(inset == 113, "15 + 90 + 20 less the text's own 12, got \(inset)")
        expect(DashboardComposeField.textLeadingInset(slotWidth: 0, padding: 15, gap: 20, textInset: 12) == 0, "an empty slot sets nothing in")
        expect(DashboardComposeField.textLeadingInset(slotWidth: 5, padding: 0, gap: 0, textInset: 12) == 0, "never negative")
    }

    private static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            fputs("DashboardComposeFieldTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
