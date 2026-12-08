//go:build linux || darwin

package session

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

const idleClaudeScreen = "● Renamed the helper.\n\n" +
	"────────────────────────────────────────\n" +
	"❯ \n" +
	"────────────────────────────────────────\n" +
	"  ? for shortcuts"

// testRule is a full-width rule, as Claude draws it around its input box.
var testRule = strings.Repeat("─", 40)

const returnResumeID = "6f1c2d3e-0000-4000-8000-000000000001"

// returnFixture is a live Claude worker running as a TUI, resting at an empty
// input line, on a mock tmux that answers screen captures and client lists.
type returnFixture struct {
	*tuiInboxFixture
	screen     string
	clients    string
	clientsErr error
	exits      []int
	// failRespawn, when set, fails the nth respawn-pane (counted from 1).
	failRespawn int
	respawns    int
	// onListClients runs before the nth list-clients answer (counted from 1).
	onListClients   func(call int)
	listClientCalls int
	// launched receives once for each launcher start (the second respawn).
	launched chan struct{}
}

func newReturnFixture(t *testing.T) *returnFixture {
	t.Helper()
	svc, runner := setupService(t)
	f := &returnFixture{
		tuiInboxFixture: newInboxFixtureOn(t, svc, runner),
		screen:          idleClaudeScreen,
		launched:        make(chan struct{}, 4),
	}
	svc.tuiInboxTimeout = 5 * time.Second
	svc.waitTUIExit = func(_ context.Context, pid int) error {
		f.exits = append(f.exits, pid)
		return nil
	}
	base := runner.fn
	runner.fn = func(ctx context.Context, args ...string) (string, error) {
		switch args[0] {
		case "capture-pane":
			return f.screen, nil
		case "list-clients":
			f.listClientCalls++
			if f.onListClients != nil {
				f.onListClients(f.listClientCalls)
			}
			return f.clients, f.clientsErr
		case "respawn-pane":
			f.respawns++
			if f.respawns == f.failRespawn {
				return "", errors.New("tmux: respawn failed")
			}
			out, err := base(ctx, args...)
			if f.respawns%2 == 0 {
				f.launched <- struct{}{}
			}
			return out, err
		}
		return base(ctx, args...)
	}
	if err := svc.Store.Update(f.id, func(m *state.Manifest) {
		agent := &m.Agents[0]
		agent.Mode = state.ModeTUI
		agent.ResumeID = returnResumeID
		agent.Model, agent.ReasoningEffort = "requested-model", "medium"
		agent.ActualModel, agent.ActualReasoningEffort = "reported-model", "xhigh"
	}); err != nil {
		t.Fatal(err)
	}
	f.setActivity(t, "idle")
	runner.calls = nil // what the tests assert on is what the switch does
	return f
}

// setActivity records the state the worker's hooks last reported.
func (f *returnFixture) setActivity(t *testing.T, name string) {
	t.Helper()
	now := time.Now()
	err := state.UpdateAndLogAt(f.svc.Store.Root(), f.id, &state.StateEvent{Ts: now, Action: "test"}, func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.Role, pane.Agent, pane.State, pane.LastEvent = "agent", "claude", name, now
		ss.Panes["agent"] = pane
		return true
	})
	if err != nil {
		t.Fatal(err)
	}
}

// transcript records a Claude conversation the hooks point at.
func (f *returnFixture) transcript(t *testing.T, lines ...string) {
	t.Helper()
	path := filepath.Join(t.TempDir(), "conversation.jsonl")
	if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	err := state.UpdateAndLogAt(f.svc.Store.Root(), f.id, &state.StateEvent{Ts: time.Now(), Action: "test"}, func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.ClaudeLastStopTranscript = path
		ss.Panes["agent"] = pane
		return true
	})
	if err != nil {
		t.Fatal(err)
	}
}

