//go:build linux || darwin

package codexnative

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/codexnative/fakecodex"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
)

// These tests drive the headless launcher against fakecodex, a scripted stand-in
// for the app-server (wire shapes from openai/codex rust-v0.172.0). No real Codex
// runs: the fake serves the socket in process, and the supervised "app-server"
// and "TUI" children are this test binary re-run (TestCodexLauncherHelper).

const headlessSession = "qm-1700000002"

type headlessFixture struct {
	t     *testing.T
	dir   string
	fakeP atomic.Pointer[fakecodex.Server]
	opts  Options

	store    *state.Store
	mu       sync.Mutex
	reports  []string
	thinking []string
	statuses []string
	cancel   context.CancelFunc
	done     chan error
}

func newHeadlessFixture(t *testing.T, sc fakecodex.Scenario, mode string) *headlessFixture {
	t.Helper()
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if err := store.Create(state.Manifest{
		SessionID: headlessSession,
		Agents:    []state.AgentManifest{{Name: "codex", Role: "agent", Mode: state.ModeHeadless}},
	}); err != nil {
		t.Fatal(err)
	}
	f := &headlessFixture{t: t, dir: runtimeFixture(t), store: store, done: make(chan error, 1)}
	launch := launcherFixture(f.dir, mode)
	f.opts = Options{
		Binary: "example-codex", RuntimeDir: f.dir, Config: []string{`model="example-model"`},
		In: strings.NewReader(""), Out: io.Discard, Err: io.Discard,
		Headless: true, SessionID: headlessSession, Store: store,
		Report: func(_ context.Context, text string) error {
			f.mu.Lock()
			defer f.mu.Unlock()
			f.reports = append(f.reports, text)
			return nil
		},
		RecordThinking: func(text string, _ time.Time) error {
			f.mu.Lock()
			defer f.mu.Unlock()
			f.thinking = append(f.thinking, text)
			return nil
		},
		RecordStatus: func(text string, _ time.Time) error {
			f.mu.Lock()
			defer f.mu.Unlock()
			f.statuses = append(f.statuses, text)
			return nil
		},
		command: func(binary string, args ...string) *exec.Cmd {
			if args[0] == "app-server" {
				fake, err := fakecodex.Listen(filepath.Join(f.dir, SocketName), sc)
				if err != nil {
					t.Error(err)
				} else {
					f.fakeP.Store(fake)
					go fake.Serve()
				}
			}
			return launch(binary, args...)
		},
	}
	t.Cleanup(func() {
		if f.cancel != nil {
			f.cancel()
			select {
			case <-f.done:
			case <-time.After(10 * time.Second):
			}
		}
		if fake := f.fakeP.Load(); fake != nil {
			fake.Close()
		}
	})
	return f
}

// run starts the launcher in the background.
func (f *headlessFixture) run() {
	f.t.Helper()
	ctx, cancel := context.WithTimeout(f.t.Context(), 30*time.Second)
	f.cancel = cancel
	go func() { f.done <- Run(ctx, f.opts) }()
}

// wait ends the launcher and returns what Run returned.
func (f *headlessFixture) wait() error {
	f.t.Helper()
	select {
	case err := <-f.done:
		f.done <- err // for the cleanup
		return err
	case <-time.After(15 * time.Second):
		f.t.Fatal("the launcher did not return")
		return nil
	}
}

func (f *headlessFixture) stop() error {
	// The stand-in app-server child writes server-stopped only once it handles
	// SIGTERM; a stop before it has started would kill it first.
	waitUntil(f.t, "the app-server child to start", func() bool { return fileExists(f.dir, "server-up") })
	f.cancel()
	return f.wait()
}

func (f *headlessFixture) agent() state.AgentManifest {
	f.t.Helper()
	m, err := f.store.Read(headlessSession)
	if err != nil {
		f.t.Fatal(err)
	}
	return m.Agents[0]
}

func (f *headlessFixture) reportTexts() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.reports...)
}

func (f *headlessFixture) thinkingTexts() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.thinking...)
}

func (f *headlessFixture) statusTexts() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.statuses...)
}

// running reports whether the launcher is still running.
func (f *headlessFixture) running() bool {
	select {
	case err := <-f.done:
		f.done <- err
		return false
	default:
		return true
	}
}

func (f *headlessFixture) waitFake(what string, cond func(*fakecodex.Server) bool) {
	f.t.Helper()
	waitUntil(f.t, what, func() bool { return f.fakeP.Load() != nil && cond(f.fakeP.Load()) })
}

