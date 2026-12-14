import AppKit
import QuestmasterCore
import SwiftUI

/// What a portrait's status draws, after the filter on the design's discs, made stronger and crisper (2026-10-21): a
/// ring in the status colour at full opacity just inside the disc's stroke (2 points wide, 1.5 on a worker circle, 3 on the Battle Report's panel portrait),
/// and a drop shadow dilated by 1, blurred by 1.5, at 0.15 opacity, cut out of the disc, as a tight glow around it.
/// CoreSVG draws neither effect, so both come from these values, as one layer's worth of gradient and ring.
struct TrackerPortraitStatusGeometry: Equatable {
    /// How much of the ring shows inside the stroke unless a portrait asks for more (`ringWidth`): 2 points.
    static let defaultRingWidth: CGFloat = 2
    static let glowSpread: CGFloat = 1
    /// Tight, so the glow hugs the disc instead of smearing toward the ring.
    static let glowSigma: CGFloat = 1.5
    static let glowPeakOpacity: CGFloat = 0.15
    /// The glow is drawn out to this many sigmas past its dilated edge, where it has faded to nothing.
    private static let glowReachSigmas: CGFloat = 3
    private static let glowStep: CGFloat = 0.5

    /// The disc's centre in its parent's points, the radius of its stroke's path, and the stroke's width.
    let center: CGPoint
    let pathRadius: CGFloat
    let stroke: CGFloat
    /// How much of the ring shows inside the stroke, trimmed so its inner edge lands on the disc centre's pixel phase (1.5 on a
    /// worker circle, whose centre is on a half point), so the edge is one crisp pixel at 1x. The panel portrait asks for more
    /// (`TrackerPlateDesign.panelRingWidth`), because the Battle Report draws it scaled down.
    var ringWidth: CGFloat = TrackerPortraitStatusGeometry.defaultRingWidth

    /// The disc's visible edge: where the stroke ends and the glow begins.
    var outerRadius: CGFloat { pathRadius + stroke / 2 }
    /// The ring starts `ringWidth` inside the stroke's inner edge, on the centre's pixel phase, and runs under the
    /// stroke to its path, where the stroke hides its far side, so the stroke's anti-aliased inner edge blends with the
    /// ring instead of the disc.
    var ringInnerRadius: CGFloat {
        let halfPoint = (center.x * 2).rounded() / 2
        let phase = halfPoint - halfPoint.rounded(.down)
        return (pathRadius - stroke / 2 - ringWidth - phase).rounded(.up) + phase
    }
    /// How far the glow reaches from the disc's centre, to where it has faded to nothing.
    var reach: CGFloat { outerRadius + Self.glowSpread + Self.glowReachSigmas * Self.glowSigma }
    /// The layer's frame in the parent's points: the glow's reach around the disc, grown out to whole points. A frame
    /// on a half point snaps to a whole pixel at 1x and slides the ring and glow off the stroke the parent draws at exact
    /// geometry, so the frame sits on whole points whatever the disc's centre is, and the disc moves inside it.
    var frame: CGRect {
        let minX = (center.x - reach).rounded(.down), maxX = (center.x + reach).rounded(.up)
        let minY = (center.y - reach).rounded(.down), maxY = (center.y + reach).rounded(.up)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
    /// The disc's centre in the layer's own points, measured from its top left.
    var layerCenter: CGPoint { CGPoint(x: center.x - frame.minX, y: center.y - frame.minY) }

    /// The ring's path around the disc's centre in the layer's own coordinates: one circle stroked across the ring's width.
    func ringPath(around middle: CGPoint) -> CGPath {
        let radius = (ringInnerRadius + pathRadius) / 2
        return CGPath(ellipseIn: CGRect(x: middle.x - radius, y: middle.y - radius, width: 2 * radius, height: 2 * radius), transform: nil)
    }
    var ringLineWidth: CGFloat { pathRadius - ringInnerRadius }

    /// The same ring as an arc from `startAngle` (12 o'clock by default), clockwise, in a layer whose y runs up: the exit's sweep along it.
    func arcPath(around middle: CGPoint, from startAngle: CGFloat = .pi / 2) -> CGPath {
        let radius = (ringInnerRadius + pathRadius) / 2
        let path = CGMutablePath()
        path.addArc(center: middle, radius: radius, startAngle: startAngle, endAngle: startAngle - 2 * .pi, clockwise: true)
        return path
    }

    /// The glow's opacity at a distance from the disc's centre: the dilated disc's edge blurred by the shadow's sigma,
    /// and nothing inside the disc.
    func glowOpacity(at radius: CGFloat) -> CGFloat {
        guard radius >= outerRadius else { return 0 }
        let edge = outerRadius + Self.glowSpread
        let reach = (radius - edge) / (Self.glowSigma * 2.0.squareRoot())
        return Self.glowPeakOpacity * 0.5 * CGFloat(erfc(Double(reach)))
    }

    /// The glow as radial gradient stops across its reach: clear inside the disc, a hard step at its edge, then the
    /// falloff sampled every half point.
    var glowStops: [(location: CGFloat, opacity: CGFloat)] {
        let steps = Int(((reach - outerRadius) / Self.glowStep).rounded(.up))
        let falloff = (0...steps).map { step -> (location: CGFloat, opacity: CGFloat) in
            let radius = min(outerRadius + CGFloat(step) * Self.glowStep, reach)
            return (radius / reach, glowOpacity(at: radius))
        }
        return [(0, 0), (outerRadius / reach, 0)] + falloff
    }
}

/// A portrait's status ring, drawn over the disc's fill and under its stroke: a spinning arc while the session works, a still ring in
/// the status colour while it is blocked, needs input or has failed.
struct TrackerPortraitStatus: View {
    let geometry: TrackerPortraitStatusGeometry
    let color: NSColor
    let ring: TrackerPortraitRing
    /// The colour a working ring completes in when the session stops working: the done colour when it is done, else
    /// the amber.
    var finishColor: NSColor?

