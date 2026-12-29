//go:build linux || darwin

package claudeheadless

import (
	"bufio"
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/conversation"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/state/statetest"
)

// The fake Claude is this test binary re-run with fakeEnv set. It speaks enough
// stream-json for the launcher: an init event and a result per user turn, a
// control_response per control request, and an exit when stdin closes.
const (
	fakeEnv    = "QM_FAKE_CLAUDE"
	fakeLogEnv = "QM_FAKE_LOG"
	// fakeLoseEnv makes the fake write a turn's prompt only to a queue-operation
	// entry, as Claude does when an interrupt lands before it records the turn.
	fakeLoseEnv = "QM_FAKE_LOSE_PROMPT"
	// fakeManifestEnv names the manifest file the fake reads to log the mode the
	// worker had when its stdin closed.
	fakeManifestEnv = "QM_FAKE_MANIFEST"
	fakeSession     = "11111111-2222-3333-4444-555555555555"
	fakeModelName   = "claude-test-model"
)

// Lines recorded from claude 2.1.334 (testdata/*.jsonl, one event each), with
// Claude's own field order: its result event does not lead with its type. The
// fake Claude writes them verbatim.
var (
	//go:embed testdata/result-success.jsonl
	resultSuccess string
	//go:embed testdata/result-api-error.jsonl
	resultAPIError string
	//go:embed testdata/result-interrupted.jsonl
	resultInterrupted string
	//go:embed testdata/state-running.jsonl
	stateRunning string
	//go:embed testdata/state-idle.jsonl
	stateIdle string
)

func TestMain(m *testing.M) {
	if mode := os.Getenv(fakeEnv); mode != "" {
		os.Exit(fakeClaude(mode))
	}
	os.Exit(m.Run())
}