func (f *returnFixture) manifest(t *testing.T) state.Manifest {
	t.Helper()
	m, err := f.svc.Store.Read(f.id)
	if err != nil {
		t.Fatal(err)
	}
	return m
}

// modeEntries is the worker's mode entries, oldest first, as "text/reason".
func (f *returnFixture) modeEntries(t *testing.T) []string {
	t.Helper()
	page, err := workerfeed.ReadHistory(f.svc.Store.Root(), "qm-master", f.id, "", workerfeed.MaxLimit)
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, entry := range page.Entries {
		if entry.Kind == workerfeed.KindMode {
			got = append(got, entry.Text+"/"+entry.Reason)
		}
	}
	return got
}

// respawnCommands is the command of every respawn-pane the mock saw, scripts expanded.
func (f *returnFixture) respawnCommands() []string {
	var out []string
	for _, call := range f.runner.calls {
		if len(call.args) > 0 && call.args[0] == "respawn-pane" {
			out = append(out, call.args[len(call.args)-1])
		}
	}
	return out
}

// untouched asserts a refused switch left the worker a running TUI.
func (f *returnFixture) untouched(t *testing.T) {
	t.Helper()
	if got := f.manifest(t).AgentMode(); got != state.ModeTUI {
		t.Errorf("mode = %q after a refusal, want the TUI left alone", got)
	}
	if cmds := f.respawnCommands(); len(cmds) != 0 {
		t.Errorf("a refused switch respawned the pane: %v", cmds)
	}
	if len(f.exits) != 0 {
		t.Errorf("a refused switch stopped the TUI process: %v", f.exits)
	}
	if got := f.modeEntries(t); len(got) != 0 {
		t.Errorf("a refused switch wrote mode entries %v", got)
	}
	if state.TUISwitching(f.manifest(t), time.Now()) {
		t.Error("a refused switch left the switching flag set")
	}
}