    var body: some View {
        let frame = geometry.frame
        TrackerPortraitStatusView(geometry: geometry, color: color, ring: ring, finishColor: finishColor)
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
    }
}

private struct TrackerPortraitStatusView: NSViewRepresentable {
    let geometry: TrackerPortraitStatusGeometry
    let color: NSColor
    let ring: TrackerPortraitRing
    let finishColor: NSColor?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> TrackerPortraitStatusNSView {
        TrackerPortraitStatusNSView()
    }

    func updateNSView(_ view: TrackerPortraitStatusNSView, context: Context) {
        view.configure(geometry: geometry, color: color, ring: ring, finishColor: finishColor, reduceMotion: reduceMotion)
    }
}

/// The ring, all in Core Animation, so it moves without SwiftUI redrawing anything:
/// - steady: a still ring in the status colour with its tight glow.
/// - spinning: a third of the ring, fading from its tail to a light head, orbiting the disc once every
///   `WorkingSpinner.period` (`SpinnerRing`, shared with the dock's refresh mark).
/// - pulsing (a compaction): the same still ring and glow in the compacting colour, flashing up and fading back every
///   `TrackerCompactingOverlay.pulsePeriod` on the breathing easing, with a lighter flash over the ring at the peak as the done exit has.
/// - when the session stops working, the ring exits: it sweeps on to full from wherever it is, flashes, and fades out (in the done
///   colour when it is done). Into a steady status (blocked, needs input, error) it crossfades instead.
/// The one-shot steps (the crossfade, the exit's sweep, flash and fade) each take the standard motion step; the spin keeps its own period.
/// Reduce motion: no spin; a spinning ring holds full; the exit and the crossfade are skipped, so the ring just goes.
/// Animations are built only when the inputs or the window change, and only while in a window.
final class TrackerPortraitStatusNSView: NSView {
    private static let exitKey = "exit"
    private static let pulseKey = "pulse"
    /// The ring and glow's quietest point in a pulse, as a fraction of their opacity.
    private static let pulseFloor: Float = 0.25

    private let glow = CAGradientLayer()
    private let ring = CAShapeLayer()
    private let spinner = SpinnerRing()
    /// The exit: an arc that completes to full and a flash over it, in a layer that fades out.
    private let exit = CALayer()
    private let exitArc = CAShapeLayer()
    private let exitFlash = CAShapeLayer()
    /// The pulse's flash: the ring in a lighter tint, brightest as the pulse peaks.
    private let pulseFlash = CAShapeLayer()
    private var applied: (geometry: TrackerPortraitStatusGeometry, color: NSColor, ring: TrackerPortraitRing, finishColor: NSColor?, reduceMotion: Bool)?

