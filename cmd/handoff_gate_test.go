package cmd

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

// holdByHandoff gives a master and a worker, and a queued handoff that holds both.
func holdByHandoff(t *testing.T, store *state.Store) (master, worker string) {
	t.Helper()
	master, worker = "qm-gate-master", "qm-gate-worker"
	createManifest(t, store, master, "master", t.TempDir(), "master")
	createWorkerManifest(t, store, worker, master)
	if err := store.SaveHandoff(state.Handoff{
		ID: "handoff-1", MasterID: master, Status: state.HandoffQueued, QueuedAt: time.Now().UTC(),
		Members: []state.HandoffMember{
			{SessionID: master, Agent: "claude", Status: state.HandoffWaiting, Note: "note"},
			{SessionID: worker, Agent: "claude", Status: state.HandoffDeferred, Note: "note"},
		},
	}); err != nil {
		t.Fatal(err)
	}
	return master, worker
}

// stubAgentCLIOnPath lets spawn resolve a claude CLI on a machine without one.
func stubAgentCLIOnPath(t *testing.T) {
	t.Helper()
	binDir := t.TempDir()
	if err := os.WriteFile(filepath.Join(binDir, "claude"), []byte("#!/bin/sh\nexit 0\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", binDir+string(os.PathListSeparator)+os.Getenv("PATH"))
}

func stubHandoffEnsure(t *testing.T) *int {
	t.Helper()
	var calls int
	old := handoffGateEnsure
	handoffGateEnsure = func(context.Context, *state.Store) error { calls++; return nil }
	t.Cleanup(func() { handoffGateEnsure = old })
	return &calls
}

func TestGatedCommandStartsDaemonForPendingHandoff(t *testing.T) {
	for _, tt := range []struct {
		name   string
		args   func(master, worker string) []string
		runner func(worker string) tmux.Runner
	}{
		{name: "continue", args: func(_, w string) []string { return []string{"session", "continue", w} }},
		{name: "send", args: func(_, w string) []string { return []string{"send", w, "hello"} }, runner: func(w string) tmux.Runner { return newSendCaptureRunner(w) }},
		{name: "delete", args: func(m, _ string) []string { return []string{"session", "delete", m} }},
		{name: "tui", args: func(_, w string) []string { return []string{"worker", "tui", w} }},
		{name: "headless", args: func(_, w string) []string { return []string{"worker", "headless", w} }},
		{name: "spawn", args: func(m, _ string) []string {
			return []string{"worker", "spawn", "--master", m, "late", "--prompt", "go"}
		}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			store := setupStore(t)
			t.Setenv(state.StateRootEnv, store.Root())
			calls := stubHandoffEnsure(t)
			stubAgentCLIOnPath(t)
			master, worker := holdByHandoff(t, store)

			var runner tmux.Runner = allPassRunner()
			if tt.runner != nil {
				runner = tt.runner(worker)
			}
			_, err := runCmdErr(t, store, runner, tt.args(master, worker)...)
			if !errors.Is(err, state.ErrHandoffInProgress) {
				t.Fatalf("error = %v, want a handoff refusal", err)
			}
			if !strings.Contains(err.Error(), "qm session handoff --status") {
				t.Fatalf("error = %q, want it to name qm session handoff --status", err)
			}
			if *calls != 1 {
				t.Fatalf("ensure called %d times, want 1", *calls)
			}
		})
	}
}

func TestGatedCommandWithoutPendingHandoffLeavesDaemonAlone(t *testing.T) {
	store := setupStore(t)
	t.Setenv(state.StateRootEnv, store.Root())
	calls := stubHandoffEnsure(t)
	createManifest(t, store, "qm-free", "free", t.TempDir(), "master")

	if _, err := runCmdErr(t, store, allPassRunner(), "session", "continue", "qm-missing"); err == nil || errors.Is(err, state.ErrHandoffInProgress) {
		t.Fatalf("continue missing session = %v, want a plain error", err)
	}
	if _, err := runCmdErr(t, store, allPassRunner(), "session", "delete", "qm-free"); err != nil {
		t.Fatalf("delete free session: %v", err)
	}
	if *calls != 0 {
		t.Fatalf("ensure called %d times, want 0", *calls)
	}
}
