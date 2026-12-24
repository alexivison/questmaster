//go:build linux || darwin

package cmd

import (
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
	if len(config.Jobs) != 5 || config.Jobs[0].Name() != "worker-attention" ||
		config.Jobs[1].Name() != "session-handoff" || config.Jobs[2].Name() != "tui-idle-return" ||
		config.Jobs[3].Name() != "dead-pane-reconcile" || config.Jobs[4].Name() != "session-prune" {
		t.Fatalf("daemon jobs = %#v, want worker-attention, session handoff, TUI idle return, dead pane reconcile and session prune jobs", config.Jobs)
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

func TestDaemonJobsUseAbsoluteStateRootAfterChdir(t *testing.T) {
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
	if err := os.MkdirAll(filepath.Join(absoluteRoot, "handoffs"), 0o700); err != nil {
		t.Fatal(err)
	}
	// A pending handoff record is work the handoff job finds only under this root.
	if err := os.WriteFile(filepath.Join(absoluteRoot, "handoffs", "qm-relative-root.json"), []byte("{}"), 0o600); err != nil {
		t.Fatal(err)
	}
	relativeRoot, err := filepath.Rel(originalDir, absoluteRoot)
	if err != nil {
		t.Fatalf("relative root: %v", err)
	}
	config, err := daemonConfigForTest(state.OpenStore(relativeRoot), tmux.NewClient(&pruneRunner{sessions: map[string]bool{}}))
	if err != nil {
		t.Fatalf("daemon config: %v", err)
	}
	if config.Root != absoluteRoot {
		t.Fatalf("daemon root = %q, want %q", config.Root, absoluteRoot)
	}
	if err := os.Chdir(t.TempDir()); err != nil {
		t.Fatalf("change working directory: %v", err)
	}
	if job := config.Jobs[1]; job.Name() != "session-handoff" || !job.HasWork() {
		t.Fatalf("job %s found no pending handoff after chdir", job.Name())
	}
}
