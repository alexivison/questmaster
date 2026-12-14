import Foundation
import QuestmasterCore

/// The plates-become-rows flight (which sessions fly, the stagger and its cap, the unlit rows' edge) and the page switch's state machine.
struct PageFlightTests {
    static func run() {
        theStaggerStepsThenHoldsAtItsCap()
        aFlightLastsItsLastStartPlusOneRun()
        onlySessionsWithARowAndAPlateInViewFly()
        theLegsAreNumberedInListOrderAmongThoseThatFly()
        anOpeningLegGoesFromThePlateToTheRow()
        aClosingLegGoesFromTheRowToThePlate()
        anUnlitRowKeepsThePlateLookAndDissolvesOrForms()
        theFirstOpenFadesAndLaterOnesFly()
        reduceMotionSwapsAtOnce()
        aRequestForThePageHeadedToIsIgnored()
        aRequestForTheOtherPageMidFlightLandsThenStarts()
        aFlightWithNothingToFlyFades()
        thePhasesRunInOrderAndSettle()
        anInterruptHasSomethingToCutOnlyWhileRunning()
    }

    private static func rect(_ x: Double, _ y: Double, _ w: Double = 100, _ h: Double = 50) -> CGRect {
        CGRect(x: x, y: y, width: w, height: h)
    }

    private static let listViewport = rect(500, 0, 800, 600)
    private static let trackerViewport = rect(0, 0, 300, 600)

    private static func row(_ id: String, y: Double, lit: Bool = true) -> FlightRow {
        FlightRow(id: id, box: rect(500, y, 700, 80), portrait: rect(510, y + 10, 50, 50), isLit: lit)
    }

    private static func plate(y: Double, look: FlightBoxLook = .plate) -> FlightPlate {
        FlightPlate(box: rect(20, y, 250, 50), portrait: rect(25, y, 40, 40), look: look)
    }

    private static func theStaggerStepsThenHoldsAtItsCap() {
        let delays = (0..<8).map { PageFlightPlanner.delay(order: $0) }
        expect(PageFlightPlanner.staggerSlots == 5 && PageFlightPlanner.staggerStep == 0.015, "five slots, 15 ms apart")
        expect(delays.prefix(5).enumerated().allSatisfy { abs($1 - 0.015 * Double($0)) < 1e-9 }, "the first five start 0, 15, 30, 45, 60 ms in, got \(delays)")
        expect(delays.dropFirst(5).allSatisfy { abs($0 - 0.06) < 1e-9 }, "every leg from the fifth on starts with the fifth, at 60 ms, got \(delays)")
        expect(PageFlightPlanner.delay(order: -1) == 0, "a negative order is the first slot")
    }

    private static func aFlightLastsItsLastStartPlusOneRun() {
        let rows = (0..<12).map { row("r\($0)", y: Double($0) * 40) }
        let plates = Dictionary(uniqueKeysWithValues: rows.indices.map { ("r\($0)", plate(y: Double($0) * 40)) })
        let legs = PageFlightPlanner.open(rows: rows, rowViewport: listViewport, plates: plates, plateViewport: trackerViewport)
        expect(legs.count == 12, "all twelve fly, got \(legs.count)")
        let total = PageFlightPlanner.duration(of: legs, legDuration: 0.18)
        expect(abs(total - 0.24) < 1e-9, "a long list lands by 180 + 60 = 240 ms, got \(total)")
        expect(PageFlightPlanner.duration(of: [], legDuration: 0.18) == 0, "nothing to fly takes no time")
        let two = PageFlightPlanner.open(rows: Array(rows.prefix(2)), rowViewport: listViewport, plates: plates, plateViewport: trackerViewport)
        expect(abs(PageFlightPlanner.duration(of: two, legDuration: 0.18) - 0.195) < 1e-9, "two legs land by 180 + 15 ms")
    }

