import Foundation
import QuestmasterCore

struct ContractFixtureTests {
    static func run() {
        do {
            try payloadFixturesDecode()
            try envelopeFixturesDecode()
            let hookUpdate = try requireUpdate("tmux_hook_notification_event.json").tmuxHooks
            expect(hookUpdate?.refresh == false, "a named hook should be scoped to its server")
            expect(hookUpdate?.notifications.first?.server == "questmaster", "tmux hook server did not decode")
            expect(hookUpdate?.notifications.first?.name == "session-closed", "tmux hook name did not decode")
            let hookRefresh = try requireUpdate("tmux_hook_refresh_event.json").tmuxHooks
            expect(hookRefresh?.refresh == true && hookRefresh?.notifications.isEmpty == true, "tmux hook refresh did not decode")
            try agentAvailabilityFixturesMatch()
            try projectMemoryEditFixturesMatch()
            try projectDeleteFixturesMatch()
            try memorySwitchFixturesMatch()
            try healthSettingsFixturesMatch()
            let emptyCounts = try JSONDecoder().decode(PullRequestCounts.self, from: Data("{}".utf8))
            expect(emptyCounts == PullRequestCounts(), "omitted PR counts should default to zero")
            let sparseCounts = try JSONDecoder().decode(PullRequestCounts.self, from: Data(#"{"merged":2,"future":7}"#.utf8))
            expect(sparseCounts == PullRequestCounts(merged: 2), "sparse PR counts should ignore unknown keys")
            print("ContractFixtureTests: all tests passed")
        } catch {
            fail("contract fixtures threw \(error)")
        }
    }

    private static func payloadFixturesDecode() throws {
        let tracker = try decodeFixture(TrackerSnapshot.self, "tracker_payload.json")
        guard let session = tracker.repos.first?.sessions.first else {
            fail("tracker session missing")
        }
        expect(session.id == "qm-demo", "tracker session id did not decode")
        expect(session.repoIdentity == "/tmp/questmaster/.git", "tracker repo identity did not decode")
        expect(session.repoColor == "green", "tracker repo color did not decode")
        expect(session.displayColor == "violet", "tracker display color did not decode")
        expect(session.sessionClass == "wizard", "tracker class did not decode")
        expect(session.workerCount == 1, "tracker worker count did not decode")
        expect(session.pullRequestsRev == "abcdef1234567890", "tracker PR revision did not decode")
        expect(session.pullRequestCounts == PullRequestCounts(conflicts: 1, open: 2, draft: 1, merged: 3, closed: 4), "tracker PR counts did not decode")
        expect(session.duration == "0:02:00", "tracker elapsed_ms did not decode")
        expect(session.artifacts.first?.label == "Plan", "tracker artifact did not decode")
        expect(session.narration == "It seems that something is still ...", "tracker narration did not decode")
        expect(session.piProgress.isEmpty, "missing Pi progress should decode as empty")
        expect(session.healthScore == 0.2 && session.healthScoreReason == "context 183K of 250K", "tracker health score and reason did not decode")
        expect(session.mode == "tui" && session.model.isEmpty && session.reasoningEffort.isEmpty, "a TUI row's mode did not decode, or it gained a model")
        guard let headless = tracker.repos.flatMap(\.sessions).first(where: { $0.id == "qm-claude" }) else {
            fail("headless tracker session missing")
        }
        expect(headless.mode == "headless", "tracker mode did not decode")
        expect(headless.healthScore == nil && headless.healthScoreReason.isEmpty, "a row with no health object should decode with no score")
        expect(headless.model == "claude-sonnet-5-5" && headless.reasoningEffort == "medium", "tracker model and reasoning_effort did not decode")
        expect(headless.requestedModel == "sonnet" && headless.requestedReasoningEffort == "high", "tracker requested_model and requested_reasoning_effort did not decode")
        expect(session.requestedModel.isEmpty && session.requestedReasoningEffort.isEmpty, "a row that took its defaults gained a launch request")
        expect(HeadlessJump.needsTUI(headless) && !HeadlessJump.needsTUI(session), "only the headless golden row needs the TUI")
        guard var pi = tracker.repos.flatMap(\.sessions).first(where: { $0.id == "qm-pi" }) else {
            fail("Pi tracker session missing")
        }
        expect(pi.requestedModel == "example-model" && pi.requestedReasoningEffort.isEmpty, "the Pi row's requested model did not decode on its own")
        expect(TrackerRowText.snippet(for: pi) == "Reviewing index changes", "the active Pi heading should appear on its plate")
        pi.state = "done"
        expect(TrackerRowText.snippet(for: pi) == "I will look at the changed files.", "the plate should return to narration after Pi finishes")
        expect(session.cast?.tool == "Bash" && session.cast?.typicalMS == 6000, "tracker cast did not decode")
        let castStart = Date(timeIntervalSince1970: 1_781_842_788.529)
        expect(abs((session.cast?.startedAt ?? .distantPast).timeIntervalSince(castStart)) < 0.001, "tracker cast started_at did not decode")
        expect(session.artifacts.count == 3, "row artifact count should stay scoped to qm-demo")
        expect(Set(session.artifacts.map(\.kind)) == Set(["html", "markdown", "image"]), "tracker artifact kinds did not decode")
        expect(tracker.artifacts.count == 4, "top-level tracker artifacts did not decode")
        expect(tracker.artifacts.first?.sessionID == "qm-demo", "top-level artifact session_id did not decode")
        expect(tracker.artifacts.first?.projectID == "/tmp/questmaster/.git", "top-level artifact project_id did not decode")
        expect(tracker.artifacts.contains { $0.sessionID == "qm-orphan" && $0.label == "Orphan" }, "top-level orphan artifact did not decode")
        expect(tracker.quests.count == 2, "top-level quests did not decode")
        expect(tracker.quests.first?.attachments.first == QuestAttachment(id: "att-00000000000000000000000000000001", name: "design.png", path: "/tmp/example-state/quest-files/att-00000000000000000000000000000001/design.png", size: 1024), "quest attachments did not decode")
        expect(tracker.quests.last?.attachments.isEmpty == true, "omitted attachments should decode as empty")
        expect(tracker.quests.first?.projectPath == "/tmp/questmaster/worktrees/app-contract", "quest project_path did not decode")
        let taggedQuest = tracker.quests.first { $0.id == "qst-1781842800" }
        expect(taggedQuest?.types == ["bug", "research"] && taggedQuest?.size == "M", "quest tags did not decode")
        let untaggedQuest = tracker.quests.first { $0.id == "qst-1781842860" }
        expect(untaggedQuest?.types.isEmpty == true && untaggedQuest?.size.isEmpty == true, "untagged quest defaults did not decode")
        expect(tracker.quests.contains { $0.id == "qst-1781842860" }, "second quest did not decode")
        expect(tracker.projects.first?.id == "/tmp/questmaster/.git", "tracker project id did not decode")
        expect(tracker.projects.first?.path == "/tmp/questmaster", "tracker project path did not decode")
        expect(tracker.unlistedFolders == [TrackerUnlistedFolder(path: "/tmp/questmaster/loose-notes", sessionCount: 2)], "tracker unlisted folders did not decode")
        let memorySwitch = try decodeFixture(TrackerSnapshot.self, "tracker_memory_switch_payload.json")
        expect(memorySwitch.memoryDisabled, "the tracker's memory_disabled should decode as memory off")
        expect(memorySwitch.projects.map(\.memoryDisabled) == [true, false], "each project's memory_disabled should decode, with an omitted key meaning memory on")

        expect(tracker.healthLimitTokens == 250_000, "the tracker's health_limit_tokens did not decode")
        expect(memorySwitch.healthLimitTokens == 175_000, "a saved health limit did not decode")

        let suggestions = try decodeFixture(DirSuggestFixture.self, "dir_suggest_payload.json")
        expect(suggestions.suggestions == ["/tmp/project-app", "/tmp/project-log"], "dir_suggest suggestions did not decode")
        expect(suggestions.recents == ["/tmp/project-app"], "dir_suggest recents did not decode")

        let models = try decodeFixture(ModelsFixture.self, "models_payload.json")
        expect(models.agent == "claude" && models.role == "master", "models agent/role did not decode")
        expect(models.defaultModel == "sonnet", "models role default did not decode")
        expect(models.source == "catalog", "models source did not decode")
        expect(models.models.count == 3, "models list did not decode")
        expect(models.models.first?.id == "opus", "models id did not decode")
        expect(models.models.first?.note == "alias · tracks Claude Opus 5", "models note did not decode")
        // The picker consumes the payload as SessionModelOption values, so the
        // wire rows must map onto that type without loss — every option must
        // be a real, concrete id, never the empty id that means "nothing
        // selected" in the form's own selection state.
        let options = models.models.map { SessionModelOption(id: $0.id, label: $0.label, note: $0.note ?? "") }
        expect(options.allSatisfy { !$0.id.isEmpty }, "resolved models must never carry an empty id")
        expect(options.last?.label == "claude-opus-9-unreleased", "models label did not decode")

        let reasoningEfforts = try decodeFixture(ReasoningEffortsFixture.self, "reasoning_efforts_payload.json")
        expect(reasoningEfforts.agent == "codex" && reasoningEfforts.role == "master", "reasoning_efforts agent/role did not decode")
        expect(reasoningEfforts.defaultEffort == "xhigh", "reasoning_efforts default did not decode")
        expect(reasoningEfforts.efforts == ["low", "medium", "high", "xhigh", "max"], "reasoning_efforts levels did not decode")
        // The picker consumes the payload as SessionReasoningEffortOption
        // values, so the wire rows must map onto that type without loss.
        let effortOptions = reasoningEfforts.efforts.map { SessionReasoningEffortOption(id: $0, label: $0) }
        expect(effortOptions.allSatisfy { !$0.id.isEmpty }, "resolved effort levels must never carry an empty id")
    }

    private static func envelopeFixturesDecode() throws {
        let tracker = try requireUpdate("tracker_event_envelope.json")
        expect(tracker.tracker?.repos.first?.sessions.first?.lastKind == "PreToolUse", "tracker event did not decode")
        expect(tracker.tracker?.quests.count == 2, "tracker event quests did not decode")

        let trackerResponse = try requireUpdate("tracker_response_envelope.json")
        expect(trackerResponse.tracker?.repos.first?.sessions.first?.id == "qm-demo", "tracker response did not decode")

        let workerFeed = try decodeFixture(WorkerFeedEnvelopeFixture.self, "worker_feed_response_envelope.json").data
        expect(workerFeed.entries.first?.workerID == "qm-worker", "worker_feed worker id did not decode")
        expect(workerFeed.entries.first?.kind == "status" && workerFeed.entries.first?.text == "working", "worker_feed entry did not decode")
        expect(workerFeed.entries.count == 7 && workerFeed.entries[1].kind == "action" && workerFeed.entries[1].text == "Bash", "worker_feed action did not decode")
        expect(workerFeed.entries[2].kind == "summon" && workerFeed.entries[2].text == "Explore", "worker_feed summon did not decode")
        expect(workerFeed.entries[3].kind == "dismiss" && workerFeed.entries[3].text == "Explore", "worker_feed dismiss did not decode")
        expect(workerFeed.entries[4].kind == "mode" && workerFeed.entries[4].text == "tui" && workerFeed.entries[4].reason == "jump", "worker_feed jump mode entry did not decode")
        expect(workerFeed.entries[5].kind == "mode" && workerFeed.entries[5].text == "headless" && workerFeed.entries[5].reason == "idle", "worker_feed idle mode entry did not decode")
        expect(workerFeed.entries[0].reason == nil && workerFeed.entries[3].reason == nil, "worker_feed reason should be absent on other kinds")
        expect(workerFeed.entries[6].kind == "guard" && workerFeed.entries[6].text == "git push --force origin main" && workerFeed.entries[6].reason == "git-force-push", "worker_feed guard entry did not decode")
        // The store draws a line for each golden entry of a kind it knows, the guard entry included.
        let feedStore = WorkerChatStore()
        let feedTracker = [
            TrackerSession(id: "qm-master", title: "Master", repoName: "Repo", role: "master"),
            TrackerSession(id: "qm-worker", title: "Worker", repoName: "Repo", agent: "claude", role: "worker", parentID: "qm-master"),
        ]
        if let request = feedStore.sync(selectedSessionID: "qm-master", sessions: feedTracker, isVisible: true) {
            _ = feedStore.receive(workerFeed, for: request)
        }
        expect(feedStore.lines.count == 7, "the store should build a line for every golden entry it knows, got \(feedStore.lines.count)")
        expect(feedStore.lines[2...3].map(\.action) == [.summon, .summon], "the golden's summon and dismiss lines should file under Summon, got \(feedStore.lines.map(\.action))")
        expect(feedStore.lines[4...5].map(\.action) == [.possession, .possession], "the golden's mode lines should file under Possession, got \(feedStore.lines.map(\.action))")
        let modeLines = feedStore.lines[4...5].map { $0.segments.dropFirst().map(\.text).joined() }
        expect(modeLines == [" Possessed by [Summoner's Will]", " Released from [Summoner's Will] (idle)"], "the golden's mode lines should read as possession and an idle release, got \(modeLines)")
        let guardLine = feedStore.lines[6]
        let guardText = guardLine.segments.dropFirst().map(\.text).joined()
        expect(guardLine.action == .status && guardText == " Blocked by [Guard]: git push --force origin main (git-force-push)", "the golden's guard entry should read as a blocked-call status line, got \(guardText)")
        expect(workerFeed.cursors["qm-worker"]?.offset == 128, "worker_feed cursor did not decode")
        expect(workerFeed.cursors["qm-worker"]?.fileID == "1:42", "worker_feed file identity did not decode")
        expect(workerFeed.hasMore["qm-worker"] == true, "worker_feed has_more did not decode")
        expect(workerFeed.errors?["qm-other"] == "permission denied", "worker_feed errors did not decode")

        try workerFeedThinkingFixturesMatch()

        let pulls = try decodeFixture(PullRequestsResponse.self, "pull_requests_response_envelope.json")
        expect(pulls.data.first?.key == "github.com/owner/repo#42", "pull_requests key did not decode")
        expect(pulls.data.first?.host == "github.com" && pulls.data.first?.owner == "Owner" && pulls.data.first?.repo == "Repo" && pulls.data.first?.number == 42, "pull_requests display fields did not decode")
        expect(pulls.data.first?.watchers.first?.sessionID == "qm-demo" && pulls.data.first?.watchers.first?.addedAt == "2026-06-19T04:20:00Z", "pull_requests watcher did not decode")
        let status = pulls.data.first?.status
        expect(status?.title == "Ready to merge" && status?.url == "https://github.com/owner/repo/pull/42", "pull_requests title/url did not decode")
        expect(status?.state == .open && status?.draft == false && status?.headSHA == "abc123", "pull_requests state/draft/head did not decode")
        expect(status?.updatedAt == "2026-06-19T04:20:00Z" && status?.changedAt == "2026-06-19T04:20:00Z", "pull_requests timestamps did not decode")
        expect(status?.additions == 0 && status?.deletions == 0, "pull_requests counters did not decode")
        expect(status?.review == .approved && status?.ci == .success && status?.stale == false, "pull_requests looks did not decode")
        expect(status?.author == nil, "pull_requests author should be omitted for the viewer's own PR")
        expect(pulls.data[1].status?.inaccessibleReason == .saml && pulls.data[1].status?.state == nil, "pull_requests inaccessible status did not decode")
        let commented = pulls.data.last?.status
        expect(commented?.review == .commented && commented?.author == "example-author" && commented?.ci == .pending, "pull_requests commented review and author did not decode")
        expect(commented?.conflicts == true && status?.conflicts == nil, "pull_requests should decode optional conflicts")

        let request = try decodeFixture(PRRefreshRequestFixture.self, "pr_refresh_request.json")
        expect(request.method == "pr.refresh" && request.data.sessionID == "qm-demo", "pr.refresh request did not decode")
        expect(request.data.keys == ["github.com/owner/repo#42"], "pr.refresh keys did not decode")
        let wake = try decodeFixture(PRRefreshRequestFixture.self, "pr_refresh_wake_request.json")
        expect(wake.method == "pr.refresh" && wake.data.sessionID == nil && wake.data.wait == false, "pr.refresh wake did not decode")
        expect(wake.data.keys == ["github.com/owner/repo#42"], "pr.refresh wake key did not decode")
        // The Watcher dock's r: its own request builder must send exactly this payload.
        let whole = try decodeFixture(PRRefreshRequestFixture.self, "pr_refresh_session_request.json")
        expect(whole.method == "pr.refresh" && whole.data.sessionID == "qm-demo" && whole.data.keys == nil && whole.data.wait == true, "pr.refresh session request did not decode")
        let store = PullRequestStore()
        _ = store.sync(
            selectedSessionID: "qm-demo",
            sessions: [TrackerSession(id: "qm-demo", title: "Demo", repoName: "Demo", role: "master", pullRequestsRev: "1")],
            isVisible: true
        )
        guard case .refresh(let built)? = store.handle(.refresh) else {
            expect(false, "r should ask for a refresh")
            return
        }
        let sent = built.jsonObject(id: "pr-refresh-session-request")
        let golden = try JSONSerialization.jsonObject(with: fixtureData("pr_refresh_session_request.json")) as? [String: Any]
        expect(sent["id"] as? String == golden?["id"] as? String && sent["method"] as? String == golden?["method"] as? String, "the app's pr.refresh id and method drifted from the golden")
        expect((sent["data"] as? NSDictionary)?.isEqual(golden?["data"] as? NSDictionary) == true, "the app's pr.refresh payload drifted from the golden")
        let refresh = try decodeFixture(PRRefreshEnvelopeFixture.self, "pr_refresh_response_envelope.json")
        expect(refresh.data.pullRequests.first?.status?.title == "Ready to merge", "pr.refresh status did not decode")
        expect(refresh.data.hosts["github.com"]?.rateLimit?.remaining == 4999, "pr.refresh host result did not decode")
        expect(refresh.data.hosts["github.com"]?.checkedAt == "2026-06-19T04:20:00Z", "pr.refresh checked_at did not decode")
    }

    /// The opted-in worker_feed pair: the app's request must send exactly the golden request, and the response's thinking
    /// entry must become a muted Thinking line beside the say that follows it, with its cursor kept apart from the state log's.
    private static func workerFeedThinkingFixturesMatch() throws {
        let response = try decodeFixture(WorkerFeedEnvelopeFixture.self, "worker_feed_thinking_response_envelope.json").data
        expect(response.entries.map(\.kind) == ["thinking", "say"], "worker_feed thinking kinds did not decode, got \(response.entries.map(\.kind))")
        expect(response.entries[0].text == "The test failed on the second case, so I will read it first.", "worker_feed thinking text did not decode")
        expect(response.cursors["qm-worker"]?.offset == 192 && response.cursors["qm-worker"]?.fileID == "1:42", "worker_feed state cursor did not decode beside the thinking one")
        expect(response.thinkingCursors["qm-worker"]?.offset == 160 && response.thinkingCursors["qm-worker"]?.fileID == "1:43", "worker_feed thinking cursor did not decode")
        expect(response.hasMore["qm-worker"] == false, "worker_feed thinking has_more did not decode")
        let plain = try decodeFixture(WorkerFeedEnvelopeFixture.self, "worker_feed_response_envelope.json").data
        expect(plain.thinkingCursors.isEmpty, "a response without thinking_cursors should decode with none")

        let store = WorkerChatStore()
        let sessions = [
            TrackerSession(id: "qm-master", title: "Master", repoName: "Repo", role: "master"),
            TrackerSession(id: "qm-worker", title: "Worker", repoName: "Repo", agent: "claude", role: "worker", parentID: "qm-master"),
        ]
        guard let first = store.sync(selectedSessionID: "qm-master", sessions: sessions, isVisible: true) else {
            expect(false, "opening the dock should have produced a request")
            return
        }
        _ = store.receive(response, for: first)
        expect(store.lines.map(\.action) == [.thinking, .message], "the golden's thinking and say entries should file under Thinking and Message, got \(store.lines.map(\.action))")
        expect(store.lines.first?.segments.last == WorkerChatSegment(" The test failed on the second case, so I will read it first.", .muted), "the golden's thinking entry should be a muted line, got \(String(describing: store.lines.first?.segments))")

        // The next pull sends back both cursors the response carried, and builds the golden request from its own.
        var changed = sessions
        changed[1].lastChatAt = Date(timeIntervalSince1970: 1)
        guard let next = store.sync(selectedSessionID: "qm-master", sessions: changed, isVisible: true) else {
            expect(false, "a changed worker should produce the next pull")
            return
        }
        expect(next.cursors == response.cursors && next.thinkingCursors == response.thinkingCursors, "the next pull should send back both cursors the golden response carried")

        let requestStore = WorkerChatStore()
        guard let opening = requestStore.sync(selectedSessionID: "qm-master", sessions: sessions, isVisible: true) else {
            expect(false, "opening the dock should have produced a request")
            return
        }
        _ = requestStore.receive(
            WorkerFeedPayload(
                cursors: ["qm-worker": WorkerFeedCursor(offset: 128, fileID: "1:42")],
                thinkingCursors: ["qm-worker": WorkerFeedCursor(offset: 64, fileID: "1:43")]
            ),
            for: opening
        )
        guard let request = requestStore.sync(selectedSessionID: "qm-master", sessions: changed, isVisible: true) else {
            expect(false, "a changed worker should produce the next pull")
            return
        }
        let sent = request.jsonObject(id: "worker-feed-thinking-request")
        let golden = try JSONSerialization.jsonObject(with: fixtureData("worker_feed_thinking_request.json")) as? [String: Any]
        expect(sent["id"] as? String == golden?["id"] as? String && sent["method"] as? String == golden?["method"] as? String, "the app's worker_feed id and method drifted from the golden")
        expect((sent["data"] as? NSDictionary)?.isEqual(golden?["data"] as? NSDictionary) == true, "the app's worker_feed request drifted from the golden: \(String(describing: sent["data"]))")
    }

    private static func agentAvailabilityFixturesMatch() throws {
        let response = try decodeFixture(AgentAvailabilityEnvelopeFixture.self, "agent_availability_response_envelope.json")
        expect(response.topic == ServeMutationRequests.agentAvailability().method, "agent availability read method drifted from the golden")
        expect(response.data.enabledNames == ["codex", "pi"], "only enabled agents should be selectable, in catalogue order")
        let disabled = response.data.agents.first
        expect(disabled?.name == "claude" && disabled?.enabled == false, "disabled agent should remain in Settings")
        expect(disabled?.defaults["master"] == AgentAvailability.RoleDefault(model: "example-model", reasoningEffort: "high"),
               "disabled agent should retain saved role defaults")
        expect(response.data.agents.last?.defaults.isEmpty == true, "an agent without defaults should decode an empty map")

        let request = try ServeMutationRequests.setAgentEnabled(agent: "claude", enabled: false)
        let actual = request.jsonObject(id: "availability-set")
        let golden = try JSONSerialization.jsonObject(with: fixtureData("agent_availability_set_request.json")) as? NSDictionary
        expect(golden?.isEqual(actual) == true, "agent availability mutation drifted from the golden")
    }

    private static func projectMemoryEditFixturesMatch() throws {
        let request = try ServeMutationRequests.projectMemoryEdit(projectID: "/tmp/questmaster/.git", sessionID: "qm-demo")
        let golden = try decodeFixture(ProjectMemoryEditRequestFixture.self, "project_memory_edit_request.json")
        expect(golden.method == request.method, "project memory edit method drifted from the golden")
        expect(golden.data == request.data, "project memory edit data drifted from the golden")

        let response = try decodeFixture(ProjectMemoryEditEnvelopeFixture.self, "project_memory_edit_response_envelope.json")
        expect(response.ok, "the project memory edit reply should be ok")
        expect(response.topic == request.method, "project memory edit reply topic drifted from the request method")
        expect(response.data.projectID == "/tmp/questmaster/.git" && response.data.sessionID == "qm-demo" && response.data.windowID == "@7",
               "project memory edit reply fields drifted from the golden")
    }

    private static func projectDeleteFixturesMatch() throws {
        let request = try ServeMutationRequests.projectDelete(projectID: "/tmp/questmaster/.git")
        let golden = try decodeFixture(ProjectDeleteRequestFixture.self, "project_delete_request.json")
        expect(golden.method == request.method, "project delete method drifted from the golden")
        expect(golden.data == request.data, "project delete data drifted from the golden")

        let response = try decodeFixture(ProjectDeleteEnvelopeFixture.self, "project_delete_response_envelope.json")
        expect(response.ok, "the project delete reply should be ok")
        expect(response.topic == request.method, "project delete reply topic drifted from the request method")
        expect(response.data.projectID == "/tmp/questmaster/.git" && response.data.deleted,
               "project delete reply fields drifted from the golden")
    }

    private static func memorySwitchFixturesMatch() throws {
        let request = ServeMutationRequests.memoryEnable(enabled: false)
        let sent = request.jsonObject(id: "memory-enable-request")
        let golden = try JSONSerialization.jsonObject(with: fixtureData("memory_enable_request.json")) as? [String: Any]
        expect(sent["id"] as? String == golden?["id"] as? String && sent["method"] as? String == golden?["method"] as? String, "memory.enable id or method drifted from the golden")
        expect((sent["data"] as? NSDictionary)?.isEqual(golden?["data"] as? NSDictionary) == true, "memory.enable data drifted from the golden: enabled must be a JSON boolean")
        let reply = try decodeFixture(MemorySwitchEnvelopeFixture.self, "memory_enable_response_envelope.json")
        expect(reply.ok && reply.topic == request.method && reply.data.enabled == false, "memory.enable reply drifted from the golden")

        let projectRequest = try ServeMutationRequests.projectMemoryEnable(projectID: "/tmp/questmaster/.git", enabled: false)
        let projectSent = projectRequest.jsonObject(id: "project-memory-enable-request")
        let projectGolden = try JSONSerialization.jsonObject(with: fixtureData("project_memory_enable_request.json")) as? [String: Any]
        expect(projectSent["id"] as? String == projectGolden?["id"] as? String && projectSent["method"] as? String == projectGolden?["method"] as? String, "project.memory.enable id or method drifted from the golden")
        expect((projectSent["data"] as? NSDictionary)?.isEqual(projectGolden?["data"] as? NSDictionary) == true, "project.memory.enable data drifted from the golden")
        let projectReply = try decodeFixture(MemorySwitchEnvelopeFixture.self, "project_memory_enable_response_envelope.json")
        expect(projectReply.ok && projectReply.topic == projectRequest.method && projectReply.data.projectID == "/tmp/questmaster/.git" && projectReply.data.enabled == false,
               "project.memory.enable reply drifted from the golden")
    }

    private static func healthSettingsFixturesMatch() throws {
        let request = try ServeMutationRequests.healthSettings(contextLimitTokens: 175_000)
        let sent = request.jsonObject(id: "health-settings-request")
        let golden = try JSONSerialization.jsonObject(with: fixtureData("health_settings_request.json")) as? [String: Any]
        expect(sent["id"] as? String == golden?["id"] as? String && sent["method"] as? String == golden?["method"] as? String, "health.settings id or method drifted from the golden")
        expect((sent["data"] as? NSDictionary)?.isEqual(golden?["data"] as? NSDictionary) == true, "health.settings data drifted from the golden: context_limit_tokens must be a JSON number")
        let reply = try decodeFixture(HealthSettingsEnvelopeFixture.self, "health_settings_response_envelope.json")
        expect(reply.ok && reply.topic == request.method && reply.data.contextLimitTokens == 175_000, "health.settings reply drifted from the golden")
    }

    private static func decodeFixture<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try JSONDecoder().decode(T.self, from: fixtureData(name))
    }

    private static func requireUpdate(_ name: String) throws -> RuntimeUpdate {
        guard let update = try ServeContract.update(fromLine: fixtureData(name)) else {
            throw ContractFixtureError("fixture \(name) produced no update")
        }
        return update
    }

    private static func fixtureData(_ name: String) throws -> Data {
        try Data(contentsOf: contractTestdataDir().appendingPathComponent(name))
    }

    private static func contractTestdataDir() throws -> URL {
        var url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        for _ in 0..<8 {
            let candidate = url.appendingPathComponent("internal/serve/testdata", isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            url.deleteLastPathComponent()
        }

        url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent()
        for _ in 0..<8 {
            let candidate = url.appendingPathComponent("internal/serve/testdata", isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            url.deleteLastPathComponent()
        }

        throw ContractFixtureError("could not find internal/serve/testdata")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("ContractFixtureTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}

private struct AgentAvailabilityEnvelopeFixture: Decodable {
    let topic: String
    let data: AgentAvailability
}

private struct ProjectMemoryEditRequestFixture: Decodable {
    let method: String
    let data: [String: String]
}

private struct ProjectMemoryEditEnvelopeFixture: Decodable {
    struct Payload: Decodable {
        let projectID: String
        let sessionID: String
        let windowID: String

        enum CodingKeys: String, CodingKey {
            case projectID = "project_id"
            case sessionID = "session_id"
            case windowID = "window_id"
        }
    }

    let ok: Bool
    let topic: String
    let data: Payload
}

private struct ProjectDeleteRequestFixture: Decodable {
    let method: String
    let data: [String: String]
}

private struct ProjectDeleteEnvelopeFixture: Decodable {
    struct Payload: Decodable {
        let projectID: String
        let deleted: Bool

        enum CodingKeys: String, CodingKey {
            case projectID = "project_id"
            case deleted
        }
    }

    let ok: Bool
    let topic: String
    let data: Payload
}

private struct MemorySwitchEnvelopeFixture: Decodable {
    struct Payload: Decodable {
        let projectID: String?
        let enabled: Bool

        enum CodingKeys: String, CodingKey {
            case projectID = "project_id"
            case enabled
        }
    }

    let ok: Bool
    let topic: String
    let data: Payload
}

private struct HealthSettingsEnvelopeFixture: Decodable {
    struct Payload: Decodable {
        let contextLimitTokens: Int

        enum CodingKeys: String, CodingKey {
            case contextLimitTokens = "context_limit_tokens"
        }
    }

    let ok: Bool
    let topic: String
    let data: Payload
}

private struct DirSuggestFixture: Decodable {
    var suggestions: [String]
    var recents: [String]
}

private struct ModelsFixture: Decodable {
    struct Row: Decodable {
        var id: String
        var label: String
        var note: String?
    }

    var agent: String
    var role: String
    var defaultModel: String
    var models: [Row]
    var source: String

    enum CodingKeys: String, CodingKey {
        case agent
        case role
        case models
        case source
        case defaultModel = "default"
    }
}

private struct ReasoningEffortsFixture: Decodable {
    var agent: String
    var role: String
    var defaultEffort: String
    var efforts: [String]

    enum CodingKeys: String, CodingKey {
        case agent
        case role
        case efforts
        case defaultEffort = "default"
    }
}

private struct WorkerFeedEnvelopeFixture: Decodable {
    var data: WorkerFeedPayload
}

private struct PRRefreshEnvelopeFixture: Decodable {
    struct Payload: Decodable {
        struct Host: Decodable {
            struct RateLimit: Decodable {
                var remaining: Int
            }
            var rateLimit: RateLimit?
            var checkedAt: String?
            enum CodingKeys: String, CodingKey { case rateLimit = "rate_limit", checkedAt = "checked_at" }
        }
        var pullRequests: [PullRequestRow]
        var hosts: [String: Host]
        enum CodingKeys: String, CodingKey { case pullRequests = "pull_requests", hosts }
    }
    var data: Payload
}

private struct PRRefreshRequestFixture: Decodable {
    struct Payload: Decodable {
        var sessionID: String?
        var keys: [String]?
        var wait: Bool?
        enum CodingKeys: String, CodingKey { case sessionID = "session_id", keys, wait }
    }
    var method: String
    var data: Payload
}

private struct ContractFixtureError: Error, CustomStringConvertible {
    var description: String

    init(_ description: String) {
        self.description = description
    }
}
