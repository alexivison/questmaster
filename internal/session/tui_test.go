//go:build linux || darwin

package session

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmuxconfig"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

func startMasterAndWorker(t *testing.T, svc *Service, workerOpts StartOpts) string {
	t.Helper()
	setTestStateRoot(t, t.TempDir())
	svc.Now = uniqueSessionClock()
	createTestManifest(t, svc.Store, "qm-master", "master", t.TempDir(), "master")
	workerOpts.Cwd = t.TempDir()
	workerOpts.MasterID = "qm-master"
	result, err := svc.Start(t.Context(), workerOpts)
	if err != nil {
		t.Fatalf("Start worker: %v", err)
	}
	return result.SessionID
}

func agentOf(t *testing.T, store *state.Store, id string) state.AgentManifest {
	t.Helper()
	m, err := store.Read(id)
	if err != nil {
		t.Fatal(err)
	}
	if len(m.Agents) == 0 {
		t.Fatalf("%s has no agent", id)
	}
	return m.Agents[0]
}

func TestStartRunsClaudeWorkersHeadlessAndMastersAsTUI(t *testing.T) {
	svc, runner := setupService(t)
	workerID := startMasterAndWorker(t, svc, StartOpts{Title: "headless-worker", Prompt: "do the thing"})
	if got := agentOf(t, svc.Store, workerID).Mode; got != state.ModeHeadless {
		t.Fatalf("worker mode = %q, want headless", got)
	}
	launch := findLaunchArgContaining(runner, " agent claude --binary '/bin/sh'")
	if launch == "" {
		t.Fatalf("worker pane was not launched under the Claude launcher; calls=%v", runner.calls)
	}
	for _, want := range []string{"--prompt 'do the thing'", " -- --permission-mode bypassPermissions"} {
		if !strings.Contains(launch, want) {
			t.Errorf("launch command lacks %q: %s", want, launch)
		}
	}
	if strings.Contains(launch, "exec '/bin/sh'") {
		t.Errorf("worker launch execs the TUI directly: %s", launch)
	}

	// A master of the same harness keeps its terminal UI.
	svc2, runner2 := setupService(t)
	setTestStateRoot(t, t.TempDir())
	svc2.Now = uniqueSessionClock()
	result, err := svc2.Start(t.Context(), StartOpts{Cwd: t.TempDir(), Title: "master"})
	if err != nil {
		t.Fatalf("Start master: %v", err)
	}
	if got := agentOf(t, svc2.Store, result.SessionID).Mode; got != "" {
		t.Fatalf("master mode = %q, want none (a TUI)", got)
	}
	if findLaunchArgContaining(runner2, " agent claude --binary") != "" {
		t.Fatalf("master launched under the headless launcher; calls=%v", runner2.calls)
	}
	if findLaunchArgContaining(runner2, "exec '/bin/sh'") == "" {
		t.Fatalf("master was not launched as a TUI; calls=%v", runner2.calls)
	}
}

func TestContinueRestartsEachModeAsItWas(t *testing.T) {
	cases := []struct {
		name     string
		mode     string
		master   bool   // a master, not a worker
		want     string // the mode the manifest records after Continue
		headless bool
	}{
		{"headless restarts headless", state.ModeHeadless, false, state.ModeHeadless, true},
		{"tui restarts as a tui", state.ModeTUI, false, state.ModeTUI, false},
		// A worker from before modes restarts as the TUI it was, and the relaunch
		// records that, so the daemon's idle-return job may switch it from then on.
		{"a worker from before modes is a tui, and records it", "", false, state.ModeTUI, false},
		{"a master from before modes records nothing", "", true, "", false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			svc, runner := setupService(t)
			sessionID := "qm-continue-mode"
			m := state.Manifest{
				TmuxServer: "questmaster", SessionID: sessionID, Cwd: t.TempDir(),
				Agents: []state.AgentManifest{{
					Name: "claude", Role: "agent", CLI: "/bin/sh", Window: 0, ResumeID: "conversation-1",
					Mode: tc.mode, ActualModel: "reported-model", ActualReasoningEffort: "reported-effort", ActualModelName: "Reported Model",
				}},
			}
			if !tc.master {
				m.SetExtra("parent_session", "qm-master")
			}
			if err := svc.Store.Create(m); err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = os.RemoveAll(state.NewRuntimeDir(svc.Store.Root(), sessionID)) })

			if _, err := svc.Continue(t.Context(), sessionID); err != nil {
				t.Fatalf("Continue: %v", err)
			}
			headless := findLaunchArgContaining(runner, " agent claude --binary '/bin/sh'")
			tui := findLaunchArgContaining(runner, "exec '/bin/sh'")
			if tc.headless {
				if headless == "" || !strings.Contains(headless, "--resume 'conversation-1'") {
					t.Fatalf("headless worker was not resumed under the launcher: %q", headless)
				}
			} else if headless != "" || !strings.Contains(tui, "--resume 'conversation-1'") {
				t.Fatalf("worker was not resumed as a TUI: headless=%q tui=%q", headless, tui)
			}
			agent := agentOf(t, svc.Store, sessionID)
			if agent.Mode != tc.want {
				t.Errorf("mode after Continue = %q, want %q", agent.Mode, tc.want)
			}
			// A Continue with no prompt starts no turn, so nothing reports a model
			// until one does: the row keeps what the last process reported rather
			// than showing none, and the relaunched launcher's init overwrites it.
			if agent.ActualModel != "reported-model" || agent.ActualReasoningEffort != "reported-effort" || agent.ActualModelName != "Reported Model" {
				t.Errorf("the reported model/effort after Continue = %q/%q, want the last process's kept", agent.ActualModel, agent.ActualReasoningEffort)
			}
		})
	}
}

