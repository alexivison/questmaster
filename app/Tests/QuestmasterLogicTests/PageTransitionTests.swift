import Foundation
import QuestmasterCore

/// The page switch's state machine: which style a request gets, what a request means mid-switch, the phases and what an interrupt cuts.
struct PageTransitionTests {
    static func run() {
        everySwitchFadesUnlessMotionIsReduced()
        reduceMotionSwapsAtOnce()
        aRequestForThePageHeadedToIsIgnored()
        aRequestForTheOtherPageMidSwitchLandsThenStarts()
        thePhasesRunInOrderAndSettle()
        anInterruptHasSomethingToCutOnlyWhileRunning()
    }

    private static func everySwitchFadesUnlessMotionIsReduced() {
        var transition = PageTransition()
        expect(transition.request(.dashboard, shown: .terminal, reduceMotion: false) == .start(.fade), "the first open is a fade")
        transition.began(to: .dashboard)
        transition.started()
        transition.landed()
        transition.settled()
        expect(transition.request(.terminal, shown: .dashboard, reduceMotion: false) == .start(.fade), "a close is a fade")
        expect(transition.request(.dashboard, shown: .terminal, reduceMotion: false) == .start(.fade), "so is every later open")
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

    private static func aRequestForTheOtherPageMidSwitchLandsThenStarts() {
        var transition = PageTransition()
        transition.began(to: .dashboard)
        transition.started()
        expect(transition.request(.terminal, shown: .dashboard, reduceMotion: false) == .landThenStart(.fade), "a second toggle lands the switch, then fades back")
        expect(transition.request(.terminal, shown: .dashboard, reduceMotion: true) == .landThenStart(.instant), "under Reduce Motion it lands, then swaps")
        var preparing = PageTransition()
        preparing.began(to: .dashboard)
        expect(preparing.request(.terminal, shown: .dashboard, reduceMotion: false) == .landThenStart(.fade), "the same while still preparing")
    }

    private static func thePhasesRunInOrderAndSettle() {
        var transition = PageTransition()
        expect(transition.phase == .idle && transition.target == nil && !transition.isRunning, "it starts idle")
        transition.began(to: .dashboard)
        expect(transition.phase == .preparing(.dashboard) && transition.isRunning && transition.target == .dashboard, "preparing")
        transition.started()
        expect(transition.phase == .running(.dashboard) && transition.isRunning, "running")
        transition.landed()
        expect(transition.phase == .landed(.dashboard) && !transition.isRunning && transition.target == .dashboard, "landed is no longer running")
        transition.settled()
        expect(transition.phase == .idle && transition.target == nil, "settled, idle again")
        transition.started()
        transition.landed()
        expect(transition.phase == .idle, "events out of order change nothing")
    }

    private static func anInterruptHasSomethingToCutOnlyWhileRunning() {
        var transition = PageTransition()
        expect(!transition.hasSomethingToCutShort, "idle has nothing to cut")
        transition.began(to: .terminal)
        expect(transition.hasSomethingToCutShort, "preparing can be cut")
        transition.started()
        expect(transition.hasSomethingToCutShort, "running can be cut")
        transition.landed()
        expect(!transition.hasSomethingToCutShort, "landed has nothing to cut")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fatalError(message)
        }
    }
}
