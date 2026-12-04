import Foundation
import QuestmasterCore

struct TrackerHealthPipsTests {
    static func run() {
        roundsUpToWholePips()
        clampsOutOfRangeScores()
        decodesHealthScoreAndReason()
        laysPipsOutFlushToTheEnd()
        print("TrackerHealthPipsTests: all tests passed")
    }

    private static func roundsUpToWholePips() {
        let cases: [(Double, Int)] = [
            (1.0, 10), (0.95, 10), (0.91, 10), (0.9, 9), (0.89, 9), (0.55, 6), (0.5, 5), (0.3, 3), (0.1, 1),
            (0.08, 1), (0.06, 1), (0.01, 1), (0, 0)
        ]
        for (score, pips) in cases {
            expect(TrackerHealthPips.filled(score: score) == pips, "score \(score) should fill \(pips) pips, got \(TrackerHealthPips.filled(score: score))")
        }
        // Every score the backend can send is rounded to 2 decimals; a tenth must not tip into the next pip.
        for hundredths in 0...100 {
            let score = Double(hundredths) / 100
            let expected = (hundredths + 9) / 10
            expect(TrackerHealthPips.filled(score: score) == expected, "score \(score) should fill \(expected) pips")
        }
    }

    private static func clampsOutOfRangeScores() {
        expect(TrackerHealthPips.filled(score: 1.4) == 10, "a score above 1 should fill every pip")
        expect(TrackerHealthPips.filled(score: -0.2) == 0, "a negative score should fill none")
        expect(TrackerHealthPips.filled(score: .nan) == 0, "NaN should fill none")
        expect(TrackerHealthPips.filled(score: .infinity) == 0, "an infinite score should fill none")
    }

    private static func laysPipsOutFlushToTheEnd() {
        // 55...248: the first pip 10, a 5 gap, then nine of 18 with 2 between them.
        let master = TrackerHealthPips.frames(start: 55, end: 248, first: 10, firstGap: 5, gap: 2)
        expect(master.count == 10, "ten pips expected")
        expect(master[0].x == 55 && master[0].width == 10, "the first pip should open the run at its width")
        expect(master[1].x == 70 && master[1].width == 18, "the nine start a first-gap after it, got \(master[1])")
        expect(master[9].x + master[9].width == 248, "the run should end flush at the end")
        expect(master.dropFirst().allSatisfy { $0.width == 18 }, "the nine should be equal")
        for index in 2..<10 {
            expect(master[index].x - (master[index - 1].x + master[index - 1].width) == 2, "the nine should sit 2 apart")
        }
        // 65...248: 183 leaves 16.8 per pip, so the nine take 16 and the run keeps its end.
        let worker = TrackerHealthPips.frames(start: 65, end: 248, first: 10, firstGap: 5, gap: 2)
        expect(worker[9].x + worker[9].width == 248 && worker.dropFirst().allSatisfy { $0.width == 16 }, "a fractional width should round down and stay flush")
        expect(worker[0].x >= 65, "no pip may start before the run's start")
        let tight = TrackerHealthPips.frames(start: 0, end: 20, first: 10, firstGap: 5, gap: 2)
        expect(tight.allSatisfy { $0.width >= 1 }, "a pip is never narrower than a point")
    }

    private static func decodesHealthScoreAndReason() {
        func session(_ extra: String) -> TrackerSession? {
            let json = #"{"id":"qm-a","title":"A","status":"running","worker_count":0,"elapsed_ms":0\#(extra)}"#
            return try? JSONDecoder().decode(TrackerSession.self, from: Data(json.utf8))
        }
        let scored = session(#","health":{"created_at":"2026-06-19T00:20:00Z","score":0.55,"score_reason":"context 180K of 250K"}"#)
        expect(scored?.healthScore == 0.55 && scored?.healthScoreReason == "context 180K of 250K", "health score and reason did not decode")
        expect(scored.flatMap(TrackerHealthPips.tooltip(for:)) == "Health: context 180K of 250K", "the tooltip should name the reason")
        let bare = session(#","health":{"created_at":"2026-06-19T00:20:00Z"}"#)
        expect(bare?.healthScore == nil && bare?.healthScoreReason.isEmpty == true, "a health object with no score should leave both empty")
        expect(bare.flatMap(TrackerHealthPips.tooltip(for:)) == nil, "no score, no tooltip")
        let none = session("")
        expect(none?.healthScore == nil && none?.healthScoreReason.isEmpty == true, "a row with no health should leave both empty")
        let noReason = session(#","health":{"score":0.4}"#)
        expect(noReason?.healthScore == 0.4 && noReason.flatMap(TrackerHealthPips.tooltip(for:)) == nil, "a score with no reason has no tooltip")
        let zero = session(#","health":{"score":0,"score_reason":"3 compactions"}"#)
        expect(zero?.healthScore == 0, "a zero score is a score, not a missing one")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("TrackerHealthPipsTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
