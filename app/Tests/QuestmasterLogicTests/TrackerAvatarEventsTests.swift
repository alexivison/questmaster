import Foundation
import QuestmasterCore
import Testing

struct TrackerAvatarEventsTests {
    private static let master = "qm-m1"
    private static let at = "2026-10-28T09:00:00Z"

    private static func rows(
        workers: [TrackerSession] = [],
        masterClass: String? = "bard",
        masterID: String = master
    ) throws -> [TrackerSession] {
        try [AvatarSessionFixture.session(id: masterID, sessionClass: masterClass)] + workers
    }

    private static func worker(_ id: String, parent: String = master, exchange: (kind: String, at: String)? = nil) throws -> TrackerSession {
        try AvatarSessionFixture.session(id: id, sessionClass: nil, state: "working", parentID: parent, exchange: exchange)
    }

    @Test static func firstPayloadIsTheBaseline() throws {
        var detector = TrackerAvatarEventDetector(catalog: AvatarAnimationFixture.catalog())
        let events = try detector.observe(rows(workers: [worker("qm-w1")]), attachedID: master)
        expect(events.isEmpty, "the first payload should be a baseline, got \(events)")
    }

    @Test static func spawnFiresForANewWorkerOfTheAttachedMaster() throws {
        var detector = TrackerAvatarEventDetector(catalog: AvatarAnimationFixture.catalog())
        _ = try detector.observe(rows(workers: [worker("qm-w1")]), attachedID: master)
        let events = try detector.observe(rows(workers: [worker("qm-w1"), worker("qm-w2")]), attachedID: master)
        expect(events == [.spawned(worker: "qm-w2")], "a new worker should spawn once, got \(events)")
        expect(try detector.observe(rows(workers: [worker("qm-w1"), worker("qm-w2")]), attachedID: master).isEmpty, "a settled roster should fire nothing")
    }

    @Test static func attachAndSwitchAreBaselines() throws {
        var detector = TrackerAvatarEventDetector(catalog: AvatarAnimationFixture.catalog())
        _ = try detector.observe(rows(workers: [worker("qm-w1")]), attachedID: master)
        expect(try detector.observe(rows(workers: [worker("qm-w1")]), attachedID: nil).isEmpty, "detaching should fire nothing")
        let attach = try detector.observe(rows(workers: [worker("qm-w1"), worker("qm-w2")]), attachedID: master)
        expect(attach.isEmpty, "attaching should not fire for workers already there, got \(attach)")
        let switched = try detector.observe(rows(workers: [worker("qm-w1")], masterID: "qm-m2"), attachedID: "qm-m2")
        expect(switched.isEmpty, "a switch should not fire for the other master's workers, got \(switched)")
    }

    @Test static func otherMastersAndNonBardsFireNothing() throws {
        var detector = TrackerAvatarEventDetector(catalog: AvatarAnimationFixture.catalog())
        _ = try detector.observe(rows(workers: [worker("qm-w1")], masterClass: "wizard"), attachedID: master)
        let wizard = try detector.observe(rows(workers: [worker("qm-w1"), worker("qm-w2")], masterClass: "wizard"), attachedID: master)
        expect(wizard.isEmpty, "a wizard master should show no events, got \(wizard)")

        var other = TrackerAvatarEventDetector(catalog: AvatarAnimationFixture.catalog())
        _ = try other.observe(rows(workers: [worker("qm-w1", parent: "qm-m2")]), attachedID: master)
        let elsewhere = try other.observe(rows(workers: [worker("qm-w1", parent: "qm-m2", exchange: ("report", at))]), attachedID: master)
        expect(elsewhere.isEmpty, "another master's worker should show no events, got \(elsewhere)")
    }

    @Test static func exchangesFireOnlyWhenTheyChange() throws {
        var detector = TrackerAvatarEventDetector(catalog: AvatarAnimationFixture.catalog())
        _ = try detector.observe(rows(workers: [worker("qm-w1")]), attachedID: master)
        let message = try detector.observe(rows(workers: [worker("qm-w1", exchange: ("instructions", at))]), attachedID: master)
        expect(message == [.messaged(worker: "qm-w1")], "a new instruction should be a message, got \(message)")
        let repeated = try detector.observe(rows(workers: [worker("qm-w1", exchange: ("instructions", at))]), attachedID: master)
        expect(repeated.isEmpty, "the same exchange should fire once, got \(repeated)")
        let report = try detector.observe(rows(workers: [worker("qm-w1", exchange: ("report", "2026-10-28T09:01:00Z"))]), attachedID: master)
        expect(report == [.reported(worker: "qm-w1")], "a new report should be a report, got \(report)")
    }

    /// Payloads through the detector and the director play each cue: the summoning and then the release for a spawn, the release for
    /// a message, and the catch for a report.
    @Test static func eventsPlayTheirCues() throws {
        let catalog = AvatarAnimationFixture.catalog()
        var detector = TrackerAvatarEventDetector(catalog: catalog)
        var director = TrackerAvatarDirector(reducesMotion: false, catalog: catalog)
        var poses: [TrackerAvatarPose?] = []
        var beat = 0
        func drain(at now: TimeInterval) {
            let frame = director.frame(at: now)
            if frame.beat != beat {
                beat = frame.beat
                poses.append(frame.pose)
            }
        }
        _ = try detector.observe(rows(), attachedID: master)
        try director.observe(AvatarSessionFixture.session(id: master, sessionClass: "bard"), at: 0)

        let spawned = try detector.observe(rows(workers: [worker("qm-w1")]), attachedID: master)
        for event in spawned { director.answer(event, at: 1) }
        drain(at: 1)
        let summoning = try AvatarAnimationFixture.bard().animation(for: .summoning)
        let cast = (summoning?.enter?.seconds ?? 0) + (summoning?.loop?.seconds ?? 0) + (summoning?.finish?.seconds ?? 0)
        drain(at: 1 + cast + 0.01)

        let messaged = try detector.observe(rows(workers: [worker("qm-w1", exchange: ("instructions", "2026-10-28T09:00:05Z"))]), attachedID: master)
        for event in messaged { director.answer(event, at: 5) }
        drain(at: 5)

        let reported = try detector.observe(rows(workers: [worker("qm-w1", exchange: ("report", "2026-10-28T09:00:09Z"))]), attachedID: master)
        for event in reported { director.answer(event, at: 9) }
        drain(at: 9)
        expect(poses == [.summoning, .release, .release, .catching], "each exchange should play its cue once, got \(poses)")
    }
}
