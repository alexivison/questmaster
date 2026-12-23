//go:build linux || darwin

package cmd

import (
	"context"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/piheadless"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
)

// TestIntegrationHeadlessPiWorkerLifecycle runs a headless Pi worker the way the
// app does: a real tmux pane running the real qm launcher, which owns a Pi in RPC
// mode (a fake one). It covers the start prompt, the conversation id the launcher
// chose, a message from the master over the extension's socket, an extension
// dialog answered by a plain send, the jump to the TUI in the same pane, a
// message to the TUI, and Continue bringing a headless worker back after its tmux
// session is killed.
func TestIntegrationHeadlessPiWorkerLifecycle(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	binDir, qm, fakePi := buildHeadlessBinariesFor(t, "pi")
	fakeLog := filepath.Join(binDir, "fake-pi.log")
	f := newRolloutFixtureFor(t, func() string { return "test_named" }, "pi", fakePi)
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

	// Spawn: the pane runs the launcher, which starts Pi in RPC mode on a
	// conversation id of its own and hands it the first prompt.
	worker, err := f.svc.Start(ctx, session.StartOpts{
		Title: "Worker", Cwd: f.store.Root(), MasterID: master.SessionID, Prompt: "first assignment",
		Model: "fakeprov/fake-model", ReasoningEffort: "low",
	})
	if err != nil {
		t.Fatal(err)
	}
	log := waitForText(t, "fake pi log", "turn stdin: first assignment", logLines)
	conversation := lastHeadlessConversation(log)
	if conversation == "" || !strings.Contains(log, "--mode rpc") || !strings.Contains(log, "--thinking low") {
		t.Fatalf("worker did not start headless on a conversation of its own:\n%s", log)
	}
	// The launcher records the conversation before Pi starts and what Pi reports
	// once it is up, with no hook involved.
	waitForText(t, "the manifest", "recorded", func() string {
		m, err := f.store.Read(worker.SessionID)
		model, effort := m.ActualAgentRuntime()
		if err == nil && m.AgentMode() == state.ModeHeadless && m.Agents[0].ResumeID == conversation &&
			model == "fakeprov/fake-model" && effort == "low" {
			return "recorded"
		}
		return "mode " + m.AgentMode() + " resume " + m.Agents[0].ResumeID + " model " + model + " effort " + effort
	})
	if out, err := f.new.Capture(ctx, tmux.SessionTarget(worker.SessionID), 30); err != nil || strings.Contains(out, "fake pi TUI") || strings.Contains(out, "GOT") {
		t.Fatalf("a headless worker's pane is empty; it shows %q, %v", out, err)
	}
	runtimeDir := worker.RuntimeDir

	// Send: a master's message reaches the idle headless worker over the
	// extension's socket and starts a turn.
	if got, err := msg.RelayFrom(ctx, master.SessionID, worker.SessionID, "ping from the master"); err != nil || got.Delivery != message.DeliveryAccepted {
		t.Fatalf("send = %q, %v", got, err)
	}
	waitForText(t, "fake pi log", "turn socket: [MASTER:"+master.SessionID+"] ping from the master", logLines)

	// Answer: a turn raises a select dialog; the launcher holds it open, and a
	// plain send from the master is the answer.
	if _, err := msg.RelayFrom(ctx, master.SessionID, worker.SessionID, "ASK-QUESTION please"); err != nil {
		t.Fatal(err)
	}
	waitForText(t, "launcher log", "question open", func() string {
		return readIfPresent(filepath.Join(runtimeDir, piheadless.LogName))
	})
	// A message from anyone but the worker's master leaves the question open.
	if _, err := msg.RelayFrom(ctx, "qm-9999999999", worker.SessionID, "red"); err != nil {
		t.Fatal(err)
	}
	waitForText(t, "fake pi log", "turn socket: [FROM:qm-9999999999] red", logLines)
	if strings.Contains(logLines(), "response ") {
		t.Fatalf("a stranger's message answered the question:\n%s", logLines())
	}
	if _, err := msg.RelayFrom(ctx, master.SessionID, worker.SessionID, "blue"); err != nil {
		t.Fatal(err)
	}
	answered := waitForText(t, "fake pi log", "response ", logLines)
	if !strings.Contains(answered, `"value":"blue"`) {
		t.Fatalf("the dialog was not answered with the master's choice:\n%s", answered)
	}

	// Jump: the launcher stops its headless Pi and execs the TUI on the same
	// conversation in the same pane.
	// The fake TUI opens its messaging socket 1.5 s after it starts, as Pi does once
	// its extension has loaded. A message sent while the switch is under way waits
	// for the socket and goes over it (accepted), not into a pane that is still
	// starting (submitted).
	type sent struct {
		got message.Delivery
		err error
	}
	raced := make(chan sent, 1)
	go func() {
		time.Sleep(20 * time.Millisecond)
		got, err := msg.RelayFrom(ctx, master.SessionID, worker.SessionID, "racing the switch")
		raced <- sent{got.Delivery, err}
	}()
	switched, err := f.svc.SwitchToTUI(ctx, worker.SessionID)
	if err != nil || !switched.Switched {
		t.Fatalf("SwitchToTUI = %+v, %v", switched, err)
	}
	log = waitForText(t, "fake pi log", "mode=tui conversation="+conversation, logLines)
	tuiStart := log[strings.LastIndex(log, "start pid="):]
	if !strings.Contains(log, "command abort") || !strings.Contains(log, "stdin closed") ||
		strings.Contains(tuiStart, "--mode rpc") || strings.Contains(tuiStart, "first assignment") {
		t.Fatalf("the TUI did not resume the conversation %s after stopping headless Pi (the assignment is in the session, so it is not sent again):\n%s", conversation, log)
	}
	waitForCapture(t, f.new, worker.SessionID, "fake pi TUI")
	if m, err := f.store.Read(worker.SessionID); err != nil || m.AgentMode() != state.ModeTUI {
		t.Fatalf("mode after the jump = %q, %v", m.AgentMode(), err)
	}
	if r := <-raced; r.err != nil || r.got != message.DeliveryAccepted {
		t.Fatalf("send racing the switch = %q, %v", r.got, r.err)
	}
	waitForText(t, "fake pi log", "racing the switch", logLines)
	if got, err := msg.RelayFrom(ctx, master.SessionID, worker.SessionID, "hello TUI"); err != nil || got.Delivery != message.DeliveryAccepted {
		t.Fatalf("send to the TUI = %q, %v", got, err)
	}
	waitForCapture(t, f.new, worker.SessionID, "hello TUI")

	// Continue: a second headless worker survives its tmux session being killed
	// and comes back headless on the conversation the launcher recorded.
	second, err := f.svc.Start(ctx, session.StartOpts{Title: "Second", Cwd: f.store.Root(), MasterID: master.SessionID, Prompt: "second assignment"})
	if err != nil {
		t.Fatal(err)
	}
	log = waitForText(t, "fake pi log", "turn stdin: second assignment", logLines)
	secondConversation := lastHeadlessConversation(log)
	starts := strings.Count(logLines(), "start pid=")
	if err := f.new.KillSession(ctx, second.SessionID); err != nil {
		t.Fatal(err)
	}
	if _, err := f.svc.Continue(ctx, second.SessionID); err != nil {
		t.Fatalf("Continue: %v", err)
	}
	waitForText(t, "fake pi log", "conversation="+secondConversation, func() string {
		l := logLines()
		if strings.Count(l, "start pid=") <= starts {
			return ""
		}
		return l[strings.LastIndex(l, "start pid="):]
	})
	if last := logLines(); !strings.Contains(last[strings.LastIndex(last, "start pid="):], "mode=headless") {
		t.Fatalf("Continue did not bring the worker back headless:\n%s", last)
	}
	if got, err := msg.RelayFrom(ctx, master.SessionID, second.SessionID, "back again"); err != nil || got.Delivery != message.DeliveryAccepted {
		t.Fatalf("send after Continue = %q, %v", got, err)
	}
	waitForText(t, "fake pi log", "turn socket: [MASTER:"+master.SessionID+"] back again", logLines)
}
