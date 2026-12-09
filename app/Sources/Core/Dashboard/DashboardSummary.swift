import Foundation

/// The session summary at the left of the page's bar: how many sessions the page lists (every master and worker) and, for each status with
/// at least one, how many. The statuses are the tracker's (`TrackerStatusClassifier`), in a fixed order. Display only.
public struct DashboardSummary: Equatable {
    public struct Entry: Equatable {
        public let kind: TrackerStatusKind
        /// The status's name, as the rows' state tag capitalises it.
        public let label: String
        public let count: Int
    }

    public let total: Int
    public let entries: [Entry]

    /// `6 sessions`, or `1 session`.
    public var totalLabel: String { total == 1 ? "1 session" : "\(total) sessions" }

    /// The order the statuses list in: work first, then what is finished, then what needs the user, then the quiet ones.
    static let order: [(kind: TrackerStatusKind, label: String)] = [
        (.working, "Working"), (.done, "Done"), (.blocked, "Blocked"), (.needsInput, "Needs input"),
        (.error, "Error"), (.idle, "Idle"), (.stopped, "Stopped"),
    ]

    public static func make(sessions: [TrackerSession]) -> DashboardSummary {
        make(statuses: sessions.map { TrackerStatusClassifier.classify($0).kind })
    }

    public static func make(statuses: [TrackerStatusKind]) -> DashboardSummary {
        var counts: [TrackerStatusKind: Int] = [:]
        for kind in statuses {
            counts[kind, default: 0] += 1
        }
        return DashboardSummary(
            total: statuses.count,
            entries: order.compactMap { kind, label in
                counts[kind].map { Entry(kind: kind, label: label, count: $0) }
            }
        )
    }
}

extension DashboardPage {
    /// Every session the page lists, masters and workers.
    public var summary: DashboardSummary {
        DashboardSummary.make(statuses: groups.flatMap { $0.rows.map(\.status.kind) })
    }
}
