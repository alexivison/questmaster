import Foundation
import QuestmasterCore
import Testing

/// The right column's motion: when the list takes and gives back the column's room, what a request mid-step does, and Reduce Motion.
struct DashboardColumnMotionTests {
    @Test static func anOpeningTakesTheRoomAtOnceAndAClosingGivesItBackAtTheEnd() {
        var motion = DashboardColumnMotion(open: false)
        expect(!motion.layoutOpen && !motion.isRunning, "a closed column starts at rest with no room")
        expect(motion.request(open: true, animated: true, reduceMotion: false) == .animate, "opening animates")
        expect(motion.layoutOpen && motion.isRunning && motion.target, "the list takes the room at the start, under the arriving column")
        motion.finished()
        expect(motion.layoutOpen && !motion.isRunning, "the room stays once it is open")
        expect(motion.request(open: false, animated: true, reduceMotion: false) == .animate, "closing animates")
        expect(motion.layoutOpen && motion.isRunning && !motion.target, "the room is kept while the column leaves")
        motion.finished()
        expect(!motion.layoutOpen && !motion.isRunning, "the list gets the room back at the end of the closing")
    }

    @Test static func aRequestForWhereTheColumnIsHeadedIsUnchanged() {
        var open = DashboardColumnMotion(open: true)
        expect(open.request(open: true, animated: true, reduceMotion: false) == .unchanged, "an open column asked to open does nothing")
        var closing = DashboardColumnMotion(open: true)
        _ = closing.request(open: false, animated: true, reduceMotion: false)
        expect(closing.request(open: false, animated: true, reduceMotion: false) == .unchanged, "nor does one already closing")
        expect(closing.isRunning && closing.layoutOpen, "and the step runs on")
    }

    @Test static func aSecondToggleMidStepReversesFromWhereItStands() {
        var motion = DashboardColumnMotion(open: true)
        _ = motion.request(open: false, animated: true, reduceMotion: false)
        expect(motion.request(open: true, animated: true, reduceMotion: false) == .animate, "opening again mid-closing animates back")
        expect(motion.layoutOpen && motion.target, "the room was never given back")
        motion.finished()
        expect(motion.layoutOpen && !motion.isRunning && motion.target, "it lands open, with nothing left running")

        var opening = DashboardColumnMotion(open: false)
        _ = opening.request(open: true, animated: true, reduceMotion: false)
        expect(opening.request(open: false, animated: true, reduceMotion: false) == .animate, "closing mid-opening animates back out")
        expect(opening.layoutOpen && !opening.target, "the room is kept until the column is gone")
        opening.finished()
        expect(!opening.layoutOpen && !opening.isRunning && !opening.target, "it lands closed, with the room given back")
    }

    @Test static func reduceMotionAndAHiddenPageSnap() {
        var reduced = DashboardColumnMotion(open: false)
        expect(reduced.request(open: true, animated: true, reduceMotion: true) == .snap, "Reduce Motion opens at once")
        expect(reduced.layoutOpen && !reduced.isRunning, "with the room and nothing running")
        expect(reduced.request(open: false, animated: true, reduceMotion: true) == .snap && !reduced.layoutOpen, "and closes at once")

        var hidden = DashboardColumnMotion(open: true)
        expect(hidden.request(open: false, animated: false, reduceMotion: false) == .snap && !hidden.layoutOpen && !hidden.isRunning, "a page that is not on screen snaps")

        var running = DashboardColumnMotion(open: true)
        _ = running.request(open: false, animated: true, reduceMotion: false)
        expect(running.request(open: true, animated: true, reduceMotion: true) == .snap && running.layoutOpen && !running.isRunning, "Reduce Motion mid-step lands the step at once")
    }

    @Test static func aFinishWithNothingRunningChangesNothing() {
        var motion = DashboardColumnMotion(open: true)
        motion.finished()
        expect(motion == DashboardColumnMotion(open: true), "nothing runs, nothing changes")
    }

    @Test static func theColumnSlidesInAcrossItsWidth() {
        expect(DashboardColumnMotion.offset(presence: 0, columnWidth: 640) == 640, "gone, it stands a whole width out")
        expect(DashboardColumnMotion.offset(presence: 1, columnWidth: 640) == 0, "in place, it stands at its slot")
        expect(DashboardColumnMotion.offset(presence: 0.25, columnWidth: 640) == 480, "a quarter in, three quarters out")
        expect(DashboardColumnMotion.offset(presence: 2, columnWidth: 640) == 0 && DashboardColumnMotion.offset(presence: -1, columnWidth: 640) == 640, "presence is clamped")
    }
}
