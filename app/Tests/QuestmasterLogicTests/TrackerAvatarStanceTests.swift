import Foundation
import QuestmasterCore
import Testing

/// Poses that share a stance, played here without the weapon: the figure doesn't take it out between two of them only to put it
/// away again. No bundled class has a stance, so the director's fixture is given one.
struct TrackerAvatarStanceTests {
    private static let stance = "empty-handed"
    /// Pondering's and studying's blocks here: an enter of 1 s whose first 0.5 s sheathe, and a finish of 0.75 s whose last 0.5 s draw.
    private static let enterCut: TimeInterval = 0.5
    private static let finishCut: TimeInterval = 0.25
    private static let finishSeconds: TimeInterval = 0.75
    /// The summoning's, from the fixture: an enter of 0.54 s (0.18 s of sheathe), a loop of 0.46 s and a finish of 0.54 s (drawing
    /// from 0.18 s).
    private static let summonCut: TimeInterval = 0.18
    private static let summonEnter: TimeInterval = 0.54
    private static let summonLoop: TimeInterval = 0.46
    private static let summonSeconds: TimeInterval = 1.54

    private static let stancePoses = ["02-pondering", "03-studying"]

    /// Loose enough for the margin the director reads inside a cut.
    private static func near(_ value: TimeInterval?, _ expected: TimeInterval) -> Bool {
        value.map { abs($0 - expected) < 1e-5 } ?? false
    }

    private static func addBlocks(_ pose: inout [String: Any]) {
        pose["enter"] = ["character": [[1, 0.25], [2, 0.25], [3, 0.5]]]
        pose["finish"] = ["character": [[4, 0.25], [5, 0.25], [6, 0.25]]]
    }

    private static func addStance(_ pose: inout [String: Any], enterSteps: Int, finishSteps: Int) {
        pose["stance"] = stance
        pose["stance_enter_steps"] = enterSteps
        pose["stance_finish_steps"] = finishSteps
    }

    /// The fixture's file, or its small set (which talks, and has no release), with a stance on pondering, studying and `others`.
    private static func catalog(smallSet: Bool = false, _ others: [String] = []) throws -> TrackerAvatarCatalog {
        var json = try smallSet ? AvatarAnimationFixture.smallSetJSON() : AvatarAnimationFixture.bardJSON()
        var poses = json["poses"] as? [String: Any] ?? [:]
        for name in stancePoses + others {
            var pose = poses[name] as? [String: Any] ?? [:]
            if name == "09-summoning" {
                addStance(&pose, enterSteps: 1, finishSteps: 1)
            } else {
                addBlocks(&pose)
                addStance(&pose, enterSteps: 2, finishSteps: 2)
            }
            poses[name] = pose
        }
        json["poses"] = poses
        return try AvatarAnimationFixture.catalog(AvatarAnimationFixture.decode(json))
    }

    private static func session(state: String = "working", tool: String? = nil, id: String = "qm-1") throws -> TrackerSession {
        try AvatarSessionFixture.session(id: id, state: state, tool: tool)
    }

    /// A director attached at 0 to a session with `tool` in flight, and its enter played.
    private static func director(tool: String? = nil, catalog: TrackerAvatarCatalog) throws -> TrackerAvatarDirector {
        var director = TrackerAvatarDirector(reducesMotion: false, catalog: catalog)
        try director.observe(session(tool: tool), at: 0)
        _ = director.frame(at: 1.5)
        return director
    }

    private static func expectFrame(
        _ director: inout TrackerAvatarDirector, at now: TimeInterval, _ pose: TrackerAvatarPose,
        enter: TimeInterval? = nil, finish: TimeInterval? = nil, _ message: String, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let frame = director.frame(at: now)
        let matches = { (got: TimeInterval?, wanted: TimeInterval?) in wanted.map { Self.near(got, $0) } ?? (got == nil) }
        expect(
            frame.pose == pose && matches(frame.enterElapsed, enter) && matches(frame.finishElapsed, finish),
            "\(message), got \(frame) at \(now)", sourceLocation: sourceLocation
        )
    }

    // MARK: A steady change