// liveWorker returns a running headless worker whose runtime directory is short
// enough for the launcher's control socket.
func liveWorker(t *testing.T, svc *Service) (id, runtimeDir string) {
	t.Helper()
	id = startMasterAndWorker(t, svc, StartOpts{Title: "switch-worker"})
	root, err := os.MkdirTemp("/tmp", "qm-tui-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(root) })
	runtimeDir = filepath.Join(root, id)
	if err := state.EnsureRuntimeDir(runtimeDir); err != nil {
		t.Fatal(err)
	}
	if err := svc.Store.Update(id, func(m *state.Manifest) { m.RuntimeDir = runtimeDir }); err != nil {
		t.Fatal(err)
	}
	return id, runtimeDir
}

// stoppedHeadlessWorker returns a headless worker whose tmux session is gone,
// with a conversation to resume and what its headless run reported.
func stoppedHeadlessWorker(t *testing.T, svc *Service, runner *mockRunner) string {
	t.Helper()
	id, _ := liveWorker(t, svc)
	if err := svc.Store.Update(id, func(m *state.Manifest) {
		m.Agents[0].ResumeID = "conversation-1"
		m.Agents[0].ActualModel = "reported-model"
		m.Agents[0].ActualReasoningEffort = "reported-effort"
	}); err != nil {
		t.Fatal(err)
	}
	delete(runner.sessions, id)
	runner.calls = nil // what the test asserts on is what the switch does
	return id
}

// fakeLauncher serves the control socket like a launcher that records the TUI
// mode, then either answers or drops the connection.
func fakeLauncher(t *testing.T, dir string, handle launcher.Handler) {
	t.Helper()
	server, err := launcher.Listen(dir)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { server.Serve(ctx, handle); close(done) }()
	t.Cleanup(func() { cancel(); <-done; server.Close() })
}

func TestSwitchToTUI(t *testing.T) {
	t.Run("asks the launcher and reports the switch", func(t *testing.T) {
		svc, _ := setupService(t)
		id, dir := liveWorker(t, svc)
		var ops []string
		fakeLauncher(t, dir, func(_ context.Context, req launcher.Request) (launcher.Response, func(), error) {
			ops = append(ops, req.Op)
			if err := svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
				return launcher.Response{}, nil, err
			}
			return launcher.Response{OK: true, Mode: state.ModeTUI}, nil, nil
		})
		result, err := svc.SwitchToTUI(t.Context(), id)
		if err != nil {
			t.Fatalf("SwitchToTUI: %v", err)
		}
		if !result.Switched || result.Mode != state.ModeTUI || result.SessionID != id {
			t.Fatalf("result = %+v", result)
		}
		if len(ops) != 1 || ops[0] != launcher.OpTUI {
			t.Fatalf("launcher ops = %v", ops)
		}
		// A second jump is a no-op that never reaches the launcher.
		again, err := svc.SwitchToTUI(t.Context(), id)
		if err != nil || again.Switched || again.Mode != state.ModeTUI {
			t.Fatalf("second SwitchToTUI = %+v, %v", again, err)
		}
		if len(ops) != 1 {
			t.Fatalf("the launcher was asked again: %v", ops)
		}
	})

	t.Run("a launcher that replaced itself before replying still counts", func(t *testing.T) {
		svc, _ := setupService(t)
		id, dir := liveWorker(t, svc)
		// Record the mode, then drop the connection without a reply, as a pane
		// process does when it becomes the TUI under the caller.
		path, err := launcher.SocketPath(dir)
		if err != nil {
			t.Fatal(err)
		}
		listener, err := net.Listen("unix", path)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { listener.Close() })
		go func() {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			_, _ = bufio.NewReader(conn).ReadBytes('\n')
			_ = svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI })
			conn.Close()
		}()
		result, err := svc.SwitchToTUI(t.Context(), id)
		if err != nil || !result.Switched {
			t.Fatalf("SwitchToTUI = %+v, %v; the recorded mode says it switched", result, err)
		}
	})

	t.Run("a refused switch is an error and leaves the mode", func(t *testing.T) {
		svc, _ := setupService(t)
		id, dir := liveWorker(t, svc)
		fakeLauncher(t, dir, func(context.Context, launcher.Request) (launcher.Response, func(), error) {
			return launcher.Response{}, nil, context.DeadlineExceeded
		})
		if _, err := svc.SwitchToTUI(t.Context(), id); err == nil {
			t.Fatal("SwitchToTUI succeeded though the launcher refused")
		}
		if got := agentOf(t, svc.Store, id).Mode; got != state.ModeHeadless {
			t.Fatalf("mode = %q after a refused switch", got)
		}
	})

	t.Run("no launcher listening is an error", func(t *testing.T) {
		svc, _ := setupService(t)
		svc.launcherDialWait = 50 * time.Millisecond
		id, _ := liveWorker(t, svc)
		if _, err := svc.SwitchToTUI(t.Context(), id); err == nil {
			t.Fatal("SwitchToTUI succeeded with no launcher")
		}
	})

	// A worker spawned a moment ago has no launcher listening yet: the jump waits
	// for it instead of failing with "no launcher is listening".
	t.Run("a launcher that starts listening late is waited for", func(t *testing.T) {
		svc, _ := setupService(t)
		svc.launcherDialWait = 5 * time.Second
		id, dir := liveWorker(t, svc)
		started := make(chan struct{})
		go func() {
			time.Sleep(300 * time.Millisecond)
			server, err := launcher.Listen(dir)
			if err != nil {
				return
			}
			ctx, cancel := context.WithCancel(context.Background())
			t.Cleanup(func() { cancel(); server.Close() })
			close(started)
			server.Serve(ctx, func(context.Context, launcher.Request) (launcher.Response, func(), error) {
				if err := svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
					return launcher.Response{}, nil, err
				}
				return launcher.Response{OK: true, Mode: state.ModeTUI}, nil, nil
			})
		}()
		result, err := svc.SwitchToTUI(t.Context(), id)
		if err != nil || !result.Switched {
			t.Fatalf("SwitchToTUI = %+v, %v; want it to wait for the launcher", result, err)
		}
		select {
		case <-started:
		default:
			t.Fatal("the jump returned before the launcher was listening")
		}
	})

	t.Run("a TUI worker is a no-op", func(t *testing.T) {
		svc, runner := setupService(t)
		id, _ := liveWorker(t, svc)
		if err := svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
			t.Fatal(err)
		}
		before := len(runner.calls)
		result, err := svc.SwitchToTUI(t.Context(), id)
		if err != nil || result.Switched || result.Continued || result.Mode != state.ModeTUI {
			t.Fatalf("SwitchToTUI = %+v, %v", result, err)
		}
		// It only looks whether the worker is running (to continue one that is not).
		for _, call := range runner.calls[before:] {
			if len(call.args) == 0 || (call.args[0] != "has-session" && call.args[0] != "list-panes") {
				t.Fatalf("a no-op did more than look at tmux: %v", call.args)
			}
		}
	})

	t.Run("a session from before modes counts as a TUI", func(t *testing.T) {
		svc, _ := setupService(t)
		id, _ := liveWorker(t, svc)
		if err := svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].Mode = "" }); err != nil {
			t.Fatal(err)
		}
		if result, err := svc.SwitchToTUI(t.Context(), id); err != nil || result.Switched {
			t.Fatalf("SwitchToTUI = %+v, %v", result, err)
		}
	})

	t.Run("a plain terminal has nothing to switch", func(t *testing.T) {
		svc, _ := setupService(t)
		if err := svc.Store.Create(state.Manifest{TmuxServer: "questmaster", SessionID: "qm-plain-tui", Cwd: t.TempDir()}); err != nil {
			t.Fatal(err)
		}
		if _, err := svc.SwitchToTUI(t.Context(), "qm-plain-tui"); err == nil || !strings.Contains(err.Error(), "no agent") {
			t.Fatalf("err = %v", err)
		}
	})

	t.Run("a stopped headless worker is continued as a TUI", func(t *testing.T) {
		svc, runner := setupService(t)
		id := stoppedHeadlessWorker(t, svc, runner)
		result, err := svc.SwitchToTUI(t.Context(), id)
		if err != nil {
			t.Fatalf("SwitchToTUI: %v", err)
		}
		if !result.Switched || !result.Continued || result.Mode != state.ModeTUI || result.SessionID != id {
			t.Fatalf("result = %+v", result)
		}
		tui := findLaunchArgContaining(runner, "exec '/bin/sh'")
		if tui == "" || !strings.Contains(tui, "--resume 'conversation-1'") {
			t.Fatalf("the worker was not resumed as a TUI: %q", tui)
		}
		if findLaunchArgContaining(runner, " agent claude --binary") != "" {
			t.Fatal("the worker was relaunched under the headless launcher")
		}
		agent := agentOf(t, svc.Store, id)
		if agent.Mode != state.ModeTUI {
			t.Errorf("mode = %q, want tui", agent.Mode)
		}
		if agent.ActualModel != "reported-model" || agent.ActualReasoningEffort != "reported-effort" {
			t.Errorf("the headless run's model/effort were dropped: %q/%q", agent.ActualModel, agent.ActualReasoningEffort)
		}
		// It is a TUI from now on: a second jump is a no-op, and a restart keeps it a TUI.
		again, err := svc.SwitchToTUI(t.Context(), id)
		if err != nil || again.Switched || again.Continued {
			t.Fatalf("second SwitchToTUI = %+v, %v", again, err)
		}
	})

	t.Run("an exited headless agent is continued as a TUI in its pane", func(t *testing.T) {
		svc, runner := setupService(t)
		id := stoppedHeadlessWorker(t, svc, runner)
		// The session is still there; only the agent's process ended.
		runner.sessions[id] = true
		runner.deadPanes[runner.sessionPane(id)] = "17"
		result, err := svc.SwitchToTUI(t.Context(), id)
		if err != nil || !result.Switched || !result.Continued {
			t.Fatalf("SwitchToTUI = %+v, %v", result, err)
		}
		respawn := ""
		for _, call := range runner.calls {
			if len(call.args) > 0 && call.args[0] == "respawn-pane" {
				respawn = call.args[len(call.args)-1]
			}
		}
		if !strings.Contains(respawn, "exec '/bin/sh'") || !strings.Contains(respawn, "--resume 'conversation-1'") {
			t.Fatalf("the agent was not respawned as a TUI: %q", respawn)
		}
		if got := agentOf(t, svc.Store, id).Mode; got != state.ModeTUI {
			t.Errorf("mode = %q, want tui", got)
		}
	})

	t.Run("a stopped worker with no conversation to resume stays headless", func(t *testing.T) {
		svc, runner := setupService(t)
		id := stoppedHeadlessWorker(t, svc, runner)
		if err := svc.Store.Update(id, func(m *state.Manifest) {
			m.Agents[0].ResumeID = ""
			delete(m.Extra, "claude_session_id")
		}); err != nil {
			t.Fatal(err)
		}
		if _, err := svc.SwitchToTUI(t.Context(), id); err == nil || !strings.Contains(err.Error(), "resume ID") {
			t.Fatalf("err = %v, want a missing resume ID", err)
		}
		if got := agentOf(t, svc.Store, id).Mode; got != state.ModeHeadless {
			t.Fatalf("mode = %q after a failed continue, want headless", got)
		}
		if findLaunchArgContaining(runner, "exec '/bin/sh'") != "" {
			t.Fatal("a TUI was launched")
		}
	})

	// A worker that was already a TUI and whose tmux session is gone is continued as
	// a TUI, as a stopped headless one is; it is not "switched", it was a TUI.
	t.Run("a stopped TUI worker is continued as a TUI", func(t *testing.T) {
		svc, runner := setupService(t)
		id := stoppedHeadlessWorker(t, svc, runner)
		if err := svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
			t.Fatal(err)
		}
		result, err := svc.SwitchToTUI(t.Context(), id)
		if err != nil {
			t.Fatalf("SwitchToTUI: %v", err)
		}
		if result.Switched || !result.Continued || result.Mode != state.ModeTUI || result.SessionID != id {
			t.Fatalf("result = %+v, want continued and not switched", result)
		}
		if tui := findLaunchArgContaining(runner, "exec '/bin/sh'"); !strings.Contains(tui, "--resume 'conversation-1'") {
			t.Fatalf("the worker was not resumed as a TUI: %q", tui)
		}
		if got := agentOf(t, svc.Store, id).Mode; got != state.ModeTUI {
			t.Errorf("mode = %q, want tui", got)
		}
	})

	t.Run("a TUI worker whose agent exited is respawned in its pane", func(t *testing.T) {
		svc, runner := setupService(t)
		id := stoppedHeadlessWorker(t, svc, runner)
		if err := svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
			t.Fatal(err)
		}
		runner.sessions[id] = true
		runner.deadPanes[runner.sessionPane(id)] = "17"
		result, err := svc.SwitchToTUI(t.Context(), id)
		if err != nil || result.Switched || !result.Continued {
			t.Fatalf("SwitchToTUI = %+v, %v", result, err)
		}
		respawn := ""
		for _, call := range runner.calls {
			if len(call.args) > 0 && call.args[0] == "respawn-pane" {
				respawn = call.args[len(call.args)-1]
			}
		}
		if !strings.Contains(respawn, "--resume 'conversation-1'") {
			t.Fatalf("the agent was not respawned: %q", respawn)
		}
	})

	// A master is a TUI too, and a jump has nothing to do for it.
	t.Run("a stopped master is left alone", func(t *testing.T) {
		svc, runner := setupService(t)
		setTestStateRoot(t, t.TempDir())
		createTestManifest(t, svc.Store, "qm-master", "master", t.TempDir(), "master")
		before := len(runner.calls)
		result, err := svc.SwitchToTUI(t.Context(), "qm-master")
		if err != nil || result.Switched || result.Continued || result.Mode != state.ModeTUI {
			t.Fatalf("SwitchToTUI = %+v, %v", result, err)
		}
		if len(runner.calls) != before {
			t.Fatalf("a no-op touched tmux: %v", runner.calls[before:])
		}
	})

	t.Run("an unknown session", func(t *testing.T) {
		svc, _ := setupService(t)
		if _, err := svc.SwitchToTUI(t.Context(), "qm-nope"); err == nil {
			t.Fatal("SwitchToTUI succeeded for a missing session")
		}
		if _, err := svc.SwitchToTUI(t.Context(), "not-a-session"); err == nil {
			t.Fatal("SwitchToTUI accepted an invalid ID")
		}
	})
}

