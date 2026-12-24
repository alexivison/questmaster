import AppKit
import QuestmasterCore

/// A track of named idle PNGs as one discrete Core Animation loop.
private enum TrackerAvatarIdleFramesAnimation {
    static func make(images: [CGImage], durations: [TimeInterval]) -> CAKeyframeAnimation? {
        guard images.count == durations.count, let first = images.first,
              durations.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            return nil
        }
        let period = durations.reduce(0, +)
        guard period.isFinite, period > 0 else {
            return nil
        }
        var starts: [TimeInterval] = []
        var start: TimeInterval = 0
        for step in durations {
            starts.append(start)
            start += step
        }
        let frames = CAKeyframeAnimation(keyPath: "contents")
        frames.values = images + [first]
        frames.keyTimes = (starts + [period]).map { NSNumber(value: $0 / period) }
        frames.calculationMode = .discrete
        frames.duration = period
        frames.repeatCount = .infinity
        return frames
    }
}

/// The Core Animation keys the rigs add their motion under, so a rig's stop removes only its own motion.
enum TrackerAvatarMotionKey {
    static let frames = "avatar-frames"
    static let move = "avatar-move"
    static let lids = "avatar-lids"
}

/// The layer properties the avatar changes: a show, a pose's frame, a placement. Core Animation animates an implicit change to
/// each of them over 0.25 s, and a change to contents cross-dissolves from the old frame into the new one. The rigs' layers take
/// these at once instead. The rigs' own motion (frames, breath, moves) is explicit, so it still runs.
enum TrackerAvatarLayerActions {
    static let immediate: [String: CAAction] = [
        "contents": NSNull(),
        "position": NSNull(),
        "bounds": NSNull(),
        "hidden": NSNull(),
        "opacity": NSNull(),
    ]
}

/// One pose's drawing on the sprite's frame: idle art or a pose's frame set.
@MainActor
protocol TrackerAvatarPoseRig: AnyObject {
    /// The whole sprite. Shows and hides as one.
    var root: CALayer { get }
    /// Lays the sprite out in `bounds`, with its body and feet placed.
    func place(in bounds: CGRect, scale: CGFloat)
    /// Starts the pose's own motion. Calls on a running rig change nothing.
    func startMotion()
    /// Stops the pose's motion.
    func stopMotion()
    /// Shows the eyelids over the eyes. Only an idle with eyes has lids; any other rig ignores it.
    func setLids(shown: Bool)
}

@MainActor
extension TrackerAvatarPoseRig {
    /// Frames the sprite (`pixels` on its canvas) with its body centre column (`bodyColumn`) on the centre column of `bounds`,
    /// and its feet (`footRow`) on the baseline at the bottom edge. Rows below the feet hang under the baseline.
    func placeRoot(pixels: CGSize, footRow: Int, bodyColumn: Int, in bounds: CGRect, scale: CGFloat) {
        let pixel = scale
        let hang = (pixels.height - 1 - CGFloat(footRow)) * pixel
        let size = CGSize(width: pixels.width * pixel, height: pixels.height * pixel)
        root.frame = CGRect(x: bounds.midX - CGFloat(bodyColumn) * pixel, y: bounds.minY - hang, width: size.width, height: size.height)
    }

    /// Shows the rig at once. A pose change snaps, so there is no fade.
    func show() {
        root.isHidden = false
    }

    /// Hides the rig and stops its motion.
    func hide() {
        stopMotion()
        root.isHidden = true
    }
}

/// Idle's still frame, optional PixelLab breathing loop and blink stencil. Core Animation advances both layers on the render server.
@MainActor
final class TrackerAvatarIdleRig: TrackerAvatarPoseRig {
    let root = CALayer()
    let character = CALayer()
    let lids: CALayer?
    private let placement: TrackerAvatarPoseAnimation
    private let idle: TrackerAvatarIdleAnimation
    private let stillArt: TrackerAvatarIdleFrameArt
    private let breathingArt: [TrackerAvatarIdleFrameArt]?

