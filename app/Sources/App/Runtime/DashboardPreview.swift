import AppKit
import QuestmasterCore
import SwiftUI

#if DEBUG
/// Dev-only fixture for `--render-preview` (`RENDER_ONLY=dashboard`): the Dashboard's groups beside its detail pane, from invented sessions.
extension RenderPreview {
    /// A class for a fixture session by id, over the one the fixture gives it: the figure beside the message field follows the class.
    @MainActor static var dashboardClassOverrides: [String: String] = [:]

    @MainActor
    static func dashboardPreviewView(pageWidth: CGFloat = 1962, pageHeight: CGFloat? = nil, cursorRowID: String? = "qm-22345678-w1", shownRowID: String? = nil, hoveredRowID: String? = nil, draft: String = "", sendReply: SessionSendPayload? = nil, sending: Bool = false, keysInMessageField: Bool = false, withConversation: Bool = true, sidebarCursorSteps: Int? = nil, projectFilter: String? = nil, projectFilters: [String] = [], statusFilter: [DashboardStatusBucket] = [], unratedQuests: Int = 3, receipts: Bool = false, pendingSends: [DashboardPendingSend.State] = [], designChat: Bool = false, readableChat: Bool = false, bubbleChat: Bool = false, workerFeedRepeats: Int = 1, designRows: Bool = false, v10: Bool = false, turn: DashboardPreviewTurn? = nil, paneLogPhase: DashboardLogPhase = .ready, moreHovered: Bool = false, paneCursor: DashboardPaneStop? = nil, viewerOpen: Bool = false, usageLimits: [AccountUsage] = [], limitsHovered: Bool = false, usageRefreshing: Bool = false, part: DashboardPreviewPart = .page) -> some View {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date()
        let longMessage = "Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed in purus vel risus tincidunt tincidunt. Nunc eu justo id ex ornare sollicitudin. Aenean vehicula metus sem, sit amet vulputate ex laoreet id. Praesent mollis porta mauris non congue. Vestibulum luctus orci sit amet arcu blandit, vel consequat libero sollicitudin. Duis ultricies massa quam, vel posuere massa mollis id. In nunc ex, vestibulum ac nisl in, egestas consequat arcu.\n\nPellentesque a velit tempus, dignissim urna ut, malesuada sapien. **Done**: the `build` is green."
        let lorem = "Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed in purus vel risus tincidunt tincidunt. Nunc eu justo id ex ornare vehicula metus sem, sit amet vulputate ex laoreet id. Praesent mollis porta mauris non congue."
        func pull(_ number: Int, review: String = "approved", ci: String = "success", author: String? = nil, state: String = "open", draft: Bool = false, conflicts: Bool = false) -> PullRequestDisplayRow {
            var status: [String: Any] = [
                "state": state, "draft": draft, "conflicts": conflicts, "additions": 1250, "deletions": 540, "stale": false,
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
        // The v10 design's health bars: A half, B four fifths, C full, D a tenth, every worker full.
        let v10Health: [String: Double] = v10 ? [
            "qm-12345678": 0.5, "qm-22345678": 0.8, "qm-32345678": 1.0, "qm-42345678": 0.1,
            "qm-22345678-w1": 1.0, "qm-22345678-w2": 1.0, "qm-22345678-w3": 1.0, "qm-22345678-w4": 1.0, "qm-22345678-w5": 1.0, "qm-22345678-w6": 1.0, "qm-32345678-w1": 1.0,
            "qm-22345678-w7": 0.9, "qm-22345678-w8": 0.3, "qm-32345678-w2": 0.7, "qm-32345678-w3": 0.2, "qm-52345678": 0.9, "qm-52345678-w1": 0.8, "qm-52345678-w2": 0.9, "qm-52345678-w3": 1.0, "qm-62345678": 0.7,
        ] : [:]
        func session(_ id: String, _ title: String, role: String, parent: String = "", state: String, agent: String, model: String, effort: String, sessionClass: String = "cleric", mode: String = "", project: String = "Dotfiles", color: String = "green") -> TrackerSession {
            TrackerSession(
                id: id, title: title, repoIdentity: "/p/\(project.lowercased())", repoName: project, displayColor: color, sessionClass: dashboardClassOverrides[id] ?? sessionClass, agent: agent, role: role,
                state: state, parentID: parent, elapsedSince: state == "working" ? now.addingTimeInterval(-5400) : nil,
                lastChatAt: now.addingTimeInterval(-(2 * 86400 + 3 * 3600 + 40 * 60)), narration: lorem,
                lastMessage: role == "master" ? TrackerMessage(text: longMessage, at: now.addingTimeInterval(-(2 * 86400 + 3 * 3600 + 40 * 60)), isFinal: true) : nil,
                healthScore: v10Health[id] ?? 0.6,
                createdAt: now.addingTimeInterval(-(2 * 86400 + 3 * 3600 + 40 * 60)),
                mode: mode, model: model, reasoningEffort: effort
            )
        }
        let masterA = session("qm-12345678", "Refactor Skills", role: "master", state: "done", agent: "codex", model: "gpt-5-6-sol", effort: "xhigh")
        var masterB = session("qm-22345678", "Clean Up Symlinks", role: "master", state: "working", agent: "claude", model: "claude-opus-5-5", effort: "high", sessionClass: "druid")
        let finalReply = "Removed:\n\n- `bin/old-tool`\n- `bin/legacy`\n\n```\nrm bin/old-tool\n```"
        switch turn {
        case .running?:
            // Mid-turn: the latest message is not the turn's last reply, so the chat's one live entry shows it.
            masterB.lastMessage = TrackerMessage(text: "Found **three** stale links. Checking `bin/` once more before I remove anything, then I will run the tests.", at: now.addingTimeInterval(-30), isFinal: false)
        case .scrying?, .silentScrying?:
            // The same mid-turn message (or none) with a web tool in flight: the live line reads Scrying....
            masterB.lastMessage = turn == .scrying ? TrackerMessage(text: "Found **three** stale links. Checking `bin/` once more before I remove anything, then I will run the tests.", at: now.addingTimeInterval(-30), isFinal: false) : nil
            masterB.cast = TrackerCast(tool: "WebFetch", startedAt: now.addingTimeInterval(-2), typicalMS: 6000)
        case .ended?:
            masterB.state = "done"
            masterB.elapsedSince = nil
            masterB.lastMessage = TrackerMessage(text: finalReply, at: now.addingTimeInterval(-600), isFinal: true)
        case nil:
            break
        }
        let worker1 = session("qm-22345678-w1", (v10 ? "Worker Title" : "worker-title-work"), role: "worker", parent: masterB.id, state: "working", agent: "claude", model: "claude-sonnet-5-5", effort: "high")
        let worker2 = session("qm-22345678-w2", (v10 ? "Worker Title" : "worker-title-work"), role: "worker", parent: masterB.id, state: "done", agent: "claude", model: "claude-sonnet-5-5", effort: "high")
        let worker3 = session("qm-22345678-w3", "Worker Title", role: "worker", parent: masterB.id, state: "working", agent: "codex", model: "gpt-5-6-sol", effort: "xhigh", mode: "tui")
        let worker4 = session("qm-22345678-w4", (v10 ? "Worker Title" : "worker-title-work"), role: "worker", parent: masterB.id, state: "working", agent: "claude", model: "claude-sonnet-5-5", effort: "high")
        let worker5 = session("qm-22345678-w5", (v10 ? "Worker Title" : "worker-title-work"), role: "worker", parent: masterB.id, state: "working", agent: "claude", model: "claude-sonnet-5-5", effort: "high")
        let worker6 = session("qm-22345678-w6", (v10 ? "Worker Title" : "worker-title-work"), role: "worker", parent: masterB.id, state: "working", agent: "codex", model: "gpt-5-6-sol", effort: "xhigh")
        let masterC = session("qm-32345678", "Memory Feature v2", role: "master", state: "done", agent: "codex", model: "gpt-5-6-sol", effort: "xhigh", sessionClass: "paladin", project: "Questmaster", color: "orange")
        let workerC = session("qm-32345678-w1", (v10 ? "Worker Title" : "worker-title-work"), role: "worker", parent: masterC.id, state: "working", agent: "claude", model: "claude-sonnet-5-5", effort: "high", project: "Questmaster", color: "orange")
        let workerC2 = session("qm-32345678-w2", "Review Schema", role: "worker", parent: "qm-32345678", state: "blocked", agent: "claude", model: "claude-sonnet-5-5", effort: "high", project: "Questmaster", color: "orange")
        let workerC3 = session("qm-32345678-w3", "Port Hooks", role: "worker", parent: "qm-32345678", state: "error", agent: "claude", model: "claude-sonnet-5-5", effort: "high", project: "Questmaster", color: "orange")
        let worker7 = session("qm-22345678-w7", "Draft Changelog", role: "worker", parent: masterB.id, state: "idle", agent: "claude", model: "claude-sonnet-5-5", effort: "high")
        let worker8 = session("qm-22345678-w8", "Bump Dependencies", role: "worker", parent: masterB.id, state: "stopped", agent: "claude", model: "claude-sonnet-5-5", effort: "high")
        let masterE = session("qm-52345678", "Release Notes", role: "master", state: "done", agent: "claude", model: "claude-opus-5-5", effort: "high", sessionClass: "bard", project: "Scry", color: "indigo")
        let workerE1 = session("qm-52345678-w1", "Write Notes", role: "worker", parent: masterE.id, state: "done", agent: "claude", model: "claude-sonnet-5-5", effort: "high", project: "Scry", color: "indigo")
        let workerE2 = session("qm-52345678-w2", "Check Links", role: "worker", parent: masterE.id, state: "done", agent: "claude", model: "claude-sonnet-5-5", effort: "high", project: "Scry", color: "indigo")
        let workerE3 = session("qm-52345678-w3", "Tag Release", role: "worker", parent: masterE.id, state: "idle", agent: "claude", model: "claude-sonnet-5-5", effort: "high", project: "Scry", color: "indigo")
        let masterF = session("qm-62345678", "Search Index Rebuild", role: "master", state: "working", agent: "claude", model: "claude-opus-5-5", effort: "high", sessionClass: "wizard", project: "Scry", color: "indigo")
        let masterD = session("qm-42345678", "Performance Tuning", role: "master", state: "working", agent: "claude", model: "claude-opus-5-5", effort: "high", sessionClass: "rogue", project: "Questmaster", color: "orange")
        func feedLine(_ id: String, worker: String, _ kind: WorkerChatLineKind, _ segments: [WorkerChatSegment]) -> WorkerChatLine {
            WorkerChatLine(id: id, time: "08:20", agent: "claude", segments: segments, workerID: worker, kind: kind, showsName: false)
        }
        func workerFeed(_ worker: String) -> [WorkerChatLine] {
            (0..<workerFeedRepeats).flatMap { round in
                [
                    feedLine("\(worker)-\(round)-1", worker: worker, .orders, [WorkerChatSegment("[\(WorkerChatLineBuilder.ordersItem)] ", .rarity(.epic)), WorkerChatSegment(lorem, .normal)]),
                    feedLine("\(worker)-\(round)-2", worker: worker, .speech, [WorkerChatSegment(lorem, .normal)]),
                    feedLine("\(worker)-\(round)-3", worker: worker, .cast, [WorkerChatSegment("[Bash](x2) [Edit](x4)", .rarity(.common)), WorkerChatSegment(" swift test --package-path app", .normal)]),
                    feedLine("\(worker)-\(round)-4", worker: worker, .report, [WorkerChatSegment("[\(WorkerChatLineBuilder.reportItem)] ", .rarity(.rare)), WorkerChatSegment(lorem, .normal)]),
                    feedLine("\(worker)-\(round)-5", worker: worker, .speech, [WorkerChatSegment("[Rest]", .done), WorkerChatSegment(" 7m12s ·", .muted), WorkerChatSegment(" " + lorem, .normal)]),
                ]
            }
        }
        /// The log entries of the v8 design's worker rows (the Master Focus frame) and of two more: many entries, and three long ones.
        func designFeed(_ worker: String) -> [WorkerChatLine] {
            func id(_ n: Int) -> String { "\(worker)-d\(n)" }
            let status = { (n: Int, _ state: String, _ style: WorkerChatSegment.Style) in
                feedLine(id(n), worker: worker, .uncut, [WorkerChatSegment("[\(state)]", style)])
            }
            let cast = feedLine(id(1), worker: worker, .cast, [WorkerChatSegment("[Bash](x2) [Edit](x4)", .rarity(.common)), WorkerChatSegment(" swift test --package-path app", .normal)])
            let say = feedLine(id(2), worker: worker, .speech, [WorkerChatSegment(lorem, .normal)])
            let report = feedLine(id(3), worker: worker, .report, [WorkerChatSegment("[\(WorkerChatLineBuilder.reportItem)] ", .rarity(.rare)), WorkerChatSegment(lorem, .normal)])
            if v10, ["qm-32345678-w1", "qm-22345678-w5", "qm-22345678-w6"].contains(worker) {
                return [status(0, "Awoken", .working), say]
            }
            switch worker {
            case "qm-22345678-w7": return [say, feedLine(id(7), worker: worker, .uncut, [WorkerChatSegment("[Idle]", .muted)])]
            case "qm-22345678-w8": return [say, feedLine(id(8), worker: worker, .uncut, [WorkerChatSegment("[Stopped]", .muted)])]
            case "qm-32345678-w2": return [say, status(9, "Blocked", .blocked)]
            case "qm-32345678-w3": return [cast, status(10, "Error", .blocked)]
            case "qm-52345678-w1", "qm-52345678-w2": return [report, status(4, "Rest", .done)]
            case "qm-52345678-w3": return [say]
            case "qm-22345678-w1": return [status(0, "Awoken", .working), say]
            case "qm-22345678-w2": return [report, status(4, "Rest", .done)]
            case "qm-22345678-w3": return [cast, feedLine(id(5), worker: worker, .uncut, [WorkerChatSegment("[Summon]", .rarity(.common)), WorkerChatSegment(" Familiar", .normal), WorkerChatSegment(" 2m05s", .muted)])]
            case "qm-22345678-w4": return [feedLine(id(6), worker: worker, .orders, [WorkerChatSegment("[\(WorkerChatLineBuilder.ordersItem)] ", .rarity(.epic)), WorkerChatSegment(lorem, .normal)]), say]
            case "qm-22345678-w5": return [cast, say, cast, report, status(4, "Rest", .done)]
            default: return [say, report, say]
            }
        }
        func rowFeed(_ worker: String) -> [WorkerChatLine] {
            designRows ? designFeed(worker) : workerFeed(worker)
        }
        func row(_ session: TrackerSession, _ kind: DashboardRowKind, _ pulls: [PullRequestDisplayRow]) -> DashboardRow {
            DashboardRow(
                session: session, kind: kind,
                lines: kind == .master ? [] : Array(rowFeed(session.id).suffix(DashboardModel.workerEntryLimit)),
                message: kind == .master ? DashboardPlainText.strip(session.lastMessage?.text ?? session.narration) : "",
                messageIsFinal: session.lastMessage?.isFinal ?? false,
                runtime: [ModelDisplayName.name(for: session.model), session.reasoningEffort], pullRequests: pulls,
                groupColor: DashboardGroupColor(sessionColor: session.displayColor)
            )
        }
        func group(_ project: String, _ master: TrackerSession, _ own: [PullRequestDisplayRow], _ workers: [(TrackerSession, [PullRequestDisplayRow])]) -> DashboardGroup {
            DashboardGroup(
                projectName: project, master: row(master, .master, own),
                workers: workers.map { row($0.0, .worker, $0.1) }
            )
        }
        let v10Groups = [
            group("Dotfiles", masterA, [pull(97612), pull(97613, review: "changes_requested", ci: "failure", author: "john-doe", conflicts: true)], []),
            group("Dotfiles", masterB, [pull(97621, author: "alexivison")], [
                (worker1, [pull(97614, author: "alexivison"), pull(97615)]), (worker2, [pull(97616, state: "merged")]),
                (worker3, [pull(97631, author: "alexivison", draft: true), pull(97632, review: "changes_requested", ci: "failure")]), (worker4, []),
                (worker7, []), (worker8, []),
            ]),
            group("Questmaster", masterC, [pull(97630, author: "john-doe")], [
                (workerC, [pull(97633), pull(97634, review: "changes_requested", ci: "failure")]), (workerC2, []), (workerC3, [pull(97635, ci: "failure", conflicts: true)]),
            ]),
            group("Questmaster", masterD, [], [(worker5, []), (worker6, [])]),
            group("Scry", masterE, [pull(97640, state: "merged"), pull(97641, state: "merged")], [
                (workerE1, [pull(97642, state: "merged")]), (workerE2, [pull(97643, state: "merged")]), (workerE3, []),
            ]),
            group("Scry", masterF, [pull(97650, author: "alexivison"), pull(97651), pull(97652, draft: true), pull(97653, ci: "failure", conflicts: true), pull(97654, review: "changes_requested", ci: "failure"), pull(97655, ci: "pending"), pull(97656, state: "merged"), pull(97657, author: "alexivison")], []),
        ]
        let allGroups = v10 ? v10Groups : [
            DashboardGroup(projectName: "Dotfiles", master: row(masterA, .master, [pull(97612), pull(97613, review: "changes_requested", ci: "failure", author: "john-doe")]), workers: []),
            DashboardGroup(projectName: "Dotfiles", master: row(masterB, .master, (1...5).map { pull(97620 + $0, author: designRows ? "alexivison" : nil) }), workers: [row(worker1, .worker, [pull(97614)]), row(worker2, .worker, []), row(worker3, .worker, (1...5).map { pull(97630 + $0, author: "alexivison") }), row(worker4, .worker, [])] + (designRows ? [row(worker5, .worker, [pull(97640)]), row(worker6, .worker, [])] : [])),
            DashboardGroup(projectName: "Questmaster", master: row(masterC, .master, [pull(97630)]), workers: [row(workerC, .worker, [])]),
            DashboardGroup(projectName: "Questmaster", master: row(masterD, .master, []), workers: []),
        ]
        let masterIdentities = Dictionary(uniqueKeysWithValues: [masterA, masterB, masterC, masterD, masterE, masterF].map { ($0.id, $0.repoIdentity) })
        let projectIDs = Set(projectFilters + [projectFilter].compactMap { $0 })
        var page = DashboardPage(groups: allGroups.filter { projectFilter == nil || masterIdentities[$0.master.id] == projectFilter })
        if !projectFilters.isEmpty {
            page = page.filtered(toProjects: Set(projectFilters))
        }
        if !statusFilter.isEmpty {
            page = page.filtered(toStatuses: Set(statusFilter))
        }
        let groups = page.groups
        // The page's filter bar over the list, with one Action ticked so the chip shows too.
        let dashboardStore = DashboardStore(calendar: calendar)
        // The sidebar: four listed projects in Settings' order, each with live masters, and two masters that need the user.
        func sidebarMaster(_ id: String, _ title: String, project: TrackerProject, state: String, score: Double) -> TrackerSession {
            TrackerSession(
                id: id, title: title, repoIdentity: project.id, repoName: project.name, displayColor: project.color, sessionClass: "rogue",
                agent: "claude", role: "master", state: state, elapsedSince: now.addingTimeInterval(-3600), healthScore: score
            )
        }
        let projects = [("Dotfiles", "green"), ("Questmaster", "orange"), ("Scry", "indigo"), ("Portfolio", "pink")].map {
            TrackerProject(id: "/p/\($0.0.lowercased())", name: $0.0, path: "/p/\($0.0.lowercased())", color: $0.1)
        }
        let sidebarSessions = [
            sidebarMaster("qm-31000001", "Dotfiles Tuning", project: projects[0], state: "working", score: 0.9),
            sidebarMaster("qm-31000002", "Performance Tuning", project: projects[1], state: "blocked", score: 0.7),
            sidebarMaster("qm-31000003", "Performance Tuning", project: projects[1], state: "working", score: 0.1),
            sidebarMaster("qm-31000004", "Scry Search", project: projects[2], state: "working", score: 0.8),
            sidebarMaster("qm-31000005", "Portfolio Polish", project: projects[3], state: "idle", score: 0.9),
        ]
        // Unrated quests (no size, no type) of the listed projects, oldest 1w, 5d, 1d, then a day apart; two rated ones the section leaves out.
        let questTitles = ["Retry a dropped socket", "Quest title that is long enough to be cut at the tail of its row", "Sort the tracker by age", "Show the model in the plate"]
        let ages = [8, 5, 1]
        var quests = (0..<unratedQuests).map { index -> QuestItem in
            let days = index < ages.count ? Double(ages[index]) : Double(1 + index % 4)
            return QuestItem(
                id: "qst-\(index)", content: questTitles[index % questTitles.count], projectID: projects[index % 3].id,
                createdAt: ISO8601DateFormatter().string(from: now.addingTimeInterval(-days * 86400 - 600))
            )
        }
        if unratedQuests > 0 {
            quests.append(QuestItem(id: "qst-sized", content: "Rated by size", size: "S", projectID: projects[0].id, createdAt: "2026-11-01T10:00:00Z"))
            quests.append(QuestItem(id: "qst-typed", content: "Rated by type", types: ["bug"], projectID: projects[1].id, createdAt: "2026-11-02T10:00:00Z"))
        }
        var sidebarWorker = sidebarSessions[0]
        sidebarWorker.role = "worker"
        sidebarWorker.parentID = sidebarSessions[0].id
        let sidebarWorkers = [("qm-31000011", "done"), ("qm-31000012", "idle"), ("qm-31000013", "error")].map { id, state -> TrackerSession in
            var worker = sidebarWorker
            worker.id = id
            worker.state = state
            return worker
        }
        _ = dashboardStore.sync(repos: [TrackerRepo(id: "r", name: "r", sessions: sidebarSessions + sidebarWorkers)], projects: projects, quests: quests, usageLimits: usageLimits, isVisible: false)
        if usageRefreshing, let row = DashboardLimits.rows(for: usageLimits, now: now).first {
            dashboardStore.usageRefresh.onRequest = { _ in }
            dashboardStore.usageRefresh.start(row)
        }
        dashboardStore.navigator.update(sidebar: dashboardStore.sidebar.stops)
        for id in projectIDs {
            dashboardStore.toggleProjectFilter(id)
        }
        for bucket in statusFilter {
            dashboardStore.toggleStatusFilter(bucket)
        }
        // The keys in the sidebar, `sidebarCursorSteps` rows down (as j presses them).
        if let steps = sidebarCursorSteps {
            dashboardStore.navigator.focus(.sidebar)
            for _ in 0..<steps {
                _ = dashboardStore.navigator.handle(Keymap.KeyPress(keyCode: 0, character: "j", modifiers: []))
            }
        }
        if let message = WorkerLogAction.allCases.firstIndex(of: .message) {
            dashboardStore.toggleAction(at: message)
        }
        // The pane shows `shownRowID`, else the cursor's row; the cursor's outline is drawn on `cursorRowID`.
        let shownID = shownRowID ?? cursorRowID
        let shownGroupID = page.entries.first { $0.id == shownID }?.groupID
        let cursorEntry = page.entries.first { $0.id == shownID }
        // The master's conversation: the user's words and the agent's final replies, one with Markdown.
        func said(_ role: ConversationRole, _ minutesAgo: Int, _ text: String, queued: Bool = false, takenMinutesAfter: Int? = nil) -> ConversationEntry {
            let at = now.addingTimeInterval(-Double(minutesAgo) * 60)
            return ConversationEntry(role: role, text: text, at: at, queued: queued, takenAt: takenMinutesAfter.map { at.addingTimeInterval(Double($0) * 60) })
        }
        let receiptEntries = receipts ? [
            said(.user, 6, "Also bump the version.", queued: true, takenMinutesAfter: 1),
            said(.user, 3, "And update the changelog when you can.", queued: true),
        ] : []
        // The user's messages with each receipt: taken, queued, and the sends the conversation does not hold yet.
        let designEntries = [
            said(.user, 30, "Lorem ipsum dolor sit amet, consectetur adipiscing elit.\nSed in purus vel risus tincidunt tincidunt."),
            said(.agent, 28, longMessage),
        ]
        // The readable-Log fixture: user bubbles, replies, one with a Markdown table between paragraphs.
        let readableEntries = [
            said(.user, 40, "Which of the three build modes is the slowest, and how much does each cost?", takenMinutesAfter: 0),
            said(.agent, 38, "I timed all three on a cold cache. Here is what I measured:\n\n| Mode | Cold | Warm |\n| --- | --- | --- |\n| debug | 41 s | 6 s |\n| release | 118 s | 22 s |\n| bench | 163 s | 31 s |\n\nRelease is the one to watch: the warm build still takes **22 seconds** because the linker reruns every time."),
            said(.user, 20, "Can you cut the linker time? Start with release.", takenMinutesAfter: 1),
        ]
        // The bubble fixture: each bubble's fill against the code and the table inside it, the user's with a code block and the agent's with a block and a table.
        let bubbleEntries = [
            said(.user, 40, "Why does `make test` fail here? I get this:\n\n```\nFAIL internal/serve 0.41s\n```", takenMinutesAfter: 0),
            said(.agent, 38, "The `serve` package fails on a stale golden. Regenerate it:\n\n```\ngo test ./internal/serve -update\n```\n\n| Package | Before | After |\n| --- | --- | --- |\n| serve | FAIL | ok |\n| state | ok | ok |"),
            said(.user, 20, "Thanks. Run the whole suite once more.", takenMinutesAfter: 1),
            said(.agent, 18, "Running it now: **all green** so far, `serve` and `state` done."),
        ]
        let conversation = bubbleChat ? bubbleEntries : readableChat ? readableEntries : designChat ? designEntries : withConversation ? [
            said(.user, 50, "Clean up the symlinks in the dotfiles repo."),
            said(.agent, 48, longMessage),
            said(.user, 30, "Lorem ipsum dolor sit amet, consectetur adipiscing elit.\nSed in purus vel risus tincidunt tincidunt."),
            said(.agent, 28, "On it. I found **three** stale links and will remove them in `bin/`."),
            said(.user, 12, "Go ahead, then run the tests.", takenMinutesAfter: 0),
            said(.agent, 10, finalReply),
        ] + receiptEntries : []
        func pendingText(_ state: DashboardPendingSend.State) -> String {
            switch state {
            case .sending: "Run the full suite once more."
            case .sent: "Thanks, ship it when green."
            case .held, .failed: "Retry the deploy now."
            }
        }
        let pane = cursorEntry.map { entry -> DashboardPane in
            // The Artifacts section: the group's artifacts for a master (seven, so five show and the `+2` says the rest), a worker's own (two).
            func artifact(_ title: String, kind: String, day: String, missing: Bool = false) -> DashboardPaneArtifact {
                DashboardPaneArtifact(
                    artifact: ArtifactReference(kind: kind, path: "/tmp/\(title).\(kind)", label: title, addedAt: "\(day)T09:00:00Z", missing: missing),
                    date: day, projectName: entry.projectName, projectColor: "green"
                )
            }
            let artifactRows = [
                artifact("Tracker rearrangement renders and SVG diffs", kind: "image", day: "2026-04-05"),
                artifact("Session health research notes", kind: "markdown", day: "2026-04-04"),
                artifact("Pane layout comparison", kind: "html", day: "2026-04-03"),
                artifact("A title long enough that it has to be cut off at the pane's right edge and end in an ellipsis", kind: "html", day: "2026-04-02"),
                artifact("Removed report", kind: "html", day: "2026-04-01", missing: true),
            ]
            let artifacts = entry.row.kind == .master ? DashboardPaneArtifacts(rows: artifactRows, total: 7) : DashboardPaneArtifacts(rows: Array(artifactRows.prefix(2)), total: 2)
            let isMaster = entry.row.kind == .master
            let sends = pendingSends.enumerated().map {
                DashboardPendingSend(id: $0.offset, text: pendingText($0.element), at: now.addingTimeInterval(-Double(pendingSends.count - $0.offset) * 20), state: $0.element)
            }
            let made = DashboardPane.make(
                entry: entry, workerLines: isMaster ? [] : workerFeed(entry.id),
                group: isMaster ? groups.first { $0.id == entry.groupID } : nil,
                conversation: isMaster ? conversation : [],
                pending: isMaster ? sends : [],
                artifacts: artifacts,
                calendar: calendar
            )
            return paneLogPhase == .ready ? made : made.with(logPhase: paneLogPhase)
        }
        // The message field: the draft of the selected session, and the reply to a send of it.
        let compose = DashboardCompose()
        if let shownID {
            compose.setDraft(draft, for: shownID)
            if let sendReply {
                _ = compose.begin(sessionID: shownID)
                compose.finish(sessionID: shownID, result: .success(sendReply))
            } else if sending {
                _ = compose.begin(sessionID: shownID)
            }
        }
        let composeBinding = DashboardComposeBinding(
            compose: compose, focused: keysInMessageField || !draft.isEmpty, onKey: { _ in .type }, onSend: {}, onLeave: {}, onFocusChanged: { _ in false }
        )
        // The figure beside the field plays the selected session's poses from the rows of a store the page shows: the fixture's sessions.
        let figureStore = DashboardStore(calendar: calendar)
        _ = figureStore.sync(
            repos: [TrackerRepo(id: "figure", name: "figure", sessions: [masterA, masterB, masterC, masterD, masterE, masterF, worker1, worker2, worker3, worker4, worker5, worker6, worker7, worker8, workerC, workerC2, workerC3, workerE1, workerE2, workerE3])],
            isVisible: true
        )
        let paneView = DashboardPaneView(
            pane: pane, store: figureStore, hasKeys: paneCursor != nil, cursor: paneCursor, compose: composeBinding,
            onOpenPullRequest: { _ in }, onOpenPullRequestDiff: { _, _ in }, previewHoveredMore: moreHovered
        )
        // The columns of a page of `pageWidth`, as the real page lays them out (the `.rows` part stands alone at 1547 wide).
        let plan = DashboardPageGeometry.plan(pageWidth: Double(pageWidth), sidebarWanted: true, terminalOpen: false, columnOpen: true, viewerOpen: viewerOpen)
        let sidebarShown = plan.sidebarShown
        let columnWidth = CGFloat(plan.columnWidth)
        let listWidth = part == .rows ? 1547 - 2 * DashboardLayout.inset : CGFloat(plan.listWidth)
        // The rows keep their natural height: a stack in a fixed frame squeezes them, and a squeezed Text drops a line.
        let rowViews = VStack(alignment: .leading, spacing: 0) {
            ForEach(page.groups) { group in
                DashboardGroupView(
                    group: group,
                    cursorRow: group.rows.first { $0.id == cursorRowID }?.id,
                    shownRow: group.rows.first { $0.id == shownID }?.id,
                    groupLit: DashboardLook.groupIsLit(containsShown: group.id == shownGroupID, modalDrawn: false),
                    areaFocused: !keysInMessageField,
                    listWidth: listWidth,
                    hoveredRow: hoveredRowID,
                    topGap: group.id != page.groups.first?.id ? DashboardLayout.groupGap : 0,
                    onClick: { _, _ in }
                )
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        return Group {
            switch part {
            case .pane:
                paneView
            case .sidebar:
                DashboardSidebarView(store: dashboardStore, navigation: NavigationStore(), onJump: { _ in }, previewLimitsHovered: limitsHovered)
                    .padding(DashboardLayout.inset)
                    .frame(height: pageHeight, alignment: .topLeading)
                    .background(AppPalette.window.swiftUI)
            case .plates:
                // The three plates (the master's and a worker's in the pane, a worker's in a row), for the zoomed crops of their right ends.
                let drawn = { (id: String) in page.entries.first { $0.id == id }!.row.drawn }
                VStack(alignment: .leading, spacing: DashboardLayout.inset) {
                    DashboardMasterPlate(drawn: drawn("qm-22345678"), projectName: "Dotfiles", width: DashboardLayout.paneContentWidth)
                    DashboardWorkerPlate(drawn: drawn("qm-22345678-w1"), width: DashboardLayout.paneContentWidth)
                }
                .padding(DashboardLayout.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(AppPalette.window.swiftUI)
            case .rows:
                rowViews.padding(DashboardLayout.inset).background(AppPalette.window.swiftUI)
            case .page:
                HStack(alignment: .top, spacing: DashboardLayout.columnGap) {
                    if sidebarShown {
                        DashboardSidebarView(store: dashboardStore, navigation: NavigationStore(), onJump: { _ in }, previewLimitsHovered: limitsHovered)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        DashboardSummaryBar(store: dashboardStore)
                            .padding(.bottom, DashboardLayout.summaryBarGap)
                        rowViews
                    }
                    .frame(width: listWidth, alignment: .topLeading)
                    .clipped()
                    if viewerOpen {
                        DashboardArtifactsPanel(store: dashboardViewerPreviewStore(calendar: calendar), hasKeys: true, width: columnWidth, onAction: { _, _ in }, onOpenURL: { _ in })
                    } else {
                        paneView
                    }
                }
                .padding(DashboardLayout.inset)
                .frame(width: pageWidth, height: pageHeight, alignment: .topLeading)
                .clipped()
                .background(AppPalette.window.swiftUI)
            }
        }
    }
}

extension RenderPreview {
    /// An invented reading, its times counted from now: `fiveHour` and `weekly` are each the percent and the hours to the reset.
    static func limitsFixture(fiveHour: (Int, Double)?, weekly: (Int, Double)?, seenMinutesAgo: Double = 1) -> [AccountUsage] {
        let now = Date()
        func window(_ reading: (Int, Double)?) -> AccountUsage.Window? {
            reading.map { percent, hours in
                AccountUsage.Window(usedPercent: percent, resetsAt: now.addingTimeInterval(hours * 3600), observedAt: now.addingTimeInterval(-seenMinutesAgo * 60))
            }
        }
        return [AccountUsage(account: "claude", fiveHour: window(fiveHour), weekly: window(weekly))]
    }

    /// `RENDER_ONLY=dashboard-limits-normal,...` (each file stem): the sidebar's Limits section in each state, the sidebar with it at a tall and a short height, the page,
    /// and the row under the pointer and while its usage is being read.
    @MainActor
    static func renderDashboardLimits(to outputDir: String, render: (AnyView, CGSize, String) -> Void) {
        let states: [(String, [AccountUsage])] = [
            ("normal", limitsFixture(fiveHour: (44, 3), weekly: (16, 120))),
            ("near-full", limitsFixture(fiveHour: (91, 3), weekly: (29, 120))),
            ("full", limitsFixture(fiveHour: (100, 3), weekly: (80, 20))),
            ("stale", limitsFixture(fiveHour: (44, 3), weekly: (16, 120), seenMinutesAgo: 40)),
            ("five-hour-over", limitsFixture(fiveHour: (91, -0.2), weekly: (33, 120), seenMinutesAgo: 40)),
            ("weekly-only", limitsFixture(fiveHour: nil, weekly: (33, 120))),
            ("both-over", limitsFixture(fiveHour: (91, -1), weekly: (33, -1))),
        ]
        let width = DashboardLayout.sidebarWidth + 2 * DashboardLayout.inset
        for (name, limits) in states {
            for (suffix, height) in [("", CGFloat(700)), ("-short", CGFloat(360))] {
                let view = dashboardPreviewView(pageHeight: height, usageLimits: limits, part: .sidebar)
                render(AnyView(view), CGSize(width: width, height: height), "\(outputDir)/dashboard-limits-\(name)\(suffix).png")
            }
        }
        for (name, limits) in [("", states[0].1), ("stale-", states[3].1)] {
            for (state, hovered, refreshing) in [("hover", true, false), ("refreshing", false, true)] {
                let view = dashboardPreviewView(pageHeight: 360, usageLimits: limits, limitsHovered: hovered, usageRefreshing: refreshing, part: .sidebar)
                render(AnyView(view), CGSize(width: width, height: 360), "\(outputDir)/dashboard-limits-\(name)\(state).png")
            }
        }
        let page = dashboardPreviewView(pageWidth: 1962, pageHeight: 1075, usageLimits: states[0].1, part: .page)
        render(AnyView(page), CGSize(width: 1962, height: 1075), "\(outputDir)/dashboard-limits-page.png")
    }
}

/// Which part of the Dashboard a preview shows: the whole page, the detail pane alone (as the design frames show it), the list's rows alone, the plates alone or the sidebar alone.
/// A master's turn in the preview: running (its latest message is a mid-turn one, the chat's live entry) or ended (the latest message is the turn-end reply).
enum DashboardPreviewTurn {
    case running, ended, scrying, silentScrying
}

enum DashboardPreviewPart {
    case page, pane, rows, plates, sidebar
}

/// A store whose Artifacts panel shows one artifact's viewer, for the render of the wide column: one master with one artifact, the viewer open on it.
@MainActor
private func dashboardViewerPreviewStore(calendar: Calendar) -> DashboardStore {
    let directory = NSTemporaryDirectory() + "dashboard-viewer-preview"
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    let path = directory + "/report.md"
    try? "# Pane layout comparison\n\nThe artifact's viewer, in the right column.\n".write(toFile: path, atomically: true, encoding: .utf8)
    let artifact = ArtifactReference(kind: "markdown", path: path, label: "Pane layout comparison", sessionID: "m", projectID: "p", addedAt: "2026-12-14T09:00:00Z", id: "viewer-preview", sessionIDs: ["m"])
    let store = DashboardStore(calendar: calendar)
    let master = TrackerSession(id: "m", title: "m", repoIdentity: "/p", repoName: "Dotfiles", agent: "claude", role: "master", state: "idle", artifacts: [artifact])
    _ = store.sync(repos: [TrackerRepo(id: "r", name: "r", sessions: [master])], isVisible: true)
    store.navigator.openArtifact(artifact.id)
    return store
}

#endif
