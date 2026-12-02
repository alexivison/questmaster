import Foundation

/// A row the Memory page's keys move through: the global switch, or a project in one of its two lists.
public enum MemoryPageRow: Hashable {
    case globalSwitch
    case project(String)
}

/// The Memory page's two project lists. A project is on the Enabled list unless its own switch is off, and each list keeps
/// the user's order.
public struct MemoryProjectLists: Equatable {
    public let enabled: [TrackerProject]
    public let disabled: [TrackerProject]

    public init(projects: [TrackerProject]) {
        enabled = projects.filter { !$0.memoryDisabled }
        disabled = projects.filter(\.memoryDisabled)
    }

    /// The rows top to bottom, the order the keys move through: the global switch, then the Disabled list, then the Enabled list.
    public var rows: [MemoryPageRow] {
        [.globalSwitch] + disabled.map { .project($0.id) } + enabled.map { .project($0.id) }
    }
}

public enum MemorySettings {
    /// The request the global switch sends from its current state: the feature's opposite.
    public static func globalSwitchRequest(memoryDisabled: Bool) -> ServeMutationRequest {
        ServeMutationRequests.memoryEnable(enabled: memoryDisabled)
    }

    /// The request a project's own switch sends on its page: the project's opposite state.
    public static func projectSwitchRequest(project: TrackerProject) throws -> ServeMutationRequest {
        try ServeMutationRequests.projectMemoryEnable(projectID: project.id, enabled: project.memoryDisabled)
    }

    /// The request that moves a project to the Enabled or Disabled list. Nil when the project is not listed, already on that
    /// list, or the lists are inactive: they are while the global switch is off.
    public static func projectMove(
        projectID: String,
        toEnabled: Bool,
        in projects: [TrackerProject],
        globalDisabled: Bool
    ) throws -> ServeMutationRequest? {
        guard !globalDisabled, let project = projects.first(where: { $0.id == projectID }) else {
            return nil
        }
        let isEnabled = !project.memoryDisabled
        guard isEnabled != toEnabled else {
            return nil
        }
        return try ServeMutationRequests.projectMemoryEnable(projectID: project.id, enabled: toEnabled)
    }

    /// The request Return or Space sends from a row: the global switch flips, or the project moves to the other list.
    public static func toggleRequest(
        on row: MemoryPageRow,
        in projects: [TrackerProject],
        globalDisabled: Bool
    ) throws -> ServeMutationRequest? {
        switch row {
        case .globalSwitch:
            return globalSwitchRequest(memoryDisabled: globalDisabled)
        case .project(let projectID):
            guard let project = projects.first(where: { $0.id == projectID }) else {
                return nil
            }
            return try projectMove(projectID: projectID, toEnabled: project.memoryDisabled, in: projects, globalDisabled: globalDisabled)
        }
    }

    /// The request ← or → sends from a row: a project moves to the list the arrow names. The global switch takes no move.
    public static func moveRequest(
        from row: MemoryPageRow,
        toEnabled: Bool,
        in projects: [TrackerProject],
        globalDisabled: Bool
    ) throws -> ServeMutationRequest? {
        guard case .project(let projectID) = row else {
            return nil
        }
        return try projectMove(projectID: projectID, toEnabled: toEnabled, in: projects, globalDisabled: globalDisabled)
    }
}