    var canBlink: Bool {
        idle.blink && lids != nil
    }

    init?(placement: TrackerAvatarPoseAnimation, sprites: TrackerAvatarSprites) {
        guard let idle = sprites.animation.idle, let stillArt = sprites.idleStillArt else {
            return nil
        }
        let breathingArt = sprites.idleBreathingArt
        self.placement = placement
        self.idle = idle
        self.stillArt = stillArt
        self.breathingArt = breathingArt
        let hasLids = stillArt.lids != nil || breathingArt?.contains(where: { $0.lids != nil }) == true
        lids = hasLids ? CALayer() : nil
        root.addSublayer(character)
        if let lids {
            root.addSublayer(lids)
            lids.name = TrackerAvatarMotionKey.lids
            lids.contents = stillArt.lids
            lids.opacity = 0
        }
        character.contents = stillArt.image
        for part in [root, character] + (lids.map { [$0] } ?? []) {
            part.actions = TrackerAvatarLayerActions.immediate
            part.magnificationFilter = .nearest
            part.minificationFilter = .nearest
        }
    }

    func place(in bounds: CGRect, scale: CGFloat) {
        placeRoot(
            pixels: CGSize(width: stillArt.image.width, height: stillArt.image.height),
            footRow: placement.footRow,
            bodyColumn: placement.bodyColumn,
            in: bounds,
            scale: scale
        )
        character.frame = root.bounds
        lids?.frame = root.bounds
    }

    func startMotion() {
        guard character.animation(forKey: TrackerAvatarMotionKey.frames) == nil, let breathingArt else {
            return
        }
        let images = breathingArt.map(\.image)
        let durations = breathingArt.map { $0.definition.seconds * Motion.slowdown }
        guard let frames = TrackerAvatarIdleFramesAnimation.make(images: images, durations: durations) else {
            return
        }
        character.contents = images.first
        lids?.contents = breathingArt.first?.lids ?? stillArt.lids
        character.add(frames, forKey: TrackerAvatarMotionKey.frames)
        if let lids {
            let stencilImages = breathingArt.compactMap { $0.lids ?? transparentLidImage(size: stillArt.image) }
            if let stencilFrames = TrackerAvatarIdleFramesAnimation.make(images: stencilImages, durations: durations) {
                lids.add(stencilFrames, forKey: TrackerAvatarMotionKey.frames)
            }
        }
    }

    func stopMotion() {
        character.removeAnimation(forKey: TrackerAvatarMotionKey.frames)
        lids?.removeAnimation(forKey: TrackerAvatarMotionKey.frames)
        character.contents = stillArt.image
        lids?.contents = stillArt.lids
        lids?.opacity = 0
    }

    func setLids(shown: Bool) {
        lids?.opacity = shown ? 1 : 0
    }

    private func transparentLidImage(size: CGImage) -> CGImage? {
        TrackerAvatarSprites.lidImage(size: CGSize(width: size.width, height: size.height), pixels: [], colour: idle.lidColour ?? TrackerAvatarColour(rgb: 0))
    }
}

/// An idle's effect layer (`idle.front` or `idle.behind`): a looping track of `01-idle-<layer>-f<n>` art over or under the figure, on its
/// own clock. It stays on screen through a fidget, since it is not part of the figure's frames, and rests on its first frame wherever
/// motion is off. Its canvas may be larger than the figure's, so it is placed by where the figure's canvas falls on it.
@MainActor
final class TrackerAvatarIdleEffectRig: TrackerAvatarPoseRig {
    let root = CALayer()
    private let track: TrackerAvatarTrack
    private let images: [CGImage]
    private let placement: TrackerAvatarPoseAnimation
    private let figureAt: TrackerAvatarPixel

