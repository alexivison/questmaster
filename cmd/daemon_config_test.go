//go:build linux || darwin

package cmd

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/alexivison/questmaster/internal/daemon"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

func daemonConfigForTest(store *state.Store, client *tmux.Client) (daemon.Config, error) {
	root, err := filepath.Abs(store.Root())
	if err != nil {
		return daemon.Config{}, err
	}
	router := tmuxroute.New(state.OpenStore(root), map[string]*tmux.Client{"dev_previous": client}, func() string { return "dev_previous" }, nil)
	return newDaemonConfigWithRouter(store, client, router)
}

func TestDaemonConfigRegistersSessionJobs(t *testing.T) {
	t.Parallel()

	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	config, err := daemonConfigForTest(store, tmux.NewClient(&pruneRunner{sessions: map[string]bool{}}))
	if err != nil {
		t.Fatalf("daemon config: %v", err)
	}
	if len(config.Jobs) != 6 || config.Jobs[0].Name() != "session-class-backfill" ||
		config.Jobs[1].Name() != "worker-attention" || config.Jobs[2].Name() != "session-handoff" ||
		config.Jobs[3].Name() != "tui-idle-return" || config.Jobs[4].Name() != "dead-pane-reconcile" ||
		config.Jobs[5].Name() != "session-prune" {
		t.Fatalf("daemon jobs = %#v, want class-backfill, worker-attention, session handoff, TUI idle return, dead pane reconcile and session prune jobs", config.Jobs)
	}
}

func TestDaemonSessionPruneJobNeverKeepsTheDaemonAlive(t *testing.T) {
	t.Parallel()

	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	config, err := daemonConfigForTest(store, tmux.NewClient(&pruneRunner{sessions: map[string]bool{}}))
	if err != nil {
		t.Fatalf("daemon config: %v", err)
	}
	for _, job := range config.Jobs {
		if job.Name() == "session-prune" && job.HasWork() {
			t.Fatal("session-prune reports work, which would keep an idle daemon alive")
		}
	}
}

func TestDaemonClassBackfillUsesAbsoluteStateRootAfterChdir(t *testing.T) {
	originalDir, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		if err := os.Chdir(originalDir); err != nil {
			t.Errorf("restore working directory: %v", err)
		}
	}()

	absoluteRoot := filepath.Join(t.TempDir(), "state")
	store, err := state.NewStore(absoluteRoot)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	if err := store.Create(state.Manifest{TmuxServer: "dev_previous",
		SessionID: "qm-relative-root",
		Agents:    []state.AgentManifest{{Name: "codex", Role: "agent"}},
	}); err != nil {
		t.Fatalf("create master: %v", err)
	}
	relativeRoot, err := filepath.Rel(originalDir, absoluteRoot)
	if err != nil {
		t.Fatalf("relative root: %v", err)
	}
	config, err := daemonConfigForTest(state.OpenStore(relativeRoot), tmux.NewClient(&pruneRunner{sessions: map[string]bool{"qm-relative-root": true}}))
	if err != nil {
		t.Fatalf("daemon config: %v", err)
	}
	if config.Root != absoluteRoot {
		t.Fatalf("daemon root = %q, want %q", config.Root, absoluteRoot)
	}
	if err := os.Chdir(t.TempDir()); err != nil {
		t.Fatalf("change working directory: %v", err)
	}
	watcher := watchManifestDirectory(t, store.Root())

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- config.Jobs[0].Run(ctx) }()
	waitForManifestDisplayClass(t, watcher, store, "qm-relative-root", done)
	cancel()
	if err := <-done; err != nil {
		t.Fatalf("backfill after cancellation: %v", err)
	}
}
