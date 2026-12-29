import Foundation

public struct TrackerAvatarAnimation: Equatable, Sendable {
    /// The only `version` this build reads.
    public static let supportedVersion = 1
    /// How much faster than authored the app plays every class and familiar. The files keep their authored 0.1 s ticks; each step's
    /// seconds are divided by this as the file is read, so every track, block, breath and fidget keeps its timing relative to the others.
    public static let playbackSpeed = 1.15

    /// Idle's authored breathing and blink data. Nil when `01-idle` is an authored pose loop.
    public let idle: TrackerAvatarIdleAnimation?
    /// The fidgets an idle figure may play, by name. None when `01-idle` has a loop, which plays no fidgets.
    public let fidgets: [TrackerAvatarIdleFidget]
    /// The size the art draws at, in percent of one art pixel per point: a class always draws at 100; a familiar's file gives its own
    /// `scale` (50 when it has none), and each small size's folder under `company/` gives the scale it draws at in the Worker Log.
    public let scalePercent: Double
    /// A small size's entrance: the animation a familiar plays when a worker joins the Worker Log. Nil for a file with none, which
    /// is every class and a familiar's own folder.
    public let entrance: TrackerAvatarEntrance?
    private let poses: [TrackerAvatarPose: TrackerAvatarPoseAnimation]

    /// Reads and checks an `animation.json`: a class's (`.master`) or a familiar's (`.familiar`), which name their own poses. `speed`
    /// divides every authored duration (the app passes `playbackSpeed`); at 1 the file reads as authored.
    public init(data: Data, kind: TrackerAvatarArtKind = .master, speed: Double = 1) throws {
        guard speed.isFinite, speed > 0 else {
            throw TrackerAvatarAnimationError.invalidSpeed(speed)
        }
        let decoder = JSONDecoder()
        decoder.userInfo[TrackerAvatarStep.speedKey] = speed
        let file = try decoder.decode(File.self, from: data)
        guard file.version == Self.supportedVersion else {
            throw TrackerAvatarAnimationError.unsupportedVersion(file.version)
        }
        var poses: [TrackerAvatarPose: TrackerAvatarPoseAnimation] = [:]
        for (name, pose) in file.poses {
            guard let kindOfPose = kind.poses.first(where: { $0.resourceName == name }) else {
                throw TrackerAvatarAnimationError.unknownPose(name)
            }
            poses[kindOfPose] = try Self.poseAnimation(pose, named: name, kind: kindOfPose)
        }
        for pose in kind.requiredPoses where poses[pose] == nil {
            throw TrackerAvatarAnimationError.missingPose(pose.resourceName)
        }
        // A turn closes on the bow, or the figure talks as it speaks: a class ships exactly one of them.
        if kind == .master, (poses[.bow] == nil) == (poses[.talking] == nil) {
            throw TrackerAvatarAnimationError.notOneOfBowAndTalking
        }
        self.poses = poses
        scalePercent = try Self.scalePercent(file.scale, kind: kind)
        entrance = try Self.readEntrance(file.entrance, speed: speed)
        // Barbarian's authored idle loop keeps its existing frame-loop behavior and does not read layered-idle metadata.
        if poses[.idle]?.loop != nil {
            idle = nil
            fidgets = []
            return
        }
        idle = try Self.idle(file.idle)
        fidgets = try (file.fidgets ?? [:]).sorted { $0.key < $1.key }.map { name, fidget in
            try Self.fidget(fidget, named: name)
        }
    }

    /// The pose's art and timings. Nil for a pose the file leaves out: a familiar names every one of its poses, a class every
    /// one but those it may omit (`TrackerAvatarPose.optionalMasterPoses`).
    public func animation(for pose: TrackerAvatarPose) -> TrackerAvatarPoseAnimation? {
        poses[pose]
    }

    /// The art files, by name without the extension, of the figure at rest: the still and each breathing frame of a layered idle, or each
    /// frame of a looping idle's character track. Fidget frames and effect layers are left out: they draw past the figure's rest.
    public var idleRestFrameNames: [String] {
        let base = TrackerAvatarPose.idle.resourceName
        var names: [String]
        if let loop = poses[.idle]?.loop {
            names = loop.character.steps.map { "\(base)-f\($0.frame)" }
        } else {
            names = ["\(base)-f1"] + (idle?.breathing?.frames ?? []).map { ($0.file as NSString).deletingPathExtension }
        }
        var seen: Set<String> = []
        return names.filter { seen.insert($0).inserted }
    }

