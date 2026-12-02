//go:build linux || darwin

package cmd

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/claudeheadless"
	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
)

// buildHeadlessBinaries builds the real qm (the launcher a headless worker's
// pane runs) and a fake Claude that speaks stream-json (cmd/testdata/fakeclaude)
// into one directory, which also holds the fake's log.
func buildHeadlessBinaries(t *testing.T) (dir, qm, fake string) {
	t.Helper()
	return buildHeadlessBinariesFor(t, "claude")
}

// buildHeadlessBinariesFor builds the real qm and the fake of one harness
// (cmd/testdata/fake<harness>), which is installed under the harness's name.
func buildHeadlessBinariesFor(t *testing.T, harness string) (dir, qm, fake string) {
	t.Helper()
	dir = t.TempDir()
	qm, fake = filepath.Join(dir, "qm"), filepath.Join(dir, harness)
	for out, pkg := range map[string]string{qm: "..", fake: "./testdata/fake" + harness} {
		build := exec.CommandContext(t.Context(), "go", "build", "-buildvcs=false", "-o", out, pkg)
		if output, err := build.CombinedOutput(); err != nil {
			t.Fatalf("build %s: %v\n%s", pkg, err, output)
		}
	}
	return dir, qm, fake
}

func readIfPresent(path string) string {
	data, _ := os.ReadFile(path)
	return string(data)
}

