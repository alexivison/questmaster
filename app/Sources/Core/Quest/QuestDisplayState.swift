import Foundation

/// The Quest Log's list filter: the text, and the type and size tags it keeps. Within a group any selected tag
/// matches (OR); the text and each group must match (AND).
public struct QuestListFilter: Equatable {
    public var text: String
    public var types: Set<String>
    public var sizes: Set<String>

    public init(text: String = "", types: Set<String> = [], sizes: Set<String> = []) {
        self.text = text
        self.types = types
        self.sizes = sizes
    }

    public func matches(_ quest: QuestItem) -> Bool {
        let matchesText = FuzzySearch(text).matches(quest.content)
        let matchesType = types.isEmpty || quest.types.contains(where: types.contains)
        let matchesSize = sizes.isEmpty || sizes.contains(quest.size)
        return matchesText && matchesType && matchesSize
    }
}

/// A project in the Quest Log's sidebar: one per project that has quests. Its ID is the project ID.
public struct QuestLogProject: Equatable, Identifiable {
    public let id: String
    public let name: String
    /// The project's display colour name, "" for none.
    public let color: String
    public let questCount: Int

    public init(id: String, name: String, color: String, questCount: Int) {
        self.id = id
        self.name = name
        self.color = color
        self.questCount = questCount
    }
}

public enum QuestDisplayState {
    /// One row per project that has quests, in the user's project order, counting all its quests. Quests without a
    /// project have no row.
    public static func projectRows(quests: [QuestItem], repos: [TrackerRepo], projects: [TrackerProject]) -> [QuestLogProject] {
        let colors = projectColors(repos: repos, projects: projects)
        let counts = Dictionary(quests.compactMap(projectKey(of:)).map { ($0, 1) }, uniquingKeysWith: +)
        let rows = projectTitles(quests: quests, repos: repos, projects: projects).map {
            QuestLogProject(id: $0.key, name: $0.value, color: colors[$0.key] ?? "", questCount: counts[$0.key] ?? 0)
        }
        return ProjectOrder(projects: projects).sorted(rows, id: \.id, title: \.name)
    }

    /// Each project's display colour by ID: the project's own when the snapshot lists it, else its repo's.
    public static func projectColors(repos: [TrackerRepo], projects: [TrackerProject]) -> [String: String] {
        var colors = Dictionary(uniqueKeysWithValues: repos.map { ($0.id, $0.color) })
        for project in projects {
            colors[project.id] = project.color
        }
        return colors
    }

    /// The name each project with quests shows, keyed by project ID. Quests without a project are left out.
    public static func projectTitles(quests: [QuestItem], repos: [TrackerRepo], projects: [TrackerProject]) -> [String: String] {
        let repoByID = Dictionary(uniqueKeysWithValues: repos.map { ($0.id, $0) })
        let order = ProjectOrder(projects: projects)
        var titles: [String: String] = [:]
        for quest in quests {
            guard let projectID = projectKey(of: quest), titles[projectID] == nil else {
                continue
            }
            titles[projectID] = sectionTitle(repoByID[projectID], order.project(for: projectID), quest)
        }
        return titles
    }

    /// The chips a quest's row shows: its size, then its types in `QuestTagType` order. Tags outside those sets show nothing.
    public static func tagChipNames(for quest: QuestItem) -> [String] {
        let size = QuestSize(rawValue: quest.size).map { [$0.rawValue] } ?? []
        let types = QuestTagType.allCases.filter { quest.types.contains($0.rawValue) }.map(\.displayName)
        return size + types
    }

    /// The quests the list shows: those in the selected project (nil for every quest) that pass the filter, newest created first.
    public static func visibleQuests(quests: [QuestItem], filter: QuestListFilter, projectID: String?) -> [QuestItem] {
        quests
            .filter { quest in
                (projectID == nil || projectKey(of: quest) == projectID) && filter.matches(quest)
            }
            .sorted(by: isNewerFirst)
    }

    /// The quest the selection should move to when `current` leaves the list: the nearest one above it that is still
    /// listed, else the first quest.
    public static func recoveredSelection(
        current id: String?,
        in quests: [QuestItem],
        previouslyDisplayedQuests: [QuestItem] = []
    ) -> String? {
        guard !quests.isEmpty else {
            return nil
        }
        if let id, quests.contains(where: { $0.id == id }) {
            return id
        }
        let visibleIDs = Set(quests.map(\.id))
        if let id,
           let index = previouslyDisplayedQuests.firstIndex(where: { $0.id == id }),
           let previous = previouslyDisplayedQuests[..<index].last(where: { quest in
               visibleIDs.contains(quest.id)
           }) {
            return previous.id
        }
        return quests[0].id
    }

    public static func movedSelection(current id: String?, delta: Int, in quests: [QuestItem]) -> String? {
        guard !quests.isEmpty else {
            return nil
        }
        let currentIndex = id.flatMap { current in quests.firstIndex { $0.id == current } } ?? 0
        return quests[wrappedToEnds(currentIndex + delta, count: quests.count)].id
    }

    /// The first (`atStart`) or last quest, for the `gg`/`G` jump shortcuts.
    public static func edgeSelection(atStart: Bool, in quests: [QuestItem]) -> String? {
        atStart ? quests.first?.id : quests.last?.id
    }

    /// Newest created first, so editing a quest doesn't move it; ties by id.
    private static func isNewerFirst(_ lhs: QuestItem, _ rhs: QuestItem) -> Bool {
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt > rhs.createdAt
        }
        return lhs.id < rhs.id
    }

    /// The quest's project ID, nil when it has none.
    static func projectKey(of quest: QuestItem) -> String? {
        trimmedOrNil(quest.projectID)
    }

    private static func title(for quest: QuestItem) -> String {
        trimmedOrNil(quest.projectName) ?? trimmedOrNil(quest.projectPath).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Unknown Project"
    }

    /// The project's effective name when the snapshot lists the project, then the repo's, then what the quest stored.
    private static func sectionTitle(_ repo: TrackerRepo?, _ project: TrackerProject?, _ quest: QuestItem) -> String {
        if let project {
            return trimmedOrNil(project.name) ?? project.id
        }
        if let repo {
            return trimmedOrNil(repo.name) ?? repo.id
        }
        return title(for: quest)
    }
}