// fakeClaude modes:
//
//	idle   answer each turn, exit on stdin EOF
//	busy   start a turn and never finish it; acknowledge interrupts, ending the
//	       turn with an interrupted result
//	once   answer the first turn, then exit 0
//	fail   print to stderr and exit 3
//	deaf   ignore stdin, SIGTERM and EOF
//	mute   never read stdin (no turn, no init); SIGTERM ends it
//	perm   a turn raises one 300 KiB Write request and one small Bash request,
//	       and ends once both are answered
//	queue  a turn that never ends on its own, with a message queued behind it, as
//	       a send to a busy worker leaves; reports session state changes. An
//	       interrupt ends the turn in flight and starts the queued one, and Claude
//	       is idle once none is left. Stdin closing mid-turn leaves it running.
//	fail   (above) exits 3; apierror ends its turn with a 401 result
//
// An interrupt cancels every open request, then ends the turn.
func fakeClaude(mode string) int {
	logf := func(format string, args ...any) {
		if path := os.Getenv(fakeLogEnv); path != "" {
			f, err := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
			if err == nil {
				fmt.Fprintf(f, format+"\n", args...)
				f.Close()
			}
		}
	}
	logf("args %s", strings.Join(os.Args[1:], " "))
	// The conversation's transcript, where Claude records the turns it takes.
	record := func(entry map[string]any) {
		dir := os.Getenv("CLAUDE_CONFIG_DIR")
		if dir == "" {
			return
		}
		id := fakeSession
		for i := 1; i+1 < len(os.Args); i++ {
			if os.Args[i] == "--session-id" || os.Args[i] == "--resume" {
				id = os.Args[i+1]
			}
		}
		project := filepath.Join(dir, "projects", "-fake-project")
		if err := os.MkdirAll(project, 0o700); err != nil {
			return
		}
		f, err := os.OpenFile(filepath.Join(project, id+".jsonl"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
		if err != nil {
			return
		}
		data, _ := json.Marshal(entry)
		f.Write(append(data, '\n'))
		f.Close()
	}
	recordPrompt := func(text string) {
		if os.Getenv(fakeLoseEnv) != "" {
			record(map[string]any{"type": "queue-operation", "operation": "enqueue", "content": text})
			return
		}
		record(map[string]any{"type": "user", "message": map[string]any{"role": "user", "content": text}})
	}
	recordInterrupt := func() {
		record(map[string]any{"type": "user", "message": map[string]any{"role": "user",
			"content": []map[string]any{{"type": "text", "text": "[Request interrupted by user]"}}}})
	}
	// Claude reports the conversation it was started with or asked to resume.
	sessionID := fakeSession
	for i := 1; i+1 < len(os.Args); i++ {
		if os.Args[i] == "--session-id" || os.Args[i] == "--resume" {
			sessionID = os.Args[i+1]
		}
	}
	for _, kv := range os.Environ() {
		if strings.HasPrefix(kv, "CLAUDECODE=") || strings.HasPrefix(kv, "CLAUDE_CODE_SIMPLE=") || strings.HasPrefix(kv, "CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS=") {
			logf("env %s", kv)
		}
	}
	switch mode {
	case "fail":
		fmt.Fprintln(os.Stderr, "boom: cannot start")
		return 3
	case "deaf":
		signal.Ignore(syscall.SIGTERM, syscall.SIGHUP)
		logf("deaf ready")
		time.Sleep(time.Hour)
		return 0
	case "mute":
		// Never reads stdin, so no turn starts and no init is written.
		logf("mute ready")
		time.Sleep(time.Hour)
		return 0
	}
	out := bufio.NewWriter(os.Stdout)
	emit := func(line string) {
		out.WriteString(line + "\n")
		out.Flush()
	}
	var pending []string
	// The field order is Claude's: type first, then request_id, then the request
	// with its subtype ahead of the (possibly huge) input.
	request := func(id, tool string, input any) {
		data, _ := json.Marshal(input)
		pending = append(pending, id)
		emit(fmt.Sprintf(`{"type":"control_request","request_id":%q,"request":{"subtype":"can_use_tool","tool_name":%q,"input":%s,"tool_use_id":"toolu_%s"}}`, id, tool, data, id))
	}
	// queue mode: whether a turn is in flight, and how many messages wait behind it.
	var turn bool
	var queued int
	// busy mode: a turn is in flight until an interrupt ends it.
	var busyTurn bool
	startTurn := func() {
		turn = true
		emit(fmt.Sprintf(`{"type":"system","subtype":"init","session_id":%q,"model":%q,"cwd":"/tmp","tools":["Bash"]}`, sessionID, fakeModelName))
		emit(`{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"working"}]}}`)
	}
	in := bufio.NewReaderSize(os.Stdin, 1<<20)
	for {
		line, err := in.ReadString('\n')
		if err != nil {
			if turn {
				// A tool still running: only a signal ends it.
				logf("stdin closed while busy")
				time.Sleep(time.Hour)
			}
			logf("stdin closed")
			if path := os.Getenv(fakeManifestEnv); path != "" {
				var m struct {
					Agents []struct {
						Mode string `json:"mode"`
					} `json:"agents"`
				}
				if data, err := os.ReadFile(path); err == nil && json.Unmarshal(data, &m) == nil && len(m.Agents) > 0 {
					logf("mode at stop %s", m.Agents[0].Mode)
				}
			}
			return 0
		}
		var msg struct {
			Type    string `json:"type"`
			Message struct {
				Content string `json:"content"`
			} `json:"message"`
			Request struct {
				Subtype string `json:"subtype"`
			} `json:"request"`
			Response struct {
				RequestID string `json:"request_id"`
			} `json:"response"`
			RequestID string `json:"request_id"`
		}
		_ = json.Unmarshal([]byte(line), &msg)
		switch msg.Type {
		case "user":
			logf("user %s", strings.TrimSpace(line))
			recordPrompt(msg.Message.Content)
			if mode == "queue" {
				if !turn {
					emit(strings.TrimSpace(stateRunning))
					startTurn()
					queued = 1 // a send that arrived mid-turn
				}
				continue
			}
			emit(fmt.Sprintf(`{"type":"system","subtype":"init","session_id":%q,"model":%q,"cwd":"/tmp","tools":["Bash"]}`, sessionID, fakeModelName))
			switch mode {
			case "busy":
				busyTurn = true
				emit(`{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"working"}]}}`)
				continue
			case "perm":
				request("req-big", "Write", map[string]any{"file_path": "/tmp/x", "content": strings.Repeat("x", 300<<10)})
				request("req-small", "Bash", map[string]any{"command": "true"})
				continue
			}
			emit(`{"type":"assistant","message":{"content":[{"type":"text","text":"ok"}]}}`)
			if mode == "apierror" {
				emit(strings.TrimSpace(resultAPIError))
				continue
			}
			emit(strings.TrimSpace(resultSuccess))
			if mode == "once" {
				return 0
			}
		case "control_response":
			logf("response %s", strings.TrimSpace(line))
			for i, id := range pending {
				if id == msg.Response.RequestID {
					pending = append(pending[:i], pending[i+1:]...)
					break
				}
			}
			if len(pending) == 0 && mode == "perm" {
				emit(strings.TrimSpace(resultSuccess))
			}
		case "control_request":
			logf("control %s", msg.Request.Subtype)
			for _, id := range pending {
				emit(fmt.Sprintf(`{"type":"control_cancel_request","request_id":%q}`, id))
			}
			if len(pending) > 0 {
				pending = nil
				emit(strings.TrimSpace(resultInterrupted))
			}
			emit(fmt.Sprintf(`{"type":"control_response","response":{"subtype":"success","request_id":%q}}`, msg.RequestID))
			if busyTurn {
				// An interrupt ends the turn in flight with an error result.
				busyTurn = false
				recordInterrupt()
				emit(strings.TrimSpace(resultInterrupted))
			}
			if mode == "queue" {
				if turn {
					recordInterrupt()
					emit(strings.TrimSpace(resultInterrupted))
					turn = false
				}
				if queued > 0 {
					queued--
					startTurn()
				} else {
					emit(strings.TrimSpace(stateIdle))
				}
			}
		}
	}
}

// harness sets up a manifest, a short runtime directory and Options that run the
// fake Claude in mode.
type harness struct {
	t     *testing.T
	store *state.Store
	dir   string
	log   string
	// configDir is the fake Claude's configuration directory, where it writes
	// its transcripts.
	configDir string
	opts      Options
}

const testSession = "qm-1700000001"

func newHarness(t *testing.T, mode string) *harness {
	t.Helper()
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	dir := statetest.ShortDir(t, "qm-hl-")
	if err := store.Create(state.Manifest{
		SessionID: testSession,
		Agents: []state.AgentManifest{{
			Name: "claude", Role: "agent", Mode: state.ModeHeadless,
			Model: "haiku", ReasoningEffort: "low",
		}},
	}); err != nil {
		t.Fatal(err)
	}
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	log := filepath.Join(t.TempDir(), "fake.log")
	configDir := t.TempDir()
	return &harness{t: t, store: store, dir: dir, log: log, configDir: configDir, opts: Options{
		Binary:     exe,
		RuntimeDir: dir,
		SessionID:  testSession,
		Store:      store,
		Args:       []string{"--model", "haiku", "--effort", "low"},
		Env:        append(os.Environ(), fakeEnv+"="+mode, fakeLogEnv+"="+log, fakeManifestEnv+"="+filepath.Join(store.Root(), testSession+".json"), "CLAUDECODE=1", "CLAUDE_CODE_SIMPLE=1", "CLAUDE_CONFIG_DIR="+configDir),
		newID:      func() string { return fakeSession },
	}}
}

// conversationID is the conversation the launcher believes it runs.
func (r *run) conversationID() string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.sessionID
}

func (h *harness) fakeLog() string {
	data, _ := os.ReadFile(h.log)
	return string(data)
}

func (h *harness) manifestAgent() state.AgentManifest {
	h.t.Helper()
	m, err := h.store.Read(testSession)
	if err != nil {
		h.t.Fatal(err)
	}
	return m.Agents[0]
}

// waitForListener waits until the control socket takes a connection. The file
// appears at bind, a moment before the listener does, so its existence is not
// enough.
func waitForListener(t *testing.T, dir string) {
	t.Helper()
	statetest.WaitFor(t, "the control socket to listen", func() bool {
		conn, err := net.Dial("unix", filepath.Join(dir, launcher.SocketName))
		if err != nil {
			return false
		}
		conn.Close()
		return true
	})
}

func TestRunHeadlessLaunchRecordsInitAndExits(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "once")
	h.opts.Prompt = "do the thing"
	h.opts.ResumeID = "old-conversation"

	// The fake exits after its turn, which nobody asked it to do.
	if err := Run(context.Background(), h.opts); err == nil || !strings.Contains(err.Error(), "exited on its own") {
		t.Fatalf("Run: %v", err)
	}
	log := h.fakeLog()
	for _, want := range []string{
		"args -p --input-format stream-json --output-format stream-json --verbose --thinking adaptive --thinking-display summarized --disallowedTools AskUserQuestion --permission-prompt-tool stdio --model haiku --effort low --resume old-conversation",
		`"content":"do the thing"`,
	} {
		if !strings.Contains(log, want) {
			t.Errorf("fake Claude log lacks %q:\n%s", want, log)
		}
	}
	if strings.Contains(log, "env CLAUDECODE") || strings.Contains(log, "env CLAUDE_CODE_SIMPLE") {
		t.Errorf("Claude inherited a nesting/minimal-mode variable:\n%s", log)
	}
	agent := h.manifestAgent()
	if agent.ActualModel != fakeModelName || agent.ActualReasoningEffort != "low" {
		t.Errorf("actual runtime = %q/%q, want %q/low", agent.ActualModel, agent.ActualReasoningEffort, fakeModelName)
	}
	if agent.Mode != state.ModeHeadless {
		t.Errorf("mode = %q, want headless", agent.Mode)
	}
	if got := launcher.ChildPID(h.dir); got != 0 {
		t.Errorf("child pid file left behind: %d", got)
	}
	if _, err := os.Stat(filepath.Join(h.dir, launcher.SocketName)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("control socket left behind: %v", err)
	}
}