    /// Nil when the idle has no such effect, or a frame its track names has no art.
    init?(kind: TrackerAvatarLayer, placement: TrackerAvatarPoseAnimation, sprites: TrackerAvatarSprites) {
        guard let idle = sprites.animation.idle, let track = idle.effect(kind), sprites.idleFrame(1) != nil else {
            return nil
        }
        let images = track.steps.compactMap { sprites.frame(.idle, kind, $0.frame) }
        guard images.count == track.steps.count, !images.isEmpty else {
            return nil
        }
        self.track = track
        self.images = images
        self.placement = placement
        figureAt = idle.characterAt
        root.actions = TrackerAvatarLayerActions.immediate
        root.magnificationFilter = .nearest
        root.minificationFilter = .nearest
        // The figure's rigs sit at 0: a behind effect draws under them, a front effect over.
        root.zPosition = kind == .behind ? -1 : 1
        root.contents = images[0]
    }

    func place(in bounds: CGRect, scale: CGFloat) {
        let canvas = CGSize(width: images[0].width, height: images[0].height)
        placeRoot(pixels: canvas, footRow: placement.footRow + figureAt.y, bodyColumn: placement.bodyColumn + figureAt.x, in: bounds, scale: scale)
    }

    func startMotion() {
        guard root.animation(forKey: TrackerAvatarMotionKey.frames) == nil,
              let frames = TrackerAvatarFramesAnimation.make(images: images, track: track, duration: track.seconds, looping: true)
        else {
            return
        }
        frames.repeatCount = .infinity
        root.add(frames, forKey: TrackerAvatarMotionKey.frames)
    }

    func stopMotion() {
        root.removeAnimation(forKey: TrackerAvatarMotionKey.frames)
        root.contents = images[0]
    }

    func setLids(shown: Bool) {}
}

/// A pose drawn as frames. Its loop cycles, or its one-shot plays once. Each layer plays its own track on its own clock: the
/// character, a `behind` effect that stays put, and a `front` effect that moves with the figure. The figure (the character and any
/// front effect) is one layer, which the pose's moves carry. A finish or an enter sets each layer to its frame at the
/// elapsed time the director gives. The render server runs the animations as discrete keyframes on the layers' contents and position.
@MainActor
final class TrackerAvatarFrameRig: TrackerAvatarPoseRig {
    let pose: TrackerAvatarPose
    /// The whole sprite, placed by its anchor. It holds the effect drawn behind and the figure.
    let root = CALayer()
    /// The character and any effect in front of him: the layer the pose's moves carry.
    let figure = CALayer()
    let behind = CALayer()
    let character = CALayer()
    let front = CALayer()
    /// The shared bubble, on a calling-out pose's anchor. It sits over the figure and its front effect, and shows with the pose.
    let bubble = CALayer()
    private let placement: TrackerAvatarPoseAnimation
    /// The pose's crop and shared bubble, and every frame its blocks name by layer and number: all taken from the cache when the rig is
    /// built, so the rig holds its art itself and a later eviction does not blank it.
    private let crop: TrackerCompanyCrop?
    private let bubbleImage: CGImage?
    private let images: [TrackerAvatarLayer: [Int: CGImage]]
    /// The block the pose plays: its loop, or its one-shot.
    private let block: TrackerAvatarBlock
    /// Set once a one-shot has started in this showing, so it plays once.
    private var oneShotStarted = false
    /// The scale its last placement drew at, so a move steps in the same units.
    private var scale: CGFloat = TrackerAvatarDesign.pixelPoints