func TestSwitchToHeadless(t *testing.T) {
	t.Run("stops the TUI and resumes the conversation under the launcher", func(t *testing.T) {
		f := newReturnFixture(t)
		f.openInbox(t)
		result, err := f.svc.SwitchToHeadless(t.Context(), f.id)
		if err != nil {
			t.Fatalf("SwitchToHeadless: %v", err)
		}
		if result != (HeadlessResult{SessionID: f.id, Mode: state.ModeHeadless, Reason: workerfeed.ReasonManual}) {
			t.Fatalf("result = %+v", result)
		}
		m := f.manifest(t)
		if m.AgentMode() != state.ModeHeadless {
			t.Fatalf("mode = %q, want headless", m.AgentMode())
		}
		if got := headlessResumeID(m); got != returnResumeID {
			t.Errorf("resume ID = %q, want the conversation kept", got)
		}
		if len(f.exits) != 1 || f.exits[0] != f.pid {
			t.Errorf("waited for processes %v, want the pane's process %d", f.exits, f.pid)
		}

		// The TUI is stopped in an inert respawn first, the launcher starts after.
		cmds := f.respawnCommands()
		if len(cmds) != 2 || !strings.HasSuffix(cmds[0], " exit 0") {
			t.Fatalf("respawn commands = %q, want an inert stop and then a launch", cmds)
		}
		for _, want := range []string{" agent claude --binary '/bin/sh'", "--resume '" + returnResumeID + "'"} {
			if !strings.Contains(cmds[1], want) {
				t.Errorf("launch command lacks %q: %s", want, cmds[1])
			}
		}
		keep := callIndex(f.runner, func(args []string) bool {
			return args[0] == "set-option" && strings.Contains(strings.Join(args, " "), "remain-on-exit")
		})
		stop := callIndex(f.runner, func(args []string) bool { return args[0] == "respawn-pane" })
		if keep < 0 || keep > stop {
			t.Errorf("the pane was not kept (remain-on-exit at %d) before the TUI was stopped (respawn at %d)", keep, stop)
		}
		if !state.TUISwitching(m, time.Now()) {
			t.Error("the switching flag is not set, so the TUI's exit hook could mark the worker stopped")
		}

		ss, err := state.LoadSessionStateAt(f.svc.Store.Root(), f.id)
		if err != nil || ss == nil {
			t.Fatalf("load state: %v", err)
		}
		if got := ss.Panes["agent"].State; got != "starting" {
			t.Errorf("state after the switch = %q, want the launcher's start seeded", got)
		}
		if got := f.modeEntries(t); fmt.Sprint(got) != "[headless/manual]" {
			t.Errorf("mode entries = %v, want one headless/manual", got)
		}
	})

	// The daemon's idle-return job skips a worker launched before modes existed
	// (TestReturnCandidate); asking for the switch by hand is the user's own choice.
	t.Run("a worker from before modes switches when asked by hand", func(t *testing.T) {
		f := newReturnFixture(t)
		f.openInbox(t)
		if err := f.svc.Store.Update(f.id, func(m *state.Manifest) { m.Agents[0].Mode = "" }); err != nil {
			t.Fatal(err)
		}
		if _, err := f.svc.SwitchToHeadless(t.Context(), f.id); err != nil {
			t.Fatalf("SwitchToHeadless: %v", err)
		}
		if got := f.manifest(t).RecordedAgentMode(); got != state.ModeHeadless {
			t.Fatalf("recorded mode = %q, want headless", got)
		}
	})

	t.Run("a done worker and a dim placeholder switch too", func(t *testing.T) {
		f := newReturnFixture(t)
		f.openInbox(t)
		f.setActivity(t, "done")
		f.screen = strings.Replace(idleClaudeScreen, "❯ \n", "❯ \x1b[2mTry \"fix the bug\"\x1b[0m\n", 1)
		if _, err := f.svc.SwitchToHeadless(t.Context(), f.id); err != nil {
			t.Fatalf("SwitchToHeadless: %v", err)
		}
		if f.manifest(t).AgentMode() != state.ModeHeadless {
			t.Fatal("the worker did not switch")
		}
	})

	t.Run("holds the delivery lock until the launcher has opened its inbox", func(t *testing.T) {
		f := newReturnFixture(t)
		done := make(chan error, 1)
		go func() { _, err := f.svc.SwitchToHeadless(t.Context(), f.id); done <- err }()

		<-f.launched // the launcher is started; its inbox is not open yet
		select {
		case err := <-done:
			t.Fatalf("SwitchToHeadless returned (%v) before the launcher had an inbox", err)
		case <-time.After(400 * time.Millisecond):
		}
		if f.deliveryLockFree(t) {
			t.Fatal("the delivery lock was released before the launcher had an inbox")
		}
		f.openInbox(t)
		select {
		case err := <-done:
			if err != nil {
				t.Fatalf("SwitchToHeadless: %v", err)
			}
		case <-time.After(5 * time.Second):
			t.Fatal("SwitchToHeadless did not return once the inbox opened")
		}
		if !f.deliveryLockFree(t) {
			t.Fatal("the delivery lock was still held after the switch")
		}
	})

	t.Run("a launcher that never opens its inbox releases the lock anyway", func(t *testing.T) {
		f := newReturnFixture(t)
		f.svc.tuiInboxTimeout = 300 * time.Millisecond
		if _, err := f.svc.SwitchToHeadless(t.Context(), f.id); err != nil {
			t.Fatalf("SwitchToHeadless: %v", err)
		}
		if !f.deliveryLockFree(t) {
			t.Fatal("the delivery lock was held after the inbox wait timed out")
		}
		if f.manifest(t).AgentMode() != state.ModeHeadless {
			t.Fatal("a slow inbox must not undo the switch")
		}
	})

	t.Run("a TUI that will not stop leaves the manifest a TUI and starts no launcher", func(t *testing.T) {
		f := newReturnFixture(t)
		f.svc.waitTUIExit = func(context.Context, int) error { return errors.New("process 1 will not exit") }
		_, err := f.svc.SwitchToHeadless(t.Context(), f.id)
		if err == nil || !strings.Contains(err.Error(), "stop the TUI") {
			t.Fatalf("SwitchToHeadless = %v, want the failed stop", err)
		}
		if errors.Is(err, ErrReturnRefused) {
			t.Error("a failed stop is a failure, not a refusal the daemon would quietly retry")
		}
		if f.manifest(t).AgentMode() != state.ModeTUI {
			t.Error("the mode changed though the launcher never started")
		}
		if cmds := f.respawnCommands(); len(cmds) != 1 || !strings.HasSuffix(cmds[0], " exit 0") {
			t.Errorf("respawns = %q, want only the inert stop", cmds)
		}
		if got := f.modeEntries(t); len(got) != 0 {
			t.Errorf("mode entries = %v for a switch that did not happen", got)
		}
		if !f.deliveryLockFree(t) {
			t.Error("the delivery lock was kept after a failure")
		}
	})

	t.Run("a launcher that fails to start leaves the manifest a TUI and says how to recover", func(t *testing.T) {
		f := newReturnFixture(t)
		f.failRespawn = 2
		_, err := f.svc.SwitchToHeadless(t.Context(), f.id)
		if err == nil || !strings.Contains(err.Error(), "Continue resumes the worker") {
			t.Fatalf("SwitchToHeadless = %v, want the recovery named", err)
		}
		if f.manifest(t).AgentMode() != state.ModeTUI {
			t.Error("the mode changed though the launcher did not start")
		}
		if got := f.modeEntries(t); len(got) != 0 {
			t.Errorf("mode entries = %v for a switch that did not happen", got)
		}
	})
}

