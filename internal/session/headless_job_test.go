//go:build linux || darwin

package session

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

type jobFixture struct {
	*returnFixture
	job   *IdleReturnJob
	clock time.Time
}

func newJobFixture(t *testing.T) *jobFixture {
	t.Helper()
	f := newReturnFixture(t)
	f.openInbox(t)
	label := string(f.manifest(t).TmuxServer)
	router := tmuxroute.New(f.svc.Store, map[string]*tmux.Client{label: f.svc.Client}, func() string { return label }, nil)
	f.svc.Router = router
	job := NewIdleReturnJob(f.svc.Store, f.svc.Client, router, nil)
	job.service = f.svc
	jf := &jobFixture{returnFixture: f, job: job, clock: time.Date(2026, 12, 3, 9, 0, 0, 0, time.UTC)}
	job.now = func() time.Time { return jf.clock }
	return jf
}

// pass advances the job's clock by d and runs one pass.
func (f *jobFixture) pass(t *testing.T, d time.Duration) error {
	t.Helper()
	f.clock = f.clock.Add(d)
	f.svc.Router.Invalidate() // the router caches its inventory for a second
	return f.job.step(t.Context())
}

func (f *jobFixture) mustPass(t *testing.T, d time.Duration) {
	t.Helper()
	if err := f.pass(t, d); err != nil {
		t.Fatalf("pass: %v", err)
	}
}

func (f *jobFixture) mode(t *testing.T) string { return f.manifest(t).AgentMode() }

func TestIdleReturnJobWaitsOutTheGrace(t *testing.T) {
	f := newJobFixture(t)
	f.mustPass(t, 0)
	f.mustPass(t, IdleReturnGrace-time.Second)
	if f.mode(t) != state.ModeTUI {
		t.Fatal("switched before the grace had passed")
	}
	f.mustPass(t, time.Second)
	if f.mode(t) != state.ModeHeadless {
		t.Fatal("did not switch once the worker had been quiet for the grace")
	}
	if got := f.modeEntries(t); fmt.Sprint(got) != "[headless/idle]" {
		t.Fatalf("mode entries = %v, want one headless/idle", got)
	}
	// The next pass sees a headless worker and leaves it alone.
	f.mustPass(t, IdleReturnGrace)
	if len(f.respawnCommands()) != 2 {
		t.Fatalf("respawns = %d, want the one switch's two", len(f.respawnCommands()))
	}
	if f.job.HasWork() {
		t.Error("HasWork is true with no TUI worker left")
	}
}

func TestIdleReturnJobDoesNotSwitchAWorkerSomeoneIsAttachedTo(t *testing.T) {
	f := newJobFixture(t)
	f.mustPass(t, 0)
	f.clients = f.id + "\n" // the app or a terminal attaches
	f.mustPass(t, IdleReturnGrace)
	if f.mode(t) != state.ModeTUI {
		t.Fatal("switched a worker with a client attached")
	}
	f.clients = "" // and detaches: the grace starts over from here
	f.mustPass(t, time.Second)
	f.mustPass(t, IdleReturnGrace-time.Second)
	if f.mode(t) != state.ModeTUI {
		t.Fatal("counted the time the client was attached")
	}
	f.mustPass(t, time.Second)
	if f.mode(t) != state.ModeHeadless {
		t.Fatal("did not switch after a full grace without a client")
	}
}

func TestIdleReturnJobIgnoresClientsOnOtherSessions(t *testing.T) {
	f := newJobFixture(t)
	f.clients = "qm-someone-else\nqm-another\n"
	f.mustPass(t, 0)
	f.mustPass(t, IdleReturnGrace)
	if f.mode(t) != state.ModeHeadless {
		t.Fatal("a client attached to another session held the worker")
	}
}

func TestIdleReturnJobNeedsAnUnbrokenQuietRun(t *testing.T) {
	f := newJobFixture(t)
	f.mustPass(t, 0)
	f.mustPass(t, 2*time.Minute)
	f.setActivity(t, "working")
	f.mustPass(t, time.Second)
	f.setActivity(t, "idle")
	f.mustPass(t, time.Second) // the run starts again here
	f.mustPass(t, IdleReturnGrace-time.Second)
	if f.mode(t) != state.ModeTUI {
		t.Fatal("counted the quiet time from before the turn")
	}
	f.mustPass(t, time.Second)
	if f.mode(t) != state.ModeHeadless {
		t.Fatal("did not switch after a full quiet grace")
	}
}

func TestIdleReturnJobTreatsBlockedAndStartingAsNotQuiet(t *testing.T) {
	for _, activity := range []string{"blocked", "working", "starting", "stopped", ""} {
		t.Run("state "+activity, func(t *testing.T) {
			f := newJobFixture(t)
			f.setActivity(t, activity)
			f.mustPass(t, 0)
			f.mustPass(t, 2*IdleReturnGrace)
			if f.mode(t) != state.ModeTUI {
				t.Fatalf("switched a worker whose state is %q", activity)
			}
			if len(f.job.quietSince) != 0 {
				t.Errorf("a %q worker has a quiet run: %v", activity, f.job.quietSince)
			}
		})
	}
}

