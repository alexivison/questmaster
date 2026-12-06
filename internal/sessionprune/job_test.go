//go:build linux || darwin

package sessionprune

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

type listRunner struct {
	mu       sync.Mutex
	sessions []string
	err      error // list-sessions fails with this
}

func (r *listRunner) Run(_ context.Context, args ...string) (string, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if len(args) == 0 || args[0] != "list-sessions" {
		return "", &tmux.ExitError{Code: 1}
	}
	if r.err != nil {
		return "", r.err
	}
	if len(r.sessions) == 0 {
		return "", &tmux.ExitError{Code: 1, Stderr: "no server running"}
	}
	return strings.Join(r.sessions, "\n"), nil
}

func newRouter(store *state.Store, dev *listRunner) *tmuxroute.Router {
	absent := &listRunner{}
	return tmuxroute.New(store, map[string]*tmux.Client{"default": tmux.NewClient(absent), "dev": tmux.NewClient(dev)}, func() string { return "dev" }, nil)
}

func writeOldManifest(t *testing.T, root, id string, age time.Duration) {
	t.Helper()
	raw, err := json.Marshal(map[string]any{"session_id": id, "cwd": "/tmp", "runtime_dir": state.NewRuntimeDir(root, id)})
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(root, id+".json")
	if err := os.WriteFile(path, raw, 0o644); err != nil {
		t.Fatal(err)
	}
	past := time.Now().Add(-age)
	if err := os.Chtimes(path, past, past); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(root, id), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := state.EnsureRuntimeDir(state.NewRuntimeDir(root, id)); err != nil {
		t.Fatal(err)
	}
}

func exists(root, id string) bool {
	for _, p := range []string{filepath.Join(root, id+".json"), filepath.Join(root, id), state.NewRuntimeDir(root, id)} {
		if _, err := os.Lstat(p); err == nil {
			return true
		}
	}
	return false
}

type jobFixture struct {
	root    string
	store   *state.Store
	runner  *listRunner
	job     *Job
	sleeps  []time.Duration
	passes  int
	logs    []string
	stopAt  int // cancel the context at this many sleeps
	cancel  context.CancelFunc
	onSleep func(n int) // runs as sleep number n (1-based) begins
}

func newJobFixture(t *testing.T) *jobFixture {
	t.Helper()
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, t.TempDir()) // the job must not mistake this root for the real one
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	f := &jobFixture{root: root, store: store, runner: &listRunner{}}
	f.job = NewJob(store, newRouter(store, f.runner))
	f.job.logf = func(format string, args ...any) { f.logs = append(f.logs, strings.TrimSpace(format)+"|"+joinArgs(args)) }
	f.job.sleep = func(ctx context.Context, d time.Duration) error {
		f.sleeps = append(f.sleeps, d)
		if f.onSleep != nil {
			f.onSleep(len(f.sleeps))
		}
		if len(f.sleeps) > f.stopAt {
			f.cancel()
		}
		return ctx.Err()
	}
	return f
}

func joinArgs(args []any) string {
	var parts []string
	for _, a := range args {
		if s, ok := a.(string); ok {
			parts = append(parts, s)
		} else if err, ok := a.(error); ok {
			parts = append(parts, err.Error())
		}
	}
	return strings.Join(parts, " ")
}

// run drives the job until it has slept stopAt times and then been cancelled.
func (f *jobFixture) run(t *testing.T, stopAt int) {
	t.Helper()
	f.stopAt = stopAt
	ctx, cancel := context.WithCancel(context.Background())
	f.cancel = cancel
	defer cancel()
	if err := f.job.Run(ctx); err != nil {
		t.Fatalf("Run: %v", err)
	}
}

func TestJobNameAndHasWork(t *testing.T) {
	t.Parallel()
	j := &Job{}
	if j.Name() != "session-prune" || j.HasWork() {
		t.Fatalf("name %q, has work %v", j.Name(), j.HasWork())
	}
}

