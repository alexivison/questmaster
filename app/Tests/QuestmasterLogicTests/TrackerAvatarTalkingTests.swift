import Foundation
import QuestmasterCore
import Testing

/// A class that ships the small set of poses: it talks when its master speaks, has no bow, and stands in for or skips the poses
/// it leaves out.
struct TrackerAvatarTalkingTests {
    private static let smallSet = AvatarAnimationFixture.smallSetCatalog()
    private static let fullSet = AvatarAnimationFixture.catalog()
    private static let master = "qm-1"
    /// The talk takes the director's fixture's bow, two seconds.
    private static let talkSeconds: TimeInterval = 2
    private static let first = "2026-10-28T09:00:01Z"
    private static let second = "2026-10-28T09:00:02Z"

    private static func session(
        state: String = "working", tool: String? = nil, activity: String? = nil, id: String = master, spokenAt: String? = nil,
        lastMessage: (text: String, at: String, final: Bool)? = nil
    ) throws -> TrackerSession {
        try AvatarSessionFixture.session(id: id, state: state, tool: tool, activity: activity, lastMessage: lastMessage, spokenAt: spokenAt)
    }

    /// A director on the small set, attached to a pondering master at 0.
    private static func director(reducesMotion: Bool = false, catalog: TrackerAvatarCatalog = smallSet) throws -> TrackerAvatarDirector {
        var director = TrackerAvatarDirector(reducesMotion: reducesMotion, catalog: catalog)
        try director.observe(session(), at: 0)
        return director
    }

    private static func edited(_ edit: (inout [String: Any]) -> Void) throws -> TrackerAvatarAnimation {
        var json = try AvatarAnimationFixture.bardJSON()
        var poses = json["poses"] as? [String: Any] ?? [:]
        edit(&poses)
        json["poses"] = poses
        return try AvatarAnimationFixture.decode(json)
    }

    // MARK: The file

    @Test static func theSmallSetReads() throws {
        let animation = try AvatarAnimationFixture.decode(AvatarAnimationFixture.smallSetJSON())
        for pose in [TrackerAvatarPose.spellsong, .release, .catching, .bow] {
            expect(animation.animation(for: pose) == nil, "the small set should leave out \(pose)")
        }
        expect(animation.animation(for: .talking)?.once != nil, "talking should be a one-shot")
        expect(animation.onceSeconds(for: .talking) == talkSeconds, "talking should last its one-shot")
        for pose in TrackerAvatarPose.masterPoses where !TrackerAvatarPose.optionalMasterPoses.contains(pose) {
            expect(animation.animation(for: pose) != nil, "the small set should still name \(pose)")
        }
    }

    @Test static func eachOptionalPoseMayBeLeftOutOnItsOwn() throws {
        for name in ["07-spellsong", "08-release", "10-catching"] {
            expect((try? edited { $0.removeValue(forKey: name) }) != nil, "a file without \(name) should read")
        }
    }

    @Test static func aFileNamesExactlyOneOfBowAndTalking() {
        TrackerAvatarAnimationTests.expectThrows(TrackerAvatarAnimationError.notOneOfBowAndTalking, "a file with both the bow and talking") {
            _ = try edited { $0["12-talking"] = $0["12-bow"] }
        }
        TrackerAvatarAnimationTests.expectThrows(TrackerAvatarAnimationError.notOneOfBowAndTalking, "a file with neither") {
            _ = try edited { $0.removeValue(forKey: "12-bow") }
        }
    }

    @Test static func aFamiliarMayNotTalk() {
        TrackerAvatarAnimationTests.expectThrows(TrackerAvatarAnimationError.unknownPose("12-talking"), "a familiar that names talking") {
            var json = try AvatarAnimationFixture.familiarJSON("bard")
            var poses = json["poses"] as? [String: Any] ?? [:]
            poses["12-talking"] = poses["12-bow"]
            json["poses"] = poses
            _ = try AvatarAnimationFixture.decodeFamiliar(json)
        }
    }

    // MARK: The poses left out