// waitReady waits until the launcher serves control requests.
func (f *headlessFixture) waitReady() {
	f.t.Helper()
	// A launcher that stops the app-server child before the child handles SIGTERM
	// kills it before it writes server-stopped.
	waitUntil(f.t, "the app-server child to start", func() bool { return fileExists(f.dir, "server-up") })
	waitUntil(f.t, "the launcher's control socket", func() bool {
		fake := f.fakeP.Load()
		if fake == nil || len(fake.Find("turn/start"))+len(fake.Find("thread/start"))+len(fake.Find("thread/resume")) == 0 {
			return false
		}
		ctx, cancel := context.WithTimeout(f.t.Context(), 2*time.Second)
		defer cancel()
		// An unknown op is refused by the handler, which proves the control socket
		// serves without answering a question that may be open.
		resp, _ := launcher.Send(ctx, f.dir, "ready?")
		return resp.Error != ""
	})
}

// waitLog waits until the launcher has logged text. The launcher logs a turn once
// it has taken it into account, which the fake cannot tell a test.
func (f *headlessFixture) waitLog(text string) {
	f.t.Helper()
	waitUntil(f.t, "the launcher to log "+text, func() bool {
		data, err := os.ReadFile(filepath.Join(f.dir, HeadlessLogName))
		return err == nil && strings.Contains(string(data), text)
	})
}

// waitLogCount waits until the launcher has logged text at least n times.
func (f *headlessFixture) waitLogCount(text string, n int) {
	f.t.Helper()
	waitUntil(f.t, fmt.Sprintf("the launcher to log %q %d times", text, n), func() bool {
		data, err := os.ReadFile(filepath.Join(f.dir, HeadlessLogName))
		return err == nil && strings.Count(string(data), text) >= n
	})
}

func waitUntil(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		if cond() {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for %s", what)
}

func params(t *testing.T, r fakecodex.Record) map[string]any {
	t.Helper()
	var out map[string]any
	if err := json.Unmarshal(r.Params, &out); err != nil {
		t.Fatalf("decode %s: %v", r.Params, err)
	}
	return out
}

func fileExists(dir, name string) bool {
	_, err := os.Stat(filepath.Join(dir, name))
	return err == nil
}

func TestHeadlessStartsThreadAndSendsThePrompt(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{ThreadID: "thread-abc", Model: "gpt-example", Effort: "high"}, "idle-server")
	f.opts.Prompt = "check the build"
	f.run()
	f.waitFake("the first turn", func(s *fakecodex.Server) bool { return len(s.Find("turn/start")) == 1 })

	// The launcher is the only client, and it declares what it can and cannot do.
	init := params(t, f.fakeP.Load().Find("initialize")[0])
	capabilities := init["capabilities"].(map[string]any)
	if capabilities["experimentalApi"] != true {
		t.Errorf("capabilities = %v", capabilities)
	}
	if _, claimed := capabilities["requiredHumanApproval"]; claimed {
		t.Error("the launcher claimed the human-approval capability")
	}
	optOut, _ := json.Marshal(capabilities["optOutNotificationMethods"])
	for _, delta := range []string{"item/agentMessage/delta", "item/commandExecution/outputDelta", "item/reasoning/textDelta"} {
		if !strings.Contains(string(optOut), delta) {
			t.Errorf("delta %s not opted out: %s", delta, optOut)
		}
	}
	// Summary deltas are read: a completed item may carry its summary only in them.
	if strings.Contains(string(optOut), "item/reasoning/summaryTextDelta") {
		t.Errorf("summary deltas are opted out: %s", optOut)
	}
	if len(f.fakeP.Load().Find("initialized")) != 1 {
		t.Error("no initialized notification")
	}
	cwd, _ := os.Getwd()
	if got := params(t, f.fakeP.Load().Find("thread/start")[0]); got["cwd"] != cwd {
		t.Errorf("thread/start = %v, want cwd %s", got, cwd)
	}
	turn := params(t, f.fakeP.Load().Find("turn/start")[0])
	input, _ := json.Marshal(turn["input"])
	if turn["threadId"] != "thread-abc" || string(input) != `[{"text":"check the build","type":"text"}]` {
		t.Errorf("turn/start = %v", turn)
	}

	// No TUI, and what Codex reported is recorded.
	if fileExists(f.dir, "tui.json") {
		t.Error("a headless worker started a TUI")
	}
	waitUntil(t, "the manifest to record the thread", func() bool { return f.agent().ResumeID == "thread-abc" })
	agent := f.agent()
	if agent.ActualModel != "gpt-example" || agent.ActualReasoningEffort != "high" || agent.Mode != state.ModeHeadless {
		t.Errorf("agent = %+v", agent)
	}
	if m, _ := f.store.Read(headlessSession); m.ExtraString("codex_thread_id") != "thread-abc" {
		t.Errorf("codex_thread_id = %q", m.ExtraString("codex_thread_id"))
	}
	if err := f.stop(); err != nil && err != context.Canceled {
		t.Fatalf("Run: %v", err)
	}
	if !fileExists(f.dir, "server-stopped") {
		t.Error("the app-server was not stopped")
	}
	if fileExists(f.dir, launcher.SocketName) {
		t.Error("the control socket was left behind")
	}
}