// A headless worker's launcher binds a Unix socket in its runtime directory. A
// state root too deep for that is refused when the worker starts, with the
// reason, and nothing is left behind; a master (no launcher) is not affected.
func TestStartRefusesAHeadlessWorkerWhoseSocketPathIsTooLong(t *testing.T) {
	svc, runner := setupService(t)
	deep, err := state.NewStore(filepath.Join(shortTempDir(t), strings.Repeat("d", 90)))
	if err != nil {
		t.Fatal(err)
	}
	svc.Store = deep
	runner.ownerMarker = tmuxconfig.RootMarker(deep.Root(), "questmaster")
	setTestStateRoot(t, deep.Root())
	svc.Now = uniqueSessionClock()

	master, err := svc.Start(t.Context(), StartOpts{Title: "master", Cwd: t.TempDir()})
	if err != nil {
		t.Fatalf("a master needs no socket and must start: %v", err)
	}
	svc.Now = uniqueSessionClock() // the same ID as its master would deadlock on the master's lifecycle lock
	_, err = svc.Start(t.Context(), StartOpts{Title: "worker", Cwd: t.TempDir(), MasterID: master.SessionID, Prompt: "go"})
	if err == nil || !strings.Contains(err.Error(), "Unix socket limit") {
		t.Fatalf("Start worker = %v, want the socket path limit named", err)
	}
	if findLaunchArgContaining(runner, " agent claude ") != "" {
		t.Error("a worker pane was launched despite the refusal")
	}
	sessions, err := deep.DiscoverSessions()
	if err != nil {
		t.Fatal(err)
	}
	for _, m := range sessions {
		if m.Title == "worker" {
			t.Errorf("manifest %s left behind after the refusal", m.SessionID)
		}
	}
}

