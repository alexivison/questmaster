//go:build linux || darwin

package state

import (
	"os"
	"strings"
	"testing"
	"time"
)

func saveAgentPane(t *testing.T, id string, pane PaneState) {
	t.Helper()
	if err := SaveSessionState(id, &SessionState{SessionID: id, Version: SchemaVersion, Panes: map[string]PaneState{"agent": pane}}); err != nil {
		t.Fatal(err)
	}
}

// A jump stops the headless run, whose SessionEnd hook marks the row stopped; the
// launcher seeds the fresh-start row before it execs the TUI, so the row never
// reads as a death.
func TestSeedAgentStartingReplacesWhatTheExitLeft(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-seed-starting"
	then := time.Now().UTC().Add(-time.Hour)
	for _, prior := range []string{"stopped", "idle", "done", "working", "blocked"} {
		saveAgentPane(t, id, PaneState{
			Role: "agent", Agent: "claude", State: prior, Activity: "old", Tool: "Bash", LastKind: "SessionEnd",
			LastEvent: then, WorkingSince: then, BlockedSince: then, BlockedAlerted: true, LastChatStatus: "done",
			ActiveSubagents: map[string]string{"a": "x"}, ActiveSubagentStartedAt: map[string]time.Time{"a": then},
		})
		now := time.Now().UTC()
		if err := SeedAgentStartingAt(root, id, "claude", now); err != nil {
			t.Fatalf("%s row: SeedAgentStartingAt: %v", prior, err)
		}
		ss, err := LoadSessionState(id)
		if err != nil {
			t.Fatal(err)
		}
		pane := ss.Panes["agent"]
		if pane.State != "starting" || pane.Activity != "started" || pane.LastKind != "SessionStart" || pane.Agent != "claude" {
			t.Errorf("%s row: pane = %s %q %s, want the fresh-start row", prior, pane.State, pane.Activity, pane.LastKind)
		}
		if pane.HasBlockedEpisode() || !pane.BlockedSince.IsZero() || pane.BlockedAlerted || pane.Tool != "" ||
			!pane.WorkingSince.IsZero() || pane.LastChatStatus != "" || len(pane.ActiveSubagents) != 0 {
			t.Errorf("%s row: pane keeps the old run: %+v", prior, pane)
		}
		if !pane.LastEvent.Equal(now) {
			t.Errorf("%s row: LastEvent = %v, want the seed time %v", prior, pane.LastEvent, now)
		}
	}
	// A session with no row yet gets one.
	if err := SeedAgentStartingAt(root, "qm-seed-none", "pi", time.Now()); err != nil {
		t.Fatal(err)
	}
	if ss, err := LoadSessionState("qm-seed-none"); err != nil || ss.Panes["agent"].State != "starting" || ss.Panes["agent"].Agent != "pi" {
		t.Errorf("a session with no row: %+v, %v", ss, err)
	}
	if err := SeedAgentStartingAt(root, "../escape", "claude", time.Now()); err == nil {
		t.Error("SeedAgentStartingAt accepted an invalid session ID")
	}
}

