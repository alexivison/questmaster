#if DEBUG
import AppKit
import Foundation
import QuestmasterCore
import SwiftUI

/// Dev-only: the real shell's page switch on a headless window, for the self-tests: a `MainSplitView` with the real tracker and Battle Report views
/// on invented sessions, wired as `ShellWindowController` wires them (frame registries, flight bridge, the Battle Report syncing as it is about to
/// show), and the terminal and dock as plain stand-ins. It records the terminal hooks so a test can check when they ran.
@MainActor
final class PageFlightRig {
    let window: HeadlessWindow
    let split = MainSplitView()
    let runtime: RuntimeStore
    let store: DashboardStore
    let flightState = DashboardFlightState()
    let tracker: NSHostingView<TrackerRootView>
    let dashboard: DashboardHostingView
    let terminal = NSView()
    let dock = NSView()
    let size = CGSize(width: 1962, height: 1100)
    private(set) var events: [String] = []

    init(sessionCount: Int = 15) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        runtime = RuntimeStore(sourceLabel: "page-flight", currentTerminalSessionID: TrackerEventFixture.attachedID)
        runtime.apply(try TrackerEventCostBenchmark.decode(TrackerEventFixture.line(sessionCount: sessionCount)))
        store = DashboardStore(calendar: calendar)
        let plates = TrackerPlateRegistry()
        let scroller = DashboardListScroller()
        let navigation = NavigationStore()
        var trackerRoot = TrackerRootView(
            store: runtime, navigation: navigation, page: split.pages.terminal,
            newSessionPresenter: NewSessionSheetPresenter(), destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        trackerRoot.plateRegistry = plates
        trackerRoot.flightState = flightState
        tracker = NSHostingView(rootView: trackerRoot)
        dashboard = DashboardHostingView(rootView: DashboardRootView(
            navigation: navigation, store: store, onJump: { _ in }, onOpenPullRequest: { _ in }, onFocusPage: {},
            page: split.pages.dashboard, flight: flightState, scroller: scroller
        ))
        window = HeadlessWindow(size: size, scale: 2)
        for view in [terminal, dock] {
            view.wantsLayer = true
            view.layer?.backgroundColor = AppPalette.window.cgColor
        }
        split.frame = NSRect(origin: .zero, size: size)
        window.contentView = split
        split.addArrangedSubview(tracker)
        split.addArrangedSubview(terminal)
        split.addArrangedSubview(dock)
        split.setDashboard(dashboard)
        split.flightBridge = PageFlightBridge(store: store, scroller: scroller, plates: plates, state: flightState)
        split.setDockVisible(true, animated: false)
        split.onDashboardWillShow = { [unowned self] in
            events.append("dashboard will show")
            sync(visible: true)
        }
        split.onTerminalWillShow = { [unowned self] in events.append("terminal will show, pane hidden: \(terminal.isHidden)") }
        split.onTerminalDidHide = { [unowned self] in events.append("terminal did hide, pane hidden: \(terminal.isHidden)") }
        window.show()
        split.layoutSubtreeIfNeeded()
        sync(visible: false)
        pump(seconds: 0.05)
    }

    func shutdown() {
        window.contentView = nil
        window.close()
    }

    func sync(visible: Bool) {
        _ = store.sync(
            repos: runtime.snapshot.tracker.repos, projects: runtime.snapshot.tracker.projects, quests: runtime.snapshot.tracker.quests,
            isVisible: visible, attachedSessionID: runtime.currentTerminalSessionID
        )
    }

    func clearEvents() {
        events = []
    }

    /// Runs the main run loop for `seconds`, turning layout and display each time round as the app does between frames.
    func pump(seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
    }

    /// Pumps until `condition` holds or `timeout` passes; returns whether it held.
    func pump(until condition: () -> Bool, timeout: TimeInterval = 2) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            pump(seconds: 0.01)
        }
        return condition()
    }

    /// The window as Core Animation is showing it right now (the presentation layers, so a flight's in-between values), cropped to `rect` in points from
    /// the top left, drawn at `scale` times the points. The recording for the review page takes these.
    func captureFrame(rect: CGRect, scale: CGFloat) -> CGImage? {
        guard let root = window.contentView, let layer = root.layer,
              let context = CGContext(
                data: nil, width: Int(rect.width * scale), height: Int(rect.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -rect.minX, y: -(root.bounds.height - rect.maxY))
        (layer.presentation() ?? layer).render(in: context)
        return context.makeImage()
    }

    var overlayLayerCount: Int {
        overlayLayers.count
    }

    var overlayLayers: [CALayer] {
        overlay?.layer?.sublayers ?? []
    }

    var overlay: PageFlightOverlayView? {
        split.subviews.compactMap { $0 as? PageFlightOverlayView }.first
    }

    /// The legs of the flight that runs now.
    var flightLegs: [FlightLeg] {
        overlay?.legs ?? []
    }
}
#endif
