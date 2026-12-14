import Foundation
import QuestmasterCore

/// The portraits' flight between the tracker's plates and the Battle Report's rows (which sessions fly, the stagger and its cap, where a portrait starts
/// and lands) and the page switch's state machine.
struct PageFlightTests {
    static func run() {
        theStaggerStepsThenHoldsAtItsCap()
        aFlightLastsItsLastStartPlusOneRun()
        onlySessionsWithARowAndAPlateInViewFly()
        aPortraitCutOffByAViewportDoesNotFly()
        theLegsAreNumberedInListOrderAmongThoseThatFly()
        anOpeningLegGoesFromThePlatesPictureToTheRowsPicture()
        aClosingLegGoesFromTheRowsPictureToThePlatesPicture()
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

    private static func row(_ id: String, y: Double) -> FlightRow {
        FlightRow(id: id, portrait: rect(512, y + 12, 46, 46))
    }

    private static func plate(y: Double) -> FlightPlate {
        FlightPlate(portrait: rect(23, y + 3, 44, 44))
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

    private static func aPortraitCutOffByAViewportDoesNotFly() {
        // A row's portrait stands 12 up from the row's y and a plate's 3: 8 under the list's bottom edge, and 7 under the tracker's.
        let cutByList = PageFlightPlanner.open(rows: [row("m", y: -20)], rowViewport: listViewport, plates: ["m": plate(y: 100)], plateViewport: trackerViewport)
        expect(cutByList.isEmpty, "a row whose portrait is cut off by the list's edge arrives with the page")
        let cutByTracker = PageFlightPlanner.open(rows: [row("m", y: 100)], rowViewport: listViewport, plates: ["m": plate(y: -10)], plateViewport: trackerViewport)
        expect(cutByTracker.isEmpty, "and so does one whose plate's portrait is cut off by the tracker's")
        let whole = PageFlightPlanner.open(rows: [row("m", y: -12)], rowViewport: listViewport, plates: ["m": plate(y: 100)], plateViewport: trackerViewport)
        expect(whole.count == 1, "a portrait exactly inside the viewport's edge flies")
    }

    private static func theLegsAreNumberedInListOrderAmongThoseThatFly() {
        let rows = [row("a", y: 0), row("skipped", y: 100), row("b", y: 200), row("c", y: 300)]
        let plates = ["a": plate(y: 0), "b": plate(y: 100), "c": plate(y: 200)]
        let legs = PageFlightPlanner.open(rows: rows, rowViewport: listViewport, plates: plates, plateViewport: trackerViewport)
        expect(legs.map(\.id) == ["a", "b", "c"] && legs.map(\.order) == [0, 1, 2], "the skipped row leaves no gap in the stagger, got \(legs.map(\.order))")
    }

    private static func anOpeningLegGoesFromThePlatesPictureToTheRowsPicture() {
        let r = row("m", y: 100)
        let p = plate(y: 120)
        let leg = PageFlightPlanner.open(rows: [r], rowViewport: listViewport, plates: ["m": p], plateViewport: trackerViewport)[0]
        expect(leg.portraitFrom == p.portrait && leg.portraitTo == r.portrait, "the portrait goes from the circle its picture shows in on the plate to the one on the row, exactly")
    }

    private static func aClosingLegGoesFromTheRowsPictureToThePlatesPicture() {
        let r = row("m", y: 100)
        let p = plate(y: 120)
        let leg = PageFlightPlanner.close(rows: [r], rowViewport: listViewport, plates: ["m": p], plateViewport: trackerViewport)[0]
        expect(leg.portraitFrom == r.portrait && leg.portraitTo == p.portrait, "the portrait goes from the row's circle to the plate's, exactly")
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