func TestMarkTUIWaitingOnDialogBlocksARowTheTUINeverTouched(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-dialog-wait"
	waitStart := time.Now().UTC()
	// What the jump's seed left, before the wait began.
	saveAgentPane(t, id, PaneState{
		Role: "agent", Agent: "claude", State: "starting", Activity: "started", LastKind: "SessionStart",
		LastEvent: waitStart.Add(-time.Second), LastChatStatus: "done",
	})
	now := waitStart.Add(10 * time.Second)
	marked, err := MarkTUIWaitingOnDialogAt(root, id, "claude", "waiting on a dialog", waitStart, now)
	if err != nil || !marked {
		t.Fatalf("MarkTUIWaitingOnDialogAt = %v, %v; want it marked", marked, err)
	}
	ss, err := LoadSessionState(id)
	if err != nil {
		t.Fatal(err)
	}
	pane := ss.Panes["agent"]
	if pane.State != "blocked" || pane.Activity != "waiting on a dialog" || pane.LastKind != LastKindTUIDialogWait {
		t.Errorf("pane = %s %q %s, want the dialog-wait block", pane.State, pane.Activity, pane.LastKind)
	}
	// The block is an alert episode the master is told about once.
	if !pane.HasBlockedEpisode() || !pane.BlockedSince.Equal(now) || pane.BlockedAlerted {
		t.Errorf("blocked episode = since %v alerted %v, want a new episode at %v", pane.BlockedSince, pane.BlockedAlerted, now)
	}
	// The caller writes the blocked status entry; the next done or working one
	// still differs, so it is written too.
	if pane.LastChatStatus != "blocked" {
		t.Errorf("LastChatStatus = %q, want blocked", pane.LastChatStatus)
	}
	log, err := os.ReadFile(SessionStateLogPath(root, id))
	if err != nil || !strings.Contains(string(log), `"state":"blocked"`) || !strings.Contains(string(log), LastKindTUIDialogWait) {
		t.Errorf("state.jsonl = %q, %v; want the blocked event", log, err)
	}

	// Marking again changes nothing: the row is already blocked.
	again, err := MarkTUIWaitingOnDialogAt(root, id, "claude", "other", waitStart, now.Add(time.Minute))
	if err != nil || again {
		t.Errorf("a second mark = %v, %v; want it left alone", again, err)
	}
	if ss, _ := LoadSessionState(id); !ss.Panes["agent"].BlockedSince.Equal(now) {
		t.Errorf("a second mark moved the episode: %v", ss.Panes["agent"].BlockedSince)
	}
}

// Only a TUI that has said nothing is waiting on a dialog: SessionStart fires
// after any trust prompt, so a hook since the wait began means the TUI is up.
func TestMarkTUIWaitingOnDialogLeavesATUIThatHasSpoken(t *testing.T) {
	root := setStateRoot(t)
	waitStart := time.Now().UTC()
	for _, tc := range []struct {
		name string
		pane PaneState
	}{
		{"a hook fired during the wait", PaneState{Role: "agent", State: "starting", LastKind: "SessionStart", LastEvent: waitStart.Add(2 * time.Second)}},
		{"it is working", PaneState{Role: "agent", State: "working", LastKind: "UserPromptSubmit", LastEvent: waitStart.Add(-time.Second)}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			id := "qm-dialog-" + strings.ReplaceAll(tc.name, " ", "-")
			saveAgentPane(t, id, tc.pane)
			marked, err := MarkTUIWaitingOnDialogAt(root, id, "claude", "waiting", waitStart, waitStart.Add(10*time.Second))
			if err != nil || marked {
				t.Fatalf("MarkTUIWaitingOnDialogAt = %v, %v; want it left alone", marked, err)
			}
			ss, _ := LoadSessionState(id)
			if got := ss.Panes["agent"]; got.State != tc.pane.State || got.HasBlockedEpisode() {
				t.Errorf("pane = %+v, want it unchanged", got)
			}
			if _, err := os.Stat(SessionStateLogPath(root, id)); err == nil {
				t.Error("an event was logged for a row that was left alone")
			}
		})
	}
}

// A worker with no row at all (nothing has ever reported) still raises the alert.
func TestMarkTUIWaitingOnDialogCreatesTheRow(t *testing.T) {
	root := setStateRoot(t)
	now := time.Now().UTC()
	marked, err := MarkTUIWaitingOnDialogAt(root, "qm-dialog-nothing", "claude", "waiting", now.Add(-time.Second), now)
	if err != nil || !marked {
		t.Fatalf("MarkTUIWaitingOnDialogAt = %v, %v", marked, err)
	}
	ss, err := LoadSessionState("qm-dialog-nothing")
	if err != nil || ss.Panes["agent"].State != "blocked" || ss.Panes["agent"].Agent != "claude" || ss.Panes["agent"].Role != "agent" {
		t.Errorf("state = %+v, %v", ss, err)
	}
}

func TestTUISwitchingFlagHonorsItsAge(t *testing.T) {
	t.Parallel()
	now := time.Date(2026, 12, 3, 12, 0, 0, 0, time.UTC)
	cases := []struct {
		name string
		set  *time.Time
		want bool
	}{
		{"no flag", nil, false},
		{"fresh", ptr(now.Add(-5 * time.Second)), true},
		{"stale", ptr(now.Add(-time.Hour)), false},
		{"far future", ptr(now.Add(time.Hour)), false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			var m Manifest
			if tc.set != nil {
				SetTUISwitching(&m, *tc.set)
			}
			if got := TUISwitching(m, now); got != tc.want {
				t.Errorf("TUISwitching = %v, want %v", got, tc.want)
			}
			SetTUISwitching(&m, now)
			ClearTUISwitching(&m)
			if TUISwitching(m, now) {
				t.Error("flag survived ClearTUISwitching")
			}
		})
	}
}

