import Foundation
import QuestmasterCore

struct RuntimeStoreTests {
    static func run() {
        initialStateReflectsConstructorArguments()
        applyMergesUpdateAndNotifies()
        identicalApplyDoesNotNotifyOrTick()
        terminalSessionNotifiesOnlyOnChange()
        avatarWorkerLogAndWatcherFollowAPendingSwitchThenTheAttachedSession()
        returnToMasterFollowsOnlyAnAttachedWorkersExistingMaster()
        workerLogReturnFollowsOnlyTheWorkerOpenedFromTheLog()
        acknowledgedDeletionUpdatesSnapshot()
        cancelledObserverStopsReceivingNotifications()
        print("RuntimeStoreTests: all tests passed")
    }

    private static func initialStateReflectsConstructorArguments() {
        let store = RuntimeStore(sourceLabel: "label", currentTerminalSessionID: "qm-1")
        expect(store.snapshot.sourceLabel == "label", "source label not stored")
        expect(store.currentTerminalSessionID == "qm-1", "terminal id not stored")
        expect(store.snapshot.tick == 0, "fresh snapshot should start at tick 0")
    }

    private static func applyMergesUpdateAndNotifies() {
        let store = RuntimeStore(sourceLabel: "label")
        var notifications = 0
        let token = store.observe { notifications += 1 }
        store.apply(RuntimeUpdate(connection: .reconnecting))
        expect(notifications == 1, "apply did not notify observer")
        expect(store.snapshot.connection == .reconnecting, "apply did not merge update")
        expect(store.snapshot.tick == 1, "apply did not advance tick")
        token.cancel()
    }

    private static func identicalApplyDoesNotNotifyOrTick() {
        let store = RuntimeStore(sourceLabel: "label")
        var notifications = 0
        let token = store.observe { notifications += 1 }
        let update = RuntimeUpdate(connection: .reconnecting)
        store.apply(update)
        let tick = store.snapshot.tick
        store.apply(update)
        expect(notifications == 1, "identical apply should notify only once")
        expect(store.snapshot.tick == tick, "identical apply should not advance tick")
        token.cancel()
    }

    private static func terminalSessionNotifiesOnlyOnChange() {
        let store = RuntimeStore(sourceLabel: "label", currentTerminalSessionID: "qm-1")
        var notifications = 0
        let token = store.observe { notifications += 1 }
        store.setCurrentTerminalSessionID("qm-1")
        expect(notifications == 0, "unchanged terminal id should not notify")
        store.setCurrentTerminalSessionID("qm-2")
        expect(store.currentTerminalSessionID == "qm-2", "terminal id not updated")
        expect(notifications == 1, "terminal id change should notify once")
        token.cancel()
    }

    private static func avatarWorkerLogAndWatcherFollowAPendingSwitchThenTheAttachedSession() {
        let store = RuntimeStore(sourceLabel: "label", currentTerminalSessionID: "qm-1")
        expect(store.followedSessionID == "qm-1", "with no switch in flight the avatar, the Worker Log and the Watcher show the attached session")
        var notifications = 0
        let token = store.observe { notifications += 1 }
        store.setPendingAttachedSessionID("qm-2")
        expect(store.followedSessionID == "qm-2", "a pending switch should take the avatar, the Worker Log and the Watcher before it attaches")
        expect(store.currentTerminalSessionID == "qm-1", "a pending switch must not change the attached session")
        expect(notifications == 1, "a pending switch should notify once")
        store.setPendingAttachedSessionID("qm-2")
        expect(notifications == 1, "the same pending switch should not notify again")
        store.setPendingAttachedSessionID(nil)
        expect(store.followedSessionID == "qm-1", "clearing the switch (a failed or cancelled attach) should revert them to the attached session")
        expect(notifications == 2, "clearing a pending switch should notify once")
        token.cancel()
    }