    @Test static func theSameStanceSkipsTheDrawAndTheSheathe() throws {
        var director = try director(catalog: catalog())
        try director.observe(session(tool: "Read"), at: 2)
        expectFrame(&director, at: 2, .pondering, finish: 0, "the finish opens as it did")
        expect(near(director.frame(at: 2).nextChange, 2 + finishCut), "the view should be asked again at the draw")
        expectFrame(&director, at: 2 + finishCut, .studying, enter: enterCut, "the next pose opens after its sheathe")
        let end = 2 + finishCut + 1 - enterCut
        expect(near(director.frame(at: 2 + finishCut).nextChange, end), "the next change should be the shortened enter's end")
        expectFrame(&director, at: end, .studying, "then it loops")
    }

    @Test static func aPoseWithoutTheStanceGetsTheWholeDraw() throws {
        var director = try director(catalog: catalog())
        try director.observe(session(tool: "Edit"), at: 2)
        expectFrame(&director, at: 2.5, .pondering, finish: 0.5, "the draw plays")
        expectFrame(&director, at: 2 + finishSeconds, .inscribing, "then the pose in the normal stance")
    }

    @Test static func aPoseWithoutTheStanceIsFollowedByTheWholeSheathe() throws {
        var director = try director(tool: "Edit", catalog: catalog())
        try director.observe(session(tool: "Read"), at: 2)
        expectFrame(&director, at: 2.75, .studying, enter: 0, "the enter plays in full")
    }

    @Test static func theWantedPoseIsReadWhenTheFinishReachesTheDraw() throws {
        var toNormal = try director(catalog: catalog())
        try toNormal.observe(session(tool: "Read"), at: 2)
        try toNormal.observe(session(tool: "Edit"), at: 2.1)
        expectFrame(&toNormal, at: 2.5, .pondering, finish: 0.5, "a change before the draw to the normal stance draws")

        var toStance = try director(catalog: catalog())
        try toStance.observe(session(tool: "Edit"), at: 2)
        try toStance.observe(session(tool: "Read"), at: 2.1)
        expectFrame(&toStance, at: 2 + finishCut, .studying, enter: enterCut, "a change before the draw to the stance does not")
    }

    @Test static func aDrawThatHasBegunPlaysOut() throws {
        var director = try director(catalog: catalog())
        try director.observe(session(tool: "Edit"), at: 2)
        expectFrame(&director, at: 2 + finishCut, .pondering, finish: finishCut, "the draw begins")
        try director.observe(session(tool: "Read"), at: 2.5)
        expectFrame(&director, at: 2.5, .pondering, finish: 0.5, "and plays on")
        expectFrame(&director, at: 2 + finishSeconds, .studying, enter: 0, "so the next pose sheathes again")
    }

    @Test static func thePoseWantedBackDuringItsFinishSharesItsStance() throws {
        var early = try director(catalog: catalog())
        try early.observe(session(tool: "Edit"), at: 2)
        try early.observe(session(), at: 2.1)
        expectFrame(&early, at: 2 + finishCut, .pondering, enter: enterCut, "back before the draw, it opens after its sheathe")

        var late = try director(catalog: catalog())
        try late.observe(session(tool: "Edit"), at: 2)
        _ = late.frame(at: 2.5)
        try late.observe(session(), at: 2.5)
        expectFrame(&late, at: 2 + finishSeconds, .pondering, enter: 0, "back after it, it opens on its whole enter")
    }

    /// A payload can arrive after the draw was due and before the view asked for that frame.
    @Test static func aLatePayloadDoesNotDecideAPassedDraw() throws {
        var director = try director(catalog: catalog())
        try director.observe(session(tool: "Read"), at: 2)
        try director.observe(session(tool: "Edit"), at: 2.4)
        expectFrame(
            &director, at: 2.4, .studying, enter: enterCut + 0.15, "studying was wanted when the draw was due, so it is on screen"
        )
    }

    // MARK: Attach and switch

    @Test static func anAttachAndASwitchPlayTheWholeEnter() throws {
        var director = TrackerAvatarDirector(reducesMotion: false, catalog: try catalog())
        try director.observe(session(), at: 0)
        expectFrame(&director, at: 0, .pondering, enter: 0, "an attach sheathes")
        try director.observe(session(tool: "Read", id: "qm-2"), at: 3)
        expectFrame(&director, at: 3, .studying, enter: 0, "so does a switch from a session in the stance")
    }

    // MARK: Cues