func TestSwitchToHeadlessRefusals(t *testing.T) {
	cases := []struct {
		name  string
		setup func(t *testing.T, f *returnFixture)
		want  string
	}{
		{"working", func(t *testing.T, f *returnFixture) { f.setActivity(t, "working") }, "is working"},
		{"blocked", func(t *testing.T, f *returnFixture) { f.setActivity(t, "blocked") }, "is blocked"},
		{"still starting", func(t *testing.T, f *returnFixture) { f.setActivity(t, "starting") }, "still starting"},
		{"no recorded state", func(t *testing.T, f *returnFixture) { f.setActivity(t, "") }, "not idle or done"},
		{"already headless", func(t *testing.T, f *returnFixture) {
			if err := f.svc.Store.Update(f.id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeHeadless }); err != nil {
				t.Fatal(err)
			}
		}, "already headless"},
		{"stopped", func(t *testing.T, f *returnFixture) { delete(f.runner.sessions, f.id) }, "is stopped"},
		{"a dialog on the screen", func(t *testing.T, f *returnFixture) {
			f.screen = "● Bash(rm -rf build)\n" + testRule + "\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n" + testRule + "\n  Esc to cancel"
		}, "not at rest"},
		{"text in the input line", func(t *testing.T, f *returnFixture) {
			f.screen = strings.Replace(idleClaudeScreen, "❯ \n", "❯ fix the parser\n", 1)
		}, "text is typed in the input line"},
		{"a screen that is not the input box", func(t *testing.T, f *returnFixture) { f.screen = "" }, "not at rest"},
		{"no saved conversation", func(t *testing.T, f *returnFixture) {
			if err := f.svc.Store.Update(f.id, func(m *state.Manifest) { m.Agents[0].ResumeID = "" }); err != nil {
				t.Fatal(err)
			}
		}, "no saved conversation ID"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newReturnFixture(t)
			tc.setup(t, f)
			_, err := f.svc.SwitchToHeadless(t.Context(), f.id)
			if err == nil {
				t.Fatal("SwitchToHeadless succeeded")
			}
			if !errors.Is(err, ErrReturnRefused) || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("error = %v, want a refusal that says %q", err, tc.want)
			}
			if tc.name == "already headless" {
				return // the mode is the point, nothing to leave alone
			}
			f.untouched(t)
		})
	}

	t.Run("a master", func(t *testing.T) {
		f := newReturnFixture(t)
		_, err := f.svc.SwitchToHeadless(t.Context(), "qm-master")
		if !errors.Is(err, ErrReturnRefused) || !strings.Contains(err.Error(), "master") {
			t.Fatalf("error = %v, want the master refused", err)
		}
		f.untouched(t)
	})

	t.Run("a plain terminal session", func(t *testing.T) {
		f := newReturnFixture(t)
		if err := f.svc.Store.Create(state.Manifest{SessionID: "qm-shell", TmuxServer: "questmaster", Cwd: t.TempDir()}); err != nil {
			t.Fatal(err)
		}
		_, err := f.svc.SwitchToHeadless(t.Context(), "qm-shell")
		if !errors.Is(err, ErrReturnRefused) || !strings.Contains(err.Error(), "no agent") {
			t.Fatalf("error = %v, want the shell refused", err)
		}
	})

	t.Run("a bad session id", func(t *testing.T) {
		f := newReturnFixture(t)
		if _, err := f.svc.SwitchToHeadless(t.Context(), "../etc"); err == nil || errors.Is(err, ErrReturnRefused) {
			t.Fatalf("error = %v, want the ID rejected", err)
		}
	})
}