    private static func onlySessionsWithARowAndAPlateInViewFly() {
        let rows = [row("in", y: 100), row("noPlate", y: 200), row("rowOffscreen", y: 900), row("plateOffscreen", y: 300)]
        let plates = ["in": plate(y: 100), "rowOffscreen": plate(y: 200), "plateOffscreen": plate(y: 900), "plateOnly": plate(y: 400)]
        let legs = PageFlightPlanner.open(rows: rows, rowViewport: listViewport, plates: plates, plateViewport: trackerViewport)
        expect(legs.map(\.id) == ["in"], "a row with no plate, a row out of the list's view and a plate out of the tracker's do not fly, and a plate with no row stays, got \(legs.map(\.id))")
    }

    private static func theLegsAreNumberedInListOrderAmongThoseThatFly() {
        let rows = [row("a", y: 0), row("skipped", y: 100), row("b", y: 200), row("c", y: 300)]
        let plates = ["a": plate(y: 0), "b": plate(y: 100), "c": plate(y: 200)]
        let legs = PageFlightPlanner.open(rows: rows, rowViewport: listViewport, plates: plates, plateViewport: trackerViewport)
        expect(legs.map(\.id) == ["a", "b", "c"] && legs.map(\.order) == [0, 1, 2], "the skipped row leaves no gap in the stagger, got \(legs.map(\.order))")
    }

    private static func anOpeningLegGoesFromThePlateToTheRow() {
        let r = row("m", y: 100)
        let p = plate(y: 120)
        let leg = PageFlightPlanner.open(rows: [r], rowViewport: listViewport, plates: ["m": p], plateViewport: trackerViewport)[0]
        expect(leg.boxFrom == p.box && leg.boxTo == r.box, "the box goes from the plate to the row")
        expect(leg.portraitFrom == p.portrait && leg.portraitTo == r.portrait, "the portrait goes from the plate's to the row's")
        expect(leg.lookFrom == .plate && leg.lookTo == .panel && leg.edge == .steady, "a lit row's box turns into the group panel")
    }

    private static func aClosingLegGoesFromTheRowToThePlate() {
        let r = row("m", y: 100)
        let p = plate(y: 120)
        let leg = PageFlightPlanner.close(rows: [r], rowViewport: listViewport, plates: ["m": p], plateViewport: trackerViewport)[0]
        expect(leg.boxFrom == r.box && leg.boxTo == p.box, "the box goes from the row to the plate")
        expect(leg.portraitFrom == r.portrait && leg.portraitTo == p.portrait, "the portrait goes from the row's to the plate's")
        expect(leg.lookFrom == .panel && leg.lookTo == .plate && leg.edge == .steady, "a lit row's panel turns back into the plate")
    }

    private static func anUnlitRowKeepsThePlateLookAndDissolvesOrForms() {
        let r = row("w", y: 100, lit: false)
        let circle = plate(y: 120, look: .circle)
        let open = PageFlightPlanner.open(rows: [r], rowViewport: listViewport, plates: ["w": circle], plateViewport: trackerViewport)[0]
        expect(open.lookFrom == .circle && open.lookTo == .circle, "the box keeps the circle's look all the way, got \(open.lookFrom) to \(open.lookTo)")
        expect(open.edge == .dissolvesOnArrival, "and dissolves to clear on arrival")
        let close = PageFlightPlanner.close(rows: [r], rowViewport: listViewport, plates: ["w": circle], plateViewport: trackerViewport)[0]
        expect(close.lookFrom == .circle && close.lookTo == .circle && close.edge == .formsOnDeparture, "closing, it forms from clear as it leaves and keeps the look")
        expect(open.portraitTo == r.portrait && close.portraitFrom == r.portrait, "the portrait lands on the row's exactly")
    }

