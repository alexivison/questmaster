import AppKit
import QuestmasterCore

/// What a page flight needs from the two pages, in one place: the rows' frames (the list's own `DashboardListScroller`) and the plates' (the
/// tracker's `TrackerPlateRegistry`), both turned into Core's `FlightRow` and `FlightPlate` in the overlay's coordinates, and the page's flight state
/// (what the Battle Report holds back, where its sidebar and pane stand). `MainSplitView` asks it; the Core planner decides.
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

    /// The rows in list order with their boxes and portraits, from the row probes (each covers the row's content and the group panel's padding round
    /// it) and the page's metrics. The cursor's group is the lit one.
    func rows(in overlay: NSView) -> [FlightRow] {
        let frames = scroller.rowFrames(in: overlay)
        let entries = store.page.entries
        let cursorGroup = entries.first { $0.id == store.navigator.cursorID }?.groupID
        let pad = DashboardLayout.rowPadding
        return entries.compactMap { entry in
            guard let probe = frames[entry.id] else { return nil }
            let isMaster = entry.row.kind == .master
            let diameter = isMaster ? DashboardLayout.masterPortraitDiameter : DashboardLayout.workerPortraitDiameter
            let header = isMaster ? DashboardLayout.masterHeaderHeight : DashboardLayout.svgWorkerHeaderHeight
            let headerToBody = isMaster ? DashboardLayout.masterHeaderToBody : DashboardLayout.workerHeaderToBody
            let indent = isMaster ? 0 : DashboardLayout.workerIndent
            let portrait = CGRect(x: probe.minX + pad + indent, y: probe.maxY - pad - header - headerToBody - diameter, width: diameter, height: diameter)
            // A group's panel is continuous: a row that is not the group's last covers the padding down to the next row.
            let box = CGRect(
                x: probe.minX, y: probe.minY - (entry.isLastInGroup ? 0 : pad), width: probe.width, height: probe.height + (entry.isLastInGroup ? 0 : pad)
            )
            return FlightRow(id: entry.id, box: box, portrait: portrait, isLit: entry.groupID == cursorGroup)
        }
    }

    func rowViewport(in overlay: NSView) -> CGRect {
        scroller.viewport(in: overlay) ?? .null
    }

    /// The plates and circles on screen: a master's plate is the top of its row's probe, and its workers' circles stand in the circle row's probe, in
    /// order, up to the number that fit (the rest are the "+N" circle, which flies nowhere).
    func plateFrames(in overlay: NSView) -> [String: FlightPlate] {
        let frames = plates.frames(in: overlay)
        var found: [String: FlightPlate] = [:]
        let plateSize = TrackerMasterPlate.canvasSize
        let disc = TrackerMasterPlate.portraitDiameter
        let side = TrackerPlateDesign.workerCircleDiameter
        for group in store.page.groups {
            guard let row = frames[group.master.id] else { continue }
            let plate = CGRect(x: row.minX, y: row.maxY - plateSize.height, width: plateSize.width, height: plateSize.height)
            let portrait = CGRect(
                x: plate.minX + TrackerMasterPlate.portraitOrigin.x, y: plate.maxY - TrackerMasterPlate.portraitOrigin.y - disc, width: disc, height: disc
            )
            found[group.master.id] = FlightPlate(box: plate, portrait: portrait, look: .plate)
            guard let circles = frames[TrackerPlateRegistry.circlesKey(group.master.id)] else { continue }
            let shown = group.workers.count > TrackerWorkerSummary.maxCircles ? TrackerWorkerSummary.maxCircles - 1 : group.workers.count
            for (index, worker) in group.workers.prefix(shown).enumerated() {
                let circle = CGRect(x: circles.minX + CGFloat(index) * (side + TrackerPlateDesign.workerCircleGap), y: circles.maxY - side, width: side, height: side)
                found[worker.id] = FlightPlate(box: circle, portrait: circle, look: .circle)
            }
        }
        return found
    }

    func plateViewport(in overlay: NSView) -> CGRect {
        plates.viewport(in: overlay) ?? .null
    }

    /// The portraits the layers draw, by session id: the same pictures the page and the tracker draw, already decoded.
    func portraitImages(for ids: [String]) -> [String: CGImage] {
        var images: [String: CGImage] = [:]
        for id in ids {
            guard let session = store.session(for: id), let portrait = SessionPortrait(session: session),
                  let image = SessionPortraitImages.image(for: portrait)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            images[id] = image
        }
        return images
    }
}
