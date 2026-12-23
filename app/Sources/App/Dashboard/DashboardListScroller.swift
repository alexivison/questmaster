import AppKit
import QuestmasterCore
import SwiftUI

/// Brings a jump's whole group into view, and brings the cursor's row into view after any move (`DashboardScrollIntent`, with the offsets
/// worked out in Core by `DashboardScrollTarget`). The rows draw the same whether or not their group is selected, so a move reshapes
/// nothing and a row stays where it stands unless the scroll has to show it. Each row reports its frame through an invisible
/// `DashboardRowProbe`; the scroll view is the one AppKit view under the list's `ListScrollView`.
///
/// It also follows the cursor's group as it grows (decided 2026-12-10): a worker spawns into it, a pull request makes a row taller or a log
/// grows, and the group's bottom would pass the list's. It keeps the group's span as of the last layout and, when a layout leaves the group
/// taller with the scroll where it was, asks Core (`DashboardGroupGrowth`) whether to scroll: only if the group was fully visible and the
/// user is not scrolling. The jump is instant, like the other moves.
@MainActor
final class DashboardListScroller {
    private var probes: [String: DashboardRowProbeView] = [:]
    /// Where each whole group stands, by its master's id: a group's right column may reach below its last row, so a group's bottom is the lower of the two.
    private var groupProbes: [String: DashboardRowProbeView] = [:]
    /// The group a jump brings into view, from its first row to its last, until the layout has settled.
    private var revealing: (first: String, last: String)?
    private var cursorID: String?
    private var settleScheduled = false

    /// The cursor's group, from its first row to its last, as the list view reports it; `snapshot` is where it stood at the last layout.
    private var trackedGroup: (first: String, last: String)?
    private var snapshot: DashboardGroupSpan?
    private var growthCheckScheduled = false
    private var activity = DashboardScrollActivity()
    /// True while the list moves its own scroll, so its bounds change is not taken for the user's.
    private var movingItself = false
    private weak var observedScroll: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    /// How long after a move the list settles once more, and the clock the user's scrolling is measured on. A render fixture shortens the
    /// first and holds the second still, so it waits out neither.
    private let settleDelay: TimeInterval
    private let clock: () -> Date

    init(settleDelay: TimeInterval = 0.1, clock: @escaping () -> Date = Date.init) {
        self.settleDelay = settleDelay
        self.clock = clock
    }

    /// Whether every scroll this list has scheduled has run: a render fixture waits for it instead of for a fixed time.
    var isSettled: Bool { !settleScheduled && !growthCheckScheduled }

    /// When the list's own move of its rows ends (`motionStarted`). The rows' places are read from layout, so a settle reads them only once it is over;
    /// the real time is used, never `clock`, which a render fixture holds still.
    private var motionEnd = Date.distantPast
    /// How long past the motion's end the last settle waits, for the layout pass that lands the final frame.
    private static let motionSlack: TimeInterval = 0.02

    /// The list starts moving its rows over `standard` (a filter, a worker joining): the last settle waits for the move to end, so it reads the
    /// rows where they come to rest and not where they pass.
    func motionStarted() {
        guard !Motion.reducesMotion() else {
            return
        }
        motionEnd = Date().addingTimeInterval(Motion.duration(.standard) + Self.motionSlack)
    }

    /// How far a row stays from the viewport's ends when the cursor is brought into view: the list's fade.
    private let fade = Space.item

    /// Where the rows from `first` to `last` stand in the viewport (their top and bottom from its top), or nil while they are not laid out.
    func span(from first: String, to last: String) -> (top: CGFloat, bottom: CGFloat, viewport: CGFloat)? {
        guard let a = probes[first], let b = probes[last], let scroll = a.enclosingScrollView else {
            return nil
        }
        let origin = scroll.contentView.bounds.origin.y
        return (Self.top(of: a, in: scroll) - origin, bottom(from: first, to: b, in: scroll) - origin, scroll.contentView.bounds.height)
    }

    /// The list's scroll view, nil while no row is laid out: the layer the page switch's rise runs on (`PageRise`).
    var scrollView: NSScrollView? {
        probes.values.lazy.compactMap(\.enclosingScrollView).first
    }