    @Test static func withoutSpellsongAPlanPondersAndTheLiveWordAgrees() throws {
        for tool in ["TodoWrite", "SomeOtherTool"] {
            let planning = try session(tool: tool)
            expect(TrackerAvatarPose.pose(for: planning, catalog: smallSet) == .pondering, "\(tool) should ponder without spellsong")
            expect(DashboardChat.live(of: planning, catalog: smallSet)?.word == "Pondering", "the live word should match the figure")
            expect(TrackerAvatarPose.pose(for: planning, catalog: fullSet) == .spellsong, "a class with spellsong keeps it")
            expect(DashboardChat.live(of: planning, catalog: fullSet)?.word == "Invoking", "and its word")
        }
        let artless = try AvatarSessionFixture.session(sessionClass: nil, tool: "TodoWrite")
        expect(DashboardChat.live(of: artless, catalog: smallSet)?.word == "Invoking", "a master with no art has no figure to agree with")
        expect(TrackerAvatarPose.pose(for: try session(tool: "Read"), catalog: smallSet) == .studying, "other tools keep their poses")
    }

    /// The store hands its art to the pane, so the line under the live entry follows the figure.
    @Test @MainActor static func theBattleReportsLiveWordFollowsTheClassesPoses() throws {
        let store = DashboardStore(calendar: tokyo, avatarCatalog: smallSet)
        // A mid-turn message makes the pane a chat with no conversation read.
        let master = try session(tool: "TodoWrite", lastMessage: (text: "Planning.", at: first, final: false))
        _ = store.sync(repos: [TrackerRepo(id: "r", name: "Repo", sessions: [master])], isVisible: true)
        guard case .conversation(let chat)? = store.pane?.body else {
            return fail("a working master with a message should show its live entry, got \(String(describing: store.pane?.body))")
        }
        expect(chat.items.last?.word == "Pondering", "got \(String(describing: chat.items.last?.word))")
    }

    @Test static func withoutReleaseOrCatchingExchangesPlayNoCue() throws {
        var director = try director()
        director.answer(.messaged(worker: "qm-2"), at: 10)
        director.answer(.reported(worker: "qm-2"), at: 10)
        let frame = director.frame(at: 10)
        expect(frame.pose == .pondering && frame.beat == 0 && frame.nextChange == nil, "neither should play a cue, got \(frame)")
    }

    @Test static func withoutReleaseASpawnPlaysTheSummoningCastAlone() throws {
        var director = try director()
        director.answer(.spawned(worker: "qm-2"), at: 10)
        expect(director.frame(at: 10).pose == .summoning, "a spawn should cast the summoning")
        let after = director.frame(at: 20)
        expect(after.pose == .pondering && after.beat == 1, "and nothing after it, got \(after)")
    }

    @Test static func withoutReleaseASpawnDuringTheSummoningQueuesNothing() throws {
        var director = TrackerAvatarDirector(reducesMotion: false, catalog: smallSet)
        try director.observe(session(tool: "Bash", activity: "Bash: questmaster worker spawn x"), at: 0)
        expect(director.frame(at: 0).pose == .summoning, "the spawn command should summon")
        director.answer(.spawned(worker: "qm-2"), at: 2)
        try director.observe(session(), at: 3)
        let after = director.frame(at: 20)
        expect(after.pose == .pondering && after.beat == 0, "no cue should follow the summoning, got \(after)")
    }

    // MARK: The cue

    @Test static func speakingTalksOnceAndReturns() throws {
        var director = try director()
        director.answer(.spoke, at: 10)
        let talking = director.frame(at: 10)
        expect(talking.pose == .talking && talking.beat == 1, "speech should talk, got \(talking)")
        expect(director.frame(at: 10 + talkSeconds - 0.05).pose == .talking, "the talk should play to its end")
        let after = director.frame(at: 10 + talkSeconds)
        expect(after.pose == .pondering && after.beat == 1, "and give way once, got \(after)")
    }

    @Test static func aClassWithoutTalkingIgnoresSpeech() throws {
        var director = try director(catalog: fullSet)
        director.answer(.spoke, at: 10)
        let frame = director.frame(at: 10)
        expect(frame.pose == .pondering && frame.beat == 0 && frame.nextChange == nil, "nothing should play, got \(frame)")
    }

    @Test static func talksNeverPileUp() throws {
        var director = try director()
        for _ in 0..<5 {
            director.answer(.spoke, at: 10)
        }
        let late = director.frame(at: 30)
        expect(late.beat == 2 && late.pose == .pondering, "the one playing and one more, got \(late)")
        director.answer(.spoke, at: 30)
        expect(director.frame(at: 30).beat == 3, "once they have played, speech talks again")
    }

    @Test static func aTalkThatHasEndedNoLongerCounts() throws {
        var director = try director()
        director.answer(.spoke, at: 10)
        director.answer(.spoke, at: 10.5)
        // No frame was asked for between: the first talk is over by now all the same.
        director.answer(.spoke, at: 10 + talkSeconds + 0.5)
        expect(director.frame(at: 30).beat == 3, "the third should have found room")
    }