    /// The frames the Battle Report's figure measures its width and height from: the idle's rest frames (the still and each breathing
    /// frame), each once. Every other pose, the fidgets and the effect layers are left out (decided 2026-12-11, the v6 design's inset): they may
    /// draw past the slot and over the field's text for as long as they play.
    public var figureFrames: [TrackerAvatarFigureFrame] {
        guard let idle = poses[.idle] else { return [] }
        var seen: Set<TrackerAvatarFigureFrame> = []
        return idleRestFrameNames.compactMap { name in
            let frame = TrackerAvatarFigureFrame(name: name, bodyColumn: idle.bodyColumn, footRow: idle.footRow)
            return seen.insert(frame).inserted ? frame : nil
        }
    }

    /// How long a one-shot plays: its `once` block's length. Zero for a pose that doesn't play once.
    public func onceSeconds(for pose: TrackerAvatarPose) -> TimeInterval {
        poses[pose]?.once?.seconds ?? 0
    }

    /// A fidget's figure track and its effect tracks. An effect track must run as long as the figure's, so it starts and ends with the fidget.
    private static func fidget(_ file: File.Fidget, named name: String) throws -> TrackerAvatarIdleFidget {
        guard let track = TrackerAvatarTrack(steps: file.character) else {
            throw TrackerAvatarAnimationError.invalidTrack("fidget \(name)")
        }
        var effects: [TrackerAvatarLayer: TrackerAvatarTrack] = [:]
        for (layer, steps) in [(TrackerAvatarLayer.behind, file.behind), (.front, file.front)] {
            guard let steps else {
                continue
            }
            guard let effect = TrackerAvatarTrack(steps: steps), abs(effect.seconds - track.seconds) <= 1e-9 else {
                throw TrackerAvatarAnimationError.invalidTrack("fidget \(name) \(layer.rawValue)")
            }
            effects[layer] = effect
        }
        return TrackerAvatarIdleFidget(name: name, track: track, behind: effects[.behind], front: effects[.front])
    }

    private static func idle(_ file: File.Idle?) throws -> TrackerAvatarIdleAnimation {
        guard let file else {
            return TrackerAvatarIdleAnimation(blink: false, lidColour: nil, stillLidPixels: [], breathing: nil)
        }
        let legacyPixels = try shorthandPixels(row: file.eyeRow, columns: file.eyeColumns, named: "idle")
        let stillPixels = try pixels(file.lidPixels, named: "idle") ?? legacyPixels ?? []
        let needsColour = file.lidPixels != nil || legacyPixels != nil || file.breathing != nil
        let lidColour: TrackerAvatarColour?
        if let lidHex = file.lidColour {
            guard let colour = TrackerAvatarColour(hex: lidHex) else {
                throw TrackerAvatarAnimationError.invalidLidColour
            }
            lidColour = colour
        } else if needsColour {
            throw TrackerAvatarAnimationError.incompleteEyes
        } else {
            lidColour = nil
        }
        let breathing = try breathingTrack(file.breathing, fallback: legacyPixels)
        let hasAnyStencil = breathing?.frames.contains(where: { !$0.lidPixels.isEmpty }) ?? !stillPixels.isEmpty
        let hasCompleteStencil = breathing?.frames.allSatisfy { !$0.lidPixels.isEmpty } ?? !stillPixels.isEmpty
        let blink = file.blink ?? hasAnyStencil
        guard !blink || hasCompleteStencil else {
            throw TrackerAvatarAnimationError.missingLidStencil("idle")
        }
        let behind = try track(file.behind, named: "idle behind")
        let front = try track(file.front, named: "idle front")
        let characterAt = file.characterAt ?? File.Pixel(x: 0, y: 0)
        guard characterAt.x >= 0, characterAt.y >= 0 else {
            throw TrackerAvatarAnimationError.invalidAnchor("idle character_at")
        }
        return TrackerAvatarIdleAnimation(
            blink: blink, lidColour: lidColour, stillLidPixels: stillPixels, breathing: breathing,
            behind: behind, front: front, characterAt: TrackerAvatarPixel(x: characterAt.x, y: characterAt.y)
        )
    }

