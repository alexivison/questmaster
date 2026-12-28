import Foundation

/// A row's context menu: the row's actions, in sections with a divider between them. A menu offers what the keys do to the row under
/// the cursor, so an action a key gains belongs here too. Moves, filters and the keys that only hand the focus on are not the row's.
/// The views draw a menu with `RowMenuItems` and hand the picked action back.
public struct RowMenu<Action: Hashable & Sendable>: Equatable, Sendable {
    public struct Item: Equatable, Identifiable, Sendable {
        public let action: Action
        public let title: String
        public let isDestructive: Bool
        public var id: Action { action }

        public init(_ action: Action, _ title: String, isDestructive: Bool = false) {
            self.action = action
            self.title = title
            self.isDestructive = isDestructive
        }
    }

    /// The sections that have items.
    public let sections: [[Item]]

    public init(_ sections: [[Item]]) {
        self.sections = sections.filter { !$0.isEmpty }
    }

    public var actions: [Action] { sections.flatMap { $0.map(\.action) } }
}

// MARK: - Sessions

/// What a session's menu does, on the tracker, the shell rows, the Worker Log's tabs and the Battle Report's rows.
public enum SessionMenuAction: Hashable, Sendable {
    /// Return, and a click where a click opens.
    case open
    /// One of the session keys (`e`, `E`, `y`, `d`).
    case run(WorkerLogSessionAction)
}

extension RowMenu where Action == SessionMenuAction {
    /// `editsRepo` is false for a session outside any repo, which has none to edit, and where the surface has no `E`.
    public static func session(editsRepo: Bool) -> RowMenu {
        RowMenu([
            [Item(.open, "Open Session")],
            [Item(.run(.edit), "Edit Session…")] + (editsRepo ? [Item(.run(.editRepo), "Edit Repo…")] : []),
            [Item(.run(.copyID), "Copy Session ID")],
            [Item(.run(.delete), "Delete Session…", isDestructive: true)],
        ])
    }
}

/// What a Battle Report row's menu does: the session's own actions, and the page's (`DashboardStore.runRowMenu`).
public enum DashboardRowMenuAction: Hashable, Sendable {
    case session(SessionMenuAction)
    /// `i`: the message field takes the keys, for this session. Unlike `i` it opens the detail pane when that is not on screen.
    case message
    /// `c`: collapses or expands the card the row is on.
    case toggleCard
    /// `s`, and with `includeWorkers` `S`.
    case pause(includeWorkers: Bool)
}

extension RowMenu where Action == DashboardRowMenuAction {
    /// `pause` is what the row can pause now: an item with no running turn to stop is left out.
    public static func dashboardRow(editsRepo: Bool, cardForm: DashboardCardForm, pause: DashboardPauseOptions) -> RowMenu {
        var sections = RowMenu<SessionMenuAction>.session(editsRepo: editsRepo).sections.map { section in
            section.map { Item(.session($0.action), $0.title, isDestructive: $0.isDestructive) }
        }
        sections[0].append(Item(.message, "Message Session"))
        sections.insert([Item(.toggleCard, cardForm.isCollapsed ? "Expand Card" : "Collapse Card")], at: sections.count - 1)
        var pauses: [Item] = []
        if pause.session {
            pauses.append(Item(.pause(includeWorkers: false), "Pause Session"))
        }
        if pause.group && pause.hasWorkers {
            pauses.append(Item(.pause(includeWorkers: true), "Pause Session And Workers"))
        }
        sections.insert(pauses, at: 1)
        return RowMenu(sections)
    }
}

// MARK: - Pull requests

/// What a pull request's menu does, on the Watcher's rows, the Battle Report pane's and a card's lines.
public enum PullRequestMenuAction: Hashable, Sendable {
    case open, openDiff, copyID, copyURL, refresh

    /// The Watcher key's command, for its cursor row.
    public var command: PullRequestCommand {
        switch self {
        case .open: .open
        case .openDiff: .openDiff
        case .copyID: .copyID
        case .copyURL: .copyURL
        case .refresh: .refresh
        }
    }

