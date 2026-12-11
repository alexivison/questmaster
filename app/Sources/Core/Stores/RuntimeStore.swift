import Foundation
import Observation

/// Observable owner of the app's runtime view state.
///
/// Phase 0/2 of the architecture modernization:
/// state that previously lived as stored properties on `AppDelegate` moves here, so views can read
/// from a single source of truth and observe changes instead of `AppDelegate` pushing into each
/// view.
///
/// The store is `@Observable` for SwiftUI consumers (Phase 2+) and *also* exposes a manual
/// `observe(_:)` closure for the AppKit views that have not been ported yet. Both paths fire on the
/// same mutations, so AppKit and SwiftUI panes can coexist during the migration.
///
/// The store is not thread-safe; callers mutate and observe it on the main thread.
@Observable
public final class RuntimeStore {
    public private(set) var snapshot: RuntimeSnapshot
    public private(set) var currentTerminalSessionID: String?

    @ObservationIgnored
    private var observers: [ObjectIdentifier: () -> Void] = [:]

    public init(
        sourceLabel: String,
        currentTerminalSessionID: String? = nil
    ) {
        self.snapshot = RuntimeSnapshot.empty(sourceLabel: sourceLabel)
        self.currentTerminalSessionID = currentTerminalSessionID
    }

    public var quests: [QuestItem] {
        snapshot.tracker.quests
    }

    /// The attached worker's master. A missing parent has no target.
    public var returnToMasterSessionID: String? {
        let sessions = snapshot.tracker.repos.lazy.flatMap(\.sessions)
        guard let worker = sessions.first(where: { $0.id == currentTerminalSessionID }),
              SessionRoleKind(role: worker.role) == .worker,
              let master = sessions.first(where: { $0.id == worker.parentID }),
              SessionRoleKind(role: master.role) == .master else {
            return nil
        }
        return master.id
    }

    /// The master whose Worker Log launched the attached worker.
    public private(set) var workerLogReturnMasterID: String?

    public func rememberWorkerLogJump(from masterID: String, to workerID: String) {
        guard currentTerminalSessionID == workerID, returnToMasterSessionID == masterID else {
            return
        }
        workerLogReturnMasterID = masterID
    }

    /// Registers a change observer. The returned token unsubscribes on `cancel()` or when it is
    /// released, so observers should retain the token for as long as they want notifications.
    public func observe(_ block: @escaping () -> Void) -> RuntimeStoreObservation {
        let token = RuntimeStoreObservation(store: self)
        observers[ObjectIdentifier(token)] = block
        return token
    }

    func removeObserver(_ token: RuntimeStoreObservation) {
        observers.removeValue(forKey: ObjectIdentifier(token))
    }

    /// Merges a runtime update into the snapshot and notifies observers.
    /// A no-op update (identical payload) notifies nobody.
    public func apply(_ update: RuntimeUpdate) {
        guard snapshot.apply(update) else {
            return
        }
        notify()
    }

    /// The session a switch in flight is attaching to, set when the switch starts. The avatar, the Worker Log and the Watcher follow it at
    /// once; the attach clears it when it settles, so on success the attached session shows and on failure or a stop the attached session
    /// shows again.
    public private(set) var pendingAttachedSessionID: String?

    /// The session the avatar, the Worker Log and the Watcher show: the switch in flight, else the attached session. What needs the
    /// attached terminal itself (a jump's return, a PR diff, the dock layout) reads `currentTerminalSessionID` instead.
    public var followedSessionID: String? {
        pendingAttachedSessionID ?? currentTerminalSessionID
    }

    /// Sets or clears the switch in flight, notifying observers only when it changes.
    public func setPendingAttachedSessionID(_ id: String?) {
        guard pendingAttachedSessionID != id else {
            return
        }
        pendingAttachedSessionID = id
        notify()
    }

    /// Updates the foreground terminal session id, notifying observers only when it changes.
    public func setCurrentTerminalSessionID(_ id: String?) {
        guard currentTerminalSessionID != id else {
            return
        }
        workerLogReturnMasterID = nil
        currentTerminalSessionID = id
        notify()
    }

    /// Removes an artifact after its serve mutation acknowledges success; the next serve snapshot remains authoritative.
    public func removeArtifact(_ artifact: ArtifactReference) {
        var tracker = snapshot.tracker
        let matches: (ArtifactReference) -> Bool = { $0.id == artifact.id }
        tracker.artifacts.removeAll(where: matches)
        for repoIndex in tracker.repos.indices {
            for sessionIndex in tracker.repos[repoIndex].sessions.indices {
                tracker.repos[repoIndex].sessions[sessionIndex].artifacts.removeAll(where: matches)
            }
        }
        apply(RuntimeUpdate(tracker: tracker))
    }

    /// Removes a quest after its serve mutation acknowledges success; the next serve snapshot remains authoritative.
    public func removeQuest(id: String) {
        var tracker = snapshot.tracker
        tracker.quests.removeAll { $0.id == id }
        apply(RuntimeUpdate(tracker: tracker))
    }

    private func notify() {
        // Snapshot the observers so a notification that mutates the store (adding or removing an
        // observer) does not invalidate the iteration.
        for block in Array(observers.values) {
            block()
        }
    }
}

/// Token returned by `RuntimeStore.observe(_:)`. Unsubscribes automatically when released.
public final class RuntimeStoreObservation {
    private weak var store: RuntimeStore?

    init(store: RuntimeStore) {
        self.store = store
    }

    public func cancel() {
        store?.removeObserver(self)
        store = nil
    }

    deinit {
        cancel()
    }
}
