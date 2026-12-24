//go:build linux || darwin

package claudeheadless

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/state/statetest"
)

// shortenStop makes the stop sequence quick. Tests that call it cannot run in
// parallel with others: the waits are package variables.
func shortenStop(t *testing.T) {
	t.Helper()
	oldInterrupt, oldClose, oldTerm := interruptGrace, closeGrace, termGrace
	interruptGrace, closeGrace, termGrace = 200*time.Millisecond, 200*time.Millisecond, 200*time.Millisecond
	t.Cleanup(func() { interruptGrace, closeGrace, termGrace = oldInterrupt, oldClose, oldTerm })
}

// jump runs the launcher, waits until ready reports true, asks for the TUI and
// returns what the launcher would have exec'd.
func jump(t *testing.T, h *harness, ready func() bool) execCall {
	t.Helper()
	execs := make(chan execCall, 1)
	h.opts.execTUI = func(path string, argv, env []string) error {
		execs <- execCall{path, argv, env}
		return nil
	}
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()
	waitForListener(t, h.dir)
	statetest.WaitFor(t, "Claude to be ready", ready)
	if _, err := launcher.Send(context.Background(), h.dir, launcher.OpTUI); err != nil {
		t.Fatalf("Send tui: %v", err)
	}
	call := <-execs
	if err := <-runErr; err != nil {
		t.Fatalf("Run: %v", err)
	}
	return call
}

func TestNewConversationIsLaunchedWithItsOwnSessionID(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "once")
	h.opts.Prompt = "do the thing"
	// The fake ends after its turn on its own, which Run reports; only what it was
	// started with matters here.
	_ = Run(context.Background(), h.opts)
	log := h.fakeLog()
	if !strings.Contains(log, "--permission-prompt-tool stdio --model haiku --effort low --session-id "+fakeSession) || strings.Contains(log, "--resume") {
		t.Errorf("a new conversation must start under the ID the launcher chose:\n%s", log)
	}
}

func TestNewConversationIDLooksLikeAUUID(t *testing.T) {
	t.Parallel()
	seen := map[string]bool{}
	for range 50 {
		id := launcher.NewUUID()
		if len(id) != 36 || id[8] != '-' || id[13] != '-' || id[18] != '-' || id[23] != '-' || id[14] != '4' || strings.ContainsAny(id[19:20], "01234567") {
			t.Fatalf("not a version 4 UUID: %q", id)
		}
		if state.SanitizeResumeID(id) != id {
			t.Fatalf("%q is not an accepted conversation id", id)
		}
		seen[id] = true
	}
	if len(seen) != 50 {
		t.Fatal("conversation IDs repeat")
	}
}

// A jump before Claude's first turn (init is only written when a turn starts)
// has no conversation to resume: the TUI starts it under the chosen ID and is
// given the assignment the headless Claude never took.
func TestJumpBeforeTheFirstTurnStartsTheConversationWithTheAssignment(t *testing.T) {
	shortenStop(t)
	h := newHarness(t, "mute")
	h.opts.Prompt = "the assignment"
	call := jump(t, h, func() bool { return strings.Contains(h.fakeLog(), "mute ready") })
	joined := strings.Join(call.argv[1:], " ")
	if !strings.HasSuffix(joined, "--session-id "+fakeSession+" -- the assignment") || strings.Contains(joined, "--resume") {
		t.Fatalf("TUI argv = %q, want a new conversation under the chosen ID with the first prompt", joined)
	}
	if got := h.manifestAgent().Mode; got != state.ModeTUI {
		t.Errorf("mode = %q", got)
	}
}

func TestJumpBeforeTheFirstTurnOfAResumedConversationResumesItWithThePrompt(t *testing.T) {
	shortenStop(t)
	h := newHarness(t, "mute")
	h.opts.ResumeID = "old-conversation"
	h.opts.Prompt = "the handoff note"
	call := jump(t, h, func() bool { return strings.Contains(h.fakeLog(), "mute ready") })
	joined := strings.Join(call.argv[1:], " ")
	if !strings.HasSuffix(joined, "--resume old-conversation -- the handoff note") || strings.Contains(joined, "--session-id") {
		t.Fatalf("TUI argv = %q", joined)
	}
}

// Once Claude has taken the first turn the conversation exists and the prompt
// was delivered: the TUI resumes it and is not given the prompt again.
func TestJumpAfterTheFirstTurnResumesWithoutThePromptAgain(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.opts.Prompt = "the assignment"
	call := jump(t, h, func() bool { return h.manifestAgent().ActualModel == fakeModelName })
	joined := strings.Join(call.argv[1:], " ")
	if !strings.HasSuffix(joined, "--resume "+fakeSession) || strings.Contains(joined, "the assignment") || strings.Contains(joined, "--session-id") {
		t.Fatalf("TUI argv = %q", joined)
	}
}

