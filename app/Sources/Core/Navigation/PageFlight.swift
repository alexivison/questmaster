import Foundation

/// How a flying box looks at one end: a master's plate in the tracker, a worker's circle, or a row's group panel.
public enum FlightBoxLook: Equatable, Sendable {
    case plate
    case circle
    case panel
}

/// One session's flight between its tracker plate and its Battle Report row: a box (frame and look) and its portrait, each from one place to
/// the other. Frames share one coordinate space, the overlay's.
public struct FlightLeg: Equatable, Sendable {
    /// What the box does at its row's end when that end draws no panel (an unlit group): it keeps the plate's look the whole way and
    /// dissolves to clear as it arrives, or forms from clear as it leaves. The portrait lands (or starts) exactly either way.
    public enum Edge: Equatable, Sendable {
        case steady
        case dissolvesOnArrival
        case formsOnDeparture
    }

    public let id: String
    /// Place in the stagger: the leg's position among the legs, in list order.
    public let order: Int
    public let boxFrom: CGRect
    public let boxTo: CGRect
    public let lookFrom: FlightBoxLook
    public let lookTo: FlightBoxLook
    public let edge: Edge
    public let portraitFrom: CGRect
    public let portraitTo: CGRect
}

/// A Battle Report row as a flight sees it.
public struct FlightRow: Equatable, Sendable {
    public let id: String
    /// The row's box: the group panel's slice for it, extended to cover the gap to the next row in a group.
    public let box: CGRect
    public let portrait: CGRect
    /// The row's group is the lit one (it draws a panel).
    public let isLit: Bool

    public init(id: String, box: CGRect, portrait: CGRect, isLit: Bool) {
        self.id = id
        self.box = box
        self.portrait = portrait
        self.isLit = isLit
    }
}

/// A tracker plate (a master's) or circle (a worker's) as a flight sees it.
public struct FlightPlate: Equatable, Sendable {
    public let box: CGRect
    public let portrait: CGRect
    public let look: FlightBoxLook

    public init(box: CGRect, portrait: CGRect, look: FlightBoxLook) {
        self.box = box
        self.portrait = portrait
        self.look = look
    }
}

/// Which sessions fly and where (decided 2026-12-14, transition A, "plates become rows"). A session flies when its row is in the list's viewport and
/// its plate in the tracker's; any other row simply arrives with the page, and a plate with no row stays with the tracker.
public enum PageFlightPlanner {
    /// The stagger: each leg starts `staggerStep` after the one before, in list order, for the first `staggerSlots` legs; every later leg starts with the
    /// last of them, so a flight never lasts longer than `staggerStep * (staggerSlots - 1)` past one leg's own run.
    public static let staggerSlots = 5
    public static let staggerStep: TimeInterval = 0.015

    /// When the leg at `order` starts, from the flight's start.
    public static func delay(order: Int) -> TimeInterval {
        staggerStep * Double(min(max(order, 0), staggerSlots - 1))
    }

    /// How long a flight of `legs`, each running `legDuration`, takes: the last start plus one run. Nothing flies, nothing takes.
    public static func duration(of legs: [FlightLeg], legDuration: TimeInterval) -> TimeInterval {
        guard let last = legs.map(\.order).max() else { return 0 }
        return delay(order: last) + legDuration
    }

    /// The plates fly into their rows. `rows` are in list order.
    public static func open(rows: [FlightRow], rowViewport: CGRect, plates: [String: FlightPlate], plateViewport: CGRect) -> [FlightLeg] {
        legs(rows: rows, rowViewport: rowViewport, plates: plates, plateViewport: plateViewport, opening: true)
    }

    /// The rows fly back into their plates.
    public static func close(rows: [FlightRow], rowViewport: CGRect, plates: [String: FlightPlate], plateViewport: CGRect) -> [FlightLeg] {
        legs(rows: rows, rowViewport: rowViewport, plates: plates, plateViewport: plateViewport, opening: false)
    }

    private static func legs(rows: [FlightRow], rowViewport: CGRect, plates: [String: FlightPlate], plateViewport: CGRect, opening: Bool) -> [FlightLeg] {
        var legs: [FlightLeg] = []
        for row in rows where row.box.intersects(rowViewport) {
            guard let plate = plates[row.id], plate.box.intersects(plateViewport) else { continue }
            let order = legs.count
            let rowLook: FlightBoxLook = row.isLit ? .panel : plate.look
            let edge: FlightLeg.Edge = row.isLit ? .steady : (opening ? .dissolvesOnArrival : .formsOnDeparture)
            if opening {
                legs.append(FlightLeg(
                    id: row.id, order: order, boxFrom: plate.box, boxTo: row.box, lookFrom: plate.look, lookTo: rowLook, edge: edge,
                    portraitFrom: plate.portrait, portraitTo: row.portrait
                ))
            } else {
                legs.append(FlightLeg(
                    id: row.id, order: order, boxFrom: row.box, boxTo: plate.box, lookFrom: rowLook, lookTo: plate.look, edge: edge,
                    portraitFrom: row.portrait, portraitTo: plate.portrait
                ))
            }
        }
        return legs
    }
}