    private static func breathingTrack(
        _ file: File.Idle.Breathing?, fallback: [TrackerAvatarPixel]?
    ) throws -> TrackerAvatarBreathing? {
        guard let file else {
            return nil
        }
        guard isBreathingFile(file.resumeFrame), !file.frames.isEmpty else {
            throw TrackerAvatarAnimationError.invalidBreathing("resume_frame must name a breathing PNG and frames must not be empty")
        }
        var frames: [TrackerAvatarBreathingFrame] = []
        for frame in file.frames {
            guard isBreathingFile(frame.file), frame.seconds.isFinite, frame.seconds > 0 else {
                throw TrackerAvatarAnimationError.invalidBreathing("\(frame.file) needs a breathing PNG filename and positive finite seconds")
            }
            let shorthand = try shorthandPixels(row: frame.eyeRow, columns: frame.eyeColumns, named: frame.file)
            let stencil = try pixels(frame.lidPixels, named: frame.file) ?? shorthand ?? fallback ?? []
            frames.append(TrackerAvatarBreathingFrame(
                file: frame.file,
                seconds: frame.seconds,
                eyeRow: frame.eyeRow,
                eyeColumns: frame.eyeColumns,
                lidPixels: stencil
            ))
        }
        guard frames.contains(where: { $0.file == file.resumeFrame }) else {
            throw TrackerAvatarAnimationError.invalidBreathing("resume_frame \(file.resumeFrame) is not in frames")
        }
        guard let breathing = TrackerAvatarBreathing(resumeFrame: file.resumeFrame, frames: frames) else {
            throw TrackerAvatarAnimationError.invalidBreathing("resume_frame must name a frame and every frame needs positive finite seconds")
        }
        return breathing
    }

    private static func isBreathingFile(_ file: String) -> Bool {
        file.hasPrefix("01-idle-breath-") && file.dropFirst("01-idle-breath-".count).hasSuffix(".png")
            && file.dropFirst("01-idle-breath-".count).dropLast(".png".count).isEmpty == false
            && !file.contains("/") && !file.contains("\\")
    }

    private static func shorthandPixels(row: Int?, columns: [Int]?, named: String) throws -> [TrackerAvatarPixel]? {
        guard row != nil || columns != nil else {
            return nil
        }
        guard let row, let columns else {
            throw TrackerAvatarAnimationError.incompleteEyes
        }
        guard row >= 0, !columns.isEmpty, columns.allSatisfy({ $0 >= 0 }), Set(columns).count == columns.count else {
            throw TrackerAvatarAnimationError.invalidBreathing("\(named) has invalid eye coordinates")
        }
        if named == "idle" {
            guard columns.count == 2, columns[0] <= columns[1] else {
                throw TrackerAvatarAnimationError.invalidEyeColumns
            }
            return (columns[0]...columns[1]).map { TrackerAvatarPixel(x: $0, y: row) }
        }
        return columns.map { TrackerAvatarPixel(x: $0, y: row) }
    }

    private static func pixels(_ values: [[Int]]?, named: String) throws -> [TrackerAvatarPixel]? {
        guard let values else {
            return nil
        }
        guard !values.isEmpty else {
            throw TrackerAvatarAnimationError.invalidLidPixels(named)
        }
        var seen = Set<TrackerAvatarPixel>()
        var result: [TrackerAvatarPixel] = []
        for pair in values {
            guard pair.count == 2, pair[0] >= 0, pair[1] >= 0 else {
                throw TrackerAvatarAnimationError.invalidLidPixels(named)
            }
            let pixel = TrackerAvatarPixel(x: pair[0], y: pair[1])
            guard seen.insert(pixel).inserted else {
                throw TrackerAvatarAnimationError.invalidLidPixels(named)
            }
            result.append(pixel)
        }
        return result
    }