    @Test static func aTalkDrawsBeforeItAndSheathesAfterIt() throws {
        var director = try director(catalog: catalog(smallSet: true))
        director.answer(.spoke, at: 2)
        expectFrame(&director, at: 2.5, .pondering, finish: 0.5, "the draw plays before the talk")
        expectFrame(&director, at: 2 + finishSeconds, .talking, "he talks")
        try director.observe(session(tool: "Read"), at: 3)
        expectFrame(&director, at: 2 + finishSeconds + 2, .studying, enter: 0, "and sheathes after it")
    }

    @Test static func aSummoningInTheStanceFollowsItAndDrawsForTheRelease() throws {
        var director = try director(catalog: catalog(["09-summoning"]))
        director.answer(.spawned(worker: "qm-2"), at: 2)
        let cast = 2 + finishCut
        expectFrame(&director, at: cast, .summoning, enter: summonCut, "the cast opens after its sheathe")
        expect(near(director.frame(at: cast).nextChange, cast + summonEnter - summonCut), "its enter is the shorter by that")
        let drawStarts = cast + summonEnter - summonCut + summonLoop
        expectFrame(&director, at: drawStarts + 0.2, .summoning, finish: 0.2, "the release has no stance, so the cast draws")
        let release = cast + summonSeconds - summonCut
        expectFrame(&director, at: release - 0.01, .summoning, finish: 0.53, "to its end")
        expectFrame(&director, at: release + 0.01, .release, "then the release")
        let after = try release + AvatarAnimationFixture.bard().onceSeconds(for: .release)
        expectFrame(&director, at: after, .pondering, enter: 0, "which the steady pose sheathes after")
    }

    @Test static func aSummoningBackToTheStanceStopsBeforeItsDraw() throws {
        var director = try director(catalog: catalog(smallSet: true, ["09-summoning"]))
        director.answer(.spawned(worker: "qm-2"), at: 2)
        _ = director.frame(at: 2 + finishCut)
        let drawStarts = 2 + finishCut + summonEnter - summonCut + summonLoop
        expect(near(director.frame(at: drawStarts).nextChange, drawStarts + summonCut), "the view should be asked again at the draw")
        expectFrame(&director, at: drawStarts + summonCut, .pondering, enter: enterCut, "with no release, the pose follows in the stance")
    }

    @Test static func aSummoningsDrawIsDecidedWhenItIsReached() throws {
        var director = try director(catalog: catalog(smallSet: true, ["09-summoning"]))
        director.answer(.spawned(worker: "qm-2"), at: 2)
        try director.observe(session(tool: "Edit"), at: 3)
        let end = 2 + finishCut + summonSeconds - summonCut
        expectFrame(&director, at: end - 0.01, .summoning, finish: 0.53, "the pose wanted then has no stance, so the cast draws")
        expectFrame(&director, at: end, .inscribing, "then the pose wanted")
    }

    @Test static func aSecondSummoningFollowsTheFirstInTheStance() throws {
        var director = try director(catalog: catalog(smallSet: true, ["09-summoning"]))
        director.answer(.spawned(worker: "qm-2"), at: 2)
        director.answer(.spawned(worker: "qm-3"), at: 2)
        _ = director.frame(at: 2 + finishCut)
        let second = 2 + finishCut + summonEnter - summonCut + summonLoop + summonCut
        let frame = director.frame(at: second)
        expect(frame.pose == .summoning && frame.beat == 2 && near(frame.enterElapsed, summonCut), "the second cast opens after its sheathe, got \(frame)")
    }

    @Test static func aSummoningWithoutTheStanceDrawsFirst() throws {
        var director = try director(catalog: catalog())
        director.answer(.spawned(worker: "qm-2"), at: 2)
        expectFrame(&director, at: 2.5, .pondering, finish: 0.5, "the draw plays")
        expectFrame(&director, at: 2 + finishSeconds, .summoning, enter: 0, "then the whole cast")
    }

    // MARK: A cast's steps

    /// Summoning's enter and finish for the step tests: each layer changes at its own times, every 0.09 s between them.
    private static let castBlock: [String: Any] = [
        "character": [[1, 0.18], [2, 0.18], [3, 0.18]],
        "behind": [[1, 0.09], [2, 0.45]],
        "front": [[1, 0.27], [2, 0.18], [3, 0.09]],
    ]
    private static let castSteps: [TimeInterval] = [0, 0.09, 0.18, 0.27, 0.36, 0.45]