// tuiInboxFixture is a headless worker whose pane identity the mock tmux knows,
// a launcher that records the TUI mode, and a Claude config directory in which
// the new TUI's session record can appear.
type tuiInboxFixture struct {
	svc     *Service
	runner  *mockRunner
	id      string
	dir     string // the worker's runtime directory
	cfg     string
	pid     int
	pane    string
	started chan struct{}
}

func newTUIInboxFixture(t *testing.T) *tuiInboxFixture {
	t.Helper()
	svc, runner := setupService(t)
	f := newInboxFixtureOn(t, svc, runner)
	fakeLauncher(t, f.dir, func(context.Context, launcher.Request) (launcher.Response, func(), error) {
		if err := svc.Store.Update(f.id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
			return launcher.Response{}, nil, err
		}
		f.started <- struct{}{}
		return launcher.Response{OK: true, Mode: state.ModeTUI}, nil, nil
	})
	return f
}

// newInboxFixtureOn is a live headless worker on svc whose pane identity the mock
// tmux knows, and a Claude config directory in which a TUI's session record can
// appear. It starts no launcher.
func newInboxFixtureOn(t *testing.T, svc *Service, runner *mockRunner) *tuiInboxFixture {
	t.Helper()
	id, dir := liveWorker(t, svc)
	f := &tuiInboxFixture{svc: svc, runner: runner, id: id, dir: dir, pid: os.Getpid(), pane: id + ":@1.%1", started: make(chan struct{}, 1)}
	runner.paneIdentity = fmt.Sprintf("%d\t%s", f.pid, f.pane)
	var err error
	if f.cfg, err = os.MkdirTemp("/tmp", "qm-cfg-"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(f.cfg) })
	if err := os.Mkdir(filepath.Join(f.cfg, "sessions"), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("CLAUDE_CONFIG_DIR", f.cfg)
	return f
}

