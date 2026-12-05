import CoreGraphics
import Foundation
import QuestmasterCore

/// The Worker Log's familiars: which art size each place draws, the pills' widths, the dim, the band's height, and the selected familiar's slide.
struct WorkerLogSpritesTests {
    static func run() {
        theTabDrawsTheSmallestSizeAndTheFocusTheLargest()
        everyClassHasThreeSizesAtTheirScales()
        aPillHoldsItsLabelAndNeverIsNarrowerThanItsFamiliar()
        headroomIsWhatTheArtDrawsAboveTheBand()
        aFamiliarSelectsOnlyFromItsRestingBoxOnItsPill()
        theBandIsAsTallAsTheHighestThingInIt()
        theFocusedWorkerIsTheSelectedOneOrTheOnlyOne()
        familiarsStandOnTheirPillsOnAllAndTheSelectedOneBesideTheTag()
        selectingATabSlidesTheFamiliarToTheTag()
        returningToAllSlidesNothing()
        onAllEveryFamiliarIsOnItsPillAtEveryTime()
        movingBetweenWorkersSlidesNothing()
        nothingSlidesAtStartupOrUnderReduceMotion()
        aMasterSwitchSlidesNothing()
        aSlideNeedsADifferentFocusedWorker()
        aSlideStepsThroughTheDesignedSizes()
        pillsShowFamiliarsOnAllOnly()
        theMarkerStandsOverAllOnAllOnly()
        aSlideEasesOutAndSnapsToTheDeviceGrid()
        theBandGrowsWithTheSlide()
        theFirstRowAndAMasterSwitchAreTheBaseline()
        staggeredLeaversKeepTheirPlaces()
        aJoinFadesInItsPillThenPlaysItsEntrance()
        aJoinedFamiliarWithoutEntranceArtPopsInOnceItsPillLands()
        aLeaverFadesOutWhereItStood()
        aLeaverThatWasStillFadingInLeavesFromWhereItGot()
        reduceMotionAndAnEmptyRowPlayNothing()
        observingAgainChangesNothing()
        aFirstWorkerSlidesNothing()
        aLoneJoinPlaysItsEntranceBesideItsPlateAtOnce()
        aLoneWorkerAlreadyThereOnFirstSightPlaysNothing()
        aSecondWorkerMidEntranceTakesTheRestOfItToThePill()
        theRestOfAnEntranceIsPlayedWhereTheFamiliarStands()
        aWorkerLeavingNeverReplaysTheSurvivorsEntrance()
        aReplacedLoneWorkerPlaysItsEntrance()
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

    private static func headroomIsWhatTheArtDrawsAboveTheBand() {
        expect(WorkerLogSprite.headroom(reach: 120, band: 70) == 50, "the art that reaches 120 over a 70-high band needs 50 above it")
        expect(WorkerLogSprite.headroom(reach: 60, band: 70) == 0, "art inside the band needs no headroom")
        // Every bundled familiar's animation names its highest row, at least as high as its canvas, and higher with an effect canvas or an entrance above it.
        for classID in classes {
            for size in ["1.5x", "1.25x", "1x"] {
                let name = "\(classID) \(size)"
                guard let fixture = try? AvatarAnimationFixture.decodeFamiliar(AvatarAnimationFixture.companySizeJSON(classID, size)) else {
                    fail("the \(name) size should read")
                }
                let highest = fixture.highestDrawnRow(bubbleHeight: 10)
                expect(highest <= 0, "\(name): no frame draws below the canvas's top row, got \(highest)")
                if let anchor = fixture.animation(for: .callingOut)?.bubble {
                    expect(highest <= anchor.y - 10, "\(name): the bubble's top (\(anchor.y - 10)) is within the reach, got \(highest)")
                }
                if let entrance = fixture.entrance {
                    expect(highest <= entrance.origin.y, "\(name): the entrance's effects are within the reach")
                }
                if let idle = fixture.idle {
                    expect(highest <= -idle.characterAt.y, "\(name): the idle's effect canvas is within the reach")
                }
            }
        }
        // The sorcerer's entrance starts 18 rows above her canvas: the reach includes them.
        if let sorcerer = try? AvatarAnimationFixture.decodeFamiliar(AvatarAnimationFixture.companySizeJSON("sorcerer", "1x")) {
            expect(sorcerer.highestDrawnRow(bubbleHeight: nil) == -18, "the sorcerer's entrance reaches 18 rows over her canvas, got \(sorcerer.highestDrawnRow(bubbleHeight: nil))")
        }
    }

    private static func aFamiliarSelectsOnlyFromItsRestingBoxOnItsPill() {
        expect(WorkerLogSprite.takesClick(place: .tab, isLeaving: false), "a familiar on its pill takes a click")
        for place in [WorkerLogSpritePlace.focus, .moving, .hidden] {
            expect(!WorkerLogSprite.takesClick(place: place, isLeaving: false), "\(place) is no click target")
        }
        expect(!WorkerLogSprite.takesClick(place: .tab, isLeaving: true), "a familiar on a fading pill is no click target")
    }

    private static func theBandIsAsTallAsTheHighestThingInIt() {
        // A worker's tab: the plate's disc or the familiar beside it, whichever is higher; the All tab's figures and marker do not count.
        func tab(figure: Double?, tag: Double = 40) -> Double {
            WorkerLogSprite.bandHeight(showsTag: true, tagHeight: tag, focusFigureHeight: figure, tabFigureHeight: 44, markerHeight: 40)
        }
        expect(tab(figure: 74) == 74, "a 74-high familiar stands above a 40-high plate, and the band is exactly 74 (no rounding up)")
        expect(tab(figure: 33) == 40, "a short familiar leaves the plate's disc the highest")
        expect(tab(figure: nil) == 40, "with no art the band is the plate's")
        // The All tab: the highest resting familiar at the tab size, or the marker.
        func all(figure: Double?, marker: Double = 40) -> Double {
            WorkerLogSprite.bandHeight(showsTag: false, tagHeight: 40, focusFigureHeight: 74, tabFigureHeight: figure, markerHeight: marker)
        }
        expect(all(figure: 44) == 44, "on All the band is the tab-size figures' height, not the focus size's or the plate's")
        expect(all(figure: 37) == 40, "a marker taller than the figures is the highest thing")
        expect(all(figure: nil) == 0, "with no art the All tab has no band, whatever the marker")
        expect(WorkerLogSprite.bandHeight(showsTag: false, tagHeight: 40, focusFigureHeight: nil, tabFigureHeight: 44.5, markerHeight: 40) == 44.5,
               "a half-point figure keeps its half point: the gap is exact")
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
        expect(slide.workerID == "b", "the selected worker's familiar slides to the tag")
        expect(motion.place(of: "b", workerIDs: ids, at: 10.05) == .moving, "it is moving while the slide runs")
        expect(motion.place(of: "a", workerIDs: ids, at: 10.05) == .hidden, "the others are gone from their pills")
        let end = 10 + WorkerLogSpriteMotion.Slide.step.seconds
        expect(motion.activeSlide(at: end) == nil && motion.place(of: "b", workerIDs: ids, at: end) == .focus, "it rests beside the tag when the slide ends")
    }

    private static func returningToAllSlidesNothing() {
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        motion.observe(master: "m", selectedID: "b", workerIDs: ids, animated: true, at: 10)
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 20)
        expect(motion.activeSlide(at: 20) == nil, "returning to All plays no slide")
        expect(ids.allSatisfy { motion.place(of: $0, workerIDs: ids, at: 20) == .tab }, "every familiar, the one that stood beside the tag included, is on its pill at once")
        expect(motion.pillFamiliar(of: "b", isLeaving: false, phase: nil, workerIDs: ids, at: 20) == .standing, "and its pill draws it the same instant")
        // Back before the slide to the worker is over: the slide is gone, and so is its familiar's place in motion.
        var quick = WorkerLogSpriteMotion()
        quick.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        quick.observe(master: "m", selectedID: "b", workerIDs: ids, animated: true, at: 10)
        quick.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 10.05)
        expect(quick.activeSlide(at: 10.05) == nil && quick.place(of: "b", workerIDs: ids, at: 10.05) == .tab,
               "a return to All ends a slide to the worker that is still under way, and the familiar is on its pill")
    }

    /// The vanishing familiar: after a worker's tab, back on All, its familiar was drawn nowhere, because the pill's decision read a clock
    /// taken when the row last drew, still inside the slide back, and the moving familiar had gone with the slide. Now the decision on All
    /// is the same at every time, so a stale or late clock cannot hide it.
    private static func onAllEveryFamiliarIsOnItsPillAtEveryTime() {
        let times = [0.0, 9.99, 10, 10.05, 10.12, 10.3, 11, 20, 1000]
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        motion.observe(master: "m", selectedID: "b", workerIDs: ids, animated: true, at: 10)
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 10.1)
        for time in times {
            for id in ids {
                expect(motion.place(of: id, workerIDs: ids, at: time) == .tab, "\(id) is on its pill at \(time) after the return to All")
                expect(motion.pillFamiliar(of: id, isLeaving: false, phase: nil, workerIDs: ids, at: time) == .standing, "and its pill draws it at \(time)")
            }
        }
        // Whatever the history, a worker's tab leaves exactly one place per worker: beside the tag for the focused one, gone for the rest,
        // and only while its slide is under way is the focused one moving.
        var selected = WorkerLogSpriteMotion()
        selected.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        selected.observe(master: "m", selectedID: "b", workerIDs: ids, animated: true, at: 10)
        let end = 10 + WorkerLogSpriteMotion.Slide.step.seconds
        for time in [10.0, 10.1, end - 0.001] {
            expect(selected.place(of: "b", workerIDs: ids, at: time) == .moving, "the focused familiar is moving at \(time)")
        }
        for time in [end, end + 0.001, 500] {
            expect(selected.place(of: "b", workerIDs: ids, at: time) == .focus, "and beside the tag at \(time), however late a view asks")
        }
        expect(["a", "c"].allSatisfy { selected.place(of: $0, workerIDs: ids, at: 10.1) == .hidden && selected.place(of: $0, workerIDs: ids, at: end) == .hidden },
               "the others are gone from their pills on the worker's tab")
        // A slide is never a place on its own: one that outlives a change of focus (a view holding it) decides nothing for another worker.
        var other = selected
        other.observe(master: "m", selectedID: "c", workerIDs: ids, animated: true, at: 10.05)
        expect(other.place(of: "b", workerIDs: ids, at: 10.06) == .hidden && other.place(of: "c", workerIDs: ids, at: 10.06) == .focus,
               "a move from one worker to another is no slide: the new one stands beside the tag at once")
    }

    private static func movingBetweenWorkersSlidesNothing() {
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        motion.observe(master: "m", selectedID: "a", workerIDs: ids, animated: true, at: 10)
        motion.observe(master: "m", selectedID: "c", workerIDs: ids, animated: true, at: 20)
        expect(motion.activeSlide(at: 20) == nil, "a worker to worker change plays no slide")
        expect(motion.place(of: "c", workerIDs: ids, at: 20) == .focus && motion.place(of: "a", workerIDs: ids, at: 20) == .hidden,
               "the new worker's familiar stands beside the tag, and the old one is gone")
        motion.observe(master: "m", selectedID: "b", workerIDs: ids, animated: true, at: 20.05)
        expect(motion.activeSlide(at: 20.05) == nil, "so does the next one")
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
        expect(reduced.place(of: "b", workerIDs: ids, at: 1) == .focus, "and the familiar is beside the tag at once")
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
    }

    private static func theBandGrowsWithTheSlide() {
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        motion.observe(master: "m", selectedID: "b", workerIDs: ids, animated: true, at: 10)
        guard let slide = motion.activeSlide(at: 10) else {
            fail("a slide should start")
        }
        let step = WorkerLogSpriteMotion.Slide.step.seconds
        expect(slide.bandHeight(allTab: 44, focused: 74, at: 10, displayScale: 2) == 44, "the band starts at the All tab's height")
        expect(slide.bandHeight(allTab: 44, focused: 74, at: 10 + step, displayScale: 2) == 74, "and lands on the worker tab's height with the slide")
        expect(slide.bandHeight(allTab: 44, focused: 74, at: 10 + step * 5, displayScale: 2) == 74, "and stays there after it")
        let samples = stride(from: 0.0, through: 1.0, by: 0.1).map { slide.bandHeight(allTab: 44, focused: 74, at: 10 + step * $0, displayScale: 2) }
        expect(samples == samples.sorted() && samples.allSatisfy { $0 * 2 == ($0 * 2).rounded() }, "it only grows, on device pixels, got \(samples)")
        expect(slide.bandHeight(allTab: 44, focused: 40, at: 10 + step / 2, displayScale: 2) < 44, "a worker band lower than the All band shrinks with the slide")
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
        expect(shrink.activeSlide(at: 10)?.workerID == "a", "the remaining worker slides from its pill to the tag when the row goes")
        shrink.observe(master: "m", selectedID: nil, workerIDs: ["a", "c"], animated: true, at: 20)
        expect(shrink.activeSlide(at: 20) == nil && shrink.place(of: "a", workerIDs: ["a", "c"], at: 20) == .tab,
               "and is back on its pill, with no slide, when a second worker arrives")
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
        expect(toFocus.artIndex(sizeCount: 1, at: 10.1) == 0 && toFocus.artIndex(sizeCount: 0, at: 10.1) == 0, "a class with one size, or none, keeps it")
        expect(toFocus.artIndex(sizeCount: 3, at: 10 + length * 5) == 0, "a slide long over rests at the tag's size")
        expect(WorkerLogSpriteSize.step(1).artIndex(sizeCount: 3) == 1 && WorkerLogSpriteSize.step(9).artIndex(sizeCount: 3) == 2
               && WorkerLogSpriteSize.step(-1).artIndex(sizeCount: 3) == 0 && WorkerLogSpriteSize.step(1).artIndex(sizeCount: 0) == nil,
               "a stepped size names a designed one, kept inside the sizes")
    }

    private static func pillsShowFamiliarsOnAllOnly() {
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ids, animated: true, at: 0)
        func shown(_ id: String, leaving: Bool = false, phase: WorkerLogTabsMotion.Phase? = nil, at now: TimeInterval = 0) -> WorkerLogFamiliarDraw {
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
        expect(ids.allSatisfy { shown($0, at: 20.05) == .standing }, "back on All every familiar, the one that was selected included, stands on its pill")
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
        expect(empty.phase(of: "a", at: 10) == nil && !empty.isActive(at: 10), "several workers appearing at once in a row that had none show without motion")
    }

    /// A master's first worker has no pill to slide from: its familiar stands beside the plate at once, for its entrance to play there.
    private static func aFirstWorkerSlidesNothing() {
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: [], animated: true, at: 0)
        motion.observe(master: "m", selectedID: nil, workerIDs: ["a"], animated: true, at: 10)
        expect(motion.activeSlide(at: 10) == nil && motion.place(of: "a", workerIDs: ["a"], at: 10) == .focus, "the first worker's familiar stands beside the plate with no slide")
        var replaced = WorkerLogSpriteMotion()
        replaced.observe(master: "m", selectedID: nil, workerIDs: ["a"], animated: true, at: 0)
        replaced.observe(master: "m", selectedID: nil, workerIDs: [], animated: true, at: 10)
        replaced.observe(master: "m", selectedID: nil, workerIDs: ["b"], animated: true, at: 20)
        expect(replaced.activeSlide(at: 20) == nil, "nor does one that arrives after the last one left")
    }

    private static func aLoneJoinPlaysItsEntranceBesideItsPlateAtOnce() {
        var tabs = seeded([])
        tabs.observe(master: "m", live: ["a"], entranceSeconds: ["a": 0.6], at: 10, animated: true)
        expect(tabs.presence(of: "a", at: 10) == 1, "a lone worker has no pill to fade in")
        expect(tabs.phase(of: "a", at: 10) == .entering(elapsed: 0), "its entrance starts with its plate, with no wait for a pill")
        if case .entering(let elapsed)? = tabs.phase(of: "a", at: 10.25) {
            expect(abs(elapsed - 0.25) < 1e-9, "it plays from the join, got \(elapsed) in")
        } else {
            fail("the entrance should be playing a quarter second in")
        }
        expect(tabs.phase(of: "a", at: 10.6) == nil, "it is over after its seconds")
        expect(tabs.isActive(at: 10.5) && !tabs.isActive(at: 10.6) && tabs.endTime == 10.6, "the block is in motion until it ends")
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ["a"], animated: true, at: 10)
        func beside(_ now: TimeInterval) -> WorkerLogFamiliarDraw {
            motion.focusFamiliar(of: "a", phase: tabs.phase(of: "a", at: now), workerIDs: ["a"], at: now)
        }
        expect(beside(10) == .entering(elapsed: 0), "beside the plate it plays its entrance from the join")
        expect(beside(10.6) == .standing, "and stands on its pose where it ends")
        expect(motion.focusFamiliar(of: "a", phase: .waiting, workerIDs: ["a"], at: 10) == .hidden, "a familiar still waiting for a pill is not drawn beside the plate")
        var bare = seeded([])
        bare.observe(master: "m", live: ["a"], entranceSeconds: [:], at: 10, animated: true)
        expect(bare.phase(of: "a", at: 10) == nil && !bare.isActive(at: 10), "a familiar with no entrance art just stands beside the plate")
        var reduced = seeded([])
        reduced.observe(master: "m", live: ["a"], entranceSeconds: ["a": 0.6], at: 10, animated: false)
        expect(reduced.phase(of: "a", at: 10) == nil && !reduced.isActive(at: 10), "Reduce Motion skips it")
    }

    private static func aLoneWorkerAlreadyThereOnFirstSightPlaysNothing() {
        var tabs = WorkerLogTabsMotion()
        tabs.observe(master: "m", live: ["a"], entranceSeconds: ["a": 0.6], at: 5, animated: true)
        expect(tabs.phase(of: "a", at: 5) == nil && !tabs.isActive(at: 5), "a lone worker present when the log is first seen (or shown again) plays nothing")
        tabs.observe(master: "other", live: ["x"], entranceSeconds: ["x": 0.6], at: 6, animated: true)
        expect(tabs.phase(of: "x", at: 6) == nil && !tabs.isActive(at: 6), "nor does a master switched to with its lone worker there")
        tabs.observe(master: "other", live: ["x"], entranceSeconds: ["x": 0.6], at: 7, animated: true)
        expect(tabs.phase(of: "x", at: 7) == nil, "and observing it again changes nothing")
    }

    /// The first worker's entrance is the join's, not a place's: a second worker arriving mid-entrance moves the familiar to its pill, where the
    /// rest plays out (the same seconds, the same clock), instead of cutting it. The pill itself does not fade: the worker was already there.
    private static func aSecondWorkerMidEntranceTakesTheRestOfItToThePill() {
        var tabs = seeded([])
        tabs.observe(master: "m", live: ["a"], entranceSeconds: ["a": 0.6], at: 10, animated: true)
        tabs.observe(master: "m", live: ["a", "b"], entranceSeconds: ["b": 0.6], at: 10.2, animated: true)
        expect(tabs.presence(of: "a", at: 10.2) == 1, "the first worker's pill does not fade in")
        expect(tabs.presence(of: "b", at: 10.2) == 0 && tabs.phase(of: "b", at: 10.2) == .waiting, "the second worker's pill fades in, its familiar waiting")
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ["a"], animated: true, at: 10)
        motion.observe(master: "m", selectedID: nil, workerIDs: ["a", "b"], animated: true, at: 10.2)
        expect(motion.activeSlide(at: 10.2) == nil && motion.place(of: "a", workerIDs: ["a", "b"], at: 10.2) == .tab, "the first familiar is on its pill, with no slide")
        if case .entering(let elapsed) = motion.pillFamiliar(of: "a", isLeaving: false, phase: tabs.phase(of: "a", at: 10.3), workerIDs: ["a", "b"], at: 10.3) {
            expect(abs(elapsed - 0.3) < 1e-9, "its entrance carries on from where it was, got \(elapsed) in")
        } else {
            fail("the first familiar should still be playing its entrance on its pill")
        }
        expect(motion.focusFamiliar(of: "a", phase: tabs.phase(of: "a", at: 10.3), workerIDs: ["a", "b"], at: 10.3) == .hidden, "and none stands beside the tag")
        expect(tabs.phase(of: "a", at: 10.6) == nil, "it ends where it would have")
        expect(tabs.endTime == 10.2 + step + 0.6, "the row stays in motion until the second worker's entrance ends")
    }

    /// An entrance plays wherever the familiar stands: with the first worker's tab selected, a second worker's arrival leaves its familiar beside
    /// the plate, and it plays the rest there; and a survivor that was still entering on its pill plays the rest beside the plate.
    private static func theRestOfAnEntranceIsPlayedWhereTheFamiliarStands() {
        var tabs = seeded([])
        tabs.observe(master: "m", live: ["a"], entranceSeconds: ["a": 0.6], at: 10, animated: true)
        tabs.observe(master: "m", live: ["a", "b"], entranceSeconds: ["b": 0.6], at: 10.2, animated: true)
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: "a", workerIDs: ["a"], animated: true, at: 10)
        motion.observe(master: "m", selectedID: "a", workerIDs: ["a", "b"], animated: true, at: 10.2)
        if case .entering(let elapsed) = motion.focusFamiliar(of: "a", phase: tabs.phase(of: "a", at: 10.3), workerIDs: ["a", "b"], at: 10.3) {
            expect(abs(elapsed - 0.3) < 1e-9, "a familiar that stays beside the tag plays the rest there, got \(elapsed) in")
        } else {
            fail("the familiar beside the tag should still be playing its entrance")
        }
        expect(motion.pillFamiliar(of: "a", isLeaving: false, phase: tabs.phase(of: "a", at: 10.3), workerIDs: ["a", "b"], at: 10.3) == .hidden,
               "and not on its pill")
        var shrink = seeded(["a"])
        shrink.observe(master: "m", live: ["a", "b"], entranceSeconds: ["b": 0.6], at: 10, animated: true)
        shrink.observe(master: "m", live: ["b"], entranceSeconds: [:], at: 10.3, animated: true)
        if case .entering(let elapsed)? = shrink.phase(of: "b", at: 10.3) {
            expect(abs(elapsed - (0.3 - step)) < 1e-9, "the survivor carries on with its entrance, got \(elapsed) in")
        } else {
            fail("the survivor should still be playing its entrance")
        }
    }

    private static func aWorkerLeavingNeverReplaysTheSurvivorsEntrance() {
        var tabs = seeded(["a", "b"])
        tabs.observe(master: "m", live: ["a"], entranceSeconds: ["a": 0.6], at: 10, animated: true)
        expect(tabs.phase(of: "a", at: 10) == nil && !tabs.isActive(at: 10.3), "the survivor plays no entrance")
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ["a", "b"], animated: true, at: 0)
        motion.observe(master: "m", selectedID: nil, workerIDs: ["a"], animated: true, at: 10)
        expect(motion.focusFamiliar(of: "a", phase: nil, workerIDs: ["a"], at: 10.3) == .standing, "it stands beside the plate once its slide is over")
        // A settled entrance stays settled when the row grows and shrinks again.
        var again = seeded([])
        again.observe(master: "m", live: ["a"], entranceSeconds: ["a": 0.6], at: 10, animated: true)
        again.observe(master: "m", live: ["a", "b"], entranceSeconds: ["b": 0.6], at: 20, animated: true)
        again.observe(master: "m", live: ["a"], entranceSeconds: ["a": 0.6], at: 30, animated: true)
        expect(again.phase(of: "a", at: 30) == nil, "a settled entrance is not replayed when a worker joins and leaves")
    }

    private static func aReplacedLoneWorkerPlaysItsEntrance() {
        var swapped = seeded(["a"])
        swapped.observe(master: "m", live: ["b"], entranceSeconds: ["b": 0.6], at: 10, animated: true)
        expect(swapped.phase(of: "b", at: 10) == .entering(elapsed: 0) && swapped.presence(of: "b", at: 10) == 1, "a lone worker replaced by a new id plays at once")
        var gone = seeded(["a"])
        gone.observe(master: "m", live: [], entranceSeconds: [:], at: 10, animated: true)
        gone.observe(master: "m", live: ["b"], entranceSeconds: ["b": 0.6], at: 20, animated: true)
        expect(gone.phase(of: "b", at: 20) == .entering(elapsed: 0), "one worker gone, then another joining, plays too")
        expect(gone.phase(of: "a", at: 20) == nil, "and the one that left plays nothing")
        var motion = WorkerLogSpriteMotion()
        motion.observe(master: "m", selectedID: nil, workerIDs: ["a"], animated: true, at: 0)
        motion.observe(master: "m", selectedID: nil, workerIDs: ["b"], animated: true, at: 10)
        expect(motion.activeSlide(at: 10) == nil && motion.place(of: "b", workerIDs: ["b"], at: 10) == .focus, "it stands beside the plate with no slide")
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
