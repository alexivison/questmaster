import CoreGraphics
import Foundation
import QuestmasterCore

/// The Worker Log's familiars: which art size each place draws, the pills' widths, the dim, the band's height, and the selected familiar's slide.
struct WorkerLogSpritesTests {
    static func run() {
        theTabDrawsTheSmallestSizeAndTheFocusTheLargest()
        everyClassHasThreeSizesAtTheirScales()
        aPillHoldsItsLabelAndNeverIsNarrowerThanItsFamiliar()
        onlyADoneWorkerIsDimmed()
        theBandHoldsTheTallestFigureOrTheTag()
        theFocusedWorkerIsTheSelectedOneOrTheOnlyOne()
        familiarsStandOnTheirPillsOnAllAndTheSelectedOneBesideTheTag()
        selectingATabSlidesTheFamiliarToTheTag()
        returningToAllSlidesItBack()
        movingBetweenWorkersSlidesTheNewOneIn()
        nothingSlidesAtStartupOrUnderReduceMotion()
        aMasterSwitchSlidesNothing()
        aSlideNeedsADifferentFocusedWorker()
        aSlideStepsThroughTheDesignedSizes()
        pillsShowFamiliarsOnAllOnly()
        theMarkerStandsOverAllOnAllOnly()
        aSlideEasesOutAndSnapsToTheDeviceGrid()
        theFirstRowAndAMasterSwitchAreTheBaseline()
        staggeredLeaversKeepTheirPlaces()
        aJoinFadesInItsPillThenPlaysItsEntrance()
        aJoinedFamiliarWithoutEntranceArtPopsInOnceItsPillLands()
        aLeaverFadesOutWhereItStood()
        aLeaverThatWasStillFadingInLeavesFromWhereItGot()
        reduceMotionAndAnEmptyRowPlayNothing()
        observingAgainChangesNothing()
        print("WorkerLogSpritesTests: all tests passed")
    }

    private static func theTabDrawsTheSmallestSizeAndTheFocusTheLargest() {
        // The sizes come largest first: 1.5x, 1.25x, 1x.
        expect(WorkerLogSpriteSize.tab.artIndex(sizeCount: 3) == 2, "a familiar on its pill should draw at 1x, the last size")
        expect(WorkerLogSpriteSize.focus.artIndex(sizeCount: 3) == 0, "a familiar beside the tag should draw at 1.5x, the first size")
        expect(WorkerLogSpriteSize.tab.artIndex(sizeCount: 1) == 0 && WorkerLogSpriteSize.focus.artIndex(sizeCount: 1) == 0,
               "one size serves both places")
        expect(WorkerLogSpriteSize.tab.artIndex(sizeCount: 0) == nil && WorkerLogSpriteSize.focus.artIndex(sizeCount: 0) == nil,
               "a class with no small art has no size")
    }

    private static let classes = ["barbarian", "bard", "cleric", "druid", "fighter", "necromancer", "paladin", "ranger", "rogue", "sorcerer", "wizard"]

    /// Each class's three small sizes come from their files: the 1.5x size draws at 1.5 times the designed scale, the 1.25x at 1.25 times, and the 1x
    /// at the designed one.
    private static func everyClassHasThreeSizesAtTheirScales() {
        let multipliers = [("1.5x", 1.5), ("1.25x", 1.25), ("1x", 1.0)]
        for classID in classes {
            let designed = AvatarAnimationFixture.familiar(classID)
            for (size, multiplier) in multipliers {
                guard let animation = try? AvatarAnimationFixture.decodeFamiliar(AvatarAnimationFixture.companySizeJSON(classID, size)) else {
                    fail("the \(classID)'s \(size) size should read")
                }
                expect(abs(animation.scalePercent - designed.scalePercent * multiplier) < 1e-6,
                       "the \(classID)'s \(size) size should draw at \(designed.scalePercent * multiplier)%, got \(animation.scalePercent)%")
            }
        }
    }

