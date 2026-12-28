//go:build linux || darwin

package serve

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/sessionactivity"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/tracker"
)

func TestSnapshotterTrackerSessionChangeIncludesLastChatAt(t *testing.T) {
	env := seedServeFixture(t)
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	if _, err := snap.TrackerForChange(Change{}); err != nil {
		t.Fatalf("initial Tracker: %v", err)
	}
	chatAt := env.now.Add(-time.Second)
	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.LastChatAt = chatAt
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatalf("update chat timestamp: %v", err)
	}
	got, err := snap.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if err != nil {
		t.Fatalf("tracker change: %v", err)
	}
	if got.Sessions[0].LastChatAt == nil || !got.Sessions[0].LastChatAt.Equal(chatAt) {
		t.Fatalf("last_chat_at = %v, want %s", got.Sessions[0].LastChatAt, chatAt)
	}
}

func TestTrackerSessionHealthIsIndependentForMasterAndStoppedWorker(t *testing.T) {
	env := seedServeFixture(t)
	worker := state.Manifest{
		SessionID: "qm-worker", TmuxServer: "dev_previous", Cwd: env.worktree,
		Agents: []state.AgentManifest{{Name: "pi", Role: "agent"}},
	}
	worker.SetExtra("parent_session", "qm-demo")
	if err := env.store.Create(worker); err != nil {
		t.Fatal(err)
	}
	observedSince := env.now.Add(-time.Hour)
	if err := state.UpdateSessionState("qm-worker", func(ss *state.SessionState) bool {
		ss.Health = state.ConversationState{
			Agent: "pi", ID: "worker-context",
			ConversationHealth: state.ConversationHealth{ObservedSince: observedSince, Compactions: 2},
		}
		return true
	}); err != nil {
		t.Fatal(err)
	}
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	before, err := snap.TrackerForChange(Change{})
	if err != nil {
		t.Fatal(err)
	}
	masterIndex := trackerSessionIndex(before.Sessions, "qm-demo")
	workerIndex := trackerSessionIndex(before.Sessions, "qm-worker")
	if masterIndex < 0 || workerIndex < 0 {
		t.Fatalf("missing master or worker: %+v", before.Sessions)
	}
	master, workerRow := before.Sessions[masterIndex], before.Sessions[workerIndex]
	if master.Health.CreatedAt == "" || !master.Health.Conversation.ObservedSince.IsZero() ||
		workerRow.Status != "stopped" || workerRow.Health.Conversation.Compactions != 2 {
		t.Fatalf("initial health: master = %+v, worker = %+v", master.Health, workerRow.Health)
	}

	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		ss.Health = state.ConversationState{
			Agent: "codex", ID: "master-context",
			ConversationHealth: state.ConversationHealth{ObservedSince: observedSince, Compactions: 1, LastCompactionAt: env.now},
		}
		return true
	}); err != nil {
		t.Fatal(err)
	}
	after, err := snap.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if err != nil {
		t.Fatal(err)
	}
	if after.Sessions[masterIndex].Health.Conversation.Compactions != 1 ||
		after.Sessions[workerIndex].Health != workerRow.Health || after.Sessions[masterIndex].State != master.State {
		t.Fatalf("updated rows: %+v", after.Sessions)
	}
}

func TestTrackerRowsReportModeAndActualRuntime(t *testing.T) {
	env := seedServeFixture(t)
	add := func(id string, agent state.AgentManifest) {
		t.Helper()
		m := state.Manifest{SessionID: id, TmuxServer: "dev_previous", Cwd: env.worktree, Agents: []state.AgentManifest{agent}}
		m.SetExtra("parent_session", "qm-demo")
		if err := env.store.Create(m); err != nil {
			t.Fatal(err)
		}
	}
	add("qm-headless", state.AgentManifest{Name: "claude", Role: "agent", Mode: state.ModeHeadless,
		ActualModel: "claude-sonnet-5-5", ActualReasoningEffort: "medium"})
	add("qm-tui", state.AgentManifest{Name: "claude", Role: "agent", Mode: state.ModeTUI,
		ActualModel: "claude-sonnet-5-5", ActualReasoningEffort: "medium"})
	add("qm-old", state.AgentManifest{Name: "claude", Role: "agent"}) // started before modes existed
	if err := env.store.Create(state.Manifest{SessionID: "qm-shell", TmuxServer: "dev_previous", Cwd: env.worktree}); err != nil {
		t.Fatal(err)
	}

	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	got, err := snap.TrackerForChange(Change{})
	if err != nil {
		t.Fatal(err)
	}
	row := func(id string) SessionSnapshot {
		t.Helper()
		i := trackerSessionIndex(got.Sessions, id)
		if i < 0 {
			t.Fatalf("no row for %s", id)
		}
		return got.Sessions[i]
	}
	if r := row("qm-headless"); r.Mode != "headless" || r.Model != "claude-sonnet-5-5" || r.ReasoningEffort != "medium" {
		t.Errorf("headless row = mode %q model %q effort %q", r.Mode, r.Model, r.ReasoningEffort)
	}
	// A worker switched to its TUI resumes with the flags it started with, so
	// what it reported stays true.
	if r := row("qm-tui"); r.Mode != "tui" || r.Model != "claude-sonnet-5-5" || r.ReasoningEffort != "medium" {
		t.Errorf("tui row = mode %q model %q effort %q", r.Mode, r.Model, r.ReasoningEffort)
	}
	// A TUI that never ran headless reports nothing.
	if r := row("qm-old"); r.Mode != "tui" || r.Model != "" || r.ReasoningEffort != "" {
		t.Errorf("a session from before modes = mode %q model %q effort %q, want a bare tui", r.Mode, r.Model, r.ReasoningEffort)
	}
	if r := row("qm-shell"); r.Mode != "" {
		t.Errorf("a plain terminal has mode %q, want none", r.Mode)
	}
	data, err := json.Marshal(row("qm-shell"))
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{`"mode"`, `"model"`, `"reasoning_effort"`} {
		if strings.Contains(string(data), key) {
			t.Errorf("a plain terminal row carries %s: %s", key, data)
		}
	}
}