func TestHeadlessRecordsNoEffortWhenCodexReportsNone(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Model: "gpt-example"}, "idle-server")
	f.run()
	waitUntil(t, "the model", func() bool { return f.agent().ActualModel == "gpt-example" })
	if got := f.agent().ActualReasoningEffort; got != "" {
		t.Errorf("effort = %q, want none", got)
	}
}

func TestHeadlessResumesTheRecordedThread(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{}, "idle-server")
	f.opts.ResumeID = "thread-old"
	f.opts.Prompt = "carry on"
	f.run()
	f.waitFake("the turn", func(s *fakecodex.Server) bool { return len(s.Find("turn/start")) == 1 })
	if len(f.fakeP.Load().Find("thread/start")) != 0 {
		t.Error("a resumed worker started a new thread")
	}
	resume := params(t, f.fakeP.Load().Find("thread/resume")[0])
	if resume["threadId"] != "thread-old" || resume["excludeTurns"] != true {
		t.Errorf("thread/resume = %v", resume)
	}
	if got := params(t, f.fakeP.Load().Find("turn/start")[0])["threadId"]; got != "thread-old" {
		t.Errorf("turn on thread %v", got)
	}
}

func TestHeadlessStartsANewThreadWhenTheOldOneHasNoRollout(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{ThreadID: "thread-new", ResumeError: "no rollout found for thread id thread-old"}, "idle-server")
	f.opts.ResumeID = "thread-old"
	f.run()
	waitUntil(t, "the new thread", func() bool { return f.agent().ResumeID == "thread-new" })
	if len(f.fakeP.Load().Find("thread/start")) != 1 {
		t.Error("no new thread was started")
	}
}

func TestHeadlessFailsLoudlyWhenResumeIsRefused(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{ResumeError: "the rollout is corrupt"}, "idle-server")
	f.opts.ResumeID = "thread-old"
	f.run()
	err := f.wait()
	if err == nil || !strings.Contains(err.Error(), "resume the Codex thread") || !strings.Contains(err.Error(), "the rollout is corrupt") {
		t.Fatalf("Run = %v", err)
	}
	if len(f.fakeP.Load().Find("thread/start")) != 0 {
		t.Error("a refused resume started a different thread")
	}
}

func TestHeadlessRecordsReasoningSummariesAsThinking(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Reasoning: []string{"**Planning**", "  ", "Read the failing test first."}}, "idle-server")
	f.opts.Prompt = "fix it"
	f.run()
	waitUntil(t, "a thinking entry", func() bool { return len(f.thinkingTexts()) == 1 })
	if got := f.thinkingTexts()[0]; got != "**Planning**\n\nRead the failing test first." {
		t.Errorf("thinking = %q", got)
	}
}

// The feed keeps 1500 characters of a thought, and the launcher's recorder scans
// what it is given for credentials: a long summary is cut first, so the scan reads
// no more than the feed can keep.
func TestHeadlessCutsALongReasoningSummaryBeforeRecordingIt(t *testing.T) {
	t.Parallel()
	long := strings.Repeat("word ", 100<<10/5) // 100 KiB
	f := newHeadlessFixture(t, fakecodex.Scenario{Reasoning: []string{long}}, "idle-server")
	f.opts.Prompt = "fix it"
	f.run()
	waitUntil(t, "a thinking entry", func() bool { return len(f.thinkingTexts()) == 1 })
	if got := len(f.thinkingTexts()[0]); got != maxThinkingBytes {
		t.Errorf("recorded %d bytes of a %d-byte summary, want it cut to %d", got, len(strings.TrimSpace(long)), maxThinkingBytes)
	}
}

func TestHeadlessIgnoresReasoningWithoutASummary(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Reasoning: []string{" "}}, "idle-server")
	f.opts.Prompt = "fix it"
	f.run()
	// The reasoning item comes before the turn's end, so by then it has been seen.
	f.waitLog("turn turn-1 completed")
	if got := f.thinkingTexts(); len(got) != 0 {
		t.Errorf("thinking = %q", got)
	}
}

func TestHeadlessRecordsASummaryStreamedAsDeltasWhenTheItemHasNone(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{ReasoningDeltas: [][]string{{"**Plan", "ning**"}, {"Read the", " failing test."}}}, "idle-server")
	f.opts.Prompt = "fix it"
	f.run()
	waitUntil(t, "a thinking entry", func() bool { return len(f.thinkingTexts()) == 1 })
	if got := f.thinkingTexts()[0]; got != "**Planning**\n\nRead the failing test." {
		t.Errorf("thinking = %q", got)
	}
}

// The completed item's own summary is what Codex settled on, so it wins over the deltas.
func TestHeadlessRecordsTheCompletedSummaryNotItsDeltas(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Reasoning: []string{"Final summary."}, ReasoningDeltas: [][]string{{"Streamed ", "text."}}}, "idle-server")
	f.opts.Prompt = "fix it"
	f.run()
	waitUntil(t, "a thinking entry", func() bool { return len(f.thinkingTexts()) == 1 })
	if got := f.thinkingTexts(); !slices.Equal(got, []string{"Final summary."}) {
		t.Errorf("thinking = %q", got)
	}
}