    /// Nil when the pose plays no frames, or a frame its blocks need is not in the cache: the rig is built once the pose is ready.
    init?(pose: TrackerAvatarPose, placement: TrackerAvatarPoseAnimation, sprites: TrackerAvatarSprites) {
        guard let block = placement.loop ?? placement.once, let images = Self.images(pose, placement, sprites) else {
            return nil
        }
        self.pose = pose
        self.placement = placement
        self.images = images
        crop = sprites.crop(for: pose)
        bubbleImage = pose == .callingOut ? sprites.bubble : nil
        self.block = block
        root.addSublayer(behind)
        root.addSublayer(figure)
        root.addSublayer(bubble)
        figure.addSublayer(character)
        figure.addSublayer(front)
        bubble.contents = bubbleImage
        for layer in [root, figure, bubble, behind, character, front] {
            layer.actions = TrackerAvatarLayerActions.immediate
            layer.magnificationFilter = .nearest
            layer.minificationFilter = .nearest
        }
        for kind in TrackerAvatarLayer.allCases {
            self.layer(kind).contents = restImage(kind)
        }
    }

    /// Every frame the pose's blocks name, from the cache; nil when any has no art.
    private static func images(
        _ pose: TrackerAvatarPose, _ placement: TrackerAvatarPoseAnimation, _ sprites: TrackerAvatarSprites
    ) -> [TrackerAvatarLayer: [Int: CGImage]]? {
        var images: [TrackerAvatarLayer: [Int: CGImage]] = [:]
        for block in [placement.loop, placement.enter, placement.once, placement.finish].compactMap({ $0 }) {
            for layer in TrackerAvatarLayer.allCases {
                for step in block.track(for: layer)?.steps ?? [] where images[layer]?[step.frame] == nil {
                    guard let image = sprites.frame(pose, layer, step.frame) else {
                        return nil
                    }
                    images[layer, default: [:]][step.frame] = image
                }
            }
        }
        return images
    }

    private func frame(_ kind: TrackerAvatarLayer, _ number: Int) -> CGImage? {
        images[kind]?[number]
    }

    private func layer(_ kind: TrackerAvatarLayer) -> CALayer {
        switch kind {
        case .behind: behind
        case .character: character
        case .front: front
        }
    }

    /// The frame a layer rests on: the first frame of its track in the block. Nil for a layer the block doesn't play.
    private func restImage(_ kind: TrackerAvatarLayer) -> CGImage? {
        guard let frame = block.track(for: kind)?.steps.first?.frame else {
            return nil
        }
        return self.frame(kind, frame)
    }

    func place(in bounds: CGRect, scale: CGFloat) {
        self.scale = scale
        let canvas = restImage(.character).map { CGSize(width: $0.width, height: $0.height) } ?? .zero
        placeRoot(pixels: canvas, footRow: placement.footRow - (crop?.rect[1] ?? 0),
                  bodyColumn: placement.bodyColumn - (crop?.rect[0] ?? 0), in: bounds, scale: scale)
        let local = CGRect(origin: .zero, size: root.bounds.size)
        for layer in [behind, figure, character, front] {
            layer.frame = local
        }
        placeBubble(canvas: canvas, scale: scale)
    }

    /// Puts the bubble's bottom centre on the pose's anchor, in the canvas's own rows and columns (row 0 at the top), so it keeps the
    /// figure's place and never moves with its frames. Nothing is placed without an anchor or art.
    private func placeBubble(canvas: CGSize, scale: CGFloat) {
        guard let anchor = placement.bubble, let image = bubbleImage else {
            return
        }
        let pixel = scale
        let bottom = CGFloat(Int(canvas.height) - 1 - anchor.y + (crop?.rect[1] ?? 0)) * pixel
        bubble.transform = CATransform3DIdentity
        bubble.frame = CGRect(
            x: CGFloat(anchor.x - (crop?.rect[0] ?? 0) - image.width / 2) * pixel,
            y: bottom,
            width: CGFloat(image.width) * pixel,
            height: CGFloat(image.height) * pixel
        )
        // The anchor is the bubble's bottom centre, so flipping about the layer's centre keeps its box and only mirrors the art.
        if placement.bubbleTail == .right {
            bubble.transform = CATransform3DMakeScale(-1, 1, 1)
        }
    }

    func startMotion() {
        if pose.playKind == .oneShot {
            startOneShot()
        } else {
            startLoop()
        }
    }

