import AppKit
import QuestmasterCore
import SwiftUI

/// Keeps the sessions list's place while the selection moves between groups, brings a jump's whole group into view, and brings the cursor's
/// row into view (`DashboardScrollIntent`, with the offsets worked out in Core by `DashboardScrollTarget`).
///
/// A selection change reshapes the list: the group left behind regrows, the group entered collapses, and every row below moves. The row the
/// selection is anchored to (`DashboardScrollAnchor`: the new group's header line, or the clicked row) must stay where it was on screen, so
/// `hold` measures its place before the list lays out again and the scroll offset is set back once it has (instantly, with no animation, so
/// nothing blocks a later one). Each row reports its frame through an invisible `DashboardRowProbe`; the scroll view is the one AppKit
/// view under the list's `ListScrollView`.
@MainActor
final class DashboardListScroller {
    private struct Held {
        let rowID: String
        /// The row's top, from the viewport's top, when the selection changed.
        let viewportY: CGFloat
    }

    private var probes: [String: DashboardRowProbeView] = [:]
    private var held: Held?
    /// The group a jump brings into view, from its first row to its last, until the layout has settled.
    private var revealing: (first: String, last: String)?
    private var cursorID: String?
    private var settleScheduled = false

    /// How far a row stays from the viewport's ends when the cursor is brought into view: the list's fade.
    private let fade = Space.item

    /// Where the rows from `first` to `last` stand in the viewport (their top and bottom from its top), or nil while they are not laid out.
    func span(from first: String, to last: String) -> (top: CGFloat, bottom: CGFloat, viewport: CGFloat)? {
        guard let a = probes[first], let b = probes[last], let scroll = a.enclosingScrollView else {
            return nil
        }
        let origin = scroll.contentView.bounds.origin.y
        return (Self.top(of: a, in: scroll) - origin, Self.top(of: b, in: scroll) + b.bounds.height - origin, scroll.contentView.bounds.height)
    }

    func register(_ probe: DashboardRowProbeView) {
        probes[probe.rowID] = probe
    }

    func unregister(_ probe: DashboardRowProbeView) {
        if probes[probe.rowID] === probe {
            probes[probe.rowID] = nil
        }
    }

    /// The selection changed: do what its intent says once the list has laid out again.
    func apply(_ intent: DashboardScrollIntent) {
        switch intent {
        case .hold(let rowID):
            hold(rowID)
        case .revealGroup(let first, let last):
            revealing = (first, last)
            scheduleSettle()
        }
    }

    /// Holds `rowID` where it stands now.
    private func hold(_ rowID: String) {
        guard let probe = probes[rowID], let scroll = probe.enclosingScrollView else {
            return
        }
        held = Held(rowID: rowID, viewportY: Self.top(of: probe, in: scroll) - scroll.contentView.bounds.origin.y)
        scheduleSettle()
    }

    /// The cursor is on `id` now (it moved, or the page opened): bring its row into view once the list has laid out.
    func cursorMoved(to id: String?) {
        cursorID = id
        scheduleSettle()
    }

    /// A probe's row was placed: while a held row is waiting, put the offset back as soon as it is.
    func probeMoved(_ rowID: String) {
        if held?.rowID == rowID || revealing?.first == rowID || revealing?.last == rowID {
            settle(keepsHold: true)
        }
    }

    /// Settles now, then once the layout pass has surely finished.
    private func scheduleSettle() {
        guard !settleScheduled else {
            return
        }
        settleScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.settle(keepsHold: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.settle(keepsHold: false)
                self?.settleScheduled = false
            }
        }
    }

    private func settle(keepsHold: Bool) {
        defer {
            if !keepsHold {
                held = nil
                revealing = nil
            }
        }
        let anchor = held.flatMap { probes[$0.rowID] } ?? revealing.flatMap { probes[$0.first] } ?? cursorID.flatMap { probes[$0] }
        guard let scroll = anchor?.enclosingScrollView else {
            return
        }
        if let held, let probe = probes[held.rowID] {
            move(scroll, toOriginY: Self.top(of: probe, in: scroll) - held.viewportY)
        }
        if let revealing, let first = probes[revealing.first], let last = probes[revealing.last] {
            show(top: Self.top(of: first, in: scroll), bottom: Self.top(of: last, in: scroll) + last.bounds.height, in: scroll)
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
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: target))
        scroll.reflectScrolledClipView(clip)
    }

    /// The row's top in the scroll content's coordinates, which are the clip view's bounds'.
    private static func top(of probe: DashboardRowProbeView, in scroll: NSScrollView) -> CGFloat {
        probe.convert(probe.bounds, to: scroll.contentView).minY
    }
}

/// An invisible view in a row's background that tells the scroller where the row stands. It takes no hits.
struct DashboardRowProbe: NSViewRepresentable {
    let rowID: String
    let scroller: DashboardListScroller

    func makeNSView(context: Context) -> DashboardRowProbeView {
        DashboardRowProbeView(rowID: rowID, scroller: scroller)
    }

    func updateNSView(_ view: DashboardRowProbeView, context: Context) {}
}

final class DashboardRowProbeView: NSView {
    let rowID: String
    private weak var scroller: DashboardListScroller?

    init(rowID: String, scroller: DashboardListScroller) {
        self.rowID = rowID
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
