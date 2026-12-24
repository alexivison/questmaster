//go:build linux || darwin

package message

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// ---------------------------------------------------------------------------
// Read tests
// ---------------------------------------------------------------------------

func TestReadPlainTerminalCapturesWorkspacePaneRaw(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	sessionID := "qm-plain-read"
	createPlainManifest(t, store, sessionID, "plain")

	var captureTarget string
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", nil
		}
		if len(args) >= 1 && args[0] == "list-panes" {
			t.Fatalf("plain read should capture the session's pane directly, not resolve roles")
		}
		if len(args) >= 1 && args[0] == "capture-pane" {
			captureTarget = flagValue(args, "-t")
			return "\nfirst\n\n  second  \nthird\n", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)

	output, err := svc.Read(t.Context(), sessionID, 2)
	if err != nil {
		t.Fatalf("read: %v", err)
	}
	// The session's own pane, whatever the server's base indexes make it.
	if captureTarget != tmux.SessionTarget(sessionID) {
		t.Fatalf("capture target = %q, want the session's pane %q", captureTarget, tmux.SessionTarget(sessionID))
	}
	if output != "second\nthird" {
		t.Fatalf("plain read output = %q, want trimmed tail", output)
	}
}

func TestRead_PiUsesActivitySidecarWithoutCapture(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	sessionID := "qm-pi-read-sidecar"
	createManifest(t, store, sessionID, "pi worker", "")
	setAgent(t, store, sessionID, "pi")
	writePiActivityState(t, sessionID, piActivityFixture{
		State:     "working",
		LastEvent: time.Now().Add(-time.Hour), // stale is still usable for read output
		Activity:  "fallback snippet",
		Recent:    []string{"one", "two", "three", "four"},
	})

	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", nil
		}
		if len(args) >= 1 && (args[0] == "list-panes" || args[0] == "capture-pane") {
			t.Fatalf("Pi sidecar read should not call tmux %s", args[0])
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	output, err := svc.Read(t.Context(), sessionID, 2)
	if err != nil {
		t.Fatalf("read: %v", err)
	}
	want := "three\nfour"
	if output != want {
		t.Fatalf("expected sidecar recent tail %q, got %q", want, output)
	}
}

// noPaneCaptureRunner is a running session whose pane must never be read.
func noPaneCaptureRunner(t *testing.T) *mockRunner {
	t.Helper()
	return &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", nil
		}
		if len(args) >= 1 && (args[0] == "list-panes" || args[0] == "capture-pane") {
			t.Errorf("an agent session's pane was read: tmux %v", args)
		}
		return "", &tmux.ExitError{Code: 1}
	}}
}

func recordFeed(t *testing.T, store *state.Store, workerID string, entries ...[2]string) {
	t.Helper()
	at := time.Now().Add(-time.Minute)
	for i, e := range entries {
		if err := workerfeed.RecordChatEntryAt(store.Root(), workerID, e[0], e[1], at.Add(time.Duration(i)*time.Second)); err != nil {
			t.Fatalf("record feed entry: %v", err)
		}
	}
}

func TestRead_AgentWorkerReadsItsFeedNotItsPane(t *testing.T) {
	t.Parallel()
	for _, agentName := range []string{"claude", "codex", "pi", "opencode"} {
		t.Run(agentName, func(t *testing.T) {
			t.Parallel()
			store := setupStore(t)
			createManifest(t, store, "qm-master", "master", "master")
			workerID := "qm-feed-" + agentName
			createWorkerManifest(t, store, workerID, "qm-master")
			setAgent(t, store, workerID, agentName)
			recordFeed(t, store, workerID,
				[2]string{"instructions", "fix the login bug"},
				[2]string{"action", "Bash"},
				[2]string{"action", "Edit"},
				[2]string{"report", "all fixed"},
			)
			output, err := newService(store, noPaneCaptureRunner(t)).Read(t.Context(), workerID, 50)
			if err != nil {
				t.Fatalf("read: %v", err)
			}
			for _, want := range []string{"[Instructions] fix the login bug", "Cast [Bash] [Edit]", "[Report] all fixed"} {
				if !strings.Contains(output, want) {
					t.Errorf("output lacks %q:\n%s", want, output)
				}
			}
		})
	}
}

