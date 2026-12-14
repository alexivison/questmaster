import AppKit
import QuestmasterCore
import SwiftUI

#if DEBUG
enum PullRequestParityLayout {
    /// The Watcher panel's list width, for diffing against the design.
    static let watcherWidth: CGFloat = 480
}

/// Dev-only fixture for `--render-preview` (`RENDER_ONLY=pr-parity-card,pr-parity-pane,pr-parity-watcher`): invented pull requests drawn as the Battle Report's list card, the pane's
/// pull request rows and the Watcher's rows, to check that all three show each fact the same way.
extension RenderPreview {
    @MainActor
    static func pullRequestParityRows() -> [PullRequestDisplayRow] {
        // (number, state, draft, conflicts, review, ci, stale, additions, deletions, title)
        let specs: [(Int, String, Bool, Bool, String, String, Bool, Int, Int, String)] = [
            (1101, "open", false, false, "commented", "pending", false, 40, 10, "fix(example): Keep the cache key stable"),
            (1102, "open", false, false, "review_required", "pending", false, 85, 0, "feat(example): Add the export button"),
            (1103, "open", false, false, "approved", "success", false, 12, 3, "chore(example): Bump the lint rules"),
            (1104, "open", false, false, "changes_requested", "failure", false, 210, 64, "fix(example): Retry the sync job"),
            (1105, "open", true, true, "none", "none", false, 33, 8, "wip(example): Split the watcher module"),
            (1106, "merged", false, false, "approved", "none", false, 609, 0, "feat(example): Introduce structured logging"),
            (1107, "merged", false, false, "approved", "success", true, 77, 12, "fix(example): A merged row gone stale"),
        ]
        let rows = specs.map { spec -> PullRequestRow in
            let object: [String: Any] = [
                "key": "example.com/owner/repo#\(spec.0)", "host": "example.com", "owner": "owner", "repo": "repo", "number": spec.0, "watchers": [],
                "status": [
                    "state": spec.1, "draft": spec.2, "conflicts": spec.3, "review": spec.4, "ci": spec.5, "stale": spec.6, "additions": spec.7, "deletions": spec.8,
                    "title": spec.9, "updated_at": "2026-12-01T00:00:00Z", "url": "https://example.com/owner/repo/pull/\(spec.0)",
                ] as [String: Any],
            ]
            return try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
        }
        return PullRequestDisplayRow.make(from: rows, selectedSessionID: nil, sessions: [])
    }

    @MainActor
    static func pullRequestParityCard(_ rows: [PullRequestDisplayRow]) -> some View {
        dashboardCardView(workers: 1, pulls: rows.count, artifacts: 0, pullRequests: rows)
    }

    @MainActor
    static func pullRequestParityPane(_ rows: [PullRequestDisplayRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.pullRequest.key) { row in
                WatcherRow(row: row, look: row.look(isCursor: false, areaFocused: true), horizontalInset: 0, style: .dashboard, action: {})
            }
        }
        .padding(DashboardLayout.paneInset)
        .frame(width: DashboardLayout.paneWidth, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    @MainActor
    static func pullRequestParityWatcher(_ rows: [PullRequestDisplayRow]) -> some View {
        VStack(spacing: 0) {
            ForEach(rows, id: \.pullRequest.key) { row in
                WatcherRow(row: row, look: row.look(isCursor: false, areaFocused: true), action: {})
            }
        }
        .frame(width: PullRequestParityLayout.watcherWidth, alignment: .topLeading)
        .background(AppPalette.panel.swiftUI)
    }
}
#endif