func TestJobRunsAtStartThenDaily(t *testing.T) {
	f := newJobFixture(t)
	writeOldManifest(t, f.root, "qm-old-1", 40*24*time.Hour)
	// A session that turns old between passes is removed by the second, not the first.
	writeOldManifest(t, f.root, "qm-aging", 29*24*time.Hour)
	f.onSleep = func(n int) {
		switch n {
		case 2: // the first pass has run
			if exists(f.root, "qm-old-1") || !exists(f.root, "qm-aging") {
				t.Errorf("first pass: old exists %v, aging exists %v", exists(f.root, "qm-old-1"), exists(f.root, "qm-aging"))
			}
			past := time.Now().Add(-31 * 24 * time.Hour)
			if err := os.Chtimes(filepath.Join(f.root, "qm-aging.json"), past, past); err != nil {
				t.Error(err)
			}
		case 3:
			if exists(f.root, "qm-aging") {
				t.Error("second pass left the aged session")
			}
		}
	}
	f.run(t, 3)
	want := []time.Duration{time.Minute, 24 * time.Hour, 24 * time.Hour, 24 * time.Hour}
	if len(f.sleeps) != len(want) {
		t.Fatalf("sleeps = %v, want %v", f.sleeps, want)
	}
	for i := range want {
		if f.sleeps[i] != want[i] {
			t.Fatalf("sleeps = %v, want %v", f.sleeps, want)
		}
	}
	removed := 0
	for _, l := range f.logs {
		if strings.HasPrefix(l, "daemon job %s: removed %s|") {
			removed++
		}
	}
	if removed != 6 { // manifest, state dir and runtime dir for each of the two sessions
		t.Fatalf("logged %d removed paths, want 6: %v", removed, f.logs)
	}
}

func TestJobFailedListingPrunesNothingThenRetriesSooner(t *testing.T) {
	f := newJobFixture(t)
	writeOldManifest(t, f.root, "qm-old-1", 40*24*time.Hour)
	f.runner.err = errors.New("tmux exploded")
	f.onSleep = func(n int) {
		if n == 2 && !exists(f.root, "qm-old-1") {
			t.Error("a failed tmux listing pruned a session")
		}
		if n == 2 {
			f.runner.err = nil
		}
	}
	f.run(t, 2)
	if f.sleeps[1] != retryInterval {
		t.Fatalf("sleep after failure = %v, want %v", f.sleeps[1], retryInterval)
	}
	if exists(f.root, "qm-old-1") {
		t.Fatal("the retry did not prune")
	}
}

func TestJobNeverTouchesLiveSessions(t *testing.T) {
	f := newJobFixture(t)
	writeOldManifest(t, f.root, "qm-live", 400*24*time.Hour)
	writeOldManifest(t, f.root, "qm-dead", 400*24*time.Hour)
	f.runner.sessions = []string{"qm-live"}
	f.run(t, 1)
	if !exists(f.root, "qm-live") || exists(f.root, "qm-dead") {
		t.Fatalf("live exists %v, dead exists %v", exists(f.root, "qm-live"), exists(f.root, "qm-dead"))
	}
}

func TestJobSettings(t *testing.T) {
	tests := []struct {
		name     string
		settings string
		// ages of the two sessions are 10 and 40 days; which are left afterwards
		wantLeft []string
		wantLog  string
	}{
		{name: "default is 30 days", wantLeft: []string{"qm-ten"}},
		{name: "custom days", settings: `{"days": 5}`, wantLeft: nil},
		{name: "longer days", settings: `{"days": 60}`, wantLeft: []string{"qm-ten", "qm-forty"}},
		{name: "off", settings: `{"enabled": false, "days": 1}`, wantLeft: []string{"qm-ten", "qm-forty"}},
		{name: "invalid file is the defaults", settings: `{"enabled": false, "days": 0}`, wantLeft: []string{"qm-ten"}, wantLog: "using the defaults"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			f := newJobFixture(t)
			writeOldManifest(t, f.root, "qm-ten", 10*24*time.Hour)
			writeOldManifest(t, f.root, "qm-forty", 40*24*time.Hour)
			if tt.settings != "" {
				if err := os.WriteFile(filepath.Join(f.root, state.PruneSettingsFile), []byte(tt.settings), 0o600); err != nil {
					t.Fatal(err)
				}
			}
			f.run(t, 1)
			var left []string
			for _, id := range []string{"qm-ten", "qm-forty"} {
				if exists(f.root, id) {
					left = append(left, id)
				}
			}
			if strings.Join(left, ",") != strings.Join(tt.wantLeft, ",") {
				t.Fatalf("left %v, want %v", left, tt.wantLeft)
			}
			if tt.wantLog != "" && !strings.Contains(strings.Join(f.logs, "\n"), tt.wantLog) {
				t.Fatalf("logs %v lack %q", f.logs, tt.wantLog)
			}
		})
	}
}

func TestJobStopsWhenContextEnds(t *testing.T) {
	t.Setenv(state.StateRootEnv, t.TempDir())
	root := t.TempDir()
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	job := NewJob(store, newRouter(store, &listRunner{}))
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- job.Run(ctx) }()
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("Run: %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("job did not stop")
	}
}
