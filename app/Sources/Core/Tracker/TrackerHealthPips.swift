import Foundation

/// The health bar on a plate's narration row: ten pips, each worth 0.1 of the session's health score.
public enum TrackerHealthPips {
    public static let count = 10

    /// How many pips are filled for `score` (0 hand off, 1 fresh). Whole pips, rounded up: any score above 0 fills at
    /// least one and 0 fills none. A score outside 0...1 clamps; a non-finite one fills none.
    public static func filled(score: Double) -> Int {
        guard score.isFinite else { return 0 }
        let tenths = (min(max(score, 0), 1) * Double(count) * 1000).rounded() / 1000
        return min(count, Int(tenths.rounded(.up)))
    }

    /// The plate's hover text: the session's health reason, or nil with no score or no reason.
    public static func tooltip(for session: TrackerSession) -> String? {
        guard session.healthScore != nil, !session.healthScoreReason.isEmpty else { return nil }
        return "Health: \(session.healthScoreReason)"
    }

    /// Where the pips sit from `start` to `end`: the first one, `firstGap`, then the other nine equal pips `gap`
    /// apart. The nine are as wide as whole points allow with the first at least `minFirst` wide, and the first takes
    /// what is left, so the run fills `start...end` exactly and every edge stays on a whole point when the inputs are.
    /// A run too short for the minimums shrinks the nine, never below 1pt.
    public static func frames(start: CGFloat, end: CGFloat, minFirst: CGFloat, firstGap: CGFloat, gap: CGFloat) -> [(x: CGFloat, width: CGFloat)] {
        let rest = count - 1
        let gaps = gap * CGFloat(rest - 1)
        let width = max(1, ((end - start - minFirst - firstGap - gaps) / CGFloat(rest)).rounded(.down))
        let first = max(1, end - start - firstGap - gaps - width * CGFloat(rest))
        var result = [(x: start, width: first)]
        for index in 0..<rest {
            result.append((x: start + first + firstGap + CGFloat(index) * (width + gap), width: width))
        }
        return result
    }
}
