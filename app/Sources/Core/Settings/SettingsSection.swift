import Foundation

/// A page the Settings sidebar can show. Projects lists every project; each project is a page of its own, listed under
/// Projects in the user's order.
public enum SettingsSection: Hashable {
    case modelsAndReasoning
    case projects
    /// A project's detail page, by its project ID.
    case project(String)
    case memory
    case tracker
    case watcher
    case tmux
}

/// The sidebar's pages in order, and the keys that step through them.
public enum SettingsSidebar {
    /// Every page in sidebar order: the sections as they were, with the projects under Projects and Memory after them.
    public static func sections(projectIDs: [String]) -> [SettingsSection] {
        [.modelsAndReasoning, .projects] + projectIDs.map(SettingsSection.project) + [.memory, .tracker, .watcher, .tmux]
    }

    /// The page `delta` steps from `section`, wrapping at either end. A page no longer listed, such as a removed project's,
    /// steps from the first page.
    public static func step(from section: SettingsSection, by delta: Int, projectIDs: [String]) -> SettingsSection {
        let pages = sections(projectIDs: projectIDs)
        let index = pages.firstIndex(of: section) ?? 0
        return pages[((index + delta) % pages.count + pages.count) % pages.count]
    }
}
