import Foundation

/// The app's one-shot motion steps. A change the user caused lands at once and a change that happened to them animates
/// (.agents/skills/app-ui/references/motion.md names the exceptions): a small one (a fade, a page swap) over `fast`, a layout move over
/// `standard`. Every one-shot transition names a step, so no view states its own duration.
public enum MotionStep: Equatable, Sendable {
    case fast
    case standard

    public var seconds: TimeInterval {
        switch self {
        case .fast: 0.1
        case .standard: 0.15
        }
    }

    /// How long the step runs: none when the system asks for less motion. Reduce Motion skips a transition, it
    /// doesn't shorten it.
    public func duration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 0 : seconds
    }
}

/// The authored clock a stepped motion ticks on: a familiar's entrance art has one frame per tick, and it plays at the avatar's playback speed
/// (`TrackerAvatarEntrance.playbackTickSeconds`), like every other avatar animation. 0.05 s, the tick the art is authored on.
public enum MotionTick {
    public static let seconds: TimeInterval = 0.05
}

/// The easings, as cubic Béziers (x1, y1, x2, y2). A one-shot transition has one: ease out, quick at first and
/// settling, the control points of the system's own `.easeOut` (`CAMediaTimingFunction`, SwiftUI's `Animation`), so Core
/// Animation, SwiftUI and a hand-stepped transition all trace the same curve. A thing that travels across the window
/// (the header's selection pill, the Battle Report's slides and rise) has the second, Snappy: the same
/// ease out, but it leaves faster and settles longer. A continuous animation that breathes
/// (a pulse that eases up and back, over and over) has its own: ease in and out, the system's `.easeInEaseOut`, which
/// no one-shot takes.
public enum MotionEasing {
    public static let controlPoints = (x1: 0.0, y1: 0.0, x2: 0.58, y2: 1.0)
    public static let breathingControlPoints = (x1: 0.42, y1: 0.0, x2: 0.58, y2: 1.0)
    /// Snappy: the Bézier (0.2, 0, 0, 1).
    public static let snappyControlPoints = (x1: 0.2, y1: 0.0, x2: 0.0, y2: 1.0)

    /// The curve's progress at `time` (0 to 1, clamped), for a transition stepped by hand.
    public static func eased(_ time: Double) -> Double {
        progress(at: time, on: controlPoints)
    }

    /// The Snappy curve's progress at `time` (0 to 1, clamped), for a move stepped by hand or sampled.
    public static func snapped(_ time: Double) -> Double {
        progress(at: time, on: snappyControlPoints)
    }

    /// The breathing curve's progress at `time` (0 to 1, clamped), for a breath drawn in steps (`MotionLoop`).
    public static func breathed(_ time: Double) -> Double {
        progress(at: time, on: breathingControlPoints)
    }

    private static func progress(at time: Double, on curve: (x1: Double, y1: Double, x2: Double, y2: Double)) -> Double {
        guard time > 0 else { return 0 }
        guard time < 1 else { return 1 }
        // Find the parameter whose x is `time`, then read y there.
        var low = 0.0
        var high = 1.0
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if bezier(middle, curve.x1, curve.x2) < time {
                low = middle
            } else {
                high = middle
            }
        }
        return bezier((low + high) / 2, curve.y1, curve.y2)
    }

    /// One axis of a cubic Bézier from 0 to 1 with control values `first` and `second`, at parameter `t`.
    private static func bezier(_ t: Double, _ first: Double, _ second: Double) -> Double {
        let inverse = 1 - t
        return 3 * inverse * inverse * t * first + 3 * inverse * t * t * second + t * t * t
    }
}

/// A continuous animation drawn in steps (.agents/skills/app-ui/references/motion.md). While a Core Animation loop eases
/// between two values, the window server composes the display on every refresh (120 a second on a ProMotion display),
/// however small the layer that moves. A loop that holds each of a list of values in turn has the display composed only
/// when the value changes. The endless loops (the spinner, the pulses, the cast bar's shimmer) and the cast bar's fill,
/// which runs as long as a tool does, take their values from here.
public enum MotionLoop {
    /// How many times a second a stepped animation changes its value.
    public static let stepsPerSecond: Double = 30

    /// How many steps `duration` seconds take: at least one, and no more than `limit` (the distinct values there are to
    /// show: a slide's pixels).
    public static func stepCount(duration: TimeInterval, limit: Int? = nil) -> Int {
        let steps = max(Int((duration * stepsPerSecond).rounded(.up)), 1)
        return limit.map { max(min(steps, $0), 1) } ?? steps
    }

    /// One lap from `from` towards `to` in `count` even steps, starting on `from` and stopping one step short of `to`:
    /// a lap that repeats reaches `to` as the next one starts (a turn, a sweep).
    public static func lap(from: Double, to: Double, count: Int) -> [Double] {
        let count = max(count, 1)
        return (0..<count).map { from + (to - from) * Double($0) / Double(count) }
    }

    /// One breath in `count` steps: from `from` up to `to` and back, each half on the breathing easing.
    public static func breath(from: Double, to: Double, count: Int) -> [Double] {
        let count = max(count, 1)
        return (0..<count).map { step in
            let time = Double(step) / Double(count)
            return from + (to - from) * MotionEasing.breathed(time < 0.5 ? time * 2 : 2 - time * 2)
        }
    }

    /// One run from `from` to `to` in `count` even steps, ending on `to`.
    public static func run(from: Double, to: Double, count: Int) -> [Double] {
        let count = max(count, 1)
        return (1...count).map { from + (to - from) * Double($0) / Double(count) }
    }
}
