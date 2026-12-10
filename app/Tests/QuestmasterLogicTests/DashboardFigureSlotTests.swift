import Foundation
import QuestmasterCore

/// The slot beside the Battle Report's message field: sized from the idle art about the body column, one for every class.
struct DashboardFigureSlotTests {
    static func run() {
        anExtentIsCountedFromTheBodyColumnNotTheBoundingBox()
        aStaffOnOneSideWidensThatSideOnly()
        theSlotFitsTheWidestAndTallestFigureAndRoundsUp()
        aFamiliarCountsAtItsOwnPixelSize()
        aKindWithNoArtLeavesTheOtherAlone()
        noArtLeavesTheFieldItsWholeWidth()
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

    private static func theSlotFitsTheWidestAndTallestFigureAndRoundsUp() {
        let narrow = DashboardFigureExtent(left: 30, right: 36, height: 120)
        let wide = DashboardFigureExtent(left: 51, right: 66, height: 150)
        let slot = DashboardFigureSlot.fitting(
            masters: narrow.union(wide), masterPixel: 1, familiars: nil, familiarPixel: 0.5, step: 5
        )
        // 2 x 66 = 132 wide, 150 tall; the width rounds up to 135.
        expect(slot == DashboardFigureSlot(width: 135, height: 150), "the widest and tallest, rounded up, \(slot)")
        expect(slot.fieldWidth(contentWidth: 520, gap: 10) == 375, "the field takes the rest")
    }

    private static func aFamiliarCountsAtItsOwnPixelSize() {
        let master = DashboardFigureExtent(left: 20, right: 20, height: 100)
        let familiar = DashboardFigureExtent(left: 90, right: 90, height: 140)
        let slot = DashboardFigureSlot.fitting(masters: master, masterPixel: 1, familiars: familiar, familiarPixel: 0.5, step: 5)
        // The familiar's 180 columns draw 90 points wide and its 140 rows 70 tall; the master's 40 columns draw 40 and its 100 rows 100.
        expect(slot == DashboardFigureSlot(width: 90, height: 100), "each kind at its own pixel, \(slot)")
    }

    private static func aKindWithNoArtLeavesTheOtherAlone() {
        let slot = DashboardFigureSlot.fitting(
            masters: nil, masterPixel: 1, familiars: DashboardFigureExtent(left: 10, right: 12, height: 31), familiarPixel: 1, step: 5
        )
        expect(slot == DashboardFigureSlot(width: 25, height: 35), "familiars alone, \(slot)")
    }

    private static func noArtLeavesTheFieldItsWholeWidth() {
        let slot = DashboardFigureSlot.fitting(masters: nil, masterPixel: 1, familiars: nil, familiarPixel: 1, step: 5)
        expect(slot == DashboardFigureSlot(width: 0, height: 0), "an empty slot, \(slot)")
        expect(slot.fieldWidth(contentWidth: 520, gap: 10) == 520, "the field spans the content")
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
