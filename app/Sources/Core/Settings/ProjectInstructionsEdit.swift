import Foundation

/// Whether Settings can open a project's instructions now. The instructions open in an editor window of the attached Questmaster
/// session, a master, a worker or a plain shell, in any project: the window edits the selected project's shared instructions.
public enum ProjectInstructionsEditAvailability: Equatable {
    case available(ProjectInstructionsEditTarget)
    case unavailable(ProjectInstructionsEditBlock)

    public var isAvailable: Bool {
        if case .available = self {
            return true
        }
        return false
    }
}

/// The project and the attached session the request names.
public struct ProjectInstructionsEditTarget: Equatable {
    public let projectID: String
    public let sessionID: String

    public init(projectID: String, sessionID: String) {
        self.projectID = projectID
        self.sessionID = sessionID
    }
}

/// Why the instructions can't be opened yet. The first that applies is the one given, in this order.
public enum ProjectInstructionsEditBlock: Equatable {
    /// No project is given, as when the page's project is no longer listed.
    case noProject
    /// No Questmaster session is attached: none, one the tracker doesn't list, or a tmux or orphan pane, which Questmaster
    /// doesn't manage.
    case noAttachedSession
}

public enum ProjectInstructionsEdit {
    /// The availability for a project and the attached session. The session can be any Questmaster session the tracker
    /// lists, in any project or none. The tracker's `role` marks them: a master, a worker or a plain shell. A tmux or orphan
    /// pane is not one.
    public static func availability(
        projectID: String?,
        attachedSessionID: String?,
        sessions: [TrackerSession]
    ) -> ProjectInstructionsEditAvailability {
        guard let projectID = clean(projectID) else {
            return .unavailable(.noProject)
        }
        guard let sessionID = cleanSessionID(attachedSessionID),
              let session = sessions.first(where: { $0.id == sessionID }),
              ["master", "worker", "shell"].contains(session.role)
        else {
            return .unavailable(.noAttachedSession)
        }
        return .available(ProjectInstructionsEditTarget(projectID: projectID, sessionID: sessionID))
    }

    private static func clean(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}
