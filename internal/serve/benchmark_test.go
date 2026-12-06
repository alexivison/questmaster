//go:build linux || darwin

package serve

import (
	"encoding/json"
	"fmt"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/state/statetest"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

// benchmarkLiveSessions is how many sessions the fake tmux server reports.
const benchmarkLiveSessions = 30

var benchmarkTrackerSizes = []int{500, 2000}

// trackerBench is a synthetic state root and the tmux ids that are live in it.
type trackerBench struct {
	seeded statetest.Seeded
	live   []string
}

// benchmarkRoots builds each size's root on first use. A sub-benchmark body
// runs again for each b.N it tries, so a root belongs to the parent benchmark,
// which outlives those runs.
func benchmarkRoots(parent *testing.B) func(*testing.B, int) *trackerBench {
	roots := map[int]*trackerBench{}
	return func(b *testing.B, sessions int) *trackerBench {
		b.Helper()
		if roots[sessions] == nil {
			seeded := statetest.SeedStoppedSessions(parent, filepath.Join(parent.TempDir(), "state"), sessions)
			roots[sessions] = &trackerBench{seeded: seeded, live: seeded.IDs[:benchmarkLiveSessions]}
		}
		root := roots[sessions]
		b.Setenv(state.StateRootEnv, root.seeded.Store.Root())
		return root
	}
}

// snapshotter returns a Snapshotter over the root whose tmux server reports
// the live sessions through a fake Runner.
func (r *trackerBench) snapshotter() *Snapshotter {
	client := tmux.NewClient(fakeTmuxRunner{sessions: strings.Join(r.live, "\n")})
	store := r.seeded.Store
	router := tmuxroute.New(store, map[string]*tmux.Client{statetest.TmuxLabel: client}, func() string { return statetest.TmuxLabel }, nil)
	return NewSnapshotter(store, client, time.Now, router)
}

// reportTrackerSize reports the marshalled snapshot size, total and per row.
func reportTrackerSize(b *testing.B, snap TrackerSnapshot, sessions int) {
	b.Helper()
	if len(snap.Sessions) != sessions {
		b.Fatalf("tracker rows: got %d, want %d", len(snap.Sessions), sessions)
	}
	data, err := json.Marshal(snap)
	if err != nil {
		b.Fatalf("marshal tracker: %v", err)
	}
	b.ReportMetric(float64(len(data)), "tracker-bytes")
	b.ReportMetric(float64(len(data))/float64(len(snap.Sessions)), "tracker-bytes/session")
}

// BenchmarkTrackerSessionChange is one per-session tracker update: the path a
// hook event takes through the Snapshotter once the tracker is cached.
func BenchmarkTrackerSessionChange(b *testing.B) {
	roots := benchmarkRoots(b)
	for _, sessions := range benchmarkTrackerSizes {
		b.Run(fmt.Sprintf("sessions=%d", sessions), func(b *testing.B) {
			root := roots(b, sessions)
			snap := root.snapshotter()
			target := root.live[0]
			change := Change{Topics: []string{topicTracker}, SessionIDs: []string{target}}
			if _, err := snap.TrackerForChange(Change{}); err != nil {
				b.Fatalf("initial tracker: %v", err)
			}

			b.ReportAllocs()
			b.ResetTimer()

			var last TrackerSnapshot
			for i := 0; i < b.N; i++ {
				b.StopTimer()
				// A hook event rewrites the session's state.json, so the row changes.
				touchSessionState(b, root.seeded.Store.Root(), target, i)
				b.StartTimer()

				var err error
				if last, err = snap.TrackerForChange(change); err != nil {
					b.Fatalf("TrackerForChange: %v", err)
				}
			}

			b.StopTimer()
			reportTrackerSize(b, last, sessions)
		})
	}
}

// BenchmarkTrackerFullRebuild is the full tracker rebuild a manifest write
// triggers: the change is broad and lifecycle, so the caches are dropped.
func BenchmarkTrackerFullRebuild(b *testing.B) {
	roots := benchmarkRoots(b)
	for _, sessions := range benchmarkTrackerSizes {
		b.Run(fmt.Sprintf("sessions=%d", sessions), func(b *testing.B) {
			root := roots(b, sessions)
			snap := root.snapshotter()
			change := Change{Topics: []string{topicTracker}, SessionIDs: []string{root.live[0]}, BroadTracker: true, Lifecycle: true}
			if _, err := snap.TrackerForChange(Change{}); err != nil {
				b.Fatalf("initial tracker: %v", err)
			}

			b.ReportAllocs()
			b.ResetTimer()

			var last TrackerSnapshot
			for i := 0; i < b.N; i++ {
				snap.Invalidate(change)
				var err error
				if last, err = snap.TrackerForChange(change); err != nil {
					b.Fatalf("TrackerForChange: %v", err)
				}
			}

			b.StopTimer()
			reportTrackerSize(b, last, sessions)
		})
	}
}

// touchSessionState rewrites a session's state.json through the hook-state
// writer, changing the activity each round.
func touchSessionState(b *testing.B, root, id string, round int) {
	b.Helper()
	now := time.Now().UTC()
	event := &state.StateEvent{Ts: now, Agent: "claude", Role: "agent", Action: "tool", State: "working", Kind: "PreToolUse"}
	err := state.UpdateAndLogAt(root, id, event, func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.State = "working"
		pane.Activity = fmt.Sprintf("Bash: step %d", round)
		pane.LastKind = "PreToolUse"
		pane.LastEvent = now
		if pane.WorkingSince.IsZero() {
			pane.WorkingSince = now
		}
		pane.Seq++
		ss.Panes["agent"] = pane
		ss.SeenAt = now
		return true
	})
	if err != nil {
		b.Fatalf("update state of %s: %v", id, err)
	}
}