    private static func poseAnimation(_ pose: File.Pose, named name: String, kind: TrackerAvatarPose) throws -> TrackerAvatarPoseAnimation {
        let loop = try block(pose.loop, named: name)
        let enter = try block(pose.enter, named: name)
        let finish = try block(pose.finish, named: name)
        let once = try block(pose.once, named: name)
        let fitsItsKind: Bool
        switch kind.playKind {
        case .layers: fitsItsKind = once == nil
        case .loop: fitsItsKind = loop != nil && once == nil
        case .oneShot: fitsItsKind = once != nil && loop == nil
        }
        guard fitsItsKind, (enter == nil && finish == nil) || kind.playKind == .loop else {
            throw TrackerAvatarAnimationError.misplacedBlock(name)
        }
        guard pose.bubble == nil || kind == .callingOut else {
            throw TrackerAvatarAnimationError.misplacedBubble(name)
        }
        if let strikeFrame = pose.strikeFrame {
            guard TrackerAvatarMotion.strikePixels(for: kind) != nil, let once else {
                throw TrackerAvatarAnimationError.misplacedStrike(name)
            }
            guard once.character.steps.contains(where: { $0.frame == strikeFrame }) else {
                throw TrackerAvatarAnimationError.unknownStrikeFrame(name)
            }
        }
        let stance = try stance(pose, named: name, enter: enter, finish: finish)
        return TrackerAvatarPoseAnimation(
            footRow: pose.footRow,
            bodyColumn: pose.bodyColumn,
            loop: loop,
            enter: enter,
            finish: finish,
            once: once,
            strikeFrame: pose.strikeFrame,
            bubble: pose.bubble.map { TrackerAvatarPixel(x: $0.x, y: $0.y) },
            bubbleTail: pose.bubble?.tail ?? .left,
            stance: stance
        )
    }

    /// The pose's stance, with its step counts read as times on the enter's and the finish's character tracks; nil for a pose with
    /// none of the three keys.
    private static func stance(
        _ pose: File.Pose, named name: String, enter: TrackerAvatarBlock?, finish: TrackerAvatarBlock?
    ) throws -> TrackerAvatarStance? {
        guard pose.stance != nil || pose.stanceEnterSteps != nil || pose.stanceFinishSteps != nil else {
            return nil
        }
        guard let stance = pose.stance, let enterSteps = pose.stanceEnterSteps, let finishSteps = pose.stanceFinishSteps,
              let enter = enter?.character, let finish = finish?.character,
              enterSteps >= 1, enterSteps < enter.steps.count, finishSteps >= 1, finishSteps < finish.steps.count else {
            throw TrackerAvatarAnimationError.invalidStance(name)
        }
        return TrackerAvatarStance(
            name: stance, enterCut: enter.starts[enterSteps], finishCut: finish.starts[finish.steps.count - finishSteps]
        )
    }

    /// A track from its steps; nil when the file gives none. A track that is there must be a good one.
    private static func track(_ steps: [TrackerAvatarStep]?, named name: String) throws -> TrackerAvatarTrack? {
        guard let steps else {
            return nil
        }
        guard let track = TrackerAvatarTrack(steps: steps) else {
            throw TrackerAvatarAnimationError.invalidTrack(name)
        }
        return track
    }

    private static func block(_ tracks: [String: [TrackerAvatarStep]]?, named name: String) throws -> TrackerAvatarBlock? {
        guard let tracks else {
            return nil
        }
        var layers: [TrackerAvatarLayer: TrackerAvatarTrack] = [:]
        for (key, steps) in tracks {
            guard let layer = TrackerAvatarLayer(rawValue: key) else {
                throw TrackerAvatarAnimationError.unknownLayer(key)
            }
            guard let track = TrackerAvatarTrack(steps: steps) else {
                throw TrackerAvatarAnimationError.invalidTrack("\(name) \(key)")
            }
            layers[layer] = track
        }
        guard let character = layers[.character] else {
            throw TrackerAvatarAnimationError.invalidTrack("\(name) has no character track")
        }
        return TrackerAvatarBlock(character: character, behind: layers[.behind], front: layers[.front])
    }

    /// The file as JSON spells it. Its names and shapes are checked in `init(data:)`.
    private static func scalePercent(_ scale: Double?, kind: TrackerAvatarArtKind) throws -> Double {
        switch kind {
        case .master:
            return 100
        case .familiar:
            // A company's largest size is 1.5 times a familiar's designed scale: the War Hound's 82% is 123% there, the largest.
            let percent = scale ?? 50
            guard percent > 0, percent <= 150 else {
                throw TrackerAvatarAnimationError.invalidScale(percent)
            }
            return percent
        }
    }

    /// A small size's entrance, read in the file's own shape. Its parts are named, and drawn in name order.
    private static func readEntrance(_ file: File.Entrance?, speed: Double) throws -> TrackerAvatarEntrance? {
        guard let file else {
            return nil
        }
        let origin: TrackerAvatarEntrance.Origin
        switch file.origin {
        case nil: origin = .init(x: 0, y: 0)
        case let values? where values.count == 2: origin = .init(x: values[0], y: values[1])
        default: throw TrackerAvatarAnimationError.invalidEntrance("origin is not an x and a y")
        }
        let parts = try file.parts.map { name, steps in
            TrackerAvatarEntrance.Part(name: name, steps: try steps.map { step in
                try step.map(entranceStep)
            })
        }
        return try TrackerAvatarEntrance(tick: file.tick, origin: origin, parts: parts, behind: file.behind, front: file.front, speed: speed)
    }

