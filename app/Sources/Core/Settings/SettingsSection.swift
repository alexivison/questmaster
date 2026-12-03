import Foundation

/// A page the Settings sidebar can show, or a page under one of its entries. A project's detail page sits under Projects: the
/// sidebar lists no projects, and Projects stays selected while a project's page is open.
public enum SettingsSection: Hashable {
    case modelsAndReasoning
    case projects
    /// A project's detail page, by its project ID.
    case project(String)
    case memory
    case tracker
    case watcher
    case tmux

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

/// The sidebar's entries in order, and the keys that step through them.
public enum SettingsSidebar {
    /// Every sidebar entry in order. Projects lists the projects, and each project's page opens from it.
    public static let pages: [SettingsSection] = [.modelsAndReasoning, .projects, .memory, .tracker, .watcher, .tmux]

    /// The entry `delta` steps from `section`, wrapping at either end. A project's page steps from Projects, the entry it sits
    /// under.
    public static func step(from section: SettingsSection, by delta: Int) -> SettingsSection {
        let index = pages.firstIndex(of: section.sidebarPage) ?? 0
        return pages[((index + delta) % pages.count + pages.count) % pages.count]
    }
}

/// The focus stops on a project's page, top to bottom: the order j and k move through them. A page opens on its name. Return on
/// `delete` asks to delete the project, and the confirmation it opens names it.
public enum ProjectPageStop: CaseIterable, Equatable {
    case name
    case color
    case memory
    case editMemory
    case delete

    /// The stop a page opens on.
    public static var first: ProjectPageStop {
        allCases[0]
    }

    /// The stop `delta` steps away, wrapping at either end.
    public func moved(by delta: Int) -> ProjectPageStop {
        let stops = Self.allCases
        let index = stops.firstIndex(of: self) ?? 0
        return stops[((index + delta) % stops.count + stops.count) % stops.count]
    }
}
