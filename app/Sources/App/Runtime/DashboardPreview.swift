import AppKit
import QuestmasterCore
import SwiftUI

#if DEBUG
/// Dev-only fixture for `--render-preview` (`RENDER_ONLY=dashboard`): the Dashboard's groups beside its Quest panel, from invented sessions.
extension RenderPreview {
    @MainActor
    static func dashboardPreviewView(cursorRowID: String? = "qm-22345678-w1", hoveredRowID: String? = nil) -> some View {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date()
        let lorem = "Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed in purus vel risus tincidunt tincidunt. Nunc eu justo id ex ornare vehicula metus sem, sit amet vulputate ex laoreet id. Praesent mollis porta mauris non congue."
        func pull(_ number: Int, review: String = "approved", ci: String = "success", author: String? = nil) -> PullRequestDisplayRow {
            var status: [String: Any] = [
                "state": "open", "draft": false, "additions": 1250, "deletions": 540, "stale": false,
                "title": "fix(agent-f): Support independent Editing of long titles", "updated_at": "2026-12-01T00:00:00Z",
                "review": review, "ci": ci, "url": "https://example.com/owner/repo/pull/\(number)",
            ]
            if let author { status["author"] = author }
            let object: [String: Any] = [
                "key": "example.com/owner/repo#\(number)", "host": "example.com", "owner": "owner", "repo": "repo", "number": number,
                "watchers": [], "status": status,
            ]
            let row = try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
            return PullRequestDisplayRow.make(from: [row], selectedSessionID: nil, sessions: [])[0]
        }
        func session(_ id: String, _ title: String, role: String, parent: String = "", state: String, agent: String, model: String, effort: String, sessionClass: String = "cleric") -> TrackerSession {
            TrackerSession(
                id: id, title: title, repoName: "Dotfiles", displayColor: "green", sessionClass: sessionClass, agent: agent, role: role,
                state: state, parentID: parent, elapsedSince: state == "working" ? now.addingTimeInterval(-5400) : nil,
                lastChatAt: now.addingTimeInterval(-(2 * 86400 + 3 * 3600 + 40 * 60)), narration: lorem, healthScore: 0.6,
                model: model, reasoningEffort: effort
            )
        }
        let masterA = session("qm-12345678", "Refactor Skills", role: "master", state: "done", agent: "codex", model: "gpt-5-6-sol", effort: "xhigh")
        let masterB = session("qm-22345678", "Clean Up Symlinks", role: "master", state: "working", agent: "claude", model: "claude-opus-5-5", effort: "high", sessionClass: "druid")
        let worker1 = session("qm-22345678-w1", "worker-title-work", role: "worker", parent: masterB.id, state: "working", agent: "claude", model: "claude-sonnet-5-5", effort: "high")
        let worker2 = session("qm-22345678-w2", "worker-title-work", role: "worker", parent: masterB.id, state: "done", agent: "claude", model: "claude-sonnet-5-5", effort: "high")
        func row(_ session: TrackerSession, _ kind: DashboardRowKind, _ pulls: [PullRequestDisplayRow]) -> DashboardRow {
            DashboardRow(
                session: session, kind: kind, lines: DashboardModel.masterLines(of: session, calendar: calendar),
                runtime: [session.model, session.reasoningEffort], pullRequests: pulls
            )
        }
        let groups = [
            DashboardGroup(projectName: "Dotfiles", master: row(masterA, .master, [pull(97612), pull(97613, review: "changes_requested", ci: "failure", author: "john-doe")]), workers: []),
            DashboardGroup(projectName: "Dotfiles", master: row(masterB, .master, []), workers: [row(worker1, .worker, [pull(97614)]), row(worker2, .worker, [])]),
        ]
        var rendered: [String: TrackerRenderedSession] = [:]
        for group in groups {
            for row in group.rows {
                rendered[row.id] = TrackerRenderedSession(
                    session: row.session, status: TrackerRenderer.status(for: row.session), groupColor: AppPalette.displayColor("green") ?? AppPalette.muted, recolorEditHint: nil
                )
            }
        }
        let quests = (1...6).map { index in
            QuestItem(id: "qst-\(index)", content: "Quest number \(index) with a longer title", types: ["improvement"], size: "M", projectID: "p", projectName: "Dotfiles")
        }
        let questStore = QuestLogStore()
        let questFilter = QuestLogFilter()
        questStore.sync(quests: quests, repos: [])
        let page = DashboardPage(groups: groups)
        // The page's filter bar over the list, with one Action ticked so the chip shows too.
        let dashboardStore = DashboardStore(calendar: calendar)
        if let message = WorkerLogAction.allCases.firstIndex(of: .message) {
            dashboardStore.toggleAction(at: message)
        }
        let cursorGroupID = page.entries.first { $0.id == cursorRowID }?.groupID
        return HStack(alignment: .top, spacing: DashboardLayout.columnGap) {
            VStack(alignment: .leading, spacing: 0) {
                DashboardFilterBar(store: dashboardStore)
                    .padding(.bottom, DashboardLayout.filterBarGap)
                ForEach(Array(page.entries.enumerated()), id: \.element.id) { index, entry in
                    if let session = rendered[entry.id] {
                        DashboardRowView(
                            entry: entry, rendered: session, isCursor: entry.id == cursorRowID,
                            groupContainsCursor: entry.groupID == cursorGroupID, areaFocused: true,
                            followsGroup: index > 0 && entry.isFirstInGroup, previewHovered: entry.id == hoveredRowID,
                            onJump: { _ in }, onOpenPullRequest: { _ in }
                        )
                    }
                }
            }
            DashboardQuestPanel(store: questStore, filter: questFilter, hasKeys: false, onOpenQuest: { _ in })
        }
        .padding(DashboardLayout.inset)
        .background(AppPalette.window.swiftUI)
    }
}
#endif