func TestRunReportsClaudeFailureWithLogTail(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "fail")
	err := Run(context.Background(), h.opts)
	if err == nil || !strings.Contains(err.Error(), "boom: cannot start") || !strings.Contains(err.Error(), "exit status 3") {
		t.Fatalf("Run err = %v, want the exit status and Claude's stderr", err)
	}
}

func TestRunRefusesMissingBinary(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.opts.Binary = filepath.Join(h.dir, "no-such-claude")
	if err := Run(context.Background(), h.opts); err == nil || !strings.Contains(err.Error(), "start Claude") {
		t.Fatalf("Run err = %v", err)
	}
	if err := Run(context.Background(), Options{}); err == nil {
		t.Fatal("Run accepted empty options")
	}
}

type execCall struct {
	path string
	argv []string
	env  []string
}

func TestSwitchToTUIInterruptsBusyTurnAndExecsResume(t *testing.T) {
	// Not parallel: it widens the interrupt grace (a package variable), so a
	// switch that waited the grace out is told from one that was only slow by a
	// wide margin, however loaded the machine is.
	oldGrace := interruptGrace
	interruptGrace = 30 * time.Second
	t.Cleanup(func() { interruptGrace = oldGrace })
	h := newHarness(t, "busy")
	h.opts.Prompt = "long task"
	execs := make(chan execCall, 1)
	h.opts.execTUI = func(path string, argv, env []string) error {
		execs <- execCall{path, argv, env}
		return nil
	}
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()

	// The turn is in flight once init has been seen and recorded.
	statetest.WaitFor(t, "init to be recorded", func() bool { return h.manifestAgent().ActualModel == fakeModelName })
	pid := launcher.ChildPID(h.dir)
	if pid == 0 {
		t.Fatal("no child pid recorded while headless")
	}

	start := time.Now()
	resp, err := launcher.Send(context.Background(), h.dir, launcher.OpTUI)
	if err != nil {
		t.Fatalf("Send tui: %v", err)
	}
	if !resp.OK || resp.Mode != state.ModeTUI {
		t.Fatalf("resp = %+v", resp)
	}
	// The interrupt is acknowledged by a control_response, so the switch must not
	// wait out the interrupt grace period.
	if elapsed := time.Since(start); elapsed > interruptGrace/2 {
		t.Errorf("switch took %v, over half the %v interrupt grace", elapsed, interruptGrace)
	}

	select {
	case call := <-execs:
		if filepath.Base(call.path) != filepath.Base(h.opts.Binary) {
			t.Errorf("exec path = %q", call.path)
		}
		if joined := strings.Join(call.argv[1:], " "); joined != "--model haiku --effort low --resume "+fakeSession+" -- "+carryOnPrompt {
			t.Errorf("TUI argv = %q, want the session flags, --resume %s and the carry-on prompt, with no -p", joined, fakeSession)
		}
		for _, kv := range call.env {
			if strings.HasPrefix(kv, "CLAUDECODE=") || strings.HasPrefix(kv, "CLAUDE_CODE_SIMPLE=") {
				t.Errorf("TUI env carries %q", kv)
			}
		}
	case <-time.After(10 * time.Second):
		t.Fatal("the TUI was never started")
	}
	if err := <-runErr; err != nil {
		t.Fatalf("Run: %v", err)
	}

	log := h.fakeLog()
	if !strings.Contains(log, "control interrupt") || !strings.Contains(log, "stdin closed") {
		t.Errorf("Claude was not interrupted and closed in order:\n%s", log)
	}
	if err := syscall.Kill(pid, 0); err == nil {
		t.Errorf("headless Claude pid %d is still alive after the switch", pid)
	}
	if got := h.manifestAgent().Mode; got != state.ModeTUI {
		t.Errorf("manifest mode = %q, want tui", got)
	}
	if got := launcher.ChildPID(h.dir); got != 0 {
		t.Errorf("child pid file left behind: %d", got)
	}
	if _, err := launcher.Send(context.Background(), h.dir, launcher.OpTUI); !errors.Is(err, launcher.ErrNoLauncher) {
		t.Errorf("second Send err = %v, want ErrNoLauncher once the launcher is gone", err)
	}
}

