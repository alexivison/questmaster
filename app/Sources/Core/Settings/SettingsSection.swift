import Foundation

/// A page the Settings sidebar can show, or a page under one of its entries. A project's detail page sits under Projects: the
/// sidebar lists no projects, and Projects stays selected while a project's page is open.
public enum SettingsSection: Hashable {
    case agents
    case projects
    /// A project's detail page, by its project ID.
    case project(String)
    case instructions
    case display
    case tmux
    case daemon

    /// The sidebar entry this page sits under: a project's page is under Projects, and every other page is its own entry.
    public var sidebarPage: SettingsSection {
        if case .project = self {
            return .projects
        }
        return self
    }

    /// The page Esc returns to from a page that holds no field, search or arrange. A project's page returns to Projects; a
    /// top-level page has none, and Esc closes Settings.
    public var parentPage: SettingsSection? {
        if case .project = self {
            return .projects
        }
        return nil
    }
}

/// A titled run of sidebar entries.
public struct SettingsSidebarGroup: Equatable {
    public let title: String
    public let pages: [SettingsSection]
}

/// The sidebar's entries in order, and the keys that step through them.
public enum SettingsSidebar {
    /// The sidebar's groups, top to bottom. A new page joins a group.
    public static let groups: [SettingsSidebarGroup] = [
        SettingsSidebarGroup(title: "Sessions", pages: [.agents, .instructions]),
        SettingsSidebarGroup(title: "Workspace", pages: [.projects]),
        SettingsSidebarGroup(title: "Appearance", pages: [.display]),
        SettingsSidebarGroup(title: "System", pages: [.tmux, .daemon]),
    ]

    /// Every sidebar entry in order, the groups' pages end to end. Projects lists the projects, and each project's page opens
    /// from it.
    public static let pages: [SettingsSection] = groups.flatMap(\.pages)

    /// The entry `delta` steps from `section`, wrapping at either end. A project's page steps from Projects, the entry it sits
    /// under.
    public static func step(from section: SettingsSection, by delta: Int) -> SettingsSection {
        let index = pages.firstIndex(of: section.sidebarPage) ?? 0
        return pages[((index + delta) % pages.count + pages.count) % pages.count]
    }
}

/// The focus stops on a project's page, top to bottom: the order j and k move through them. A page opens on its name. The
/// instructions row, the project's one slot, holds a stop on its field or one of its buttons (h and l switch). Return on
/// `delete` asks to delete the project, and the confirmation it opens names it.
public enum ProjectPageStop: Hashable {
    case name
    case color
    case instructions(InstructionsStop)
    case delete

    /// The stop a page opens on.
    public static var first: ProjectPageStop {
        .name
    }

    /// The stop `delta` steps away, wrapping at either end. Landing on the instructions row keeps the part when the row has
    /// it, else its field. `parts` gives the row's current parts.
    public func moved(by delta: Int, parts: (InstructionsAudience) -> [InstructionsPart]) -> ProjectPageStop {
        let stops = Self.order
        let index = stops.firstIndex { $0.position == position } ?? 0
        let next = stops[((index + delta) % stops.count + stops.count) % stops.count]
        guard case .instructions(let landing) = next else {
            return next
        }
        if case .instructions(let current) = self {
            return .instructions(InstructionsStop(audience: landing.audience, part: current.part).resolved(parts: parts(landing.audience)))
        }
        return next
    }

    /// The stop with its part reduced to its row, so equal rows compare equal whichever part holds the keys.
    private var position: ProjectPageStop {
        if case .instructions(let stop) = self {
            return .instructions(InstructionsStop(audience: stop.audience))
        }
        return self
    }

    private static let order: [ProjectPageStop] =
        [.name, .color, .instructions(InstructionsStop(audience: .shared)), .delete]
}