func TestHeadlessExitsWhenTheAppServerExits(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{}, "idle-server")
	f.run()
	f.waitReady()
	if err := os.WriteFile(filepath.Join(f.dir, "server-exit"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := f.wait(); err == nil || !strings.Contains(err.Error(), "Codex app-server exited") {
		t.Fatalf("Run = %v", err)
	}
}

func TestHeadlessExitsWhenTheServerStaysUnreachable(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{}, "idle-server")
	f.opts.reconnectDelays = []time.Duration{10 * time.Millisecond, 10 * time.Millisecond}
	f.run()
	f.waitReady()
	f.fakeP.Load().Close()
	if err := f.wait(); err == nil || !strings.Contains(err.Error(), "lost the Codex app-server") {
		t.Fatalf("Run = %v", err)
	}
}

func TestHeadlessCoexistsWithTheMessagingRelay(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{ThreadID: "thread-msg", Hang: true}, "idle-server")
	f.run()
	f.waitReady()
	// A master's message takes the same path it does for a TUI worker: a socket
	// frame to the session-owned app-server.
	if err := SendWithCheck(t.Context(), f.dir, "thread-msg", "please also run vet", nil); err != nil {
		t.Fatalf("Send: %v", err)
	}
	f.waitFake("the relayed turn", func(s *fakecodex.Server) bool { return len(s.Find("turn/start")) == 1 && s.Active() })
	// The launcher sees the turn the relay started, so a jump knows what to interrupt.
	f.waitLog("turn turn-1 started")
	reply, err := launcher.Send(t.Context(), f.dir, launcher.OpTUI)
	if err != nil || reply.Mode != state.ModeTUI {
		t.Fatalf("tui = %+v, %v", reply, err)
	}
	if len(f.fakeP.Load().Find("turn/interrupt")) != 1 {
		t.Errorf("the turn the relay started was not interrupted: %v", f.fakeP.Load().Find("turn/interrupt"))
	}
}

func TestHeadlessSwitchToTUI(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{ThreadID: "thread-sw", Hang: true}, "idle-server")
	f.opts.Prompt = "long job"
	f.run()
	f.waitFake("a running turn", func(s *fakecodex.Server) bool { return s.Active() })
	f.waitReady()

	reply, err := launcher.Send(t.Context(), f.dir, launcher.OpTUI)
	if err != nil || !reply.OK || reply.Mode != state.ModeTUI {
		t.Fatalf("tui = %+v, %v", reply, err)
	}
	// The turn in flight was interrupted, on the right thread and turn.
	interrupts := f.fakeP.Load().Find("turn/interrupt")
	if len(interrupts) != 1 {
		t.Fatalf("interrupts = %v", interrupts)
	}
	if got := params(t, interrupts[0]); got["threadId"] != "thread-sw" || got["turnId"] != "turn-1" {
		t.Errorf("interrupt = %v", got)
	}
	if f.fakeP.Load().Active() {
		t.Error("the turn still runs")
	}
	// The mode is recorded before the reply, and the launcher let go of the thread.
	if f.agent().Mode != state.ModeTUI {
		t.Errorf("mode = %q", f.agent().Mode)
	}
	waitUntil(t, "the launcher to leave the thread", func() bool { return f.fakeP.Load().Subscribers() == 0 })

	// The TUI is the same Codex binary attached to the same app-server and thread.
	tuiArgs, _ := f.tuiFile()
	args := strings.Join(tuiArgs, " ")
	for _, want := range []string{"--remote unix://" + filepath.Join(f.dir, SocketName), "resume thread-sw", `model="example-model"`} {
		if !strings.Contains(args, want) {
			t.Errorf("TUI args %q lack %q", args, want)
		}
	}
	if strings.Contains(args, "long job") {
		t.Errorf("the TUI was handed the prompt again: %q", args)
	}
	// The control socket is gone: a TUI worker is told apart by the manifest.
	waitUntil(t, "the control socket to go", func() bool { return !fileExists(f.dir, launcher.SocketName) })
	if answered, err := launcher.Answer(t.Context(), f.dir, "x"); err != nil || answered {
		t.Errorf("Answer after the switch = %v, %v", answered, err)
	}
	if err := f.stop(); err != nil && err != context.Canceled {
		t.Fatalf("Run: %v", err)
	}
	if !fileExists(f.dir, "server-stopped") {
		t.Error("the app-server was not stopped with the TUI")
	}
}

func TestHeadlessSwitchWhileIdleInterruptsNothing(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{ThreadID: "thread-idle"}, "idle-server")
	f.opts.Prompt = "quick job"
	f.run()
	f.waitLog("turn turn-1 completed")
	f.waitReady()
	if _, err := launcher.Send(t.Context(), f.dir, launcher.OpTUI); err != nil {
		t.Fatal(err)
	}
	if got := f.fakeP.Load().Find("turn/interrupt"); len(got) != 0 {
		t.Errorf("interrupted an idle thread: %v", got)
	}
}