// Pi's own recent lines say nothing of mode switches, so a read of a Pi worker that
// has them still shows its newest switches, and the other harnesses show them in
// the feed they read.
func TestRead_ModeEntriesShowForEveryHarness(t *testing.T) {
	t.Parallel()
	for _, agentName := range []string{"claude", "codex", "pi", "opencode"} {
		for _, withRecent := range []bool{false, true} {
			if withRecent && agentName != "pi" {
				continue
			}
			t.Run(fmt.Sprintf("%s recent=%v", agentName, withRecent), func(t *testing.T) {
				t.Parallel()
				store := setupStore(t)
				createManifest(t, store, "qm-master", "master", "master")
				workerID := fmt.Sprintf("qm-mode-%s-%v", agentName, withRecent) // Pi's recent lines live in a shared state root
				createWorkerManifest(t, store, workerID, "qm-master")
				setAgent(t, store, workerID, agentName)
				if withRecent {
					writePiActivityState(t, workerID, piActivityFixture{State: "done", Recent: []string{"one", "two", "three"}})
				}
				recordFeed(t, store, workerID, [2]string{"say", "working on it"})
				at := time.Now().Add(-30 * time.Second)
				for i, entry := range []struct{ mode, reason string }{
					{state.ModeTUI, workerfeed.ReasonJump},
					{state.ModeHeadless, workerfeed.ReasonIdle},
				} {
					if err := workerfeed.RecordModeEntryAt(store.Root(), workerID, entry.mode, entry.reason, at.Add(time.Duration(i)*time.Second)); err != nil {
						t.Fatal(err)
					}
				}
				output, err := newService(store, noPaneCaptureRunner(t)).Read(t.Context(), workerID, 2)
				if err != nil {
					t.Fatalf("read: %v", err)
				}
				for _, want := range []string{"[Mode] Switched to TUI (jump)", "[Mode] Returned to headless (idle)"} {
					if !strings.Contains(output, want) {
						t.Errorf("output lacks %q:\n%s", want, output)
					}
				}
				if withRecent && (!strings.Contains(output, "two\nthree") || strings.Contains(output, "one")) {
					t.Errorf("a Pi read lost its own tail of two lines:\n%s", output)
				}
			})
		}
	}
}

// Pi's own recent lines show a blocked call only as a failed one, so a read of a Pi
// worker appends its newest guard blocks, and the other harnesses show them in the
// feed they read.
func TestRead_GuardBlocksShowForEveryHarness(t *testing.T) {
	t.Parallel()
	for _, agentName := range []string{"claude", "codex", "pi"} {
		for _, withRecent := range []bool{false, true} {
			if withRecent && agentName != "pi" {
				continue
			}
			t.Run(fmt.Sprintf("%s recent=%v", agentName, withRecent), func(t *testing.T) {
				t.Parallel()
				store := setupStore(t)
				createManifest(t, store, "qm-master", "master", "master")
				workerID := fmt.Sprintf("qm-guard-%s-%v", agentName, withRecent) // Pi's recent lines live in a shared state root
				createWorkerManifest(t, store, workerID, "qm-master")
				setAgent(t, store, workerID, agentName)
				if withRecent {
					writePiActivityState(t, workerID, piActivityFixture{State: "done", Recent: []string{"one", "two", "three"}})
				}
				recordFeed(t, store, workerID, [2]string{"say", "cleaning up"})
				at := time.Now().Add(-30 * time.Second)
				for i := 1; i <= maxReadKindEntries+1; i++ {
					command := fmt.Sprintf("rm -rf ~/example-%d", i)
					event := state.StateEvent{Ts: at.Add(time.Duration(i) * time.Second), Agent: agentName, Role: "worker", Action: "guard_block", Fields: map[string]interface{}{"rule": "delete-outside-worktree", "command": command}}
					if err := workerfeed.RecordGuardBlockAt(store.Root(), workerID, event, command, "delete-outside-worktree", fmt.Sprintf("g%d", i)); err != nil {
						t.Fatal(err)
					}
				}
				output, err := newService(store, noPaneCaptureRunner(t)).ReadWithoutThinking(t.Context(), workerID, 50)
				if err != nil {
					t.Fatalf("read: %v", err)
				}
				last := maxReadKindEntries + 1
				want := fmt.Sprintf("Blocked by [Guard]: rm -rf ~/example-%d (delete-outside-worktree) — grant g%d", last, last)
				if !strings.Contains(output, want) {
					t.Errorf("output lacks %q:\n%s", want, output)
				}
				if withRecent {
					if !strings.HasPrefix(output, "one\ntwo\nthree\n\n") {
						t.Errorf("a Pi read lost its own lines:\n%s", output)
					}
					if strings.Contains(output, "example-1 ") {
						t.Errorf("a Pi read shows more than its newest %d guard blocks:\n%s", maxReadKindEntries, output)
					}
				}
			})
		}
	}
}

