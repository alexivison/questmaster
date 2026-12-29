//go:build linux || darwin

package interrupt

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/codexnative"
	"github.com/alexivison/questmaster/internal/codexnative/fakecodex"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/pendingprompt"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

func TestMain(m *testing.M) {
	escapeSettle, escapeQuiet, escapePoll = 20*time.Millisecond, 20*time.Millisecond, 5*time.Millisecond
	escapeBound = 500 * time.Millisecond
	rowWait = 50 * time.Millisecond
	clearWatch = 60 * time.Millisecond
	root, err := os.MkdirTemp("", "qm-interrupt-state-*")
	if err != nil {
		panic(err)
	}
	if err := os.Setenv(state.StateRootEnv, root); err != nil {
		panic(err)
	}
	code := m.Run()
	_ = os.RemoveAll(root)
	os.Exit(code)
}

var rule = strings.Repeat("─", 40)

func claudeScreen(input, status string) string {
	return "● Working on it.\n\n" + rule + "\n❯ " + input + "\n" + rule + "\n  " + status
}

var (
	runningScreen = claudeScreen("", "⏵⏵ bypass permissions on (shift+tab to cycle) · esc to interrupt")
	idleScreen    = claudeScreen("", "⏵⏵ bypass permissions on (shift+tab to cycle)")
	draftScreen   = claudeScreen("half a thought", "⏵⏵ bypass permissions on (shift+tab to cycle)")
	dialogScreen  = "Bash command\n\nDo you want to proceed?\n❯ 1. Yes\n  2. No\n\nEsc to cancel"
)

// fakeTmux answers the tmux calls of an interrupt. Each session has one agent
// pane, whose screen depends on how many times Escape was pressed in it.
type fakeTmux struct {
	mu      sync.Mutex
	stopped map[string]bool
	screen  func(escapes int) string
	keys    []string
	// sendError, when set, is what send-keys answers for the key it has recorded.
	sendError func(key string) error
}

func (f *fakeTmux) Run(_ context.Context, args ...string) (string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	target := ""
	if i := slices.Index(args, "-t"); i >= 0 && i+1 < len(args) {
		target = strings.Trim(args[i+1], "=:")
	}
	switch args[0] {
	case "has-session":
		if f.stopped[target] {
			return "", &tmux.ExitError{Code: 1, Stderr: "can't find session: " + target}
		}
	case "list-panes":
		return "%1\t0\t\t\tagent", nil
	case "display-message":
		if args[len(args)-1] == "#{pane_in_mode}" {
			return "0", nil
		}
		return "%1\t0", nil
	case "capture-pane":
		return f.screen(len(f.keys)), nil
	case "send-keys":
		f.keys = append(f.keys, args[len(args)-1])
		if f.sendError != nil {
			return "", f.sendError(args[len(args)-1])
		}
	}
	return "", nil
}

func (f *fakeTmux) pressed() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.keys)
}

type env struct {
	store *state.Store
	tmux  *fakeTmux
	svc   *Service
}

func newEnv(t *testing.T) env {
	t.Helper()
	// A short root: the sockets in a runtime directory have a length limit.
	root, err := os.MkdirTemp("/tmp", "qmi")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(root) })
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	fake := &fakeTmux{stopped: map[string]bool{}, screen: func(int) string { return idleScreen }}
	router := tmuxroute.New(store, map[string]*tmux.Client{"dev_t": tmux.NewClient(fake)}, func() string { return "dev_t" }, nil)
	return env{store: store, tmux: fake, svc: New(store, router)}
}