func TestSnapshotterTrackerLastExchangeOnlyWhenSet(t *testing.T) {
	exchangeAt := time.Date(2026, 10, 29, 9, 0, 0, 0, time.UTC)
	tests := []struct {
		name string
		kind string
		at   time.Time
		want *ExchangeRow
	}{
		{name: "unset", want: nil},
		{name: "kind without time", kind: "report", want: nil},
		{name: "time without kind", at: exchangeAt, want: nil},
		{name: "report", kind: "report", at: exchangeAt, want: &ExchangeRow{Kind: "report", At: exchangeAt}},
		{name: "instructions", kind: "instructions", at: exchangeAt, want: &ExchangeRow{Kind: "instructions", At: exchangeAt}},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			env := seedServeFixture(t)
			snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
			if _, err := snap.TrackerForChange(Change{}); err != nil {
				t.Fatalf("initial Tracker: %v", err)
			}
			if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
				pane := ss.Panes["agent"]
				pane.LastExchangeKind = tc.kind
				pane.LastExchangeAt = tc.at
				ss.Panes["agent"] = pane
				return true
			}); err != nil {
				t.Fatalf("update exchange: %v", err)
			}
			got, err := snap.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
			if err != nil {
				t.Fatalf("tracker change: %v", err)
			}
			row := got.Sessions[0]
			if !sameExchange(row.LastExchange, tc.want) {
				t.Fatalf("last_exchange = %+v, want %+v", row.LastExchange, tc.want)
			}
			data, err := json.Marshal(row)
			if err != nil {
				t.Fatalf("marshal row: %v", err)
			}
			if hasKey := strings.Contains(string(data), `"last_exchange"`); hasKey != (tc.want != nil) {
				t.Fatalf("row JSON has last_exchange = %t, want %t: %s", hasKey, tc.want != nil, data)
			}
		})
	}
}

func TestSnapshotterTrackerIncludesNarrationCastAndTypicalDuration(t *testing.T) {
	env := seedServeFixture(t)
	startedAt := env.now.Add(-time.Second)
	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.Narration = "It seems that something is still running."
		pane.LastMessage = "It seems that something is still running.\n\nWaiting."
		pane.LastMessageAt = startedAt
		pane.LastMessageFinal = true
		pane.RunningTools = []state.RunningTool{{CallID: "call-1", Tool: "Bash", Command: "go test", StartedAt: startedAt}}
		pane.Tool = "Bash"
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatalf("update cast state: %v", err)
	}
	for _, sample := range []time.Duration{4, 6, 8} {
		if err := state.RecordToolDurationAt(t.Context(), env.store.Root(), "codex", "Bash", "go test", sample*time.Second); err != nil {
			t.Fatalf("record duration: %v", err)
		}
	}

	snap, err := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }).TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("tracker snapshot: %v", err)
	}
	got := snap.Sessions[0]
	if got.Narration != "It seems that something is still running." {
		t.Fatalf("narration = %q", got.Narration)
	}
	if got.LastMessage == nil || got.LastMessage.Text != "It seems that something is still running.\n\nWaiting." || !got.LastMessage.At.Equal(startedAt) || !got.LastMessage.Final {
		t.Fatalf("last message = %+v", got.LastMessage)
	}
	if got.Cast == nil || got.Cast.Tool != "Bash" || !got.Cast.StartedAt.Equal(startedAt) || got.Cast.TypicalMS != 6000 {
		t.Fatalf("cast = %+v, want Bash at %s with 6000ms typical", got.Cast, startedAt)
	}
}

