import Foundation

/// What the list does with its scroll when the cursor moves.
public enum DashboardScrollIntent: Equatable, Sendable {
    /// Bring the group from its first row to its last into view, by the least scroll.
    case revealGroup(first: String, last: String)
}

public enum DashboardScrollAnchor {
    /// What the list does when the cursor moves from `old` to `new`, or nil for nothing: into another group, whatever moved it (a key, a click, a
    /// jump), it brings that whole group into view, so its workers show; within a group it asks for nothing here, since the list brings the
    /// cursor's row into view after any move. The rows draw the same wherever the cursor is, so no move reshapes the list. A cursor from no
    /// row (the page's first landing, or a row that left the list) is a move into a group too.
    public static func intent(from old: DashboardNavRow?, to new: DashboardNavRow?, rows: [DashboardNavRow]) -> DashboardScrollIntent? {
        guard let new, old?.groupID != new.groupID else {
            return nil
        }
        return revealIntent(for: new, in: rows)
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