// A read shows a worker's thinking for every harness, in time order among the rest, and leaves it
// out when asked. Pi's own recent lines have none, so a Pi read appends its newest thinking entries,
// at most maxReadKindEntries of them, after those lines.
func TestRead_ThinkingShowsForEveryHarnessUnlessLeftOut(t *testing.T) {
	t.Parallel()
	for _, agentName := range []string{"claude", "codex", "pi"} {
		for _, withRecent := range []bool{false, true} {
			if withRecent && agentName != "pi" {
				continue
			}
			t.Run(fmt.Sprintf("%s recent=%v", agentName, withRecent), func(t *testing.T) {
				t.Parallel()
				store := setupStore(t)
				createManifest(t, store, "qm-master", "master", "master")
				workerID := fmt.Sprintf("qm-think-%s-%v", agentName, withRecent) // Pi's recent lines live in a shared state root
				createWorkerManifest(t, store, workerID, "qm-master")
				setAgent(t, store, workerID, agentName)
				if withRecent {
					writePiActivityState(t, workerID, piActivityFixture{State: "done", Recent: []string{"one", "two", "three"}})
				}
				entries := [][2]string{{"say", "reading the config"}}
				for i := 1; i <= maxReadKindEntries+2; i++ {
					entries = append(entries, [2]string{"thinking", fmt.Sprintf("thought %d", i)})
				}
				entries = append(entries, [2]string{"message", "all done"})
				recordFeed(t, store, workerID, entries...)

				shown, err := newService(store, noPaneCaptureRunner(t)).Read(t.Context(), workerID, 50)
				if err != nil {
					t.Fatalf("read: %v", err)
				}
				hidden, err := newService(store, noPaneCaptureRunner(t)).ReadWithoutThinking(t.Context(), workerID, 50)
				if err != nil {
					t.Fatalf("read without thinking: %v", err)
				}
				if strings.Contains(hidden, "thought") {
					t.Errorf("a read without thinking shows it:\n%s", hidden)
				}
				if !withRecent {
					for _, want := range []string{"reading the config", "[Thinking] thought 1", "[Thinking] thought 7", "all done"} {
						if !strings.Contains(shown, want) {
							t.Errorf("output lacks %q:\n%s", want, shown)
						}
					}
					if strings.Index(shown, "reading the config") > strings.Index(shown, "[Thinking] thought 1") || strings.Index(shown, "[Thinking] thought 7") > strings.Index(shown, "all done") {
						t.Errorf("thinking is out of time order among the rest:\n%s", shown)
					}
					for _, want := range []string{"reading the config", "all done"} {
						if !strings.Contains(hidden, want) {
							t.Errorf("a read without thinking lacks %q:\n%s", want, hidden)
						}
					}
					return
				}
				// Pi's own lines, then the newest five thinking entries and nothing older.
				if !strings.HasPrefix(shown, "one\ntwo\nthree\n\n") || !strings.HasPrefix(hidden, "one\ntwo\nthree") || strings.Contains(hidden, "[") {
					t.Errorf("a Pi read lost its own lines or its tail changed:\nshown:\n%s\nhidden:\n%s", shown, hidden)
				}
				for _, want := range []string{"[Thinking] thought 3", "[Thinking] thought 7"} {
					if !strings.Contains(shown, want) {
						t.Errorf("output lacks %q:\n%s", want, shown)
					}
				}
				if strings.Contains(shown, "thought 2") || strings.Contains(shown, "thought 1\n") {
					t.Errorf("a Pi read shows more than its newest %d thinking entries:\n%s", maxReadKindEntries, shown)
				}
			})
		}
	}
}

