import Foundation
import QuestmasterCore

/// The slot of the figure in the Battle Report's Log: sized from the figure's own frames about the body column, one for every class.
struct DashboardFigureSlotTests {
    static func run() {
        anExtentIsCountedFromTheBodyColumnNotTheBoundingBox()
        aStaffOnOneSideWidensThatSideOnly()
        theSlotIsTheFiguresOwnSpanAndTallestFrameRoundedUp()
        aFamiliarsSlotCountsAtItsOwnPixelSize()
        aStaffOnOneSideWidensThatSideOfTheSlotOnly()
        noArtLeavesAnEmptySlot()
        everySteadyLoopCountsAndTheOneShotsDoNot()
        idleRestFramesAreTheStillAndTheBreathing()
        anAuthoredIdleLoopRestsOnItsLoopFrames()
    }

    private static func anExtentIsCountedFromTheBodyColumnNotTheBoundingBox() {
        // Columns 10...30 with the body on 14: 4 columns left of its edge, 17 right (column 30's right edge is 31).
        let extent = DashboardFigureExtent(columns: 10...30, rows: 20...99, bodyColumn: 14, footRow: 99)
        expect(extent == DashboardFigureExtent(left: 4, right: 17, height: 80), "reach about the body column, \(extent)")
        expect(extent.halfWidth == 17, "the slot half is the longer side")
    }

    private static func aStaffOnOneSideWidensThatSideOnly() {
        let plain = DashboardFigureExtent(columns: 40...60, rows: 0...99, bodyColumn: 50, footRow: 99)
        let staff = DashboardFigureExtent(columns: 40...80, rows: 0...99, bodyColumn: 50, footRow: 99)
        expect(staff.left == plain.left, "the staff leaves the left side alone")
        expect(staff.right == plain.right + 20, "the staff widens the right side")
        expect(plain.union(staff) == staff, "the union keeps the furthest each way")
    }

    private static func theSlotIsTheFiguresOwnSpanAndTallestFrameRoundedUp() {
        // 30 columns left of the body and 36 right: 66 across, which rounds to 70; 120 tall. Its box on the body is 72 across (twice the longer
        // side), 75 rounded, with its left edge 30 - 37.5 = -7.5 from the slot's.
        let slot = DashboardFigureSlot.fitting(extent: DashboardFigureExtent(left: 30, right: 36, height: 120), pixel: 1, step: 5)
        expect(slot == DashboardFigureSlot(width: 70, height: 120, figureWidth: 75, figureOffset: -7.5), "the span and the tallest, rounded up, \(slot)")
        let even = DashboardFigureSlot.fitting(extent: DashboardFigureExtent(left: 40, right: 40, height: 150), pixel: 1, step: 5)
        expect(even.width == 80 && even.figureWidth == 80 && even.figureOffset == 0, "a figure the same either side needs no shift, \(even)")
    }

    private static func aFamiliarsSlotCountsAtItsOwnPixelSize() {
        let familiar = DashboardFigureExtent(left: 90, right: 90, height: 140)
        let slot = DashboardFigureSlot.fitting(extent: familiar, pixel: 0.5, step: 5)
        // The familiar's 180 columns draw 90 points wide and its 140 rows 70 tall.
        expect(slot == DashboardFigureSlot(width: 90, height: 70), "the familiar at its own pixel, \(slot)")
    }

    private static func aStaffOnOneSideWidensThatSideOfTheSlotOnly() {
        let plain = DashboardFigureSlot.fitting(extent: DashboardFigureExtent(left: 40, right: 40, height: 100), pixel: 1, step: 5)
        let staff = DashboardFigureSlot.fitting(extent: DashboardFigureExtent(left: 40, right: 60, height: 100), pixel: 1, step: 5)
        expect(staff.width == plain.width + 20, "the staff adds its own 20, not the long side twice over: \(plain.width) to \(staff.width)")
    }

    private static func noArtLeavesAnEmptySlot() {
        let slot = DashboardFigureSlot(width: 0, height: 0)
        expect(slot.figureWidth == 0 && slot.figureOffset == 0, "an empty slot draws nothing, \(slot)")
    }

    private static func everySteadyLoopCountsAndTheOneShotsDoNot() {
        guard let animation = try? AvatarAnimationFixture.decode(AvatarAnimationFixture.classJSON("druid")) else {
            expect(false, "the druid file should decode")
            return
        }
        let frames = animation.figureFrames
        let names = frames.map(\.name)
        expect(Set(names).isSuperset(of: Set(animation.idleRestFrameNames)), "the idle's rest frames are in, \(names.prefix(6))")
        expect(names.contains { $0.hasPrefix("02-pondering-f") }, "so are the steady poses' loops, \(names)")
        expect(!names.contains { $0.hasPrefix("08-release") || $0.hasPrefix("10-catching") || $0.hasPrefix("12-bow") }, "the one-shots are out, \(names)")
        expect(Set(frames).count == frames.count, "each frame and placement once")
        expect(frames.count > animation.idleRestFrameNames.count, "more than the idle's")
    }

    private static func idleRestFramesAreTheStillAndTheBreathing() {
        var json = AvatarAnimationFixture.classJSON("druid")
        var idle = json["idle"] as? [String: Any] ?? [:]
        var breathing = idle["breathing"] as? [String: Any] ?? [:]
        breathing["frames"] = ["01-idle-breath-f2.png", "01-idle-breath-f1.png", "01-idle-breath-f2.png"].map { ["file": $0, "seconds": 0.1] }
        breathing["resume_frame"] = "01-idle-breath-f1.png"
        idle["breathing"] = breathing
        json["idle"] = idle
        guard let animation = try? AvatarAnimationFixture.decode(json) else {
            expect(false, "the edited druid file should decode")
            return
        }
        expect(
            animation.idleRestFrameNames == ["01-idle-f1", "01-idle-breath-f2", "01-idle-breath-f1"],
            "the still, then each breathing frame once and no fidget, \(animation.idleRestFrameNames)"
        )
    }

    private static func anAuthoredIdleLoopRestsOnItsLoopFrames() {
        guard let animation = try? AvatarAnimationFixture.decode(AvatarAnimationFixture.classJSON("barbarian")),
              let loop = animation.animation(for: .idle)?.loop else {
            expect(false, "the barbarian's file should decode with an idle loop")
            return
        }
        let frames = loop.character.steps.map(\.frame)
        let names = animation.idleRestFrameNames
        expect(names.count == Set(frames).count && !names.isEmpty, "each loop frame once, \(names)")
        expect(Set(names) == Set(frames.map { "01-idle-f\($0)" }), "named by the loop's frames, \(names)")
    }

    private static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            fputs("DashboardFigureSlotTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
