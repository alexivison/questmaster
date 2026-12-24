import AppKit
import QuestmasterCore
import SwiftUI

enum TrackerAvatarMetrics {
    /// The fixed avatar slot spans the tracker column: the plates and the PR badge column, the same width as the session banner.
    static let slotWidth = TrackerListMetrics.columnWidth
    /// The tallest idle figures, in sprite pixels above their soles.
    @MainActor static let tallestFigureHeight = tallestFigure(.master)
    @MainActor static let tallestFamiliarHeight = tallestFigure(.familiar)
    @MainActor static let slotHeight = slotHeight(for: TrackerAvatarSizing())

    @MainActor private static func tallestFigure(_ kind: TrackerAvatarArtKind) -> Int {
        TrackerAvatarLibrary.sprites.values.filter { $0.kind == kind }.compactMap(\.idleFigureHeight).max() ?? 0
    }

    /// Keep one height across class and session switches at the current sizes.
    @MainActor static func slotHeight(for sizing: TrackerAvatarSizing) -> CGFloat {
        let height = max(CGFloat(tallestFigureHeight) * sizing.masterPixel, CGFloat(tallestFamiliarHeight) * sizing.workerPixel)
        return CGFloat(TrackerTagLayout.reservedHeight(tallestFigure: Int(height.rounded(.up)), step: Int(Space.row)))
    }

    @MainActor static func sizing(
        attached: TrackerSpriteSize,
        displayScale: CGFloat, height: CGFloat, shellCount: Int
    ) -> TrackerAvatarSizing {
        let shells = shellCount == 0 ? 0 : TrackerShellMetrics.height(for: shellCount) + Space.section + TrackerListMetrics.verticalPadding
        let plateRoom = TrackerPlateDesign.topLevelSize.height + TrackerListMetrics.firstSectionTopInset
        let used = TrackerListMetrics.headerHeight + plateRoom + TrackerListMetrics.avatarClearance
            + TrackerListMetrics.avatarBannerGap + SelectedSessionTagMetrics.height + shells
        // Keep larger sizes from taking any more room from the list than the original slot did in a short window.
        let maximumHeight = max(slotHeight, ((height - used) / Space.row).rounded(.down) * Space.row)
        return TrackerAvatarSizing(
            masterPixel: attached.pixelPoints(for: .master, displayScale: displayScale, maximum: maximumHeight / CGFloat(max(1, tallestFigureHeight))),
            workerPixel: attached.pixelPoints(for: .worker, displayScale: displayScale, maximum: maximumHeight / CGFloat(max(1, tallestFamiliarHeight))),
            displayScale: displayScale
        )
    }
}

struct TrackerAvatarSizing: Equatable {
    var masterPixel = TrackerAvatarDesign.pixelPoints
    var workerPixel = TrackerAvatarDesign.familiarPixelPoints
    var displayScale: CGFloat = 2
}

/// The defaults used by the standard 2x Tracker and the standalone avatar previews.
enum TrackerAvatarDesign {
    static let pixelPoints = TrackerSpriteSize.standard.pixelPoints(for: .master, displayScale: 2)
    static let familiarPixelPoints = TrackerSpriteSize.standard.pixelPoints(for: .worker, displayScale: 2)
    /// How long the lids stay down. A blink snaps shut and open, so no motion step applies.
    static let blinkClosedSeconds: TimeInterval = 0.15
    static let blinkIntervalSeconds: ClosedRange<TimeInterval> = 3...6
}

/// A track's frames as one discrete animation of a layer's contents.
enum TrackerAvatarFramesAnimation {
    /// Each frame shows from its step's start, over `duration`, once. The last key closes the cycle: a looping track's first frame,
    /// so it joins up, and otherwise the last frame, which holds. A discrete keyframe holds each value only up to the next key, so
    /// the closing frame gets a key of its own. A caller that cycles sets how long it repeats.
    static func make(images: [CGImage], track: TrackerAvatarTrack, duration: TimeInterval, looping: Bool) -> CAKeyframeAnimation? {
        guard images.count == track.steps.count, let first = images.first, let last = images.last else {
            return nil
        }
        let frames = CAKeyframeAnimation(keyPath: "contents")
        frames.values = images + [looping ? first : last]
        frames.keyTimes = (track.starts + [duration]).map { NSNumber(value: $0 / duration) }
        frames.calculationMode = .discrete
        frames.duration = duration
        return frames
    }
}

