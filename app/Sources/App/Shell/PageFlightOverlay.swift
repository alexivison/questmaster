import AppKit
import QuestmasterCore

/// The layers of a page flight (decided 2026-12-14: only the portraits fly, the rows rise in under them): per flying master one layer holding its
/// portrait's picture, which flies from the circle the picture is drawn in at one end to the circle it is drawn in at the other. Plain Core Animation,
/// no snapshots: the real page fades in or out beneath on its own layer, and its list rises or sinks on its own (`PageRise`). Every animation is a
/// one-shot added once, so after `start` the main thread does nothing for the flight, and nothing re-renders. Frames are in the overlay's coordinates
/// (y up, as its layers are).
final class PageFlightOverlayView: NSView {
    /// The legs of the flight whose layers stand now, for the self-tests to compare with the pages.
    private(set) var legs: [FlightLeg] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var isEmpty: Bool { layer?.sublayers?.isEmpty ?? true }

    /// Builds the layers for `legs` and starts their animations: each leg runs `Motion.duration(.standard)` on the flight easing, started by the
    /// stagger. `portraits` are the discs by session id; a leg with none does not fly. Returns when the last leg lands, from now.
    @discardableResult
    func start(_ legs: [FlightLeg], portraits: [String: FlightPortrait], scale: CGFloat) -> TimeInterval {
        guard let root = layer else { return 0 }
        let flying = legs.filter { portraits[$0.id] != nil }
        guard !flying.isEmpty else { return 0 }
        self.legs = flying
        let duration = Motion.duration(.standard)
        let begin = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for leg in flying {
            guard let portrait = portraits[leg.id] else { continue }
            let delay = PageFlightPlanner.delay(order: leg.order) * Motion.slowdown
            root.addSublayer(portraitLayer(for: leg, portrait: portrait, scale: scale, begin: begin + delay, duration: duration))
        }
        CATransaction.commit()
        return PageFlightPlanner.duration(of: flying, legDuration: 0) * Motion.slowdown + duration
    }

    /// Takes the layers away at once.
    func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        legs = []
        CATransaction.commit()
    }

    /// The portraits fade out over `fast` on the page's own, which now stands exactly beneath them with its status ring and stroke, so the ring does
    /// not appear with a jump when the layers go.
    func landSoftly() {
        guard let root = layer, !isEmpty else { return }
        guard Motion.duration(.fast) > 0 else {
            clear()
            return
        }
        let fading = root.sublayers ?? []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                // A new flight may have started meanwhile and owns the layers now.
                if self?.layer?.sublayers?.elementsEqual(fading, by: ===) == true { self?.clear() }
            }
        }
        for portrait in fading {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = portrait.opacity
            fade.toValue = 0
            fade.duration = Motion.duration(.fast)
            fade.timingFunction = Motion.timingFunction
            portrait.opacity = 0
            portrait.add(fade, forKey: "land")
        }
        CATransaction.commit()
    }

    // MARK: layers

    /// The layer shows the part of the disc inside its stroke, the circle the real picture shows in, so it starts and lands on that circle: its bounds,
    /// corner radius and the share of the bitmap it shows move together from one end's circle to the other's (the stroke is a little wider on a plate
    /// than on a row).
    private func portraitLayer(for leg: FlightLeg, portrait: FlightPortrait, scale: CGFloat, begin: CFTimeInterval, duration: TimeInterval) -> CALayer {
        let from = Self.snapped(leg.portraitFrom, scale: scale)
        let to = Self.snapped(leg.portraitTo, scale: scale)
        let layer = CALayer()
        layer.contentsScale = scale
        layer.contents = portrait.image
        layer.contentsGravity = .resize
        layer.masksToBounds = true
        layer.frame = to
        layer.cornerRadius = to.width / 2
        let share = (from: portrait.visibleShare(of: from.width), to: portrait.visibleShare(of: to.width))
        layer.contentsRect = Self.crop(share.to)
        layer.add(Self.group([
            Self.basic("bounds", from: NSValue(rect: CGRect(origin: .zero, size: from.size)), to: NSValue(rect: CGRect(origin: .zero, size: to.size))),
            Self.basic("position", from: NSValue(point: from.center), to: NSValue(point: to.center)),
            Self.basic("cornerRadius", from: from.width / 2, to: to.width / 2),
            Self.basic("contentsRect", from: NSValue(rect: Self.crop(share.from)), to: NSValue(rect: Self.crop(share.to))),
        ], begin: begin, duration: duration), forKey: "flight")
        return layer
    }

    /// The middle `share` of the bitmap's width and height.
    private static func crop(_ share: CGFloat) -> CGRect {
        CGRect(x: (1 - share) / 2, y: (1 - share) / 2, width: share, height: share)
    }

    /// `rect` on whole backing pixels, as the page's own drawing sits, so a layer is never resampled on a half pixel.
    static func snapped(_ rect: CGRect, scale: CGFloat) -> CGRect {
        func round(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        return CGRect(x: round(rect.minX), y: round(rect.minY), width: round(rect.width), height: round(rect.height))
    }

    private static func basic(_ keyPath: String, from: Any, to: Any) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.timingFunction = Motion.flightTimingFunction
        return animation
    }

    private static func group(_ animations: [CAAnimation], begin: CFTimeInterval, duration: TimeInterval) -> CAAnimationGroup {
        let group = CAAnimationGroup()
        group.animations = animations
        for animation in animations { animation.duration = duration }
        group.duration = duration
        group.beginTime = begin
        group.fillMode = .both
        return group
    }
}

