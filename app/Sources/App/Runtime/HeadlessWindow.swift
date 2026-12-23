import AppKit

#if DEBUG
/// Dev-only: the window every render and benchmark draws in. Borderless and far off-screen, and never
/// constrained back onto a screen, so nothing shows up on the user's display; it can still become key, so
/// views draw their first-responder looks. `--run-benchmarks` and the render modes also run with the
/// `.prohibited` activation policy (QuestmasterMain), so they get no Dock icon and never take focus.
final class HeadlessWindow: ShellWindow {
    private static let origin = CGPoint(x: -20000, y: -20000)

    /// The backing scale renders rasterize at; nil uses the screen's.
    private let renderScale: CGFloat?

    init(size: CGSize, scale: CGFloat? = nil) {
        renderScale = scale
        super.init(contentRect: NSRect(origin: Self.origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hasShadow = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    /// Off every screen the window would have none, and screen-driven work (a scroll view's wheel scrolling,
    /// which AppKit runs on that screen's display link) wouldn't run; it behaves as if on the main display.
    /// `NSScreen.main` follows the key window, which here is off every screen, so it is not relied on alone: the
    /// first screen stands in, and a nil screen would leave a wheel's scroll pending for good.
    override var screen: NSScreen? { NSScreen.main ?? NSScreen.screens.first }
    override var backingScaleFactor: CGFloat { renderScale ?? super.backingScaleFactor }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    /// Orders the window in, off-screen, so it lays out and draws.
    func show() {
        orderFrontRegardless()
    }
}
#endif
