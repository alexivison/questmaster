import AppKit
import QuestmasterCore

/// What a page flight needs from the two pages, in one place: the circle each master's portrait picture is drawn in on the Battle Report's rows (the list's
/// `DashboardListScroller`) and on the tracker's plates (its `TrackerPlateRegistry`), as the portrait views report it, turned into Core's `FlightRow`
/// and `FlightPlate` in the overlay's coordinates, and the page's flight state (what the Battle Report holds back, where its sidebar
/// and pane stand). `MainSplitView` asks it; the Core planner decides.
@MainActor
final class PageFlightBridge {
    let store: DashboardStore
    let scroller: DashboardListScroller
    let plates: TrackerPlateRegistry
    let state: DashboardFlightState

    init(store: DashboardStore, scroller: DashboardListScroller, plates: TrackerPlateRegistry, state: DashboardFlightState) {
        self.store = store
        self.scroller = scroller
        self.plates = plates
        self.state = state
    }

    /// The masters' rows in list order, each with the circle its portrait's picture shows in, as the portrait view itself reports it. A worker's row is
    /// not offered: workers do not fly.
    func rows(in overlay: NSView) -> [FlightRow] {
        let pictures = scroller.portraits.frames(in: overlay)
        return store.page.entries.compactMap { entry in
            guard entry.row.kind == .master, let picture = pictures[entry.id] else { return nil }
            return FlightRow(id: entry.id, portrait: picture)
        }
    }

    func rowViewport(in overlay: NSView) -> CGRect {
        scroller.viewport(in: overlay) ?? .null
    }

    /// The masters' plates on screen, each with the circle its portrait's picture shows in, as the portrait's own probe reports it. A worker's circle
    /// shows the agent's logo, not the familiar its row draws, so it is not offered.
    func plateFrames(in overlay: NSView) -> [String: FlightPlate] {
        let frames = plates.frames(in: overlay)
        var found: [String: FlightPlate] = [:]
        for group in store.page.groups {
            let id = group.master.id
            if let picture = frames[TrackerPlateRegistry.portraitKey(id)] {
                found[id] = FlightPlate(portrait: picture)
            }
        }
        return found
    }

    func plateViewport(in overlay: NSView) -> CGRect {
        plates.viewport(in: overlay) ?? .null
    }

    /// The portraits the layers draw, by session id: each master's disc drawn as the page draws it.
    func portraits(for ids: [String], scale: CGFloat) -> [String: FlightPortrait] {
        var found: [String: FlightPortrait] = [:]
        for id in ids {
            guard let session = store.session(for: id), let portrait = SessionPortrait(session: session),
                  let drawn = FlightPortrait.render(portrait, scale: scale) else { continue }
            found[id] = drawn
        }
        return found
    }

    /// The list's scroll view: the layer the rows rise on (`PageRise`).
    var listView: NSView? { scroller.scrollView }
}
