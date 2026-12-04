//go:build linux || darwin

package serve

import (
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// TestSnapshotRecordsObservedTransitionsInItsStoreRoot drives each of the
// snapshot's three observed-transition sites (a tracker refresh, a session
// change and a clock tick) over a finished turn. The global state root holds
// the same session in the same state, so a site that resolves the global root
// writes there and leaves the store's turn done.
func TestSnapshotRecordsObservedTransitionsInItsStoreRoot(t *testing.T) {
	// No t.Parallel: seedServeFixture and the global root use t.Setenv.
	realNow := time.Now()
	for _, tc := range []struct {
		name string
		// endedAgo is how long before the first refresh the turn finished.
		endedAgo time.Duration
		// prime runs a refresh before the clock moves. It must leave the turn
		// done, so the change below is the call that records the transition.
		prime  bool
		change Change
	}{
		{name: "tracker refresh", endedAgo: time.Minute, change: Change{}},
		{name: "session change", endedAgo: state.DoneToIdleGrace / 2, prime: true, change: Change{SessionIDs: []string{"qm-demo"}}},
		{name: "clock tick", endedAgo: state.DoneToIdleGrace / 2, prime: true, change: Change{Clock: true}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			env := seedServeFixture(t)
			ended := realNow.Add(-tc.endedAgo)
			if err := state.SaveSessionState("qm-demo", finishedTurn(ended)); err != nil {
				t.Fatalf("seed store root: %v", err)
			}
			global := t.TempDir()
			t.Setenv(state.StateRootEnv, global)
			if err := state.SaveSessionState("qm-demo", finishedTurn(ended)); err != nil {
				t.Fatalf("seed global root: %v", err)
			}
			globalBefore := treeState(t, global)

			clock := realNow
			snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return clock })
			if tc.prime {
				got, err := snap.TrackerForChange(Change{})
				if err != nil {
					t.Fatalf("prime: %v", err)
				}
				if pane := paneState(t, env.store.Root()); len(got.Sessions) != 1 || got.Sessions[0].State != "done" || pane != "done" {
					t.Fatalf("prime left the pane %q and rows %+v, want a done turn", pane, got.Sessions)
				}
			}
			clock = realNow.Add(time.Minute)
			if _, err := snap.TrackerForChange(tc.change); err != nil {
				t.Fatalf("change: %v", err)
			}

			if got := paneState(t, env.store.Root()); got != "idle" {
				t.Errorf("store root pane = %q, want idle", got)
			}
			if got := treeState(t, global); !reflect.DeepEqual(got, globalBefore) {
				t.Errorf("global state root changed:\nbefore %v\nafter  %v", globalBefore, got)
			}
		})
	}
}

// finishedTurn is the agent pane of a session whose last turn ended at ended.
func finishedTurn(ended time.Time) *state.SessionState {
	return &state.SessionState{
		SessionID: "qm-demo",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "codex", State: "done", LastKind: "Stop", LastEvent: ended},
		},
	}
}

// paneState reads the agent pane's state from root, not from the global root.
func paneState(t *testing.T, root string) string {
	t.Helper()
	ss, err := state.LoadSessionStateAt(root, "qm-demo")
	if err != nil || ss == nil {
		t.Fatalf("load session state at %s: %v", root, err)
	}
	return ss.Panes["agent"].State
}

// treeState maps every entry under root to its mode, size, mtime and contents,
// so a test can tell whether anything under root was created, removed or rewritten.
func treeState(t *testing.T, root string) map[string]string {
	t.Helper()
	entries := map[string]string{}
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(root, path)
		if err != nil {
			return err
		}
		entry := fmt.Sprintf("%s %d %s", info.Mode(), info.Size(), info.ModTime().UTC().Format(time.RFC3339Nano))
		if !d.IsDir() {
			data, err := os.ReadFile(path)
			if err != nil {
				return err
			}
			entry += "\n" + string(data)
		}
		entries[rel] = entry
		return nil
	})
	if err != nil {
		t.Fatalf("walk %s: %v", root, err)
	}
	return entries
}