/// One-shot opacity animations on a pane's own layer: the old page fading out and the new one in beneath the flight.
@MainActor
enum PageFade {
    static let key = "pageFade"

    /// Fades `view`'s layer from `from` to `to` over `step`, holding the start before it begins. The model alpha is the caller's. With `holdingEnd` the
    /// end value stays on the layer until `remove(from:)`, for a fade whose model alpha is not its end (a page leaving, hidden at the landing). Without
    /// it the animation goes when it ends, for one whose model alpha already is its end, so it cannot mask the layer's own alpha changes later.
    static func run(_ view: NSView?, from: Float, to: Float, step: MotionStep, holdingEnd: Bool = false) {
        guard let layer = view?.layer, Motion.duration(step) > 0 else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = Motion.duration(step)
        animation.fillMode = holdingEnd ? .both : .backwards
        animation.isRemovedOnCompletion = !holdingEnd
        animation.timingFunction = Motion.timingFunction
        layer.add(animation, forKey: key)
    }

    static func remove(from view: NSView?) {
        view?.layer?.removeAnimation(forKey: key)
    }
}

/// The Battle Report's list rising into place as the page arrives, and sinking away as it leaves (decided 2026-12-14, the mock's option C): one
/// one-shot translation on the list's own layer, `DashboardLayout.riseDistance` over `standard` on the flight easing. The list moves as one layer,
/// not row by row: a row's own layer is SwiftUI's, and moving each one in turn would be a SwiftUI animation that runs on the main thread every frame.
/// The rows' fade is the page's own (`PageFade`).
@MainActor
enum PageRise {
    static let key = "pageRise"

    /// Rising, the list starts `riseDistance` lower and moves up to its place; sinking, it moves down from its place and holds there until
    /// `remove(from:)`, as the page that is leaving holds its fade.
    static func run(_ view: NSView?, rising: Bool) {
        guard let view, let layer = view.layer, Motion.duration(.standard) > 0 else { return }
        // A layer's y runs down inside a flipped superview.
        let down = (view.superview?.isFlipped ?? false) ? DashboardLayout.riseDistance : -DashboardLayout.riseDistance
        let animation = CABasicAnimation(keyPath: "transform.translation.y")
        animation.fromValue = rising ? down : 0
        animation.toValue = rising ? 0 : down
        animation.duration = Motion.duration(.standard)
        animation.fillMode = rising ? .backwards : .both
        animation.isRemovedOnCompletion = rising
        animation.timingFunction = Motion.flightTimingFunction
        layer.add(animation, forKey: key)
    }

    static func remove(from view: NSView?) {
        view?.layer?.removeAnimation(forKey: key)
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
