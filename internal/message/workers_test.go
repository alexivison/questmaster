//go:build linux || darwin

package message

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

// ---------------------------------------------------------------------------
// Workers tests
// ---------------------------------------------------------------------------

// W1: Workers() collapses all HasSession errors to status "stopped".
// Transient tmux failures (socket timeout, permission denied) should not be
// silently reported as "stopped" — that triggers ghost-pruning of workers
// that are actually running.
func TestWorkers_TmuxErrorNotMaskedAsStopped(t *testing.T) {
	t.Parallel()

	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	// HasSession returns an ExitError with connection-error stderr,
	// matching real tmux behavior (e.g. dead socket).
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", &tmux.ExitError{Code: 1, Stderr: "error connecting to /tmp/tmux-501/default (Permission denied)"}
		}
		return "", nil
	}}

	svc := newService(store, runner)

	workers, err := svc.Workers(t.Context(), "qm-master")

	// After fix: either returns an error OR uses a status other than "stopped".
	if err != nil {
		return // propagating the error is one valid fix
	}

	for _, w := range workers {
		if w.SessionID == "qm-w1" && w.Status == "stopped" {
			t.Error("tmux transport error should not be reported as 'stopped'; " +
				"should be 'error' or Workers() should return an error")
		}
	}
}

func TestWorkers_ReturnsAllWithStatus(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	createWorkerManifest(t, store, "qm-w2", "qm-master")

	// w1 alive, w2 dead
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			target := args[len(args)-1]
			if target == tmux.SessionTarget("qm-w2") {
				return "", &tmux.ExitError{Code: 1}
			}
			return "", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	workers, err := svc.Workers(t.Context(), "qm-master")
	if err != nil {
		t.Fatalf("workers: %v", err)
	}
	if len(workers) != 2 {
		t.Fatalf("expected 2 workers, got %d", len(workers))
	}

	statusMap := make(map[string]string)
	for _, w := range workers {
		statusMap[w.SessionID] = w.Status
	}
	if statusMap["qm-w1"] != "active" {
		t.Fatalf("expected qm-w1 active, got %q", statusMap["qm-w1"])
	}
	if statusMap["qm-w2"] != "stopped" {
		t.Fatalf("expected qm-w2 stopped, got %q", statusMap["qm-w2"])
	}
}

func TestWorkers_UsesHookDerivedPaneState(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-status-master", "master", "master")

	createWorkerManifest(t, store, "qm-status-working", "qm-status-master")
	createWorkerManifest(t, store, "qm-status-idle", "qm-status-master")
	createWorkerManifest(t, store, "qm-status-hookless", "qm-status-master")
	createWorkerManifest(t, store, "qm-status-dead", "qm-status-master")

	writeAgentPaneState(t, "qm-status-working", "working")
	writeAgentPaneState(t, "qm-status-idle", "idle")
	writeAgentPaneState(t, "qm-status-dead", "working")

	live := map[string]bool{
		tmux.SessionTarget("qm-status-working"):  true,
		tmux.SessionTarget("qm-status-idle"):     true,
		tmux.SessionTarget("qm-status-hookless"): true,
	}
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			target := args[len(args)-1]
			if live[target] {
				return "", nil
			}
			return "", &tmux.ExitError{Code: 1}
		}
		return "", &tmux.ExitError{Code: 1}
	}}

	svc := newService(store, runner)
	workers, err := svc.Workers(t.Context(), "qm-status-master")
	if err != nil {
		t.Fatalf("workers: %v", err)
	}

	statusByID := make(map[string]string)
	for _, w := range workers {
		statusByID[w.SessionID] = w.Status
	}
	want := map[string]string{
		"qm-status-working":  "working",
		"qm-status-idle":     "idle",
		"qm-status-hookless": "active",
		"qm-status-dead":     "stopped",
	}
	for id, expected := range want {
		if statusByID[id] != expected {
			t.Fatalf("%s status = %q, want %q", id, statusByID[id], expected)
		}
	}
}

func TestWorkers_CarriesTheCompactionOverlayOfLiveWorkers(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-compact-master", "master", "master")
	createWorkerManifest(t, store, "qm-compact-live", "qm-compact-master")
	createWorkerManifest(t, store, "qm-compact-idle", "qm-compact-master")
	createWorkerManifest(t, store, "qm-compact-dead", "qm-compact-master")
	since := time.Now().UTC().Add(-30 * time.Second).Truncate(time.Second)
	for _, id := range []string{"qm-compact-live", "qm-compact-dead"} {
		writeAgentPaneState(t, id, "working")
		if err := state.UpdateSessionState(id, func(ss *state.SessionState) bool {
			pane := ss.Panes[agentRole]
			pane.CompactingSince, pane.CompactingTrigger = since, "auto"
			ss.Panes[agentRole] = pane
			return true
		}); err != nil {
			t.Fatal(err)
		}
	}
	writeAgentPaneState(t, "qm-compact-idle", "idle")
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" && args[len(args)-1] != tmux.SessionTarget("qm-compact-dead") {
			return "", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	workers, err := newService(store, runner).Workers(t.Context(), "qm-compact-master")
	if err != nil {
		t.Fatalf("workers: %v", err)
	}
	got := make(map[string]WorkerInfo)
	for _, w := range workers {
		got[w.SessionID] = w
	}
	live := got["qm-compact-live"]
	if live.Status != "working" || live.Compacting == nil || live.Compacting.Trigger != "auto" || !live.Compacting.Since.Equal(since) {
		t.Fatalf("live worker = %+v, want working and compacting since %s", live, since)
	}
	if got["qm-compact-idle"].Compacting != nil || got["qm-compact-dead"].Compacting != nil {
		t.Fatalf("an idle or stopped worker is compacting: %+v, %+v", got["qm-compact-idle"], got["qm-compact-dead"])
	}
	data, err := json.Marshal(workers)
	if err != nil || strings.Count(string(data), `"compacting"`) != 1 {
		t.Fatalf("workers JSON = %s, err = %v: only the live worker carries compacting", data, err)
	}
}