// The line count bounds a read that includes thinking as it does one that leaves it out.
func TestRead_LineCountBoundsThinkingToo(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	var entries [][2]string
	for i := 1; i <= 4; i++ {
		entries = append(entries, [2]string{"say", fmt.Sprintf("say-%d", i)}, [2]string{"thinking", fmt.Sprintf("think-%d", i)})
	}
	recordFeed(t, store, "qm-w1", entries...)
	shown, err := newService(store, noPaneCaptureRunner(t)).Read(t.Context(), "qm-w1", 3)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(shown, "say-1") || strings.Contains(shown, "think-2") || !strings.Contains(shown, "think-3") || !strings.Contains(shown, "think-4") {
		t.Errorf("three lines with thinking = %q, want the newest three entries: think-3, say-4 and think-4", shown)
	}
	hidden, err := newService(store, noPaneCaptureRunner(t)).ReadWithoutThinking(t.Context(), "qm-w1", 3)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(hidden, "think") || !strings.Contains(hidden, "say-2") || !strings.Contains(hidden, "say-4") {
		t.Errorf("three lines without thinking = %q, want the newest three says", hidden)
	}
}

func TestRead_LineCountBoundsTheFeed(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	var entries [][2]string
	for i := 1; i <= 6; i++ {
		entries = append(entries, [2]string{"say", fmt.Sprintf("line-%d", i)})
	}
	recordFeed(t, store, "qm-w1", entries...)
	svc := newService(store, noPaneCaptureRunner(t))
	two, err := svc.Read(t.Context(), "qm-w1", 2)
	if err != nil {
		t.Fatalf("read: %v", err)
	}
	if strings.Contains(two, "line-4") || !strings.Contains(two, "line-5") || !strings.Contains(two, "line-6") {
		t.Fatalf("lines=2 returned %q, want only the newest two entries", two)
	}
	// No count reads the default tail rather than nothing.
	all, err := svc.Read(t.Context(), "qm-w1", 0)
	if err != nil {
		t.Fatalf("read: %v", err)
	}
	if !strings.Contains(all, "line-1") || !strings.Contains(all, "line-6") {
		t.Fatalf("lines=0 returned %q, want the default tail", all)
	}
}

func TestRead_WithoutFeedFallsBackToActivityThenNothing(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	sessionID := "qm-read-activity"
	createManifest(t, store, sessionID, "worker", "")
	setAgent(t, store, sessionID, "pi")
	svc := newService(store, noPaneCaptureRunner(t))

	if output, err := svc.Read(t.Context(), sessionID, 10); err != nil || output != "(no recorded activity)" {
		t.Fatalf("nothing recorded: %q, %v", output, err)
	}
	writePiActivityState(t, sessionID, piActivityFixture{State: "working", Activity: "Editing main.go"})
	if output, err := svc.Read(t.Context(), sessionID, 10); err != nil || output != "Editing main.go" {
		t.Fatalf("activity snippet: %q, %v", output, err)
	}
}

// A plain terminal is read by capturing its pane, so it must be running.
func TestRead_PlainTerminalNotRunning(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createPlainManifest(t, store, "qm-w1", "worker1")

	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	_, err := svc.Read(t.Context(), "qm-w1", 50)
	if err == nil {
		t.Fatal("expected error for non-running session")
	}
}

// An agent worker reads as its feed, which is on disk: a worker whose tmux session
// is gone still reads, since that is when its master wants to see why it stopped.
func TestRead_StoppedAgentWorkerStillReadsItsFeed(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-stopped", "qm-master")
	recordFeed(t, store, "qm-stopped",
		[2]string{"instructions", "fix the login bug"},
		[2]string{"message", "Claude exited: exit status 1"},
	)
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		return "", &tmux.ExitError{Code: 1} // no session, no pane
	}}
	output, err := newService(store, runner).Read(t.Context(), "qm-stopped", 50)
	if err != nil {
		t.Fatalf("read of a stopped worker: %v", err)
	}
	if !strings.Contains(output, "Claude exited: exit status 1") {
		t.Fatalf("output lacks the recorded status:\n%s", output)
	}
}