func ptr[T any](v T) *T { return &v }

// A relaunch that stopped the old process and could not start a new one leaves a
// row that says so, where the switching flag had kept the exit hook from doing it.
func TestMarkAgentStoppedReplacesAnIdleRowWithTheReason(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-mark-stopped"
	then := time.Now().UTC().Add(-time.Hour)
	saveAgentPane(t, id, PaneState{
		Role: "agent", Agent: "claude", State: "idle", Activity: "old", Tool: "Bash", LastKind: "Stop",
		LastEvent: then, WorkingSince: then, BlockedSince: then, BlockedAlerted: true, LastChatStatus: "done",
		ActiveSubagents: map[string]string{"a": "x"}, ActiveSubagentStartedAt: map[string]time.Time{"a": then},
	})
	now := time.Now().UTC()
	if err := MarkAgentStoppedAt(root, id, "claude", "the working directory is gone", now); err != nil {
		t.Fatalf("MarkAgentStoppedAt: %v", err)
	}
	ss, err := LoadSessionState(id)
	if err != nil {
		t.Fatal(err)
	}
	pane := ss.Panes["agent"]
	if pane.State != "stopped" || pane.Activity != "the working directory is gone" || pane.LastKind != LastKindRelaunchFailed {
		t.Errorf("pane = %s %q %s, want the stopped row with the reason", pane.State, pane.Activity, pane.LastKind)
	}
	if pane.HasBlockedEpisode() || pane.Tool != "" || !pane.WorkingSince.IsZero() || pane.LastChatStatus != "" || len(pane.ActiveSubagents) != 0 {
		t.Errorf("pane keeps the old run: %+v", pane)
	}
	if !pane.LastEvent.Equal(now) {
		t.Errorf("LastEvent = %v, want %v", pane.LastEvent, now)
	}
	log, err := os.ReadFile(SessionStateLogPath(root, id))
	if err != nil || !strings.Contains(string(log), `"state":"stopped"`) {
		t.Errorf("state.jsonl = %q, %v; want the stopped event", log, err)
	}
	if err := MarkAgentStoppedAt(root, "../escape", "claude", "x", now); err == nil {
		t.Error("MarkAgentStoppedAt accepted an invalid session ID")
	}
}

func TestMarkAgentPaneDiedStopsAWorkingRowAndLabelsItsKind(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-mark-died"
	then := time.Now().UTC().Add(-time.Hour)
	saveAgentPane(t, id, PaneState{
		Role: "agent", Agent: "codex", State: "working", Activity: "old", Tool: "Bash", LastKind: "PreToolUse",
		LastEvent: then, WorkingSince: then, LastWorkActivity: then,
	})
	now := time.Now().UTC()
	if err := MarkAgentPaneDiedAt(root, id, "codex", "the agent process ended without reporting (signal 9)", now, now); err != nil {
		t.Fatalf("MarkAgentPaneDiedAt: %v", err)
	}
	ss, err := LoadSessionState(id)
	if err != nil {
		t.Fatal(err)
	}
	pane := ss.Panes["agent"]
	if pane.State != "stopped" || pane.LastKind != LastKindPaneDied || !strings.Contains(pane.Activity, "signal 9") {
		t.Errorf("pane = %s %q %s, want stopped/%s with the exit", pane.State, pane.Activity, pane.LastKind, LastKindPaneDied)
	}
	if !pane.WorkingSince.IsZero() || !pane.LastWorkActivity.IsZero() || pane.Tool != "" {
		t.Errorf("pane keeps the old run: %+v", pane)
	}
	log, err := os.ReadFile(SessionStateLogPath(root, id))
	if err != nil || !strings.Contains(string(log), `"kind":"PaneDied"`) {
		t.Errorf("state.jsonl = %q, %v; want the PaneDied event", log, err)
	}
}