func TestIdleReturnJobLeavesAWorkerWithADialogOrTypedTextAndTriesAgainLater(t *testing.T) {
	f := newJobFixture(t)
	typed := idleClaudeScreen
	f.screen = "● Done.\n" + testRule + "\n❯ draft of a reply\n" + testRule + "\n  ? for shortcuts"
	f.mustPass(t, 0)
	if err := f.pass(t, IdleReturnGrace); err != nil {
		t.Fatalf("a refusal is the worker's state, not an error: %v", err)
	}
	if f.mode(t) != state.ModeTUI || len(f.respawnCommands()) != 0 {
		t.Fatal("switched a TUI with typed text")
	}
	// The input is cleared. The refused worker is watched for a full grace again.
	f.screen = typed
	f.mustPass(t, time.Second)
	f.mustPass(t, IdleReturnGrace-time.Second)
	if f.mode(t) != state.ModeTUI {
		t.Fatal("tried again before a full grace")
	}
	f.mustPass(t, time.Second)
	if f.mode(t) != state.ModeHeadless {
		t.Fatal("did not switch once the screen was at rest for a full grace")
	}
}

func TestIdleReturnJobRechecksClientsUnderTheLocks(t *testing.T) {
	f := newJobFixture(t)
	f.mustPass(t, 0)
	// The pass sees nobody attached; by the time the switch holds the locks, the
	// app has attached. A pass lists clients once to count and once more to recheck.
	recheck := f.listClientCalls + 2
	f.onListClients = func(call int) {
		if call == recheck {
			f.clients = f.id
		}
	}
	if err := f.pass(t, IdleReturnGrace); err != nil {
		t.Fatalf("a refusal is not an error: %v", err)
	}
	if f.mode(t) != state.ModeTUI || len(f.respawnCommands()) != 0 {
		t.Fatal("switched a worker a client attached to between the pass and the switch")
	}
}

func TestIdleReturnJobTreatsAnUnreadableServerAsAttached(t *testing.T) {
	f := newJobFixture(t)
	f.clientsErr = errors.New("tmux: protocol error")
	if err := f.pass(t, 0); err == nil {
		t.Fatal("an unreadable client list was not reported")
	}
	_ = f.pass(t, IdleReturnGrace)
	_ = f.pass(t, IdleReturnGrace)
	if f.mode(t) != state.ModeTUI {
		t.Fatal("switched a worker whose attached clients could not be read")
	}
	if !f.job.HasWork() {
		t.Error("HasWork is false with a TUI worker to watch")
	}
}

func TestIdleReturnJobReportsAFailureOnceAndStartsTheGraceOver(t *testing.T) {
	f := newJobFixture(t)
	f.svc.waitTUIExit = func(context.Context, int) error { return errors.New("process will not exit") }
	f.mustPass(t, 0)
	err := f.pass(t, IdleReturnGrace)
	if err == nil || errors.Is(err, ErrReturnRefused) {
		t.Fatalf("pass = %v, want the failure reported", err)
	}
	// The worker's pane is inert after the failed stop and the row stays a TUI; the
	// same failure is not logged again on the next try.
	f.setActivity(t, "idle")
	f.mustPass(t, time.Second)
	if err := f.pass(t, IdleReturnGrace); err != nil {
		t.Fatalf("the same failure was reported twice: %v", err)
	}
}

func TestIdleReturnJobSwitchesOneWorkerAPass(t *testing.T) {
	f := newJobFixture(t)
	f.svc.tuiInboxTimeout = 200 * time.Millisecond
	second := f.addTUIWorker(t)
	f.mustPass(t, 0)
	f.mustPass(t, IdleReturnGrace)
	modes := func() [2]string {
		other, err := f.svc.Store.Read(second)
		if err != nil {
			t.Fatal(err)
		}
		return [2]string{f.mode(t), other.AgentMode()}
	}
	got := modes()
	headless := 0
	for _, mode := range got {
		if mode == state.ModeHeadless {
			headless++
		}
	}
	if headless != 1 {
		t.Fatalf("modes after one pass = %v, want exactly one worker switched", got)
	}
	f.mustPass(t, 0)
	if got := modes(); got != [2]string{state.ModeHeadless, state.ModeHeadless} {
		t.Fatalf("modes after the next pass = %v, want the other switched too", got)
	}
}