func TestSwitchToTUIBeforeAnyTurnResumesNothingNew(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.opts.ResumeID = "resumed-conversation"
	execs := make(chan execCall, 1)
	h.opts.execTUI = func(path string, argv, env []string) error {
		execs <- execCall{path, argv, env}
		return nil
	}
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()
	waitForListener(t, h.dir)
	if _, err := launcher.Send(context.Background(), h.dir, launcher.OpTUI); err != nil {
		t.Fatalf("Send tui: %v", err)
	}
	call := <-execs
	if joined := strings.Join(call.argv[1:], " "); !strings.HasSuffix(joined, "--resume resumed-conversation") {
		t.Errorf("argv = %q, want the launch's own resume ID before init has reported one", joined)
	}
	if err := <-runErr; err != nil {
		t.Fatalf("Run: %v", err)
	}
}

// runJump starts the launcher on h, waits for Claude's init to be recorded (a turn
// is in flight in the modes that start one), asks it to switch and returns what
// it execs.
func runJump(t *testing.T, h *harness) execCall {
	t.Helper()
	execs := make(chan execCall, 1)
	h.opts.execTUI = func(path string, argv, env []string) error {
		execs <- execCall{path, argv, env}
		return nil
	}
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()
	statetest.WaitFor(t, "init to be recorded", func() bool { return h.manifestAgent().ActualModel == fakeModelName })
	if resp, err := launcher.Send(context.Background(), h.dir, launcher.OpTUI); err != nil || !resp.OK {
		t.Fatalf("Send tui = %+v, %v", resp, err)
	}
	var call execCall
	select {
	case call = <-execs:
	case <-time.After(10 * time.Second):
		t.Fatal("the TUI was never started")
	}
	if err := <-runErr; err != nil {
		t.Fatalf("Run: %v", err)
	}
	return call
}

