import Foundation

public enum TrackerStatusKind {
    case working
    case blocked
    case done
    case idle
    case stopped
    case needsInput
    case error
}

public struct TrackerStatusClassification: Equatable {
    public let kind: TrackerStatusKind
    public let label: String

    public init(kind: TrackerStatusKind, label: String) {
        self.kind = kind
        self.label = label
    }
}

public enum TrackerStatusClassifier {
    public static func classify(_ session: TrackerSession) -> TrackerStatusClassification {
        let rawState = session.state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawLifecycle = session.lifecycle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lastKind = session.lastKind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isActiveShell = AgentKind(name: session.agent) == .shell && rawLifecycle == "active"

        if rawLifecycle == "stopped"
            || rawLifecycle == "exited"
            || (!isActiveShell && (rawState == "stopped" || rawState == "exited")) {
            let label = rawLifecycle == "exited" || rawState == "exited" ? "exited - continue" : "stopped - continue"
            return TrackerStatusClassification(kind: .stopped, label: label)
        }
        if isActiveShell {
            return TrackerStatusClassification(kind: .idle, label: "active")
        }
        if isNeedsInputState(rawState) || isNeedsInputKind(lastKind) {
            return TrackerStatusClassification(kind: .needsInput, label: "needs input")
        }

        switch rawState {
        case "working":
            return TrackerStatusClassification(kind: .working, label: rawState.isEmpty ? "working" : rawState)
        case "starting":
            return TrackerStatusClassification(kind: .idle, label: "idle (started)")
        case "checking":
            return TrackerStatusClassification(kind: .idle, label: "checking")
        case "blocked":
            return TrackerStatusClassification(kind: .blocked, label: "blocked")
        case "error", "failed", "fail":
            return TrackerStatusClassification(kind: .error, label: "error")
        case "done", "pass", "passed", "ok":
            return TrackerStatusClassification(kind: .done, label: "done")
        case "active", "unknown", "":
            return TrackerStatusClassification(
                kind: .idle,
                label: rawLifecycle == "active" ? "active" : "idle"
            )
        default:
            return TrackerStatusClassification(kind: .idle, label: rawState)
        }
    }

    private static func isNeedsInputState(_ state: String) -> Bool {
        ["needs-input", "needs_input", "needs input", "waiting_for_user", "waiting-for-user", "input"].contains(state)
    }

    private static func isNeedsInputKind(_ kind: String) -> Bool {
        ["waiting_for_user", "permission_prompt", "approval_prompt", "ask_user_question"].contains(kind)
    }
}

public enum TrackerActivationIntent: Equatable {
    case switchSession
    case continueSession
}

public enum TrackerActivationAction: Equatable {
    case focusCurrentSession
    case switchSession
    case continueSession
    /// A headless worker, running or stopped, attached or not: switch it to its TUI behind the veil, then show it. The
    /// backend continues a stopped one directly as a TUI.
    case switchToTUI
}

public enum TrackerActivationDecision {
    public static func intent(for session: TrackerSession) -> TrackerActivationIntent {
        TrackerStatusClassifier.classify(session).kind == .stopped ? .continueSession : .switchSession
    }

    /// What an explicit jump to `session` does: a click, Return, ⌘1-9, or a Worker Log attach. Delete recovery and the
    /// launch restore use `intent(for:)` instead and never switch a worker to its TUI. A headless worker always ends
    /// the jump as a TUI, a stopped one included.
    public static func action(
        for session: TrackerSession,
        currentTerminalSessionID: String?
    ) -> TrackerActivationAction {
        if HeadlessJump.needsTUI(session) {
            return .switchToTUI
        }
        switch intent(for: session) {
        case .continueSession:
            return .continueSession
        case .switchSession:
            let currentID = cleanID(currentTerminalSessionID ?? "")
            if !currentID.isEmpty && cleanID(session.id) == currentID {
                return .focusCurrentSession
            }
            return .switchSession
        }
    }