// A pane that closes while a turn runs loses that work, and the empty pane shows
// nothing of it, so the launcher says so once. An idle worker's close says
// nothing.
func TestHeadlessClosingMidTurnReportsIt(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		scenario fakecodex.Scenario
		want     int32
	}{
		"mid-turn": {fakecodex.Scenario{ThreadID: "thread-close", Hang: true}, 1},
		"idle":     {fakecodex.Scenario{ThreadID: "thread-close-idle"}, 0},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			f := newHeadlessFixture(t, tc.scenario, "idle-server")
			var told atomic.Int32
			f.opts.ClosedMidTurn = func() { told.Add(1) }
			f.opts.Prompt = "a job"
			f.run()
			if tc.want == 1 {
				f.waitLog("turn turn-1 started")
			} else {
				f.waitLog("turn turn-1 completed")
			}
			f.waitReady()
			f.stop()
			if got := told.Load(); got != tc.want {
				t.Fatalf("ClosedMidTurn called %d times, want %d", got, tc.want)
			}
		})
	}
}

func TestHeadlessSwitchBeforeAnyTurnStartsAFreshTUI(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{ThreadID: "thread-empty"}, "idle-server")
	f.run()
	f.waitReady()
	if _, err := launcher.Send(t.Context(), f.dir, launcher.OpTUI); err != nil {
		t.Fatal(err)
	}
	// A thread that never ran a turn has no rollout to resume; the TUI starts its
	// own, and the recorded id of the unused one is dropped.
	if args := f.tuiArgs(); len(args) != 0 {
		t.Errorf("the TUI was started with %q, want a fresh one", args)
	}
	f.expectThreadRecorded("")
}

// tuiFile waits for the TUI stand-in's tui.json and returns its arguments and raw
// bytes. The stand-in may have created the file and not yet written it, so the wait
// is for a file that parses, not only one that exists.
func (f *headlessFixture) tuiFile() ([]string, []byte) {
	f.t.Helper()
	var tui struct{ Args []string }
	var data []byte
	waitUntil(f.t, "the TUI", func() bool {
		var err error
		data, err = os.ReadFile(filepath.Join(f.dir, "tui.json"))
		return err == nil && json.Unmarshal(data, &tui) == nil
	})
	return tui.Args, data
}

// tuiArgs are the arguments the TUI stand-in got after its --remote flag.
func (f *headlessFixture) tuiArgs() []string {
	f.t.Helper()
	args, _ := f.tuiFile()
	for i, arg := range args {
		if arg == "--remote" && i+1 < len(args) {
			return args[i+2:]
		}
	}
	f.t.Fatalf("the TUI got no --remote flag: %q", args)
	return nil
}

// expectThreadRecorded checks the thread id the manifest holds for the worker.
func (f *headlessFixture) expectThreadRecorded(want string) {
	f.t.Helper()
	m, err := f.store.Read(headlessSession)
	if err != nil {
		f.t.Fatal(err)
	}
	if got := m.Agents[0].ResumeID; got != want {
		f.t.Errorf("resume id = %q, want %q", got, want)
	}
	if got := m.ExtraString("codex_thread_id"); got != want {
		f.t.Errorf("codex_thread_id = %q, want %q", got, want)
	}
}

func (f *headlessFixture) jump() {
	f.t.Helper()
	ctx, cancel := context.WithTimeout(f.t.Context(), 15*time.Second)
	defer cancel()
	reply, err := launcher.Send(ctx, f.dir, launcher.OpTUI)
	if err != nil || !reply.OK || reply.Mode != state.ModeTUI {
		f.t.Fatalf("tui = %+v, %v", reply, err)
	}
	if f.agent().Mode != state.ModeTUI {
		f.t.Errorf("mode = %q", f.agent().Mode)
	}
}

func (f *headlessFixture) expectNoCalls(methods ...string) {
	f.t.Helper()
	for _, method := range methods {
		if got := f.fakeP.Load().Find(method); len(got) != 0 {
			f.t.Errorf("%s was called: %v", method, got)
		}
	}
}

// A jump must never lose the assignment. The tests below jump at each point
// startup can be at; the first prompt reaches Codex exactly once, either through
// the launcher (and the TUI resumes the thread) or as the TUI's own initial prompt.

