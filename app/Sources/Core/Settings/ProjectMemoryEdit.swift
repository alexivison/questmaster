import Foundation

/// Whether Settings can open a project's memory note now. The note opens in an editor window of the attached Questmaster
/// session, a master, a worker or a plain shell, in any project: the window edits the selected project's note.
public enum ProjectMemoryEditAvailability: Equatable {
    case available(ProjectMemoryEditTarget)
    case unavailable(ProjectMemoryEditBlock)

    public var isAvailable: Bool {
        if case .available = self {
            return true
        }
        return false
    }
}

/// The project and the attached session the request names.
public struct ProjectMemoryEditTarget: Equatable {
    public let projectID: String
    public let sessionID: String

    public init(projectID: String, sessionID: String) {
        self.projectID = projectID
        self.sessionID = sessionID
    }
}

/// Why the note can't be opened yet. The first that applies is the one given, in this order.
public enum ProjectMemoryEditBlock: Equatable {
    /// No project is given, as when the page's project is no longer listed.
    case noProject
    /// No Questmaster session is attached: none, one the tracker doesn't list, or a tmux or orphan pane, which Questmaster
    /// doesn't manage.
    case noAttachedSession
}

public enum ProjectMemoryEdit {
    /// The availability for a project and the attached session. The session can be any Questmaster session the tracker
    /// lists, in any project or none. The tracker's `role` marks them: a master, a worker or a plain shell. A tmux or orphan
    /// pane is not one.
    public static func availability(
        projectID: String?,
        attachedSessionID: String?,
        sessions: [TrackerSession]
    ) -> ProjectMemoryEditAvailability {
        guard let projectID = clean(projectID) else {
            return .unavailable(.noProject)
        }
        guard let sessionID = cleanSessionID(attachedSessionID),
              let session = sessions.first(where: { $0.id == sessionID }),
              ["master", "worker", "shell"].contains(session.role)
        else {
            return .unavailable(.noAttachedSession)
        }
        return .available(ProjectMemoryEditTarget(projectID: projectID, sessionID: sessionID))
    }

    private static func clean(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}
