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
        case .lowHealth: return "Low Health"
        }
    }
}

/// A stop of the sidebar's keys: a project's row or an Attention row (by the master's id).
public enum DashboardSidebarStop: Hashable, Sendable {
    case project(String)
    case attention(String)
}

/// The Battle Report's left sidebar, as the user sees it: the projects in the order Settings keeps them, each with its live masters, and
/// the Attention list (`NeedsYou`). Pure data, derived on every runtime update and assigned only when it changed.
public struct DashboardSidebar: Equatable {
    public var projects: [DashboardProjectRow]
    public var attention: [DashboardAttentionRow]

    public init(projects: [DashboardProjectRow] = [], attention: [DashboardAttentionRow] = []) {
        self.projects = projects
        self.attention = attention
    }

    /// Whether the Attention section draws at all: with nothing in it the header and the section are left out (decided 2026-12-11).
    public var showsAttention: Bool { !attention.isEmpty }

    /// The stops the keys walk, top to bottom: every project, then every Attention row.
    public var stops: [DashboardSidebarStop] {
        projects.map { .project($0.id) } + attention.map { .attention($0.id) }
    }

    /// `projects` is the listed projects in the user's order (a hidden one is not in it); `needsYou` is `NeedsYou.items` for `sessions`.
    public static func make(projects: [TrackerProject], sessions: [TrackerSession], needsYou: [NeedsYouItem]) -> DashboardSidebar {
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
        let rows = projects.map { DashboardProjectRow(id: $0.id, name: $0.name, color: $0.color, masterCount: counts[$0.id] ?? 0) }
        let attention = needsYou.compactMap { item -> DashboardAttentionRow? in
            guard let session = byID[item.sessionID] else {
                return nil
            }
            return DashboardAttentionRow(
                item: item, title: session.title.isEmpty ? session.id : session.title, portrait: SessionPortrait(session: session)
            )
        }
        return DashboardSidebar(projects: rows, attention: attention)
    }
}

/// When the sidebar shows. The page's width decides, in one place: below `minPageWidth` the list would be left narrower than its rows with
/// pull requests need (`DashboardPageGeometry.minListWidth`), so the sidebar hides and its keys step aside (`DashboardStore.setSidebarShown`).
public enum DashboardSidebarVisibility {
    /// The page's width from which the sidebar shows: the sidebar, the list at its minimum and the detail pane, with the page's insets and
    /// gaps, fit.
    public static var minPageWidth: Double { DashboardPageGeometry.minPageWidthWithSidebar }

    public static func shows(pageWidth: Double) -> Bool {
        pageWidth >= minPageWidth
    }
}