    private static func theFirstOpenFadesAndLaterOnesFly() {
        var transition = PageTransition()
        expect(transition.request(.dashboard, shown: .terminal, reduceMotion: false) == .start(.fade), "the first open after launch is a plain fade")
        transition.began(to: .dashboard)
        transition.tookOff()
        transition.landed()
        transition.settled()
        expect(transition.request(.terminal, shown: .dashboard, reduceMotion: false) == .start(.flight), "closing flies")
        expect(transition.request(.dashboard, shown: .terminal, reduceMotion: false) == .start(.flight), "every later open flies")
        var closeFirst = PageTransition()
        expect(closeFirst.request(.terminal, shown: .dashboard, reduceMotion: false) == .start(.flight), "a close is never the first-open fade")
    }

    private static func reduceMotionSwapsAtOnce() {
        var transition = PageTransition()
        expect(transition.request(.dashboard, shown: .terminal, reduceMotion: true) == .start(.instant), "Reduce Motion swaps the pages at once on the first open")
        transition.began(to: .dashboard)
        transition.settled()
        expect(transition.request(.terminal, shown: .dashboard, reduceMotion: true) == .start(.instant), "and on a close")
        expect(transition.request(.dashboard, shown: .terminal, reduceMotion: true) == .start(.instant), "and on a later open")
    }

    private static func aRequestForThePageHeadedToIsIgnored() {
        var transition = PageTransition()
        expect(transition.request(.terminal, shown: .terminal, reduceMotion: false) == .ignored, "the page already shown is ignored")
        transition.began(to: .dashboard)
        expect(transition.request(.dashboard, shown: .dashboard, reduceMotion: false) == .ignored, "so is the page a running switch heads for")
    }

    private static func aRequestForTheOtherPageMidFlightLandsThenStarts() {
        var transition = PageTransition()
        transition.began(to: .dashboard)
        transition.tookOff()
        expect(transition.request(.terminal, shown: .dashboard, reduceMotion: false) == .landThenStart(.flight), "a second toggle lands the flight, then flies back")
        expect(transition.request(.terminal, shown: .dashboard, reduceMotion: true) == .landThenStart(.instant), "under Reduce Motion it lands, then swaps")
        var preparing = PageTransition()
        preparing.began(to: .dashboard)
        expect(preparing.request(.terminal, shown: .dashboard, reduceMotion: false) == .landThenStart(.flight), "the same while still preparing")
    }

    private static func aFlightWithNothingToFlyFades() {
        let transition = PageTransition()
        expect(transition.style(afterPlanning: 0, was: .flight) == .fade, "no legs, a fade")
        expect(transition.style(afterPlanning: 3, was: .flight) == .flight, "legs, a flight")
        expect(transition.style(afterPlanning: 0, was: .fade) == .fade && transition.style(afterPlanning: 0, was: .instant) == .instant, "the other styles stay")
    }

    private static func thePhasesRunInOrderAndSettle() {
        var transition = PageTransition()
        expect(transition.phase == .idle && transition.target == nil && !transition.isRunning, "it starts idle")
        transition.began(to: .dashboard)
        expect(transition.phase == .preparing(.dashboard) && transition.isRunning && transition.target == .dashboard, "preparing")
        transition.tookOff()
        expect(transition.phase == .flying(.dashboard) && transition.isRunning, "flying")
        transition.landed()
        expect(transition.phase == .landed(.dashboard) && !transition.isRunning && transition.target == .dashboard, "landed is no longer running")
        transition.settled()
        expect(transition.phase == .idle && transition.target == nil, "settled, idle again")
        transition.tookOff()
        transition.landed()
        expect(transition.phase == .idle, "events out of order change nothing")
    }

    private static func anInterruptHasSomethingToCutOnlyWhileRunning() {
        var transition = PageTransition()
        expect(!transition.hasSomethingToCutShort, "idle has nothing to cut")
        transition.began(to: .terminal)
        expect(transition.hasSomethingToCutShort, "preparing can be cut")
        transition.tookOff()
        expect(transition.hasSomethingToCutShort, "flying can be cut")
        transition.landed()
        expect(!transition.hasSomethingToCutShort, "landed has nothing to cut")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fatalError(message)
        }
    }
}