// session records a session of harness in mode, a worker of parent when set, and
// returns its runtime directory.
func (e env) session(t *testing.T, id, harness, mode, parent string) string {
	t.Helper()
	dir := state.NewRuntimeDir(e.store.Root(), id)
	if err := state.EnsureRuntimeDir(dir); err != nil {
		t.Fatal(err)
	}
	m := state.Manifest{
		SessionID: id, TmuxServer: "dev_t", RuntimeDir: dir, Cwd: "/tmp",
		Agents: []state.AgentManifest{{Name: harness, Role: "agent", CLI: "/usr/bin/" + harness, Mode: mode}},
	}
	if parent != "" {
		m.Extra = map[string]json.RawMessage{"parent_session": json.RawMessage(`"` + parent + `"`)}
	}
	if err := e.store.Create(m); err != nil {
		t.Fatal(err)
	}
	if parent != "" {
		if err := e.store.AddWorker(parent, id); err != nil {
			t.Fatal(err)
		}
	}
	return dir
}

func (e env) row(t *testing.T, id string, pane state.PaneState) {
	t.Helper()
	pane.Role = "agent"
	if pane.LastEvent.IsZero() {
		pane.LastEvent = time.Now().Add(-time.Minute).UTC()
	}
	if pane.State == "working" && pane.WorkingSince.IsZero() {
		pane.WorkingSince = pane.LastEvent
	}
	data := &state.SessionState{SessionID: id, Version: state.SchemaVersion, Panes: map[string]state.PaneState{"agent": pane}}
	event := &state.StateEvent{Ts: pane.LastEvent, Agent: pane.Agent, Role: "agent", Action: "test"}
	if err := state.UpdateAndLogAt(e.store.Root(), id, event, func(ss *state.SessionState) bool { *ss = *data; return true }); err != nil {
		t.Fatal(err)
	}
}

func (e env) pane(t *testing.T, id string) state.PaneState {
	t.Helper()
	ss, err := state.LoadSessionStateAt(e.store.Root(), id)
	if err != nil || ss == nil {
		t.Fatalf("load state of %s: %v", id, err)
	}
	return ss.Panes["agent"]
}

func (e env) interrupt(t *testing.T, id string, includeWorkers bool) []Result {
	t.Helper()
	results, err := e.svc.Interrupt(t.Context(), id, includeWorkers)
	if err != nil {
		t.Fatalf("Interrupt(%s): %v", id, err)
	}
	return results
}

func wantResult(t *testing.T, got Result, outcome, reasonPart string) {
	t.Helper()
	if got.Outcome != outcome || (reasonPart == "") != (got.Reason == "") || !strings.Contains(got.Reason, reasonPart) {
		t.Errorf("%s = %q %q, want %q with reason containing %q", got.SessionID, got.Outcome, got.Reason, outcome, reasonPart)
	}
}

