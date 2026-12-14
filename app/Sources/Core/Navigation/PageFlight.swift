import Foundation

/// One master's flight between its tracker plate and its Battle Report row: the portrait's picture, from the circle it is drawn in at one place to the
/// circle it is drawn in at the other. Both are measured from the drawn portraits themselves (probes on the portrait views), in one coordinate space,
/// the overlay's.
public struct FlightLeg: Equatable, Sendable {
    public let id: String
    /// Place in the stagger: the leg's position among the legs, in list order.
    public let order: Int
    public let portraitFrom: CGRect
    public let portraitTo: CGRect
}

/// A Battle Report row of a master as a flight sees it: the circle its portrait's picture is drawn in.
public struct FlightRow: Equatable, Sendable {
    public let id: String
    public let portrait: CGRect

    public init(id: String, portrait: CGRect) {
        self.id = id
        self.portrait = portrait
    }
}

/// A master's tracker plate as a flight sees it: the circle its portrait's picture is drawn in.
public struct FlightPlate: Equatable, Sendable {
    public let portrait: CGRect

    public init(portrait: CGRect) {
        self.portrait = portrait
    }
}

/// Which portraits fly and where (decided 2026-12-14: only the portraits fly, the rows rise in under them). A master flies when its portrait stands whole
/// in the list's viewport and in the tracker's (a layer is not clipped by either, so one that is cut off at its landing would jump when it goes); any other
/// row simply arrives with the page, and a plate with no row stays with the tracker. A worker never flies: its tracker circle shows the agent's logo,
/// not the familiar its row draws, so the caller offers masters only.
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

    /// The portraits fly from their plates into their rows. `rows` are in list order.
    public static func open(rows: [FlightRow], rowViewport: CGRect, plates: [String: FlightPlate], plateViewport: CGRect) -> [FlightLeg] {
        legs(rows: rows, rowViewport: rowViewport, plates: plates, plateViewport: plateViewport, opening: true)
    }

    /// The portraits fly from their rows back into their plates.
    public static func close(rows: [FlightRow], rowViewport: CGRect, plates: [String: FlightPlate], plateViewport: CGRect) -> [FlightLeg] {
        legs(rows: rows, rowViewport: rowViewport, plates: plates, plateViewport: plateViewport, opening: false)
    }

    private static func legs(rows: [FlightRow], rowViewport: CGRect, plates: [String: FlightPlate], plateViewport: CGRect, opening: Bool) -> [FlightLeg] {
        var legs: [FlightLeg] = []
        for row in rows where rowViewport.contains(row.portrait) {
            guard let plate = plates[row.id], plateViewport.contains(plate.portrait) else { continue }
            let order = legs.count
            legs.append(FlightLeg(
                id: row.id, order: order, portraitFrom: opening ? plate.portrait : row.portrait, portraitTo: opening ? row.portrait : plate.portrait
            ))
        }
        return legs
    }
}