// The manifest keeps saying headless until Claude has stopped, and the child is
// forgotten before it is stopped, so no sender is handed a Claude on its way out.
func TestSwitchRecordsTheTUIOnlyAfterClaudeStopped(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.opts.Prompt = "go"
	execs := make(chan execCall, 1)
	h.opts.execTUI = func(path string, argv, env []string) error {
		// By the time the TUI is exec'd the mode says so and no child is recorded.
		if got := launcher.ChildPID(h.dir); got != 0 {
			t.Errorf("child pid %d still recorded at exec", got)
		}
		execs <- execCall{path, argv, env}
		return nil
	}
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()
	statetest.WaitFor(t, "init to be recorded", func() bool { return h.manifestAgent().ActualModel == fakeModelName })
	if _, err := launcher.Send(context.Background(), h.dir, launcher.OpTUI); err != nil {
		t.Fatal(err)
	}
	<-execs
	if err := <-runErr; err != nil {
		t.Fatal(err)
	}
	if log := h.fakeLog(); !strings.Contains(log, "mode at stop headless") {
		t.Errorf("the mode changed before Claude stopped:\n%s", log)
	}
	if got := h.manifestAgent().Mode; got != state.ModeTUI {
		t.Errorf("mode after the switch = %q", got)
	}
}

// A switch that cannot record the TUI mode has already stopped Claude. It ends
// the launcher with the error, does not exec, and leaves the manifest as it was
// for Continue to resume the worker headless.
func TestSwitchThatCannotRecordTheModeEndsTheLauncher(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.opts.execTUI = func(string, []string, []string) error {
		t.Error("exec ran after a failed switch")
		return nil
	}
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()
	waitForListener(t, h.dir)
	manifest := filepath.Join(h.store.Root(), testSession+".json")
	if err := os.Remove(manifest); err != nil {
		t.Fatal(err)
	}
	if _, err := launcher.Send(context.Background(), h.dir, launcher.OpTUI); err == nil || !strings.Contains(err.Error(), "record TUI mode") {
		t.Fatalf("Send tui = %v, want the mode write to fail the switch", err)
	}
	select {
	case err := <-runErr:
		if err == nil || !strings.Contains(err.Error(), "record TUI mode") {
			t.Fatalf("Run = %v, want the switch error", err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("the launcher did not end after a failed switch")
	}
	if log := h.fakeLog(); !strings.Contains(log, "stdin closed") {
		t.Errorf("Claude was not stopped before the mode write:\n%s", log)
	}
}

// Closing a worker mid-turn interrupts the turn before closing stdin: Claude
// finishes whatever tool it is running when only its stdin closes.
func TestClosingABusyWorkerInterruptsItFirst(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "busy")
	h.opts.Prompt = "a long task"
	ctx, cancel := context.WithCancel(context.Background())
	runErr := make(chan error, 1)
	go func() { runErr <- Run(ctx, h.opts) }()
	statetest.WaitFor(t, "the turn to start", func() bool { return h.manifestAgent().ActualModel == fakeModelName })
	cancel()
	select {
	case err := <-runErr:
		if err != nil {
			t.Fatalf("Run: %v", err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("the launcher did not stop")
	}
	log := h.fakeLog()
	interrupt, closed := strings.Index(log, "control interrupt"), strings.Index(log, "stdin closed")
	if interrupt < 0 || closed < 0 || interrupt > closed {
		t.Fatalf("the interrupt must reach Claude before its stdin closes:\n%s", log)
	}
}

// A pane that closes while a turn runs loses that work, and the empty pane shows
// nothing of it, so the launcher says so once before it stops Claude. A worker
// that was idle when its pane closed (or one that never reported running) says
// nothing.
func TestClosingAWorkerMidTurnReportsIt(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		mode string
		want int32
	}{
		"mid-turn":                {"queue", 1}, // reports running, and its turn never ends on its own
		"idle, no state reported": {"idle", 0},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := newHarness(t, tc.mode)
			h.opts.Prompt = "a task"
			var told atomic.Int32
			h.opts.ClosedMidTurn = func() { told.Add(1) }
			ctx, cancel := context.WithCancel(context.Background())
			runErr := make(chan error, 1)
			go func() { runErr <- Run(ctx, h.opts) }()
			statetest.WaitFor(t, "the turn to start", func() bool { return h.manifestAgent().ActualModel == fakeModelName })
			cancel()
			select {
			case err := <-runErr:
				if err != nil {
					t.Fatalf("Run: %v", err)
				}
			case <-time.After(10 * time.Second):
				t.Fatal("the launcher did not stop")
			}
			if got := told.Load(); got != tc.want {
				t.Fatalf("ClosedMidTurn called %d times, want %d", got, tc.want)
			}
		})
	}
}

// A Claude that never reads its stdin, given a first prompt too big for the pipe,
// must not keep the launcher from stopping.
func TestAStuckFirstTurnDoesNotBlockShutdown(t *testing.T) {
	shortenStop(t)
	h := newHarness(t, "mute")
	h.opts.Prompt = strings.Repeat("x", 1<<20)
	ctx, cancel := context.WithCancel(context.Background())
	runErr := make(chan error, 1)
	go func() { runErr <- Run(ctx, h.opts) }()
	statetest.WaitFor(t, "Claude to be ready", func() bool { return strings.Contains(h.fakeLog(), "mute ready") })
	time.Sleep(200 * time.Millisecond) // let the first write block on the full pipe
	cancel()
	select {
	case <-runErr:
	case <-time.After(10 * time.Second):
		t.Fatal("a stuck first write kept the launcher from stopping")
	}
}