// paneChangingCalls is every tmux call the mock saw that changes the worker's pane
// or its options: what a refused return must not make.
func (f *returnFixture) paneChangingCalls() []string {
	var out []string
	for _, call := range f.runner.calls {
		if len(call.args) > 0 && (call.args[0] == "respawn-pane" || call.args[0] == "set-option") {
			out = append(out, strings.Join(call.args, " "))
		}
	}
	return out
}

// feedMessages is the text of the worker's chat messages, oldest first.
func (f *returnFixture) feedMessages(t *testing.T) []string {
	t.Helper()
	page, err := workerfeed.ReadHistory(f.svc.Store.Root(), "qm-master", f.id, "", workerfeed.MaxLimit)
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, entry := range page.Entries {
		if entry.Kind == "message" {
			got = append(got, entry.Text)
		}
	}
	return got
}

// A launch that cannot start is found before the TUI is touched: the worker stays a
// running TUI and the refusal is the kind the daemon retries quietly.
func TestSwitchToHeadlessChecksTheLaunchBeforeStoppingTheTUI(t *testing.T) {
	cases := []struct {
		name  string
		setup func(t *testing.T, f *returnFixture)
		want  string
	}{
		{"working directory gone", func(t *testing.T, f *returnFixture) {
			if err := os.RemoveAll(f.manifest(t).Cwd); err != nil {
				t.Fatal(err)
			}
		}, "is gone"},
		{"harness disabled", func(t *testing.T, f *returnFixture) {
			if err := state.NewAgentAvailabilityStore(f.svc.Store.Root()).Set("claude", false); err != nil {
				t.Fatal(err)
			}
		}, `agent "claude" is disabled`},
		{"agent binary missing", func(t *testing.T, f *returnFixture) {
			t.Setenv("PATH", "/nonexistent")
			t.Setenv("CLAUDE_BIN", "")
			t.Setenv("QUESTMASTER_PATH_PREFIX", "")
			t.Setenv("HOME", t.TempDir())
			t.Setenv("SHELL", "/bin/false") // no login-shell PATH probe
			if err := f.svc.Store.Update(f.id, func(m *state.Manifest) { m.Agents[0].CLI, m.AgentPath = "", "" }); err != nil {
				t.Fatal(err)
			}
			// setupService points claude at /bin/sh, which always resolves.
			registry, err := agent.NewRegistry(&agent.Config{
				Agents: map[string]agent.AgentConfig{"claude": {CLI: "no-such-claude"}},
				Roles:  agent.RolesConfig{Agent: &agent.RoleConfig{Agent: "claude", Window: -1}},
			})
			if err != nil {
				t.Fatal(err)
			}
			f.svc.Registry = registry
		}, "claude CLI not found"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newReturnFixture(t)
			tc.setup(t, f)
			_, err := f.svc.SwitchToHeadless(t.Context(), f.id)
			if !errors.Is(err, ErrReturnRefused) || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("error = %v, want a refusal that says %q", err, tc.want)
			}
			f.untouched(t)
			if calls := f.paneChangingCalls(); len(calls) != 0 {
				t.Errorf("a refused switch changed the pane: %q", calls)
			}
			if got, err := f.svc.recordedActivity(f.manifest(t)); err != nil || got != "idle" {
				t.Errorf("row = %q, %v after a refusal, want the TUI's idle left alone", got, err)
			}
			if !f.deliveryLockFree(t) {
				t.Error("the delivery lock was kept after a refusal")
			}
		})
	}
}

