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
        dashboardCardView(
            group: dashboardCardGroup(state), listWidth: listWidth, lit: lit, cursor: cursor, hovered: hovered, shown: shown
        )
    }

    /// The card of a group with `workers` workers, `pulls` pull requests and `artifacts` artifacts (the artifact cap's renders).
    @MainActor
    static func dashboardCardView(
        workers: Int, pulls: Int, artifacts: Int, listWidth: CGFloat = 1122, hoveredMore: Bool = false, pullRequests: [PullRequestDisplayRow]? = nil
    ) -> some View {
        dashboardCardView(
            group: dashboardCardGroup(workers: workers, pulls: pulls, artifacts: artifacts, pullRequests: pullRequests), listWidth: listWidth, lit: true, cursor: nil, hovered: nil,
            shown: nil, hoveredMore: hoveredMore
        )
    }

    /// A card in the v2 collapsed design's content (`Type=Session List Item (v2 - Collapsed)`: placeholder names, one master, `workers` workers, `pulls` pull requests, all in `form`), at the design's 1200.
    @MainActor
    static func collapsedDesignCardView(
        form: DashboardCardForm = .collapsed, workers: Int = 8, pulls: Int = 5, artifacts: Int = 0, listWidth: CGFloat = 1200, lit: Bool = false,
        cursor: String? = nil, hovered: String? = nil, shown: String? = nil, content: Set<DashboardCardContent> = DashboardCardContent.all
    ) -> some View {
        dashboardCardView(
            group: dashboardCardGroup(workers: workers, pulls: pulls, artifacts: artifacts, designNames: true), listWidth: listWidth, lit: lit, cursor: cursor, hovered: hovered,
            shown: shown, form: form, content: content
        )
    }

    /// A card in the v2 expanded design's content (`Property 1=List Item` and `Dashboard View`): worker rows with their log lines, the pull requests in
    /// their several states and two artifacts beside them. `message` replaces the master's long one (the bubble hugs a short one); `idle` names workers
    /// that are done, which draw no run time.
    @MainActor
    static func expandedDesignCardView(
        workers: Int, listWidth: CGFloat, lit: Bool = false, message: String? = nil, idle: Set<Int> = [], form: DashboardCardForm = .expanded, artifacts: Int = 2
    ) -> some View {
        dashboardCardView(
            group: expandedDesignGroup(workers: workers, artifacts: artifacts, message: message, idle: idle), listWidth: listWidth, lit: lit, cursor: nil, hovered: nil, shown: nil,
            form: form
        )
    }

    /// The top of the expanded design's page (`Dashboard View`): a master with 2 pull requests, one with 3 workers, 5 and 2 artifacts (the shown one), and
    /// one with 1 worker and 3.
    @MainActor
    static func expandedDesignListView(listWidth: CGFloat = 1022) -> some View {
        let specs: [(String, Int, Int, Int)] = [("Refactor Skills", 0, 2, 0), ("Clean Up Symlinks", 3, 5, 2), ("Memory Feature v2", 1, 3, 0)]
        let page = DashboardPage(groups: specs.enumerated().map { index, spec in
            expandedDesignGroup(workers: spec.1, pulls: spec.2, artifacts: spec.3, masterTitle: spec.0, idBase: "qm-1234567\(index)")
        })
        let navigator = DashboardNavigator()
        navigator.update(rows: page.navRows, attachedSessionID: page.groups[1].id)
        return DashboardListView(page: page, navigator: navigator, areaFocused: false, modalDrawn: false, listWidth: listWidth, onClick: { _, _ in })
            .background(AppPalette.window.swiftUI)
    }

    /// One worker row of the expanded design by itself, `listWidth` wide (`Type=Worker v2`).
    @MainActor
    static func expandedDesignWorkerRowView(listWidth: CGFloat) -> some View {
        let entry = DashboardPage(groups: [expandedDesignGroup(workers: 1)]).entries[1]
        let surface = DashboardLook.groupSurface(isLit: false)
        return DashboardRowView(
            entry: entry, isCursor: false, isShown: false, areaFocused: false, listWidth: listWidth, flushBottom: false, surface: surface, onClick: { _, _ in }
        )
        .environment(\.surfaceLevel, surface)
        .frame(width: listWidth, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    @MainActor
    private static func expandedDesignGroup(
        workers: Int, pulls pullCount: Int = 5, artifacts: Int = 2, message: String? = nil, idle: Set<Int> = [], masterTitle: String = "Session Title",
        idBase: String = "qm-12345678"
    ) -> DashboardGroup {
        // Number, draft, review, CI: the design's five lines.
        let pulls = [(97612, true, "approved", "success"), (97613, false, "approved", "failure"), (97614, true, "changes_requested", "failure"),
                     (97615, true, "review_required", "none"), (97616, true, "none", "none")]
            .map { previewPullRequest($0.0, draft: $0.1, review: $0.2, ci: $0.3) }
        return dashboardCardGroup(
            workers: workers, pulls: 0, artifacts: artifacts, pullRequests: Array(pulls.prefix(pullCount)), designNames: true, masterTitle: masterTitle,
            idBase: idBase, expandedDesign: true, message: message, idle: idle
        )
    }

    private static func previewPullRequest(_ number: Int, draft: Bool = false, review: String = "approved", ci: String = "success") -> PullRequestDisplayRow {
        let object: [String: Any] = [
            "key": "example.com/owner/repo#\(number)", "host": "example.com", "owner": "owner", "repo": "repo", "number": number, "watchers": [],
            "status": [
                "state": "open", "draft": draft, "conflicts": false, "additions": 10, "deletions": 5, "stale": false,
                "title": "fix(agent-f): Support independent Edition suggestion field decisions", "updated_at": "2026-12-01T00:00:00Z",
                "review": review, "ci": ci, "url": "https://example.com/owner/repo/pull/\(number)",
            ] as [String: Any],
        ]
        let row = try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
        return PullRequestDisplayRow.make(from: [row], selectedSessionID: nil, sessions: [])[0]
    }

    /// The list of the v2 page (`Dashboard View (Collapsed v2)`): four groups (a master with 2 pull requests and no workers; 3 workers and 5, lit as the shown one; 1 and 3;
    /// 2 and none, its master mid-turn), in the page's own list (`DashboardListView`, in its scroll view: the cards are laid out as the page lays them out), `listWidth` wide.
    /// The cards at the indexes `switched` take the other form by themselves.
    @MainActor
    static func collapsedDesignListView(form: DashboardCardForm = .collapsed, switched: [Int] = [], listWidth: CGFloat = 1022) -> some View {
        let specs: [(String, Int, Int, String)] = [("Refactor Skills", 0, 2, "done"), ("Clean Up Symlinks", 3, 5, "done"), ("Memory Feature", 1, 3, "done"), ("Performance Tuning", 2, 0, "working")]
        let page = DashboardPage(groups: specs.enumerated().map { index, spec in
            dashboardCardGroup(workers: spec.1, pulls: spec.2, artifacts: 0, designNames: true, masterTitle: spec.0, masterState: spec.3, idBase: "qm-1234567\(index)")
        })
        let navigator = DashboardNavigator()
        navigator.update(rows: page.navRows, attachedSessionID: page.groups[1].id)
        var forms = DashboardCardForms(listWide: form)
        switched.forEach { forms.toggle(page.groups[$0].id) }
        return DashboardListView(page: page, navigator: navigator, areaFocused: false, modalDrawn: false, listWidth: listWidth, cardForms: forms, onClick: { _, _ in })
            .background(AppPalette.window.swiftUI)
    }

    @MainActor
    private static func dashboardCardView(
        group: DashboardGroup, listWidth: CGFloat, lit: Bool, cursor: String?, hovered: String?, shown: String?, hoveredMore: Bool = false,
        form: DashboardCardForm = .expanded, content: Set<DashboardCardContent> = DashboardCardContent.all
    ) -> some View {
        let page = DashboardPage(groups: [group])
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(page.groups) { group in
                DashboardGroupView(
                    group: group,
                    cursorRow: group.rows.first { $0.id == cursor }?.id,
                    shownRow: group.rows.first { $0.id == shown }?.id,
                    groupLit: lit, areaFocused: true, listWidth: listWidth, cardContent: content, cardForm: form, hoveredRow: hovered, onClick: { _, _ in },
                    hoveredMore: hoveredMore
                )
            }
        }
        .frame(width: listWidth, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    @MainActor
    static func dashboardCardGroup(_ state: DashboardCardState) -> DashboardGroup {
        dashboardCardGroup(workers: state.workerCount, pulls: state.pullRequestCount, artifacts: state.artifactCount)
    }

    @MainActor
    static func dashboardCardGroup(
        workers workerCount: Int, pulls pullRequestCount: Int, artifacts artifactCount: Int, pullRequests override: [PullRequestDisplayRow]? = nil,
        designNames: Bool = false, masterTitle: String = "Session Title", masterState: String = "working", idBase: String = "qm-12345678",
        expandedDesign: Bool = false, message: String? = nil, idle: Set<Int> = []
    ) -> DashboardGroup {
        let now = Date()
        let lorem = "Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed in purus vel risus tincidunt tincidunt. Nunc eu justo id ex ornare sollicitudin. Aenean vehicula metus sem, sit amet vulputate ex laoreet id. Praesent mollis porta mauris non congue. Vestibulum luctus orci sit amet arcu blandit, vel consequat libero sollicitudin. Duis ultricies massa quam, vel posuere massa mollis id."
            + (designNames ? " In nunc ex, vestibulum ac nisl in, egestas consequat arcu. Pellentesque a velit tempus, dignissim urna ut, malesuada sapien." : "")
        func session(_ id: String, _ title: String, role: String, parent: String = "", state: String, agent: String, model: String, effort: String, health: Double) -> TrackerSession {
            // The design's age reads 2d 3h 40m; the pill counts from the minute's start, so a minute short of 41 keeps the 40.
            let age = TimeInterval(2 * 86400 + 3 * 3600 + 40 * 60 + 59)
            return TrackerSession(
                id: id, title: title, repoIdentity: "/p/dotfiles", repoName: "Dotfiles", displayColor: designNames ? "" : "green", sessionClass: "wizard", agent: agent, role: role,
                state: state, parentID: parent, elapsedSince: state == "working" ? now.addingTimeInterval(-5400) : nil,
                lastChatAt: now.addingTimeInterval(-age), narration: lorem,
                lastMessage: role == "master" ? TrackerMessage(text: message ?? lorem, at: now.addingTimeInterval(-600), isFinal: true) : nil,
                healthScore: health, createdAt: now.addingTimeInterval(-age), mode: "", model: model, reasoningEffort: effort
            )
        }
        func line(_ id: String, _ worker: String, _ kind: WorkerChatLineKind, _ segments: [WorkerChatSegment]) -> WorkerChatLine {
            WorkerChatLine(id: id, time: "08:20", agent: "claude", segments: segments, workerID: worker, kind: kind, showsName: false)
        }
        // The group's pull requests and artifacts stand on its rows as the page builds them: the pull requests on the master and the first worker.
        let pulls = override ?? (0..<pullRequestCount).map { previewPullRequest(97612 + $0) }
        let masterPulls = Array(pulls.prefix(workerCount == 0 ? pulls.count : pulls.count - pulls.count / 2))
        // The expanded design's four lines under each worker.
        func designLines(_ worker: String) -> [WorkerChatLine] {
            [
                line("\(worker)-1", worker, .uncut, [WorkerChatSegment("Received status ", .muted), WorkerChatSegment("[Working]", .working)]),
                line("\(worker)-2", worker, .speech, [WorkerChatSegment(String(lorem.prefix(200)), .normal)]),
                line("\(worker)-3", worker, .uncut, [WorkerChatSegment("Cast ", .muted), WorkerChatSegment("[Bash](x2) [Edit](x4)", .normal)]),
                line("\(worker)-4", worker, .uncut, [WorkerChatSegment("Received item ", .muted), WorkerChatSegment("[Scroll of Orders]", .rarity(.epic))]),
            ]
        }
        func row(_ session: TrackerSession, _ kind: DashboardRowKind, pullRequests: [PullRequestDisplayRow] = [], artifacts: [DashboardPaneArtifact] = []) -> DashboardRow {
            DashboardRow(
                session: session, kind: kind,
                lines: kind == .master ? [] : expandedDesign ? designLines(session.id) : [
                    line("\(session.id)-1", session.id, .uncut, [WorkerChatSegment("Received status ", .muted), WorkerChatSegment("[Working]", .working)]),
                    line("\(session.id)-2", session.id, .speech, [WorkerChatSegment(String(lorem.prefix(150)), .normal)]),
                ],
                message: kind == .master ? message ?? lorem : "", messageIsFinal: true,
                runtime: [session.model, session.reasoningEffort], pullRequests: pullRequests, artifacts: artifacts,
                groupColor: DashboardGroupColor(sessionColor: session.displayColor)
            )
        }
        let master = designNames
            ? session(idBase, masterTitle, role: "master", state: masterState, agent: "claude", model: "model-model-1-2", effort: "xhigh", health: 1.0)
            : session(idBase, "Clean Up Symlinks", role: "master", state: "done", agent: "claude", model: "claude-opus-5-5", effort: "high", health: 1.0)
        let workerSpecs: [(String, String, String, String, String, Double, String)] = expandedDesign
            ? (1...8).map { ("worker-title", "codex", "model-model-1-2", "xhigh", idle.contains($0) ? "done" : "working", 1.0, "w\($0)") }
            : designNames
            ? (1...8).map { ("worker-title-of-the-task", "claude", "model-model-1-2", "xhigh", "working", 1.0, "w\($0)") }
            : [
                ("folder-fix", "claude", "claude-sonnet-5-5", "xhigh", "working", 0.55, "w1"),
                ("symlink-res-a", "codex", "gpt-5-6-sol", "xhigh", "done", 0.7, "w2"),
                ("symlink-res-b", "claude", "claude-sonnet-5-5", "xhigh", "working", 0.3, "w3"),
                ("skills-relink", "claude", "claude-sonnet-5-5", "xhigh", "working", 0.95, "w4"),
            ]
        let workers = workerSpecs.prefix(workerCount).enumerated().map { index, spec in
            row(
                session("\(idBase)-\(spec.6)", spec.0, role: "worker", parent: master.id, state: spec.4, agent: spec.1, model: spec.2, effort: spec.3, health: spec.5), .worker,
                pullRequests: index == 0 ? Array(pulls.dropFirst(masterPulls.count)) : []
            )
        }
        return DashboardGroup(
            projectName: designNames ? "Project" : "Dotfiles",
            master: row(master, .master, pullRequests: masterPulls, artifacts: expandedDesign ? Array(designArtifacts().prefix(artifactCount)) : previewArtifacts(artifactCount)), workers: workers
        )
    }

    /// One height change of the Battle Report list, sampled: the group goes from two workers to four (two spawn into it) with the list's motion on. A capture
    /// of the layers takes longer than a frame, so each sample is its own run: the list is laid out, the page changes, and the presentation layers are
    /// captured `delay` seconds later into `dashboard-motion-NN.png` (points at 1x). The first sample (delay 0) is the page as it was; the last is long after.
    /// Returns the measured time of each capture, in milliseconds after the change.
    @MainActor
    static func recordDashboardHeightChange(to outputDir: String, delays: [TimeInterval] = [-1, 0.0, 0.025, 0.05, 0.075, 0.1, 0.125, 0.15, 0.175, 0.3]) -> [Int] {
        final class Box: ObservableObject {
            @Published var page: DashboardPage
            init(_ page: DashboardPage) { self.page = page }
        }
        struct Host: View {
            @ObservedObject var box: Box
            let navigator: DashboardNavigator
            var body: some View {
                DashboardListView(
                    page: box.page, navigator: navigator, areaFocused: true, modalDrawn: false, listWidth: 1122, onClick: { _, _ in }
                )
                .background(AppPalette.window.swiftUI)
            }
        }
        let size = CGSize(width: 1122, height: 640)
        var times: [Int] = []
        for (index, delay) in delays.enumerated() {
            let before = DashboardPage(groups: [dashboardCardGroup(.twoWorkers)])
            let after = DashboardPage(groups: [dashboardCardGroup(.fourWorkers)])
            let navigator = DashboardNavigator()
            navigator.update(rows: before.navRows, attachedSessionID: before.groups[0].id)
            let box = Box(before)
            let hosting = NSHostingView(rootView: Host(box: box, navigator: navigator).frame(width: size.width, height: size.height))
            hosting.frame = NSRect(origin: .zero, size: size)
            let window = HeadlessWindow(size: size)
            window.contentView = hosting
            window.show()
            func pump(_ seconds: TimeInterval) {
                let end = Date().addingTimeInterval(seconds)
                repeat {
                    hosting.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    CATransaction.flush()
                    RunLoop.current.run(until: Date().addingTimeInterval(0.002))
                } while Date() < end
            }
            pump(0.6)
            let start = Date()
            if delay >= 0 {
                navigator.update(rows: after.navRows, attachedSessionID: after.groups[0].id)
                box.page = after
                pump(delay)
            }
            let measured = Int(Date().timeIntervalSince(start) * 1000)
            if let layer = hosting.layer,
               let context = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
               ) {
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: 1, y: -1)
                (layer.presentation() ?? layer).render(in: context)
                if let image = context.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                    try? data.write(to: URL(fileURLWithPath: String(format: "%@/dashboard-motion-%02d.png", outputDir, index)))
                }
            }
            times.append(delay < 0 ? -1 : measured)
            window.contentView = nil
            window.close()
        }
        return times
    }

    /// The expanded design's two artifacts.
    private static func designArtifacts() -> [DashboardPaneArtifact] {
        (0..<2).map { index in
            DashboardPaneArtifact(
                artifact: ArtifactReference(
                    kind: "html", path: "/tmp/design-\(index).html", label: "Tracker rearrangement renderes and SVG diffs", addedAt: "2026-04-05T09:00:00Z"
                ),
                date: "2026-04-05", projectName: "Dotfiles", projectColor: "green"
            )
        }
    }

    private static func previewArtifacts(_ count: Int) -> [DashboardPaneArtifact] {
        let labels = [
            "Tracker rearrangement renders and SVG diffs", "Worker Log filter review", "Watcher dock pull request rows", "Quest backlog, ranked",
            "Battle Report card spacing audit", "Sprite review: Sorcerer idle loop", "Instructions editor mock", "Settings sidebar groups",
            "Spawn focus trace", "Perf fixes plan", "Header buttons, before and after",
        ]
        return (0..<count).map { index in
            let project = index < 2 ? "Dotfiles" : "Questmaster"
            let day = String(format: "2026-04-%02d", 15 - index)
            return DashboardPaneArtifact(
                artifact: ArtifactReference(
                    kind: "image", path: "/tmp/artifact-\(index).png", label: labels[index % labels.count], addedAt: "\(day)T09:00:00Z"
                ),
                date: day, projectName: project, projectColor: index < 2 ? "green" : "orange"
            )
        }
    }
}
#endif
