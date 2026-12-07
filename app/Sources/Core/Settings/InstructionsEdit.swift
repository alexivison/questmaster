import Foundation

/// Whether Settings can open instructions now. They open in an editor window of the attached Questmaster session, a master, a
/// worker or a plain shell, in any project: the window edits the slot the scope and audience name.
public enum InstructionsEditAvailability: Equatable {
    case available(InstructionsEditTarget)
    case unavailable(InstructionsEditBlock)

    public var isAvailable: Bool {
        if case .available = self {
            return true
        }
        return false
    }
}

/// The scope and the attached session the request names. `projectID` is nil for the general instructions.
public struct InstructionsEditTarget: Equatable {
    public let projectID: String?
    public let sessionID: String

    public init(projectID: String?, sessionID: String) {
        self.projectID = projectID
        self.sessionID = sessionID
    }
}

/// Why the instructions can't be opened yet. The first that applies is the one given, in this order.
public enum InstructionsEditBlock: Equatable {
    /// A project scope names no project, as when the page's project is no longer listed.
    case noProject
    /// No Questmaster session is attached: none, one the tracker doesn't list, or a tmux or orphan pane, which Questmaster
    /// doesn't manage.
    case noAttachedSession
}

public enum InstructionsEdit {
    /// The availability for a scope and the attached session. The session can be any Questmaster session the tracker lists, in
    /// any project or none. The tracker's `role` marks them: a master, a worker or a plain shell. A tmux or orphan pane is not
    /// one.
    public static func availability(
        scope: InstructionsScope,
        attachedSessionID: String?,
        sessions: [TrackerSession]
    ) -> InstructionsEditAvailability {
        var projectID: String?
        if case .project(let raw) = scope {
            guard let clean = clean(raw) else {
                return .unavailable(.noProject)
            }
            projectID = clean
        }
        guard let sessionID = clean(attachedSessionID),
              let session = sessions.first(where: { $0.id == sessionID }),
              ["master", "worker", "shell"].contains(session.role)
        else {
            return .unavailable(.noAttachedSession)
        }
        return .available(InstructionsEditTarget(projectID: projectID, sessionID: sessionID))
    }

    private static func clean(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}