// A failure after the TUI has stopped leaves a dead pane: the row says stopped and
// the feed says why, where it used to read idle.
func TestSwitchToHeadlessMarksTheRowStoppedWhenItFailsAfterTheStop(t *testing.T) {
	cases := []struct {
		name  string
		setup func(f *returnFixture)
		want  string
	}{
		{"the launcher does not start", func(f *returnFixture) { f.failRespawn = 2 }, "start the headless launcher"},
		{"the TUI will not stop", func(f *returnFixture) {
			f.svc.waitTUIExit = func(context.Context, int) error { return errors.New("process 1 will not exit") }
		}, "stop the TUI"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newReturnFixture(t)
			tc.setup(f)
			_, err := f.svc.SwitchToHeadless(t.Context(), f.id)
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("SwitchToHeadless = %v, want %q", err, tc.want)
			}
			ss, loadErr := state.LoadSessionStateAt(f.svc.Store.Root(), f.id)
			if loadErr != nil || ss == nil {
				t.Fatalf("session state = %v, %v", ss, loadErr)
			}
			pane := ss.Panes["agent"]
			if pane.State != "stopped" || !strings.Contains(pane.Activity, tc.want) {
				t.Errorf("row = %q (%q), want stopped with the error", pane.State, pane.Activity)
			}
			if got := f.feedMessages(t); len(got) != 1 || !strings.Contains(got[0], tc.want) {
				t.Errorf("feed messages = %q, want the one error", got)
			}
			if f.manifest(t).AgentMode() != state.ModeTUI {
				t.Error("the manifest mode changed though no launcher started")
			}
		})
	}
}

func TestSwitchToHeadlessKeepsWhatTheTUILastRanWith(t *testing.T) {
	efforts := func(context.Context, string, string, string) []string { return []string{"low", "medium", "high"} }

	t.Run("a /model and /effort typed in the TUI survive the relaunch", func(t *testing.T) {
		f := newReturnFixture(t)
		f.svc.ReasoningEfforts = efforts
		f.openInbox(t)
		f.transcript(t,
			assistantLineForTest("claude-sonnet-5-5"),
			commandOutputForTest("Set model to `Haiku 5.5` (claude-haiku-5-5) with `low` effort"),
			assistantLineForTest("claude-haiku-5-5"),
		)
		if _, err := f.svc.SwitchToHeadless(t.Context(), f.id); err != nil {
			t.Fatalf("SwitchToHeadless: %v", err)
		}
		cmds := f.respawnCommands()
		launch := cmds[len(cmds)-1]
		if !strings.Contains(launch, "claude-haiku-5-5") || strings.Contains(launch, "requested-model") {
			t.Errorf("launch command does not carry the TUI's model: %s", launch)
		}
		agent := f.manifest(t).Agents[0]
		if agent.Model != "claude-haiku-5-5" || agent.ReasoningEffort != "low" {
			t.Errorf("manifest model/effort = %q/%q, want claude-haiku-5-5/low", agent.Model, agent.ReasoningEffort)
		}
	})

	t.Run("a conversation that says nothing keeps the launch request", func(t *testing.T) {
		f := newReturnFixture(t)
		f.svc.ReasoningEfforts = efforts
		f.openInbox(t)
		if _, err := f.svc.SwitchToHeadless(t.Context(), f.id); err != nil {
			t.Fatalf("SwitchToHeadless: %v", err)
		}
		agent := f.manifest(t).Agents[0]
		if agent.Model != "requested-model" || agent.ReasoningEffort != "medium" {
			t.Errorf("manifest model/effort = %q/%q, want the launch request kept", agent.Model, agent.ReasoningEffort)
		}
	})
}