// openInbox does what a starting Claude TUI does: it listens on a messaging
// socket and then writes its session record, which names the pane.
func (f *tuiInboxFixture) openInbox(t *testing.T) {
	t.Helper()
	sock := filepath.Join(f.cfg, "m.sock")
	listener, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	if err := os.Chmod(sock, 0o600); err != nil {
		t.Fatal(err)
	}
	record, err := json.Marshal(map[string]any{"pid": f.pid, "peerProtocol": 1, "tmux": f.pane, "messagingSocketPath": sock})
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(f.cfg, "sessions", fmt.Sprintf("%d.json", f.pid))
	if err := os.WriteFile(path+".tmp", record, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(path+".tmp", path); err != nil { // never a half-written record
		t.Fatal(err)
	}
}

func (f *tuiInboxFixture) deliveryLockFree(t *testing.T) bool {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 150*time.Millisecond)
	defer cancel()
	return f.svc.Store.WithDeliveryLock(ctx, f.id, func() error { return nil }) == nil
}

// The switch keeps the delivery lock until the new TUI has opened its inbox, so
// a message sent meanwhile goes over the socket instead of into a pane that is
// still starting.
func TestSwitchToTUIHoldsTheDeliveryLockUntilTheInboxOpens(t *testing.T) {
	f := newTUIInboxFixture(t)
	f.svc.tuiInboxTimeout = 10 * time.Second
	done := make(chan error, 1)
	go func() { _, err := f.svc.SwitchToTUI(t.Context(), f.id); done <- err }()

	<-f.started // the launcher recorded the TUI mode and replied; the TUI is "starting"
	select {
	case err := <-done:
		t.Fatalf("SwitchToTUI returned (%v) before the TUI had an inbox", err)
	case <-time.After(400 * time.Millisecond):
	}
	if f.deliveryLockFree(t) {
		t.Fatal("the delivery lock was released before the TUI had an inbox")
	}

	f.openInbox(t)
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("SwitchToTUI: %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("SwitchToTUI did not return once the inbox was open")
	}
	if !f.deliveryLockFree(t) {
		t.Fatal("the delivery lock was still held after the switch returned")
	}
}