func TestHeadlessJumpBeforeTheThreadStartsHandsTheTUIThePrompt(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		resumeID string
		want     []string
	}{
		"a new worker":       {"", []string{"--", "first job"}},
		"a continued worker": {"thread-old", []string{"resume", "thread-old", "--", "first job"}},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			f := newHeadlessFixture(t, fakecodex.Scenario{Delay: map[string]int{"initialize": 400}}, "idle-server")
			f.opts.Prompt, f.opts.ResumeID = "first job", tc.resumeID
			f.run()
			f.waitFake("initialize", func(s *fakecodex.Server) bool { return len(s.Find("initialize")) == 1 })
			f.jump()
			if got := f.tuiArgs(); !slices.Equal(got, tc.want) {
				t.Errorf("TUI args = %q, want %q", got, tc.want)
			}
			// Startup stopped before it opened a thread or sent a turn.
			f.expectNoCalls("thread/start", "thread/resume", "turn/start")
			f.expectThreadRecorded("")
		})
	}
}

func TestHeadlessJumpAfterTheThreadStartsBeforeItsFirstTurn(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		slow, resumeID string
		prompt         string
		want           []string
		wantRecorded   string
	}{
		// A new thread has no rollout to resume: the TUI starts its own with the prompt.
		"a new thread":         {"thread/start", "", "first job", []string{"--", "first job"}, ""},
		"a new thread, no job": {"thread/start", "", "", nil, ""},
		// A resumed thread has history: the TUI resumes it and still carries the prompt.
		"a resumed thread": {"thread/resume", "thread-old", "first job", []string{"resume", "thread-old", "--", "first job"}, "thread-old"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			f := newHeadlessFixture(t, fakecodex.Scenario{Delay: map[string]int{tc.slow: 400}}, "idle-server")
			f.opts.Prompt, f.opts.ResumeID = tc.prompt, tc.resumeID
			f.run()
			f.waitFake(tc.slow, func(s *fakecodex.Server) bool { return len(s.Find(tc.slow)) == 1 })
			f.jump()
			if got := f.tuiArgs(); !slices.Equal(got, tc.want) {
				t.Errorf("TUI args = %q, want %q", got, tc.want)
			}
			f.expectNoCalls("turn/start")
			f.expectThreadRecorded(tc.wantRecorded)
		})
	}
}

func TestHeadlessJumpWhileTheFirstPromptIsBeingAccepted(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{ThreadID: "thread-busy", Delay: map[string]int{"turn/start": 400}}, "idle-server")
	f.opts.Prompt = "first job"
	f.run()
	f.waitFake("the first turn", func(s *fakecodex.Server) bool { return len(s.Find("turn/start")) == 1 })
	f.jump()
	// The prompt is Codex's now: the TUI resumes the thread and is not handed it again.
	if got, want := f.tuiArgs(), []string{"resume", "thread-busy"}; !slices.Equal(got, want) {
		t.Errorf("TUI args = %q, want %q", got, want)
	}
	if got := len(f.fakeP.Load().Find("turn/start")); got != 1 {
		t.Errorf("turn/start calls = %d, want the prompt sent once", got)
	}
	f.expectThreadRecorded("thread-busy")
}

func TestHeadlessTUIPlan(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		h          *headless
		want       []string
		wantResume bool
	}{
		"nothing happened yet": {&headless{opts: Options{Prompt: "job"}}, []string{"--", "job"}, false},
		"nothing yet, continued": {
			&headless{opts: Options{Prompt: "job", ResumeID: "old"}}, []string{"resume", "old", "--", "job"}, true,
		},
		"thread opened, no turn, prompt unsent": {
			&headless{opts: Options{Prompt: "job"}, threadID: "t"}, []string{"--", "job"}, false,
		},
		"thread opened, nothing to send": {&headless{threadID: "t"}, nil, false},
		"prompt accepted": {
			&headless{opts: Options{Prompt: "job"}, threadID: "t", stored: true, promptSent: true}, []string{"resume", "t"}, true,
		},
		"resumed thread, prompt unsent": {
			&headless{opts: Options{Prompt: "job"}, threadID: "t", stored: true}, []string{"resume", "t", "--", "job"}, true,
		},
		"a turn ran": {&headless{threadID: "t", stored: true}, []string{"resume", "t"}, true},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			got, resume := tc.h.tuiPlan()
			if !slices.Equal(got, tc.want) || resume != tc.wantResume {
				t.Errorf("tuiPlan = %q, %v; want %q, %v", got, resume, tc.want, tc.wantResume)
			}
		})
	}
}

func TestHeadlessResumedThreadIsResumedByTheTUI(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{}, "idle-server")
	f.opts.ResumeID = "thread-old"
	f.run()
	f.waitReady()
	if _, err := launcher.Send(t.Context(), f.dir, launcher.OpTUI); err != nil {
		t.Fatal(err)
	}
	_, data := f.tuiFile()
	if !strings.Contains(string(data), `"resume","thread-old"`) {
		t.Errorf("TUI = %s", data)
	}
}

func TestHeadlessTUIExitStopsTheServer(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{}, "idle-server-tui-exits")
	f.opts.ResumeID = "thread-old"
	f.run()
	f.waitReady()
	if _, err := launcher.Send(t.Context(), f.dir, launcher.OpTUI); err != nil {
		t.Fatal(err)
	}
	if err := f.wait(); err != nil {
		t.Fatalf("Run = %v", err)
	}
	if !fileExists(f.dir, "server-stopped") {
		t.Error("the app-server was left running after the TUI exited")
	}
}