    private static func acknowledgedDeletionUpdatesSnapshot() {
        let deletedArtifact = ArtifactReference(kind: "html", path: "/tmp/plan.html", label: "Plan", sessionID: "qm-a", addedAt: "", id: "art-plan", sessionIDs: ["qm-a", "qm-b"])
        let retainedArtifact = ArtifactReference(kind: "html", path: "/tmp/keep.html", label: "Keep", sessionID: "qm-b", addedAt: "", id: "art-keep")
        let deletedQuest = QuestItem(id: "qst-delete", content: "Delete")
        let retainedQuest = QuestItem(id: "qst-keep", content: "Keep")
        let store = RuntimeStore(sourceLabel: "label")
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(
            repos: [TrackerRepo(id: "repo", name: "Repo", sessions: [
                TrackerSession(id: "qm-a", title: "A", repoName: "Repo", artifacts: [deletedArtifact]),
                TrackerSession(id: "qm-b", title: "B", repoName: "Repo", artifacts: [deletedArtifact, retainedArtifact]),
            ])],
            artifacts: [deletedArtifact, retainedArtifact],
            quests: [deletedQuest, retainedQuest]
        )))

        store.removeArtifact(deletedArtifact)
        store.removeQuest(id: deletedQuest.id)

        expect(store.snapshot.tracker.artifacts == [retainedArtifact], "acknowledged artifact should leave the global list")
        expect(store.snapshot.tracker.repos[0].sessions[0].artifacts.isEmpty, "acknowledged artifact should leave its session")
        expect(store.snapshot.tracker.repos[0].sessions[1].artifacts == [retainedArtifact], "shared artifact should leave every session")
        expect(store.snapshot.tracker.quests == [retainedQuest], "acknowledged quest should leave the list")
    }

    private static func returnToMasterFollowsOnlyAnAttachedWorkersExistingMaster() {
        let master = TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")
        let worker = TrackerSession(id: "w", title: "Worker", repoName: "Repo", role: "worker", parentID: "m")
        let other = TrackerSession(id: "other", title: "Other", repoName: "Repo", role: "master")
        let store = RuntimeStore(sourceLabel: "test", currentTerminalSessionID: "w")
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [TrackerRepo(id: "repo", name: "Repo", sessions: [other, master, worker])])))
        expect(store.returnToMasterSessionID == "m", "the target is the worker's own master")
        for id: String? in [nil, "missing", "m", "other"] {
            store.setCurrentTerminalSessionID(id)
            expect(store.returnToMasterSessionID == nil, "only an attached worker can return to its master")
        }
        store.setCurrentTerminalSessionID("w")
        for sessions in [
            [worker],
            [TrackerSession(id: "m", title: "Shell", repoName: "Repo", role: "shell"), worker],
            [master, TrackerSession(id: "w", title: "Shell", repoName: "Repo", role: "shell", parentID: "m")],
            [master, TrackerSession(id: "w", title: "Orphan", repoName: "Repo", role: "orphan", parentID: "m")],
        ] {
            store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [TrackerRepo(id: "repo", name: "Repo", sessions: sessions)])))
            expect(store.returnToMasterSessionID == nil, "missing parents and non-worker roles cannot return to a master")
        }
    }

    private static func cancelledObserverStopsReceivingNotifications() {
        let store = RuntimeStore(sourceLabel: "label")
        var notifications = 0
        let token = store.observe { notifications += 1 }
        store.apply(RuntimeUpdate(connection: .connecting))
        token.cancel()
        store.apply(RuntimeUpdate(connection: .reconnecting))
        expect(notifications == 1, "cancelled observer kept receiving notifications")
    }

    private static func workerLogReturnFollowsOnlyTheWorkerOpenedFromTheLog() {
        let master = TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")
        let worker = TrackerSession(id: "w", title: "Worker", repoName: "Repo", role: "worker", parentID: "m")
        let otherWorker = TrackerSession(id: "other", title: "Other worker", repoName: "Repo", role: "worker", parentID: "m")
        let store = RuntimeStore(sourceLabel: "test", currentTerminalSessionID: "m")
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [
            TrackerRepo(id: "repo", name: "Repo", sessions: [master, worker, otherWorker]),
        ])))

        store.rememberWorkerLogJump(from: "m", to: "w")
        expect(store.workerLogReturnMasterID == nil, "an unattached worker should not leave a return target")
        store.setCurrentTerminalSessionID("w")
        expect(store.workerLogReturnMasterID == nil, "a regular attachment should not return to the log")
        store.rememberWorkerLogJump(from: "other", to: "w")
        store.rememberWorkerLogJump(from: "m", to: "other")
        expect(store.workerLogReturnMasterID == nil, "only a jump from the attached worker's master can be remembered")

        store.rememberWorkerLogJump(from: "m", to: "w")
        expect(store.workerLogReturnMasterID == "m", "the Worker Log jump should remember its master")
        store.setPendingAttachedSessionID("m")
        store.setPendingAttachedSessionID(nil)
        expect(store.workerLogReturnMasterID == "m", "a failed return should leave the target available to retry")
        store.setCurrentTerminalSessionID("m")
        expect(store.workerLogReturnMasterID == nil, "a completed return should clear its origin")

        store.setCurrentTerminalSessionID("w")
        store.rememberWorkerLogJump(from: "m", to: "w")
        store.setCurrentTerminalSessionID("other")
        store.setCurrentTerminalSessionID("w")
        expect(store.workerLogReturnMasterID == nil, "switching away should clear the origin even when coming back to the same worker")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("RuntimeStoreTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
