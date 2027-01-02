//go:build linux || darwin

package cmd

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
)

// TestIntegrationHeadlessACPWorkerLifecycle runs a worker of the one ACP harness
// the way the app does: a real tmux pane running the real qm launcher, which
// owns a fake ACP agent. It covers the start prompt, sends, a permission
// request, a question answered by a plain send, the refused jump, the guard's
// hook as the agent would run it, and Continue resuming the conversation after
// the tmux session is killed.
func TestIntegrationHeadlessACPWorkerLifecycle(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	binDir, qm, fake := buildHeadlessBinariesFor(t, "acp")
	fakeLog := filepath.Join(binDir, "fake-acp.log")
	f := newRolloutFixture(t, func() string { return "test_named" })
	t.Setenv("QUESTMASTER_BIN", qm)
	next := time.Now().Unix() - 1000
	now := func() int64 { next++; return next }
	f.svc.Now = now
	ctx := context.Background()

	const harness = "antigravity"
	registry, err := agent.NewRegistry(&agent.Config{Agents: map[string]agent.AgentConfig{harness: {CLI: fake}}, Agent: harness})
	if err != nil {
		t.Fatal(err)
	}
	workers := session.NewService(f.store, f.old, registry)
	workers.Router, workers.Now = f.router, now

	if _, err := workers.Start(ctx, session.StartOpts{Title: "Boss", Cwd: f.store.Root()}); err == nil || !strings.Contains(err.Error(), "workers only") {
		t.Fatalf("a master start = %v", err)
	}
	master, err := f.svc.Start(ctx, session.StartOpts{Title: "Master", Cwd: f.store.Root()})
	if err != nil {
		t.Fatal(err)
	}
	msg := message.NewServiceWithRouter(f.store, f.router)
	logLines := func() string { return readIfPresent(fakeLog) }

	worker, err := workers.Start(ctx, session.StartOpts{
		Title: "Worker", Cwd: f.store.Root(), MasterID: master.SessionID, Prompt: "first assignment",
		Model: "other-model", ReasoningEffort: "low",
	})
	if err != nil {
		t.Fatal(err)
	}
	row := func() string {
		ss, err := state.LoadSessionStateAt(f.store.Root(), worker.SessionID)
		if err != nil || ss == nil {
			return ""
		}
		pane := ss.Panes["agent"]
		return "state=" + pane.State + " activity=" + pane.Activity
	}
	feed := func() string {
		return readIfPresent(filepath.Join(state.SessionStateDir(f.store.Root(), worker.SessionID), "state.jsonl"))
	}
	waitForText(t, "the row", "state=done activity=GOT first assignment", row)
	log := logLines()
	home := filepath.Join(state.SessionStateDir(f.store.Root(), worker.SessionID), "acp")
	for _, want := range []string{"args=acp --gemini_dir=" + home, "set model=other-model", "set thought_level=low"} {
		if !strings.Contains(log, want) {
			t.Fatalf("fake log lacks %q:\n%s", want, log)
		}
	}
	m, err := f.store.Read(worker.SessionID)
	if err != nil {
		t.Fatal(err)
	}
	conversation := m.Agents[0].ResumeID
	if model, effort := m.ActualAgentRuntime(); m.AgentMode() != state.ModeHeadless || conversation == "" || model != "other-model" || effort != "low" {
		t.Fatalf("manifest: mode %q resume %q model %q effort %q", m.AgentMode(), conversation, model, effort)
	}
	if out, err := f.new.Capture(ctx, tmux.SessionTarget(worker.SessionID), 30); err != nil || strings.TrimSpace(out) != "" {
		t.Fatalf("a headless worker's pane is empty; it shows %q, %v", out, err)
	}

	send := func(text string) {
		t.Helper()
		if got, err := msg.RelayFrom(ctx, master.SessionID, worker.SessionID, text); err != nil || got.Delivery != message.DeliveryAccepted {
			t.Fatalf("send %q = %q, %v", text, got, err)
		}
	}
	send("RUN-TOOL now")
	waitForText(t, "the row", "state=done activity=Ran it.", row)
	waitForText(t, "the feed", `"activity":"Bash: echo hello"`, feed)

	send("ASK-QUESTION please")
	waitForText(t, "the row", "state=blocked activity=Question: Which colour?", row)
	send("blue")
	waitForText(t, "fake agent log", `elicitation: {"action":"accept","content":{"q1":"2"}}`, logLines)
	waitForText(t, "the row", "state=done activity=Thanks.", row)

	if _, err := workers.SwitchToTUI(ctx, worker.SessionID); err == nil || !strings.Contains(err.Error(), "stays headless") {
		t.Fatalf("SwitchToTUI = %v", err)
	}

	// The guard, run as the agent runs it: the configured command, with none of
	// the session's environment.
	var hooks map[string]map[string][]struct {
		Hooks []struct {
			Command string `json:"command"`
		} `json:"hooks"`
	}
	data, err := os.ReadFile(filepath.Join(home, "config", "hooks.json"))
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(data, &hooks); err != nil || len(hooks) != 1 {
		t.Fatalf("hooks.json: %v\n%s", err, data)
	}
	for _, events := range hooks {
		hook := exec.Command("/bin/sh", "-c", events["PreToolUse"][0].Hooks[0].Command)
		hook.Env = []string{"PATH=/usr/bin:/bin"}
		hook.Stdin = strings.NewReader(`{"toolCall":{"name":"run_command","args":{"CommandLine":"pkill example"}},"cwd":"` + f.store.Root() + `"}`)
		out, err := hook.Output()
		if err != nil || !strings.Contains(string(out), `"decision":"deny"`) {
			t.Fatalf("guard hook = %s, %v", out, err)
		}
	}

	if err := f.new.KillSession(ctx, worker.SessionID); err != nil {
		t.Fatal(err)
	}
	waitForText(t, "fake agent log", "stdin closed", logLines)
	if _, err := workers.Continue(ctx, worker.SessionID); err != nil {
		t.Fatalf("Continue: %v", err)
	}
	waitForText(t, "fake agent log", "session/resume "+conversation, logLines)
	send("back again")
	waitForText(t, "the row", "state=done activity=GOT [MASTER:"+master.SessionID+"] back again", row)

	if _, err := workers.Delete(ctx, worker.SessionID); err != nil {
		t.Fatalf("Delete: %v", err)
	}
	if _, err := os.Stat(home); !os.IsNotExist(err) {
		t.Fatalf("the agent's directory outlived the session: %v", err)
	}
}
