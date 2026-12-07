//go:build linux || darwin

package session

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

// W2: Delete should propagate manifest deletion errors.
func TestDelete_PropagatesDeleteError(t *testing.T) {
	t.Parallel()

	storeDir := t.TempDir()
	store, err := state.NewStore(storeDir)
	if err != nil {
		t.Fatal(err)
	}

	sessionID := uniqueRuntimeSessionID(t, "qm-deltest")

	manifestPath := filepath.Join(storeDir, sessionID+".json")
	if err := os.MkdirAll(filepath.Join(manifestPath, "blocker"), 0o755); err != nil {
		t.Fatal(err)
	}

	runner := &testRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if args[0] == "kill-session" {
			return "", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}

	svc := &Service{
		Store:  store,
		Client: tmux.NewClient(runner),
	}

	_, err = svc.Delete(t.Context(), sessionID)
	if err == nil {
		t.Error("expected error when manifest deletion fails, got nil")
	}
}

func TestDeleteCleansWorkerSessionState(t *testing.T) {
	stateRoot := t.TempDir()
	t.Setenv(state.StateRootEnv, stateRoot)
	store, err := state.NewStore(stateRoot)
	if err != nil {
		t.Fatal(err)
	}
	masterID := uniqueRuntimeSessionID(t, "qm-master")
	workerID := uniqueRuntimeSessionID(t, "qm-worker")
	if err := store.Create(state.Manifest{TmuxServer: "questmaster", SessionID: masterID, Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}, Workers: []string{workerID}}); err != nil {
		t.Fatalf("create master manifest: %v", err)
	}
	worker := state.Manifest{TmuxServer: "questmaster", SessionID: workerID}
	worker.SetExtra("parent_session", masterID)
	if err := store.Create(worker); err != nil {
		t.Fatalf("create worker manifest: %v", err)
	}
	for _, sessionID := range []string{masterID, workerID} {
		if err := state.SaveSessionState(sessionID, &state.SessionState{
			SessionID: sessionID,
			Version:   state.SchemaVersion,
		}); err != nil {
			t.Fatalf("save session state %s: %v", sessionID, err)
		}
	}

	svc := &Service{Store: store, Client: tmux.NewClient(noopKillRunner())}
	ref, _ := state.ParsePullRequestRef("owner/repo#1")
	for _, id := range []string{masterID, workerID} {
		if _, err := state.WatchPullRequest(stateRoot, id, ref, time.Now()); err != nil {
			t.Fatal(err)
		}
	}
	dropped, err := svc.Delete(t.Context(), masterID)
	if err != nil {
		t.Fatalf("Delete: %v", err)
	}
	if dropped != 2 {
		t.Fatalf("dropped watches = %d, want 2", dropped)
	}
	prs, err := state.LoadPullRequests(stateRoot)
	if err != nil || len(prs) != 0 {
		t.Fatalf("watches remain: %#v, %v", prs, err)
	}
	for _, sessionID := range []string{masterID, workerID} {
		if _, err := os.Stat(state.SessionStateDir(stateRoot, sessionID)); !os.IsNotExist(err) {
			t.Fatalf("session state dir %s should be removed after delete, err=%v", sessionID, err)
		}
	}
}

func noopKillRunner() *testRunner {
	return &testRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if args[0] == "kill-session" {
			return "", nil
		}
		return "", nil
	}}
}

func TestDeleteRemovesLockFilesOfDeletedSessions(t *testing.T) {
	stateRoot := t.TempDir()
	t.Setenv(state.StateRootEnv, stateRoot)
	store, err := state.NewStore(stateRoot)
	if err != nil {
		t.Fatal(err)
	}
	masterID := uniqueRuntimeSessionID(t, "qm-master")
	workerID := uniqueRuntimeSessionID(t, "qm-worker")
	otherID := uniqueRuntimeSessionID(t, "qm-other")
	if err := store.Create(state.Manifest{TmuxServer: "questmaster", SessionID: masterID, Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}, Workers: []string{workerID}}); err != nil {
		t.Fatal(err)
	}
	worker := state.Manifest{TmuxServer: "questmaster", SessionID: workerID}
	worker.SetExtra("parent_session", masterID)
	if err := store.Create(worker); err != nil {
		t.Fatal(err)
	}
	if err := store.Create(state.Manifest{TmuxServer: "questmaster", SessionID: otherID}); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{masterID, workerID, otherID} {
		for _, p := range store.SessionLockPaths(id) {
			if err := os.WriteFile(p, nil, 0o644); err != nil {
				t.Fatal(err)
			}
		}
	}

	svc := &Service{Store: store, Client: tmux.NewClient(noopKillRunner())}
	if _, err := svc.Delete(t.Context(), masterID); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{masterID, workerID} {
		if left := store.ExistingSessionLocks(id, time.Time{}); len(left) != 0 {
			t.Fatalf("locks of deleted %s left: %v", id, left)
		}
	}
	if left := store.ExistingSessionLocks(otherID, time.Time{}); len(left) != 4 {
		t.Fatalf("an untouched session lost locks: %v", left)
	}
}

func TestDeleteOfUnknownSessionCreatesNoLockFiles(t *testing.T) {
	stateRoot := t.TempDir()
	t.Setenv(state.StateRootEnv, stateRoot)
	store, err := state.NewStore(stateRoot)
	if err != nil {
		t.Fatal(err)
	}
	client := tmux.NewClient(&testRunner{fn: func(_ context.Context, args ...string) (string, error) {
		return "", &tmux.ExitError{Code: 1, Stderr: "no server running"}
	}})
	router := tmuxroute.New(store, map[string]*tmux.Client{"default": client, "test_named": client}, func() string { return "test_named" }, nil)
	svc := &Service{Store: store, Client: client, Router: router}
	if _, err := svc.Delete(t.Context(), "qm-never-existed"); err != nil {
		t.Fatal(err)
	}
	if left := store.ExistingSessionLocks("qm-never-existed", time.Time{}); len(left) != 0 {
		t.Fatalf("delete of an unknown ID left session lock files: %v", left)
	}
}
