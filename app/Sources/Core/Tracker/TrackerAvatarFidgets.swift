import Foundation

/// How the idle fidgets are spaced, in seconds. A fidget's own frames and times come from the class's `animation.json`.
public enum TrackerAvatarFidgetTiming {
    /// How long he idles between one fidget and the next: a random time in this range.
    public static let gapSeconds: ClosedRange<TimeInterval> = 8...15
}

/// The art a fidget shows at one instant: which fidget it is (its effect art is named by it), the figure's idle frame, and the frames of
/// its effect layers, each nil while the fidget has no such layer.
public struct TrackerAvatarFidgetArt: Equatable, Sendable {
    public let fidget: String
    public let frame: Int
    public let behind: Int?
    public let front: Int?

    public init(fidget: String, frame: Int, behind: Int? = nil, front: Int? = nil) {
        self.fidget = fidget
        self.frame = frame
        self.behind = behind
        self.front = front
    }
}

/// What the idle pose shows at one instant: a fidget's art, or nil while he breathes at rest.
public struct TrackerAvatarFidgetFrame: Equatable {
    public let art: TrackerAvatarFidgetArt?
    /// When the art next changes on its own; nil when it won't.
    public let nextChange: TimeInterval?

    public init(art: TrackerAvatarFidgetArt?, nextChange: TimeInterval?) {
        self.art = art
        self.nextChange = nextChange
    }

    /// The figure's frame, while he fidgets.
    public var artFrame: Int? {
        art?.frame
    }
}

/// The idle fidgets, decided here. While idle he waits a random gap (`TrackerAvatarFidgetTiming.gapSeconds`), then plays one
/// fidget in place and goes back to breathing. A fidget never follows the same fidget. A fidget whose art is missing is skipped,
/// and its slot stays empty. Any other pose stops a fidget at once, and none play under Reduce Motion. The random picks come from
/// `random`, so a seeded generator makes them repeatable in tests.
public struct TrackerAvatarFidgets<Generator: RandomNumberGenerator> {
    private struct Playing {
        let fidget: TrackerAvatarIdleFidget
        let start: TimeInterval

        /// The same running sum the steps use, so the end and the last step agree to the bit.
        var end: TimeInterval {
            fidget.track.steps.reduce(start) { $0 + $1.seconds }
        }
    }

    private let available: [TrackerAvatarIdleFidget]
    private let reducesMotion: Bool
    private var random: Generator
    /// When the next fidget is due, while he idles.
    private var due: TimeInterval?
    private var current: Playing?
    /// The fidget that played last, which the next one may not be.
    private var last: TrackerAvatarIdleFidget?

    /// `available` lists the fidgets whose art has landed, in the order the file gives them.
    public init(available: [TrackerAvatarIdleFidget], reducesMotion: Bool, random: Generator) {
        self.available = available
        self.reducesMotion = reducesMotion
        self.random = random
    }

    /// The frame at `now`, for the pose the session holds (nil when it shows no avatar).
    public mutating func frame(pose: TrackerAvatarPose?, at now: TimeInterval) -> TrackerAvatarFidgetFrame {
        guard pose == .idle, !reducesMotion else {
            due = nil
            current = nil
            return TrackerAvatarFidgetFrame(art: nil, nextChange: nil)
        }
        if let current {
            if now < current.end {
                return Self.stepFrame(of: current, at: now)
            }
            finish(current)
        }
        let start = due ?? (now + gap())
        due = start
        guard now >= start else {
            return TrackerAvatarFidgetFrame(art: nil, nextChange: start)
        }
        guard let fidget = pickFidget() else {
            // Nothing can play this time. Forget the last fidget, so a lone one can come round again on the next gap.
            last = nil
            due = now + gap()
            return TrackerAvatarFidgetFrame(art: nil, nextChange: due)
        }
        let started = Playing(fidget: fidget, start: start)
        guard now < started.end else {
            // The call came after the whole fidget had played.
            finish(started)
            return TrackerAvatarFidgetFrame(art: nil, nextChange: due)
        }
        current = started
        return Self.stepFrame(of: started, at: now)
    }

    private mutating func finish(_ playing: Playing) {
        last = playing.fidget
        current = nil
        due = playing.end + gap()
    }

    private mutating func gap() -> TimeInterval {
        Double.random(in: TrackerAvatarFidgetTiming.gapSeconds, using: &random)
    }

    private mutating func pickFidget() -> TrackerAvatarIdleFidget? {
        let candidates = available.filter { $0 != last }
        return candidates.randomElement(using: &random)
    }

    /// The art showing at `now`, and when it next changes. Each track runs on the fidget's own clock from its start, and the effect tracks
    /// hold their last frame if their float sum falls short of the figure's end by a rounding.
    private static func stepFrame(of playing: Playing, at now: TimeInterval) -> TrackerAvatarFidgetFrame {
        guard let figure = step(of: playing.fidget.track, from: playing.start, at: now) else {
            return TrackerAvatarFidgetFrame(art: nil, nextChange: nil)
        }
        let behind = playing.fidget.behind.flatMap { step(of: $0, from: playing.start, at: now) }
        let front = playing.fidget.front.flatMap { step(of: $0, from: playing.start, at: now) }
        let art = TrackerAvatarFidgetArt(
            fidget: playing.fidget.name, frame: figure.frame,
            behind: behind?.frame ?? playing.fidget.behind?.steps.last?.frame,
            front: front?.frame ?? playing.fidget.front?.steps.last?.frame
        )
        return TrackerAvatarFidgetFrame(art: art, nextChange: [figure.end, behind?.end, front?.end].compactMap { $0 }.min())
    }

    /// The step of `track` showing at `now` when it started at `start`, and when it gives way to the next. Nil once its steps have run out.
    private static func step(of track: TrackerAvatarTrack, from start: TimeInterval, at now: TimeInterval) -> (frame: Int, end: TimeInterval)? {
        var begin = start
        for step in track.steps {
            let end = begin + step.seconds
            if now < end {
                return (step.frame, end)
            }
            begin = end
        }
        return nil
    }
}