    private static func aPillHoldsItsLabelAndNeverIsNarrowerThanItsFamiliar() {
        let tabs = WorkerLogTabLayout.tabs(labelWidths: [18, 60, 60], minimumWidths: [20, 26, 100], labelPadding: 15, gap: 10)
        expect(tabs.map(\.width) == [48, 90, 100], "a pill is its label and padding, or its familiar's width if that is wider; got \(tabs.map(\.width))")
        expect(tabs.map(\.x) == [0, 58, 158], "pills stand a gap apart; got \(tabs.map(\.x))")
        expect(tabs[1].centre == 103, "a pill's centre is its middle")
        expect(WorkerLogTabLayout.contentWidth(of: tabs) == 258, "the row ends at its last pill")
        let wide = WorkerLogTabLayout.tabs(labelWidths: [10], minimumWidths: [75.5], labelPadding: 5, gap: 10)
        expect(wide.first?.width == 76, "a width rounds up to a whole point, so it still holds the familiar")
        expect(WorkerLogTabLayout.tabs(labelWidths: [], minimumWidths: [], labelPadding: 5, gap: 10).isEmpty, "no labels, no pills")
        expect(WorkerLogTabLayout.contentWidth(of: []) == 0, "an empty row has no width")
        for (index, tab) in tabs.dropFirst().enumerated() {
            let previous = tabs[index]
            expect(tab.x - (previous.x + previous.width) == 10, "neighbouring pills never overlap")
        }
    }

    private static func onlyADoneWorkerIsDimmed() {
        let kinds: [TrackerStatusKind] = [.working, .blocked, .done, .idle, .stopped, .needsInput, .error]
        for kind in kinds {
            expect(WorkerLogSprite.isDimmed(kind) == (kind == .done), "\(kind) should be \(kind == .done ? "dimmed" : "drawn whole")")
        }
    }

    private static func theBandHoldsTheTallestFigureOrTheTag() {
        expect(WorkerLogSprite.bandHeight(focusFigureHeight: 74, tagHeight: 50, step: 5) == 75, "a 74-high figure rounds up to 75, over a 50-high tag")
        expect(WorkerLogSprite.bandHeight(focusFigureHeight: 74, tagHeight: nil, step: 5) == 75, "the All tab keeps the same band")
        expect(WorkerLogSprite.bandHeight(focusFigureHeight: nil, tagHeight: 50, step: 5) == 50, "with no art the band is the tag's")
        expect(WorkerLogSprite.bandHeight(focusFigureHeight: nil, tagHeight: nil, step: 5) == 0, "with no art and no tag there is no band")
        expect(WorkerLogSprite.bandHeight(focusFigureHeight: 30, tagHeight: 50, step: 5) == 50, "a short figure leaves the tag's height")
    }

    private static let ids = ["a", "b", "c"]

    private static func theFocusedWorkerIsTheSelectedOneOrTheOnlyOne() {
        expect(WorkerLogSpriteMotion.focusedID(selectedID: "b", workerIDs: ids) == "b", "a selected tab names its worker")
        expect(WorkerLogSpriteMotion.focusedID(selectedID: nil, workerIDs: ids) == nil, "All has no focused worker")
        expect(WorkerLogSpriteMotion.focusedID(selectedID: nil, workerIDs: ["a"]) == "a", "a lone worker is focused, as its tag shows")
        expect(WorkerLogSpriteMotion.focusedID(selectedID: nil, workerIDs: []) == nil, "no workers, no focus")
    }

    private static func familiarsStandOnTheirPillsOnAllAndTheSelectedOneBesideTheTag() {
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        expect(ids.allSatisfy { motion.place(of: $0, workerIDs: ids, at: 0) == .tab }, "on All every familiar stands on its pill")
        motion.observe(master: "m", selectedID: "b", workerIDs: ids, animated: false, at: 1)
        expect(motion.place(of: "b", workerIDs: ids, at: 1) == .focus, "the selected worker stands beside the tag")
        expect(motion.place(of: "a", workerIDs: ids, at: 1) == .hidden && motion.place(of: "c", workerIDs: ids, at: 1) == .hidden,
               "the pills show no familiar while a worker's tab is selected")
        var lone = WorkerLogSpriteMotion()
        lone.observe(master: "m", selectedID: nil, workerIDs: ["a"], animated: true, at: 0)
        expect(lone.place(of: "a", workerIDs: ["a"], at: 0) == .focus, "a lone worker stands beside its tag")
    }

