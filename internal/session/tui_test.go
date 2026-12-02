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
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmuxconfig"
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
		headless bool
	}{
		{"headless restarts headless", state.ModeHeadless, true},
		{"tui restarts as a tui", state.ModeTUI, false},
		{"a session from before modes is a tui", "", false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			svc, runner := setupService(t)
			sessionID := "qm-continue-mode"
			if err := svc.Store.Create(state.Manifest{
				TmuxServer: "questmaster", SessionID: sessionID, Cwd: t.TempDir(),
				SessionType: "worker",
				Agents: []state.AgentManifest{{
					Name: "claude", Role: "agent", CLI: "/bin/sh", Window: 0, ResumeID: "conversation-1",
					Mode: tc.mode, ActualModel: "stale-model", ActualReasoningEffort: "stale-effort",
				}},
			}); err != nil {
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
			if agent.Mode != tc.mode {
				t.Errorf("mode after Continue = %q, want %q", agent.Mode, tc.mode)
			}
			if agent.ActualModel != "" || agent.ActualReasoningEffort != "" {
				t.Errorf("the previous process's model/effort survived the relaunch: %q/%q", agent.ActualModel, agent.ActualReasoningEffort)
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
		id, _ := liveWorker(t, svc)
		if _, err := svc.SwitchToTUI(t.Context(), id); err == nil {
			t.Fatal("SwitchToTUI succeeded with no launcher")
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
		if err != nil || result.Switched || result.Mode != state.ModeTUI {
			t.Fatalf("SwitchToTUI = %+v, %v", result, err)
		}
		if len(runner.calls) != before {
			t.Fatalf("a no-op touched tmux: %v", runner.calls[before:])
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

	t.Run("a stopped session must be resumed first", func(t *testing.T) {
		svc, runner := setupService(t)
		id, _ := liveWorker(t, svc)
		delete(runner.sessions, id)
		if _, err := svc.SwitchToTUI(t.Context(), id); err == nil || !strings.Contains(err.Error(), "not running") {
			t.Fatalf("err = %v", err)
		}
	})

	t.Run("an exited agent must be resumed first", func(t *testing.T) {
		svc, runner := setupService(t)
		id, _ := liveWorker(t, svc)
		runner.deadPanes[runner.sessionPane(id)] = "17"
		if _, err := svc.SwitchToTUI(t.Context(), id); err == nil || !strings.Contains(err.Error(), "exited") {
			t.Fatalf("err = %v", err)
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
	id      string
	cfg     string
	pid     int
	pane    string
	started chan struct{}
}

func newTUIInboxFixture(t *testing.T) *tuiInboxFixture {
	t.Helper()
	svc, runner := setupService(t)
	id, dir := liveWorker(t, svc)
	f := &tuiInboxFixture{svc: svc, id: id, pid: os.Getpid(), pane: id + ":@1.%1", started: make(chan struct{}, 1)}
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
	fakeLauncher(t, dir, func(context.Context, launcher.Request) (launcher.Response, func(), error) {
		if err := svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
			return launcher.Response{}, nil, err
		}
		f.started <- struct{}{}
		return launcher.Response{OK: true, Mode: state.ModeTUI}, nil, nil
	})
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