func assistantLineForTest(model string) string {
	return `{"type":"assistant","isSidechain":false,"message":{"model":"` + model + `","content":[]}}`
}

func commandOutputForTest(text string) string {
	return `{"type":"user","message":{"role":"user","content":"<local-command-stdout>` + text + `</local-command-stdout>"}}`
}

func TestWithConversationRuntime(t *testing.T) {
	cases := []struct {
		name       string
		transcript []string
		efforts    func(context.Context, string, string, string) []string
		wantModel  string
		wantEffort string
	}{
		{
			name:       "a model and an effort the TUI changed are adopted",
			transcript: []string{assistantLineForTest("model-b"), commandOutputForTest("Set effort level to high")},
			wantModel:  "model-b", wantEffort: "high",
		},
		{
			name:       "what equals the last report is the launch request, which a relaunch asks for anyway",
			transcript: []string{assistantLineForTest("reported-model"), commandOutputForTest("Set effort level to xhigh")},
			wantModel:  "requested-model", wantEffort: "medium",
		},
		{
			name:       "an effort the model does not list is dropped for the request",
			transcript: []string{assistantLineForTest("model-b"), commandOutputForTest("Set effort level to max")},
			efforts:    func(context.Context, string, string, string) []string { return []string{"low", "medium"} },
			wantModel:  "model-b", wantEffort: "medium",
		},
		{
			name:       "an effort the model lists is kept",
			transcript: []string{assistantLineForTest("model-b"), commandOutputForTest("Set effort level to low")},
			efforts:    func(context.Context, string, string, string) []string { return []string{"low", "medium"} },
			wantModel:  "model-b", wantEffort: "low",
		},
		{
			name:       "no record at all keeps the request",
			transcript: nil,
			wantModel:  "requested-model", wantEffort: "medium",
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newReturnFixture(t)
			f.svc.ReasoningEfforts = tc.efforts
			if tc.transcript != nil {
				f.transcript(t, tc.transcript...)
			}
			before := f.manifest(t)
			next := f.svc.withConversationRuntime(t.Context(), before)
			got := next.Agents[0]
			if got.Model != tc.wantModel || got.ReasoningEffort != tc.wantEffort {
				t.Errorf("model/effort = %q/%q, want %q/%q", got.Model, got.ReasoningEffort, tc.wantModel, tc.wantEffort)
			}
			if after := f.manifest(t).Agents[0]; after.Model != "requested-model" || before.Agents[0].Model != "requested-model" {
				t.Errorf("the stored manifest was changed: %q", after.Model)
			}
		})
	}
}

