package sessionactivity

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func writeFixtureState(t *testing.T, root, id string, panes map[string]map[string]any, seenAt time.Time) {
	t.Helper()

	dir := filepath.Join(root, id)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}

	doc := map[string]any{
		"session_id": id,
		"version":    1,
		"panes":      panes,
		"seen_at":    seenAt,
	}
	data, err := json.Marshal(doc)
	if err != nil {
		t.Fatalf("marshal fixture: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "state.json"), data, 0o644); err != nil {
		t.Fatalf("write fixture: %v", err)
	}
}

func setStateRoot(t *testing.T) string {
	t.Helper()
	root := t.TempDir()
	t.Setenv("QUESTMASTER_STATE_ROOT", root)
	return root
}

func TestLoadReadsStateJSON(t *testing.T) {
	root := setStateRoot(t)
	now := time.Date(2026, time.May, 20, 12, 0, 0, 0, time.UTC)
	writeFixtureState(t, root, "qm-abc", map[string]map[string]any{
		"agent": {
			"role":       "agent",
			"agent":      "claude",
			"state":      "working",
			"activity":   "Edit foo.go",
			"last_event": now.Add(-2 * time.Second),
			"last_kind":  "PreToolUse",
		},
	}, now)

	got := Load("qm-abc", "")
	if got.State != "working" {
		t.Fatalf("state = %q, want working", got.State)
	}
	if got.Activity != "Edit foo.go" {
		t.Fatalf("activity = %q", got.Activity)
	}
	if got.LastKind != "PreToolUse" {
		t.Fatalf("last_kind = %q", got.LastKind)
	}
}

func TestFromStateCarriesNarrationAndOnlyLiveCast(t *testing.T) {
	t.Parallel()
	startedAt := time.Date(2026, 10, 20, 7, 33, 48, 529000000, time.UTC)
	for _, tc := range []struct {
		name  string
		state string
		cast  bool
	}{
		{name: "working", state: "working", cast: true},
		{name: "done", state: "done", cast: false},
		{name: "idle", state: "idle", cast: false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			result := FromState(&state.SessionState{Panes: map[string]state.PaneState{
				"agent": {
					Agent: "codex", State: tc.state, Narration: "Latest answer",
					RunningTools: []state.RunningTool{{CallID: "call-1", Tool: "Bash", StartedAt: startedAt}},
				},
			}}, "codex")
			if result.Narration != "Latest answer" {
				t.Fatalf("narration = %q, want latest answer", result.Narration)
			}
			if (result.RunningTool != nil) != tc.cast {
				t.Fatalf("running tool = %+v, want cast=%t", result.RunningTool, tc.cast)
			}
			if tc.cast && (result.RunningTool.Tool != "Bash" || !result.RunningTool.StartedAt.Equal(startedAt)) {
				t.Fatalf("running tool = %+v, want Bash at %s", result.RunningTool, startedAt)
			}
		})
	}
}

func TestLoadMissingStateJSONReturnsUnknown(t *testing.T) {
	setStateRoot(t)

	got := Load("qm-no-state", "")
	if got.State != "unknown" {
		t.Fatalf("state = %q, want unknown", got.State)
	}
}

// TestLoadOldWorkingPreservesState verifies that a working pane
// whose last hook event is well in the past keeps its working state.
// Pure-reasoning phases can run for minutes with no hook activity, and
// we must not lie about the state just because we haven't heard from
// the agent recently.
func TestLoadOldWorkingPreservesState(t *testing.T) {
	root := setStateRoot(t)
	now := time.Date(2026, time.May, 20, 12, 0, 0, 0, time.UTC)
	lastEvent := now.Add(-90 * time.Second)
	writeFixtureState(t, root, "qm-old-working", map[string]map[string]any{
		"agent": {
			"role":       "agent",
			"agent":      "codex",
			"state":      "working",
			"activity":   "Bash: long test",
			"last_event": lastEvent,
			"last_kind":  "PreToolUse",
		},
	}, now)

	got := Load("qm-old-working", "")
	if got.State != "working" {
		t.Fatalf("old working pane → state = %q, want working", got.State)
	}
	if got.Activity != "Bash: long test" {
		t.Fatalf("Activity should be preserved, got %q", got.Activity)
	}
	if !got.WorkingSince.Equal(lastEvent) {
		t.Fatalf("WorkingSince = %v, want last_event %v for legacy working pane", got.WorkingSince, lastEvent)
	}
}

