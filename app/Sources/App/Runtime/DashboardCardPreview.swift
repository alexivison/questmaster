import AppKit
import QuestmasterCore
import SwiftUI

#if DEBUG
/// Dev-only fixture for `--render-preview` (`RENDER_ONLY=dashboard-card-...`): one Battle Report group ("Clean Up Symlinks", the design `List Item`'s) as a card in each
/// of the design's states, from invented sessions: with no workers, one, two or four, and with pull requests and artifacts or without.
enum DashboardCardState: CaseIterable {
    case nothing, noWorkersPRs, noWorkersPRsArtifacts, oneWorker, oneWorkerPRs, oneWorkerPRsArtifacts, twoWorkers, fourWorkers

    var fileStem: String {
        switch self {
        case .nothing: "nothing"
        case .noWorkersPRs: "no-workers-prs"
        case .noWorkersPRsArtifacts: "no-workers-prs-artifacts"
        case .oneWorker: "1-worker"
        case .oneWorkerPRs: "1-worker-prs"
        case .oneWorkerPRsArtifacts: "1-worker-prs-artifacts"
        case .twoWorkers: "2-workers"
        case .fourWorkers: "4-workers"
        }
    }

    var workerCount: Int {
        switch self {
        case .nothing, .noWorkersPRs, .noWorkersPRsArtifacts: 0
        case .oneWorker, .oneWorkerPRs, .oneWorkerPRsArtifacts: 1
        case .twoWorkers: 2
        case .fourWorkers: 4
        }
    }

    var pullRequestCount: Int {
        switch self {
        case .nothing, .oneWorker: 0
        case .noWorkersPRs, .oneWorkerPRs: 2
        default: 5
        }
    }

    var artifactCount: Int {
        switch self {
        case .noWorkersPRsArtifacts, .oneWorkerPRsArtifacts, .twoWorkers, .fourWorkers: 5
        default: 0
        }
    }
}

