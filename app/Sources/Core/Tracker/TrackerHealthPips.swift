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

    /// Ten equal pips filling `start...end` exactly, at least `minGap` apart: the points whole pips leave over (fewer than
    /// ten) widen the slits by a point each, spread evenly, so neither end keeps a margin.
    public static func flushFrames(start: CGFloat, end: CGFloat, minGap: CGFloat) -> [(x: CGFloat, width: CGFloat)] {
        let slits = count - 1
        let width = max(1, ((end - start - minGap * CGFloat(slits)) / CGFloat(count)).rounded(.down))
        let spare = max(0, Int((end - start - width * CGFloat(count) - minGap * CGFloat(slits)).rounded(.down)))
        let widened = Set((0..<min(spare, slits)).map { ($0 * 2 + 1) * slits / (min(spare, slits) * 2) })
        var x = start
        return (0..<count).map { index in
            defer { x += width + minGap + (widened.contains(index) ? 1 : 0) }
            return (x: x, width: width)
        }
    }
}