// The wait for an inbox polls every 100ms. The pane's pid cannot change while its
// harness starts, so the pane is resolved once and a poll only reads files: it used
// to spawn a tmux query each time, ten of them in a worst-case wait.
func TestAwaitInboxResolvesThePaneOnce(t *testing.T) {
	f := newTUIInboxFixture(t)
	f.svc.tuiInboxTimeout = 450 * time.Millisecond
	m, err := f.svc.Store.Read(f.id)
	if err != nil {
		t.Fatal(err)
	}
	if f.svc.awaitInbox(t.Context(), m, f.pane) {
		t.Fatal("the inbox was ready with no session record")
	}
	queries := 0
	for _, call := range f.runner.calls {
		if len(call.args) > 0 && call.args[0] == "display-message" && strings.Contains(call.args[len(call.args)-1], "#{pane_pid}") {
			queries++
		}
	}
	if queries != 1 {
		t.Errorf("the pane was resolved %d times over a 450ms wait, want once", queries)
	}
}

// A TUI that never opens its inbox does not hold the lock forever: the switch
// reports success and releases the lock when the bound passes.
func TestSwitchToTUIReleasesTheDeliveryLockWhenTheInboxNeverOpens(t *testing.T) {
	f := newTUIInboxFixture(t)
	f.svc.tuiInboxTimeout = 500 * time.Millisecond
	start := time.Now()
	result, err := f.svc.SwitchToTUI(t.Context(), f.id)
	if err != nil || !result.Switched {
		t.Fatalf("SwitchToTUI = %+v, %v", result, err)
	}
	if waited := time.Since(start); waited < 400*time.Millisecond {
		t.Fatalf("returned after %s, before the %s bound", waited, f.svc.tuiInboxTimeout)
	}
	if !f.deliveryLockFree(t) {
		t.Fatal("the delivery lock was still held after the timeout")
	}
}