    private static func cleanID(_ id: String) -> String {
        id.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum TrackerActivationTarget {
    public static func session(
        openedID: String?,
        selectedID: String?,
        sessions: [TrackerSession]
    ) -> TrackerSession? {
        if let openedID,
           let session = sessions.first(where: { $0.id == openedID }) {
            return session
        }
        guard let selectedID else {
            return nil
        }
        return sessions.first { $0.id == selectedID }
    }
}

public struct TrackerDeleteRecoveryTarget: Equatable {
    public let sessionID: String
    public let intent: TrackerActivationIntent

    public init(sessionID: String, intent: TrackerActivationIntent) {
        self.sessionID = sessionID
        self.intent = intent
    }
}

public enum TrackerSelection {
    /// Whether the rendered selection should jump to `currentSessionID`, given the value it
    /// held last time this ran. Returns non-nil only when the *active* session itself just
    /// changed (any path -- click, keyboard shortcut, or elsewhere) and the new one still
    /// exists in `sessions`; a snapshot refresh where the active session didn't change
    /// returns nil, so a deliberate arrow-key selection of a different row survives it.
    public static func followCurrentSessionID(
        previousCurrentSessionID: String?,
        currentSessionID: String?,
        sessions: [TrackerSession]
    ) -> String? {
        guard currentSessionID != previousCurrentSessionID,
              let currentSessionID,
              sessions.contains(where: { $0.id == currentSessionID }) else {
            return nil
        }
        return currentSessionID
    }

    public static func nextSelectionID(
        currentID: String?,
        sessions: [TrackerSession],
        delta: Int
    ) -> String? {
        RepoListSelection.nextSelectionID(
            currentID: currentID,
            ids: sessions.map(\.id),
            delta: delta
        )
    }

    public static func nextNeedsInputID(
        currentID: String?,
        sessions: [TrackerSession]
    ) -> String? {
        guard !sessions.isEmpty else {
            return nil
        }
        let currentIndex = currentID.flatMap { id in sessions.firstIndex { $0.id == id } } ?? -1
        for offset in 1...sessions.count {
            let index = RepoListSelection.wrapped(currentIndex + offset, count: sessions.count)
            if TrackerStatusClassifier.classify(sessions[index]).kind == .needsInput {
                return sessions[index].id
            }
        }
        return nil
    }

    public static func nextActiveAfterDeleteID(
        deleted: TrackerSession,
        sessions: [TrackerSession]
    ) -> String? {
        nextAfterDeleteTarget(deleted: deleted, sessions: sessions)?.sessionID
    }

    public static func switchBeforeDeleteID(
        deleted: TrackerSession,
        sessions: [TrackerSession],
        currentTerminalSessionID: String?
    ) -> String? {
        switchBeforeDeleteTarget(
            deleted: deleted,
            sessions: sessions,
            currentTerminalSessionID: currentTerminalSessionID
        )?.sessionID
    }

    public static func switchBeforeDeleteTarget(
        deleted: TrackerSession,
        sessions: [TrackerSession],
        currentTerminalSessionID: String?
    ) -> TrackerDeleteRecoveryTarget? {
        guard deleteAffectsSessionID(
            deleted: deleted,
            sessions: sessions,
            sessionID: currentTerminalSessionID
        ) else {
            return nil
        }
        return nextAfterDeleteTarget(deleted: deleted, sessions: sessions)
    }

    public static func deleteAffectsSessionID(
        deleted: TrackerSession,
        sessions: [TrackerSession],
        sessionID: String?
    ) -> Bool {
        let currentID = cleanID(sessionID ?? "")
        guard !currentID.isEmpty else {
            return false
        }
        return affectedDeleteIDs(deleted: deleted, sessions: sessions).contains(currentID)
    }

    private static func normalizedRole(_ role: String) -> String {
        role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizedLifecycle(_ lifecycle: String) -> String {
        lifecycle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func nextAfterDeleteTarget(
        deleted: TrackerSession,
        sessions: [TrackerSession]
    ) -> TrackerDeleteRecoveryTarget? {
        guard !sessions.isEmpty else {
            return nil
        }

        let deletedID = cleanID(deleted.id)
        let deletedIDs = affectedDeleteIDs(deleted: deleted, sessions: sessions)
        // Never a worker: attaching one switches a headless worker to its TUI, and the stopped pass would Continue a stopped one.
        let orderedSessions = sessionsOrderedForDeleteRecovery(deletedID: deletedID, sessions: sessions)
            .filter { normalizedRole($0.role) != "worker" }

        func isUnaffected(_ session: TrackerSession) -> Bool {
            !deletedIDs.contains(cleanID(session.id))
        }

        for session in orderedSessions
        where normalizedLifecycle(session.lifecycle) == "active" && isUnaffected(session) {
            return TrackerDeleteRecoveryTarget(sessionID: session.id, intent: .switchSession)
        }
        for session in orderedSessions
        where isStoppedLifecycle(session.lifecycle) && isUnaffected(session) {
            return TrackerDeleteRecoveryTarget(sessionID: session.id, intent: .continueSession)
        }
        return nil
    }

    private static func sessionsOrderedForDeleteRecovery(
        deletedID: String,
        sessions: [TrackerSession]
    ) -> [TrackerSession] {
        guard let index = sessions.firstIndex(where: { cleanID($0.id) == deletedID }) else {
            return sessions
        }

        var ordered: [TrackerSession] = []
        if index > 0 {
            ordered.append(contentsOf: sessions[..<index].reversed())
        }
        if index + 1 < sessions.count {
            ordered.append(contentsOf: sessions[(index + 1)...])
        }
        return ordered
    }

    private static func isStoppedLifecycle(_ lifecycle: String) -> Bool {
        let value = normalizedLifecycle(lifecycle)
        return value == "stopped" || value == "exited"
    }

    private static func affectedDeleteIDs(
        deleted: TrackerSession,
        sessions: [TrackerSession]
    ) -> Set<String> {
        let deletedID = cleanID(deleted.id)
        var ids = Set([deletedID])
        if normalizedRole(deleted.role) == "master" {
            for session in sessions
            where normalizedRole(session.role) == "worker"
                && cleanID(session.parentID) == deletedID {
                ids.insert(cleanID(session.id))
            }
        }
        return ids
    }

    private static func cleanID(_ id: String) -> String {
        id.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum RepoListSelection {
    public static func validSelectionID(currentID: String?, ids: [String]) -> String? {
        guard !ids.isEmpty else {
            return nil
        }
        if let currentID, ids.contains(currentID) {
            return currentID
        }
        return ids.first
    }

    public static func nextSelectionID(currentID: String?, ids: [String], delta: Int) -> String? {
        guard !ids.isEmpty else {
            return nil
        }
        guard delta != 0 else {
            return validSelectionID(currentID: currentID, ids: ids)
        }

        let currentIndex = currentID.flatMap { ids.firstIndex(of: $0) }
        let baseIndex = currentIndex ?? (delta > 0 ? -1 : 0)
        return ids[wrapped(baseIndex + delta, count: ids.count)]
    }

    public static func wrapped(_ index: Int, count: Int) -> Int {
        ((index % count) + count) % count
    }
}