/// A named idle image and its corresponding painted blink stencil.
struct TrackerAvatarIdleFrameArt {
    let definition: TrackerAvatarBreathingFrame
    let image: CGImage
    let lids: CGImage?
}

/// The class avatar in the tracker column, in its slot. `beat` is the director's beat count: it rises whenever a pose's cue
/// starts, so a one-shot that repeats on the same pose plays again. `finish` is how far into the pose's finish the avatar is, while it
/// finishes, and `enter` how far into the pose's enter, while it enters. `fidget` is the idle fidget's art, while he fidgets.
struct TrackerAvatarSlot: View {
    let pose: TrackerAvatarPose?
    var sprites: TrackerAvatarSprites?
    var fidget: TrackerAvatarFidgetArt?
    var beat = 0
    var finish: TimeInterval?
    var enter: TimeInterval?
    /// How far into a familiar's entrance in the Worker Log it is, while it plays. The entrance draws in place of the pose.
    var entrance: TimeInterval?
    /// Points a sprite pixel draws at, or nil for the sprites' own (a class's pixel, or a familiar's in the attached slot).
    var scale: CGFloat?
    var slotHeight: CGFloat = TrackerAvatarMetrics.slotHeight

    var body: some View {
        TrackerAvatar(pose: pose, sprites: sprites, fidget: fidget, beat: beat, finish: finish, enter: enter, entrance: entrance, scale: scale)
            .frame(width: TrackerAvatarMetrics.slotWidth, height: slotHeight)
    }
}

/// The avatar's pose drawn in its slot. It takes no clicks.
struct TrackerAvatar: NSViewRepresentable {
    let pose: TrackerAvatarPose?
    var sprites: TrackerAvatarSprites?
    var fidget: TrackerAvatarFidgetArt?
    var beat = 0
    var finish: TimeInterval?
    var enter: TimeInterval?
    var entrance: TimeInterval?
    /// Points a sprite pixel draws at, or nil for the sprites' own.
    var scale: CGFloat?
    /// The avatar's page is hidden: no animation runs and no blink is scheduled until it shows again.
    var isPaused = false

    func makeNSView(context: Context) -> TrackerAvatarView {
        TrackerAvatarView()
    }

    func updateNSView(_ view: TrackerAvatarView, context: Context) {
        view.sprites = sprites
        view.scale = scale ?? sprites?.pixelPoints ?? TrackerAvatarDesign.pixelPoints
        view.isPaused = isPaused
        view.configure(pose: pose, fidget: fidget, beat: beat, finish: finish, enter: enter, entrance: entrance, reduceMotion: Motion.reducesMotion())
    }
}

/// The avatar's view. A pose change snaps: the shown rig hides and the new one shows at once. PixelLab's idle frames loop and its blink
/// stencil tracks the same frame. A fidget or another pose suspends both; idle resumes at its configured resume frame. An authored idle
/// loop cycles instead and has no separate blink or fidgets. Motion runs only
/// while the view is in a window and not under Reduce Motion; a pose change still shows then. A pose's finish holds the loop still
/// while it is on screen.
final class TrackerAvatarView: NSView {
    /// A rig is a pose drawn from its own art, or the idle fidget's frame.
    private enum RigKey: Hashable {
        case pose(TrackerAvatarPose)
        case fidget
        /// A familiar's entrance in the Worker Log, drawn in place of its pose while it plays.
        case entrance
    }

    /// The class's sprites the rigs draw from. A different class drops the rigs, which are built again from the new sprites, once their
    /// art is ready: until then the slot is empty, never the previous class's figure.
    var sprites: TrackerAvatarSprites? {
        didSet {
            guard sprites !== oldValue else {
                return
            }
            oldValue?.pin(nil, by: self)
            observeArt()
            resetRigs()
        }
    }

    /// The rig the last `configure` asked for, which shows once its pose is ready (`show`), and the token of the readiness observer.
    private var wantedKey: RigKey?
    private var artObserver: NSObjectProtocol?
    private var isShowing = false