func TestClaudeTUI(t *testing.T) {
	t.Parallel()
	byPresses := func(screens ...string) func(int) string {
		return func(n int) string { return screens[min(n, len(screens)-1)] }
	}
	for name, tc := range map[string]struct {
		pane    state.PaneState
		screen  func(int) string
		outcome string
		reason  string
		presses int
		row     string
	}{
		"running turn": {
			pane: state.PaneState{State: "working"}, screen: byPresses(runningScreen, idleScreen),
			outcome: launcher.OutcomeInterrupted, presses: 1, row: "idle",
		},
		"queued message starts a turn": {
			pane: state.PaneState{State: "working"}, screen: byPresses(runningScreen, runningScreen, idleScreen),
			outcome: launcher.OutcomeInterrupted, reason: "queued", presses: 2, row: "idle",
		},
		"running under a row read idle": {
			pane: state.PaneState{State: "idle"}, screen: byPresses(runningScreen, idleScreen),
			outcome: launcher.OutcomeInterrupted, presses: 1, row: "idle",
		},
		"idle": {
			pane: state.PaneState{State: "done"}, screen: byPresses(idleScreen),
			outcome: launcher.OutcomeIdle, row: "done",
		},
		"no hint under a working row": {
			pane: state.PaneState{State: "working"}, screen: byPresses(idleScreen),
			outcome: launcher.OutcomeRefused, reason: "does not show a running turn", row: "working",
		},
		"unsent text while working": {
			pane: state.PaneState{State: "working"}, screen: byPresses(draftScreen),
			outcome: launcher.OutcomeRefused, reason: "unsent text in its input box", row: "working",
		},
		"unsent text while idle": {
			pane: state.PaneState{State: "done"}, screen: byPresses(draftScreen),
			outcome: launcher.OutcomeIdle, row: "done",
		},
		"dialog": {
			pane: state.PaneState{State: "working"}, screen: byPresses(dialogScreen),
			outcome: launcher.OutcomeRefused, reason: "not at its input box", row: "working",
		},
		"blocked on a prompt": {
			pane: state.PaneState{State: "blocked", LastKind: "Notification"}, screen: byPresses(dialogScreen),
			outcome: launcher.OutcomeRefused, reason: "waiting on an answer", row: "blocked",
		},
		"blocked by a failed turn": {
			pane: state.PaneState{State: "blocked", LastKind: "StopFailure"}, screen: byPresses(idleScreen),
			outcome: launcher.OutcomeIdle, row: "blocked",
		},
		"never stops": {
			pane: state.PaneState{State: "working"}, screen: byPresses(runningScreen),
			outcome: launcher.OutcomeRequested, reason: "still showed a running turn", presses: -1, row: "working",
		},
		"dialog after the key": {
			pane: state.PaneState{State: "working"}, screen: byPresses(runningScreen, dialogScreen),
			outcome: launcher.OutcomeRequested, reason: "left the input box", presses: 1, row: "working",
		},
		"text comes back": {
			pane: state.PaneState{State: "working"}, screen: byPresses(runningScreen, draftScreen),
			outcome: launcher.OutcomeRequested, reason: "unsent text", presses: 1, row: "working",
		},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			e := newEnv(t)
			e.session(t, "qm-1", "claude", state.ModeTUI, "")
			e.row(t, "qm-1", tc.pane)
			e.tmux.screen = tc.screen
			results := e.interrupt(t, "qm-1", false)
			wantResult(t, results[0], tc.outcome, tc.reason)
			keys := e.tmux.pressed()
			if tc.presses >= 0 && len(keys) != tc.presses {
				t.Errorf("keys = %q, want %d Escapes", keys, tc.presses)
			}
			for _, key := range keys {
				if key != "Escape" {
					t.Errorf("pressed %q", key)
				}
			}
			pane := e.pane(t, "qm-1")
			// The fallback writes a working row; one already read idle is the hook's.
			marked := tc.outcome == launcher.OutcomeInterrupted && tc.pane.State == "working"
			if pane.State != tc.row || marked && pane.Activity != state.InterruptedActivity {
				t.Errorf("row = %q %q, want %q", pane.State, pane.Activity, tc.row)
			}
		})
	}
}

// serveLauncher answers interrupt requests on the runtime directory's control
// socket as a launcher does.
func serveLauncher(t *testing.T, dir string, handle launcher.Handler) {
	t.Helper()
	server, err := launcher.Listen(dir)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		server.Serve(ctx, handle)
	}()
	t.Cleanup(func() {
		cancel()
		server.Close()
		<-done
	})
}

func replies(resp launcher.Response) launcher.Handler {
	return func(_ context.Context, req launcher.Request) (launcher.Response, func(), error) {
		if req.Op != launcher.OpInterrupt {
			return launcher.Response{}, nil, errors.New("unknown command " + req.Op)
		}
		return resp, nil, nil
	}
}

