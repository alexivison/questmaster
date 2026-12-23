import Foundation
import QuestmasterCore
import Testing

struct GhosttyGapDerivationTests {
    @Test static func gIsTenMatchesTenPaddingGivesZero() {
        let gap = GhosttyGapDerivation.flushGap(g: 10, ghosttyPadding: 10)
        expect(gap == 0, "G=10 with 10pt Ghostty padding should need no extra gap, got \(gap)")
    }

    @Test static func gIsTwentyMatchesTenPaddingGivesTheShortfall() {
        let gap = GhosttyGapDerivation.flushGap(g: 20, ghosttyPadding: 10)
        expect(gap == 10, "G=20 with 10pt Ghostty padding should need a 10pt extra gap, got \(gap)")
    }

    @Test static func paddingLargerThanGStillGivesZero() {
        let gap = GhosttyGapDerivation.flushGap(g: 10, ghosttyPadding: 14)
        expect(gap == 0, "Ghostty padding already past G should need no extra gap, got \(gap)")
    }
}