func tuiTail(call execCall) string { return strings.Join(call.argv[1:], " ") }

// A jump a second or so after a spawn lands before Claude has written the first
// user turn: init is seen (it is emitted as the turn starts) and the interrupt
// leaves only a queue entry and an interrupt marker in the transcript. Resuming
// that conversation alone gave a TUI with no assignment, three runs of three
// live. The prompt is passed again, and it runs.
func TestSwitchToTUIRightAfterSpawnGivesTheTUITheLostPrompt(t *testing.T) {
	h := newHarness(t, "busy")
	h.opts.Env = append(h.opts.Env, fakeLoseEnv+"=1")
	h.opts.Prompt = "write about lighthouses"
	call := runJump(t, h)
	if want := "--model haiku --effort low --resume " + fakeSession + " -- write about lighthouses"; tuiTail(call) != want {
		t.Errorf("TUI argv = %q, want %q", tuiTail(call), want)
	}
}

// With the prompt in the transcript, an interrupted turn is carried on instead.
func TestSwitchToTUIOfAWorkingWorkerCarriesOn(t *testing.T) {
	h := newHarness(t, "busy")
	h.opts.Prompt = "write about lighthouses"
	call := runJump(t, h)
	if want := "--model haiku --effort low --resume " + fakeSession + " -- " + carryOnPrompt; tuiTail(call) != want {
		t.Errorf("TUI argv = %q, want %q", tuiTail(call), want)
	}
	for _, kv := range call.env {
		if strings.HasPrefix(kv, "CLAUDECODE=") {
			t.Errorf("TUI env carries %q", kv)
		}
	}
}

// An idle worker has nothing to carry on: the TUI opens and waits.
func TestSwitchToTUIOfAnIdleWorkerGivesNoPrompt(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.opts.Prompt = "say ok"
	call := runJump(t, h)
	if want := "--model haiku --effort low --resume " + fakeSession; tuiTail(call) != want {
		t.Errorf("TUI argv = %q, want %q with no prompt", tuiTail(call), want)
	}
}

// A resumed conversation may hold the same words from an earlier turn; only what
// this launch wrote counts as the prompt being recorded.
func TestSwitchToTUIResumedPromptIsLookedForOnlyInTheNewLaunch(t *testing.T) {
	h := newHarness(t, "busy")
	h.opts.Env = append(h.opts.Env, fakeLoseEnv+"=1")
	h.opts.ResumeID = "old-conversation"
	h.opts.Prompt = "continue"
	project := filepath.Join(h.configDir, "projects", "-fake-project")
	if err := os.MkdirAll(project, 0o700); err != nil {
		t.Fatal(err)
	}
	old := `{"type":"user","message":{"role":"user","content":"continue"}}` + "\n"
	if err := os.WriteFile(filepath.Join(project, "old-conversation.jsonl"), []byte(old), 0o600); err != nil {
		t.Fatal(err)
	}
	call := runJump(t, h)
	if want := "--model haiku --effort low --resume old-conversation -- continue"; tuiTail(call) != want {
		t.Errorf("TUI argv = %q, want %q: the earlier \"continue\" is not this launch's prompt", tuiTail(call), want)
	}
}

// The row must not read stopped while a jump replaces the process: Claude's exit
// marked it so, and the TUI's SessionStart is a moment away.
func TestSwitchToTUISeedsTheStartingRow(t *testing.T) {
	h := newHarness(t, "busy")
	h.opts.Prompt = "long task"
	// What the headless run's SessionEnd hook leaves behind.
	then := time.Now().UTC().Add(-time.Minute)
	ev := &state.StateEvent{Ts: then, Agent: "claude", Role: "agent", Action: "stopped", State: "stopped"}
	if err := state.UpdateAndLogAt(h.store.Root(), testSession, ev, func(ss *state.SessionState) bool {
		ss.Panes["agent"] = state.PaneState{Role: "agent", Agent: "claude", State: "stopped", Activity: "x", LastKind: "SessionEnd", LastEvent: then}
		return true
	}); err != nil {
		t.Fatal(err)
	}
	runJump(t, h)
	got, err := state.LoadSessionStateAt(h.store.Root(), testSession)
	if err != nil || got == nil {
		t.Fatalf("LoadSessionStateAt = %v, %v", got, err)
	}
	pane := got.Panes["agent"]
	if pane.State != "starting" || pane.LastKind != "SessionStart" || !pane.LastEvent.After(then) {
		t.Errorf("pane after the jump = %+v, want the fresh starting row", pane)
	}
	// The flag that kept the dying Claude's SessionEnd off the row ends with the
	// stop: a later exit of the TUI must still mark the worker stopped.
	m, err := h.store.Read(testSession)
	if err != nil {
		t.Fatal(err)
	}
	if state.TUISwitching(m, time.Now()) {
		t.Error("the switching flag outlived the jump")
	}
}