    /// What the action runs for the pull request `key` with page `url`, off the Watcher. Nothing when it needs a page the pull request
    /// has none of, and nothing for a refresh, which is the Watcher's own.
    public func effect(key: String, url: URL?) -> PullRequestEffect? {
        switch self {
        case .open: url.map(PullRequestEffect.open)
        case .openDiff: url.map { .openDiff(key: key, url: $0) }
        case .copyID: .copy(key)
        case .copyURL: url.map { .copy($0.absoluteString) }
        case .refresh: nil
        }
    }
}

extension RowMenu where Action == PullRequestMenuAction {
    /// `hasPage` is false for a pull request with no usable URL: only its ID is left. `refreshes` is the Watcher, whose `r` loads every row again.
    public static func pullRequest(hasPage: Bool, refreshes: Bool = false) -> RowMenu {
        RowMenu([
            hasPage ? [Item(.open, "Open in Browser"), Item(.openDiff, "Open Diff")] : [],
            [Item(.copyID, "Copy Pull Request ID")] + (hasPage ? [Item(.copyURL, "Copy URL")] : []),
            refreshes ? [Item(.refresh, "Refresh Pull Requests")] : [],
        ])
    }
}

// MARK: - Artifacts

/// What an artifact's menu does, in the Artifacts dock and on the Battle Report.
public enum ArtifactMenuAction: Hashable, Sendable {
    case open, openExternal, copyID, copyPath, toggleMark, delete
}

extension RowMenu where Action == ArtifactMenuAction {
    /// The Battle Report's rows, which its keys neither mark nor delete.
    public static func artifact() -> RowMenu {
        RowMenu([openArtifact, copyArtifact(count: 1)])
    }

    /// The dock's rows. `count` is how many artifacts copy and delete act on (`RowMenuTargets`), which their titles say.
    public static func dockArtifact(isMarked: Bool, count: Int) -> RowMenu {
        RowMenu([
            openArtifact,
            copyArtifact(count: count),
            [Item(.toggleMark, isMarked ? "Deselect" : "Select")],
            [Item(.delete, count > 1 ? "Delete \(count) Artifacts…" : "Delete Artifact…", isDestructive: true)],
        ])
    }

    private static var openArtifact: [Item] { [Item(.open, "Open Artifact"), Item(.openExternal, "Open Externally")] }

    private static func copyArtifact(count: Int) -> [Item] {
        count > 1
            ? [Item(.copyID, "Copy \(count) Artifact IDs"), Item(.copyPath, "Copy \(count) Paths")]
            : [Item(.copyID, "Copy Artifact ID"), Item(.copyPath, "Copy Path")]
    }
}

// MARK: - Quests

/// What a quest row's menu does in the Quest Log (`QuestLogStore.runMenu`).
public enum QuestMenuAction: Hashable, Sendable {
    case start, edit, copyID, toggleMark, delete
}

extension RowMenu where Action == QuestMenuAction {
    /// `count` is how many quests the menu acts on (`RowMenuTargets`), which the titles say. Edit is always the row's own quest.
    public static func quest(isMarked: Bool, count: Int) -> RowMenu {
        let many = count > 1
        return RowMenu([
            [Item(.start, many ? "Send Forth \(count) Quests…" : "Send Forth…"), Item(.edit, "Edit Quest…")],
            [Item(.copyID, many ? "Copy \(count) Quest IDs" : "Copy Quest ID")],
            [Item(.toggleMark, isMarked ? "Deselect" : "Select")],
            [Item(.delete, many ? "Abandon \(count) Quests…" : "Abandon Quest…", isDestructive: true)],
        ])
    }
}

/// What the menu of a file on the quest's page does.
public enum QuestAttachmentMenuAction: Hashable, Sendable {
    case open, remove
}

extension RowMenu where Action == QuestAttachmentMenuAction {
    public static var questAttachment: RowMenu {
        RowMenu([[Item(.open, "Open Attachment")], [Item(.remove, "Remove Attachment…", isDestructive: true)]])
    }
}

// MARK: - Marks

/// The rows a menu acts on in a list with marks: every marked row when the menu's own is one of them, else the menu's row alone.
/// The keys act on the marked rows wherever the cursor is; a menu opened on a row outside them names that row.
public enum RowMenuTargets {
    public static func ids(for id: String, marked: Set<String>) -> Set<String> {
        marked.contains(id) ? marked : [id]
    }
}
