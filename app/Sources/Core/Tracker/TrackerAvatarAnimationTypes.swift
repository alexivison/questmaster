import Foundation

/// The layers a pose's art draws in. `character` is the figure himself, `behind` draws under him (summoning's ground circle) and
/// `front` draws over him (calling out's bubble). Each layer plays its own track on its own clock.
public enum TrackerAvatarLayer: String, CaseIterable, Sendable {
    case behind
    case character
    case front
}

/// One step of a track: an art frame number, and how long it shows.
public struct TrackerAvatarStep: Equatable, Sendable {
    public let frame: Int
    public let seconds: TimeInterval

    public init(frame: Int, seconds: TimeInterval) {
        self.frame = frame
        self.seconds = seconds
    }
}

/// One layer's steps in order. A loop cycles them. An enter, a finish or a one-shot plays them once and holds the last frame.
public struct TrackerAvatarTrack: Equatable, Sendable {
    public let steps: [TrackerAvatarStep]

    /// Nil when there are no steps, or a step is not a frame (1 or more) shown for a positive time.
    public init?(steps: [TrackerAvatarStep]) {
        guard !steps.isEmpty, steps.allSatisfy({ $0.frame >= 1 && $0.seconds > 0 }) else {
            return nil
        }
        self.steps = steps
    }

    /// How long the track runs once through.
    public var seconds: TimeInterval {
        steps.reduce(0) { $0 + $1.seconds }
    }

    /// When each step starts, from the track's start.
    public var starts: [TimeInterval] {
        var starts: [TimeInterval] = []
        var start: TimeInterval = 0
        for step in steps {
            starts.append(start)
            start += step.seconds
        }
        return starts
    }

    /// The frame on screen `elapsed` seconds into the track. A looping track cycles. Any other track holds its last frame once its
    /// steps have run out.
    public func frame(at elapsed: TimeInterval, looping: Bool) -> Int {
        let time = looping ? elapsed.truncatingRemainder(dividingBy: seconds) : elapsed
        let index = starts.lastIndex { $0 <= time } ?? 0
        return steps[index].frame
    }
}

/// The tracks a pose plays in one block: a loop, an enter, a finish or a one-shot. Its character track is always there. Its length is its
/// longest track, so a block with an effect that runs longer than the figure keeps the figure on its last frame.
public struct TrackerAvatarBlock: Equatable, Sendable {
    public let character: TrackerAvatarTrack
    public let behind: TrackerAvatarTrack?
    public let front: TrackerAvatarTrack?

    public init(character: TrackerAvatarTrack, behind: TrackerAvatarTrack? = nil, front: TrackerAvatarTrack? = nil) {
        self.character = character
        self.behind = behind
        self.front = front
    }

    public func track(for layer: TrackerAvatarLayer) -> TrackerAvatarTrack? {
        switch layer {
        case .behind: behind
        case .character: character
        case .front: front
        }
    }

    /// How long the block lasts: its longest track.
    public var seconds: TimeInterval {
        TrackerAvatarLayer.allCases.compactMap { track(for: $0)?.seconds }.max() ?? 0
    }

    /// When any track changes frame, from the block's start, in order. The start itself is left out.
    public var changes: [TimeInterval] {
        let starts = TrackerAvatarLayer.allCases.compactMap { track(for: $0)?.starts }.flatMap { $0 }
        return Array(Set(starts)).filter { $0 > 0 }.sorted()
    }
}