func TestTrackerSessionChangeIncludesPiProgress(t *testing.T) {
	env := seedServeFixture(t)
	snapshotter := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	setProgress := func(progress string) {
		t.Helper()
		if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
			pane := ss.Panes["agent"]
			pane.Agent = "pi"
			pane.PiProgress = progress
			ss.Panes["agent"] = pane
			return true
		}); err != nil {
			t.Fatalf("update progress: %v", err)
		}
	}
	setProgress("")
	if _, err := snapshotter.TrackerForChange(Change{}); err != nil {
		t.Fatalf("initial tracker: %v", err)
	}
	for _, progress := range []string{"Reviewing index changes", ""} {
		setProgress(progress)
		got, err := snapshotter.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
		if err != nil {
			t.Fatalf("tracker change: %v", err)
		}
		if row := got.Sessions[0]; row.PiProgress != progress || row.LatestActivity != "Bash: go test ./..." {
			t.Fatalf("want progress %q with the existing activity, got %+v", progress, row)
		}
	}
}

func TestTrackerRowCarriesTheCompactionOverlayBesideState(t *testing.T) {
	env := seedServeFixture(t)
	snapshotter := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	since := env.now.Add(-20 * time.Second)
	set := func(since time.Time, trigger string) {
		t.Helper()
		if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
			pane := ss.Panes["agent"]
			pane.CompactingSince, pane.CompactingTrigger = since, trigger
			ss.Panes["agent"] = pane
			return true
		}); err != nil {
			t.Fatalf("update compaction: %v", err)
		}
	}
	initial, err := snapshotter.TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("initial tracker: %v", err)
	}
	if initial.Sessions[0].Compacting != nil {
		t.Fatalf("a session that is not compacting has %+v", initial.Sessions[0].Compacting)
	}
	for _, trigger := range []string{"manual", "auto"} {
		set(since, trigger)
		got, err := snapshotter.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
		if err != nil {
			t.Fatalf("tracker change: %v", err)
		}
		row := got.Sessions[0]
		if row.Compacting == nil || row.Compacting.Trigger != trigger || !row.Compacting.Since.Equal(since) {
			t.Fatalf("compacting = %+v, want %s since %s", row.Compacting, trigger, since)
		}
		// The overlay is beside the state: what the row said before still stands.
		if row.State != initial.Sessions[0].State || row.LatestActivity != initial.Sessions[0].LatestActivity {
			t.Fatalf("row state %q activity %q changed from %q %q", row.State, row.LatestActivity, initial.Sessions[0].State, initial.Sessions[0].LatestActivity)
		}
		data, err := json.Marshal(row)
		if err != nil || !strings.Contains(string(data), `"compacting":{"since":"`) || !strings.Contains(string(data), `"trigger":"`+trigger+`"`) {
			t.Fatalf("row JSON = %s, err = %v", data, err)
		}
	}
	set(time.Time{}, "")
	got, err := snapshotter.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if err != nil {
		t.Fatalf("tracker change: %v", err)
	}
	data, _ := json.Marshal(got.Sessions[0])
	if got.Sessions[0].Compacting != nil || strings.Contains(string(data), `"compacting"`) {
		t.Fatalf("a finished compaction stays on the row: %s", data)
	}
}