func TestLoadOldIdleStaysIdle(t *testing.T) {
	root := setStateRoot(t)
	now := time.Date(2026, time.May, 20, 12, 0, 0, 0, time.UTC)
	writeFixtureState(t, root, "qm-idle", map[string]map[string]any{
		"agent": {
			"role":          "agent",
			"agent":         "claude",
			"state":         "idle",
			"last_event":    now.Add(-10 * time.Minute),
			"working_since": now.Add(-20 * time.Minute),
		},
	}, now)

	got := Load("qm-idle", "")

	if got.State != "idle" {
		t.Fatalf("idle pane should keep state; got %q", got.State)
	}
	if !got.WorkingSince.IsZero() {
		t.Fatalf("idle pane WorkingSince = %v, want zero", got.WorkingSince)
	}
}

func TestLabel(t *testing.T) {
	t.Parallel()

	tests := map[string]struct {
		state string
		alive bool
		want  string
	}{
		"stopped state": {
			state: "stopped",
			alive: true,
			want:  "stopped",
		},
		"unknown live falls back to active": {
			state: "unknown",
			alive: true,
			want:  "active",
		},
		"named state": {
			state: "working",
			alive: true,
			want:  "working",
		},
		"empty live falls back to active": {
			alive: true,
			want:  "active",
		},
		"empty dead falls back to stopped": {
			want: "stopped",
		},
	}

	for name, tc := range tests {
		t.Run(name, func(t *testing.T) {
			if got := Label(tc.state, tc.alive); got != tc.want {
				t.Fatalf("Label(%q, %v) = %q, want %q", tc.state, tc.alive, got, tc.want)
			}
		})
	}
}

// TestLoadRoundTripsWorkingSince verifies the renderer sees the
// PaneState.WorkingSince timestamp the hook recorded, so it can compute
// the working-duration suffix.
func TestLoadRoundTripsWorkingSince(t *testing.T) {
	root := setStateRoot(t)
	now := time.Date(2026, time.May, 20, 12, 0, 0, 0, time.UTC)
	workingSince := now.Add(-30 * time.Second)
	writeFixtureState(t, root, "qm-ws", map[string]map[string]any{
		"agent": {
			"role":          "agent",
			"agent":         "claude",
			"state":         "working",
			"activity":      "Edit foo.go",
			"last_event":    now,
			"last_kind":     "PreToolUse",
			"working_since": workingSince,
		},
	}, now)

	got := Load("qm-ws", "")

	if !got.WorkingSince.Equal(workingSince) {
		t.Fatalf("WorkingSince = %v, want %v", got.WorkingSince, workingSince)
	}
}

func TestFromStateCountsRunningSubagents(t *testing.T) {
	t.Parallel()
	ss := &state.SessionState{Panes: map[string]state.PaneState{"agent": {
		State:           "done",
		ActiveSubagents: map[string]string{"task-1": "general-purpose", "task-2": "Explore"},
	}}}
	if got := FromState(ss, "claude").ActiveSubagents; got != 2 {
		t.Fatalf("ActiveSubagents = %d, want 2 while two sub-agents run after the turn ends", got)
	}
	ss.Panes["agent"] = state.PaneState{State: "done"}
	if got := FromState(ss, "claude").ActiveSubagents; got != 0 {
		t.Fatalf("ActiveSubagents = %d, want 0 with none running", got)
	}
}