    private var rigs: [RigKey: any TrackerAvatarPoseRig] = [:]
    /// The idle's effect layers, built with the first idle shown. They stay up through a fidget and hide with any other pose.
    private var effectRigs: [TrackerAvatarIdleEffectRig] = []
    private var effectRigsBuilt = false
    /// The rig on screen, and its key.
    private var shownKey: RigKey?
    private var shown: (any TrackerAvatarPoseRig)?
    private var beat = 0
    private var finish: TimeInterval?
    private var enter: TimeInterval?
    private var reduceMotion = false
    private var blinkTimer: Timer?
    /// Whether the view's page is hidden: the motion stops while it is, whatever the window holds, and starts again when it shows.
    var isPaused = false {
        didSet {
            if isPaused != oldValue {
                updateMotion()
            }
        }
    }
    /// The size the art draws at, in points an art pixel: a class's pixel, or a company familiar's. Changing it re-places the rigs.
    var scale: CGFloat = TrackerAvatarDesign.pixelPoints {
        didSet {
            if scale != oldValue {
                shown?.stopMotion()
                placeRigs()
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Pose layers are anchored at the slot's baseline and may draw above its fixed bounds.
        layer?.masksToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let artObserver {
            NotificationCenter.default.removeObserver(artObserver)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Listens for the sprites' poses to land in the cache, to show the rig that was waiting for one.
    private func observeArt() {
        if let artObserver {
            NotificationCenter.default.removeObserver(artObserver)
            self.artObserver = nil
        }
        guard let sprites else {
            return
        }
        artObserver = NotificationCenter.default.addObserver(forName: .trackerAvatarArtReady, object: sprites, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.artDidLand()
            }
        }
    }

    /// Shows the rig the last `configure` asked for, now that its art may have landed.
    private func artDidLand() {
        // A frame can land while a rig is being built (the notification is delivered at once, on the main thread): `show` finishes first.
        guard !isShowing, wantedKey != shownKey else {
            return
        }
        show(wantedKey)
        if let fidget = lastFidget, let rig = shown as? TrackerAvatarFidgetRig {
            rig.show(art: fidget)
        }
        if let entrance = lastEntrance, let rig = shown as? TrackerAvatarEntranceRig {
            rig.show(elapsed: entrance)
        }
        updateMotion()
    }

    override func layout() {
        super.layout()
        placeRigs()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
        // A view out of the window wants no art; back in, it wants its pose again.
        sprites?.pin(window == nil ? nil : wantedKey.flatMap(Self.pose(of:)), by: self)
        updateMotion()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        if newOrigin != frame.origin { needsLayout = true }
        super.setFrameOrigin(newOrigin)
    }

    /// The slot can have a fractional origin, for instance above the session banner. Snap the shared
    /// body and foot anchor in window backing coordinates so every layer begins on the same pixel grid.
    private var spriteBounds: CGRect {
        guard let window else { return bounds }
        let anchor = CGPoint(x: bounds.midX, y: bounds.minY)
        let anchorRect = CGRect(origin: convert(anchor, to: nil), size: .zero)
        let snapped = window.backingAlignedRect(anchorRect, options: .alignAllEdgesNearest)
        let aligned = convert(snapped.origin, from: nil)
        return bounds.offsetBy(dx: aligned.x - anchor.x, dy: aligned.y - anchor.y)
    }

    private func placeRigs() {
        let bounds = spriteBounds
        rigs.values.forEach { $0.place(in: bounds, scale: scale) }
        effectRigs.forEach { $0.place(in: bounds, scale: scale) }
    }

    /// Shows `pose`. While `fidget` has art and the pose is idle, the fidget's art shows in its place. When `beat`
    /// has risen on the same pose, starts that pose's one-shot again from its lead-in. A `finish` (how far into the pose's finish
    /// it is) holds the pose's loop still while it shows. An `enter` (how far into the pose's enter it is) plays in place of the loop
    /// until it has run, and then the loop starts from its first frame.
    /// While `entrance` names how far into a familiar's entrance it is, the entrance shows in place of `pose` (its art has no entrance: the pose
    /// shows as before). Nothing shows for a nil `pose` with no entrance.
    func configure(pose: TrackerAvatarPose?, fidget: TrackerAvatarFidgetArt? = nil, beat: Int, finish: TimeInterval?, enter: TimeInterval? = nil,
                   entrance: TimeInterval? = nil, reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        let playsEntrance = entrance != nil && sprites?.animation.entrance != nil
        let key = playsEntrance ? RigKey.entrance : Self.key(pose: pose, fidget: fidget)
        wantedKey = key
        lastFidget = fidget
        lastEntrance = entrance
        if key != shownKey {
            show(key)
        } else if beat != self.beat {
            shown?.stopMotion()
        }
        if let fidget, let rig = shown as? TrackerAvatarFidgetRig {
            rig.show(art: fidget)
        }
        if let entrance, playsEntrance, let rig = shown as? TrackerAvatarEntranceRig {
            rig.show(elapsed: entrance)
        }
        self.beat = beat
        self.finish = finish
        self.enter = enter
        updateMotion()
    }

    private var lastFidget: TrackerAvatarFidgetArt?
    private var lastEntrance: TimeInterval?

    /// The pose whose art a rig draws from: a fidget and an entrance draw from the idle's.
    private static func pose(of key: RigKey) -> TrackerAvatarPose {
        switch key {
        case .pose(let pose): pose
        case .fidget, .entrance: .idle
        }
    }

    private static func key(pose: TrackerAvatarPose?, fidget: TrackerAvatarFidgetArt?) -> RigKey? {
        guard let pose else {
            return nil
        }
        return pose == .idle && fidget != nil ? .fidget : .pose(pose)
    }

    /// Snaps to `key`'s rig: the shown rig hides and the new one shows at once, with no fade. A pose without art shows nothing. Art that has
    /// not landed yet is asked for (`pin`), and the pose on screen stays until it has: `artDidLand` shows the new one then. A view with no
    /// sprites yet (a class switch drops them) shows nothing meanwhile.
    private func show(_ key: RigKey?) {
        isShowing = true
        defer { isShowing = false }
        sprites?.pin(key.map(Self.pose(of:)), by: self)
        if key == .entrance {
            sprites?.loadEntrance()
        }
        let next = key.flatMap(rig(for:))
        if let key, next == nil, awaitsArt(for: key) {
            return
        }
        let previousKey = shownKey
        shown?.hide()
        shown = nil
        if let previousKey, previousKey != key, let previous = rigs.removeValue(forKey: previousKey) {
            previous.root.removeFromSuperlayer()
        }
        shownKey = key
        shown = next
        shown?.show()
        showIdleEffects(key == .pose(.idle) || key == .fidget)
    }

    /// Shows the idle's effect layers while the idle (or one of its fidgets) is on screen, and hides them otherwise.
    private func showIdleEffects(_ shown: Bool) {
        if shown {
            if !effectRigsBuilt, let sprites, let placement = sprites.animation.animation(for: .idle) {
                effectRigsBuilt = true
                effectRigs = [TrackerAvatarLayer.behind, .front].compactMap {
                    TrackerAvatarIdleEffectRig(kind: $0, placement: placement, sprites: sprites)
                }
                for rig in effectRigs {
                    rig.place(in: spriteBounds, scale: scale)
                    rig.root.isHidden = true
                    layer?.addSublayer(rig.root)
                }
            }
            for rig in effectRigs {
                rig.root.isHidden = false
            }
        } else {
            for rig in effectRigs {
                rig.stopMotion()
                rig.root.isHidden = true
                rig.root.removeFromSuperlayer()
            }
            effectRigs = []
            effectRigsBuilt = false
        }
    }

    /// The rig that draws `key`, built on first use from the class's sprites. Nil while there are no sprites, or the pose has no art.
    private func rig(for key: RigKey) -> (any TrackerAvatarPoseRig)? {
        if let rig = rigs[key] {
            return rig
        }
        guard let sprites, sprites.isReadyToDraw(Self.pose(of: key)), key != .entrance || sprites.isEntranceReady,
              let rig = makeRig(for: key, sprites: sprites) else {
            return nil
        }
        rig.place(in: spriteBounds, scale: scale)
        rig.root.isHidden = true
        layer?.addSublayer(rig.root)
        rigs[key] = rig
        if key == .entrance {
            // The rig holds the entrance's images now.
            sprites.releaseEntrance()
        }
        return rig
    }

    /// Whether the art `key` draws is still on its way.
    private func awaitsArt(for key: RigKey) -> Bool {
        guard let sprites else {
            return false
        }
        return sprites.awaitsArt(for: Self.pose(of: key)) || (key == .entrance && sprites.awaitsEntrance)
    }

    private func makeRig(for key: RigKey, sprites: TrackerAvatarSprites) -> (any TrackerAvatarPoseRig)? {
        switch key {
        case .fidget:
            guard let placement = sprites.animation.animation(for: .idle) else {
                return nil
            }
            return TrackerAvatarFidgetRig(placement: placement, sprites: sprites)
        case .entrance:
            guard let entrance = sprites.animation.entrance else {
                return nil
            }
            return TrackerAvatarEntranceRig(entrance: entrance, sprites: sprites)
        case .pose(let pose):
            guard let placement = sprites.animation.animation(for: pose) else {
                return nil
            }
            if pose.playKind == .layers && placement.loop == nil {
                return TrackerAvatarIdleRig(placement: placement, sprites: sprites)
            }
            // Barbarian keeps its authored idle loop, with no layered-idle blink or fidgets.
            return TrackerAvatarFrameRig(pose: pose, placement: placement, sprites: sprites)
        }
    }

    /// Drops every rig, the shown one included, so the next configure builds them from the current sprites.
    private func resetRigs() {
        shown?.hide()
        rigs.values.forEach { $0.root.removeFromSuperlayer() }
        rigs = [:]
        effectRigs.forEach { $0.root.removeFromSuperlayer() }
        effectRigs = []
        effectRigsBuilt = false
        shownKey = nil
        shown = nil
        updateMotion()
    }

    /// The shown pose moves while the view is on screen and motion is allowed. A finish or an enter shows its frames in place of the
    /// loop, which starts once the enter has run; any other state stops the motion.
    private func updateMotion() {
        guard window != nil, !reduceMotion, !isPaused else {
            shown?.stopMotion()
            effectRigs.forEach { $0.stopMotion() }
            stopBlinking()
            return
        }
        effectRigs.filter { !$0.root.isHidden }.forEach { $0.startMotion() }
        if let finish {
            (shown as? TrackerAvatarFrameRig)?.showFinish(elapsed: finish)
        } else if let enter {
            (shown as? TrackerAvatarFrameRig)?.showEnter(elapsed: enter)
        } else {
            shown?.startMotion()
        }
        if blinkingRig == nil {
            stopBlinking()
        } else {
            startBlinking()
        }
    }

    /// The shown idle layers, when they have eyes to blink. A fidget's frame has no eyelids, so the blink waits for it to end. An idle
    /// with no eyes has none to blink, and an idle that loops has no layers at all.
    private var blinkingRig: TrackerAvatarIdleRig? {
        guard shownKey == .pose(.idle), let rig = shown as? TrackerAvatarIdleRig, rig.canBlink else {
            return nil
        }
        return rig
    }

    /// Shows the eyelids over the eyes of an idle that has them, for the render previews; a blink does the same for a moment.
    func showEyelids(_ shown: Bool) {
        guard shownKey == .pose(.idle), let rig = self.shown as? TrackerAvatarIdleRig else {
            return
        }
        rig.setLids(shown: shown)
    }

    private func startBlinking() {
        guard blinkTimer == nil else {
            return
        }
        scheduleBlink()
    }

    private func stopBlinking() {
        blinkTimer?.invalidate()
        blinkTimer = nil
        shown?.setLids(shown: false)
    }

    private func scheduleBlink() {
        let wait = TimeInterval.random(in: TrackerAvatarDesign.blinkIntervalSeconds)
        blinkTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            self?.blink()
        }
    }

    private func blink() {
        blinkingRig?.setLids(shown: true)
        blinkTimer = Timer.scheduledTimer(withTimeInterval: TrackerAvatarDesign.blinkClosedSeconds, repeats: false) { [weak self] _ in
            // A run-loop timer fires on the main thread, which is the view's actor.
            MainActor.assumeIsolated {
                self?.blinkingRig?.setLids(shown: false)
                self?.scheduleBlink()
            }
        }
    }
}
