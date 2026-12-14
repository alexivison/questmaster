import AppKit
import QuestmasterCore

/// One-shot opacity animations on a pane's own layer: the old page fading out and the new one in.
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
/// one-shot translation on the list's own layer, `DashboardLayout.riseDistance` over `standard` on the Snappy easing. The list moves as one layer,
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
        animation.timingFunction = Motion.snappyTimingFunction
        layer.add(animation, forKey: key)
    }

    static func remove(from view: NSView?) {
        view?.layer?.removeAnimation(forKey: key)
    }
}

/// What a page switch moves on the Battle Report's side: the sidebar and pane slide (`slide`) and the list rises (`scroller`'s scroll view).
/// `MainSplitView` animates a switch only with it; without it (a fixture, a render) a page switch is immediate.
@MainActor
struct PageSwitchDashboard {
    let slide: DashboardSlideState
    let scroller: DashboardListScroller
}
