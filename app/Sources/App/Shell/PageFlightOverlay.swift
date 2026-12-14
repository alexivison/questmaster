import AppKit
import QuestmasterCore

/// The layers of a page flight (decided 2026-12-14, transition A, "plates become rows"): per flying session a box layer, which morphs between the
/// plate's frame and look and the row's, and a portrait layer, which flies as its own layer on top of it. Plain Core Animation, no snapshots: the
/// real page fades in or out beneath on its own layer. Every animation is a one-shot added once, so after `start` the main thread does nothing for the
/// flight, and nothing re-renders. Frames are in the overlay's coordinates (y up, as its layers are).
final class PageFlightOverlayView: NSView {
    private var boxes: [CALayer] = []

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
    /// stagger. `images` are the portraits' pictures by session id. Returns when the last leg lands, from now.
    @discardableResult
    func start(_ legs: [FlightLeg], images: [String: CGImage], scale: CGFloat) -> TimeInterval {
        guard let root = layer, !legs.isEmpty else { return 0 }
        let duration = Motion.duration(.standard)
        let begin = CACurrentMediaTime()
        var portraits: [CALayer] = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for leg in legs {
            let delay = PageFlightPlanner.delay(order: leg.order) * Motion.slowdown
            let box = boxLayer(for: leg, scale: scale, begin: begin + delay, duration: duration)
            boxes.append(box)
            root.addSublayer(box)
            portraits.append(portraitLayer(for: leg, image: images[leg.id], scale: scale, begin: begin + delay, duration: duration))
        }
        // Portraits ride above every box.
        portraits.forEach { root.addSublayer($0) }
        CATransaction.commit()
        return PageFlightPlanner.duration(of: legs, legDuration: 0) * Motion.slowdown + duration
    }

    /// Takes the layers away at once.
    func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        boxes = []
        CATransaction.commit()
    }

    /// The portraits go (the page's own, now drawn, stand exactly under them) and the boxes fade out over `fast` on the real panels and plates beneath,
    /// so the page's text and the plates' do not appear with a jump when the layers go.
    func landSoftly() {
        guard let root = layer, !isEmpty else { return }
        let fading = boxes
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.sublayers?.filter { layer in !fading.contains { $0 === layer } }.forEach { $0.removeFromSuperlayer() }
        CATransaction.commit()
        guard Motion.duration(.fast) > 0 else {
            clear()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                // A new flight may have started meanwhile and owns the layers now.
                if self?.boxes.elementsEqual(fading, by: ===) == true { self?.clear() }
            }
        }
        for box in fading {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = box.opacity
            fade.toValue = 0
            fade.duration = Motion.duration(.fast)
            fade.timingFunction = Motion.timingFunction
            box.opacity = 0
            box.add(fade, forKey: "land")
        }
        CATransaction.commit()
    }

    // MARK: layers

    private func boxLayer(for leg: FlightLeg, scale: CGFloat, begin: CFTimeInterval, duration: TimeInterval) -> CALayer {
        let from = Self.look(leg.lookFrom, in: leg.boxFrom)
        let to = Self.look(leg.lookTo, in: leg.boxTo)
        let box = CALayer()
        box.contentsScale = scale
        box.frame = leg.boxTo
        box.backgroundColor = to.fill
        box.borderColor = to.border
        box.borderWidth = Token.Size.divider
        box.cornerRadius = to.radius
        var animations: [CAAnimation] = [
            Self.basic("bounds", from: NSValue(rect: CGRect(origin: .zero, size: leg.boxFrom.size)), to: NSValue(rect: CGRect(origin: .zero, size: leg.boxTo.size))),
            Self.basic("position", from: NSValue(point: leg.boxFrom.center), to: NSValue(point: leg.boxTo.center)),
            Self.basic("cornerRadius", from: from.radius, to: to.radius),
            Self.basic("backgroundColor", from: from.fill, to: to.fill),
            Self.basic("borderColor", from: from.border, to: to.border),
        ]
        // The group is removed when its run ends, and a leg ends up to the stagger's span before the flight lands, so the model holds the end state:
        // a box that dissolves on arrival stays clear, one that formed on departure stays drawn.
        switch leg.edge {
        case .steady: break
        case .dissolvesOnArrival:
            animations.append(Self.dissolve(values: [1, 1, 0]))
            box.opacity = 0
        case .formsOnDeparture:
            animations.append(Self.dissolve(values: [0, 1, 1]))
        }
        box.add(Self.group(animations, begin: begin, duration: duration), forKey: "flight")
        return box
    }

    private func portraitLayer(for leg: FlightLeg, image: CGImage?, scale: CGFloat, begin: CFTimeInterval, duration: TimeInterval) -> CALayer {
        let portrait = CALayer()
        portrait.contentsScale = scale
        portrait.contents = image
        portrait.contentsGravity = .resizeAspectFill
        portrait.masksToBounds = true
        portrait.frame = leg.portraitTo
        portrait.cornerRadius = leg.portraitTo.width / 2
        portrait.add(Self.group([
            Self.basic("bounds", from: NSValue(rect: CGRect(origin: .zero, size: leg.portraitFrom.size)), to: NSValue(rect: CGRect(origin: .zero, size: leg.portraitTo.size))),
            Self.basic("position", from: NSValue(point: leg.portraitFrom.center), to: NSValue(point: leg.portraitTo.center)),
            Self.basic("cornerRadius", from: leg.portraitFrom.width / 2, to: leg.portraitTo.width / 2),
        ], begin: begin, duration: duration), forKey: "flight")
        return portrait
    }

    // MARK: looks

    /// A box's fill, border and corner radius for `look` at `frame`: the tracker's plate and circle, and the group panel the rows stand on.
    private static func look(_ look: FlightBoxLook, in frame: CGRect) -> (fill: CGColor, border: CGColor, radius: CGFloat) {
        switch look {
        case .plate: (AppPalette.panel.cgColor, AppPalette.lineSoftSubtle.cgColor, Space.item)
        case .circle: (AppPalette.panel.cgColor, AppPalette.lineSoftSubtle.cgColor, min(frame.width, frame.height) / 2)
        case .panel: (AppPalette.panel.cgColor, AppPalette.line.cgColor, DashboardLayout.groupRadius)
        }
    }

    /// How far into its run an unlit row's box holds its look before it dissolves (or, leaving, how far before it has formed): the last stretch.
    private static let dissolveHold = 0.6

    /// A box with no panel at its row's end: opaque while it flies, clear at the row (or the other way round when leaving).
    private static func dissolve(values: [Float]) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = values
        let hold = NSNumber(value: values.first == 1 ? dissolveHold : 1 - dissolveHold)
        animation.keyTimes = [0, hold, 1]
        animation.calculationMode = .linear
        return animation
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

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
