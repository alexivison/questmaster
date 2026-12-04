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

    /// Where the pips sit between `start` and `end`: the first one `first` wide, then `firstGap`, then the other nine
    /// equal pips `gap` apart. The nine are as wide as whole points allow, and the run ends flush at `end`, so a row too
    /// narrow for the sizes shrinks only the nine, never below 1pt.
    public static func frames(start: CGFloat, end: CGFloat, first: CGFloat, firstGap: CGFloat, gap: CGFloat) -> [(x: CGFloat, width: CGFloat)] {
        let rest = count - 1
        let room = end - start - first - firstGap - gap * CGFloat(rest - 1)
        let width = max(1, (room / CGFloat(rest)).rounded(.down))
        let restStart = end - width * CGFloat(rest) - gap * CGFloat(rest - 1)
        var result = [(x: restStart - firstGap - first, width: first)]
        for index in 0..<rest {
            result.append((x: restStart + CGFloat(index) * (width + gap), width: width))
        }
        return result
    }
}