    @Test static func aTalkingClassDoesNotBow() throws {
        var director = try director()
        try director.observe(session(state: "done"), at: 10)
        let frame = director.frame(at: 10)
        expect(frame.pose == .idle && frame.beat == 0, "a turn with nothing new said ends on the idle, got \(frame)")
        expect(director.frame(at: 20).pose == .idle, "and stays there")
    }

    /// The small set with `block` added to `pose`: one character frame held for half a second.
    private static func smallSet(with block: String, on pose: String) throws -> TrackerAvatarCatalog {
        var json = try AvatarAnimationFixture.smallSetJSON()
        var poses = json["poses"] as? [String: Any] ?? [:]
        var edited = poses[pose] as? [String: Any] ?? [:]
        edited[block] = ["character": [[4, 0.5]]]
        poses[pose] = edited
        json["poses"] = poses
        return try AvatarAnimationFixture.catalog(AvatarAnimationFixture.decode(json))
    }

    // MARK: Calling out

    /// Calling out has an enter here, as every class's does: a cue waits for it, then would cut its loop.
    private static func callingOutDirector() throws -> TrackerAvatarDirector {
        try director(catalog: smallSet(with: "enter", on: "11-calling-out"))
    }

    @Test static func aTalkOnScreenPlaysOutAndTheWaitingOneIsDropped() throws {
        var director = try callingOutDirector()
        director.answer(.spoke, at: 10)
        director.answer(.spoke, at: 10)
        try director.observe(session(state: "blocked"), at: 11)
        expect(director.frame(at: 11).pose == .talking, "a talk on screen is not cut")
        let calling = director.frame(at: 10 + talkSeconds)
        expect(calling.pose == .callingOut && calling.enterElapsed == 0, "calling out follows the talk, got \(calling)")
        let later = director.frame(at: 30)
        expect(later.pose == .callingOut && later.beat == 1, "and the waiting talk never plays, got \(later)")
    }

    /// Payloads in the stage's order: the session first, then what the payload brought.
    @Test static func aSayAndAQuestionInOnePayloadCallOutUnbroken() throws {
        let catalog = try smallSet(with: "enter", on: "11-calling-out")
        var detector = TrackerAvatarEventDetector(catalog: catalog)
        var director = TrackerAvatarDirector(reducesMotion: false, catalog: catalog)
        _ = try detector.observe([session()], attachedID: master)
        try director.observe(session(), at: 0)
        let asking = try session(state: "blocked", spokenAt: first)
        let events = detector.observe([asking], attachedID: master)
        expect(events == [.spoke], "the payload brings the say, got \(events)")
        director.observe(asking, at: 10)
        for event in events {
            director.answer(event, at: 10)
        }
        let entering = director.frame(at: 10)
        expect(entering.pose == .callingOut && entering.enterElapsed == 0 && entering.beat == 0, "calling out enters at once, got \(entering)")
        for now in [10.5, 11, 30] {
            let frame = director.frame(at: now)
            expect(frame.pose == .callingOut && frame.enterElapsed == nil && frame.beat == 0, "and stays unbroken, got \(frame) at \(now)")
        }
    }

    @Test static func aTalkWaitingWhenTheQuestionLandsIsDropped() throws {
        var director = try director(catalog: smallSet(with: "finish", on: "02-pondering"))
        director.answer(.spoke, at: 10)
        expect(director.frame(at: 10).finishElapsed == 0, "the talk waits for the loop's finish")
        try director.observe(session(state: "blocked"), at: 10.2)
        let calling = director.frame(at: 10.5)
        expect(calling.pose == .callingOut && calling.beat == 0, "calling out follows the finish, got \(calling)")
        try director.observe(session(), at: 20)
        let answered = director.frame(at: 20)
        expect(answered.pose == .pondering && answered.beat == 0, "the answered question leaves no stale talk, got \(answered)")
    }

    @Test static func aNewMessageTalksAgainOnceTheQuestionIsAnswered() throws {
        var director = try callingOutDirector()
        try director.observe(session(state: "blocked"), at: 10)
        director.answer(.spoke, at: 11)
        expect(director.frame(at: 11).pose == .callingOut, "speech during a question plays nothing")
        try director.observe(session(), at: 20)
        expect(director.frame(at: 20).pose == .pondering && director.frame(at: 20).beat == 0, "nothing was held for later")
        director.answer(.spoke, at: 22)
        let talking = director.frame(at: 22)
        expect(talking.pose == .talking && talking.beat == 1, "the next message talks, got \(talking)")
    }

