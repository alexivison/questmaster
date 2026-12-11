import Foundation

/// The line under the pane's live entry, the master's mid-turn message: "Pondering" and three dots that come on one at a time, then clear, and
/// go round again while the line shows. The word and the line's width never change, so nothing moves as the dots do: all three dots are always
/// laid out, and each is on or off (`opacities`). A lap is one cycle through the steps; the view holds each value for an even share of
/// `period` (`Motion.cycle`).
public enum DashboardThinkingDots {
    /// The word, steady.
    public static let word = "Pondering"
    public static let dotCount = 3
    /// What the line reads as a whole, for a reader that cannot see the dots come and go: the word and every dot.
    public static var label: String { word + String(repeating: ".", count: dotCount) }
    /// One lap, from no dots to all three and back to none: a continuous animation names its period.
    public static let period: TimeInterval = 1.2

    /// How many steps a lap holds: no dots, one, two, all three.
    public static var stepCount: Int { dotCount + 1 }

    /// The opacity dot `dot` (0 for the first) holds at each step of a lap: on from the step its number is reached.
    public static func opacities(dot: Int) -> [Double] {
        (0..<stepCount).map { $0 > dot ? 1 : 0 }
    }

    /// Where the dots rest while nothing moves (Reduce Motion, a hidden page): all on, the line as its label reads.
    public static let restingOpacity = 1.0
}