/// One pose's art and timings: where its figure stands, and the blocks it plays. Idle plays none, and draws as layers, unless its file
/// gives it a `loop`, which it then cycles like any steady pose (with no enter or finish of its own). A one-shot
/// plays `once`. The other steady poses cycle `loop`, which an `enter` may open: the enter plays once when the pose comes on screen,
/// then the loop starts from its own first frame. A pose with a loop may also have a `finish`, which plays when it leaves for another
/// pose. A release or a catch may name the frame of its `once` where it strikes. A pose with an enter and a finish may name a stance.
public struct TrackerAvatarPoseAnimation: Equatable, Sendable {
    /// The row of the lowest boot pixel, and the column of the body's centre, on the pose's canvas.
    public let footRow: Int
    public let bodyColumn: Int
    public let loop: TrackerAvatarBlock?
    public let enter: TrackerAvatarBlock?
    public let finish: TrackerAvatarBlock?
    public let once: TrackerAvatarBlock?
    /// The art frame of the `once` block's character track where the pose strikes, and its move happens (`TrackerAvatarMotion`): the
    /// first step that shows it. Only a release and a catch have one. Nil strikes on the track's second step.
    public let strikeFrame: Int?
    /// Where the shared bubble's bottom centre sits, on the pose's canvas. Only calling out has one; nil draws no bubble.
    public let bubble: TrackerAvatarPixel?
    /// Which way the bubble's tail points; `left` is the art as drawn.
    public let bubbleTail: TrackerAvatarBubbleTail
    /// The stance the pose is played in when it isn't the class's normal one; nil when it is.
    public let stance: TrackerAvatarStance?

    public init(
        footRow: Int,
        bodyColumn: Int,
        loop: TrackerAvatarBlock? = nil,
        enter: TrackerAvatarBlock? = nil,
        finish: TrackerAvatarBlock? = nil,
        once: TrackerAvatarBlock? = nil,
        strikeFrame: Int? = nil,
        bubble: TrackerAvatarPixel? = nil,
        bubbleTail: TrackerAvatarBubbleTail = .left,
        stance: TrackerAvatarStance? = nil
    ) {
        self.footRow = footRow
        self.bodyColumn = bodyColumn
        self.loop = loop
        self.enter = enter
        self.finish = finish
        self.once = once
        self.strikeFrame = strikeFrame
        self.bubble = bubble
        self.bubbleTail = bubbleTail
        self.stance = stance
    }

    /// The step of the `once` character track the pose strikes on when it names its strike frame: the first step that shows it. Nil
    /// when it names none, and the strike is the track's second step.
    var namedStrikeStep: Int? {
        guard let strikeFrame, let once else {
            return nil
        }
        return once.character.steps.firstIndex { $0.frame == strikeFrame }
    }
}

/// A stance a pose takes in its enter and leaves in its finish, such as playing without the weapon. Poses with the same `name` share
/// it, so the figure goes from one to the other without leaving it and taking it again (`TrackerAvatarDirector`).
public struct TrackerAvatarStance: Equatable, Sendable {
    public let name: String
    /// How far into the enter the figure is in the stance: the part before it puts the weapon away.
    public let enterCut: TimeInterval
    /// How far into the finish the figure starts to leave the stance: the part from there takes the weapon out.
    public let finishCut: TimeInterval

    public init(name: String, enterCut: TimeInterval, finishCut: TimeInterval) {
        self.name = name
        self.enterCut = enterCut
        self.finishCut = finishCut
    }
}

/// Which way the shared bubble's tail points, as `bubble.png` is drawn: `left` (down-left, the default) or `right`, which the app
/// draws mirrored about the anchor's x. A class whose head sits left of its bubble's anchor points the tail at it with `left`.
public enum TrackerAvatarBubbleTail: String, Decodable, Sendable {
    case left
    case right
}

/// An sRGB colour, read from `#rrggbb`.
public struct TrackerAvatarColour: Equatable, Sendable {
    /// The colour as `0xRRGGBB`.
    public let rgb: UInt32

    public init(rgb: UInt32) {
        self.rgb = rgb
    }

    /// Reads `#rrggbb`: a `#` and six hex digits. Nil for any other text.
    public init?(hex: String) {
        let digits = hex.dropFirst()
        guard hex.first == "#", digits.count == 6, digits.allSatisfy(\.isHexDigit), let rgb = UInt32(digits, radix: 16) else {
            return nil
        }
        self.init(rgb: rgb)
    }
}

/// A point on a pose's canvas, in sprite pixels from the top left.
public struct TrackerAvatarPixel: Equatable, Hashable, Sendable {
    public let x: Int
    public let y: Int

    public init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }
}

/// One authored breathing image and the exact blink stencil on its canvas.
public struct TrackerAvatarBreathingFrame: Equatable, Sendable {
    public let file: String
    public let seconds: TimeInterval
    public let eyeRow: Int?
    public let eyeColumns: [Int]?
    public let lidPixels: [TrackerAvatarPixel]

