import Foundation
import QuestmasterCore

struct DashboardThinkingDotsTests {
    static func run() {
        theDotsComeOnOneAtATimeThenClear()
        theLabelIsTheWordAndEveryDot()
    }

    private static func theDotsComeOnOneAtATimeThenClear() {
        let lap = (0..<DashboardThinkingDots.dotCount).map(DashboardThinkingDots.opacities(dot:))
        expect(lap[0] == [0, 1, 1, 1] && lap[1] == [0, 0, 1, 1] && lap[2] == [0, 0, 0, 1], "each dot comes on one step after the one before, got \(lap)")
        expect(lap.allSatisfy { $0.count == DashboardThinkingDots.stepCount }, "every dot holds a value at every step")
        expect((0..<DashboardThinkingDots.stepCount).map { step in lap.filter { $0[step] > 0 }.count } == [0, 1, 2, 3], "no dots, then one more a step, then all")
        expect(DashboardThinkingDots.period > 0, "a lap takes time")
    }

    private static func theLabelIsTheWordAndEveryDot() {
        expect(DashboardThinkingDots.label == "Pondering...", "got \(DashboardThinkingDots.label)")
        expect(DashboardChatItem.thinkingLabel == DashboardThinkingDots.label, "the thinking entry's line is the label")
    }

    private static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            fputs("DashboardThinkingDotsTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