// A jump that comes while a switch back holds the session's locks waits for it and
// then runs on the headless worker: one switch after the other, never both at once.
func TestJumpRacingASwitchBackEndsInOneConsistentMode(t *testing.T) {
	f := newReturnFixture(t)
	fakeLauncher(t, f.dir, func(context.Context, launcher.Request) (launcher.Response, func(), error) {
		if err := f.svc.Store.Update(f.id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
			return launcher.Response{}, nil, err
		}
		return launcher.Response{OK: true, Mode: state.ModeTUI}, nil, nil
	})

	back := make(chan error, 1)
	go func() { _, err := f.svc.SwitchToHeadless(t.Context(), f.id); back <- err }()
	<-f.launched // the switch back holds its locks, waiting for the launcher's inbox

	jump := make(chan error, 1)
	var jumped TUIResult
	go func() {
		var err error
		jumped, err = f.svc.SwitchToTUI(t.Context(), f.id)
		jump <- err
	}()
	select {
	case err := <-jump:
		t.Fatalf("the jump ran (%v) while the switch back held the session", err)
	case <-time.After(400 * time.Millisecond):
	}

	f.openInbox(t) // the launcher is up: the switch back finishes and releases
	for _, ch := range []chan error{back, jump} {
		select {
		case err := <-ch:
			if err != nil {
				t.Fatalf("a racing switch failed: %v", err)
			}
		case <-time.After(10 * time.Second):
			t.Fatal("a racing switch did not finish")
		}
	}
	if !jumped.Switched || jumped.Mode != state.ModeTUI {
		t.Fatalf("jump result = %+v, want it to have switched the headless worker", jumped)
	}
	if got := f.manifest(t).AgentMode(); got != state.ModeTUI {
		t.Fatalf("final mode = %q, want tui (the jump came second)", got)
	}
	if got := f.modeEntries(t); fmt.Sprint(got) != "[headless/manual tui/jump]" {
		t.Fatalf("mode entries = %v, want the two switches in the order they happened", got)
	}
}

func TestModeEntriesFollowEverySwitch(t *testing.T) {
	f := newReturnFixture(t)
	f.openInbox(t)
	fakeLauncher(t, f.dir, func(context.Context, launcher.Request) (launcher.Response, func(), error) {
		if err := f.svc.Store.Update(f.id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
			return launcher.Response{}, nil, err
		}
		return launcher.Response{OK: true, Mode: state.ModeTUI}, nil, nil
	})
	if _, err := f.svc.SwitchToHeadless(t.Context(), f.id); err != nil {
		t.Fatalf("SwitchToHeadless: %v", err)
	}
	// A worker that has only just started is refused, not switched again.
	if _, err := f.svc.SwitchToHeadless(t.Context(), f.id); !errors.Is(err, ErrReturnRefused) {
		t.Fatalf("a second switch back = %v, want a refusal (already headless)", err)
	}
	if _, err := f.svc.SwitchToTUI(t.Context(), f.id); err != nil {
		t.Fatalf("SwitchToTUI: %v", err)
	}
	// A jump to a worker that is already a TUI writes nothing.
	if _, err := f.svc.SwitchToTUI(t.Context(), f.id); err != nil {
		t.Fatalf("second SwitchToTUI: %v", err)
	}
	f.setActivity(t, "idle")
	if _, err := f.svc.SwitchToHeadless(t.Context(), f.id); err != nil {
		t.Fatalf("second SwitchToHeadless: %v", err)
	}
	want := "[headless/manual tui/jump headless/manual]"
	if got := f.modeEntries(t); fmt.Sprint(got) != want {
		t.Fatalf("mode entries = %v, want %s", got, want)
	}
}

// A stopped headless worker that a jump continues straight into a TUI is a jump too.
func TestContinuedJumpWritesAModeEntry(t *testing.T) {
	svc, runner := setupService(t)
	id := stoppedHeadlessWorker(t, svc, runner)
	result, err := svc.SwitchToTUI(t.Context(), id)
	if err != nil || !result.Continued {
		t.Fatalf("SwitchToTUI = %+v, %v; want the stopped worker continued as a TUI", result, err)
	}
	page, err := workerfeed.ReadHistory(svc.Store.Root(), "qm-master", id, "", workerfeed.MaxLimit)
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, entry := range page.Entries {
		if entry.Kind == workerfeed.KindMode {
			got = append(got, entry.Text+"/"+entry.Reason)
		}
	}
	if fmt.Sprint(got) != "[tui/jump]" {
		t.Fatalf("mode entries = %v, want one tui/jump", got)
	}
}