func TestSwitchToTUIExecFailureIsReported(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.opts.execTUI = func(string, []string, []string) error { return errors.New("exec format error") }
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()
	waitForListener(t, h.dir)
	if _, err := launcher.Send(context.Background(), h.dir, launcher.OpTUI); err != nil {
		t.Fatalf("Send tui: %v", err)
	}
	if err := <-runErr; err == nil || !strings.Contains(err.Error(), "start Claude TUI") {
		t.Fatalf("Run err = %v", err)
	}
}

func TestUnknownCommandIsRefused(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	runErr := make(chan error, 1)
	ctx, cancel := context.WithCancel(context.Background())
	go func() { runErr <- Run(ctx, h.opts) }()
	waitForListener(t, h.dir)
	if _, err := launcher.Send(context.Background(), h.dir, "restart"); err == nil || !strings.Contains(err.Error(), "unknown command") {
		t.Errorf("err = %v, want an unknown-command refusal", err)
	}
	cancel()
	if err := <-runErr; err != nil {
		t.Fatalf("Run after cancel: %v", err)
	}
}

func TestStopChildEscalatesToKill(t *testing.T) {
	oldInterrupt, oldClose, oldTerm := interruptGrace, closeGrace, termGrace
	interruptGrace, closeGrace, termGrace = 100*time.Millisecond, 100*time.Millisecond, 100*time.Millisecond
	t.Cleanup(func() { interruptGrace, closeGrace, termGrace = oldInterrupt, oldClose, oldTerm })

	h := newHarness(t, "deaf")
	r := &run{opts: h.opts, exit: make(chan error, 1)}
	logFile, err := launcher.OpenLog(h.dir, LogName, maxLogBytes)
	if err != nil {
		t.Fatal(err)
	}
	defer logFile.Close()
	r.log = logFile
	if err := r.start(); err != nil {
		t.Fatal(err)
	}
	statetest.WaitFor(t, "the deaf child to be ready", func() bool { return strings.Contains(h.fakeLog(), "deaf ready") })
	pid := r.cmd.Process.Pid

	begin := time.Now()
	r.stopChild()
	select {
	case <-r.done:
	default:
		t.Fatal("stopChild returned with the child still running")
	}
	if elapsed := time.Since(begin); elapsed > 5*time.Second {
		t.Errorf("stop took %v", elapsed)
	}
	if err := syscall.Kill(pid, 0); err == nil {
		t.Error("child survived SIGKILL")
	}
	var exitErr *exec.ExitError
	if !errors.As(r.waitErr, &exitErr) {
		t.Fatalf("waitErr = %v", r.waitErr)
	}
	if ws, ok := exitErr.Sys().(syscall.WaitStatus); !ok || !ws.Signaled() || ws.Signal() != syscall.SIGKILL {
		t.Errorf("child ended with %v, want SIGKILL after ignoring SIGTERM", exitErr)
	}
}

func TestReadEventsKeepsMemoryBounded(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	logFile, err := launcher.OpenLog(h.dir, LogName, maxLogBytes)
	if err != nil {
		t.Fatal(err)
	}
	defer logFile.Close()
	r := &run{opts: h.opts, log: logFile, settled: make(chan struct{}, 1)}

	initLine := func(model string, padding int) string {
		return fmt.Sprintf(`{"type":"system","subtype":"init","session_id":%q,"model":%q,"pad":%q}`, fakeSession, model, strings.Repeat("p", padding)) + "\n"
	}
	huge := strings.Repeat("x", 3*maxInitBytes)
	stream := strings.Join([]string{
		`{"type":"assistant","message":"` + huge + `"}` + "\n", // a 3 MiB ordinary line is drained, not held
		initLine("too-big", 2*maxInitBytes),                    // an oversize init is ignored
		initLine("model-one", 100_000),                         // a big but allowed init is parsed
		resultSuccess,
		`{"type":"result"`, // a torn final line must not wedge or panic
	}, "")
	r.readEvents(strings.NewReader(stream))

	if r.model != "model-one" {
		t.Errorf("model = %q, want the allowed init's", r.model)
	}
	select {
	case <-r.settled:
	default:
		t.Error("the result line did not signal a settled turn")
	}
	if tail := logFile.Tail(); !strings.Contains(tail, "exceeds") {
		t.Errorf("oversize init not logged: %q", tail)
	}
	if got := h.manifestAgent().ActualModel; got != "model-one" {
		t.Errorf("recorded model = %q", got)
	}
}