func TestStoppedTrackerRowsCopyOnlyNarrationFromSessionState(t *testing.T) {
	env := seedServeFixture(t)
	lastChatAt := env.now.Add(-time.Minute)
	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.State = "working"
		pane.Activity = "stale state activity"
		pane.LastKind = "PreToolUse"
		pane.LastEvent = env.now.Add(-time.Minute)
		pane.WorkingSince = env.now.Add(-time.Minute)
		pane.LastChatAt = lastChatAt
		pane.LastExchangeKind = "report"
		pane.LastExchangeAt = lastChatAt
		pane.Narration = "latest narration"
		pane.LastMessage = "latest message"
		pane.LastMessageAt = lastChatAt
		pane.Agent = "pi"
		pane.PiProgress = "Stale heading"
		pane.CompactingSince, pane.CompactingTrigger = env.now.Add(-time.Minute), "auto"
		pane.RunningTools = []state.RunningTool{{Tool: "Bash", StartedAt: env.now.Add(-time.Minute)}}
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatalf("seed stopped session state: %v", err)
	}
	assertStopped := func(path string, row SessionSnapshot) {
		t.Helper()
		if row.Status != "stopped" || row.State != "stopped" || row.Narration != "latest narration" {
			t.Fatalf("%s stopped row state/narration = %#v", path, row)
		}
		if row.LastMessage == nil || row.LastMessage.Text != "latest message" {
			t.Fatalf("%s stopped row last message = %+v", path, row.LastMessage)
		}
		if row.SpokenAt == nil || !row.SpokenAt.Equal(lastChatAt) {
			t.Fatalf("%s stopped row spoken_at = %v", path, row.SpokenAt)
		}
		if row.ElapsedMS != 0 || row.ElapsedSince != nil || row.LatestActivity != "" || row.LastKind != "" || row.LastChatAt != nil || row.LastExchange != nil || row.Cast != nil || row.PiProgress != "" || row.Compacting != nil {
			t.Fatalf("%s stopped row retained live state: %#v", path, row)
		}
	}

	full := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	full.fetcher = func() (tracker.TrackerSnapshot, error) {
		return tracker.TrackerSnapshot{ObservedAt: env.now, Sessions: []tracker.SessionRow{{ID: "qm-demo", Status: "stopped"}}}, nil
	}
	got, err := full.TrackerForChange(Change{BroadTracker: true})
	if err != nil {
		t.Fatalf("full stopped snapshot: %v", err)
	}
	assertStopped("full refresh", got.Sessions[0])

	incremental := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	incremental.fetcher = func() (tracker.TrackerSnapshot, error) {
		return tracker.TrackerSnapshot{ObservedAt: env.now, Sessions: []tracker.SessionRow{{ID: "qm-demo", Status: "active", Agent: "codex"}}}, nil
	}
	if _, err := incremental.TrackerForChange(Change{}); err != nil {
		t.Fatalf("initial active snapshot: %v", err)
	}
	client := tmux.NewClient(fakeTmuxRunner{})
	incremental.router = tmuxroute.New(env.store, map[string]*tmux.Client{"dev_previous": client}, func() string { return "dev_previous" }, nil)
	got, err = incremental.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if err != nil {
		t.Fatalf("incremental stopped snapshot: %v", err)
	}
	assertStopped("incremental update", got.Sessions[0])
}

func TestCastSnapshotUsesCommandThenToolMedianFallback(t *testing.T) {
	t.Parallel()
	result := sessionactivity.Result{
		Agent:       "claude",
		RunningTool: &state.RunningTool{Tool: "Bash", Command: "sleep"},
	}
	commandKey := state.ToolDurationKey{Agent: "claude", Tool: "Bash", Command: "sleep"}
	toolKey := state.ToolDurationKey{Agent: "claude", Tool: "Bash"}
	for _, tc := range []struct {
		name     string
		typicals map[state.ToolDurationKey]int64
		want     int64
	}{
		{name: "command median preferred", typicals: map[state.ToolDurationKey]int64{commandKey: 15000, toolKey: 400}, want: 15000},
		{name: "tool median fallback", typicals: map[state.ToolDurationKey]int64{toolKey: 400}, want: 400},
		{name: "no trained median", typicals: map[state.ToolDurationKey]int64{}, want: 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			if got := castSnapshot(result, "", tc.typicals).TypicalMS; got != tc.want {
				t.Fatalf("typical_ms = %d, want %d", got, tc.want)
			}
		})
	}
}

func TestSnapshotterTrackerActiveSubagentsCountsRunningChildren(t *testing.T) {
	tests := []struct {
		name  string
		count int
		want  int
	}{
		{name: "none", count: 0, want: 0},
		{name: "two running", count: 2, want: 2},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			env := seedServeFixture(t)
			snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
			if _, err := snap.TrackerForChange(Change{}); err != nil {
				t.Fatalf("initial Tracker: %v", err)
			}
			if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
				pane := ss.Panes["agent"]
				pane.ActiveSubagents = make(map[string]string, tc.count)
				for i := 0; i < tc.count; i++ {
					pane.ActiveSubagents[fmt.Sprintf("task-%d", i)] = "general-purpose"
				}
				ss.Panes["agent"] = pane
				return true
			}); err != nil {
				t.Fatalf("update sub-agents: %v", err)
			}
			got, err := snap.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
			if err != nil {
				t.Fatalf("tracker change: %v", err)
			}
			if row := got.Sessions[0]; row.ActiveSubagents != tc.want {
				t.Fatalf("active_subagents = %d, want %d", row.ActiveSubagents, tc.want)
			}
			data, err := json.Marshal(got.Sessions[0])
			if err != nil {
				t.Fatalf("marshal row: %v", err)
			}
			if hasKey := strings.Contains(string(data), `"active_subagents"`); hasKey != (tc.want > 0) {
				t.Fatalf("row JSON has active_subagents = %t, want %t: %s", hasKey, tc.want > 0, data)
			}
		})
	}
}
