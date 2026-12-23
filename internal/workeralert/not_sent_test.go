//go:build linux || darwin

package workeralert

import (
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

// stuckBox is the screen of an idle agent whose input box keeps every text typed into it.
func stuckBox(harness string, typed []string) string {
	text := strings.ReplaceAll(strings.Join(typed, ""), "\n", "\n  ")
	rule := strings.Repeat("─", 40)
	switch harness {
	case "codex":
		return "• Done.\n\n› " + text + "\n\n  example  100% left"
	case "claude":
		return "● Done.\n\n" + rule + "\n❯ " + text + "\n" + rule + "\n  ? for shortcuts"
	}
	return "Done.\n\n" + rule + "\n" + text + "\n" + rule + "\n example"
}

// An alert left typed in the master's input box is not typed a second time: not by the
// next pass, and not by a daemon started later. Pi and Codex would take the second copy,
// since their screen is not read before typing.
func TestAlertTypedButNotSentIsNotTypedAgain(t *testing.T) {
	t.Parallel()
	for _, harness := range []string{"claude", "pi", "codex"} {
		for _, kind := range []string{"blocked", "inactive", "silent", "stopped"} {
			t.Run(harness+"/"+kind, func(t *testing.T) {
				t.Parallel()
				j, master := newAlertFixture(t)
				root := j.store.Root()
				if err := j.store.Update("qm-master", func(m *state.Manifest) { m.Agents[0].Name = harness }); err != nil {
					t.Fatal(err)
				}
				switch kind {
				case "inactive":
					writePane(t, root, "qm-worker", state.PaneState{State: "working", LastWorkActivity: blockedAt})
				case "silent":
					writePane(t, root, "qm-worker", finished())
				case "stopped":
					writePane(t, root, "qm-worker", state.PaneState{State: "stopped", Activity: "signal 9", DiedAt: blockedAt})
				}
				master.screen = func() string { return stuckBox(harness, master.sends) }

				step(t, j)
				pane := loadPane(t, root, "qm-worker")
				if !pane.BlockedAlerted && !pane.InactivityAlerted && pane.SilentAlertedFor.IsZero() && pane.DeathAlertedFor.IsZero() {
					t.Fatal("the typed alert was not acknowledged")
				}
				step(t, j)
				step(t, NewJob(j.store, j.router))
				if len(master.sends) != 1 || master.enters != 2 {
					t.Fatalf("typed %d alerts with %d Enters, want one with two: %q", len(master.sends), master.enters, master.sends)
				}
			})
		}
	}
}
