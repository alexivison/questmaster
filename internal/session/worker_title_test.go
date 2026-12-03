//go:build linux || darwin

package session

import (
	"context"
	"errors"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

// lockedRunner serializes a mockRunner, which keeps unsynchronized maps, so
// several spawns can run against one Service.
type lockedRunner struct {
	mu    sync.Mutex
	inner *mockRunner
}

func (r *lockedRunner) Run(ctx context.Context, args ...string) (string, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.inner.Run(ctx, args...)
}

// newWorkerTitleService returns a Service whose session IDs never repeat, with
// two masters (qm-master, qm-other) and a "Build" worker under qm-master.
func newWorkerTitleService(t *testing.T) (*Service, string) {
	t.Helper()
	svc, runner := setupService(t)
	svc.Client = tmux.NewClient(&lockedRunner{inner: runner})
	var clock, suffix atomic.Int64
	clock.Store(5000)
	svc.Now = func() int64 { return clock.Add(1) }
	svc.RandSuffix = func() int64 { return suffix.Add(1) }

	cwd := t.TempDir()
	createTestManifest(t, svc.Store, "qm-master", "orch", cwd, "")
	createTestManifest(t, svc.Store, "qm-other", "orch", cwd, "")
	build, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: "Build"})
	if err != nil {
		t.Fatalf("spawn Build: %v", err)
	}
	return svc, build.SessionID
}

func TestSpawnRefusesDuplicateWorkerTitle(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name      string
		master    string
		title     string
		beforeFn  func(t *testing.T, svc *Service, buildID string)
		wantClash bool
	}{
		{name: "exact clash", master: "qm-master", title: "Build", wantClash: true},
		{name: "case-only clash", master: "qm-master", title: "bUILD", wantClash: true},
		{name: "whitespace clash", master: "qm-master", title: "  Build  ", wantClash: true},
		{name: "distinct title", master: "qm-master", title: "Docs"},
		{name: "same title under another master", master: "qm-other", title: "Build"},
		{
			name: "stopped worker still counts", master: "qm-master", title: "Build", wantClash: true,
			beforeFn: func(t *testing.T, svc *Service, buildID string) {
				t.Helper()
				// A closed session keeps its manifest and its place in the master's list.
				if err := svc.Client.KillSession(t.Context(), buildID); err != nil {
					t.Fatalf("stop worker: %v", err)
				}
			},
		},
		{
			name: "deleted worker's title can be reused", master: "qm-master", title: "Build",
			beforeFn: func(t *testing.T, svc *Service, buildID string) {
				t.Helper()
				if _, err := svc.Delete(t.Context(), buildID); err != nil {
					t.Fatalf("delete worker: %v", err)
				}
			},
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			svc, buildID := newWorkerTitleService(t)
			if tc.beforeFn != nil {
				tc.beforeFn(t, svc, buildID)
			}

			result, err := svc.Spawn(t.Context(), tc.master, SpawnOpts{Title: tc.title})
			if !tc.wantClash {
				if err != nil {
					t.Fatalf("Spawn(%q) = %v, want success", tc.title, err)
				}
				workers, err := svc.Store.GetWorkers(tc.master)
				if err != nil || !slices.Contains(workers, result.SessionID) {
					t.Fatalf("workers of %s = %v (err %v), want the new worker %s", tc.master, workers, err, result.SessionID)
				}
				return
			}
			var taken *state.WorkerTitleTakenError
			if !errors.As(err, &taken) {
				t.Fatalf("Spawn(%q) = %v, want *WorkerTitleTakenError", tc.title, err)
			}
			if taken.WorkerID != buildID || !strings.Contains(err.Error(), buildID) {
				t.Fatalf("error %q should name the existing worker %s", err, buildID)
			}
			workers, err := svc.Store.GetWorkers(tc.master)
			if err != nil {
				t.Fatal(err)
			}
			if len(workers) != 1 {
				t.Fatalf("workers of %s = %v, want only %s: a refused spawn must leave nothing behind", tc.master, workers, buildID)
			}
		})
	}
}

func TestConcurrentSpawnsOfOneTitleAdmitExactlyOne(t *testing.T) {
	t.Parallel()
	svc, _ := newWorkerTitleService(t)

	const spawns = 6
	titles := []string{"Race", "race", " RACE ", "Race", "rAcE", "Race "}
	type outcome struct {
		id  string
		err error
	}
	outcomes := make([]outcome, spawns)
	var wg sync.WaitGroup
	for i := range spawns {
		wg.Add(1)
		go func() {
			defer wg.Done()
			result, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: titles[i]})
			outcomes[i] = outcome{id: result.SessionID, err: err}
		}()
	}
	wg.Wait()

	winners := ""
	for i, o := range outcomes {
		if o.err == nil {
			if winners != "" {
				t.Fatalf("spawns %q and %q both succeeded", winners, o.id)
			}
			winners = o.id
			continue
		}
		var taken *state.WorkerTitleTakenError
		if !errors.As(o.err, &taken) {
			t.Fatalf("spawn %d (%q) = %v, want *WorkerTitleTakenError", i, titles[i], o.err)
		}
	}
	if winners == "" {
		t.Fatal("no spawn succeeded")
	}
	for i, o := range outcomes {
		if o.err != nil && !strings.Contains(o.err.Error(), winners) {
			t.Fatalf("spawn %d error %q should name the winner %s", i, o.err, winners)
		}
	}
	workers, err := svc.Store.GetWorkers("qm-master")
	if err != nil {
		t.Fatal(err)
	}
	if want := 2; len(workers) != want { // Build plus the winner
		t.Fatalf("workers = %v, want %d (Build and %s)", workers, want, winners)
	}
}