    @Test static func otherCuesStillPlayWhileCallingOut() throws {
        var director = try callingOutDirector()
        try director.observe(session(state: "blocked"), at: 10)
        director.answer(.spawned(worker: "qm-2"), at: 11)
        let casting = director.frame(at: 11)
        expect(casting.pose == .summoning && casting.beat == 1, "a spawn is still cast, got \(casting)")
        expect(director.frame(at: 30).pose == .callingOut, "and calling out returns")
    }

    @Test static func aTalkLeavesALoopThroughItsFinish() throws {
        var director = try director(catalog: smallSet(with: "finish", on: "02-pondering"))
        director.answer(.spoke, at: 10)
        let finishing = director.frame(at: 10)
        expect(finishing.pose == .pondering && finishing.finishElapsed == 0, "the loop finishes first, got \(finishing)")
        expect(director.frame(at: 10.5).pose == .talking, "then he talks")
    }

    @Test static func reduceMotionStillTalks() throws {
        var director = try director(reducesMotion: true)
        director.answer(.spoke, at: 10)
        expect(director.frame(at: 10).pose == .talking, "cues still play their poses")
    }

    // MARK: The events

    /// What the detector makes of each payload of the attached master's row in turn.
    private static func events(_ rows: [TrackerSession]) -> [[TrackerAvatarEvent]] {
        var detector = TrackerAvatarEventDetector(catalog: smallSet)
        return rows.map { detector.observe([$0], attachedID: $0.id) }
    }

    @Test static func eachNewSpokenTimeIsOneEvent() throws {
        let events = try events([
            session(),
            session(spokenAt: first, lastMessage: (text: "Looking.", at: first, final: false)),
            // Thinking arrives after the say: the message moves, the speech does not.
            session(spokenAt: first, lastMessage: (text: "Hmm.", at: second, final: false)),
            // The turn ends and marks the say final.
            session(state: "done", spokenAt: first, lastMessage: (text: "Looking.", at: first, final: true)),
            session(spokenAt: second),
        ])
        expect(events == [[], [.spoke], [], [], [.spoke]], "one event for each new thing said, got \(events)")
    }

    @Test static func attachAndSwitchSayNothing() throws {
        let events = try events([
            session(spokenAt: first),
            session(id: "qm-9", spokenAt: second),
            session(spokenAt: second),
        ])
        expect(events == [[], [], []], "an attach and a switch are baselines, got \(events)")
    }

    @Test static func aDaemonWithoutTheFieldSaysNothing() throws {
        let events = try events([
            session(),
            session(lastMessage: (text: "Looking.", at: first, final: false)),
            session(state: "done", lastMessage: (text: "Done.", at: second, final: true)),
        ])
        expect(events == [[], [], []], "no spoken_at, no talk, got \(events)")
    }

    @Test static func aSpokenTimeSeenBeforeIsNotNew() throws {
        let events = try events([
            session(spokenAt: second),
            session(),
            session(spokenAt: second),
            session(spokenAt: first),
        ])
        expect(events == [[], [], [], []], "a row that drops the field and brings it back says nothing, got \(events)")
    }

    @Test static func speechComesBeforeTheWorkItAnnounces() throws {
        var detector = TrackerAvatarEventDetector(catalog: smallSet)
        _ = try detector.observe([session()], attachedID: master)
        let worker = try AvatarSessionFixture.session(id: "qm-w1", sessionClass: nil, parentID: master)
        let events = try detector.observe([session(spokenAt: first), worker], attachedID: master)
        expect(events == [.spoke, .spawned(worker: "qm-w1")], "got \(events)")
    }

    /// A reply already said mid-turn talks once: the turn's end only marks it final.
    @Test static func aFinalReplyAlreadySaidTalksOnce() throws {
        var detector = TrackerAvatarEventDetector(catalog: smallSet)
        var director = TrackerAvatarDirector(reducesMotion: false, catalog: smallSet)
        let rows = try [
            (session(), 0.0),
            (session(spokenAt: first, lastMessage: (text: "All green.", at: first, final: false)), 10.0),
            (session(state: "done", spokenAt: first, lastMessage: (text: "All green.", at: first, final: true)), 20.0),
        ]
        for (row, now) in rows {
            let events = detector.observe([row], attachedID: master)
            director.observe(row, at: now)
            for event in events {
                director.answer(event, at: now)
            }
        }
        let frame = director.frame(at: 30)
        expect(frame.beat == 1 && frame.pose == .idle, "one talk, then the idle, got \(frame)")
    }
}
