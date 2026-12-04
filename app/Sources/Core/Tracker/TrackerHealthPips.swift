import Foundation

/// The health bar on a plate's narration row and the session banner: ten equal pips, each worth 0.1 of the session's
/// health score. On a plate a reserve pip behind the portrait stays lit at 0.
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

    /// Ten equal pips `gap` apart between `start` and `end`, as wide as whole points allow, so every edge stays on a whole
    /// point when the inputs are. The run ends flush at `end`; the points left over (fewer than ten) stay before it.
    /// A run too short shrinks the pips, never below 1pt.
    public static func frames(start: CGFloat, end: CGFloat, gap: CGFloat) -> [(x: CGFloat, width: CGFloat)] {
        let gaps = gap * CGFloat(count - 1)
        let width = max(1, ((end - start - gaps) / CGFloat(count)).rounded(.down))
        let first = end - width * CGFloat(count) - gaps
        return (0..<count).map { (x: first + CGFloat($0) * (width + gap), width: width) }
    }
}