    private var exitLayers: [CALayer] { [exit, exitArc, exitFlash] }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        glow.type = .radial
        for shape in [ring, exitArc, exitFlash, pulseFlash] {
            shape.fillColor = nil
            shape.lineCap = .butt
        }
        for sublayer in [glow, ring, pulseFlash, spinner.layer, exit] {
            layer?.addSublayer(sublayer)
        }
        exit.addSublayer(exitArc)
        exit.addSublayer(exitFlash)
        exit.opacity = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The geometry and ring the view is configured with, nil until the first `configure`. Tests read them.
    var geometry: TrackerPortraitStatusGeometry? { applied?.geometry }
    var ringMode: TrackerPortraitRing? { applied?.ring }
    /// The running animations, nil when absent. Tests read them to check what animates when.
    var spinAnimation: CAKeyframeAnimation? { spinner.spinAnimation }
    var exitAnimation: CAAnimation? { exit.animation(forKey: Self.exitKey) }
    /// The ring's pulse while compacting, nil under Reduce Motion or with no window.
    var pulseAnimation: CAAnimation? { ring.animation(forKey: Self.pulseKey) }
    /// Whether the pulse's ring and glow are drawn.
    var showsPulseRing: Bool { !ring.isHidden && !glow.isHidden }

    func configure(geometry: TrackerPortraitStatusGeometry, color: NSColor, ring: TrackerPortraitRing, finishColor: NSColor? = nil, reduceMotion: Bool) {
        if let applied, applied.geometry == geometry, applied.color == color, applied.ring == ring, applied.finishColor == finishColor,
           applied.reduceMotion == reduceMotion {
            return
        }
        let previous = applied?.ring ?? TrackerPortraitRing.none
        let exitStart = previous.isWorking && ring == .none ? currentSweep() : nil
        let crossfades = previous.isWorking && (ring == .steady || ring == .pulsing) && window != nil && !reduceMotion
        applied = (geometry, color, ring, finishColor, reduceMotion)
        if crossfades {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = Motion.duration(.standard)
            fade.timingFunction = Motion.timingFunction
            layer?.add(fade, forKey: kCATransition)
        }
        rebuild()
        if let exitStart, !reduceMotion {
            playExit(from: exitStart)
        } else {
            stopExit()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateContentsScale()
        rebuild()
        if window == nil { stopExit() }
    }

    /// Clicks go through to the row's tap gesture.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateContentsScale()
    }

    /// Sublayers added by hand render at 1x unless told the window's scale, which blurs the ring on a Retina display.
    private func updateContentsScale() {
        let scale = window?.backingScaleFactor ?? 1
        for sublayer in [glow, ring, pulseFlash] + spinner.layers + exitLayers where sublayer.contentsScale != scale {
            sublayer.contentsScale = scale
        }
    }

    private func rebuild() {
        guard let applied else { return }
        let geometry = applied.geometry
        let bounds = CGRect(origin: .zero, size: geometry.frame.size)
        // The layer's y runs up unless the view is flipped; the geometry measures from the top left.
        let center = geometry.layerCenter
        let middle = CGPoint(x: center.x, y: isFlipped ? center.y : bounds.height - center.y)
        let amber = TrackerCastFillNSView.amber
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sublayer in [glow, ring, pulseFlash] {
            sublayer.removeAllAnimations()
            sublayer.frame = bounds
            sublayer.isHidden = true
        }
        spinner.stopSpinning()
        spinner.layer.isHidden = true
        ring.path = geometry.ringPath(around: middle)
        ring.lineWidth = geometry.ringLineWidth
        ring.strokeColor = applied.color.cgColor
        var animations: [() -> Void] = []
        switch applied.ring {
        case .none:
            break
        case .steady, .pulsing:
            glow.isHidden = false
            ring.isHidden = false
            glow.startPoint = CGPoint(x: middle.x / bounds.width, y: middle.y / bounds.height)
            glow.endPoint = CGPoint(x: (middle.x + geometry.reach) / bounds.width, y: (middle.y + geometry.reach) / bounds.height)
            glow.colors = geometry.glowStops.map { applied.color.withAlphaComponent($0.opacity).cgColor }
            glow.locations = geometry.glowStops.map { NSNumber(value: Double($0.location)) }
            if applied.ring == .pulsing, !applied.reduceMotion {
                let light = applied.color.blended(withFraction: 0.5, of: AppPalette.light) ?? applied.color
                pulseFlash.isHidden = false
                pulseFlash.path = geometry.ringPath(around: middle)
                pulseFlash.lineWidth = geometry.ringLineWidth
                pulseFlash.strokeColor = light.cgColor
                pulseFlash.opacity = 0
                animations.append { self.startPulse() }
            }
        case .spinning:
            if applied.reduceMotion {
                ring.isHidden = false
                ring.strokeColor = amber.cgColor
            } else {
                spinner.layer.isHidden = false
                let side = 2 * geometry.outerRadius
                spinner.layout(
                    around: middle, side: side,
                    ringPath: geometry.ringPath(around: CGPoint(x: side / 2, y: side / 2)), lineWidth: geometry.ringLineWidth
                )
                animations.append { self.spinner.startSpinning() }
            }
        }
        CATransaction.commit()
        guard window != nil else { return }
        animations.forEach { $0() }
    }