    private static func selectingATabSlidesTheFamiliarToTheTag() {
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        motion.observe(master: "m", selectedID: "b", workerIDs: ids, animated: true, at: 10)
        guard let slide = motion.activeSlide(at: 10) else {
            fail("selecting a tab should start a slide")
        }
        expect(slide.workerID == "b" && slide.direction == .toFocus, "the selected worker's familiar slides to the tag")
        expect(motion.place(of: "b", workerIDs: ids, at: 10.05) == .moving, "it is moving while the slide runs")
        expect(motion.place(of: "a", workerIDs: ids, at: 10.05) == .hidden, "the others are gone from their pills")
        let end = 10 + WorkerLogSpriteMotion.Slide.step.seconds
        expect(motion.activeSlide(at: end) == nil && motion.place(of: "b", workerIDs: ids, at: end) == .focus, "it rests beside the tag when the slide ends")
    }

    private static func returningToAllSlidesItBack() {
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        motion.observe(master: "m", selectedID: "b", workerIDs: ids, animated: true, at: 10)
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 20)
        guard let slide = motion.activeSlide(at: 20) else {
            fail("returning to All should start a slide")
        }
        expect(slide.workerID == "b" && slide.direction == .toTab, "the familiar that stood beside the tag slides back to its pill")
        expect(motion.place(of: "b", workerIDs: ids, at: 20.05) == .moving && motion.place(of: "a", workerIDs: ids, at: 20.05) == .tab,
               "the others stand on their pills while it slides")
        expect(motion.place(of: "b", workerIDs: ids, at: 21) == .tab, "it stands on its pill when the slide ends")
    }

    private static func movingBetweenWorkersSlidesTheNewOneIn() {
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        motion.observe(master: "m", selectedID: "a", workerIDs: ids, animated: true, at: 10)
        motion.observe(master: "m", selectedID: "c", workerIDs: ids, animated: true, at: 10.05)
        expect(motion.activeSlide(at: 10.05)?.workerID == "c" && motion.activeSlide(at: 10.05)?.direction == .toFocus,
               "the newly selected worker slides in from its pill")
        expect(motion.place(of: "a", workerIDs: ids, at: 10.05) == .hidden, "the worker that was selected is simply gone from the tag")
    }

    private static func nothingSlidesAtStartupOrUnderReduceMotion() {
        var startup = WorkerLogSpriteMotion()
        startup.observe(master: "m", selectedID: "b", workerIDs: ids, animated: true, at: 0)
        expect(startup.activeSlide(at: 0) == nil, "the first selection seen is the baseline, so opening the log slides nothing")
        expect(startup.place(of: "b", workerIDs: ids, at: 0) == .focus, "and the familiar is simply beside the tag")
        var reduced = WorkerLogSpriteMotion()
        reduced.observe(master: "m", selectedID: nil, workerIDs: ids, animated: false, at: 0)
        reduced.observe(master: "m", selectedID: "b", workerIDs: ids, animated: false, at: 1)
        expect(reduced.activeSlide(at: 1) == nil, "Reduce Motion skips the slide")
        reduced.observe(master: "m", selectedID: nil, workerIDs: ids, animated: false, at: 2)
        expect(reduced.activeSlide(at: 2) == nil, "and the slide back")
        var same = WorkerLogSpriteMotion()
        same.observe(master: "m", selectedID: "b", workerIDs: ids, animated: true, at: 0)
        same.observe(master: "m", selectedID: "b", workerIDs: ids, animated: true, at: 5)
        expect(same.activeSlide(at: 5) == nil, "a selection that did not change slides nothing")
    }

    private static func aSlideEasesOutAndSnapsToTheDeviceGrid() {
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        motion.observe(master: "m", selectedID: "b", workerIDs: ids, animated: true, at: 10)
        guard let toFocus = motion.activeSlide(at: 10) else {
            fail("a slide should start")
        }
        let tab = CGPoint(x: 100, y: 40), focus = CGPoint(x: 20, y: 0)
        let step = WorkerLogSpriteMotion.Slide.step.seconds
        expect(toFocus.position(tab: tab, focus: focus, at: 10, displayScale: 2) == tab, "a slide to the tag starts on the pill")
        expect(toFocus.position(tab: tab, focus: focus, at: 10 + step, displayScale: 2) == focus, "and ends beside the tag")
        let middle = toFocus.position(tab: tab, focus: focus, at: 10 + step / 2, displayScale: 2)
        expect(middle.x < 60, "it eases out: past half the way at half the time, got \(middle.x)")
        for fraction in stride(from: 0.1, through: 0.9, by: 0.1) {
            let point = toFocus.position(tab: tab, focus: focus, at: 10 + step * fraction, displayScale: 2)
            expect(point.x * 2 == (point.x * 2).rounded() && point.y * 2 == (point.y * 2).rounded(), "every step lands on a device pixel at 2x")
        }
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 20)
        guard let toTab = motion.activeSlide(at: 20) else {
            fail("the slide back should start")
        }
        expect(toTab.position(tab: tab, focus: focus, at: 20, displayScale: 2) == focus, "a slide back starts beside the tag")
        expect(toTab.position(tab: tab, focus: focus, at: 20 + step, displayScale: 2) == tab, "and ends on the pill")
    }

    private static func aMasterSwitchSlidesNothing() {
        // Master A on All, then master B whose saved tab is b2: its restored selection is a baseline, not a selection.
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "A", selectedID: nil, workerIDs: ["a1", "a2"], animated: true, at: 0)
        motion.observe(master: "B", selectedID: "b2", workerIDs: ["b1", "b2"], animated: true, at: 10)
        expect(motion.activeSlide(at: 10) == nil && motion.place(of: "b2", workerIDs: ["b1", "b2"], at: 10) == .focus,
               "a master whose saved tab is a worker's stands that familiar beside the tag with no slide")
        // Master A on a1, then master B on b2.
        var tabbed = WorkerLogSpriteMotion()
        tabbed.observe(master: "A", selectedID: "a1", workerIDs: ["a1", "a2"], animated: true, at: 0)
        tabbed.observe(master: "B", selectedID: "b2", workerIDs: ["b1", "b2"], animated: true, at: 10)
        expect(tabbed.activeSlide(at: 10) == nil, "a switch from one worker's tab to another master's slides nothing")
        // Master A on a1, then master B on All: nothing slides back either.
        tabbed.observe(master: "A", selectedID: nil, workerIDs: ["a1", "a2"], animated: true, at: 20)
        expect(tabbed.activeSlide(at: 20) == nil, "a switch to a master on All slides nothing back")
        // A slide in flight is dropped by the switch, and the next change on the new master slides again.
        var flight = WorkerLogSpriteMotion()
        flight.observe(master: "A", selectedID: nil, workerIDs: ["a1", "a2"], animated: true, at: 0)
        flight.observe(master: "A", selectedID: "a1", workerIDs: ["a1", "a2"], animated: true, at: 10)
        flight.observe(master: "B", selectedID: nil, workerIDs: ["b1", "b2"], animated: true, at: 10.05)
        expect(flight.activeSlide(at: 10.05) == nil, "a master switch ends a slide in flight")
        flight.observe(master: "B", selectedID: "b1", workerIDs: ["b1", "b2"], animated: true, at: 20)
        expect(flight.activeSlide(at: 20)?.workerID == "b1", "a tab chosen on the new master slides")
    }

    private static func aSlideNeedsADifferentFocusedWorker() {
        // Two workers, a's tab selected, b deleted: the selection falls to All, but a is still the worker whose tag shows (the lone worker).
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: "a", workerIDs: ["a", "b"], animated: true, at: 0)
        motion.observe(master: "m", selectedID: nil, workerIDs: ["a"], animated: true, at: 10)
        expect(motion.activeSlide(at: 10) == nil && motion.place(of: "a", workerIDs: ["a"], at: 10) == .focus,
               "deleting the other worker moves no familiar: a stays beside its tag")
        // The tab's own worker deleted: its tag goes, and there is no pill to return to.
        var gone = WorkerLogSpriteMotion()
        gone.observe(master: "m", selectedID: "b", workerIDs: ["a", "b", "c"], animated: true, at: 0)
        gone.observe(master: "m", selectedID: nil, workerIDs: ["a", "c"], animated: true, at: 10)
        expect(gone.activeSlide(at: 10) == nil, "a selected worker that is deleted slides back to no pill")
        // 2 -> 1 workers on All: the remaining worker takes the tag; 1 -> 2: it goes back to a pill.
        var shrink = WorkerLogSpriteMotion()
        shrink.observe(master: "m", selectedID: nil, workerIDs: ["a", "b"], animated: true, at: 0)
        shrink.observe(master: "m", selectedID: nil, workerIDs: ["a"], animated: true, at: 10)
        expect(shrink.activeSlide(at: 10)?.workerID == "a" && shrink.activeSlide(at: 10)?.direction == .toFocus,
               "the remaining worker slides from its pill to the tag when the row goes")
        shrink.observe(master: "m", selectedID: nil, workerIDs: ["a", "c"], animated: true, at: 20)
        expect(shrink.activeSlide(at: 20)?.workerID == "a" && shrink.activeSlide(at: 20)?.direction == .toTab,
               "and back to its pill when a second worker arrives")
        // A worker that joins or leaves while the same worker stays focused slides nothing.
        var steady = WorkerLogSpriteMotion()
        steady.observe(master: "m", selectedID: "a", workerIDs: ["a", "b"], animated: true, at: 0)
        steady.observe(master: "m", selectedID: "a", workerIDs: ["a", "b", "c"], animated: true, at: 10)
        expect(steady.activeSlide(at: 10) == nil, "a worker joining another's tab slides nothing")
        var allSteady = WorkerLogSpriteMotion()
        allSteady.observe(master: "m", selectedID: nil, workerIDs: ["a", "b"], animated: true, at: 0)
        allSteady.observe(master: "m", selectedID: nil, workerIDs: ["a", "b", "c"], animated: true, at: 10)
        expect(allSteady.activeSlide(at: 10) == nil, "a worker joining on All slides nothing")
    }

    private static func aSlideStepsThroughTheDesignedSizes() {
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        motion.observe(master: "m", selectedID: "b", workerIDs: ids, animated: true, at: 10)
        guard let toFocus = motion.activeSlide(at: 10) else {
            fail("a slide should start")
        }
        let length = WorkerLogSpriteMotion.Slide.step.seconds
        // Three sizes, largest first (1.5x, 1.25x, 1x): the slide to the tag runs 1x, 1.25x, 1.5x.
        func indexes(_ slide: WorkerLogSpriteMotion.Slide, from start: Double) -> [Int] {
            stride(from: 0.0, through: 1.0, by: 0.05).map { slide.artIndex(sizeCount: 3, at: start + length * $0) }
        }
        let forward = indexes(toFocus, from: 10)
        expect(forward.first == 2 && forward.last == 0, "the slide to the tag starts at the pill's size and ends at the tag's, got \(forward)")
        expect(Set(forward) == [0, 1, 2], "it passes every designed size, got \(forward)")
        expect(forward == forward.sorted(by: >), "and never steps back, got \(forward)")
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 20)
        guard let toTab = motion.activeSlide(at: 20) else {
            fail("the slide back should start")
        }
        let backward = indexes(toTab, from: 20)
        expect(backward.first == 0 && backward.last == 2 && Set(backward) == [0, 1, 2] && backward == backward.sorted(), "the slide back steps down through every size, got \(backward)")
        expect(toFocus.artIndex(sizeCount: 1, at: 10.1) == 0 && toFocus.artIndex(sizeCount: 0, at: 10.1) == 0, "a class with one size, or none, keeps it")
        expect(toFocus.artIndex(sizeCount: 3, at: 10 + length * 5) == 0, "a slide long over rests at the tag's size")
        expect(WorkerLogSpriteSize.step(1).artIndex(sizeCount: 3) == 1 && WorkerLogSpriteSize.step(9).artIndex(sizeCount: 3) == 2
               && WorkerLogSpriteSize.step(-1).artIndex(sizeCount: 3) == 0 && WorkerLogSpriteSize.step(1).artIndex(sizeCount: 0) == nil,
               "a stepped size names a designed one, kept inside the sizes")
    }

    private static func pillsShowFamiliarsOnAllOnly() {
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        func shown(_ id: String, leaving: Bool = false, phase: WorkerLogTabsMotion.Phase? = nil, at now: TimeInterval = 0) -> WorkerLogPillFamiliar {
            motion.pillFamiliar(of: id, isLeaving: leaving, phase: phase, workerIDs: ids, at: now)
        }
        expect(shown("a") == .standing, "on All a familiar stands on its pill")
        expect(shown("a", phase: .waiting) == .hidden, "a joined familiar waits for its pill to land")
        expect(shown("a", phase: .entering(elapsed: 0.2)) == .entering(elapsed: 0.2), "and then plays its entrance")
        expect(shown("a", leaving: true) == .standing, "a leaver's familiar fades out on its pill on All")
        motion.observe(master: "m", selectedID: "b", workerIDs: ids, animated: false, at: 1)
        expect(ids.allSatisfy { shown($0, at: 1) == .hidden }, "on a worker's tab no pill shows a familiar")
        expect(shown("a", leaving: true, at: 1) == .hidden, "a leaver's familiar is not drawn on a worker's tab either")
        expect(shown("b", phase: .entering(elapsed: 0.2), at: 1) == .hidden, "nor does an entrance play on a pill then")
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 20)
        expect(shown("b", at: 20.05) == .hidden && shown("a", at: 20.05) == .standing, "a familiar on its way back is drawn by the slide, not on its pill")
        var lone = WorkerLogSpriteMotion()
        lone.observe(master: "m", selectedID: nil, workerIDs: ["a"], animated: true, at: 0)
        expect(lone.pillFamiliar(of: "a", isLeaving: false, phase: nil, workerIDs: ["a"], at: 0) == .hidden, "a lone worker's familiar stands beside its tag")
    }

    private static func theMarkerStandsOverAllOnAllOnly() {
        expect(WorkerLogSpriteMotion.showsAllMarker(selectedID: nil), "the count and portrait stand over All on the All tab")
        expect(!WorkerLogSpriteMotion.showsAllMarker(selectedID: "a"), "and not on a worker's tab")
    }

    private static func staggeredLeaversKeepTheirPlaces() {
        var motion = seeded(["a", "b", "c", "d"])
        motion.observe(master: "m", live: ["a", "b", "d"], entranceSeconds: [:], at: 10, animated: true)
        motion.observe(master: "m", live: ["a", "d"], entranceSeconds: [:], at: 10.05, animated: true)
        expect(motion.row(at: 10.06) == ["a", "b", "c", "d"], "c, then b, leaving apart each fade where they stood, got \(motion.row(at: 10.06))")
        var reversed = seeded(["a", "b", "c", "d"])
        reversed.observe(master: "m", live: ["a", "c", "d"], entranceSeconds: [:], at: 10, animated: true)
        reversed.observe(master: "m", live: ["a", "d"], entranceSeconds: [:], at: 10.05, animated: true)
        expect(reversed.row(at: 10.06) == ["a", "b", "c", "d"], "b, then c, leaving apart keep their places, got \(reversed.row(at: 10.06))")
        var first = seeded(["a", "b", "c"])
        first.observe(master: "m", live: ["b", "c"], entranceSeconds: [:], at: 10, animated: true)
        first.observe(master: "m", live: ["c"], entranceSeconds: [:], at: 10.05, animated: true)
        expect(first.row(at: 10.06) == ["a", "b", "c"], "the first worker, then the next, leaving apart keep their places, got \(first.row(at: 10.06))")
        expect(motion.row(at: 10 + step + 0.01) == ["a", "b", "d"] && motion.row(at: 10.05 + step + 0.01) == ["a", "d"],
               "each is gone from the row when its own fade ends")
    }

    private static let step = WorkerLogTabsMotion.step.seconds

    private static func seeded(_ live: [String] = ["a", "b"], master: String? = "m") -> WorkerLogTabsMotion {
        var motion = WorkerLogTabsMotion()
        motion.observe(master: master, live: live, entranceSeconds: [:], at: 0, animated: true)
        return motion
    }

    private static func theFirstRowAndAMasterSwitchAreTheBaseline() {
        var motion = WorkerLogTabsMotion()
        motion.observe(master: "m", live: ["a", "b"], entranceSeconds: ["a": 1, "b": 1], at: 5, animated: true)
        expect(motion.presence(of: "a", at: 5) == 1 && motion.phase(of: "b", at: 5) == nil && !motion.isActive(at: 5),
               "the row as first seen plays nothing")
        motion.observe(master: "other", live: ["x", "y", "z"], entranceSeconds: ["x": 1, "y": 1, "z": 1], at: 6, animated: true)
        expect(motion.phase(of: "z", at: 6) == nil && motion.departures(at: 6).isEmpty && !motion.isActive(at: 6),
               "a master whose workers already exist plays no entrance, and the old master's workers do not fade out")
        expect(motion.row(at: 6) == ["x", "y", "z"], "the row is the new master's workers")
    }

    private static func aJoinFadesInItsPillThenPlaysItsEntrance() {
        var motion = seeded()
        motion.observe(master: "m", live: ["a", "b", "c"], entranceSeconds: ["c": 0.6], at: 10, animated: true)
        expect(motion.presence(of: "c", at: 10) == 0, "the new pill starts with no room")
        let half = motion.presence(of: "c", at: 10 + step / 2)
        expect(half > 0 && half < 1, "the pill opens its room over the step, got \(half)")
        expect(abs(motion.presence(of: "c", at: 10 + step) - 1) < 1e-6, "the pill has all its room by the end of the step")
        expect(motion.presence(of: "a", at: 10 + step / 2) == 1, "a worker already in the row does not fade")
        expect(motion.phase(of: "c", at: 10 + step / 2) == .waiting, "the familiar waits while its pill opens")
        expect(motion.phase(of: "c", at: 10 + step - 1e-6) == .waiting, "the familiar waits until its pill has landed")
        if case .entering(let elapsed)? = motion.phase(of: "c", at: 10 + step + 0.25) {
            expect(abs(elapsed - 0.25) < 1e-9, "the entrance plays from the landing, got \(elapsed) in")
        } else {
            fail("the entrance should be playing a quarter second after the pill landed")
        }
        expect(motion.phase(of: "c", at: 10 + step + 0.6) == nil, "the entrance is over after its seconds, and the familiar stands on its pose")
        expect(motion.phase(of: "a", at: 10 + step + 0.25) == nil && motion.phase(of: "b", at: 10 + step + 0.25) == nil, "the others play no entrance")
        expect(motion.isActive(at: 10 + step + 0.5) && !motion.isActive(at: 10 + step + 0.6), "the row is moving until the entrance ends")
        expect(motion.endTime == 10 + step + 0.6, "the motion ends with the entrance")
    }

    private static func aJoinedFamiliarWithoutEntranceArtPopsInOnceItsPillLands() {
        var motion = seeded()
        motion.observe(master: "m", live: ["a", "b", "c"], entranceSeconds: [:], at: 10, animated: true)
        expect(motion.phase(of: "c", at: 10 + step / 2) == .waiting, "even a familiar with no entrance waits for its pill")
        expect(motion.phase(of: "c", at: 10 + step) == nil, "and then stands on its pose")
        expect(!motion.isActive(at: 10 + step), "the row is still once the pill has landed")
    }

    private static func aLeaverFadesOutWhereItStood() {
        var motion = seeded(["a", "b", "c"])
        motion.observe(master: "m", live: ["a", "c"], entranceSeconds: [:], at: 10, animated: true)
        expect(motion.presence(of: "b", at: 10) == 1, "the leaving pill starts with all its room")
        expect(motion.row(at: 10 + step / 2) == ["a", "b", "c"], "it stands where it stood while it fades")
        let half = motion.presence(of: "b", at: 10 + step / 2)
        expect(half > 0 && half < 1, "it closes its room over the step, got \(half)")
        expect(abs(motion.presence(of: "b", at: 10 + step)) < 1e-6, "and has none by the end")
        expect(motion.row(at: 10 + step) == ["a", "c"] && motion.departures(at: 10 + step).isEmpty, "then it is gone from the row")
        expect(motion.departures(at: 10 + step / 2) == [WorkerLogTabsMotion.Departure(id: "b", after: "a")], "it names the worker it stood after")
        motion.observe(master: "m", live: ["c"], entranceSeconds: [:], at: 20, animated: true)
        expect(motion.row(at: 20) == ["a", "c"], "the first worker leaving stands first again")
        expect(motion.departures(at: 20) == [WorkerLogTabsMotion.Departure(id: "a", after: nil)], "and names no predecessor")
        motion.observe(master: "m", live: [], entranceSeconds: [:], at: 30, animated: true)
        expect(motion.row(at: 30) == ["c"], "the last worker leaving stands where it stood")
        var several = seeded(["a", "b", "c", "d"])
        several.observe(master: "m", live: ["a"], entranceSeconds: [:], at: 10, animated: true)
        expect(several.row(at: 10 + step / 2) == ["a", "b", "c", "d"], "workers leaving together keep their order")
    }

    private static func aLeaverThatWasStillFadingInLeavesFromWhereItGot() {
        var motion = seeded()
        motion.observe(master: "m", live: ["a", "b", "c"], entranceSeconds: [:], at: 10, animated: true)
        let got = motion.presence(of: "c", at: 10 + step / 2)
        motion.observe(master: "m", live: ["a", "b"], entranceSeconds: [:], at: 10 + step / 2, animated: true)
        expect(abs(motion.presence(of: "c", at: 10 + step / 2) - got) < 1e-9, "a pill that leaves mid-join fades from where it had got to")
        expect(motion.phase(of: "c", at: 10 + step) == nil, "and plays no entrance")
    }

    private static func reduceMotionAndAnEmptyRowPlayNothing() {
        var motion = seeded()
        motion.observe(master: "m", live: ["a", "b", "c"], entranceSeconds: ["c": 1], at: 10, animated: false)
        expect(motion.presence(of: "c", at: 10) == 1 && motion.phase(of: "c", at: 10) == nil && !motion.isActive(at: 10), "Reduce Motion keeps no join")
        motion.observe(master: "m", live: ["a"], entranceSeconds: [:], at: 11, animated: false)
        expect(motion.departures(at: 11).isEmpty && motion.row(at: 11) == ["a"], "Reduce Motion keeps no leaver")
        var empty = seeded([])
        empty.observe(master: "m", live: ["a", "b"], entranceSeconds: ["a": 1], at: 10, animated: true)
        expect(empty.phase(of: "a", at: 10) == nil && !empty.isActive(at: 10), "a row that had no worker first shows its tabs without motion")
    }

    private static func observingAgainChangesNothing() {
        var motion = seeded()
        let before = motion
        motion.observe(master: "m", live: ["a", "b"], entranceSeconds: [:], at: 10, animated: true)
        expect(motion == before, "the same row observed again changes nothing")
    }

    private static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            fputs("WorkerLogSpritesTests failed: \(message)\n", stderr)
            exit(1)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("WorkerLogSpritesTests failed: \(message)\n", stderr)
        exit(1)
    }
}
