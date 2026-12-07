import Foundation

/// One row of the Projects list: a project, or a folder that holds sessions but belongs to no project. The projects come
/// first, then the folders, and the highlight moves through them as one list.
public enum ProjectListEntry: Equatable, Identifiable {
    case project(TrackerProject)
    case folder(TrackerUnlistedFolder)

    public var id: String {
        switch self {
        case .project(let project):
            return "project:" + project.id
        case .folder(let folder):
            return "folder:" + folder.path
        }
    }

    /// The rows in the order the highlight moves through them. Arranging passes no folders: they sit outside the order.
    public static func list(projects: [TrackerProject], folders: [TrackerUnlistedFolder]) -> [ProjectListEntry] {
        projects.map(ProjectListEntry.project) + folders.map(ProjectListEntry.folder)
    }

    /// The index of a project's row in `entries`, or nil when no row lists that project. A folder never matches.
    public static func index(ofProject projectID: String, in entries: [ProjectListEntry]) -> Int? {
        entries.firstIndex { entry in
            if case .project(let project) = entry {
                return project.id == projectID
            }
            return false
        }
    }

    /// What the add key opens from this row: Add Project with the folder's path filled in, or blank on a project.
    public var addDraft: ProjectEditDraft {
        switch self {
        case .project:
            return .adding()
        case .folder(let folder):
            return .adding(folder: folder)
        }
    }
}

extension TrackerUnlistedFolder {
    /// The session count as a folder row shows it.
    public var sessionLabel: String {
        sessionCount == 1 ? "1 session" : "\(sessionCount) sessions"
    }
}

/// The meta text at a project row's right end: what waits on its instructions, its session count and whether it has instructions.
/// "unsaved instructions · 1 session", "6 sessions · instructions", "—" for a project with nothing to say.
public enum ProjectRowMeta {
    public static func text(sessionCount: Int, hasInstructions: Bool, hasDraft: Bool) -> String {
        var parts: [String] = []
        if hasDraft {
            parts.append(InstructionsDrafts.projectRowLabel)
        }
        if sessionCount > 0 {
            parts.append(sessionCount == 1 ? "1 session" : "\(sessionCount) sessions")
        }
        if hasInstructions, !hasDraft {
            parts.append("instructions")
        }
        return parts.isEmpty ? "\u{2014}" : parts.joined(separator: " \u{00B7} ")
    }

    /// The sessions each project holds, by project ID, from the tracker's session rows.
    public static func sessionCounts(in repos: [TrackerRepo]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for session in repos.flatMap(\.sessions) where !session.repoIdentity.isEmpty {
            counts[session.repoIdentity, default: 0] += 1
        }
        return counts
    }
}