// Two launchers never run for one session. A previous launcher that is still
// stopping its Claude holds the runtime directory until its cleanup is done, so
// it cannot remove the socket or PID file of the launcher that replaced it.
func TestALaunchWaitsForTheLauncherItReplaces(t *testing.T) {
	shortenStop(t)
	old := newHarness(t, "deaf") // survives SIGTERM, so stopping takes a while
	oldCtx, stopOld := context.WithCancel(context.Background())
	oldDone := make(chan error, 1)
	go func() { oldDone <- Run(oldCtx, old.opts) }()
	statetest.WaitFor(t, "the first launcher to be ready", func() bool {
		return launcher.ChildPID(old.dir) != 0 && strings.Contains(old.fakeLog(), "deaf ready")
	})

	next := newHarness(t, "idle")
	next.opts.RuntimeDir, next.opts.Store = old.dir, old.store
	next.opts.Prompt = "start"
	nextCtx, stopNext := context.WithCancel(context.Background())
	nextDone := make(chan error, 1)
	stopOld() // the first launcher begins its slow stop
	go func() { nextDone <- Run(nextCtx, next.opts) }()

	if err := <-oldDone; err != nil {
		t.Fatalf("first launcher: %v", err)
	}
	statetest.WaitFor(t, "the second launcher's Claude", func() bool { return strings.Contains(next.fakeLog(), "user ") })
	// The first launcher is gone; what it cleaned up was its own.
	if _, err := launcher.Send(context.Background(), old.dir, "ping"); err == nil || !strings.Contains(err.Error(), "unknown command") {
		t.Fatalf("the second launcher's socket does not answer: %v", err)
	}
	if got := launcher.ChildPID(old.dir); got == 0 {
		t.Fatal("the second launcher's child pid file was removed")
	}
	stopNext()
	<-nextDone
}

func TestALaunchGivesUpWhileAnotherLauncherRuns(t *testing.T) {
	oldWait := lockWait
	lockWait = 300 * time.Millisecond
	t.Cleanup(func() { lockWait = oldWait })
	first := newHarness(t, "idle")
	ctx, stop := context.WithCancel(context.Background())
	firstDone := make(chan error, 1)
	go func() { firstDone <- Run(ctx, first.opts) }()
	waitForListener(t, first.dir)
	// The launcher logs once its Claude has started, and not again until it stops.
	// Wait for that line rather than writing to a file the launcher owns: it writes
	// at its own offset and would overwrite the test's bytes.
	logPath := filepath.Join(first.dir, LogName)
	var before []byte
	statetest.WaitFor(t, "the first launcher to log its Claude's start", func() bool {
		before, _ = os.ReadFile(logPath)
		return bytes.Contains(before, []byte("started claude"))
	})

	second := newHarness(t, "idle")
	second.opts.RuntimeDir, second.opts.Store = first.dir, first.store
	err := Run(context.Background(), second.opts)
	if err == nil || !strings.Contains(err.Error(), "another launcher is still running") {
		t.Fatalf("second launcher = %v, want it to give up", err)
	}
	// A launcher that never got the lock leaves the running one's log alone.
	if got, err := os.ReadFile(logPath); err != nil || !bytes.Equal(got, before) {
		t.Fatalf("the first launcher's log = %q, %v; want it untouched", got, err)
	}
	// The first one is untouched.
	if _, err := launcher.Send(context.Background(), first.dir, "ping"); err == nil || !strings.Contains(err.Error(), "unknown command") {
		t.Fatalf("the first launcher's socket was disturbed: %v", err)
	}
	if _, err := os.Stat(filepath.Join(first.dir, launcher.SocketName)); err != nil {
		t.Fatalf("socket: %v", err)
	}
	stop()
	<-firstDone
}

// The session's system prompt (role text, project note, parent brief) is a flag
// of the session, so it reaches the headless Claude as given, line breaks and
// quotes included, and the TUI a jump execs carries it again, so the resumed
// conversation is not left without it.
func TestSystemPromptReachesHeadlessClaudeAndTheTUI(t *testing.T) {
	t.Parallel()
	const prompt = "Worker text.\n\n<project-instructions>\nUse 'make check' and \"fmt\".\n</project-instructions>"
	h := newHarness(t, "idle")
	h.opts.Args = []string{"--append-system-prompt", prompt, "--model", "haiku", "--effort", "low"}
	h.opts.Prompt = "go"
	call := jump(t, h, func() bool { return h.manifestAgent().ActualModel == fakeModelName })
	if log := h.fakeLog(); !strings.Contains(log, "--append-system-prompt "+prompt+" --model haiku") {
		t.Errorf("headless Claude did not get the system prompt:\n%s", log)
	}
	argv := call.argv[1:]
	if len(argv) < 2 || argv[0] != "--append-system-prompt" || argv[1] != prompt {
		t.Errorf("the TUI argv lost the system prompt: %q", argv)
	}
}