func TestHandleInitRecordsOnChangeOnly(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	logFile, err := launcher.OpenLog(h.dir, LogName, maxLogBytes)
	if err != nil {
		t.Fatal(err)
	}
	defer logFile.Close()
	r := &run{opts: h.opts, log: logFile}

	line := func(model string) []byte {
		return []byte(fmt.Sprintf(`{"type":"system","subtype":"init","session_id":%q,"model":%q}`, fakeSession, model))
	}
	r.handleInit(line("claude-a"))
	// Mark the manifest, then repeat the same init: it must not be rewritten.
	if err := h.store.Update(testSession, func(m *state.Manifest) { m.Agents[0].ActualModel = "marker" }); err != nil {
		t.Fatal(err)
	}
	r.handleInit(line("claude-a")) // init repeats every turn
	if got := h.manifestAgent().ActualModel; got != "marker" {
		t.Errorf("a repeated init rewrote the manifest: model = %q", got)
	}
	r.handleInit(line("claude-b"))
	if got := h.manifestAgent().ActualModel; got != "claude-b" {
		t.Errorf("model after a change = %q", got)
	}
	if r.conversationID() != fakeSession {
		t.Errorf("conversation id = %q", r.conversationID())
	}
	// A session ID that is not a plain identifier is not trusted.
	r.handleInit([]byte(`{"type":"system","subtype":"init","session_id":"../evil","model":"claude-b"}`))
	if r.conversationID() != fakeSession {
		t.Errorf("conversation id = %q after an unsafe id", r.conversationID())
	}
	// The effort comes from init when it reports one.
	r.handleInit([]byte(`{"type":"system","subtype":"init","session_id":"` + fakeSession + `","model":"claude-c","effort":"high"}`))
	if got := h.manifestAgent().ActualReasoningEffort; got != "high" {
		t.Errorf("effort = %q, want init's", got)
	}
}

func TestClassify(t *testing.T) {
	t.Parallel()
	cases := map[string]string{
		`{"type":"system","subtype":"init","session_id":"x"}`:         "init",
		`{"type":"system","subtype":"hook_started"}`:                  "",
		`{"type":"result","subtype":"success"}`:                       "result",
		`{"type":"control_response","response":{}}`:                   "response",
		`{"type":"assistant","message":{"content":"type\":\"result"}`: "",
		``: "",
	}
	for line, want := range cases {
		if got := classify([]byte(line)); got != want {
			t.Errorf("classify(%q) = %q, want %q", line, got, want)
		}
	}
}

func TestFlagValue(t *testing.T) {
	t.Parallel()
	args := []string{"--model", "haiku", "--effort", "low", "--effort", "high", "--name"}
	if got := flagValue(args, "--effort"); got != "high" {
		t.Errorf("flagValue = %q, want the last value", got)
	}
	if got := flagValue(args, "--name"); got != "" {
		t.Errorf("flag without a value = %q", got)
	}
	if got := flagValue(nil, "--effort"); got != "" {
		t.Errorf("empty args = %q", got)
	}
}

func TestChildEnvDropsNestingVariables(t *testing.T) {
	t.Parallel()
	got := childEnv([]string{"A=1", "CLAUDECODE=1", "CLAUDE_CODE_SIMPLE=1", "CLAUDECODE_OTHER=keep", "QUESTMASTER_SESSION=qm-1"})
	want := []string{"A=1", "CLAUDECODE_OTHER=keep", "QUESTMASTER_SESSION=qm-1"}
	if strings.Join(got, " ") != strings.Join(want, " ") {
		t.Errorf("childEnv = %v, want %v", got, want)
	}
}

func TestUserTurnEncoding(t *testing.T) {
	t.Parallel()
	line := userTurn("say \"hi\"\nthen stop")
	if !strings.HasSuffix(string(line), "\n") || strings.Count(string(line), "\n") != 1 {
		t.Fatalf("a user turn must be exactly one line: %q", line)
	}
	var msg struct {
		Type    string `json:"type"`
		Message struct {
			Role    string `json:"role"`
			Content string `json:"content"`
		} `json:"message"`
	}
	if err := json.Unmarshal(line, &msg); err != nil {
		t.Fatal(err)
	}
	if msg.Type != "user" || msg.Message.Role != "user" || msg.Message.Content != "say \"hi\"\nthen stop" {
		t.Errorf("decoded = %+v", msg)
	}
}

// A message queued behind the turn a jump interrupts starts its own turn the
// moment the interrupted one ends. The jump must leave Claude idle, not close
// stdin on that turn and kill it with SIGTERM: each turn that starts is
// interrupted too, until Claude reports idle. The queued message is then in the
// conversation the TUI resumes, recorded as interrupted.
func TestSwitchToTUIInterruptsTheTurnsQueuedBehindIt(t *testing.T) {
	// Not parallel: package variables are widened so a stop that waited out a
	// grace period is told from one that was only slow, however loaded the
	// machine is.
	oldInterrupt, oldDrain, oldClose := interruptGrace, drainGrace, closeGrace
	interruptGrace, drainGrace, closeGrace = 30*time.Second, 30*time.Second, 30*time.Second
	t.Cleanup(func() { interruptGrace, drainGrace, closeGrace = oldInterrupt, oldDrain, oldClose })
	h := newHarness(t, "queue")
	h.opts.Prompt = "long task"
	var failures []string
	h.opts.RecordFailure = func(text string) error {
		failures = append(failures, text)
		return nil
	}
	execs := make(chan execCall, 1)
	h.opts.execTUI = func(path string, argv, env []string) error {
		execs <- execCall{path, argv, env}
		return nil
	}
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()
	statetest.WaitFor(t, "init to be recorded", func() bool { return h.manifestAgent().ActualModel == fakeModelName })
	pid := launcher.ChildPID(h.dir)

	start := time.Now()
	if resp, err := launcher.Send(context.Background(), h.dir, launcher.OpTUI); err != nil || !resp.OK {
		t.Fatalf("Send tui = %+v, %v", resp, err)
	}
	if elapsed := time.Since(start); elapsed > 10*time.Second {
		t.Errorf("the jump took %v: it waited out a grace period", elapsed)
	}
	select {
	case <-execs:
	case <-time.After(10 * time.Second):
		t.Fatal("the TUI was never started")
	}
	if err := <-runErr; err != nil {
		t.Fatalf("Run: %v", err)
	}

	log := h.fakeLog()
	if got := strings.Count(log, "control interrupt"); got != 2 {
		t.Errorf("Claude was interrupted %d times, want once for the turn and once for the queued one:\n%s", got, log)
	}
	if strings.Contains(log, "while busy") {
		t.Errorf("stdin was closed on a running turn, which SIGTERM would have ended halfway:\n%s", log)
	}
	if !strings.Contains(log, "stdin closed") {
		t.Errorf("Claude was not closed once idle:\n%s", log)
	}
	if !strings.Contains(log, "env CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS=1") {
		t.Errorf("Claude was not asked to report when it is idle:\n%s", log)
	}
	if err := syscall.Kill(pid, 0); err == nil {
		t.Errorf("headless Claude pid %d is still alive", pid)
	}
	// The interrupted turns end in error results; they are the stop's doing.
	if len(failures) != 0 {
		t.Errorf("the interrupts were recorded as failed turns: %v", failures)
	}
}