func TestHeadless(t *testing.T) {
	t.Parallel()
	for _, harness := range []string{"claude", "codex", "pi"} {
		for name, tc := range map[string]struct {
			handler launcher.Handler
			outcome string
			reason  string
		}{
			"stopped": {replies(launcher.Response{OK: true, Outcome: launcher.OutcomeInterrupted}), launcher.OutcomeInterrupted, ""},
			"idle":    {replies(launcher.Response{OK: true, Outcome: launcher.OutcomeIdle}), launcher.OutcomeIdle, ""},
			"refused": {replies(launcher.Response{OK: true, Outcome: launcher.OutcomeRefused, Reason: "Not now."}), launcher.OutcomeRefused, "Not now."},
			"older launcher": {func(context.Context, launcher.Request) (launcher.Response, func(), error) {
				return launcher.Response{}, nil, errors.New(`unknown command "interrupt"`)
			}, launcher.OutcomeRefused, "older Questmaster"},
			"no launcher": {nil, launcher.OutcomeRefused, "not listening"},
		} {
			t.Run(harness+" "+name, func(t *testing.T) {
				t.Parallel()
				e := newEnv(t)
				dir := e.session(t, "qm-1", harness, state.ModeHeadless, "")
				e.row(t, "qm-1", state.PaneState{State: "working", Agent: harness})
				if tc.handler != nil {
					serveLauncher(t, dir, tc.handler)
				}
				wantResult(t, e.interrupt(t, "qm-1", false)[0], tc.outcome, tc.reason)
				if keys := e.tmux.pressed(); len(keys) != 0 {
					t.Errorf("a headless session was sent keys %q", keys)
				}
				want := "working"
				if tc.outcome == launcher.OutcomeInterrupted {
					want = "idle"
				}
				if got := e.pane(t, "qm-1").State; got != want {
					t.Errorf("row = %q, want %q", got, want)
				}
			})
		}
	}
}

func TestHeldQuestionAndOpenPromptAreRefused(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	dir := e.session(t, "qm-held", "pi", state.ModeHeadless, "")
	serveLauncher(t, dir, replies(launcher.Response{OK: true, Outcome: launcher.OutcomeInterrupted}))
	held := launcher.NewHeld(dir, func(string, ...any) {})
	held.Open("q")
	held.Reported("q")
	wantResult(t, e.interrupt(t, "qm-held", false)[0], launcher.OutcomeRefused, "waiting on an answer")

	e.session(t, "qm-prompt", "claude", state.ModeTUI, "")
	e.tmux.screen = func(int) string { return runningScreen }
	spawn, err := pendingprompt.ProcessSpawn(os.Getpid())
	if err != nil {
		t.Fatal(err)
	}
	prompt, err := pendingprompt.Publish(e.store.Root(), "qm-prompt", pendingprompt.Prompt{Kind: pendingprompt.KindPlan, AskedAt: time.Now()}, pendingprompt.Match{}, spawn)
	if err != nil {
		t.Fatal(err)
	}
	defer prompt.Close()
	wantResult(t, e.interrupt(t, "qm-prompt", false)[0], launcher.OutcomeRefused, "waiting on an answer")
	if keys := e.tmux.pressed(); len(keys) != 0 {
		t.Errorf("keys = %q, want none into a prompt", keys)
	}
}

func TestUnknownAndShellSessions(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	if _, err := e.svc.Interrupt(t.Context(), "qm-gone", false); !errors.Is(err, fs.ErrNotExist) {
		t.Errorf("unknown session: %v, want fs.ErrNotExist", err)
	}
	if err := e.store.Create(state.Manifest{SessionID: "qm-shell", TmuxServer: "dev_t", Cwd: "/tmp"}); err != nil {
		t.Fatal(err)
	}
	if _, err := e.svc.Interrupt(t.Context(), "qm-shell", false); !errors.Is(err, ErrNoAgent) {
		t.Errorf("shell session: %v, want ErrNoAgent", err)
	}
}

