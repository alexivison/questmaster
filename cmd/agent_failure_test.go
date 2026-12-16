package cmd

import (
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

const failureMaster = "qm-1700000020"

// newFailureStore has a headless worker id listed by a master, so the feed can be read.
func newFailureStore(t *testing.T, id string) *state.Store {
	t.Helper()
	root := t.TempDir()
	t.Setenv("QUESTMASTER_STATE_ROOT", root)
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	for _, m := range []state.Manifest{
		{SessionID: failureMaster, Workers: []string{id}, Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}},
		{SessionID: id, Agents: []state.AgentManifest{{Name: "claude", Role: "agent", Mode: state.ModeHeadless}}},
	} {
		if err := store.Create(m); err != nil {
			t.Fatal(err)
		}
	}
	if err := store.Update(failureMaster, func(m *state.Manifest) { m.SetExtra("session_type", "master") }); err != nil {
		t.Fatal(err)
	}
	return store
}

// feedTexts is what qm session read and the Worker Log show for the worker.
func feedTexts(t *testing.T, store *state.Store, id string) []string {
	t.Helper()
	page, err := workerfeed.ReadHistory(store.Root(), failureMaster, id, "", 20)
	if err != nil {
		t.Fatal(err)
	}
	var texts []string
	for _, e := range page.Entries {
		texts = append(texts, e.Kind+": "+e.Text)
	}
	return texts
}

func loadAgentPane(t *testing.T, store *state.Store, id string) state.PaneState {
	t.Helper()
	ss, err := state.LoadSessionStateAt(store.Root(), id)
	if err != nil || ss == nil {
		t.Fatalf("load state: %v", err)
	}
	return ss.Panes["agent"]
}

// A turn the API refused leaves a blocked row that says why and an error message in
// the feed, credentials masked, so the master is alerted and qm session read shows it.
func TestRecordWorkerFailureTurnBlocksTheRow(t *testing.T) {
	const id = "qm-1700000021"
	store := newFailureStore(t, id)
	at := time.Date(2026, 12, 2, 5, 0, 0, 0, time.UTC)
	// The worker was mid-turn when the API refused it.
	if err := state.InitStartingState(id, map[string]string{"agent": "claude"}); err != nil {
		t.Fatal(err)
	}

	if err := recordWorkerFailure(store, id, "claude", `Invalid API key "api_key": "sk-example-secret" (HTTP 401)`, false, at); err != nil {
		t.Fatal(err)
	}

	pane := loadAgentPane(t, store, id)
	if pane.State != "blocked" || !strings.HasPrefix(pane.Activity, "Error: Invalid API key") {
		t.Errorf("row = %q / %q, want blocked with the error", pane.State, pane.Activity)
	}
	if !pane.HasBlockedEpisode() || pane.BlockedSince.IsZero() || pane.BlockedAlerted {
		t.Errorf("no pending blocked episode for the worker-attention job: %+v", pane)
	}
	feed := strings.Join(feedTexts(t, store, id), "\n")
	if !strings.Contains(feed, "message: Error: Invalid API key") || strings.Contains(feed, "sk-example-secret") {
		t.Errorf("feed = %q, want the error as a visible message, credentials masked", feed)
	}
}

// A launcher that ended leaves a stopped row, not a worker that looks busy.
func TestRecordWorkerFailureEndedStopsTheRow(t *testing.T) {
	const id = "qm-1700000022"
	store := newFailureStore(t, id)
	recordLauncherExit(store, id, "claude", errors.New("Claude exited: exit status 1\nsomething broke"))

	pane := loadAgentPane(t, store, id)
	if pane.State != "stopped" || pane.HasBlockedEpisode() {
		t.Errorf("row = %q (blocked episode %v), want stopped", pane.State, pane.HasBlockedEpisode())
	}
	before := feedTexts(t, store, id)
	if len(before) != 1 || !strings.Contains(before[0], "Error: Claude exited: exit status 1") {
		t.Errorf("feed = %q", before)
	}
	// A launcher that was asked to stop returns nil and records nothing more.
	recordLauncherExit(store, id, "claude", nil)
	if again := feedTexts(t, store, id); len(again) != len(before) {
		t.Errorf("a clean stop was recorded: %q", again)
	}
}

// A previous launcher that is still stopping must not overwrite the new launch's row.
func TestRecordWorkerFailureIgnoresAStaleLauncher(t *testing.T) {
	const id = "qm-1700000023"
	store := newFailureStore(t, id)
	if err := store.Update(id, func(m *state.Manifest) { m.AgentLaunchID = "launch-new" }); err != nil {
		t.Fatal(err)
	}
	t.Setenv(state.AgentLaunchEnv, "launch-old")

	if err := recordWorkerFailure(store, id, "claude", "Invalid API key", false, time.Now().UTC()); err != nil {
		t.Fatal(err)
	}
	if ss, _ := state.LoadSessionStateAt(store.Root(), id); ss != nil && ss.Panes["agent"].State != "" {
		t.Errorf("a stale launcher wrote %+v", ss.Panes["agent"])
	}
}

// A pane closed mid-turn leaves the work lost and the pane empty, so the feed says
// so; the row is left to the hooks, which mark the closed session stopped.
func TestRecordClosedMidTurnAddsAFeedMessageOnly(t *testing.T) {
	const id = "qm-1700000024"
	store := newFailureStore(t, id)
	if err := state.InitStartingState(id, map[string]string{"agent": "claude"}); err != nil {
		t.Fatal(err)
	}
	before := loadAgentPane(t, store, id)

	closedMidTurnRecorder(store, id)()

	if got := feedTexts(t, store, id); len(got) != 1 || got[0] != "message: Stopped: the worker's pane closed mid-turn" {
		t.Errorf("feed = %q", got)
	}
	if after := loadAgentPane(t, store, id); after.State != before.State || after.Activity != before.Activity {
		t.Errorf("the row changed from %q / %q to %q / %q", before.State, before.Activity, after.State, after.Activity)
	}
}

// A previous launcher that a restart replaced must not write into the new launch's feed.
func TestRecordClosedMidTurnIgnoresAStaleLauncher(t *testing.T) {
	const id = "qm-1700000025"
	store := newFailureStore(t, id)
	if err := store.Update(id, func(m *state.Manifest) { m.AgentLaunchID = "launch-new" }); err != nil {
		t.Fatal(err)
	}
	t.Setenv(state.AgentLaunchEnv, "launch-old")

	closedMidTurnRecorder(store, id)()

	if got := feedTexts(t, store, id); len(got) != 0 {
		t.Errorf("a stale launcher wrote %q", got)
	}
}