    public init(file: String, seconds: TimeInterval, eyeRow: Int?, eyeColumns: [Int]?, lidPixels: [TrackerAvatarPixel]) {
        self.file = file
        self.seconds = seconds
        self.eyeRow = eyeRow
        self.eyeColumns = eyeColumns
        self.lidPixels = lidPixels
    }
}

/// A breathing cycle in its authored order. Repeated filenames are allowed for explicit ping-pong tracks. If the resume image
/// occurs more than once, playback resumes at its first occurrence.
public struct TrackerAvatarBreathing: Equatable, Sendable {
    public let resumeFrame: String
    public let frames: [TrackerAvatarBreathingFrame]

    public init?(resumeFrame: String, frames: [TrackerAvatarBreathingFrame]) {
        let period = frames.reduce(0) { $0 + $1.seconds }
        guard !frames.isEmpty,
              frames.allSatisfy({ $0.seconds.isFinite && $0.seconds > 0 }),
              period.isFinite,
              frames.contains(where: { $0.file == resumeFrame }) else {
            return nil
        }
        self.resumeFrame = resumeFrame
        self.frames = frames
    }

    public var period: TimeInterval {
        frames.reduce(0) { $0 + $1.seconds }
    }

    /// The cycle rotated to begin at `resume_frame`.
    public var framesFromResume: [TrackerAvatarBreathingFrame] {
        guard let start = frames.firstIndex(where: { $0.file == resumeFrame }) else {
            return []
        }
        return Array(frames[start...]) + Array(frames[..<start])
    }
}

/// Idle's still frame, optional authored breathing images and blink settings. No pose pixels are moved in code. An idle may also play
/// an effect over (`front`) or under (`behind`) the figure: a track of `01-idle-front-f<n>` / `01-idle-behind-f<n>` art that loops on its
/// own clock, whatever the figure does. Effect art may stand on a larger canvas than the figure's: `characterAt` is where the figure's
/// canvas top-left falls on the effect canvas (zero when both share one).
public struct TrackerAvatarIdleAnimation: Equatable, Sendable {
    public let blink: Bool
    public let lidColour: TrackerAvatarColour?
    public let stillLidPixels: [TrackerAvatarPixel]
    public let breathing: TrackerAvatarBreathing?
    public let behind: TrackerAvatarTrack?
    public let front: TrackerAvatarTrack?
    public let characterAt: TrackerAvatarPixel

    public init(
        blink: Bool, lidColour: TrackerAvatarColour?, stillLidPixels: [TrackerAvatarPixel], breathing: TrackerAvatarBreathing?,
        behind: TrackerAvatarTrack? = nil, front: TrackerAvatarTrack? = nil, characterAt: TrackerAvatarPixel = TrackerAvatarPixel(x: 0, y: 0)
    ) {
        self.blink = blink
        self.lidColour = lidColour
        self.stillLidPixels = stillLidPixels
        self.breathing = breathing
        self.behind = behind
        self.front = front
        self.characterAt = characterAt
    }

    public func effect(_ layer: TrackerAvatarLayer) -> TrackerAvatarTrack? {
        switch layer {
        case .behind: behind
        case .front: front
        case .character: nil
        }
    }
}

/// An idle fidget: a track of idle frames, played in place. Its name is its key in `animation.json`. It may also play an effect over
/// (`front`) or under (`behind`) the figure, a track of `01-idle-fidget-<name>-<layer>-f<n>` art on the idle's canvas. An effect track
/// starts with the fidget and ends with it, so it runs as long as the figure's track.
public struct TrackerAvatarIdleFidget: Equatable, Sendable {
    public let name: String
    public let track: TrackerAvatarTrack
    public let behind: TrackerAvatarTrack?
    public let front: TrackerAvatarTrack?

    public init(name: String, track: TrackerAvatarTrack, behind: TrackerAvatarTrack? = nil, front: TrackerAvatarTrack? = nil) {
        self.name = name
        self.track = track
        self.behind = behind
        self.front = front
    }

    /// The idle frames the fidget plays, in order.
    public var frames: [Int] {
        track.steps.map(\.frame)
    }

