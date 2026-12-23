import Foundation

/// One project row of the Battle Report's sidebar: a listed project, its colour (a display colour's name) and the live masters it holds.
public struct DashboardProjectRow: Equatable, Identifiable {
    public let id: String
    public let name: String
    public let color: String
    /// Masters in this project that are not stopped. Workers and shells are not counted.
    public let masterCount: Int

    public init(id: String, name: String, color: String, masterCount: Int) {
        self.id = id
        self.name = name
        self.color = color
        self.masterCount = masterCount
    }
}

/// One Attention row: a `NeedsYouItem` with what the row draws of its master (title and class portrait). Only what the row shows is kept, so
/// a master's other changes (its narration, its clock) leave the sidebar as it was.
public struct DashboardAttentionRow: Equatable, Identifiable {
    public let item: NeedsYouItem
    public let title: String
    public let portrait: SessionPortrait?

    public var id: String { item.sessionID }

    /// The bracketed tag under the title, without the brackets: the item's main reason (a blocked master that is also low shows Blocked).
    public var tag: String { item.kind.tag }

    public init(item: NeedsYouItem, title: String, portrait: SessionPortrait?) {
        self.item = item
        self.title = title
        self.portrait = portrait
    }
}

extension NeedsYouItem.Kind {
    /// The state tag's label, as the Battle Report's list writes a state: `Blocked`, `Low Health`.
    public var tag: String {
        switch self {
        case .blocked: return "Blocked"
        case .needsInput: return "Needs Input"
        case .error: return "Error"
        case .lowHealth: return "Low Health"
        }
    }
}

/// One Unrated Quests row: a quest with no size and no type, as the Quest Log lists it (its title is the page's) with its project's colour (a
/// display colour's name, empty for no project or an unlisted one) and its age in the short form (`1w`, `5d`, `3h`).
public struct DashboardQuestRow: Equatable, Identifiable {
    public let id: String
    public let title: String
    public let color: String
    public let age: String

    public init(id: String, title: String, color: String, age: String) {
        self.id = id
        self.title = title
        self.color = color
        self.age = age
    }
}

/// How long ago a quest was created, in one unit as the Battle Report's sidebar shows it: `1w`, `5d`, `3h`, `40m` (under a minute `0m`).
/// A quest with no readable creation time has none.
public enum DashboardQuestAge {
    public static func label(since date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        let days = minutes / (24 * 60)
        if days >= 7 {
            return "\(days / 7)w"
        }
        if days > 0 {
            return "\(days)d"
        }
        if minutes >= 60 {
            return "\(minutes / 60)h"
        }
        return "\(minutes)m"
    }
}

/// A stop of the sidebar's keys: a project's row, a Status row, an Attention row (by the master's id) or an Unrated Quests row (by the quest's id).
public enum DashboardSidebarStop: Hashable, Sendable {
    case project(String)
    case status(DashboardStatusBucket)
    case attention(String)
    case quest(String)
}

/// The Battle Report's left sidebar, as the user sees it: the projects in the order Settings keeps them that have a live master, each with its count, the
/// statuses that have a session with theirs, and the Attention list (`NeedsYou`) and the unrated quests. Pure data, derived on every runtime update and assigned only when it changed.
public struct DashboardSidebar: Equatable {
    public var projects: [DashboardProjectRow]
    /// The Status rows with their counts: only the statuses that have a session.
    public var statuses: [DashboardStatusRow]
    public var attention: [DashboardAttentionRow]
    /// The oldest unrated quests, at most `unratedLimit`.
    public var unrated: [DashboardQuestRow]
    /// How many unrated quests there are in all (the header's count), of which `unrated` shows the oldest.
    public var unratedTotal: Int

    /// The most Unrated Quests rows the sidebar draws.
    public static let unratedLimit = 10

    public init(
        projects: [DashboardProjectRow] = [], statuses: [DashboardStatusRow] = [],
        attention: [DashboardAttentionRow] = [], unrated: [DashboardQuestRow] = [], unratedTotal: Int? = nil
    ) {
        self.projects = projects
        self.statuses = statuses
        self.attention = attention
        self.unrated = unrated
        self.unratedTotal = unratedTotal ?? unrated.count
    }

    /// Whether the Projects section draws at all: with no project holding a session the header and the section are left out (decided 2026-12-14).
    public var showsProjects: Bool { !projects.isEmpty }

    /// Whether the Status section draws at all: with no session in any status the header and the section are left out.
    public var showsStatuses: Bool { !statuses.isEmpty }

    /// Whether the Attention section draws at all: with nothing in it the header and the section are left out (decided 2026-12-11).
    public var showsAttention: Bool { !attention.isEmpty }

