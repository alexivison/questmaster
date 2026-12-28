import Foundation

/// The line under the pane's live entry, which stands while the master's turn runs: an activity word ("Pondering", "Scrying", ...) and three dots
/// that come on one at a time, then clear, and go round again while the line shows. The word is the master's class-avatar pose put into words
/// (`word(for:)`, decided 2026-12-16), so it changes as the pose does, but the line's width never does: it holds the longest word (`words`), and
/// all three dots are always laid out, each on or off (`opacities`), so nothing moves as the dots do. A lap is one cycle through the steps; the
/// view holds each value for an even share of `period` (`Motion.cycle`).
public enum DashboardThinkingDots {
    /// The word for a pose that is not an activity, and for a master with no pose: the turn runs and it is thinking.
    public static let fallbackWord = "Pondering"
    public static let dotCount = 3

    /// The word for the master's pose: the activity the sprite shows, as a gerund. Calling out (blocked or needing input) is "Calling out", as
    /// the sprite calls out. Spellsong, the pose of a plan or an unnamed tool, is "Invoking". Idle, the one-shots (release, catching,
    /// bow, talking) and the familiar's working pose are not activities a running master has, so they read as the fallback, "Pondering".
    public static func word(for pose: TrackerAvatarPose) -> String {
        switch pose {
        case .pondering: "Pondering"
        case .studying: "Studying"
        case .inscribing: "Inscribing"
        case .channelling: "Channelling"
        case .scrying: "Scrying"
        case .spellsong: "Invoking"
        case .summoning: "Summoning"
        case .callingOut: "Calling out"
        case .idle, .release, .catching, .bow, .talking, .working: fallbackWord
        }
    }

    /// Every word the line can show, for its width: the line holds the longest.
    public static let words: [String] = {
        var seen: [String] = []
        for word in TrackerAvatarPose.allCases.map(word(for:)) where !seen.contains(word) {
            seen.append(word)
        }
        return seen
    }()

    /// What the line reads as a whole, for a reader that cannot see the dots come and go: the word and every dot.
    public static func label(word: String) -> String { word + String(repeating: ".", count: dotCount) }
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
