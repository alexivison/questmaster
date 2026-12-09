import Foundation

/// How a row draws, decided from its kind and whether its group is the selected one (the group of the cursor's row, the one the pane shows).
/// The selected group is the focus: its master's row collapses to its header line, and its workers' rows give their pull request column to
/// the log, which takes the full width. Everything the rows of the other groups keep: a master's portrait, message, pull requests and
/// health bar, a worker's pull request column. The list hands each row one of these, so a selection change redraws only the rows whose
/// variant changed.
public enum DashboardRowVariant: Equatable, Sendable {
    /// A master of an unselected group: header (title, project, state, health bar, worker count, age), portrait, message, pull requests.
    case master
    /// The selected group's master: its header line only (title, project, worker count, age). The state shows through the rings alone, so no tag.
    case masterCollapsed
    /// A worker of an unselected group: plate, log and pull request column.
    case worker
    /// A worker of the selected group: plate and log, the log across the full width.
    case workerFocused

    public init(kind: DashboardRowKind, inSelectedGroup: Bool) {
        switch (kind, inSelectedGroup) {
        case (.master, false): self = .master
        case (.master, true): self = .masterCollapsed
        case (.worker, false): self = .worker
        case (.worker, true): self = .workerFocused
        }
    }

    /// Whether the row has a pull request column. The pane lists the selected group's pull requests instead.
    public var showsPullRequests: Bool { self == .master || self == .worker }
    /// Whether a master's header carries its health bar and its `[State](time)` tag.
    public var showsHeaderDetail: Bool { self == .master }
    /// Whether the master's body (portrait and message) shows under its header.
    public var showsMasterBody: Bool { self == .master }
}

/// How the cursor came to a row, which decides how the list scrolls: a key or a click inside the list keeps the place the user is looking
/// at, and anything else (an Attention row, a project filter, the page opening, a master jump) is a jump to a group the user has not seen.
public enum DashboardSelectionSource: Equatable, Sendable {
    case jump, key, click
}

/// What the list does with its scroll when the selection changes.
public enum DashboardScrollIntent: Equatable, Sendable {
    /// Keep this row where it stands on screen while the groups reshape.
    case hold(String)
    /// Bring the group from its first row to its last into view, by the least scroll.
    case revealGroup(first: String, last: String)
}

public enum DashboardScrollAnchor {
    /// What the list does when the cursor moves from `old` to `new`, or nil for nothing. A key or a click within the cursor's group changes
    /// nothing. A key into another group holds that group's header line (its master's row's top, the first line of the row in either
    /// variant) and a click holds the clicked row, so it stays under the pointer. A jump brings the whole group into view.
    public static func intent(from old: DashboardNavRow?, to new: DashboardNavRow?, source: DashboardSelectionSource, rows: [DashboardNavRow]) -> DashboardScrollIntent? {
        guard let new else {
            return nil
        }
        switch source {
        case .jump:
            return revealIntent(for: new, in: rows)
        case .key, .click:
            guard let old, old.groupID != new.groupID else {
                return nil
            }
            return .hold(source == .click ? new.id : new.groupID)
        }
    }

    /// The intent that shows `row`'s whole group.
    public static func revealIntent(for row: DashboardNavRow, in rows: [DashboardNavRow]) -> DashboardScrollIntent? {
        let group = rows.filter { $0.groupID == row.groupID }
        guard let first = group.first, let last = group.last else {
            return nil
        }
        return .revealGroup(first: first.id, last: last.id)
    }
}

/// Where the list scrolls to show a span of it.
public enum DashboardScrollTarget {
    /// The scroll offset that shows the span `top`...`bottom` by the least scroll, keeping `margin` from the viewport's ends, or nil when it
    /// is shown already. A span taller than the viewport puts its top at the top.
    public static func origin(top: Double, bottom: Double, origin: Double, viewport: Double, margin: Double) -> Double? {
        let target: Double
        if bottom - top > viewport - 2 * margin {
            target = top - margin
        } else if top < origin + margin {
            target = top - margin
        } else if bottom > origin + viewport - margin {
            target = bottom - viewport + margin
        } else {
            return nil
        }
        return abs(target - origin) < 0.001 ? nil : target
    }
}