// A Claude that never reports its state (an older one) is stopped as before:
// the first interrupt is waited for, nothing more.
func TestStopWithoutStateReportsWaitsOnlyForTheInterrupt(t *testing.T) {
	oldInterrupt, oldDrain := interruptGrace, drainGrace
	interruptGrace, drainGrace = 30*time.Second, 30*time.Second
	t.Cleanup(func() { interruptGrace, drainGrace = oldInterrupt, oldDrain })
	h := newHarness(t, "busy") // never emits session_state_changed
	h.opts.Prompt = "long task"
	h.opts.execTUI = func(string, []string, []string) error { return nil }
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()
	statetest.WaitFor(t, "init to be recorded", func() bool { return h.manifestAgent().ActualModel == fakeModelName })

	start := time.Now()
	if _, err := launcher.Send(context.Background(), h.dir, launcher.OpTUI); err != nil {
		t.Fatal(err)
	}
	if elapsed := time.Since(start); elapsed > 10*time.Second {
		t.Errorf("the jump took %v: it waited for an idle report that never comes", elapsed)
	}
	<-runErr
}

// A turn that ends in an API error is reported where the pane cannot show it;
// the launcher goes on, and the next turn works.
func TestAFailedTurnIsRecorded(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "apierror")
	h.opts.Prompt = "hello"
	got := make(chan string, 4)
	h.opts.RecordFailure = func(text string) error {
		got <- text
		return nil
	}
	ctx, cancel := context.WithCancel(context.Background())
	runErr := make(chan error, 1)
	go func() { runErr <- Run(ctx, h.opts) }()
	select {
	case text := <-got:
		if text != "Invalid API key · Fix external API key (HTTP 401)" {
			t.Errorf("failure = %q", text)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("the failed turn was not recorded")
	}
	cancel()
	if err := <-runErr; err != nil {
		t.Fatalf("Run: %v", err)
	}
}

// A Claude that ends without being asked to is a failure, even with status 0:
// the launcher closes its stdin only to stop it.
func TestRunReportsAnExitNobodyAskedFor(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "once")
	h.opts.Prompt = "do the thing"
	if err := Run(context.Background(), h.opts); err == nil || !strings.Contains(err.Error(), "exited on its own") {
		t.Fatalf("Run err = %v, want the unrequested exit reported", err)
	}
}

// --chrome is one of the session flags, so the TUI a jump starts runs with
// Claude in Chrome as the headless process did, and without it when the launch
// had none.
func TestSwitchToTUIKeepsTheChromeFlagOnlyWhenLaunchedWithIt(t *testing.T) {
	for _, tc := range []struct {
		name string
		args []string
		want string
	}{
		{"with chrome", []string{"--chrome", "--model", "haiku"}, "--chrome --model haiku --resume " + fakeSession + " -- " + carryOnPrompt},
		{"default", []string{"--model", "haiku"}, "--model haiku --resume " + fakeSession + " -- " + carryOnPrompt},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := newHarness(t, "busy")
			h.opts.Args = tc.args
			h.opts.Prompt = "long task"
			call := runJump(t, h)
			if got := tuiTail(call); got != tc.want {
				t.Errorf("TUI argv = %q, want %q", got, tc.want)
			}
		})
	}
}

// The carry-on prompt has no sender tag, and is not the user's words.
func TestCarryOnPromptIsAutomated(t *testing.T) {
	t.Parallel()
	if got := conversation.Classify(carryOnPrompt); got.Kind != conversation.Automated {
		t.Errorf("Classify(carryOnPrompt) = %+v, want automated", got)
	}
}