func TestHeadlessRefusesASecondLauncher(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{}, "idle-server")
	f.run()
	f.waitReady()
	second := f.opts
	second.command = func(string, ...string) *exec.Cmd {
		t.Error("a second launcher reached Codex")
		return nil
	}
	second.lockWait = 300 * time.Millisecond
	if err := Run(t.Context(), second); err == nil || !strings.Contains(err.Error(), "another launcher is still running") {
		t.Fatalf("second Run = %v", err)
	}
	if answered, err := launcher.Answer(t.Context(), f.dir, "still there"); err != nil || answered {
		t.Errorf("the first launcher was disturbed: %v, %v", answered, err)
	}
}

// The app-server alone decides how long the worker lives, so a connection it drops
// is replaced and the thread joined again; the turn in flight and the server go on.

func TestHeadlessReplacesADroppedConnection(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{ThreadID: "thread-abc", Hang: true}, "idle-server")
	f.opts.Prompt = "keep working"
	f.opts.reconnectDelays = []time.Duration{10 * time.Millisecond}
	f.run()
	f.waitLog("turn turn-1 started")
	fake := f.fakeP.Load()
	fake.DropConnections()
	f.waitLog("reconnected to the Codex app-server")

	// The thread was joined again on a new connection; nothing was started afresh.
	resumes := fake.Find("thread/resume")
	if len(resumes) != 1 {
		t.Fatalf("thread/resume calls = %v", resumes)
	}
	if got := params(t, resumes[0]); got["threadId"] != "thread-abc" || got["excludeTurns"] != true {
		t.Errorf("thread/resume = %v", got)
	}
	if first := fake.Find("initialize"); len(first) != 2 || first[0].Conn == first[1].Conn {
		t.Errorf("initialize calls = %v", first)
	}
	f.expectNoCalls("turn/interrupt")
	if len(fake.Find("thread/start")) != 1 || len(fake.Find("turn/start")) != 1 {
		t.Errorf("the thread or the first turn was started again: %v", fake.Records())
	}
	if !fake.Active() {
		t.Error("the turn in flight was lost")
	}
	if fileExists(f.dir, "server-stopped") || !f.running() {
		t.Error("the launcher or the app-server went down with the connection")
	}

	// The new connection carries the worker: a jump resumes the thread.
	f.jump()
	if got := f.tuiArgs(); !slices.Equal(got, []string{"resume", "thread-abc"}) {
		t.Errorf("TUI arguments = %q", got)
	}
}

func TestHeadlessReconnectKeepsAnOpenQuestionAnswerable(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Ask: []fakecodex.Ask{ask("item/tool/requestUserInput", userInputAsk)}}, "idle-server")
	f.opts.Prompt = "deploy"
	f.opts.reconnectDelays = []time.Duration{10 * time.Millisecond}
	f.run()
	f.waitReports(1)

	f.fakeP.Load().DropConnections()
	f.waitLog("reconnected to the Codex app-server")
	// Codex asks the new subscriber again; the master hears the question once more.
	if got := f.waitReports(2); got[0] != got[1] {
		t.Errorf("reports differ:\n%s\n---\n%s", got[0], got[1])
	}
	if answered, err := f.answer("Staging"); err != nil || !answered {
		t.Fatalf("answer = %v, %v", answered, err)
	}
	f.reply("item/tool/requestUserInput") // the fake records an answer a moment after the launcher sent it
	var conns []int
	for _, r := range f.records() {
		if r.Asked == "item/tool/requestUserInput" {
			conns = append(conns, r.Conn)
		}
	}
	if len(conns) != 1 || conns[0] != 2 {
		t.Errorf("the answer went to connections %v, want the new one (2)", conns)
	}
	waitUntil(t, "the turn to end", func() bool { return !f.turnActive() })
}

func TestHeadlessStopsReplacingAConnectionThatKeepsDropping(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Hang: true}, "idle-server")
	f.opts.Prompt = "keep working"
	f.opts.reconnectDelays = []time.Duration{5 * time.Millisecond}
	f.run()
	f.waitLog("turn turn-1 started") // a drop during startup ends the worker instead
	for i := 1; i <= maxDrops+1; i++ {
		// The connection to drop is the one that has joined the thread: the first
		// by now, each later one once the launcher has logged joining it, and the
		// one before it has gone from the fake.
		f.waitLogCount("reconnected to the Codex app-server", i-1)
		f.waitFake("only the newest connection", func(s *fakecodex.Server) bool { return s.Subscribers() == 1 })
		f.fakeP.Load().DropConnections()
	}
	if err := f.wait(); err == nil || !strings.Contains(err.Error(), "dropped") {
		t.Fatalf("Run = %v", err)
	}
}