    /// Stops the frames and the move, and shows the rest frames again, so a rig that stops (out of a window, under Reduce Motion, or
    /// hidden) rests on the pose.
    func stopMotion() {
        for kind in TrackerAvatarLayer.allCases {
            layer(kind).removeAnimation(forKey: TrackerAvatarMotionKey.frames)
            layer(kind).contents = restImage(kind)
        }
        figure.removeAnimation(forKey: TrackerAvatarMotionKey.move)
        oneShotStarted = false
    }

    /// Holds each layer on its finish frame at `elapsed` seconds into the finish. A finish plays in place. A pose without a finish
    /// shows nothing.
    func showFinish(elapsed: TimeInterval) {
        guard let finish = placement.finish else {
            return
        }
        showBlock(finish, elapsed: elapsed)
    }

    /// Holds each layer on its enter frame at `elapsed` seconds into the enter. Once the enter has run, `startMotion` starts the loop
    /// from its first frame. A pose without an enter shows nothing.
    func showEnter(elapsed: TimeInterval) {
        guard let enter = placement.enter else {
            return
        }
        showBlock(enter, elapsed: elapsed)
    }

    /// Sets each layer to its frame at `elapsed` seconds into `block`, which plays once and holds its last frame. A layer the block
    /// doesn't play is cleared, so no art from the loop lingers under it.
    private func showBlock(_ block: TrackerAvatarBlock, elapsed: TimeInterval) {
        for kind in TrackerAvatarLayer.allCases {
            layer(kind).removeAnimation(forKey: TrackerAvatarMotionKey.frames)
            layer(kind).contents = block.track(for: kind).flatMap { track in
                frame(kind, track.frame(at: elapsed, looping: false))
            }
        }
    }

    /// A frame pose has no eyelids.
    func setLids(shown: Bool) {}

    private func startLoop() {
        guard character.animation(forKey: TrackerAvatarMotionKey.frames) == nil else {
            return
        }
        for kind in TrackerAvatarLayer.allCases {
            guard let track = block.track(for: kind) else {
                continue
            }
            addFrames(of: kind, track: track, duration: track.seconds, looping: true)
        }
    }

    private func startOneShot() {
        guard !oneShotStarted else {
            return
        }
        oneShotStarted = true
        for kind in TrackerAvatarLayer.allCases {
            guard let track = block.track(for: kind) else {
                continue
            }
            // The layer rests on the follow-through, and plays the order: each frame from its start, and the last one holds.
            layer(kind).contents = track.steps.last.flatMap { frame(kind, $0.frame) }
            addFrames(of: kind, track: track, duration: block.seconds, looping: false)
        }
        addMove(TrackerAvatarMotion.steps(for: pose, in: placement), duration: block.seconds)
    }

    /// Plays a track's frames as discrete keyframes over `duration` (`TrackerAvatarFramesAnimation`): a loop cycles, and a one-shot
    /// plays once and holds its last frame.
    private func addFrames(of kind: TrackerAvatarLayer, track: TrackerAvatarTrack, duration: TimeInterval, looping: Bool) {
        let images = track.steps.compactMap { frame(kind, $0.frame) }
        guard let frames = TrackerAvatarFramesAnimation.make(images: images, track: track, duration: duration, looping: looping) else {
            return
        }
        frames.repeatCount = looping ? .infinity : 1
        layer(kind).add(frames, forKey: TrackerAvatarMotionKey.frames)
    }