// The usual reason a TUI never opens its inbox is a dialog in its pane (Claude's
// workspace-trust prompt), which no hook reports. The jump marks the row blocked
// so the master's attention alert fires, and the TUI's SessionStart clears it.
func TestSwitchToTUIMarksTheWorkerBlockedWhenTheInboxNeverOpens(t *testing.T) {
	f := newTUIInboxFixture(t)
	f.svc.tuiInboxTimeout = 300 * time.Millisecond
	if _, err := f.svc.SwitchToTUI(t.Context(), f.id); err != nil {
		t.Fatalf("SwitchToTUI: %v", err)
	}
	ss, err := state.LoadSessionStateAt(f.svc.Store.Root(), f.id)
	if err != nil || ss == nil {
		t.Fatalf("LoadSessionStateAt = %v, %v", ss, err)
	}
	pane := ss.Panes["agent"]
	if pane.State != "blocked" || pane.Activity != tuiDialogActivity || pane.LastKind != state.LastKindTUIDialogWait {
		t.Errorf("pane = %s %q %s, want the dialog-wait block", pane.State, pane.Activity, pane.LastKind)
	}
	if !pane.HasBlockedEpisode() || pane.BlockedSince.IsZero() || pane.BlockedAlerted {
		t.Errorf("the block is no new alert episode: since %v alerted %v", pane.BlockedSince, pane.BlockedAlerted)
	}
	// The Worker Log shows the block as a status line, as it does a hook's.
	page, err := workerfeed.ReadHistory(f.svc.Store.Root(), "qm-master", f.id, "", workerfeed.MaxLimit)
	if err != nil {
		t.Fatal(err)
	}
	var statuses []string
	for _, entry := range page.Entries {
		if entry.Kind == "status" {
			statuses = append(statuses, entry.Text+": "+entry.Reason)
		}
	}
	if !slices.Equal(statuses, []string{"blocked: " + tuiDialogActivity}) {
		t.Errorf("status entries = %q, want one blocked with its reason", statuses)
	}
}

// A TUI that opens its inbox is up: its row is left as the hooks have it.
func TestSwitchToTUILeavesTheRowAloneWhenTheInboxOpens(t *testing.T) {
	f := newTUIInboxFixture(t)
	f.svc.tuiInboxTimeout = 10 * time.Second
	done := make(chan error, 1)
	go func() { _, err := f.svc.SwitchToTUI(t.Context(), f.id); done <- err }()
	<-f.started
	f.openInbox(t)
	if err := <-done; err != nil {
		t.Fatalf("SwitchToTUI: %v", err)
	}
	if ss, err := state.LoadSessionStateAt(f.svc.Store.Root(), f.id); err == nil && ss != nil && ss.Panes["agent"].State == "blocked" {
		t.Errorf("a TUI with an inbox was marked blocked: %+v", ss.Panes["agent"])
	}
}

// Continuing a stopped worker takes its master's lifecycle lock first, like
// Continue; switching a running one holds only the worker's own, so a master's
// spawn is not held up behind a switch.
func TestSwitchToTUITakesTheMastersLockOnlyToContinueAStoppedWorker(t *testing.T) {
	holdMaster := func(t *testing.T, svc *Service) (release func()) {
		t.Helper()
		held, releaseCh := make(chan struct{}), make(chan struct{})
		done := make(chan struct{})
		go func() {
			defer close(done)
			_ = svc.Store.WithLifecycleLock("qm-master", func() error {
				close(held)
				<-releaseCh
				return nil
			})
		}()
		<-held
		var once sync.Once
		release = func() { once.Do(func() { close(releaseCh); <-done }) }
		t.Cleanup(release)
		return release
	}

	t.Run("a running switch does not wait for the master", func(t *testing.T) {
		svc, _ := setupService(t)
		id, dir := liveWorker(t, svc)
		fakeLauncher(t, dir, func(context.Context, launcher.Request) (launcher.Response, func(), error) {
			if err := svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
				return launcher.Response{}, nil, err
			}
			return launcher.Response{OK: true, Mode: state.ModeTUI}, nil, nil
		})
		holdMaster(t, svc)
		result, err := svc.SwitchToTUI(t.Context(), id)
		if err != nil || !result.Switched {
			t.Fatalf("SwitchToTUI = %+v, %v while the master's lock was held", result, err)
		}
	})

	t.Run("continuing a stopped worker waits for the master", func(t *testing.T) {
		svc, runner := setupService(t)
		id := stoppedHeadlessWorker(t, svc, runner)
		release := holdMaster(t, svc)
		finished := make(chan error, 1)
		go func() {
			_, err := svc.SwitchToTUI(t.Context(), id)
			finished <- err
		}()
		select {
		case err := <-finished:
			t.Fatalf("SwitchToTUI finished (%v) while the master's lifecycle lock was held", err)
		case <-time.After(200 * time.Millisecond):
		}
		release()
		if err := <-finished; err != nil {
			t.Fatalf("SwitchToTUI: %v", err)
		}
	})
}

