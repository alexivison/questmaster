package prstatus

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

// An alert left typed in the watcher's input box moves the alert cursor, so no later
// pass types a second copy. The send is the production one, to a pane whose box keeps
// what is typed into it.
func TestAlertTypedButNotSentIsNotTypedAgain(t *testing.T) {
	t.Parallel()
	rule := strings.Repeat("─", 40)
	for harness, screen := range map[string]string{
		"claude": rule + "\n❯ TEXT\n" + rule + "\n  ? for shortcuts",
		"pi":     rule + "\nTEXT\n" + rule + "\n example",
		"codex":  "• Done.\n\n› TEXT\n\n  example  100% left",
	} {
		t.Run(harness, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			store := state.OpenStore(root)
			if err := store.Create(state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-live", RuntimeDir: state.NewRuntimeDir(root, "qm-live"), Agents: []state.AgentManifest{{Name: harness, Role: "agent"}}}); err != nil {
				t.Fatal(err)
			}
			if err := os.MkdirAll(filepath.Dir(state.SessionStatePath(root, "qm-live")), 0o700); err != nil {
				t.Fatal(err)
			}
			if err := state.UpdateAndLogAt(root, "qm-live", &state.StateEvent{Action: "test"}, func(ss *state.SessionState) bool {
				ss.Panes["agent"] = state.PaneState{State: "idle", Role: "agent"}
				return true
			}); err != nil {
				t.Fatal(err)
			}
			var typed []string
			enters := 0
			client := tmux.NewClient(tmuxtest.RunnerFunc(func(_ context.Context, args ...string) (string, error) {
				last := args[len(args)-1]
				switch args[0] {
				case "list-sessions":
					return "qm-live", nil
				case "list-panes":
					return "0 0 agent", nil
				case "display-message":
					if last == "#{pane_in_mode}" {
						return "0", nil
					}
					return "%5\t0", nil
				case "capture-pane":
					return strings.Replace(screen, "TEXT", strings.Join(typed, ""), 1), nil
				case "send-keys":
					if last == "Enter" {
						enters++
					} else {
						typed = append(typed, last)
					}
				}
				return "", nil
			}))
			router := tmuxroute.New(store, map[string]*tmux.Client{"dev_previous": client}, func() string { return "dev_previous" }, nil)
			j := NewJob(root, nil, router)
			pr, _ := state.ParsePullRequestRef("owner/repo#12")
			if _, err := state.WatchPullRequest(root, "qm-live", pr, time.Now().Add(-time.Hour)); err != nil {
				t.Fatal(err)
			}
			if _, err := state.RecordPullRequestEvents(root, pr.Key, []state.PullRequestEvent{{ID: "comment-1", Kind: "comment", OccurredAt: time.Now().Format(time.RFC3339Nano)}}, nil); err != nil {
				t.Fatal(err)
			}
			for range 2 {
				if err := j.deliverPending(t.Context()); err != nil {
					t.Fatal(err)
				}
			}
			if len(typed) != 1 || enters != 2 {
				t.Fatalf("typed %q with %d Enters, want the alert once with two", typed, enters)
			}
			log, err := state.LoadPullRequestEventLog(root, pr.Key)
			if err != nil || log.Cursors["qm-live"].AlertedSeq != 1 {
				t.Fatalf("cursor = %+v, %v; want it advanced", log.Cursors["qm-live"], err)
			}
		})
	}
}