extension RenderPreview {
    /// The group's card at `listWidth`, lit (the design draws the shown group), with the marks asked for: `cursor` and `hovered` name a row of the group.
    @MainActor
    static func dashboardCardView(
        _ state: DashboardCardState, listWidth: CGFloat = 1122, lit: Bool = true, cursor: String? = nil, hovered: String? = nil, shown: String? = nil
    ) -> some View {
        let group = dashboardCardGroup(state)
        let page = DashboardPage(groups: [group])
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(page.groups) { group in
                DashboardGroupView(
                    group: group,
                    cursorRow: group.rows.first { $0.id == cursor }?.id,
                    shownRow: group.rows.first { $0.id == shown }?.id,
                    groupLit: lit, areaFocused: true, listWidth: listWidth, hoveredRow: hovered, onClick: { _, _ in }
                )
            }
        }
        .frame(width: listWidth, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    @MainActor
    private static func dashboardCardGroup(_ state: DashboardCardState) -> DashboardGroup {
        let now = Date()
        let lorem = "Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed in purus vel risus tincidunt tincidunt. Nunc eu justo id ex ornare sollicitudin. Aenean vehicula metus sem, sit amet vulputate ex laoreet id. Praesent mollis porta mauris non congue. Vestibulum luctus orci sit amet arcu blandit, vel consequat libero sollicitudin. Duis ultricies massa quam, vel posuere massa mollis id."
        func pull(_ number: Int) -> PullRequestDisplayRow {
            let object: [String: Any] = [
                "key": "example.com/owner/repo#\(number)", "host": "example.com", "owner": "owner", "repo": "repo", "number": number, "watchers": [],
                "status": [
                    "state": "open", "draft": false, "conflicts": false, "additions": 10, "deletions": 5, "stale": false,
                    "title": "fix(agent-f): Support independent Edition suggestion field decisions", "updated_at": "2026-12-01T00:00:00Z",
                    "review": "approved", "ci": "success", "url": "https://example.com/owner/repo/pull/\(number)",
                ] as [String: Any],
            ]
            let row = try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
            return PullRequestDisplayRow.make(from: [row], selectedSessionID: nil, sessions: [])[0]
        }
        func session(_ id: String, _ title: String, role: String, parent: String = "", state: String, agent: String, model: String, effort: String, health: Double) -> TrackerSession {
            TrackerSession(
                id: id, title: title, repoIdentity: "/p/dotfiles", repoName: "Dotfiles", displayColor: "green", sessionClass: "wizard", agent: agent, role: role,
                state: state, parentID: parent, elapsedSince: state == "working" ? now.addingTimeInterval(-5400) : nil,
                lastChatAt: now.addingTimeInterval(-(2 * 86400 + 3 * 3600 + 40 * 60)), narration: lorem,
                lastMessage: role == "master" ? TrackerMessage(text: lorem, at: now.addingTimeInterval(-600), isFinal: true) : nil,
                healthScore: health, createdAt: now.addingTimeInterval(-(2 * 86400 + 3 * 3600 + 40 * 60)), mode: "", model: model, reasoningEffort: effort
            )
        }
        func line(_ id: String, _ worker: String, _ kind: WorkerChatLineKind, _ segments: [WorkerChatSegment]) -> WorkerChatLine {
            WorkerChatLine(id: id, time: "08:20", agent: "claude", segments: segments, workerID: worker, kind: kind, showsName: false)
        }
        // The group's pull requests and artifacts stand on its rows as the page builds them: the pull requests on the master and the first worker.
        let pulls = (0..<state.pullRequestCount).map { pull(97612 + $0) }
        let masterPulls = Array(pulls.prefix(state.workerCount == 0 ? pulls.count : pulls.count - pulls.count / 2))
        func row(_ session: TrackerSession, _ kind: DashboardRowKind, pullRequests: [PullRequestDisplayRow] = [], artifacts: [DashboardPaneArtifact] = []) -> DashboardRow {
            DashboardRow(
                session: session, kind: kind,
                lines: kind == .master ? [] : [
                    line("\(session.id)-1", session.id, .uncut, [WorkerChatSegment("Received status ", .muted), WorkerChatSegment("[Working]", .working)]),
                    line("\(session.id)-2", session.id, .speech, [WorkerChatSegment(String(lorem.prefix(150)), .normal)]),
                ],
                message: kind == .master ? lorem : "", messageIsFinal: true,
                runtime: [session.model, session.reasoningEffort], pullRequests: pullRequests, artifacts: artifacts,
                groupColor: DashboardGroupColor(sessionColor: session.displayColor)
            )
        }
        let master = session("qm-12345678", "Clean Up Symlinks", role: "master", state: "done", agent: "claude", model: "claude-opus-5-5", effort: "high", health: 1.0)
        let workerSpecs: [(String, String, String, String, String, Double, String)] = [
            ("folder-fix", "claude", "claude-sonnet-5-5", "xhigh", "working", 0.55, "w1"),
            ("symlink-res-a", "codex", "gpt-5-6-sol", "xhigh", "done", 0.7, "w2"),
            ("symlink-res-b", "claude", "claude-sonnet-5-5", "xhigh", "working", 0.3, "w3"),
            ("skills-relink", "claude", "claude-sonnet-5-5", "xhigh", "working", 0.95, "w4"),
        ]
        let workers = workerSpecs.prefix(state.workerCount).enumerated().map { index, spec in
            row(
                session("qm-12345678-\(spec.6)", spec.0, role: "worker", parent: master.id, state: spec.4, agent: spec.1, model: spec.2, effort: spec.3, health: spec.5), .worker,
                pullRequests: index == 0 ? Array(pulls.dropFirst(masterPulls.count)) : []
            )
        }
        return DashboardGroup(
            projectName: "Dotfiles", master: row(master, .master, pullRequests: masterPulls, artifacts: previewArtifacts(state.artifactCount)), workers: workers
        )
    }

    private static func previewArtifacts(_ count: Int) -> [DashboardPaneArtifact] {
        (0..<count).map { index in
            let project = index < 2 ? "Dotfiles" : "Questmaster"
            return DashboardPaneArtifact(
                artifact: ArtifactReference(
                    kind: "image", path: "/tmp/artifact-\(index).png", label: "Tracker rearrangement renders and SVG diffs", addedAt: "2026-04-0\(5 - index)T09:00:00Z"
                ),
                date: "2026-04-0\(5 - index)", projectName: project, projectColor: index < 2 ? "green" : "orange"
            )
        }
    }
}
#endif