    /// The fidget's effect track for `layer`; nil for a layer it has none for, and for the figure itself (`track`).
    public func effect(_ layer: TrackerAvatarLayer) -> TrackerAvatarTrack? {
        switch layer {
        case .behind: behind
        case .front: front
        case .character: nil
        }
    }
}

/// How a pose's art plays: idle draws as layers (or cycles a loop, when its file gives it one), a one-shot plays once, and the other
/// poses cycle a loop.
public enum TrackerAvatarPlayKind: Equatable, Sendable {
    case layers
    case loop
    case oneShot
}

/// Why a class's `animation.json` can't drive the avatar. Any of these shows no avatar for the class.
public enum TrackerAvatarAnimationError: Error, Equatable {
    case unsupportedVersion(Int)
    case unknownPose(String)
    case missingPose(String)
    /// A class's file names both the bow and talking, or neither.
    case notOneOfBowAndTalking
    /// A pose's blocks don't match how it plays: an enter or a finish on a pose without a loop (a one-shot, or idle), a loop on a
    /// one-shot, or a one-shot on a steady pose.
    case misplacedBlock(String)
    /// The eye row, eye columns and lid colour must be complete when the legacy shorthand is used.
    case incompleteEyes
    /// Idle or breathing frame lid pixels must be non-empty, unique, and non-negative.
    case invalidLidPixels(String)
    /// A breathing track has an invalid file, duration or resume frame.
    case invalidBreathing(String)
    /// Blinking is enabled, but a still or breathing frame has no lid stencil.
    case missingLidStencil(String)
    /// A pose has a bubble anchor but isn't calling out, the only pose that draws the shared bubble.
    case misplacedBubble(String)
    /// The idle's `character_at` has a negative coordinate.
    case invalidAnchor(String)
    /// A pose has a strike frame but doesn't strike: only a release and a catch move.
    case misplacedStrike(String)
    /// A pose's strike frame isn't a frame of its one-shot's character track.
    case unknownStrikeFrame(String)
    /// A pose's stance keys don't fit: the three come together, on a pose with an enter and a finish, and each step count is at
    /// least 1 and below its block's character steps.
    case invalidStance(String)
    case unknownLayer(String)
    /// A track with no steps, a step that isn't a frame shown for a positive time, or a block with no character track.
    case invalidTrack(String)
    /// The eye columns are two numbers, the first and the last included.
    case invalidEyeColumns
    /// The lid colour is `#rrggbb`.
    case invalidLidColour
    /// A familiar's `scale` is a percentage above 0 and at most 150; it may have a decimal part.
    case invalidScale(Double)
    /// The playback speed is a finite number above 0.
    case invalidSpeed(Double)
    /// A small size's `entrance` doesn't fit how the entrance plays: see `TrackerAvatarEntrance`.
    case invalidEntrance(String)
}

/// A class's avatar art and timings, read from its `animation.json` (`Resources/Sprites/<class>/`). The file names its poses, and
/// each pose's blocks must fit how the avatar plays it, so a file that would leave the avatar without a timing fails to read.
/// Which art a session's avatar draws: a master's class art, or a worker's familiar (its master's class's). Each names its own poses.
public enum TrackerAvatarArtKind: Hashable, Sendable {
    case master
    case familiar

    /// The poses this kind's `animation.json` may name, and no others.
    public var poses: [TrackerAvatarPose] {
        switch self {
        case .master: TrackerAvatarPose.masterPoses
        case .familiar: TrackerAvatarPose.familiarPoses
        }
    }

    /// The poses this kind's `animation.json` must name. A familiar names all of its own.
    public var requiredPoses: [TrackerAvatarPose] {
        switch self {
        case .master: poses.filter { !TrackerAvatarPose.optionalMasterPoses.contains($0) }
        case .familiar: poses
        }
    }
}

/// One art file of a figure and the body column and foot row it is placed by.
public struct TrackerAvatarFigureFrame: Hashable, Sendable {
    /// The file's name without the extension.
    public let name: String
    public let bodyColumn: Int
    public let footRow: Int

    public init(name: String, bodyColumn: Int, footRow: Int) {
        self.name = name
        self.bodyColumn = bodyColumn
        self.footRow = footRow
    }
}