    private static func entranceStep(_ step: File.Entrance.Step) throws -> TrackerAvatarEntrance.Step {
        var window: TrackerAvatarEntrance.Window?
        if let rect = step.rect {
            guard rect.count == 4 else {
                throw TrackerAvatarAnimationError.invalidEntrance("a window is not x0, y0, x1, y1")
            }
            window = .init(x0: rect[0], y0: rect[1], x1: rect[2], y1: rect[3])
        }
        return TrackerAvatarEntrance.Step(image: step.image, dx: step.dx ?? 0, dy: step.dy ?? 0, window: window)
    }
}

/// A step reads as `[frame, seconds]`, two values and no more. Its seconds are divided by the decoder's playback speed.
extension TrackerAvatarStep: Decodable {
    /// The decoder's `userInfo` key for the playback speed that divides every authored duration; absent reads as 1.
    static let speedKey = CodingUserInfoKey(rawValue: "questmaster.avatar.speed")!

    static func speed(of decoder: Decoder) -> Double {
        decoder.userInfo[speedKey] as? Double ?? 1
    }

    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        let frame = try container.decode(Int.self)
        let seconds = try container.decode(TimeInterval.self)
        guard container.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "a step is [frame, seconds]")
        }
        self.init(frame: frame, seconds: seconds / Self.speed(of: decoder))
    }
}

/// The art an avatar draws from: a class's (`.master`) or a familiar's (`.familiar`), by class id. The class id is the folder name in
/// `Resources/Sprites` or `Resources/Familiars`.
public struct TrackerAvatarArtKey: Hashable, Sendable {
    public let kind: TrackerAvatarArtKind
    public let classID: String

    public init(kind: TrackerAvatarArtKind, classID: String) {
        self.kind = kind
        self.classID = classID
    }
}

/// The avatar art the app has. A master whose class has art shows that class's avatar; a worker whose master's class has a familiar
/// shows that familiar. A shell, a session with no known class, and anything without art show none.
public struct TrackerAvatarCatalog: Sendable {
    private let animations: [TrackerAvatarArtKey: TrackerAvatarAnimation]

    /// `animations` are the classes' art and `familiars` the familiars', each by class id.
    public init(animations: [String: TrackerAvatarAnimation], familiars: [String: TrackerAvatarAnimation] = [:]) {
        var art: [TrackerAvatarArtKey: TrackerAvatarAnimation] = [:]
        for (classID, animation) in animations {
            art[TrackerAvatarArtKey(kind: .master, classID: classID)] = animation
        }
        for (classID, animation) in familiars {
            art[TrackerAvatarArtKey(kind: .familiar, classID: classID)] = animation
        }
        self.animations = art
    }

    /// The art the session's avatar draws from, when it has any: a master's class art, or a worker's familiar.
    public func art(for session: TrackerSession?) -> TrackerAvatarArtKey? {
        art(for: session.flatMap { SessionPortrait(session: $0) })
    }

    /// The art a session's portrait draws from: its class's for a master, its master's class's familiar for a worker.
    public func art(for portrait: SessionPortrait?) -> TrackerAvatarArtKey? {
        guard let portrait else {
            return nil
        }
        let key: TrackerAvatarArtKey
        switch portrait {
        case .master(let sessionClass?):
            key = TrackerAvatarArtKey(kind: .master, classID: sessionClass.rawValue)
        case .familiar(let sessionClass):
            key = TrackerAvatarArtKey(kind: .familiar, classID: sessionClass.rawValue)
        case .master(nil):
            return nil
        }
        return animations[key] == nil ? nil : key
    }

    /// The class id of a master whose class has art; nil for any other session, a worker included.
    public func classID(for session: TrackerSession?) -> String? {
        guard let key = art(for: session), key.kind == .master else {
            return nil
        }
        return key.classID
    }

    /// The animation of the session's avatar, when it has art.
    public func animation(for session: TrackerSession?) -> TrackerAvatarAnimation? {
        art(for: session).flatMap { animations[$0] }
    }
}
