import Foundation
import QuestmasterCore

struct TrackerHealthPipsTests {
    static func run() {
        roundsUpToWholePips()
        clampsOutOfRangeScores()
        decodesHealthScoreAndReason()
        fillsTheRunFromStartToEnd()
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

    private static func fillsTheRunFromStartToEnd() {
        // The master's row, 50...248: ten of 18 with 2 between them fill 198 exactly.
        let master = TrackerHealthPips.frames(start: 50, end: 248, gap: 2)
        // The worker's, 60...248: ten of 17 fill 188.
        let worker = TrackerHealthPips.frames(start: 60, end: 248, gap: 2)
        for (frames, start, end, width) in [(master, CGFloat(50), CGFloat(248), CGFloat(18)), (worker, 60, 248, 17)] {
            expect(frames.count == 10, "ten pips expected")
            expect(frames.allSatisfy { $0.width == width }, "every pip should be \(width) wide, got \(frames.map(\.width))")
            expect(frames[0].x == start, "the run should start at \(start), got \(frames[0].x)")
            expect(frames[9].x + frames[9].width == end, "the run should end flush at \(end)")
            for index in 1..<10 {
                expect(frames[index].x - (frames[index - 1].x + frames[index - 1].width) == 2, "pips should sit 2 apart")
            }
            expect(frames.allSatisfy { $0.x == $0.x.rounded() && $0.width == $0.width.rounded() }, "every edge should sit on a whole point")
        }
        // The session banner's bar, 0...287: ten of 26 with 3 between them fill it from edge to edge.
        let banner = TrackerHealthPips.flushFrames(start: 0, end: 287, minGap: 2)
        expect(banner.count == 10 && banner.allSatisfy { $0.width == 26 }, "banner pips should all be 26 wide, got \(banner.map(\.width))")
        expect(banner[0].x == 0 && banner[9].x + banner[9].width == 287, "banner pips should touch both ends, got \(banner.map(\.x))")
        expect((1..<10).allSatisfy { banner[$0].x - (banner[$0 - 1].x + banner[$0 - 1].width) == 3 }, "banner slits should all be 3")
        // 0...283: ten of 26 with 2 between them leave 5, which widen five slits spread along the run.
        let uneven = TrackerHealthPips.flushFrames(start: 0, end: 283, minGap: 2)
        let slits = (1..<10).map { uneven[$0].x - (uneven[$0 - 1].x + uneven[$0 - 1].width) }
        expect(uneven[0].x == 0 && uneven[9].x + uneven[9].width == 283, "uneven pips should touch both ends")
        expect(slits.filter { $0 == 3 }.count == 5 && slits.filter { $0 == 2 }.count == 4, "five slits should widen, got \(slits)")
        let tight = TrackerHealthPips.frames(start: 0, end: 20, gap: 2)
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
        expect(scored?.createdAt == ISO8601DateFormatter().date(from: "2026-06-19T00:20:00Z"), "the row's health carries the session's creation time")
        let bare = session(#","health":{"created_at":"2026-06-19T00:20:00Z"}"#)
        expect(bare?.healthScore == nil && bare?.healthScoreReason.isEmpty == true, "a health object with no score should leave both empty")
        expect(bare.flatMap(TrackerHealthPips.tooltip(for:)) == nil, "no score, no tooltip")
        let none = session("")
        expect(none?.createdAt == nil, "a row with no health reports no creation time")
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