    /// Whether the Unrated Quests section draws at all: with no unrated quest the header and the section are left out (decided 2026-12-11).
    public var showsUnrated: Bool { !unrated.isEmpty }

    /// The stops the keys walk, top to bottom: every project, the statuses that have a session, every Attention row, then every Unrated Quests row.
    public var stops: [DashboardSidebarStop] {
        projects.map { .project($0.id) } + statuses.map { .status($0.bucket) } + attention.map { .attention($0.id) } + unrated.map { .quest($0.id) }
    }

    /// `projects` is the listed projects in the user's order (a hidden one is not in it); one with no live master is left out. `needsYou` is `NeedsYou.items` for `sessions`.
    /// `statusCounts` are the page's sessions per status bucket (`DashboardPage.statusCounts` under the project filter).
    /// `quests` are all the quests; the unrated ones (no size and no type) follow `projectFilter` (a set of project ids, empty for none) as the list does, oldest first.
    public static func make(
        projects: [TrackerProject], sessions: [TrackerSession], needsYou: [NeedsYouItem],
        quests: [QuestItem] = [], projectFilter: Set<String> = [], statusCounts: [DashboardStatusBucket: Int] = [:], now: Date = Date()
    ) -> DashboardSidebar {
        var counts: [String: Int] = [:]
        var byID: [String: TrackerSession] = [:]
        for session in sessions {
            byID[session.id] = session
            guard SessionRoleKind(role: session.role) == .master, !session.repoIdentity.isEmpty,
                  TrackerStatusClassifier.classify(session).kind != .stopped else {
                continue
            }
            counts[session.repoIdentity, default: 0] += 1
        }
        let rows = projects.compactMap { project in
            counts[project.id].map { DashboardProjectRow(id: project.id, name: project.name, color: project.color, masterCount: $0) }
        }
        let attention = needsYou.compactMap { item -> DashboardAttentionRow? in
            guard let session = byID[item.sessionID] else {
                return nil
            }
            return DashboardAttentionRow(
                item: item, title: session.title.isEmpty ? session.id : session.title, portrait: SessionPortrait(session: session)
            )
        }
        let colors = Dictionary(projects.map { ($0.id, $0.color) }, uniquingKeysWith: { first, _ in first })
        let unrated = quests
            .filter { $0.size.isEmpty && $0.types.isEmpty && (projectFilter.isEmpty || QuestDisplayState.projectKey(of: $0).map(projectFilter.contains) == true) }
            .sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt }
        let questRows = unrated.prefix(unratedLimit).map { quest in
            DashboardQuestRow(
                id: quest.id, title: QuestLogPage(quest: quest, project: "").title,
                color: QuestDisplayState.projectKey(of: quest).flatMap { colors[$0] } ?? "",
                age: TrackerSession.parseInstant(quest.createdAt).map { DashboardQuestAge.label(since: $0, now: now) } ?? ""
            )
        }
        return DashboardSidebar(projects: rows, statuses: DashboardStatusRow.rows(counts: statusCounts), attention: attention, unrated: questRows, unratedTotal: unrated.count)
    }
}

/// Whether the user wants the Battle Report's sidebar, kept across launches. The choice is app-wide, like the cards' form (`DashboardCardFormPreference`). Wanted until
/// the user hides it. The key stores "hidden", so an unset key reads as wanted.
public enum DashboardSidebarPreference {
    public static let hiddenKey = "Questmaster.DashboardSidebarHidden"

    /// Whether the sidebar is wanted.
    public static func load(in defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: hiddenKey)
    }

    public static func save(_ wanted: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(!wanted, forKey: hiddenKey)
    }
}

/// When a wanted sidebar shows. The page's width decides, in one place: below `minPageWidth` the list would be left narrower than its rows with
/// need with the pull request column dropped (`DashboardPageGeometry.minListWidth`), so the sidebar hides and its keys step aside (`DashboardStore.setSidebarShown`).
public enum DashboardSidebarVisibility {
    /// The page's width from which the sidebar shows: the sidebar, the list at its minimum and the detail pane, with the page's insets and
    /// gaps, fit.
    public static var minPageWidth: Double { DashboardPageGeometry.minPageWidthWithSidebar }

    /// With the right column closed the list has its room, so the sidebar shows from a narrower page.
    public static func minPageWidth(columnShown: Bool) -> Double { DashboardPageGeometry.minPageWidthWithSidebar(columnShown: columnShown) }

    public static func shows(pageWidth: Double, columnShown: Bool = true) -> Bool {
        pageWidth >= minPageWidth(columnShown: columnShown)
    }
}