    /// The bottom of the group that starts at `first` and whose last row is `last`: the lower of the row's and the whole group's.
    private func bottom(from first: String, to last: DashboardRowProbeView, in scroll: NSScrollView) -> CGFloat {
        let row = Self.top(of: last, in: scroll) + last.bounds.height
        return groupProbes[first].map { max(row, Self.top(of: $0, in: scroll) + $0.bounds.height) } ?? row
    }

    func register(_ probe: DashboardRowProbeView) {
        if probe.isGroup {
            groupProbes[probe.rowID] = probe
        } else {
            probes[probe.rowID] = probe
        }
        if let scroll = probe.enclosingScrollView {
            observe(scroll)
        }
    }

    /// The cursor's group is `first`...`last` now. A different group is measured at once; the same group with a new last row (a worker
    /// spawned into it) keeps its span from before, which is what the growth is measured against.
    func trackGroup(first: String, last: String) {
        let changed = trackedGroup?.first != first
        trackedGroup = (first, last)
        if changed {
            snapshot = capture()?.span
        }
    }

    private func observe(_ scroll: NSScrollView) {
        guard observedScroll !== scroll else {
            return
        }
        observers.forEach(NotificationCenter.default.removeObserver)
        observedScroll = scroll
        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.activity.began(at: self?.clock() ?? Date()) }
            },
            center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.activity.ended(at: self?.clock() ?? Date()) }
            },
            center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrolled() }
            },
        ]
    }

    /// The clip's bounds changed: the user's scroll unless the list made it. Either way the group's span is measured again, so the next
    /// growth is compared with where the group stands under this scroll.
    private func scrolled() {
        if !movingItself {
            activity.moved(at: clock())
        }
        snapshot = capture()?.span
    }

    func unregister(_ probe: DashboardRowProbeView) {
        if probe.isGroup {
            if groupProbes[probe.rowID] === probe {
                groupProbes[probe.rowID] = nil
            }
        } else if probes[probe.rowID] === probe {
            probes[probe.rowID] = nil
        }
    }

    /// The selection changed: do what its intent says once the list has laid out again.
    func apply(_ intent: DashboardScrollIntent) {
        switch intent {
        case .revealGroup(let first, let last):
            revealing = (first, last)
            scheduleSettle()
        }
    }

    /// The cursor is on `id` now (it moved, or the page opened): bring its row into view once the list has laid out.
    func cursorMoved(to id: String?) {
        cursorID = id
        scheduleSettle()
    }

    /// A probe's row was placed: while a group is waiting to be shown, show it as soon as its ends are.
    func probeMoved(_ rowID: String) {
        scheduleGrowthCheck()
        if revealing?.first == rowID || revealing?.last == rowID {
            settle(keepsReveal: true)
        }
    }

    /// Any row placed may be a group growing: look once the layout pass of this turn has finished.
    private func scheduleGrowthCheck() {
        guard !growthCheckScheduled else {
            return
        }
        growthCheckScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.checkGrowth()
        }
    }

    /// The cursor's group now, against the group at the last layout: scrolls when it grew past the list's bottom and Core says so. A scroll
    /// the cursor's own move or a jump is making is theirs (`revealing`, `settleScheduled`), so this one only measures then.
    private func checkGrowth() {
        growthCheckScheduled = false
        guard let now = capture() else {
            snapshot = nil
            return
        }
        let before = snapshot
        snapshot = now.span
        guard let before, revealing == nil, !settleScheduled,
              let target = DashboardGroupGrowth.origin(
                  before: before, after: now.span, row: now.row, margin: fade, userScrolling: activity.isScrolling(at: clock())
              )
        else {
            return
        }
        move(now.scroll, toOriginY: target)
    }

    /// The cursor's group and row as they stand, in the scroll content's coordinates; nil while they are not laid out.
    private func capture() -> Capture? {
        guard let group = trackedGroup, let first = probes[group.first], let last = probes[group.last], let scroll = first.enclosingScrollView else {
            return nil
        }
        let clip = scroll.contentView
        let span = DashboardGroupSpan(
            top: Self.top(of: first, in: scroll), bottom: bottom(from: group.first, to: last, in: scroll),
            origin: clip.bounds.origin.y, viewport: clip.bounds.height
        )
        var row: (top: Double, bottom: Double)?
        if let cursor = cursorID.flatMap({ probes[$0] }) {
            let top = Self.top(of: cursor, in: scroll)
            row = (Double(top), Double(top + cursor.bounds.height))
        }
        return Capture(span: span, row: row, scroll: scroll)
    }

    private struct Capture {
        let span: DashboardGroupSpan
        let row: (top: Double, bottom: Double)?
        let scroll: NSScrollView
    }

    /// Settles now, then once the layout pass has surely finished.
    private func scheduleSettle() {
        guard !settleScheduled else {
            return
        }
        settleScheduled = true
        let delay = settleDelay
        DispatchQueue.main.async { [weak self] in
            self?.settle(keepsReveal: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.finishSettle()
            }
        }
    }

    /// The last settle of a move: it keeps the reveal and waits while the rows are still moving, then reads them at rest.
    private func finishSettle() {
        let remaining = motionEnd.timeIntervalSinceNow
        if remaining > 0 {
            settle(keepsReveal: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in
                self?.finishSettle()
            }
            return
        }
        settle(keepsReveal: false)
        settleScheduled = false
    }

    private func settle(keepsReveal: Bool) {
        defer {
            if !keepsReveal {
                revealing = nil
            }
        }
        let anchor = revealing.flatMap { probes[$0.first] } ?? cursorID.flatMap { probes[$0] }
        guard let scroll = anchor?.enclosingScrollView else {
            return
        }
        if let revealing, let first = probes[revealing.first], let last = probes[revealing.last] {
            show(top: Self.top(of: first, in: scroll), bottom: bottom(from: revealing.first, to: last, in: scroll), in: scroll)
        }
        if let cursorID, let probe = probes[cursorID] {
            reveal(probe, in: scroll)
        }
    }

    /// The minimal scroll that shows the row, inside the fade at both ends; a row taller than the viewport shows its top.
    private func reveal(_ probe: DashboardRowProbeView, in scroll: NSScrollView) {
        let top = Self.top(of: probe, in: scroll)
        show(top: top, bottom: top + probe.bounds.height, in: scroll)
    }

    /// Scrolls the least that shows the span, as `DashboardScrollTarget` works it out.
    private func show(top: CGFloat, bottom: CGFloat, in scroll: NSScrollView) {
        let clip = scroll.contentView
        if let target = DashboardScrollTarget.origin(
            top: top, bottom: bottom, origin: clip.bounds.origin.y, viewport: clip.bounds.height, margin: fade
        ) {
            move(scroll, toOriginY: target)
        }
    }

    private func move(_ scroll: NSScrollView, toOriginY value: CGFloat) {
        let clip = scroll.contentView
        let farthest = max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
        let target = min(max(0, value), farthest)
        guard abs(target - clip.bounds.origin.y) > 0.001 else {
            return
        }
        movingItself = true
        defer { movingItself = false }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: target))
        scroll.reflectScrolledClipView(clip)
    }

    /// The row's top in the scroll content's coordinates, which are the clip view's bounds'.
    private static func top(of probe: DashboardRowProbeView, in scroll: NSScrollView) -> CGFloat {
        probe.convert(probe.bounds, to: scroll.contentView).minY
    }
}

/// An invisible view in a row's (or a whole group's) background that tells the scroller where it stands. It takes no hits.
struct DashboardRowProbe: NSViewRepresentable {
    let rowID: String
    let scroller: DashboardListScroller
    /// The probe stands for the whole group whose master is `rowID`, not that row.
    var isGroup = false

    func makeNSView(context: Context) -> DashboardRowProbeView {
        DashboardRowProbeView(rowID: rowID, scroller: scroller, isGroup: isGroup)
    }

    func updateNSView(_ view: DashboardRowProbeView, context: Context) {}
}

final class DashboardRowProbeView: NSView {
    let rowID: String
    let isGroup: Bool
    private weak var scroller: DashboardListScroller?

    init(rowID: String, scroller: DashboardListScroller, isGroup: Bool = false) {
        self.rowID = rowID
        self.isGroup = isGroup
        self.scroller = scroller
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var frame: NSRect {
        didSet {
            if frame != oldValue {
                MainActor.assumeIsolated { scroller?.probeMoved(rowID) }
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        MainActor.assumeIsolated {
            if window != nil {
                scroller?.register(self)
            } else {
                scroller?.unregister(self)
            }
        }
    }
}
