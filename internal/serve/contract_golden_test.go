//go:build linux || darwin

package serve

import (
	"bytes"
	"encoding/json"
	"flag"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/dirsuggest"
	"github.com/alexivison/questmaster/internal/interrupt"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/modelsuggest"
	"github.com/alexivison/questmaster/internal/pendingprompt"
	"github.com/alexivison/questmaster/internal/prstatus"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmuxconfig"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

var updateContractGoldens = flag.Bool("update", false, "update serve contract golden files")

func TestServeContractGoldens(t *testing.T) {
	for _, fixture := range serveContractFixtures() {
		t.Run(fixture.name, func(t *testing.T) {
			got := marshalContractFixture(t, fixture.value)
			assertContractGolden(t, fixture.name, got)
		})
	}
}

func TestAgentAvailabilityContractGoldens(t *testing.T) {
	t.Parallel()
	store := state.OpenStore(t.TempDir())
	defaults := state.NewRoleDefaultsStore(store.Root())
	if err := defaults.Set("claude", "master", state.RoleDefault{Model: "example-model", ReasoningEffort: "high"}); err != nil {
		t.Fatal(err)
	}
	server := &Server{Snapshotter: NewSnapshotter(store, nil, nil)}
	set := Request{
		ID:     json.RawMessage(`"availability-set"`),
		Method: "agent_availability.set",
		Data:   json.RawMessage(`{"agent":"claude","enabled":"false"}`),
	}
	assertContractGolden(t, "agent_availability_set_request.json", marshalContractFixture(t, set))
	if response := server.HandleRequest(t.Context(), set); response.OK == nil || !*response.OK {
		t.Fatalf("disable agent: %s", response.Error)
	}
	read := Request{ID: json.RawMessage(`"availability-read"`), Method: "agent_availability"}
	response := server.HandleRequest(t.Context(), read)
	if response.OK == nil || !*response.OK {
		t.Fatalf("read availability: %s", response.Error)
	}
	response.ProtocolVersion = ServeProtocolVersion
	assertContractGolden(t, "agent_availability_response_envelope.json", marshalContractFixture(t, response))
}

func TestWriteEnvelopeStampsProtocolVersion(t *testing.T) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	if err := WriteEnvelope(enc, Envelope{Type: "event", Topic: topicTracker, Data: TrackerSnapshot{}}); err != nil {
		t.Fatalf("write envelope: %v", err)
	}

	var env Envelope
	if err := json.Unmarshal(buf.Bytes(), &env); err != nil {
		t.Fatalf("decode envelope: %v", err)
	}
	if env.ProtocolVersion != ServeProtocolVersion {
		t.Fatalf("protocol version = %d, want %d", env.ProtocolVersion, ServeProtocolVersion)
	}
}

type contractFixture struct {
	name  string
	value any
}