    /// The pulse: the ring and glow flash up and fade back, the light flash peaking with them, each `pulsePeriod`, on the breathing
    /// easing. All three layers start on the same clock, so they breathe together.
    private func startPulse() {
        let start = CACurrentMediaTime()
        func breath(from: Float, to: Float) -> CAKeyframeAnimation {
            let animation = Motion.breath(from: Double(from), to: Double(to), period: TrackerCompactingOverlay.pulsePeriod)
            animation.beginTime = start
            return animation
        }
        for layer in [ring, glow] {
            layer.add(breath(from: Self.pulseFloor, to: 1), forKey: Self.pulseKey)
        }
        pulseFlash.add(breath(from: 0, to: TrackerCastFillNSView.flashOpacity), forKey: Self.pulseKey)
    }

    /// Where a working ring is right now, for its exit to carry on from: the spinner's arc, from its tail to its head wherever its turn
    /// has taken it; a held (reduce motion) ring is full.
    private func currentSweep() -> (startAngle: CGFloat, fraction: CGFloat) {
        guard !(applied?.reduceMotion ?? true) else {
            return (.pi / 2, 1)
        }
        let head = .pi / 2 + spinner.currentTurn
        return (head + 2 * .pi * CGFloat(WorkingSpinner.arc), CGFloat(WorkingSpinner.arc))
    }

    /// The exit: the ring completes from where it was to full, flashes, and fades out, a
    /// standard motion step for each. In the done colour when the session is done, else the amber. Not played under
    /// reduce motion (`configure` skips it).
    private func playExit(from start: (startAngle: CGFloat, fraction: CGFloat)) {
        guard let applied, window != nil else { return }
        let geometry = applied.geometry
        let bounds = CGRect(origin: .zero, size: geometry.frame.size)
        let center = geometry.layerCenter
        let middle = CGPoint(x: center.x, y: isFlipped ? center.y : bounds.height - center.y)
        let tint = applied.finishColor ?? TrackerCastFillNSView.amber
        let light = tint.blended(withFraction: 0.5, of: AppPalette.light) ?? tint
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sublayer in exitLayers {
            sublayer.removeAllAnimations()
            sublayer.frame = bounds
        }
        exitArc.path = geometry.arcPath(around: middle, from: start.startAngle)
        exitArc.lineWidth = geometry.ringLineWidth
        exitArc.strokeColor = tint.cgColor
        exitArc.strokeEnd = 1
        exitFlash.path = geometry.ringPath(around: middle)
        exitFlash.lineWidth = geometry.ringLineWidth
        exitFlash.strokeColor = light.cgColor
        exitFlash.opacity = 0
        exit.opacity = 0
        exit.isHidden = false
        CATransaction.commit()
        let now = CACurrentMediaTime()
        let sweepTime = Motion.duration(.standard)
        let flashTime = Motion.duration(.standard)
        let fadeTime = Motion.duration(.standard)
        let sweep = CABasicAnimation(keyPath: "strokeEnd")
        sweep.fromValue = start.fraction
        sweep.toValue = 1
        sweep.duration = sweepTime
        sweep.timingFunction = Motion.timingFunction
        exitArc.add(sweep, forKey: Self.exitKey)
        let flashFade = CABasicAnimation(keyPath: "opacity")
        flashFade.fromValue = TrackerCastFillNSView.flashOpacity
        flashFade.toValue = 0
        flashFade.beginTime = now + sweepTime
        flashFade.duration = flashTime
        flashFade.timingFunction = Motion.timingFunction
        exitFlash.add(flashFade, forKey: Self.exitKey)
        // The whole ring stays up through the sweep and the flash, then fades.
        let held = sweepTime + flashTime
        let total = held + fadeTime
        let visibility = CAKeyframeAnimation(keyPath: "opacity")
        visibility.values = [1, 1, 0]
        visibility.keyTimes = [0, NSNumber(value: held / total), 1]
        visibility.timingFunctions = [Motion.timingFunction, Motion.timingFunction]
        visibility.duration = total
        exit.add(visibility, forKey: Self.exitKey)
    }

    private func stopExit() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sublayer in exitLayers {
            sublayer.removeAllAnimations()
        }
        exit.isHidden = true
        CATransaction.commit()
    }
}