func TestHeadlessRecordsAFailedTurnInTheFeed(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{FailTurn: "usage limit reached"}, "idle-server")
	f.opts.Prompt = "go"
	f.run()
	waitUntil(t, "the failure in the feed", func() bool { return len(f.statusTexts()) > 0 })
	f.waitLog("turn turn-1 completed (failed)")
	if got := f.statusTexts(); !slices.Equal(got, []string{"The turn failed: usage limit reached"}) {
		t.Errorf("status entries = %q", got)
	}
	// A worker whose turn failed is still a worker: the app-server decides how long it lives.
	if !f.running() {
		t.Error("a failed turn ended the launcher")
	}
}

func TestHeadlessRefusesAJumpDuringAFailingStartup(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{ResumeError: "the thread is corrupt", Delay: map[string]int{"thread/resume": 400}}, "idle-server")
	f.opts.ResumeID = "thread-old"
	f.run()
	f.waitFake("thread/resume", func(s *fakecodex.Server) bool { return len(s.Find("thread/resume")) == 1 })

	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
	defer cancel()
	reply, err := launcher.Send(ctx, f.dir, launcher.OpTUI)
	if err == nil && reply.Error == "" {
		t.Fatalf("the jump was accepted during a failing startup: %+v", reply)
	}
	if text := fmt.Sprint(reply.Error, err); !strings.Contains(text, "failed to start") {
		t.Errorf("jump refusal = %q", text)
	}
	if f.agent().Mode != state.ModeHeadless {
		t.Errorf("mode = %q, want it left headless", f.agent().Mode)
	}
	if err := f.wait(); err == nil || !strings.Contains(err.Error(), "resume the Codex thread") {
		t.Fatalf("Run = %v", err)
	}
	if fileExists(f.dir, "tui.json") {
		t.Error("a TUI started for a worker that failed to start")
	}
}

func TestHeadlessLauncherWaitsForAPreviousOneToLetGo(t *testing.T) {
	t.Parallel()
	dir := runtimeFixture(t)
	release, err := launcher.Lock(t.Context(), dir, 0)
	if err != nil {
		t.Fatal(err)
	}
	// A Continue right after a stop: the old launcher is still stopping its server.
	time.AfterFunc(300*time.Millisecond, release)
	mine, err := lockRuntimeDir(t.Context(), Options{Headless: true, RuntimeDir: dir, lockWait: 5 * time.Second})
	if err != nil {
		t.Fatalf("lock after the previous launcher let go: %v", err)
	}
	// A TUI worker's supervisor is refused at once, even for a held lock.
	if _, err := lockRuntimeDir(t.Context(), Options{RuntimeDir: dir}); err == nil || !strings.Contains(err.Error(), "supervisor is already running") {
		t.Errorf("TUI supervisor lock = %v", err)
	}
	mine()
}

// A headless worker's role text and project note ride on the app-server's own
// configuration (developer_instructions), not on the thread requests, which carry
// only a cwd and so cannot override them. The TUI a jump starts is given the same
// settings.
func TestHeadlessServerAndTUIGetTheSessionConfig(t *testing.T) {
	t.Parallel()
	const instructions = `developer_instructions="Worker text.\n\n<project-instructions>\nUse \"make check\".\n</project-instructions>"`
	for _, resuming := range []bool{false, true} {
		name := "new thread"
		if resuming {
			name = "resumed thread"
		}
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			f := newHeadlessFixture(t, fakecodex.Scenario{ThreadID: "thread-cfg"}, "idle-server")
			f.opts.Config = []string{`model="example-model"`, instructions}
			f.opts.Prompt = "check the build"
			if resuming {
				f.opts.ResumeID = "thread-cfg"
			}
			f.run()
			f.waitReady()

			var serverArgs []string
			data, err := os.ReadFile(filepath.Join(f.dir, "server.json"))
			if err != nil {
				t.Fatal(err)
			}
			if err := json.Unmarshal(data, &serverArgs); err != nil {
				t.Fatal(err)
			}
			if !slices.Contains(serverArgs, instructions) || serverArgs[slices.Index(serverArgs, instructions)-1] != "-c" {
				t.Errorf("the app-server was not given -c %s: %q", instructions, serverArgs)
			}
			request := "thread/start"
			if resuming {
				request = "thread/resume"
			}
			sent := params(t, f.fakeP.Load().Find(request)[0])
			for key := range sent {
				switch key {
				case "threadId", "cwd", "excludeTurns":
				default:
					t.Errorf("%s sets %q, which could override the server's configuration: %v", request, key, sent)
				}
			}

			if _, err := launcher.Send(t.Context(), f.dir, launcher.OpTUI); err != nil {
				t.Fatal(err)
			}
			tuiArgs, _ := f.tuiFile()
			if i := slices.Index(tuiArgs, instructions); i < 1 || tuiArgs[i-1] != "-c" {
				t.Errorf("the TUI was not given -c %s: %q", instructions, tuiArgs)
			}
		})
	}
}