// A stopped worker with a launch ID is relaunched under the handoff lock, taken
// exclusively. A message delivery holds that lock shared and then wants the
// worker's delivery lock, so a switch that held the delivery lock across the
// relaunch would wait for the exclusive lock while the sender waited for the
// delivery lock: neither would move until a deadline. The switch relaunches
// without the delivery lock and takes it afterwards.
func TestSwitchToTUIOfAStoppedWorkerRelaunchesBeforeTakingTheDeliveryLock(t *testing.T) {
	for _, tc := range []struct {
		name     string
		deadPane bool
	}{
		{name: "tmux session gone"},
		{name: "agent process exited", deadPane: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			svc, runner := setupService(t)
			id := stoppedHeadlessWorker(t, svc, runner)
			if tc.deadPane {
				runner.sessions[id] = true
				runner.deadPanes[runner.sessionPane(id)] = "17"
			}
			if err := svc.Store.Update(id, func(m *state.Manifest) { m.AgentLaunchID = "launch-1" }); err != nil {
				t.Fatal(err)
			}
			current, err := svc.Store.Read(id)
			if err != nil {
				t.Fatal(err)
			}
			master := current.HandoffMasterID()

			sharedHeld, gate := make(chan struct{}), make(chan struct{})
			sender := make(chan error, 1)
			go func() {
				sender <- svc.Store.WithHandoffLock(t.Context(), master, false, func() error {
					close(sharedHeld)
					<-gate
					ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
					defer cancel()
					return svc.Store.WithDeliveryLock(ctx, id, func() error { return nil })
				})
			}()
			<-sharedHeld

			switched := make(chan error, 1)
			go func() {
				result, err := svc.SwitchToTUI(t.Context(), id)
				if err == nil && (!result.Switched || !result.Continued) {
					err = fmt.Errorf("result = %+v", result)
				}
				switched <- err
			}()
			// Give the switch time to reach its wait for the exclusive handoff lock.
			time.Sleep(500 * time.Millisecond)
			close(gate)

			if err := <-sender; err != nil {
				t.Fatalf("the delivery could not take the delivery lock while the switch waited for the handoff lock: %v", err)
			}
			select {
			case err := <-switched:
				if err != nil {
					t.Fatalf("SwitchToTUI: %v", err)
				}
			case <-time.After(10 * time.Second):
				t.Fatal("SwitchToTUI did not finish after the delivery released the handoff lock")
			}
			if got := agentOf(t, svc.Store, id).Mode; got != state.ModeTUI {
				t.Errorf("mode = %q, want tui", got)
			}
		})
	}
}

func TestInboxTimeoutWarningNamesTheDialogAsTheLikelyCause(t *testing.T) {
	t.Parallel()
	got := inboxTimeoutWarning("qm-1", 10*time.Second)
	for _, want := range []string{"qm-1", "10s", "dialog", "trust", "releasing the delivery lock"} {
		if !strings.Contains(got, want) {
			t.Errorf("warning %q lacks %q", got, want)
		}
	}
}

// A headless launcher records a failed turn (an expired login) as a blocked row
// and keeps running, so Continue after the fix finds a live pane. The row must
// not stay blocked; a held question and a TUI's own state are left alone.
func TestContinueClearsTheFailureOfALiveHeadlessWorker(t *testing.T) {
	for _, tc := range []struct {
		name    string
		tui     bool
		held    bool
		blocked bool
		want    string
	}{
		{name: "a failed turn", blocked: true, want: "starting"},
		{name: "a question the launcher holds", blocked: true, held: true, want: "blocked"},
		{name: "a TUI worker's own block", blocked: true, tui: true, want: "blocked"},
		{name: "a row that is not blocked", want: "working"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			svc, _ := setupService(t)
			id, dir := liveWorker(t, svc)
			if tc.tui {
				if err := svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
					t.Fatal(err)
				}
			}
			if tc.held {
				if err := state.WriteRuntimeFile(dir, launcher.HeldName, []byte(fmt.Sprintf("%d\n", os.Getpid()))); err != nil {
					t.Fatal(err)
				}
			}
			paneState := "working"
			if tc.blocked {
				paneState = "blocked"
			}
			if err := state.SaveSessionState(id, &state.SessionState{SessionID: id, Version: state.SchemaVersion, Panes: map[string]state.PaneState{
				"agent": {Role: "agent", Agent: "pi", State: paneState, Activity: "Error: login expired", LastEvent: time.Now().UTC()},
			}}); err != nil {
				t.Fatal(err)
			}
			result, err := svc.Continue(t.Context(), id)
			if err != nil || !result.Reattach {
				t.Fatalf("Continue = %+v, %v; want a reattach", result, err)
			}
			ss, err := state.LoadSessionState(id)
			if err != nil {
				t.Fatal(err)
			}
			if got := ss.Panes["agent"].State; got != tc.want {
				t.Errorf("row after Continue = %q, want %q", got, tc.want)
			}
		})
	}
}
