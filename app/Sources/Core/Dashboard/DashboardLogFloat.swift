import Foundation

/// The figure in the pane's Log: it stands at the Log's bottom left with its feet on the Log's bottom, and the text level with it is set in
/// to its right (the figure's width and a gap), the way text runs round a float. The Log is a column of segments, oldest first: a block of an
/// agent's reply, a bubble, a line of a worker. A segment is level with the figure while any of it lies at or below the figure's top; the older
/// segments above run the whole width. A plain paragraph may reach across the figure's top: its lines above run the whole width and the lines
/// level with it are set in, like wrapped text round a float (`straddle`). The rule counts from the bottom, newest first, and a segment's height
/// depends on its width, so the layout hands the heights in as a function.
public enum DashboardLogFloat {
    /// How a segment is set.
    public enum Fit: Equatable {
        /// The whole width.
        case full
        /// Set in beside the figure, whole.
        case narrow
        /// A paragraph that reaches across the figure's top: its lines above run the whole width and the last lines, level with the figure, are set
        /// in. `depth` is how far the figure's top stands above the paragraph's bottom edge.
        case straddle(depth: Double)
    }

    /// How each segment (oldest first) is set. `gapBefore(i)` is the gap between segment `i - 1` and `i`; `canSplit(i)` says whether segment `i`
    /// is a paragraph that can straddle; `height(i, fit)` is segment `i`'s height set that way; `figureHeight` is the figure's slot height, which
    /// stands on the Log's bottom.
    public static func fits(
        count: Int, figureHeight: Double, gapBefore: (Int) -> Double, canSplit: (Int) -> Bool, height: (Int, Fit) -> Double
    ) -> [Fit] {
        var fits = [Fit](repeating: .full, count: count)
        guard figureHeight > 0 else {
            return fits
        }
        // The height of everything newer than the segment, gaps included: where its bottom edge stands above the Log's bottom.
        var below = 0.0
        for index in stride(from: count - 1, through: 0, by: -1) {
            guard below < figureHeight else {
                break
            }
            let narrow = height(index, .narrow)
            if canSplit(index), below + narrow > figureHeight {
                let fit = Fit.straddle(depth: figureHeight - below)
                fits[index] = fit
                below += height(index, fit)
            } else {
                fits[index] = .narrow
                below += narrow
            }
            below += gapBefore(index)
        }
        return fits
    }

    /// How many of a paragraph's last lines lie level with the figure: the lines whose bottom edge is below the figure's top, `depth` above the
    /// paragraph's bottom edge, with lines `pitch` apart.
    public static func levelLines(depth: Double, pitch: Double) -> Int {
        guard depth > 0, pitch > 0 else {
            return 0
        }
        return Int((depth / pitch).rounded(.up))
    }

    /// How many lines of a paragraph run the whole width before the rest is set in. The last `level` lines must be set in; `tailLines(k)` is
    /// how many lines the text after the first `k` full-width lines takes set in (it never grows with `k`), and `fullLines` is how many lines
    /// the whole paragraph takes at full width. The answer is the most full-width lines that leave at least `level` set-in lines, which is 0 when
    /// the whole paragraph is set in anyway.
    public static func headLines(level: Int, fullLines: Int, tailLines: (Int) -> Int) -> Int {
        guard fullLines > 1, level > 0, tailLines(0) > level else {
            return 0
        }
        var head = 0
        for count in 1..<fullLines {
            guard tailLines(count) >= level else {
                break
            }
            head = count
        }
        return head
    }
}