    /// The fixture, or its small set (no release), with `castBlock` as the summoning's enter and finish. With `withStance`,
    /// pondering and summoning share a stance, the summoning's cuts one character step in from each end (0.18 s and 0.36 s).
    private static func castCatalog(smallSet: Bool = false, withStance: Bool) throws -> TrackerAvatarCatalog {
        var json = try smallSet ? AvatarAnimationFixture.smallSetJSON() : AvatarAnimationFixture.bardJSON()
        var poses = json["poses"] as? [String: Any] ?? [:]
        var summoning = poses["09-summoning"] as? [String: Any] ?? [:]
        summoning["enter"] = castBlock
        summoning["finish"] = castBlock
        if withStance {
            var pondering = poses["02-pondering"] as? [String: Any] ?? [:]
            addBlocks(&pondering)
            addStance(&pondering, enterSteps: 2, finishSteps: 2)
            poses["02-pondering"] = pondering
            addStance(&summoning, enterSteps: 1, finishSteps: 1)
        }
        poses["09-summoning"] = summoning
        json["poses"] = poses
        return try AvatarAnimationFixture.catalog(AvatarAnimationFixture.decode(json))
    }

    /// The times into the summoning's enter and into its finish a view draws on the cue starting at `start`, when it asks again only
    /// at each `nextChange`, a moment late as a timer does.
    private static func castReads(
        _ director: inout TrackerAvatarDirector, from start: TimeInterval
    ) -> (enter: [TimeInterval], finish: [TimeInterval]) {
        var reads: (enter: [TimeInterval], finish: [TimeInterval]) = ([], [])
        var now = start
        for _ in 0..<40 {
            let frame = director.frame(at: now + 0.000_1)
            guard frame.pose == .summoning else {
                break
            }
            if let enter = frame.enterElapsed {
                reads.enter.append(enter)
            }
            if let finish = frame.finishElapsed {
                reads.finish.append(finish)
            }
            guard let next = frame.nextChange else {
                break
            }
            now = next
        }
        return reads
    }

    private static func expectSteps(
        _ reads: [TimeInterval], _ steps: [TimeInterval], _ message: String, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        expect(
            reads.count == steps.count && zip(reads, steps).allSatisfy { abs($0 - $1) < 0.001 },
            "\(message): wanted \(steps), got \(reads)", sourceLocation: sourceLocation
        )
    }

    @Test static func aCastAsksForEveryStepOfItsEnterAndFinish() throws {
        var director = try director(catalog: castCatalog(withStance: false))
        director.answer(.spawned(worker: "qm-2"), at: 2)
        let reads = castReads(&director, from: 2)
        expectSteps(reads.enter, castSteps, "every layer's enter step")
        expectSteps(reads.finish, castSteps, "every layer's finish step")
    }

    @Test static func aCastInTheStanceAsksForTheStepsItPlays() throws {
        var director = try director(catalog: castCatalog(smallSet: true, withStance: true))
        director.answer(.spawned(worker: "qm-2"), at: 2)
        let reads = castReads(&director, from: 2 + finishCut)
        expectSteps(reads.enter, [0.18, 0.27, 0.36, 0.45], "the enter from its cut")
        expectSteps(reads.finish, [0, 0.09, 0.18, 0.27], "the finish up to its draw")
    }

    @Test static func aCastThatDrawsAsksForItsWholeFinish() throws {
        var director = try director(catalog: castCatalog(withStance: true))
        director.answer(.spawned(worker: "qm-2"), at: 2)
        let reads = castReads(&director, from: 2 + finishCut)
        expectSteps(reads.enter, [0.18, 0.27, 0.36, 0.45], "the enter from its cut")
        expectSteps(reads.finish, castSteps, "the finish and its draw")
    }

    @Test static func underReduceMotionACastAsksOnlyAtItsPhases() throws {
        var director = TrackerAvatarDirector(reducesMotion: true, catalog: try castCatalog(withStance: true))
        try director.observe(session(), at: 0)
        director.answer(.spawned(worker: "qm-2"), at: 2)
        var now: TimeInterval = 2
        for phase in [2.54, 3.0, 3.54] {
            let next = director.frame(at: now).nextChange
            expect(near(next, phase), "the next change after \(now) should be \(phase), got \(String(describing: next))")
            now = phase + 0.000_1
        }
    }

