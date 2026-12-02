import Foundation

/// Whether Settings can open a project's memory note now. The note opens in an editor window of a managed session (a
/// master or a worker) in that project, so the attached session has to be one.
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
    /// The order is being arranged, so the page's projects are in flux.
    case arranging
    /// The highlight is on a folder, or the list is empty.
    case noProject
    /// No managed session is attached: none, a plain shell, or one the tracker doesn't list.
    case noManagedSession
    /// The attached managed session is in another project, or in none.
    case otherProject
}

public enum ProjectMemoryEdit {
    /// The availability for the highlighted project and the attached session. The tracker's `role` marks the managed
    /// sessions; a plain shell, or a tmux or orphan pane, is not one. A session's `repoIdentity` is its project's ID,
    /// the ID the backend checks the session against.
    public static func availability(
        projectID: String?,
        isArranging: Bool,
        attachedSessionID: String?,
        sessions: [TrackerSession]
    ) -> ProjectMemoryEditAvailability {
        guard !isArranging else {
            return .unavailable(.arranging)
        }
        guard let projectID = clean(projectID) else {
            return .unavailable(.noProject)
        }
        guard let sessionID = cleanSessionID(attachedSessionID),
              let session = sessions.first(where: { $0.id == sessionID }),
              session.role == "master" || session.role == "worker"
        else {
            return .unavailable(.noManagedSession)
        }
        guard session.repoIdentity == projectID else {
            return .unavailable(.otherProject)
        }
        return .available(ProjectMemoryEditTarget(projectID: projectID, sessionID: sessionID))
    }

    private static func clean(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}