func serveContractFixtures() []contractFixture {
	observedAt := time.Date(2026, 6, 19, 4, 20, 0, 0, time.UTC)
	since := observedAt.Add(-2 * time.Minute)
	lastChatAt := observedAt.Add(-time.Minute)
	lastExchange := &ExchangeRow{Kind: "report", At: observedAt.Add(-90 * time.Second)}
	castStartedAt := time.Date(2026, 6, 19, 4, 19, 48, 529000000, time.UTC)
	artifact := ArtifactSnapshot{
		ID: "art-contract-plan", SessionIDs: []string{"qm-demo", "qm-second"}, CreatedBySessionID: "qm-demo",
		Kind:      "html",
		Path:      "/tmp/questmaster/worktrees/app-contract/docs/plan.html",
		Label:     "Plan",
		SessionID: "qm-demo",
		ProjectID: "/tmp/questmaster/.git",
		AddedAt:   observedAt.Add(-time.Minute).Format(time.RFC3339),
		Missing:   true,
	}
	markdownArtifact := ArtifactSnapshot{
		ID: "art-contract-report", SessionIDs: []string{"qm-demo"}, CreatedBySessionID: "qm-demo",
		Kind:      "markdown",
		Path:      "/tmp/questmaster/worktrees/app-contract/docs/report.md",
		Label:     "Report",
		SessionID: "qm-demo",
		ProjectID: "/tmp/questmaster/.git",
		AddedAt:   observedAt.Add(-30 * time.Second).Format(time.RFC3339),
	}
	imageArtifact := ArtifactSnapshot{
		ID: "art-contract-screenshot", SessionIDs: []string{"qm-demo"}, CreatedBySessionID: "qm-demo",
		Kind:      "image",
		Path:      "/tmp/questmaster/worktrees/app-contract/docs/screenshot.png",
		Label:     "Screenshot",
		SessionID: "qm-demo",
		ProjectID: "/tmp/questmaster/.git",
		AddedAt:   observedAt.Add(-20 * time.Second).Format(time.RFC3339),
	}
	orphanArtifact := ArtifactSnapshot{
		ID: "art-contract-orphan", SessionIDs: []string{"qm-orphan"}, CreatedBySessionID: "qm-orphan",
		Kind:      "html",
		Path:      "/tmp/questmaster/old-sessions/qm-orphan/docs/orphan.html",
		Label:     "Orphan",
		SessionID: "qm-orphan",
		ProjectID: "/tmp/questmaster/.git",
		AddedAt:   observedAt.Add(-10 * time.Second).Format(time.RFC3339),
	}
	activeQuest := QuestSnapshot{
		Attachments:  []state.QuestAttachment{{ID: "att-00000000000000000000000000000001", Name: "design.png", Path: "/tmp/example-state/quest-files/att-00000000000000000000000000000001/design.png", Size: 1024}},
		ID:           "qst-1781842800",
		Content:      "Add --search flag to qm quest ls",
		Types:        []string{"bug", "research"},
		Size:         "M",
		PullRequests: []string{"github.com/example/questmaster#12", "ghe.example.com/example/app#7"},
		ProjectID:    "/tmp/questmaster/.git",
		ProjectPath:  "/tmp/questmaster/worktrees/app-contract",
		ProjectName:  "questmaster",
		CreatedAt:    observedAt.Add(-3 * time.Minute).Format(time.RFC3339),
		UpdatedAt:    observedAt.Add(-3 * time.Minute).Format(time.RFC3339),
		SessionID:    "qm-demo",
	}
	secondQuest := QuestSnapshot{
		ID:          "qst-1781842860",
		Content:     "Archive stale artifact notes",
		ProjectID:   "/tmp/questmaster/.git",
		ProjectPath: "/tmp/questmaster/worktrees/app-contract",
		ProjectName: "questmaster",
		CreatedAt:   observedAt.Add(-2 * time.Minute).Format(time.RFC3339),
		UpdatedAt:   observedAt.Add(-time.Minute).Format(time.RFC3339),
	}
	healthScore := 0.52
	colorQuestion := pendingprompt.Question{
		Header: "Color", Text: "Which color should the button be?", FreeText: true,
		Options: []pendingprompt.Option{{Label: "Red", Description: "Matches the warning style"}, {Label: "Blue", Description: "Matches the rest of the page"}},
	}
	toppingsQuestion := pendingprompt.Question{
		Header: "Checks", Text: "Which checks should run before the merge?", Multi: true, FreeText: true,
		Options: []pendingprompt.Option{{Label: "Unit tests", Description: "About a minute"}, {Label: "Lint", Description: "Style and static checks"}, {Label: "End to end"}},
	}
	questionPrompt := func(id string, questions ...pendingprompt.Question) pendingprompt.Prompt {
		return pendingprompt.Prompt{
			ID: id, Kind: pendingprompt.KindQuestion, AskedAt: observedAt.Add(-30 * time.Second),
			Answerable: true, Questions: questions,
		}
	}
	pendingBoth := questionPrompt("9f2c4a1be07d5c36", colorQuestion, toppingsQuestion)
	tracker := TrackerSnapshot{
		ObservedAt:           observedAt,
		HealthLimitTokens:    250000,
		HealthBudgetContexts: 4,
		Sessions: []SessionSnapshot{{
			ID:     "qm-demo",
			Title:  "Serve runtime JSON",
			Status: "active",
			State:  "working",
			Health: state.SessionHealth{
				CreatedAt:    observedAt.Add(-4 * time.Hour).Format(time.RFC3339),
				Score:        &healthScore,
				ScoreReason:  "1.9 of 4 contexts spent, context 183K of 250K",
				BudgetTokens: 1000000,
				SpentTokens:  483000,
				CacheCold:    true,
				Conversation: state.ConversationHealth{
					ObservedSince:             observedAt.Add(-time.Hour),
					LastStartedAt:             observedAt.Add(-30 * time.Minute),
					Compactions:               2,
					LastCompactionAt:          observedAt.Add(-10 * time.Minute),
					AutomaticCompactions:      1,
					LastAutomaticCompactionAt: observedAt.Add(-10 * time.Minute),
					SummarisedTokens:          300000,
					SizedCompactions:          2,
					Size: state.SessionSize{
						Requests:      42,
						ContextTokens: 183000,
						ContextWindow: 475000,
						Totals:        state.TokenUsage{InputTokens: 9000, OutputTokens: 31000, CacheReadTokens: 6400000, CacheWriteTokens: 280000},
						ObservedAt:    observedAt.Add(-time.Minute),
					},
				},
			},
			ElapsedMS:       (2 * time.Minute).Milliseconds(),
			ElapsedSince:    &since,
			LastChatAt:      &lastChatAt,
			LastExchange:    lastExchange,
			ActiveSubagents: 2,
			Narration:       "It seems that something is still ...",
			LastMessage:     &LastMessageRow{Text: "The tests pass.\n\nI will open the PR next.", At: lastChatAt, Final: false},
			SpokenAt:        &lastChatAt,
			ConversationAt:  &lastChatAt,
			PendingPrompt:   &pendingBoth,
			Cast: &CastSnapshot{
				Tool:      "Bash",
				StartedAt: castStartedAt,
				TypicalMS: 6000,
			},
			LatestActivity:    "Bash: go test ./...",
			LastKind:          "PreToolUse",
			WorktreePath:      "/tmp/questmaster/worktrees/app-contract",
			Agent:             "codex",
			SessionType:       "master",
			WorkerCount:       1,
			PullRequestsRev:   "abcdef1234567890",
			PullRequestCounts: &PullRequestCounts{Conflicts: 1, Open: 2, Draft: 1, Merged: 3, Closed: 4},
			Artifacts:         []ArtifactSnapshot{artifact, markdownArtifact, imageArtifact},
			Repo: RepoSnapshot{
				Identity: "/tmp/questmaster/.git",
				Name:     "questmaster",
				Color:    "green",
			},
			DisplayColor: "violet",
			Class:        "wizard",
			Mode:         "tui",
		}, {
			ID:              "qm-claude",
			Title:           "Run the tests",
			Status:          "active",
			State:           "working",
			Agent:           "claude",
			ParentID:        "qm-demo",
			Compacting:      &state.Compacting{Since: observedAt.Add(-20 * time.Second), Trigger: state.CompactTriggerAuto},
			Mode:            "headless",
			Model:           "claude-sonnet-5-5",
			ReasoningEffort: "medium",
			Repo:            RepoSnapshot{Identity: "/tmp/questmaster/.git", Name: "questmaster", Color: "green"},

			RequestedModel:           "sonnet",
			RequestedReasoningEffort: "high",
		}, {
			ID:         "qm-pi",
			Title:      "Inspect the index",
			Status:     "active",
			State:      "working",
			Agent:      "pi",
			ParentID:   "qm-demo",
			PiProgress: "Reviewing index changes",
			Narration:  "I will look at the changed files.",
			Repo:       RepoSnapshot{Identity: "/tmp/questmaster/.git", Name: "questmaster", Color: "green"},

			Mode:           "headless",
			Model:          "example-provider/example-model-2",
			ModelName:      "Example Model 2",
			RequestedModel: "example-model",
		}},
		Projects: []ProjectSnapshot{{
			ID:          "/tmp/questmaster/.git",
			Name:        "questmaster",
			DefaultName: "questmaster",
			Path:        "/tmp/questmaster",
			Color:       "green",
		}, {
			ID:          "/tmp/questmaster/scratch",
			Name:        "Scratch notes",
			DefaultName: "scratch",
			Path:        "/tmp/questmaster/scratch",
		}},
		UnlistedFolders: []UnlistedFolderSnapshot{{
			Path:         "/tmp/questmaster/loose-notes",
			SessionCount: 2,
		}},
		Artifacts: []ArtifactSnapshot{artifact, markdownArtifact, imageArtifact, orphanArtifact},
		Quests:    []QuestSnapshot{activeQuest, secondQuest},
		UsageLimits: []UsageLimitsSnapshot{{
			Account: state.UsageAccountClaude,
			UsageAccount: state.UsageAccount{
				FiveHour: &state.UsageWindow{UsedPercent: 44, ResetsAt: observedAt.Add(3 * time.Hour), ObservedAt: observedAt.Add(-time.Minute)},
				Weekly:   &state.UsageWindow{UsedPercent: 16, ResetsAt: observedAt.Add(96 * time.Hour), ObservedAt: observedAt.Add(-time.Minute)},
			},
		}},
	}
	// Instructions files: the user replaced the default general worker instructions and
	// wrote general shared ones, and this project has its one instructions slot.
	trackerInstructions := TrackerSnapshot{
		ObservedAt:           observedAt,
		Sessions:             []SessionSnapshot{},
		HealthLimitTokens:    175000,
		HealthBudgetContexts: 6,
		Instructions:         &InstructionsSnapshot{Shared: true, Worker: true},
		InstructionsRevs:     &InstructionsRevsSnapshot{Shared: "3f2a9c41d07be815", Worker: "a1b2c3d4e5f60718"},
		Projects: []ProjectSnapshot{{
			ID:               "/tmp/questmaster/.git",
			Name:             "questmaster",
			DefaultName:      "questmaster",
			Path:             "/tmp/questmaster",
			Instructions:     &InstructionsSnapshot{Shared: true},
			InstructionsRevs: &InstructionsRevsSnapshot{Shared: "0123456789abcdef"},
		}, {
			ID:          "/tmp/questmaster/scratch",
			Name:        "Scratch notes",
			DefaultName: "scratch",
			Path:        "/tmp/questmaster/scratch",
		}},
	}
	dirSuggest := dirsuggest.Suggestions{
		Suggestions: []string{"/tmp/project-app", "/tmp/project-log"},
		Recents:     []string{"/tmp/project-app"},
	}
	// The models payload is illustrative, not a model list to maintain: it
	// pins the wire shape (ids, labels, notes, the reported role default and
	// source) that the app decodes.
	models := modelsuggest.Suggestions{
		Agent:   "claude",
		Role:    "master",
		Default: "sonnet",
		Models: []modelsuggest.Model{
			{ID: "opus", Label: "opus", Note: "alias · tracks Claude Opus 5"},
			{ID: "claude-opus-5", Name: "Claude Opus 5", Label: "claude-opus-5", Note: "Claude Opus 5 · 2026-07-24"},
			{ID: "claude-opus-9-unreleased", Label: "claude-opus-9-unreleased", Note: "recent"},
		},
		Source: modelsuggest.SourceCatalog,
	}
	// Also illustrative, not a level list to maintain: it pins the wire shape
	// (the reported role default and the level array) the app decodes.
	reasoningEfforts := ReasoningEffortSuggestions{
		Agent:   "codex",
		Role:    "master",
		Default: "xhigh",
		Efforts: []string{"low", "medium", "high", "xhigh", "max"},
	}
	workerFeed := workerfeed.Response{
		Entries: []workerfeed.Entry{{
			Timestamp:   observedAt,
			WorkerID:    "qm-worker",
			WorkerTitle: "Worker",
			Kind:        "status",
			Text:        "working",
		}, {
			Timestamp:   observedAt.Add(time.Second),
			WorkerID:    "qm-worker",
			WorkerTitle: "Worker",
			Kind:        "action",
			Text:        "Bash",
			Summary:     "Bash: go test ./...",
		}, {
			Timestamp:   observedAt.Add(time.Second),
			WorkerID:    "qm-worker",
			WorkerTitle: "Worker",
			Kind:        "status",
			Text:        "blocked",
			Reason:      "Question: Which branch should this target?",
		}, {
			Timestamp:   observedAt.Add(2 * time.Second),
			WorkerID:    "qm-worker",
			WorkerTitle: "Worker",
			Kind:        "summon",
			Text:        "Explore",
			SubagentID:  "a1",
		}, {
			Timestamp:   observedAt.Add(2 * time.Second),
			WorkerID:    "qm-worker",
			WorkerTitle: "Worker",
			Kind:        workerfeed.KindTask,
			Text:        "Find the callers of sortKey",
			SubagentID:  "a1",
		}, {
			Timestamp:   observedAt.Add(3 * time.Second),
			WorkerID:    "qm-worker",
			WorkerTitle: "Worker",
			Kind:        "dismiss",
			Text:        "Explore",
			SubagentID:  "a1",
		}, {
			Timestamp:   observedAt.Add(3 * time.Second),
			WorkerID:    "qm-worker",
			WorkerTitle: "Worker",
			Kind:        "summon",
			Text:        "Plan",
			Summary:     "Draft the steps",
			SubagentID:  "p1",
		}, {
			Timestamp:   observedAt.Add(4 * time.Second),
			WorkerID:    "qm-worker",
			WorkerTitle: "Worker",
			Kind:        workerfeed.KindMode,
			Text:        state.ModeTUI,
			Reason:      workerfeed.ReasonJump,
		}, {
			Timestamp:   observedAt.Add(5 * time.Second),
			WorkerID:    "qm-worker",
			WorkerTitle: "Worker",
			Kind:        workerfeed.KindMode,
			Text:        state.ModeHeadless,
			Reason:      workerfeed.ReasonIdle,
		}, {
			Timestamp:   observedAt.Add(6 * time.Second),
			WorkerID:    "qm-worker",
			WorkerTitle: "Worker",
			Kind:        workerfeed.KindGuard,
			Text:        "git push --force origin main",
			Reason:      "git-force-push",
			Grant:       "3fk29a",
		}, {
			Timestamp:   observedAt.Add(7 * time.Second),
			WorkerID:    "qm-worker",
			WorkerTitle: "Worker",
			Kind:        workerfeed.KindCompact,
			Text:        "compacting",
			Reason:      state.CompactTriggerAuto,
		}, {
			Timestamp:   observedAt.Add(37 * time.Second),
			WorkerID:    "qm-worker",
			WorkerTitle: "Worker",
			Kind:        workerfeed.KindCompact,
			Text:        "compacted",
			Reason:      state.CompactTriggerAuto,
			DurationMS:  30000,
		}},
		Cursors: map[string]workerfeed.Cursor{
			"qm-worker": {Offset: 128, FileID: "1:42"},
		},
		HasMore: map[string]bool{"qm-worker": true},
		Errors:  map[string]string{"qm-other": "permission denied"},
	}

	return []contractFixture{
		{name: "tracker_payload.json", value: tracker},
		{name: "dir_suggest_payload.json", value: dirSuggest},
		{name: "models_payload.json", value: models},
		{name: "reasoning_efforts_payload.json", value: reasoningEfforts},
		{name: "worker_feed_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response",
			ID:              json.RawMessage(`"worker-feed-request"`),
			OK:              boolPtr(true),
			Topic:           topicWorkerFeed,
			Data:            workerFeed,
		}},
		// A pull that asks for thinking: the request names the thinking position apart from the
		// state one, and the reply carries thinking entries (kind "thinking", for Claude, Pi and
		// Codex alike) with the new position. A request without include_thinking, and its reply,
		// are the fixtures above, unchanged.
		{name: "worker_feed_thinking_request.json", value: Request{
			ID:     json.RawMessage(`"worker-feed-thinking-request"`),
			Method: "worker_feed",
			Data: json.RawMessage(`{"master_id":"qm-master","cursors":{"qm-worker":{"offset":128,"file_id":"1:42"}},` +
				`"visible_worker_ids":["qm-worker"],"include_thinking":true,` +
				`"thinking_cursors":{"qm-worker":{"offset":64,"file_id":"1:43"}}}`),
			ProtocolVersion: ServeProtocolVersion,
		}},
		{name: "worker_feed_thinking_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response",
			ID:              json.RawMessage(`"worker-feed-thinking-request"`),
			OK:              boolPtr(true),
			Topic:           topicWorkerFeed,
			Data: workerfeed.Response{
				Entries: []workerfeed.Entry{{
					Timestamp:   observedAt,
					WorkerID:    "qm-worker",
					WorkerTitle: "Worker",
					Kind:        workerfeed.KindThinking,
					Text:        "The test failed on the second case, so I will read it first.",
				}, {
					Timestamp:   observedAt.Add(time.Second),
					WorkerID:    "qm-worker",
					WorkerTitle: "Worker",
					Kind:        "say",
					Text:        "Reading the failing test.",
				}},
				Cursors:         map[string]workerfeed.Cursor{"qm-worker": {Offset: 192, FileID: "1:42"}},
				ThinkingCursors: map[string]workerfeed.Cursor{"qm-worker": {Offset: 160, FileID: "1:43"}},
				HasMore:         map[string]bool{"qm-worker": false},
			},
		}},
		{name: "pull_requests_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response",
			ID:              json.RawMessage(`"pull-requests-request"`),
			OK:              boolPtr(true),
			Topic:           topicPullRequests,
			Data: []state.PullRequest{
				{Key: "github.com/owner/repo#42", Host: "github.com", Owner: "Owner", Repo: "Repo", Number: 42, Watchers: []state.PullRequestWatcher{{SessionID: "qm-demo", AddedAt: observedAt.Format(time.RFC3339)}}, Status: &state.PullRequestStatus{Title: "Ready to merge", URL: "https://github.com/owner/repo/pull/42", State: "open", HeadSHA: "abc123", UpdatedAt: observedAt.Format(time.RFC3339), Review: "approved", CI: "success", ChangedAt: observedAt.Format(time.RFC3339)}},
				{Key: "github.com/owner/repo#43", Host: "github.com", Owner: "Owner", Repo: "Repo", Number: 43, Watchers: []state.PullRequestWatcher{{SessionID: "qm-demo", AddedAt: observedAt.Format(time.RFC3339)}}, Status: &state.PullRequestStatus{InaccessibleReason: "saml", ChangedAt: observedAt.Format(time.RFC3339)}},
				{Key: "github.com/owner/repo#44", Host: "github.com", Owner: "Owner", Repo: "Repo", Number: 44, Watchers: []state.PullRequestWatcher{{SessionID: "qm-demo", AddedAt: observedAt.Format(time.RFC3339)}}, Status: &state.PullRequestStatus{Title: "Needs a look", Conflicts: true, URL: "https://github.com/owner/repo/pull/44", Author: "example-author", State: "open", HeadSHA: "def456", UpdatedAt: observedAt.Format(time.RFC3339), Review: "commented", CI: "pending", ChangedAt: observedAt.Format(time.RFC3339)}},
			},
		}},
		{name: "pr_refresh_request.json", value: Request{ID: json.RawMessage(`"pr-refresh-request"`), Method: "pr.refresh", Data: json.RawMessage(`{"session_id":"qm-demo","keys":["github.com/owner/repo#42"]}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "tmux_hook_notification_event.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion, Type: "event", Topic: topicTmuxHooks,
			Data: TmuxHookUpdate{Notifications: []tmuxconfig.HookNotification{{Server: "questmaster", Name: "session-closed"}}},
		}},
		{name: "tmux_hook_refresh_event.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion, Type: "event", Topic: topicTmuxHooks,
			Data: TmuxHookUpdate{Refresh: true},
		}},
		{name: "tmux_routes_request.json", value: Request{ID: json.RawMessage(`"tmux-routes-request"`), Method: "tmux.routes", Data: json.RawMessage(`{"session_ids":["qm-example"],"live":true}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "tmux_routes_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion, Type: "response", ID: json.RawMessage(`"tmux-routes-request"`), OK: boolPtr(true), Topic: "tmux.routes",
			Data: []tmuxroute.RouteRecord{{SessionID: "qm-example", Server: "default", ConfigFiles: []string{}, Live: true, CreatedUnix: time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC).Unix()}},
		}},
		{name: "tmux_config_request.json", value: Request{ID: json.RawMessage(`"tmux-config-request"`), Method: "tmux.config", ProtocolVersion: ServeProtocolVersion}},
		{name: "tmux_config_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion, Type: "response", ID: json.RawMessage(`"tmux-config-request"`), OK: boolPtr(true), Topic: "tmux.config",
			Data: tmuxconfig.StatusResult{Config: "/tmp/example/tmux/questmaster.conf", Enforced: "/tmp/example/tmux/enforced.questmaster.conf", EffectiveLabel: "questmaster", Running: true, StartedUnix: 100, Sessions: 1, EditedSinceStart: true, TemplateVersion: 4, BuiltinTemplateVersion: 4},
		}},
		{name: "tmux_config_check_request.json", value: Request{ID: json.RawMessage(`"tmux-config-check-request"`), Method: "tmux.config.check", ProtocolVersion: ServeProtocolVersion}},
		{name: "tmux_config_check_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion, Type: "response", ID: json.RawMessage(`"tmux-config-check-request"`), OK: boolPtr(true), Topic: "tmux.config.check",
			Data: tmuxconfig.CheckResult{OK: true, Errors: []string{}, EffectiveLabel: "questmaster"},
		}},
		{name: "tmux_config_reload_request.json", value: Request{ID: json.RawMessage(`"tmux-config-reload-request"`), Method: "tmux.config.reload", ProtocolVersion: ServeProtocolVersion}},
		{name: "tmux_config_reload_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion, Type: "response", ID: json.RawMessage(`"tmux-config-reload-request"`), OK: boolPtr(true), Topic: "tmux.config.reload",
			Data: tmuxconfig.ReloadResult{Running: true, Errors: []string{}},
		}},
		{name: "tmux_server_restart_request.json", value: Request{ID: json.RawMessage(`"tmux-server-restart-request"`), Method: "tmux.server.restart", ProtocolVersion: ServeProtocolVersion}},
		{name: "tmux_server_restart_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion, Type: "response", ID: json.RawMessage(`"tmux-server-restart-request"`), OK: boolPtr(true), Topic: "tmux.server.restart",
			Data: tmuxconfig.RestartResult{Refused: true, Sessions: 1},
		}},
		// What the app sends for r in the Watcher dock: the whole session, and a reply once it has refreshed.
		{name: "pr_refresh_session_request.json", value: Request{ID: json.RawMessage(`"pr-refresh-session-request"`), Method: "pr.refresh", Data: json.RawMessage(`{"session_id":"qm-demo","wait":true}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "pr_refresh_wake_request.json", value: Request{ID: json.RawMessage(`"pr-wake-request"`), Method: "pr.refresh", Data: json.RawMessage(`{"keys":["github.com/owner/repo#42"],"wait":false}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "pr_refresh_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"pr-refresh-request"`), OK: boolPtr(true), Topic: "pr.refresh",
			Data: struct {
				PullRequests []state.PullRequest            `json:"pull_requests"`
				Hosts        map[string]prstatus.HostResult `json:"hosts"`
			}{[]state.PullRequest{{Key: "github.com/owner/repo#42", Host: "github.com", Owner: "Owner", Repo: "Repo", Number: 42, Watchers: []state.PullRequestWatcher{{SessionID: "qm-demo", AddedAt: observedAt.Format(time.RFC3339)}}, Status: &state.PullRequestStatus{Title: "Ready to merge", State: "open", ChangedAt: observedAt.Format(time.RFC3339)}}}, map[string]prstatus.HostResult{"github.com": {RateLimit: &prstatus.RateLimit{Cost: 1, Remaining: 4999, ResetAt: observedAt.Format(time.RFC3339)}, CheckedAt: observedAt.Format(time.RFC3339)}}},
		}},
		// Editing a project's shared instructions in an editor, and resetting the general worker ones: each request and its reply.
		{name: "instructions_edit_request.json", value: Request{ID: json.RawMessage(`"instructions-edit-request"`), Method: "instructions.edit", Data: json.RawMessage(`{"audience":"shared","project_id":"/tmp/questmaster/.git","session_id":"qm-demo"}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "instructions_edit_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"instructions-edit-request"`), OK: boolPtr(true), Topic: "instructions.edit",
			Data: InstructionsEditResult{Audience: "shared", ProjectID: "/tmp/questmaster/.git", SessionID: "qm-demo", WindowID: "@7"},
		}},
		{name: "instructions_reset_request.json", value: Request{ID: json.RawMessage(`"instructions-reset-request"`), Method: "instructions.reset", Data: json.RawMessage(`{"audience":"worker"}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "instructions_reset_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"instructions-reset-request"`), OK: boolPtr(true), Topic: "instructions.reset",
			Data: InstructionsResetResult{Audience: "worker"},
		}},
		// Reading and writing one slot's text: a project's shared slot read, a write at a base rev, and a write refused because the file changed.
		{name: "instructions_read_request.json", value: Request{ID: json.RawMessage(`"instructions-read-request"`), Method: "instructions.read", Data: json.RawMessage(`{"audience":"shared","project_id":"/tmp/questmaster/.git"}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "instructions_read_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"instructions-read-request"`), OK: boolPtr(true), Topic: "instructions.read",
			Data: InstructionsReadResult{Audience: "shared", ProjectID: "/tmp/questmaster/.git", Text: "Run go test with nice.\n", Exists: true, Rev: "0123456789abcdef", Bytes: 23, LimitBytes: 8192},
		}},
		{name: "instructions_read_default_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"instructions-read-default-request"`), OK: boolPtr(true), Topic: "instructions.read",
			Data: InstructionsReadResult{Audience: "worker", Text: "Ask the master before choosing.\n", Default: true, Bytes: 32, LimitBytes: 8192},
		}},
		{name: "instructions_write_request.json", value: Request{ID: json.RawMessage(`"instructions-write-request"`), Method: "instructions.write", Data: json.RawMessage(`{"audience":"shared","project_id":"/tmp/questmaster/.git","text":"Run go test with nice.\n","base_rev":"fedcba9876543210"}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "instructions_write_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"instructions-write-request"`), OK: boolPtr(true), Topic: "instructions.write",
			Data: InstructionsWriteResult{Audience: "shared", ProjectID: "/tmp/questmaster/.git", Rev: "0123456789abcdef"},
		}},
		{name: "instructions_write_conflict_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"instructions-write-request"`), OK: boolPtr(false),
			Error: "instructions changed since they were read: reload them and save again", ErrorCode: "instructions_conflict",
		}},
		// The latest assistant text of a session in full (the tracker row carries a preview), and the refusal for an unknown session.
		{name: "last_message_request.json", value: Request{ID: json.RawMessage(`"last-message-request"`), Method: "last_message", Data: json.RawMessage(`{"session_id":"qm-demo"}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "last_message_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"last-message-request"`), OK: boolPtr(true), Topic: "last_message",
			Data: LastMessageResult{SessionID: "qm-demo", Text: "The tests pass.\n\nI will open the PR next.", At: timePtr(time.Date(2026, 6, 19, 4, 19, 59, 0, time.UTC))},
		}},
		{name: "last_message_unknown_session_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"last-message-request"`), OK: boolPtr(false),
			Error: "session not found: qm-gone", ErrorCode: "session_not_found",
		}},
		// A session's conversation (the user's words and the agent's final replies), newest last; the tracker row's conversation_at is its change signal.
		{name: "conversation_request.json", value: Request{ID: json.RawMessage(`"conversation-request"`), Method: "conversation", Data: json.RawMessage(`{"session_id":"qm-demo","limit":20}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "conversation_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"conversation-request"`), OK: boolPtr(true), Topic: "conversation",
			Data: ConversationResult{SessionID: "qm-demo", Truncated: true, Entries: []ConversationEntryRow{
				{Role: "user", Text: "Fix the flaky test,\nthen open a PR.", At: time.Date(2026, 6, 19, 4, 18, 0, 0, time.UTC), TakenAt: timePtr(time.Date(2026, 6, 19, 4, 18, 0, 0, time.UTC))},
				{Role: "agent", Text: "The tests pass.\n\nI will open the PR next.", At: time.Date(2026, 6, 19, 4, 19, 59, 0, time.UTC)},
				// A message that arrived mid-turn and waits; once the agent takes it, taken_at is set.
				{Role: "user", Text: "Also bump the version.", At: time.Date(2026, 6, 19, 4, 20, 10, 0, time.UTC), Queued: true},
				{Role: "user", Text: "And the changelog.", At: time.Date(2026, 6, 19, 4, 20, 20, 0, time.UTC), Queued: true, TakenAt: timePtr(time.Date(2026, 6, 19, 4, 20, 31, 0, time.UTC))},
			}},
		}},
		{name: "conversation_empty_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"conversation-request"`), OK: boolPtr(true), Topic: "conversation",
			Data: ConversationResult{SessionID: "qm-demo", Entries: []ConversationEntryRow{}},
		}},
		{name: "conversation_unknown_session_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"conversation-request"`), OK: boolPtr(false),
			Error: "session not found: qm-gone", ErrorCode: "session_not_found",
		}},
		// The session health hand-off limit and budget: the request and the reply that echoes the saved values.
		{name: "health_settings_request.json", value: Request{ID: json.RawMessage(`"health-settings-request"`), Method: "health.settings", Data: json.RawMessage(`{"context_limit_tokens":175000,"budget_contexts":6}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "health_settings_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"health-settings-request"`), OK: boolPtr(true), Topic: "health.settings",
			Data: HealthSettingsResult{ContextLimitTokens: 175000, BudgetContexts: 6},
		}},
		// Deleting a project hides it: the request, and the reply that names the project.
		{name: "project_delete_request.json", value: Request{ID: json.RawMessage(`"project-delete-request"`), Method: "project.delete", Data: json.RawMessage(`{"project_id":"/tmp/questmaster/.git"}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "project_delete_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"project-delete-request"`), OK: boolPtr(true), Topic: "project.delete",
			Data: ProjectDeleteResult{ProjectID: "/tmp/questmaster/.git", Deleted: true},
		}},
		// The Battle Report's own terminal session: the request, and the reply that is its route.
		{name: "dashboard_terminal_request.json", value: Request{ID: json.RawMessage(`"dashboard-terminal-request"`), Method: "dashboard.terminal", Data: json.RawMessage(`{"cwd":"/tmp/questmaster"}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "dashboard_terminal_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"dashboard-terminal-request"`), OK: boolPtr(true), Topic: "dashboard.terminal",
			Data: session.DashboardShellResult{SessionID: "battle-report-questmaster", Server: "questmaster", ConfigFiles: []string{"/tmp/questmaster/tmux/questmaster.conf"}, Live: true, CreatedUnix: 1798034700, Created: true},
		}},
		// Sending a message to a session: the request, and the replies for a message the
		// agent's socket took, one typed into the pane, and one held with the screen's reason.
		{name: "session_send_request.json", value: Request{ID: json.RawMessage(`"session-send-request"`), Method: "session.send", Data: json.RawMessage(`{"session_id":"qm-demo","text":"Please rebase on main."}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "session_send_accepted_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"session-send-request"`), OK: boolPtr(true), Topic: "session.send",
			Data: SessionSendResult{SessionID: "qm-demo", Delivery: "accepted"},
		}},
		{name: "session_send_submitted_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"session-send-request"`), OK: boolPtr(true), Topic: "session.send",
			Data: SessionSendResult{SessionID: "qm-demo", Delivery: "submitted"},
		}},
		{name: "session_send_held_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"session-send-request"`), OK: boolPtr(true), Topic: "session.send",
			Data: SessionSendResult{SessionID: "qm-demo", Delivery: "", Reason: "text is typed in the input line"},
		}},
		// A master's blocking prompt, as the row's pending_prompt carries it (tracker
		// above shows one call with two questions), and answering it.
		{name: "pending_prompt_single_question.json", value: questionPrompt("3b71d09e8a4f2c15", colorQuestion)},
		{name: "pending_prompt_multi_select.json", value: questionPrompt("c4a8e2f015b96d73", toppingsQuestion)},
		{name: "pending_prompt_terminal_only.json", value: pendingprompt.Prompt{ID: "58de91c3a0b7f246", Kind: pendingprompt.KindQuestion, AskedAt: observedAt, Reason: "the prompt is too large to show in full"}},
		{name: "pending_prompt_plan.json", value: pendingprompt.Prompt{
			ID: "7a1d0c9be2f54836", Kind: pendingprompt.KindPlan, AskedAt: observedAt.Add(-30 * time.Second), Answerable: true,
			Plan: "# Add a search flag\n\n1. Parse `--search` in the quest list command.\n2. Cover it with a test.",
		}},
		{name: "pending_prompt_permission.json", value: pendingprompt.Prompt{
			ID: "e05b7c2d19a4f683", Kind: pendingprompt.KindPermission, AskedAt: observedAt.Add(-30 * time.Second), Answerable: true,
			Tool: "Bash", Input: "{\n  \"command\": \"git push origin feat/search\",\n  \"description\": \"Push the branch\"\n}",
		}},
		{name: "prompt_answer_plan_approve_request.json", value: Request{ID: json.RawMessage(`"prompt-answer-request"`), Method: "prompt.answer", Data: json.RawMessage(`{"session_id":"qm-demo","prompt_id":"7a1d0c9be2f54836","decision":"approve"}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "prompt_answer_plan_reject_request.json", value: Request{ID: json.RawMessage(`"prompt-answer-request"`), Method: "prompt.answer", Data: json.RawMessage(`{"session_id":"qm-demo","prompt_id":"7a1d0c9be2f54836","decision":"reject","message":"Add a test for an empty search first."}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "prompt_answer_request.json", value: Request{ID: json.RawMessage(`"prompt-answer-request"`), Method: "prompt.answer", Data: json.RawMessage(`{"session_id":"qm-demo","prompt_id":"9f2c4a1be07d5c36","answers":[{"selected":["Blue"]},{"selected":["Unit tests","Lint"],"text":"and a manual look"}]}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "prompt_answer_accepted_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"prompt-answer-request"`), OK: boolPtr(true), Topic: "prompt.answer",
			Data: PromptAnswerResult{SessionID: "qm-demo", PromptID: "9f2c4a1be07d5c36", Delivery: "accepted"},
		}},
		{name: "prompt_answer_refused_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"prompt-answer-request"`), OK: boolPtr(true), Topic: "prompt.answer",
			Data: PromptAnswerResult{SessionID: "qm-demo", PromptID: "9f2c4a1be07d5c36", Reason: pendingprompt.ReasonGone},
		}},
		// Pausing a session: the request for a master and its workers, and a reply with every outcome.
		{name: "session_interrupt_request.json", value: Request{ID: json.RawMessage(`"session-interrupt-request"`), Method: "session.interrupt", Data: json.RawMessage(`{"session_id":"qm-demo","include_workers":true}`), ProtocolVersion: ServeProtocolVersion}},
		{name: "session_interrupt_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"session-interrupt-request"`), OK: boolPtr(true), Topic: "session.interrupt",
			Data: SessionInterruptResult{SessionID: "qm-demo", Results: []interrupt.Result{
				{SessionID: "qm-demo", Outcome: launcher.OutcomeInterrupted, Reason: launcher.QueuedStoppedReason},
				{SessionID: "qm-demo-worker-1", Outcome: launcher.OutcomeRequested, Reason: "The interrupt was sent, but no answer came back."},
				{SessionID: "qm-demo-worker-2", Outcome: launcher.OutcomeIdle},
				{SessionID: "qm-demo-worker-3", Outcome: launcher.OutcomeRefused, Reason: "There is unsent text in its input box."},
				{SessionID: "qm-demo-worker-4", Outcome: launcher.OutcomeInterrupted, Reason: interrupt.TextTakenReason, RestoredText: "Add a test for an empty search.\nThen run it."},
			}},
		}},
		// Reading Claude's plan usage on demand: the request, and the replies for a read that was stored and one that failed.
		{name: "usage_refresh_request.json", value: Request{ID: json.RawMessage(`"usage-refresh-request"`), Method: "usage.refresh", ProtocolVersion: ServeProtocolVersion}},
		{name: "usage_refresh_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"usage-refresh-request"`), OK: boolPtr(true), Topic: "usage.refresh",
			Data: UsageRefreshResult{Account: "claude"},
		}},
		{name: "usage_refresh_failed_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response", ID: json.RawMessage(`"usage-refresh-request"`), OK: boolPtr(false),
			Error: "claude did not answer in 15s",
		}},
		{name: "tracker_instructions_payload.json", value: trackerInstructions},
		{name: "tracker_event_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "event",
			Topic:           topicTracker,
			Data:            tracker,
		}},
		{name: "tracker_response_envelope.json", value: Envelope{
			ProtocolVersion: ServeProtocolVersion,
			Type:            "response",
			ID:              json.RawMessage(`"tracker-request"`),
			OK:              boolPtr(true),
			Topic:           topicTracker,
			Data:            tracker,
		}},
	}
}

func marshalContractFixture(t *testing.T, value any) []byte {
	t.Helper()

	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetIndent("", "  ")
	if err := enc.Encode(value); err != nil {
		t.Fatalf("marshal contract fixture: %v", err)
	}
	return buf.Bytes()
}

func assertContractGolden(t *testing.T, name string, got []byte) {
	t.Helper()

	path := filepath.Join(contractTestdataDir(t), name)
	if *updateContractGoldens {
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatalf("create contract testdata: %v", err)
		}
		if err := os.WriteFile(path, got, 0o644); err != nil {
			t.Fatalf("write contract golden %s: %v", name, err)
		}
		return
	}

	want, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read contract golden %s: %v (run go test -buildvcs=false ./internal/serve -update)", name, err)
	}
	if !bytes.Equal(got, want) {
		t.Fatalf("contract golden %s changed\nwant:\n%s\ngot:\n%s", name, want, got)
	}
}

func contractTestdataDir(t *testing.T) string {
	t.Helper()

	abs, err := filepath.Abs("testdata")
	if err != nil {
		t.Fatalf("resolve contract testdata dir: %v", err)
	}
	return abs
}