// addTUIWorker adds a second quiet TUI worker under the same master.
func (f *jobFixture) addTUIWorker(t *testing.T) string {
	t.Helper()
	f.svc.Now = uniqueSessionClock()
	result, err := f.svc.Start(t.Context(), StartOpts{Title: "second", Cwd: t.TempDir(), MasterID: "qm-master"})
	if err != nil {
		t.Fatalf("Start second worker: %v", err)
	}
	id := result.SessionID
	root, err := os.MkdirTemp("/tmp", "qm-tui-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(root) })
	dir := filepath.Join(root, id)
	if err := state.EnsureRuntimeDir(dir); err != nil {
		t.Fatal(err)
	}
	if err := f.svc.Store.Update(id, func(m *state.Manifest) {
		m.RuntimeDir = dir
		agent := &m.Agents[0]
		agent.Mode, agent.ResumeID = state.ModeTUI, returnResumeID
	}); err != nil {
		t.Fatal(err)
	}
	err = state.UpdateAndLogAt(f.svc.Store.Root(), id, &state.StateEvent{Ts: time.Now(), Action: "test"}, func(ss *state.SessionState) bool {
		ss.Panes["agent"] = state.PaneState{Role: "agent", Agent: "claude", State: "idle", LastEvent: time.Now()}
		return true
	})
	if err != nil {
		t.Fatal(err)
	}
	return id
}

func TestReturnCandidate(t *testing.T) {
	worker := func(name, mode string) state.Manifest {
		m := state.Manifest{SessionID: "qm-w", Agents: []state.AgentManifest{{Name: name, Role: "agent", Mode: mode}}}
		m.SetExtra("parent_session", "qm-master")
		return m
	}
	master := state.Manifest{SessionID: "qm-m", Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}}
	cases := []struct {
		name string
		m    state.Manifest
		want bool
	}{
		{"a claude TUI worker", worker("claude", state.ModeTUI), true},
		// A worker launched before modes existed is a TUI nobody chose to make
		// headless: the job leaves it alone until a relaunch records its mode.
		{"a worker from before modes", worker("claude", ""), false},
		{"a pi worker from before modes", worker("pi", ""), false},
		{"a pi TUI worker", worker("pi", state.ModeTUI), true},
		{"a codex TUI worker", worker("codex", state.ModeTUI), true},
		{"a headless worker", worker("claude", state.ModeHeadless), false},
		{"a master", master, false},
		{"a plain terminal", state.Manifest{SessionID: "qm-s"}, false},
		{"a harness with no headless mode", worker("opencode", state.ModeTUI), false},
	}
	for _, tc := range cases {
		if got := returnCandidate(tc.m); got != tc.want {
			t.Errorf("%s: returnCandidate = %v, want %v", tc.name, got, tc.want)
		}
	}
}

// setBackground records what the worker's agent left running or scheduled.
func (f *jobFixture) setBackground(t *testing.T, set func(*state.PaneState)) {
	t.Helper()
	err := state.UpdateAndLogAt(f.svc.Store.Root(), f.id, &state.StateEvent{Ts: time.Now(), Action: "test"}, func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.ActiveSubagents, pane.BackgroundTasks, pane.SessionCrons = nil, nil, nil
		set(&pane)
		ss.Panes["agent"] = pane
		return true
	})
	if err != nil {
		t.Fatal(err)
	}
}

func TestIdleReturnJobSkipsAWorkerWithWorkLeftRunning(t *testing.T) {
	for name, set := range map[string]func(*state.PaneState){
		"background task": func(p *state.PaneState) { p.BackgroundTasks = []string{"shell-1"} },
		"sub-agent":       func(p *state.PaneState) { p.ActiveSubagents = map[string]string{"a": "Explore"} },
		"cron":            func(p *state.PaneState) { p.SessionCrons = []string{"cron-1"} },
	} {
		t.Run(name, func(t *testing.T) {
			f := newJobFixture(t)
			f.setActivity(t, "done")
			f.setBackground(t, set)
			f.mustPass(t, 0)
			f.mustPass(t, 2*IdleReturnGrace)
			if f.mode(t) != state.ModeTUI {
				t.Fatal("switched a worker with work left running")
			}
			f.setBackground(t, func(*state.PaneState) {}) // it ended: the grace starts here
			f.mustPass(t, time.Second)
			f.mustPass(t, IdleReturnGrace-time.Second)
			if f.mode(t) != state.ModeTUI {
				t.Fatal("counted the time the work was running")
			}
			f.mustPass(t, time.Second)
			if f.mode(t) != state.ModeHeadless {
				t.Fatal("did not switch after a full grace with nothing running")
			}
		})
	}
}

// Work that starts between the pass's look and the switch is seen under the locks.
func TestIdleReturnJobRechecksBackgroundWorkUnderTheLocks(t *testing.T) {
	f := newJobFixture(t)
	f.mustPass(t, 0)
	calls := f.listClientCalls
	f.onListClients = func(n int) {
		if n == calls+2 { // the recheck, after the pass's own listing
			f.setBackground(t, func(p *state.PaneState) { p.BackgroundTasks = []string{"shell-1"} })
		}
	}
	f.mustPass(t, IdleReturnGrace)
	if f.listClientCalls != calls+2 {
		t.Fatalf("list-clients calls = %d, want the pass's and the recheck's", f.listClientCalls-calls)
	}
	if f.mode(t) != state.ModeTUI || len(f.respawnCommands()) != 0 {
		t.Fatal("switched a worker that had just started a background task")
	}
}