func TestGroup(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.session(t, "qm-m", "claude", state.ModeTUI, "")
	e.row(t, "qm-m", state.PaneState{State: "done"})
	stops := e.session(t, "qm-w1", "codex", state.ModeHeadless, "qm-m")
	serveLauncher(t, stops, replies(launcher.Response{OK: true, Outcome: launcher.OutcomeInterrupted}))
	e.session(t, "qm-w2", "pi", state.ModeHeadless, "qm-m") // nothing listens
	e.session(t, "qm-w3", "claude", state.ModeHeadless, "qm-m")
	e.tmux.stopped["qm-w3"] = true
	if err := e.store.AddWorker("qm-m", "qm-deleted"); err != nil {
		t.Fatal(err)
	}

	got := e.interrupt(t, "qm-m", true)
	ids := make([]string, len(got))
	for i, r := range got {
		ids[i] = r.SessionID
	}
	if want := []string{"qm-m", "qm-w1", "qm-w2", "qm-w3"}; !slices.Equal(ids, want) {
		t.Fatalf("results for %v, want %v", ids, want)
	}
	wantResult(t, got[0], launcher.OutcomeIdle, "")
	wantResult(t, got[1], launcher.OutcomeInterrupted, "")
	wantResult(t, got[2], launcher.OutcomeRefused, "not listening")
	wantResult(t, got[3], launcher.OutcomeIdle, "")

	if alone := e.interrupt(t, "qm-m", false); len(alone) != 1 {
		t.Errorf("without include_workers: %v", alone)
	}
	if worker := e.interrupt(t, "qm-w1", true); len(worker) != 1 || worker[0].SessionID != "qm-w1" {
		t.Errorf("a worker with include_workers: %v", worker)
	}
}

func TestPauseAcknowledgesTheWorkersInstructions(t *testing.T) {
	t.Parallel()
	briefed := time.Now().Add(-time.Hour).UTC()
	working := state.PaneState{State: "working", BriefedAt: briefed}
	for name, tc := range map[string]struct {
		pane    state.PaneState
		outcome string
		acked   bool
	}{
		"interrupted": {working, launcher.OutcomeInterrupted, true},
		"requested":   {working, launcher.OutcomeRequested, true},
		// Nothing was stopped, so an unreported worker still alerts.
		"idle":                {state.PaneState{State: "done", BriefedAt: briefed}, launcher.OutcomeIdle, false},
		"refused":             {state.PaneState{State: "blocked", LastKind: "Notification", BriefedAt: briefed}, launcher.OutcomeRefused, false},
		"already reported":    {state.PaneState{State: "working", BriefedAt: briefed, LastExchangeKind: "report", LastExchangeAt: briefed.Add(time.Minute)}, launcher.OutcomeInterrupted, false},
		"never given any job": {state.PaneState{State: "working"}, launcher.OutcomeInterrupted, false},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			e := newEnv(t)
			e.session(t, "qm-m", "claude", state.ModeTUI, "")
			dir := e.session(t, "qm-w", "claude", state.ModeHeadless, "qm-m")
			e.row(t, "qm-w", tc.pane)
			serveLauncher(t, dir, replies(launcher.Response{OK: true, Outcome: tc.outcome}))
			e.interrupt(t, "qm-w", false)
			pane := e.pane(t, "qm-w")
			if got := pane.SilentAlertedFor.Equal(briefed); got != tc.acked {
				t.Errorf("silent_alerted_for = %v, acknowledged %v, want %v", pane.SilentAlertedFor, got, tc.acked)
			}
			if !tc.acked {
				return
			}
			// New instructions arm the alert again.
			pane.LastExchangeKind, pane.LastExchangeAt = "instructions", time.Now().UTC()
			if at, _ := pane.Instructed(); pane.SilentAlertedFor.Equal(at) {
				t.Errorf("new instructions are still acknowledged")
			}
		})
	}
}

func TestBusyDeliveryLockRefuses(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.session(t, "qm-1", "claude", state.ModeTUI, "")
	held, release := make(chan struct{}), make(chan struct{})
	go func() {
		_ = e.store.WithDeliveryLock(context.Background(), "qm-1", func() error {
			close(held)
			<-release
			return nil
		})
	}()
	<-held
	defer close(release)
	ctx, cancel := context.WithTimeout(t.Context(), 100*time.Millisecond)
	defer cancel()
	results, err := e.svc.Interrupt(ctx, "qm-1", false)
	if err != nil {
		t.Fatal(err)
	}
	wantResult(t, results[0], launcher.OutcomeRefused, "did not finish in time")
}

