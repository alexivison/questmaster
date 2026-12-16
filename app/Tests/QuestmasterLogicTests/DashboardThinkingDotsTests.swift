import Foundation
import QuestmasterCore

struct DashboardThinkingDotsTests {
    static func run() {
        theDotsComeOnOneAtATimeThenClear()
        theLabelIsTheWordAndEveryDot()
        everyPoseHasAWord()
    }

    private static func theDotsComeOnOneAtATimeThenClear() {
        let lap = (0..<DashboardThinkingDots.dotCount).map(DashboardThinkingDots.opacities(dot:))
        expect(lap[0] == [0, 1, 1, 1] && lap[1] == [0, 0, 1, 1] && lap[2] == [0, 0, 0, 1], "each dot comes on one step after the one before, got \(lap)")
        expect(lap.allSatisfy { $0.count == DashboardThinkingDots.stepCount }, "every dot holds a value at every step")
        expect((0..<DashboardThinkingDots.stepCount).map { step in lap.filter { $0[step] > 0 }.count } == [0, 1, 2, 3], "no dots, then one more a step, then all")
        expect(DashboardThinkingDots.period > 0, "a lap takes time")
    }

    private static func theLabelIsTheWordAndEveryDot() {
        expect(DashboardThinkingDots.label(word: "Pondering") == "Pondering...", "got \(DashboardThinkingDots.label(word: "Pondering"))")
        expect(DashboardThinkingDots.label(word: "Calling out") == "Calling out...", "a two-word label keeps its space")
    }

    /// The user's decision of 2026-12-16: the live entry's word is the master's pose in words, Pondering for a pose that is no activity.
    private static func everyPoseHasAWord() {
        let expected: [TrackerAvatarPose: String] = [
            .pondering: "Pondering", .studying: "Studying", .inscribing: "Inscribing", .channelling: "Channelling", .scrying: "Scrying",
            .spellsong: "Invoking", .summoning: "Summoning", .callingOut: "Calling out",
            .idle: "Pondering", .release: "Pondering", .catching: "Pondering", .bow: "Pondering", .working: "Pondering",
        ]
        expect(Set(expected.keys) == Set(TrackerAvatarPose.allCases), "the table names every pose")
        for pose in TrackerAvatarPose.allCases {
            expect(DashboardThinkingDots.word(for: pose) == expected[pose], "\(pose) reads \(DashboardThinkingDots.word(for: pose))")
        }
        expect(DashboardThinkingDots.fallbackWord == "Pondering", "the fallback is the word it always was")
        expect(Set(DashboardThinkingDots.words) == Set(expected.values) && DashboardThinkingDots.words.count == Set(expected.values).count, "the line's widths come from every word once")
    }

    private static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            fputs("DashboardThinkingDotsTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
