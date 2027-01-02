import Foundation
import QuestmasterCore
import Testing

struct ContractFixtureTests {
    @Test static func tmuxHookFixturesDecode() throws {
        let hookUpdate = try requireUpdate("tmux_hook_notification_event.json").tmuxHooks
        expect(hookUpdate?.refresh == false, "a named hook should be scoped to its server")
        expect(hookUpdate?.notifications.first?.server == "questmaster", "tmux hook server did not decode")
        expect(hookUpdate?.notifications.first?.name == "session-closed", "tmux hook name did not decode")
        let hookRefresh = try requireUpdate("tmux_hook_refresh_event.json").tmuxHooks
        expect(hookRefresh?.refresh == true && hookRefresh?.notifications.isEmpty == true, "tmux hook refresh did not decode")
    }

    @Test static func pullRequestCountsDecodeWhatIsThere() throws {
        let emptyCounts = try JSONDecoder().decode(PullRequestCounts.self, from: Data("{}".utf8))
        expect(emptyCounts == PullRequestCounts(), "omitted PR counts should default to zero")
        let sparseCounts = try JSONDecoder().decode(PullRequestCounts.self, from: Data(#"{"merged":2,"future":7}"#.utf8))
        expect(sparseCounts == PullRequestCounts(merged: 2), "sparse PR counts should ignore unknown keys")
    }

    @Test static func payloadFixturesDecode() throws {
        let tracker = try decodeFixture(TrackerSnapshot.self, "tracker_payload.json")
        guard let session = tracker.repos.first?.sessions.first else {
            return fail("tracker session missing")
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
        expect(session.lastMessage?.text == "The tests pass.\n\nI will open the PR next.", "the tracker row's last_message text did not decode, newlines included")
        expect(session.lastMessage?.at == ISO8601DateFormatter().date(from: "2026-06-19T04:19:00Z"), "the tracker row's last_message time did not decode")
        expect(session.lastMessage?.isFinal == false, "the tracker row's last_message final flag (false: a mid-turn message) did not decode")
        let oldDaemonRow = try JSONSerialization.jsonObject(with: fixtureData("tracker_payload.json")) as? [String: Any]
        if var sessions = oldDaemonRow?["sessions"] as? [[String: Any]], var message = sessions.first?["last_message"] as? [String: Any] {
            message.removeValue(forKey: "final")
            sessions[0]["last_message"] = message
            var payload = oldDaemonRow ?? [:]
            payload["sessions"] = sessions
            let old = try JSONDecoder().decode(TrackerSnapshot.self, from: JSONSerialization.data(withJSONObject: payload))
            expect(old.repos.first?.sessions.first?.lastMessage?.isFinal == true, "a last_message with no final flag (an older daemon) reads as final: nothing is claimed mid-turn")
        } else {
            fail("the tracker fixture has no last_message to strip")
        }
        expect(DashboardPlainText.strip(session.lastMessage?.text ?? "") == "The tests pass. I will open the PR next.", "the contract's last_message shows on the Dashboard as one plain paragraph")
        expect(session.conversationAt == ISO8601DateFormatter().date(from: "2026-06-19T04:19:00Z"), "the tracker row's conversation_at did not decode")
        expect(session.spokenAt == ISO8601DateFormatter().date(from: "2026-06-19T04:19:00Z"), "the tracker row's spoken_at did not decode")
        expect(session.piProgress.isEmpty, "missing Pi progress should decode as empty")
        expect(session.compacting == nil, "a row with no compacting object should decode as not compacting")
        expect(session.healthScore == 0.52 && session.healthScoreReason == "1.9 of 4 contexts spent, context 183K of 250K", "tracker health score and reason did not decode")
        expect(session.mode == "tui" && session.model.isEmpty && session.reasoningEffort.isEmpty, "a TUI row's mode did not decode, or it gained a model")
        guard let headless = tracker.repos.flatMap(\.sessions).first(where: { $0.id == "qm-claude" }) else {
            return fail("headless tracker session missing")
        }
        expect(headless.mode == "headless", "tracker mode did not decode")
        expect(headless.state == "working" && headless.compacting == TrackerCompacting(since: ISO8601DateFormatter().date(from: "2026-06-19T04:19:40Z")!, trigger: "auto"), "tracker compacting did not decode, or it changed the row's state")
        expect(TrackerCompactingOverlay.isShown(for: headless) && TrackerRowText.snippet(for: headless) == "compacting", "the golden's compacting row should show the overlay")
        expect(headless.healthScore == nil && headless.healthScoreReason.isEmpty, "a row with no health object should decode with no score")
        expect(headless.model == "claude-sonnet-5-5" && headless.reasoningEffort == "medium", "tracker model and reasoning_effort did not decode")
        expect(headless.requestedModel == "sonnet" && headless.requestedReasoningEffort == "high", "tracker requested_model and requested_reasoning_effort did not decode")
        expect(session.requestedModel.isEmpty && session.requestedReasoningEffort.isEmpty, "a row that took its defaults gained a launch request")
        expect(HeadlessJump.needsTUI(headless) && !HeadlessJump.needsTUI(session), "only the headless golden row needs the TUI")
        guard var pi = tracker.repos.flatMap(\.sessions).first(where: { $0.id == "qm-pi" }) else {
            return fail("Pi tracker session missing")
        }
        expect(pi.model == "example-provider/example-model-2" && pi.modelName == "Example Model 2" && headless.modelName.isEmpty, "the Pi row's model_name did not decode, or another row gained one")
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
        let usage = try tracker.usageLimits.at(0)
        expect(usage.account == "claude" && usage.fiveHour?.usedPercent == 44 && usage.weekly?.usedPercent == 16, "usage_limits did not decode")
        expect(usage.fiveHour?.resetsAt == Date(timeIntervalSince1970: 1_781_853_600) && usage.fiveHour?.observedAt == Date(timeIntervalSince1970: 1_781_842_740), "usage_limits times did not decode")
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
        // An old decoder ignores the additive instructions keys and reads the rest of the row.
        let instructions = try decodeFixture(TrackerSnapshot.self, "tracker_instructions_payload.json")
        expect(instructions.projects.map(\.id) == ["/tmp/questmaster/.git", "/tmp/questmaster/scratch"], "a tracker with instructions rows did not decode its projects")
        expect(instructions.usageLimits.isEmpty, "omitted usage_limits should decode as empty")

        expect(tracker.healthLimitTokens == 250_000 && tracker.healthBudgetContexts == 4, "the tracker's health_limit_tokens and health_budget_contexts did not decode")
        expect(instructions.healthLimitTokens == 175_000 && instructions.healthBudgetContexts == 6, "a saved health limit and budget did not decode")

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
        let options = models.models.map { SessionModelOption(modelID: $0.id, reportedName: $0.name ?? "", note: $0.note ?? "") }
        expect(options.allSatisfy { !$0.id.isEmpty }, "resolved models must never carry an empty id")
        expect(options.map(\.label) == ["Opus", "Opus 5", "Opus 9 Unreleased"], "models should read by name, got \(options.map(\.label))")

        let reasoningEfforts = try decodeFixture(ReasoningEffortsFixture.self, "reasoning_efforts_payload.json")
        expect(reasoningEfforts.agent == "codex" && reasoningEfforts.role == "master", "reasoning_efforts agent/role did not decode")
        expect(reasoningEfforts.defaultEffort == "xhigh", "reasoning_efforts default did not decode")
        expect(reasoningEfforts.efforts == ["low", "medium", "high", "xhigh", "max"], "reasoning_efforts levels did not decode")
        // The picker consumes the payload as SessionReasoningEffortOption
        // values, so the wire rows must map onto that type without loss.
        let effortOptions = reasoningEfforts.efforts.map { SessionReasoningEffortOption(id: $0, label: $0) }
        expect(effortOptions.allSatisfy { !$0.id.isEmpty }, "resolved effort levels must never carry an empty id")
    }

    @Test static func envelopeFixturesDecode() throws {
        let tracker = try requireUpdate("tracker_event_envelope.json")
        expect(tracker.tracker?.repos.first?.sessions.first?.lastKind == "PreToolUse", "tracker event did not decode")
        expect(tracker.tracker?.quests.count == 2, "tracker event quests did not decode")

        let trackerResponse = try requireUpdate("tracker_response_envelope.json")
        expect(trackerResponse.tracker?.repos.first?.sessions.first?.id == "qm-demo", "tracker response did not decode")

        let workerFeed = try decodeFixture(WorkerFeedEnvelopeFixture.self, "worker_feed_response_envelope.json").data
        expect(workerFeed.entries.first?.workerID == "qm-worker", "worker_feed worker id did not decode")
        expect(workerFeed.entries.first?.kind == "status" && workerFeed.entries.first?.text == "working", "worker_feed entry did not decode")
        expect(try workerFeed.entries.count == 12 && workerFeed.entries.at(1).kind == "action" && workerFeed.entries.at(1).text == "Bash", "worker_feed action did not decode")
        expect(try workerFeed.entries.at(1).summary == "Bash: go test ./..." && workerFeed.entries.at(0).summary == nil, "worker_feed action summary did not decode")
        expect(try workerFeed.entries.at(2).kind == "status" && workerFeed.entries.at(2).text == "blocked" && workerFeed.entries.at(2).reason == "Question: Which branch should this target?", "worker_feed blocked reason did not decode")
        expect(try workerFeed.entries.at(3).kind == "summon" && workerFeed.entries.at(3).text == "Explore", "worker_feed summon did not decode")
        expect(try workerFeed.entries.at(4).kind == "task" && workerFeed.entries.at(4).text == "Find the callers of sortKey" && workerFeed.entries.at(4).subagentID == "a1", "worker_feed sub-agent task did not decode")
        expect(try workerFeed.entries.at(3).subagentID == "a1" && workerFeed.entries.at(5).subagentID == "a1" && workerFeed.entries.at(0).subagentID == nil, "worker_feed subagent_id did not decode")
        expect(try workerFeed.entries.at(6).summary == "Draft the steps" && workerFeed.entries.at(6).subagentID == "p1", "worker_feed summon with its task did not decode")
        expect(try workerFeed.entries.at(5).kind == "dismiss" && workerFeed.entries.at(5).text == "Explore", "worker_feed dismiss did not decode")
        expect(try workerFeed.entries.at(7).kind == "mode" && workerFeed.entries.at(7).text == "tui" && workerFeed.entries.at(7).reason == "jump", "worker_feed jump mode entry did not decode")
        expect(try workerFeed.entries.at(8).kind == "mode" && workerFeed.entries.at(8).text == "headless" && workerFeed.entries.at(8).reason == "idle", "worker_feed idle mode entry did not decode")
        expect(try workerFeed.entries.at(0).reason == nil && workerFeed.entries.at(5).reason == nil, "worker_feed reason should be absent on other kinds")
        expect(try workerFeed.entries.at(9).kind == "guard" && workerFeed.entries.at(9).text == "git push --force origin main" && workerFeed.entries.at(9).reason == "git-force-push", "worker_feed guard entry did not decode")
        expect(try workerFeed.entries.at(10).kind == "compact" && workerFeed.entries.at(10).text == "compacting" && workerFeed.entries.at(10).reason == "auto" && workerFeed.entries.at(10).durationMS == nil, "worker_feed compaction start did not decode")
        expect(try workerFeed.entries.at(11).kind == "compact" && workerFeed.entries.at(11).text == "compacted" && workerFeed.entries.at(11).reason == "auto" && workerFeed.entries.at(11).durationMS == 30_000, "worker_feed compaction finish did not decode, duration_ms included")
        // The store draws a line for each golden entry of a kind it knows, the guard entry included.
        let feedStore = WorkerChatStore()
        let feedTracker = [
            TrackerSession(id: "qm-master", title: "Master", repoName: "Repo", role: "master"),
            TrackerSession(id: "qm-worker", title: "Worker", repoName: "Repo", agent: "claude", role: "worker", parentID: "qm-master"),
        ]
        if let request = feedStore.sync(selectedSessionID: "qm-master", sessions: feedTracker, isVisible: true) {
            _ = feedStore.receive(workerFeed, for: request)
        }
        // The task and the dismiss fold into their summon, and the compaction's end into its start.
        let drawn = feedStore.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        expect(
            drawn == [
                " [Awoken]", " [Bash] go test ./...", " [Blocked] Question: Which branch should this target?", " [Summon] Explore 1s · Find the callers of sortKey", " [Summon] Plan · Draft the steps", " [Possessed]", " [Released] idle",
                " [Ward] git push --force origin main (git-force-push)", " [Compacting] auto, 30s",
            ],
            "the golden's entries should read in the short form, got \(drawn)"
        )
        expect(feedStore.lines.map(\.action) == [.status, .cast, .status, .cast, .cast, .status, .status, .status, .status], "the golden's lines should file under their boxes, got \(feedStore.lines.map(\.action))")
        expect(workerFeed.cursors["qm-worker"]?.offset == 128, "worker_feed cursor did not decode")
        expect(workerFeed.cursors["qm-worker"]?.fileID == "1:42", "worker_feed file identity did not decode")
        expect(workerFeed.hasMore["qm-worker"] == true, "worker_feed has_more did not decode")
        expect(workerFeed.errors?["qm-other"] == "permission denied", "worker_feed errors did not decode")

        let pulls = try decodeFixture(PullRequestsEnvelopeFixture.self, "pull_requests_response_envelope.json")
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
        expect(try pulls.data.at(1).status?.inaccessibleReason == .saml && pulls.data.at(1).status?.state == nil, "pull_requests inaccessible status did not decode")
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

    /// The `last_message` read the Battle Report's pane makes for a master's whole message: the app sends exactly the golden request, the
    /// golden response becomes the pane's text when it is the row's own message, and the unknown-session rejection is a coded error the
    /// pane answers with the row's preview.
    /// On the main actor: a `DashboardStore` rebuilds on the main queue, and the test holds that queue until it is done.
    @MainActor @Test static func lastMessageFixturesMatch() throws {
        func object(_ name: String) throws -> [String: Any] {
            guard let object = try JSONSerialization.jsonObject(with: fixtureData(name)) as? [String: Any] else {
                throw TestFailure("fixture \(name) is not a JSON object")
            }
            return object
        }
        let golden = try object("last_message_request.json")
        let response = try decodeFixture(LastMessageEnvelopeFixture.self, "last_message_response_envelope.json").data
        expect(response.sessionID == "qm-demo" && response.text == "The tests pass.\n\nI will open the PR next." && response.at == "2026-06-19T04:19:59Z", "last_message response did not decode")

        var master = TrackerSession(id: "qm-demo", title: "Master", repoName: "Repo", role: "master")
        master.lastMessage = TrackerMessage(text: "The tests pass. I will open…", at: ISO8601DateFormatter().date(from: "2026-06-19T04:19:59Z")!)
        let store = DashboardStore()
        var requests: [LastMessageRequest] = []
        store.onMessageRequest = { requests.append($0) }
        _ = store.sync(repos: [TrackerRepo(id: "repo", name: "Repo", sessions: [master])], isVisible: true)
        guard let request = requests.first else {
            expect(false, "selecting a master with a message should read its whole message")
            return
        }
        let sent = request.jsonObject(id: "last-message-request")
        expect(sent["method"] as? String == golden["method"] as? String && NSDictionary(dictionary: sent["data"] as? [String: Any] ?? [:]).isEqual(to: golden["data"] as? [String: Any] ?? [:]), "the app's last_message request should be the golden request, got \(sent)")
        store.receive(response, for: request)
        if case .message(let message)? = store.pane?.body {
            expect(message?.paragraphs == ["The tests pass.", "I will open the PR next."], "the golden response should be the pane's message, got \(String(describing: message?.paragraphs))")
        } else {
            expect(false, "a master's pane shows its message")
        }

        let gone = try object("last_message_unknown_session_response_envelope.json")
        expect(gone["ok"] as? Bool == false && gone["error_code"] as? String == "session_not_found", "the unknown-session rejection should carry error_code session_not_found")
        let coded = ServeClientError.coded(message: gone["error"] as? String ?? "", code: gone["error_code"] as? String ?? "")
        store.fail(request, error: coded)
        expect(coded.code == "session_not_found" && coded.isDefiniteServerRejection, "a coded rejection is the daemon's answer")
    }

    /// The `conversation` read: the app sends exactly the golden request (its limit asked for), the golden reply decodes oldest first with
    /// its truncated flag, an empty conversation decodes with no entries, and the unknown-session rejection is a coded error.
    @Test static func conversationFixturesMatch() throws {
        func object(_ name: String) throws -> [String: Any] {
            guard let object = try JSONSerialization.jsonObject(with: fixtureData(name)) as? [String: Any] else {
                throw TestFailure("fixture \(name) is not a JSON object")
            }
            return object
        }
        let golden = try object("conversation_request.json")
        var cache = DashboardConversationCache()
        let master = TrackerSession(id: "qm-demo", title: "Master", repoName: "Repo", role: "master", conversationAt: ISO8601DateFormatter().date(from: "2026-06-19T04:19:59Z"))
        guard let request = cache.next(for: master, limit: 20) else {
            expect(false, "a master with a conversation should be read")
            return
        }
        let sent = request.jsonObject(id: "conversation-request")
        expect(sent["method"] as? String == golden["method"] as? String && NSDictionary(dictionary: sent["data"] as? [String: Any] ?? [:]).isEqual(to: golden["data"] as? [String: Any] ?? [:]), "the app's conversation request should be the golden request, got \(sent)")

        let reply = try decodeFixture(ConversationEnvelopeFixture.self, "conversation_response_envelope.json").data
        expect(reply.sessionID == "qm-demo" && reply.truncated && reply.entries.map(\.role) == [.user, .agent, .user, .user], "conversation reply did not decode")
        // The receipts: an idle message is taken at its own time, a queued one waits (nothing claimed beyond that), and a queued one the agent
        // took later carries the time. An agent entry carries none.
        let formatter = ISO8601DateFormatter()
        expect(reply.entries.map(\.receipt) == [.taken, nil, .queued, .taken], "conversation receipts did not decode, got \(reply.entries.map(\.receipt))")
        expect(try reply.entries.at(0).takenAt == formatter.date(from: "2026-06-19T04:18:00Z") && reply.entries.at(2).takenAt == nil && reply.entries.at(3).takenAt == formatter.date(from: "2026-06-19T04:20:31Z"), "taken_at did not decode")
        expect(try reply.entries.first?.text == "Fix the flaky test,\nthen open a PR." && reply.entries.at(1).at == ISO8601DateFormatter().date(from: "2026-06-19T04:19:59Z"), "conversation entries did not decode, newlines and times included")
        cache.receive(reply, for: request)
        expect(cache.isCurrent(master) && cache.entries(for: master).count == 4, "the golden reply should be the held conversation")

        let empty = try decodeFixture(ConversationEnvelopeFixture.self, "conversation_empty_response_envelope.json").data
        expect(empty.sessionID == "qm-demo" && empty.entries.isEmpty && !empty.truncated, "an empty conversation did not decode")

        let gone = try object("conversation_unknown_session_response_envelope.json")
        expect(gone["ok"] as? Bool == false && gone["error_code"] as? String == "session_not_found", "the unknown-session rejection should carry error_code session_not_found")
    }

    /// The opted-in worker_feed pair: the app's request must send exactly the golden request, and the response's thinking
    /// entry must become a muted Thinking line beside the say that follows it, with its cursor kept apart from the state log's.
    @Test static func workerFeedThinkingFixturesMatch() throws {
        let response = try decodeFixture(WorkerFeedEnvelopeFixture.self, "worker_feed_thinking_response_envelope.json").data
        expect(response.entries.map(\.kind) == ["thinking", "say"], "worker_feed thinking kinds did not decode, got \(response.entries.map(\.kind))")
        expect(try response.entries.at(0).text == "The test failed on the second case, so I will read it first.", "worker_feed thinking text did not decode")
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
        expect(store.lines.first?.segments.last == WorkerChatSegment(" The test failed on the second case, so I will read it first.", .thinking), "the golden's thinking entry should be a dim italic line, got \(String(describing: store.lines.first?.segments))")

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

    @Test static func agentAvailabilityFixturesMatch() throws {
        let response = try decodeFixture(AgentAvailabilityEnvelopeFixture.self, "agent_availability_response_envelope.json")
        expect(response.topic == ServeMutationRequests.agentAvailability().method, "agent availability read method drifted from the golden")
        expect(response.data.enabledNames == ["codex", "pi", "antigravity"], "only enabled agents should be selectable, in catalogue order")
        expect(response.data.agents.map(\.workerOnly) == [false, false, false, true], "only antigravity's worker_only should be set, and an omitted flag false")
        expect(response.data.masterNames == ["codex", "pi"], "a worker-only agent should be no master choice")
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

    @Test static func instructionsEditFixturesMatch() throws {
        let request = try ServeMutationRequests.instructionsEdit(audience: "shared", projectID: "/tmp/questmaster/.git", sessionID: "qm-demo")
        let golden = try decodeFixture(InstructionsEditRequestFixture.self, "instructions_edit_request.json")
        expect(golden.method == request.method, "instructions edit method drifted from the golden")
        expect(golden.data == request.data, "instructions edit data drifted from the golden")

        let response = try decodeFixture(InstructionsEditEnvelopeFixture.self, "instructions_edit_response_envelope.json")
        expect(response.ok, "the instructions edit reply should be ok")
        expect(response.topic == request.method, "instructions edit reply topic drifted from the request method")
        expect(response.data.audience == "shared" && response.data.projectID == "/tmp/questmaster/.git" && response.data.sessionID == "qm-demo" && response.data.windowID == "@7",
               "instructions edit reply fields drifted from the golden")
    }

    @Test static func projectDeleteFixturesMatch() throws {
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

    @Test static func dashboardTerminalFixturesMatch() throws {
        let request = try ServeMutationRequests.dashboardTerminal(cwd: "/tmp/questmaster")
        let golden = try decodeFixture(DashboardTerminalRequestFixture.self, "dashboard_terminal_request.json")
        expect(golden.method == request.method, "dashboard terminal method drifted from the golden")
        expect(golden.data == request.data, "dashboard terminal data drifted from the golden")

        let response = try decodeFixture(DashboardTerminalEnvelopeFixture.self, "dashboard_terminal_response_envelope.json")
        expect(response.ok, "the dashboard terminal reply should be ok")
        expect(response.topic == request.method, "dashboard terminal reply topic drifted from the request method")
        expect(response.data.sessionID == "battle-report-questmaster" && response.data.label == "questmaster" && response.data.live,
               "dashboard terminal route drifted from the golden")
    }

    @Test static func sessionSendFixturesMatch() throws {
        let request = try ServeMutationRequests.sessionSend(sessionID: "qm-demo", text: "Please rebase on main.")
        let golden = try decodeFixture(SessionSendRequestFixture.self, "session_send_request.json")
        expect(golden.method == request.method, "session send method drifted from the golden")
        expect(golden.data == request.data, "session send data drifted from the golden")

        for (name, outcome) in [
            ("session_send_accepted_response_envelope.json", DashboardSendOutcome.accepted),
            ("session_send_submitted_response_envelope.json", .submitted),
            ("session_send_held_response_envelope.json", .held("text is typed in the input line")),
        ] {
            let reply = try decodeFixture(SessionSendEnvelopeFixture.self, name)
            expect(reply.ok && reply.topic == request.method, "\(name) should be an ok reply on the request's method")
            expect(reply.data.sessionID == "qm-demo" && DashboardSendOutcome(reply.data) == outcome, "\(name) drifted from the golden: the reply reads as \(DashboardSendOutcome(reply.data))")
        }
    }

    @Test static func sessionInterruptFixturesMatch() throws {
        let request = try ServeMutationRequests.sessionInterrupt(sessionID: "qm-demo", includeWorkers: true)
        let sent = request.jsonObject(id: "session-interrupt-request")
        let golden = try JSONSerialization.jsonObject(with: fixtureData("session_interrupt_request.json")) as? [String: Any]
        expect(sent["id"] as? String == golden?["id"] as? String && sent["method"] as? String == golden?["method"] as? String, "session.interrupt id or method drifted from the golden")
        expect((sent["data"] as? NSDictionary)?.isEqual(golden?["data"] as? NSDictionary) == true, "session.interrupt data drifted from the golden: include_workers must be a JSON boolean")

        let reply = try decodeFixture(SessionInterruptEnvelopeFixture.self, "session_interrupt_response_envelope.json")
        expect(reply.ok && reply.topic == request.method, "the reply should be ok on the request's method")
        let expected = SessionInterruptPayload(sessionID: "qm-demo", results: [
            SessionInterruptResult(sessionID: "qm-demo", outcome: .interrupted, reason: "Messages that were queued for it were stopped too; it reads them with its next message."),
            SessionInterruptResult(sessionID: "qm-demo-worker-1", outcome: .requested, reason: "The interrupt was sent, but no answer came back."),
            SessionInterruptResult(sessionID: "qm-demo-worker-2", outcome: .idle),
            SessionInterruptResult(sessionID: "qm-demo-worker-3", outcome: .refused, reason: "There is unsent text in its input box."),
            SessionInterruptResult(
                sessionID: "qm-demo-worker-4", outcome: .interrupted,
                reason: "Its text was taken out of its input box; press Up in its terminal to bring it back.",
                restoredText: "Add a test for an empty search.\nThen run it."
            ),
        ])
        expect(reply.data == expected, "session.interrupt reply drifted from the golden: \(reply.data)")
    }

    @Test static func pendingPromptFixturesMatch() throws {
        let tracker = try decodeFixture(TrackerSnapshot.self, "tracker_payload.json")
        let rows = tracker.repos.flatMap(\.sessions)
        let onRow = try #require(rows.first(where: { $0.id == "qm-demo" })?.pendingPrompt)
        expect(onRow.kind == PendingPrompt.questionKind && onRow.answerable && onRow.id == "9f2c4a1be07d5c36", "the row's prompt drifted: \(onRow)")
        expect(onRow.questions.map(\.multi) == [false, true] && onRow.questions.allSatisfy(\.freeText), "the row's questions drifted")
        expect(rows.filter { $0.pendingPrompt != nil }.count == 1, "only the master has a prompt")

        let single = try decodeFixture(PendingPrompt.self, "pending_prompt_single_question.json")
        let color = try single.questions.at(0)
        expect(single.questions.count == 1 && !color.multi, "single question drifted")
        expect(color.options.first == PendingPrompt.Option(label: "Red", description: "Matches the warning style"), "option drifted")
        let multi = try decodeFixture(PendingPrompt.self, "pending_prompt_multi_select.json")
        let checks = try multi.questions.at(0)
        expect(multi.questions.count == 1 && checks.multi, "multi-select drifted")
        expect(checks.options.map(\.description) == ["About a minute", "Style and static checks", ""], "descriptions drifted")
        let terminal = try decodeFixture(PendingPrompt.self, "pending_prompt_terminal_only.json")
        expect(!terminal.answerable && !terminal.reason.isEmpty && terminal.questions.isEmpty, "terminal-only prompt drifted")

        let plan = try decodeFixture(PendingPrompt.self, "pending_prompt_plan.json")
        expect(plan.kind == PendingPrompt.planKind && plan.answerable && plan.plan.hasPrefix("# Add a search flag\n") && plan.questions.isEmpty, "plan drifted")
        for (name, decision) in [
            ("prompt_answer_plan_approve_request.json", try ServeMutationRequests.promptDecision(sessionID: "qm-demo", promptID: plan.id, approve: true)),
            ("prompt_answer_plan_reject_request.json", try ServeMutationRequests.promptDecision(sessionID: "qm-demo", promptID: plan.id, approve: false, message: "Add a test for an empty search first.")),
        ] {
            let golden = try #require(JSONSerialization.jsonObject(with: fixtureData(name)) as? [String: Any])
            let data = try #require(golden["data"] as? NSDictionary)
            expect(golden["method"] as? String == decision.method && data.isEqual(decision.jsonObject(id: "1")["data"]), "\(name) drifted from the golden: \(decision.jsonObject(id: "1"))")
        }

        let permission = try decodeFixture(PendingPrompt.self, "pending_prompt_permission.json")
        expect(permission.kind == PendingPrompt.permissionKind && permission.answerable && permission.tool == "Bash", "permission drifted")
        let input = try #require(JSONSerialization.jsonObject(with: Data(permission.input.utf8)) as? [String: String])
        expect(input["command"] == "git push origin feat/search", "the tool input drifted")

        let request = try ServeMutationRequests.promptAnswer(sessionID: "qm-demo", promptID: onRow.id, answers: [
            PromptQuestionAnswer(selected: ["Blue"]),
            PromptQuestionAnswer(selected: ["Unit tests", "Lint"], text: "and a manual look"),
        ])
        let golden = try #require(JSONSerialization.jsonObject(with: fixtureData("prompt_answer_request.json")) as? [String: Any])
        let data = try #require(golden["data"] as? NSDictionary)
        expect(golden["method"] as? String == request.method, "prompt.answer method drifted from the golden")
        expect(data.isEqual(request.jsonObject(id: "1")["data"]), "prompt.answer data drifted from the golden: \(request.jsonObject(id: "1"))")

        for (name, delivery, reason) in [
            ("prompt_answer_accepted_response_envelope.json", "accepted", nil),
            ("prompt_answer_refused_response_envelope.json", "", "this prompt is no longer open"),
        ] as [(String, String, String?)] {
            let reply = try decodeFixture(PromptAnswerEnvelopeFixture.self, name)
            expect(reply.ok && reply.topic == request.method, "\(name) should be an ok reply on the request's method")
            expect(reply.data.promptID == onRow.id && reply.data.delivery == delivery && reply.data.reason == reason, "\(name) drifted from the golden")
        }
    }

    @Test static func usageRefreshFixturesMatch() throws {
        let request = ServeMutationRequests.usageRefresh()
        let golden = try JSONSerialization.jsonObject(with: fixtureData("usage_refresh_request.json")) as? [String: Any]
        expect(golden?["method"] as? String == request.method && golden?["data"] == nil && request.data.isEmpty, "usage.refresh drifted from the golden")
        let reply = try UsageRefreshEnvelopeFixture.decode(fixtureData("usage_refresh_response_envelope.json"))
        expect(reply.ok && reply.topic == request.method && reply.data?.account == DashboardUsageRefresh.account, "usage.refresh reply drifted from the golden")
        let failed = try UsageRefreshEnvelopeFixture.decode(fixtureData("usage_refresh_failed_response_envelope.json"))
        expect(!failed.ok && failed.error?.isEmpty == false, "a failed read should be an error reply that says why")
    }

    private struct UsageRefreshEnvelopeFixture: Decodable {
        struct Payload: Decodable { let account: String }

        let ok: Bool
        let topic: String?
        let data: Payload?
        let error: String?

        static func decode(_ data: Data) throws -> UsageRefreshEnvelopeFixture {
            try JSONDecoder().decode(UsageRefreshEnvelopeFixture.self, from: data)
        }
    }

    @Test static func healthSettingsFixturesMatch() throws {
        let request = try ServeMutationRequests.healthSettings(contextLimitTokens: 175_000, budgetContexts: 6)
        let sent = request.jsonObject(id: "health-settings-request")
        let golden = try JSONSerialization.jsonObject(with: fixtureData("health_settings_request.json")) as? [String: Any]
        expect(sent["id"] as? String == golden?["id"] as? String && sent["method"] as? String == golden?["method"] as? String, "health.settings id or method drifted from the golden")
        expect((sent["data"] as? NSDictionary)?.isEqual(golden?["data"] as? NSDictionary) == true, "health.settings data drifted from the golden: context_limit_tokens and budget_contexts must be JSON numbers")
        let reply = try decodeFixture(HealthSettingsEnvelopeFixture.self, "health_settings_response_envelope.json")
        expect(reply.ok && reply.topic == request.method && reply.data.contextLimitTokens == 175_000 && reply.data.budgetContexts == 6, "health.settings reply drifted from the golden")
    }

    private static func decodeFixture<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try JSONDecoder().decode(T.self, from: fixtureData(name))
    }

    private static func requireUpdate(_ name: String) throws -> RuntimeUpdate {
        guard let update = try ServeContract.update(fromLine: fixtureData(name)) else {
            throw TestFailure("fixture \(name) produced no update")
        }
        return update
    }

    private static func fixtureData(_ name: String) throws -> Data {
        try TestFiles.contractFixture(name)
    }
}

private struct SessionInterruptEnvelopeFixture: Decodable {
    let ok: Bool
    let topic: String
    let data: SessionInterruptPayload
}

private struct AgentAvailabilityEnvelopeFixture: Decodable {
    let topic: String
    let data: AgentAvailability
}

private struct InstructionsEditRequestFixture: Decodable {
    let method: String
    let data: [String: String]
}

private struct InstructionsEditEnvelopeFixture: Decodable {
    struct Payload: Decodable {
        let audience: String
        let projectID: String
        let sessionID: String
        let windowID: String

        enum CodingKeys: String, CodingKey {
            case audience
            case projectID = "project_id"
            case sessionID = "session_id"
            case windowID = "window_id"
        }
    }

    let ok: Bool
    let topic: String
    let data: Payload
}

private struct SessionSendRequestFixture: Decodable {
    let method: String
    let data: [String: String]
}

private struct SessionSendEnvelopeFixture: Decodable {
    let ok: Bool
    let topic: String
    let data: SessionSendPayload
}

private struct PromptAnswerEnvelopeFixture: Decodable {
    let ok: Bool
    let topic: String
    let data: PromptAnswerPayload
}

private struct ProjectDeleteRequestFixture: Decodable {
    let method: String
    let data: [String: String]
}

private struct DashboardTerminalRequestFixture: Decodable {
    let method: String
    let data: [String: String]
}

private struct DashboardTerminalEnvelopeFixture: Decodable {
    let ok: Bool
    let topic: String
    let data: TmuxRoute
}

private struct PullRequestsEnvelopeFixture: Decodable {
    let data: [PullRequestRow]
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

private struct HealthSettingsEnvelopeFixture: Decodable {
    struct Payload: Decodable {
        let contextLimitTokens: Int
        let budgetContexts: Int

        enum CodingKeys: String, CodingKey {
            case contextLimitTokens = "context_limit_tokens"
            case budgetContexts = "budget_contexts"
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
        var name: String?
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

private struct LastMessageEnvelopeFixture: Decodable {
    var data: LastMessagePayload
}

private struct ConversationEnvelopeFixture: Decodable {
    var data: ConversationPayload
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