    /// Plays Core's steps on the figure's x position as discrete keyframes: each step holds until the next, and the last one holds
    /// to the end. The move is additive, so it carries the figure off its anchor and back, and the anchor itself is never changed.
    /// A move already playing stays as it is.
    private func addMove(_ steps: [TrackerAvatarMoveStep], duration: TimeInterval) {
        guard let last = steps.last, figure.animation(forKey: TrackerAvatarMotionKey.move) == nil else {
            return
        }
        let pixel = Double(scale)
        // Each step holds until the next, and the last one holds to the end: its key at the duration is the terminal key.
        let offsets = (steps + [last]).map { NSNumber(value: Double($0.x) * pixel) }
        let move = CAKeyframeAnimation(keyPath: "position.x")
        move.isAdditive = true
        move.calculationMode = .discrete
        move.values = offsets
        move.keyTimes = (steps.map { $0.seconds / duration } + [1]).map { NSNumber(value: $0) }
        move.duration = duration
        figure.add(move, forKey: TrackerAvatarMotionKey.move)
    }
}

/// One of the idle fidgets: a frame of the idle pose, shown in place on the idle anchor, with the fidget's own effect layers (`behind` under
/// the figure, `front` over it) on the same canvas. The core decides which frames and when, all on one clock; each change lands as a snap,
/// so the sprite moves in whole frames on the core's steps. A frame whose art is missing shows nothing.
@MainActor
final class TrackerAvatarFidgetRig: TrackerAvatarPoseRig {
    let root = CALayer()
    private let behind = CALayer()
    private let character = CALayer()
    private let front = CALayer()
    private let placement: TrackerAvatarPoseAnimation
    /// The idle frames and the effect frames the fidgets name, taken from the cache when the rig is built (a frame with no art is absent).
    private let idleFrames: [Int: CGImage]
    private let effectFrames: [String: CGImage]
    private var bounds = CGRect.zero
    private var canvas = CGSize.zero
    private var scale: CGFloat = TrackerAvatarDesign.pixelPoints
    private var art: TrackerAvatarFidgetArt?

    private static func effectKey(_ fidget: String, _ layer: TrackerAvatarLayer, _ number: Int) -> String {
        "\(fidget)|\(layer.rawValue)|\(number)"
    }

    init(placement: TrackerAvatarPoseAnimation, sprites: TrackerAvatarSprites) {
        self.placement = placement
        var idleFrames: [Int: CGImage] = [:]
        var effectFrames: [String: CGImage] = [:]
        for fidget in sprites.animation.fidgets {
            for number in fidget.frames where idleFrames[number] == nil {
                idleFrames[number] = sprites.idleFrame(number)
            }
            for layer in [TrackerAvatarLayer.behind, .front] {
                for step in fidget.effect(layer)?.steps ?? [] {
                    effectFrames[Self.effectKey(fidget.name, layer, step.frame)] = sprites.fidgetEffectFrame(fidget.name, layer, step.frame)
                }
            }
        }
        self.idleFrames = idleFrames
        self.effectFrames = effectFrames
        for layer in [behind, character, front] {
            root.addSublayer(layer)
        }
        for layer in [root, behind, character, front] {
            layer.actions = TrackerAvatarLayerActions.immediate
            layer.magnificationFilter = .nearest
            layer.minificationFilter = .nearest
        }
    }

    /// Shows the fidget's frames on the idle anchor.
    func show(art: TrackerAvatarFidgetArt) {
        guard art != self.art else {
            return
        }
        self.art = art
        let image = idleFrames[art.frame]
        character.contents = image
        behind.contents = art.behind.flatMap { effectFrames[Self.effectKey(art.fidget, .behind, $0)] }
        front.contents = art.front.flatMap { effectFrames[Self.effectKey(art.fidget, .front, $0)] }
        canvas = image.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
        place(in: bounds, scale: scale)
    }

    func place(in bounds: CGRect, scale: CGFloat) {
        self.bounds = bounds
        self.scale = scale
        placeRoot(pixels: canvas, footRow: placement.footRow, bodyColumn: placement.bodyColumn, in: bounds, scale: scale)
        let local = CGRect(origin: .zero, size: root.bounds.size)
        for layer in [behind, character, front] {
            layer.frame = local
        }
    }

    /// A fidget has no motion of its own: the core steps its frames.
    func startMotion() {}

    func stopMotion() {}

    func setLids(shown: Bool) {}
}