    // MARK: Calling out

    @Test static func callingOutInTheStanceIsReachedWithoutADraw() throws {
        var director = try director(catalog: catalog(["11-calling-out"]))
        try director.observe(session(state: "blocked"), at: 2)
        expectFrame(&director, at: 2 + finishCut, .callingOut, enter: enterCut, "calling out shares the stance")
    }

    @Test static func callingOutWithoutTheStanceDrawsFirst() throws {
        var director = try director(catalog: catalog())
        try director.observe(session(state: "blocked"), at: 2)
        expectFrame(&director, at: 2.5, .pondering, finish: 0.5, "the draw plays")
        expectFrame(&director, at: 2 + finishSeconds, .callingOut, "then calling out")
    }

    /// Calling out comes back between a cue's beats. In the stance, it is left through its finish for the next beat.
    @Test static func callingOutBetweenBeatsDrawsBeforeTheNextOne() throws {
        var director = try director(catalog: catalog(["09-summoning", "11-calling-out"]))
        director.answer(.spawned(worker: "qm-2"), at: 2)
        _ = director.frame(at: 2 + finishCut)
        try director.observe(session(state: "blocked"), at: 2.5)
        let calling = 2 + finishCut + summonEnter - summonCut + summonLoop + summonCut
        expectFrame(&director, at: calling, .callingOut, enter: enterCut, "calling out follows the cast in the stance")
        let leaving = calling + 1 - enterCut
        expectFrame(&director, at: leaving + 0.01, .callingOut, finish: 0.01, "then it finishes for the release")
        expectFrame(&director, at: leaving + finishSeconds + 0.01, .release, "which the draw came before")
    }

    // MARK: Reduce Motion

    @Test static func reduceMotionIgnoresStances() throws {
        var director = TrackerAvatarDirector(reducesMotion: true, catalog: try catalog(["09-summoning"]))
        try director.observe(session(), at: 0)
        try director.observe(session(tool: "Read"), at: 2)
        expectFrame(&director, at: 2, .studying, "a change snaps")
        director.answer(.spawned(worker: "qm-2"), at: 3)
        expectFrame(&director, at: 3 + summonSeconds - 0.01, .summoning, "a cast keeps its whole length")
        expectFrame(&director, at: 3 + summonSeconds + 0.01, .release, "as before")
    }

    // MARK: The file

    @Test static func aStanceReadsItsCutsOffTheCharacterTracks() throws {
        let animation = try AvatarAnimationFixture.bard(editing: "02-pondering") { pose in
            addBlocks(&pose)
            addStance(&pose, enterSteps: 2, finishSteps: 2)
        }
        let read = animation.animation(for: .pondering)?.stance
        expect(read == TrackerAvatarStance(name: stance, enterCut: enterCut, finishCut: finishCut), "got \(String(describing: read))")
        expect(animation.animation(for: .studying)?.stance == nil, "a pose without the keys is in the normal stance")
    }

    @Test static func aStanceThatDoesNotFitIsRejected() {
        let edits: [(String, (inout [String: Any]) -> Void)] = [
            ("no enter", { $0.removeValue(forKey: "enter") }),
            ("no finish", { $0.removeValue(forKey: "finish") }),
            ("no name", { $0.removeValue(forKey: "stance") }),
            ("no enter steps", { $0.removeValue(forKey: "stance_enter_steps") }),
            ("no finish steps", { $0.removeValue(forKey: "stance_finish_steps") }),
            ("no sheathe", { $0["stance_enter_steps"] = 0 }),
            ("no draw", { $0["stance_finish_steps"] = 0 }),
            ("the whole enter", { $0["stance_enter_steps"] = 3 }),
            ("the whole finish", { $0["stance_finish_steps"] = 3 }),
        ]
        for (name, edit) in edits {
            TrackerAvatarAnimationTests.expectThrows(TrackerAvatarAnimationError.invalidStance("02-pondering"), name) {
                _ = try AvatarAnimationFixture.bard(editing: "02-pondering") { pose in
                    addBlocks(&pose)
                    addStance(&pose, enterSteps: 2, finishSteps: 2)
                    edit(&pose)
                }
            }
        }
    }
}
