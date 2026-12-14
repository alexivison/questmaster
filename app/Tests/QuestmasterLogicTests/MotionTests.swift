import Foundation
import QuestmasterCore

/// The motion tokens (.agents/skills/app-ui/references/motion.md): two steps, one easing, and Reduce Motion skipping a transition.
struct MotionTests {
    static func run() {
        stepsAreShortAndFastIsFaster()
        reduceMotionSkipsTheStepInsteadOfShorteningIt()
        theEasingRunsFromZeroToOneAndEasesOut()
        theSnappyEasingLeavesFasterAndSettlesLonger()
        theBreathingEasingEasesInAndOutSymmetrically()
        steppedLoopsHoldAFewValuesASecond()
        print("MotionTests: all tests passed")
    }

    /// A continuous animation is a list of values held in turn: a lap stops a step short of its end, a breath goes up
    /// and back on the breathing easing, a run ends on its end and takes no more steps than it has places to be.
    private static func steppedLoopsHoldAFewValuesASecond() {
        expect(MotionLoop.stepsPerSecond == 30, "a stepped animation changes 30 times a second, got \(MotionLoop.stepsPerSecond)")
        expect(MotionLoop.stepCount(duration: 1.2) == 36 && MotionLoop.stepCount(duration: 0.01) == 1, "1.2s takes 36 steps and a short one at least 1")
        expect(MotionLoop.stepCount(duration: 60, limit: 200) == 200 && MotionLoop.stepCount(duration: 1, limit: 200) == 30, "a limit caps the steps and raises none")
        expect(MotionLoop.stepCount(duration: 60, limit: 0) == 1, "a run with nowhere to go still has one step")

        let lap = MotionLoop.lap(from: 0, to: -2 * Double.pi, count: 36)
        expect(lap.count == 36 && lap[0] == 0 && abs(lap[35] + 2 * Double.pi * 35 / 36) < 1e-9, "a turn starts at 0 and stops one step short of the whole turn, got \(lap[35])")
        expect(zip(lap, lap.dropFirst()).allSatisfy { abs(($1 - $0) + 2 * Double.pi / 36) < 1e-9 }, "its steps are even")

        let breath = MotionLoop.breath(from: 0.25, to: 1, count: 48)
        expect(breath.count == 48 && breath[0] == 0.25 && breath[24] == 1, "a breath starts at its floor and peaks halfway, got \(breath[0]) and \(breath[24])")
        expect((1..<24).allSatisfy { abs(breath[$0] - breath[48 - $0]) < 1e-9 }, "the way down mirrors the way up")
        expect(zip(breath.prefix(25), breath.prefix(25).dropFirst()).allSatisfy { $0 < $1 }, "it rises steadily to the peak")
        expect(breath[1] - breath[0] < breath[12] - breath[11], "it eases in: slower at the floor than midway")

        let run = MotionLoop.run(from: -30, to: 100, count: 13)
        expect(run.count == 13 && abs(run[12] - 100) < 1e-9 && abs(run[0] + 20) < 1e-9, "a run moves a step at once and ends on its end, got \(run)")
        expect(MotionLoop.lap(from: 0, to: 1, count: 0) == [0] && MotionLoop.run(from: 0, to: 1, count: 0) == [1], "no count is one step")
    }

    /// A pulse that eases up and back has its own curve, the system's ease in and out: slow at both ends, mirrored, and
    /// unlike the one-shot's, which starts at full speed.
    private static func theBreathingEasingEasesInAndOutSymmetrically() {
        let breathing = MotionEasing.breathingControlPoints
        let oneShot = MotionEasing.controlPoints
        expect(breathing.x1 > 0 && breathing.y1 == 0, "it starts slow: its first control point leaves the start along the time axis, got \(breathing)")
        expect(breathing.y2 == 1 && breathing.x2 < 1, "it ends slow: its last control point arrives at full progress before the end, got \(breathing)")
        expect(abs((1 - breathing.x2) - breathing.x1) < 1e-9, "it mirrors itself, so the way down matches the way up, got \(breathing)")
        expect(oneShot.x1 == 0, "the one-shot starts at full speed")
        expect(breathing.x1 != oneShot.x1 || breathing.x2 != oneShot.x2, "the breathing curve is its own, not the one-shot's")
    }

    private static func stepsAreShortAndFastIsFaster() {
        expect(MotionStep.fast.seconds == 0.12, "the fast step is 0.12s, got \(MotionStep.fast.seconds)")
        expect(MotionStep.standard.seconds == 0.18, "the standard step is 0.18s (the dock panels' motion), got \(MotionStep.standard.seconds)")
        expect(MotionStep.fast.seconds < MotionStep.standard.seconds, "fast is faster than standard")
    }

    private static func reduceMotionSkipsTheStepInsteadOfShorteningIt() {
        for step in [MotionStep.fast, .standard] {
            expect(step.duration(reduceMotion: false) == step.seconds, "\(step) runs its own length")
            expect(step.duration(reduceMotion: true) == 0, "\(step) doesn't run under Reduce Motion")
        }
    }

    private static func theEasingRunsFromZeroToOneAndEasesOut() {
        expect(MotionEasing.eased(0) == 0 && MotionEasing.eased(1) == 1, "the easing runs from 0 to 1")
        expect(MotionEasing.eased(-1) == 0 && MotionEasing.eased(2) == 1, "progress outside 0...1 clamps")
        expect(MotionEasing.eased(0.5) > 0.5, "it eases out: past halfway at half the time, got \(MotionEasing.eased(0.5))")
        let samples = stride(from: 0.0, through: 1.0, by: 0.05).map(MotionEasing.eased)
        expect(zip(samples, samples.dropFirst()).allSatisfy { $0 < $1 }, "it rises steadily: \(samples)")
        let gains = zip(samples, samples.dropFirst()).map { $1 - $0 }
        expect(zip(gains, gains.dropFirst()).allSatisfy { $0 >= $1 - 1e-9 }, "quick at first, settling: each step gains no more than the last, got \(gains)")
        // The system's own ease-out, cubic-bezier(0, 0, 0.58, 1), is at 0.684 halfway through the time.
        expect(abs(MotionEasing.eased(0.5) - 0.684) < 0.005, "it traces the system ease-out, got \(MotionEasing.eased(0.5)) at 0.5")
    }

    private static func theSnappyEasingLeavesFasterAndSettlesLonger() {
        expect(MotionEasing.snapped(0) == 0 && MotionEasing.snapped(1) == 1 && MotionEasing.snapped(2) == 1, "Snappy runs from 0 to 1 and clamps")
        let samples = stride(from: 0.0, through: 1.0, by: 0.05).map(MotionEasing.snapped)
        expect(zip(samples, samples.dropFirst()).allSatisfy { $0 < $1 }, "it rises steadily: \(samples)")
        // The Bézier (0.2, 0, 0, 1) is at about 0.878 halfway through the time; the ease-out's 0.684 is the app's other curve.
        expect(abs(MotionEasing.snapped(0.5) - 0.878) < 0.005, "it traces (0.2, 0, 0, 1), got \(MotionEasing.snapped(0.5)) at 0.5")
        expect(MotionEasing.snapped(0.5) > MotionEasing.eased(0.5), "it is further along than the ease-out at half the time")
        expect(MotionEasing.controlPoints == (x1: 0.0, y1: 0.0, x2: 0.58, y2: 1.0), "the ease-out stays as it was")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fatalError(message)
        }
    }
}