// waitForText waits until read() holds substr and returns what it read.
func waitForText(t *testing.T, what, substr string, read func() string) string {
	t.Helper()
	deadline := time.Now().Add(privateTmuxWaitTimeout)
	for {
		text := read()
		if strings.Contains(text, substr) {
			return text
		}
		if time.Now().After(deadline) {
			t.Fatalf("%s never showed %q; last seen:\n%s", what, substr, text)
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// TestIntegrationHeadlessWorkerLifecycle runs a headless worker the way the app
// does: a real tmux pane running the real qm launcher, which owns a Claude
// speaking stream-json (a fake one). It covers the start prompt, a message from
// the master over Claude's messaging socket, a question answered by a plain
// send, the jump to the TUI in the same pane, a message to the TUI, and Continue
// bringing a headless worker back after its tmux session is killed.
func TestIntegrationHeadlessWorkerLifecycle(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	binDir, qm, fakeClaude := buildHeadlessBinaries(t)
	fakeLog := filepath.Join(binDir, "fake-claude.log")
	f := newRolloutFixture(t, func() string { return "test_named" }, fakeClaude)
	t.Setenv("QUESTMASTER_BIN", qm)
	next := time.Now().Unix() - 1000
	f.svc.Now = func() int64 { next++; return next }
	ctx := context.Background()

	master, err := f.svc.Start(ctx, session.StartOpts{Title: "Master", Cwd: f.store.Root()})
	if err != nil {
		t.Fatal(err)
	}
	msg := message.NewServiceWithRouter(f.store, f.router)
	logLines := func() string { return readIfPresent(fakeLog) }

	// The workers' folder becomes a project with a note, which every launch of a
	// headless worker must carry in the system prompt it hands Claude: the first
	// one, the TUI after a jump, and the one Continue brings back.
	const note = "Integration note: don't break \"quotes\" or $HOME.\nSecond line."
	wantMemory := fmt.Sprintf("memory=%q", note)
	projectID, folder, err := state.ProjectIDForFolder(f.store.Root())
	if err != nil {
		t.Fatal(err)
	}
	if err := state.NewProjectStore(f.store.Root()).Update(func(reg *state.ProjectRegistry) error {
		reg.SetPath(projectID, folder)
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	if err := state.NewProjectMemoryStore(f.store.Root()).Write(projectID, note); err != nil {
		t.Fatal(err)
	}

	// Spawn: the pane runs the launcher, which starts a headless Claude on a
	// conversation ID it chose and gives it the first prompt.
	worker, err := f.svc.Start(ctx, session.StartOpts{Title: "Worker", Cwd: f.store.Root(), MasterID: master.SessionID, Prompt: "first assignment"})
	if err != nil {
		t.Fatal(err)
	}
	log := waitForText(t, "fake claude log", "turn stdin: first assignment", logLines)
	conversation := lastHeadlessConversation(log)
	if conversation == "" || !strings.Contains(log, "-p --input-format stream-json") {
		t.Fatalf("worker did not start headless on a conversation of its own:\n%s", log)
	}
	if first := log[strings.LastIndex(log, "start pid="):]; !strings.Contains(first, wantMemory) {
		t.Fatalf("the headless worker's system prompt lacks the project note (want %s):\n%s", wantMemory, first)
	}
	if m, err := f.store.Read(worker.SessionID); err != nil || m.AgentMode() != state.ModeHeadless {
		t.Fatalf("worker mode = %q, %v", m.AgentMode(), err)
	}
	if out, err := f.new.Capture(ctx, tmux.SessionTarget(worker.SessionID), 30); err != nil || strings.Contains(out, "fake claude TUI") || strings.Contains(out, "GOT") {
		t.Fatalf("a headless worker's pane is empty; it shows %q, %v", out, err)
	}
	runtimeDir := worker.RuntimeDir

	// Send: a master's message reaches the idle headless worker over Claude's
	// messaging socket and starts a turn.
	if got, err := msg.RelayFrom(ctx, master.SessionID, worker.SessionID, "ping from the master"); err != nil || got != message.DeliveryAccepted {
		t.Fatalf("send = %q, %v", got, err)
	}
	waitForText(t, "fake claude log", "turn socket: <cross-session-message", logLines)
	waitForText(t, "fake claude log", "ping from the master", logLines)

	// Answer: a turn raises AskUserQuestion; the launcher holds it open, and a
	// plain send from the master is the answer.
	if _, err := msg.RelayFrom(ctx, master.SessionID, worker.SessionID, "ASK-QUESTION please"); err != nil {
		t.Fatal(err)
	}
	waitForText(t, "launcher log", "question open", func() string {
		return readIfPresent(filepath.Join(runtimeDir, claudeheadless.LogName))
	})
	// A message from anyone but the worker's master leaves the question open.
	if _, err := msg.RelayFrom(ctx, "qm-9999999999", worker.SessionID, "red"); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(logLines(), "response") {
		t.Fatalf("a stranger's message answered the question:\n%s", logLines())
	}
	if _, err := msg.RelayFrom(ctx, master.SessionID, worker.SessionID, "blue"); err != nil {
		t.Fatal(err)
	}
	waitForText(t, "fake claude log", "response ", logLines)
	if answered := logLines(); !strings.Contains(answered, "blue") {
		t.Fatalf("the question was not answered with the master's text:\n%s", answered)
	}

	// Jump: the launcher stops its headless Claude and execs the TUI on the same
	// conversation in the same pane.
	// A message sent while the switch is under way waits for it and goes over the
	// new TUI's socket (accepted), not into a pane that is still starting.
	type sent struct {
		got message.Delivery
		err error
	}
	raced := make(chan sent, 1)
	go func() {
		time.Sleep(20 * time.Millisecond)
		got, err := msg.RelayFrom(ctx, master.SessionID, worker.SessionID, "racing the switch")
		raced <- sent{got, err}
	}()
	switched, err := f.svc.SwitchToTUI(ctx, worker.SessionID)
	if err != nil || !switched.Switched {
		t.Fatalf("SwitchToTUI = %+v, %v", switched, err)
	}
	log = waitForText(t, "fake claude log", "--resume "+conversation, logLines)
	tuiStart := log[strings.LastIndex(log, "start pid="):]
	if !strings.Contains(log, "stdin closed") || !strings.Contains(tuiStart, "mode=tui") || !strings.Contains(tuiStart, "--resume "+conversation) {
		t.Fatalf("the TUI did not resume the headless conversation %s after stopping it:\n%s", conversation, log)
	}
	if !strings.Contains(tuiStart, wantMemory) {
		t.Fatalf("the TUI after the jump lost the project note (want %s):\n%s", wantMemory, tuiStart)
	}
	waitForCapture(t, f.new, worker.SessionID, "fake claude TUI")
	if m, err := f.store.Read(worker.SessionID); err != nil || m.AgentMode() != state.ModeTUI {
		t.Fatalf("mode after the jump = %q, %v", m.AgentMode(), err)
	}
	if r := <-raced; r.err != nil || r.got != message.DeliveryAccepted {
		t.Fatalf("send racing the switch = %q, %v", r.got, r.err)
	}
	waitForText(t, "fake claude log", "racing the switch", logLines)
	if got, err := msg.RelayFrom(ctx, master.SessionID, worker.SessionID, "hello TUI"); err != nil || got != message.DeliveryAccepted {
		t.Fatalf("send to the TUI = %q, %v", got, err)
	}
	waitForCapture(t, f.new, worker.SessionID, "hello TUI")

	// Continue: a second headless worker survives its tmux session being killed
	// and comes back headless on its conversation.
	second, err := f.svc.Start(ctx, session.StartOpts{Title: "Second", Cwd: f.store.Root(), MasterID: master.SessionID, Prompt: "second assignment"})
	if err != nil {
		t.Fatal(err)
	}
	log = waitForText(t, "fake claude log", "turn stdin: second assignment", logLines)
	secondConversation := lastHeadlessConversation(log)
	// What Claude's SessionStart hook records; the fake has no hooks.
	if err := f.store.Update(second.SessionID, func(m *state.Manifest) { m.Agents[0].ResumeID = secondConversation }); err != nil {
		t.Fatal(err)
	}
	starts := strings.Count(logLines(), "start pid=")
	if err := f.new.KillSession(ctx, second.SessionID); err != nil {
		t.Fatal(err)
	}
	if _, err := f.svc.Continue(ctx, second.SessionID); err != nil {
		t.Fatalf("Continue: %v", err)
	}
	waitForText(t, "fake claude log", "--resume "+secondConversation, func() string {
		l := logLines()
		if strings.Count(l, "start pid=") <= starts {
			return ""
		}
		return l[strings.LastIndex(l, "start pid="):]
	})
	if last := logLines(); !strings.Contains(last[strings.LastIndex(last, "start pid="):], "mode=headless") ||
		!strings.Contains(last[strings.LastIndex(last, "start pid="):], wantMemory) {
		t.Fatalf("Continue did not bring the worker back headless with the project note (want %s):\n%s", wantMemory, last)
	}
	if got, err := msg.RelayFrom(ctx, master.SessionID, second.SessionID, "back again"); err != nil || got != message.DeliveryAccepted {
		t.Fatalf("send after Continue = %q, %v", got, err)
	}
	waitForText(t, "fake claude log", "back again", logLines)
}

// lastHeadlessConversation returns the conversation of the most recent headless
// start in the fake's log.
func lastHeadlessConversation(log string) string {
	conversation := ""
	for _, line := range strings.Split(log, "\n") {
		if strings.Contains(line, "mode=headless") {
			_, after, _ := strings.Cut(line, "conversation=")
			conversation, _, _ = strings.Cut(after, " ")
		}
	}
	return conversation
}