func TestWorkers_NoWorkers(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")

	svc := newService(store, idleAndSendRunner(new([]string)))
	workers, err := svc.Workers(t.Context(), "qm-master")
	if err != nil {
		t.Fatalf("workers: %v", err)
	}
	if len(workers) != 0 {
		t.Fatalf("expected 0 workers, got %d", len(workers))
	}
}

func TestWorkers_AutoPrunesGhostEntries(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	// qm-w2 is in master's Workers list but has NO manifest (simulating prune)
	if err := store.AddWorker("qm-master", "qm-w2"); err != nil {
		t.Fatalf("add ghost worker: %v", err)
	}

	// Both workers dead (no tmux sessions)
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", &tmux.ExitError{Code: 1}
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	workers, err := svc.Workers(t.Context(), "qm-master")
	if err != nil {
		t.Fatalf("workers: %v", err)
	}

	// qm-w2 (no manifest + no tmux) should be auto-pruned from the list
	for _, w := range workers {
		if w.SessionID == "qm-w2" {
			t.Fatal("ghost worker qm-w2 (no manifest, no tmux) should have been auto-pruned")
		}
	}

	// Verify qm-w2 was removed from master's Workers list on disk
	remaining, err := store.GetWorkers("qm-master")
	if err != nil {
		t.Fatalf("get workers: %v", err)
	}
	for _, id := range remaining {
		if id == "qm-w2" {
			t.Fatal("ghost worker qm-w2 should have been removed from master's Workers list")
		}
	}
}

func TestWorkers_IncludesTitles(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")

	// Create worker with title
	m := state.Manifest{TmuxServer: "dev_previous",
		SessionID: "qm-w1",
		Title:     "Fix auth bug",
		Cwd:       "/tmp",
		Extra: map[string]json.RawMessage{
			"parent_session": json.RawMessage(`"qm-master"`),
		},
	}
	if err := store.Create(m); err != nil {
		t.Fatalf("create: %v", err)
	}
	if err := store.AddWorker("qm-master", "qm-w1"); err != nil {
		t.Fatalf("add worker: %v", err)
	}

	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	workers, err := svc.Workers(t.Context(), "qm-master")
	if err != nil {
		t.Fatalf("workers: %v", err)
	}
	if len(workers) != 1 {
		t.Fatalf("expected 1 worker, got %d", len(workers))
	}
	if workers[0].Title != "Fix auth bug" {
		t.Fatalf("expected title 'Fix auth bug', got %q", workers[0].Title)
	}
}

func TestWorkers_ReportsModeModelAndEffort(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	m := state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-w1", Title: "headless", Cwd: "/tmp",
		Agents: []state.AgentManifest{{
			Name: "claude", Role: "agent", Mode: state.ModeHeadless, Model: "haiku", ReasoningEffort: "medium",
			ActualModel: "claude-haiku-5-5", ActualReasoningEffort: "medium", ActualModelName: "Haiku",
		}},
		Extra: map[string]json.RawMessage{"parent_session": json.RawMessage(`"qm-master"`)},
	}
	if err := store.Create(m); err != nil {
		t.Fatal(err)
	}
	if err := store.AddWorker("qm-master", "qm-w1"); err != nil {
		t.Fatal(err)
	}
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	workers, err := newService(store, runner).Workers(t.Context(), "qm-master")
	if err != nil || len(workers) != 1 {
		t.Fatalf("workers = %v, %v", workers, err)
	}
	want := state.AgentRuntime{
		Mode: state.ModeHeadless, Model: "claude-haiku-5-5", ReasoningEffort: "medium", ModelName: "Haiku",
		RequestedModel: "haiku", RequestedReasoningEffort: "medium",
	}
	if workers[0].AgentRuntime != want {
		t.Fatalf("runtime = %+v, want %+v", workers[0].AgentRuntime, want)
	}
	out, err := json.Marshal(workers[0])
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{`"mode":"headless"`, `"model":"claude-haiku-5-5"`, `"model_name":"Haiku"`, `"reasoning_effort":"medium"`, `"requested_model":"haiku"`, `"requested_reasoning_effort":"medium"`, `"session_id":"qm-w1"`} {
		if !strings.Contains(string(out), key) {
			t.Errorf("worker JSON lacks %s: %s", key, out)
		}
	}
}
