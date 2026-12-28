package state

import (
	"testing"
	"time"
)

func TestMarkInterruptedAt(t *testing.T) {
	t.Parallel()
	sent := time.Date(2026, 12, 2, 9, 0, 0, 0, time.UTC)
	before, after := sent.Add(-time.Minute), sent.Add(time.Second)
	cases := []struct {
		name string
		pane PaneState
		want bool
	}{
		{"working before the interrupt", PaneState{State: "working", WorkingSince: before}, true},
		{"starting before the interrupt", PaneState{State: "starting", LastEvent: before}, true},
		{"a turn that began after it", PaneState{State: "working", WorkingSince: after}, false},
		{"already ended", PaneState{State: "idle", LastEvent: before}, false},
		{"blocked", PaneState{State: "blocked", LastEvent: before}, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			pane := tc.pane
			pane.Role, pane.Agent, pane.Activity = "agent", "claude", "bash: go test"
			if err := UpdateAndLogAt(root, "qm-pause", &StateEvent{Ts: before, Action: "seed"}, func(ss *SessionState) bool {
				ss.Panes["agent"] = pane
				return true
			}); err != nil {
				t.Fatal(err)
			}
			marked, err := MarkInterruptedAt(root, "qm-pause", sent, after)
			if err != nil || marked != tc.want {
				t.Fatalf("MarkInterruptedAt = %t, %v, want %t", marked, err, tc.want)
			}
			ss, err := LoadSessionStateAt(root, "qm-pause")
			if err != nil {
				t.Fatal(err)
			}
			got := ss.Panes["agent"]
			if tc.want {
				if got.State != "idle" || got.Activity != InterruptedActivity || !got.TurnInterrupted || !got.TurnEndedAt.Equal(after) {
					t.Fatalf("pane = %+v, want an interrupted idle row", got)
				}
			} else if got.State != tc.pane.State || got.Activity != "bash: go test" {
				t.Fatalf("pane = %+v, want it left alone", got)
			}
		})
	}
}