func TestCodexTUI(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	dir := e.session(t, "qm-1", "codex", state.ModeTUI, "")
	if err := e.store.Update("qm-1", func(m *state.Manifest) { m.Agents[0].ResumeID = "thread-fake-1" }); err != nil {
		t.Fatal(err)
	}
	wantResult(t, e.interrupt(t, "qm-1", false)[0], launcher.OutcomeRefused, "no app-server connection")

	server, err := fakecodex.Listen(filepath.Join(dir, codexnative.SocketName), fakecodex.Scenario{Hang: true})
	if err != nil {
		t.Fatal(err)
	}
	go server.Serve()
	t.Cleanup(server.Close)
	if err := os.WriteFile(filepath.Join(dir, codexnative.MarkerName), []byte("1\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	wantResult(t, e.interrupt(t, "qm-1", false)[0], launcher.OutcomeIdle, "")

	send := func(text string) {
		t.Helper()
		if err := codexnative.SendWithCheck(t.Context(), dir, "thread-fake-1", text, nil); err != nil {
			t.Fatal(err)
		}
	}
	// A turn its first message started: nothing was steered into it. The row's
	// turn ID is stale, so Codex names the running one.
	send("start")
	e.row(t, "qm-1", state.PaneState{State: "working", CodexTurnID: "turn-old"})
	wantResult(t, e.interrupt(t, "qm-1", false)[0], launcher.OutcomeInterrupted, "")
	if server.Active() {
		t.Error("the turn is still running")
	}
	if pane := e.pane(t, "qm-1"); pane.State != "idle" || pane.Activity != state.InterruptedActivity {
		t.Errorf("row = %q %q", pane.State, pane.Activity)
	}

	send("start again")
	send("and this too")
	e.row(t, "qm-1", state.PaneState{State: "working", CodexTurnID: "turn-2"})
	wantResult(t, e.interrupt(t, "qm-1", false)[0], launcher.OutcomeInterrupted, "may not have been read")
	// The next turn had nothing steered into it, and the next message works.
	send("carry on")
	wantResult(t, e.interrupt(t, "qm-1", false)[0], launcher.OutcomeInterrupted, "")
	if keys := e.tmux.pressed(); len(keys) != 0 {
		t.Errorf("keys = %q, want the app-server route only", keys)
	}
}

// servePi answers one interrupt request per connection with reply, or closes
// without a word when reply is "", as an extension that predates the request does.
func servePi(t *testing.T, dir, reply string) {
	t.Helper()
	listener, err := net.Listen("unix", filepath.Join(dir, state.PiSocketName))
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(filepath.Join(dir, state.PiSocketName), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = listener.Close() })
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			line, _ := bufio.NewReader(conn).ReadBytes('\n')
			var req struct {
				ID        string `json:"id"`
				Interrupt bool   `json:"interrupt"`
			}
			if json.Unmarshal(line, &req) == nil && req.Interrupt && reply != "" {
				_, _ = conn.Write([]byte(`{"id":"` + req.ID + `",` + reply + "}\n"))
			}
			_ = conn.Close()
		}
	}()
}

func TestPiTUI(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		serve   bool
		reply   string
		outcome string
		reason  string
	}{
		"stopped":         {true, `"status":"interrupted"`, launcher.OutcomeInterrupted, ""},
		"idle":            {true, `"status":"idle"`, launcher.OutcomeIdle, ""},
		"refused":         {true, `"status":"refused","reason":"Not now."`, launcher.OutcomeRefused, "Not now."},
		"older extension": {true, "", launcher.OutcomeRefused, "older Questmaster extension"},
		"no extension":    {false, "", launcher.OutcomeRefused, "not listening"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			e := newEnv(t)
			dir := e.session(t, "qm-1", "pi", state.ModeTUI, "")
			e.row(t, "qm-1", state.PaneState{State: "working"})
			if tc.serve {
				servePi(t, dir, tc.reply)
			}
			wantResult(t, e.interrupt(t, "qm-1", false)[0], tc.outcome, tc.reason)
			if keys := e.tmux.pressed(); len(keys) != 0 {
				t.Errorf("keys = %q, want none", keys)
			}
		})
	}
}
