//go:build linux || darwin

package piheadless

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/state/statetest"
)

// The fake Pi is this test binary re-run with fakeEnv set. It speaks enough of
// Pi's RPC mode for the launcher: a response per command, the dialog requests in
// QM_FAKE_UI once the first prompt arrives, and an exit when stdin closes.
const (
	fakeEnv            = "QM_FAKE_PI"
	fakeLogEnv         = "QM_FAKE_LOG"
	fakeUIEnv          = "QM_FAKE_UI"
	fakeSessionFileEnv = "QM_FAKE_SESSION_FILE"
	fakeRecordEnv      = "QM_FAKE_RECORD"
	fakeFollowEnv      = "QM_FAKE_FOLLOWUP"
	fakeQueueEnv       = "QM_FAKE_QUEUE"
	// fakeStreamingEnv makes get_state report that a turn is running.
	fakeStreamingEnv = "QM_FAKE_STREAMING"
	// fakeCompactingEnv makes get_state report a compaction.
	fakeCompactingEnv = "QM_FAKE_COMPACTING"
	fakeModelName     = "fakeprov/fake-model"
)

func TestMain(m *testing.M) {
	if mode := os.Getenv(fakeEnv); mode != "" {
		os.Exit(fakePi(mode))
	}
	os.Exit(m.Run())
}

// fakePi modes:
//
//	idle    answer each command, exit on stdin EOF
//	reject  refuse every prompt
//	fail    print to stderr and exit 3
//	deaf    ignore stdin, SIGTERM and EOF
//
// QM_FAKE_UI is a JSON list of raw lines written after the first prompt is
// accepted. QM_FAKE_RECORD makes a prompt write a user message into the session
// file, as Pi does.
func fakePi(mode string) int {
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
	switch mode {
	case "fail":
		fmt.Fprintln(os.Stderr, "boom: cannot start")
		return 3
	case "deaf":
		signal.Ignore(syscall.SIGTERM, syscall.SIGHUP)
		logf("deaf ready pid %d", os.Getpid())
		time.Sleep(time.Hour)
		return 0
	}
	out := bufio.NewWriter(os.Stdout)
	emit := func(line string) {
		out.WriteString(line + "\n")
		out.Flush()
	}
	respond := func(id, command string, success bool, rest string) {
		emit(fmt.Sprintf(`{"id":%q,"type":"response","command":%q,"success":%t%s}`, id, command, success, rest))
	}
	sessionFile, _ := json.Marshal(os.Getenv(fakeSessionFileEnv))
	in := bufio.NewReaderSize(os.Stdin, 1<<20)
	for {
		line, err := in.ReadString('\n')
		if err != nil {
			logf("stdin closed")
			return 0
		}
		var msg struct {
			ID      string `json:"id"`
			Type    string `json:"type"`
			Message string `json:"message"`
		}
		_ = json.Unmarshal([]byte(line), &msg)
		switch msg.Type {
		case "get_state":
			logf("cmd get_state")
			respond(msg.ID, "get_state", true, fmt.Sprintf(`,"data":{"model":{"id":"fake-model","name":"Fake Model","provider":"fakeprov"},"thinkingLevel":"low","isStreaming":%t,"isCompacting":%t,"sessionFile":%s}`, os.Getenv(fakeStreamingEnv) != "", os.Getenv(fakeCompactingEnv) != "", sessionFile))
		case "prompt":
			if path := os.Getenv(fakeSessionFileEnv); path != "" && os.Getenv(fakeRecordEnv) != "" {
				entry, _ := json.Marshal(msg.Message)
				_ = os.WriteFile(path, []byte(`{"type":"session","id":"x"}`+"\n"+`{"type":"message","message":{"role":"user","content":`+string(entry)+`}}`+"\n"), 0o600)
			}
			logf("cmd prompt %s", msg.Message)
			if mode == "reject" {
				respond(msg.ID, "prompt", false, `,"error":"no model selected"`)
				continue
			}
			respond(msg.ID, "prompt", true, "")
			var ui []string
			_ = json.Unmarshal([]byte(os.Getenv(fakeUIEnv)), &ui)
			for _, raw := range ui {
				emit(raw)
			}
		case "clear_queue":
			logf("cmd clear_queue")
			// QM_FAKE_QUEUE is the response's data; "fail" refuses and "silent"
			// never answers.
			switch queue := os.Getenv(fakeQueueEnv); queue {
			case "":
				respond(msg.ID, "clear_queue", true, "")
			case "fail":
				respond(msg.ID, "clear_queue", false, `,"error":"no queue"`)
			case "silent":
			default:
				respond(msg.ID, "clear_queue", true, `,"data":`+queue)
			}
		case "abort":
			logf("cmd abort")
			respond(msg.ID, "abort", true, "")
		case "extension_ui_response":
			logf("ui %s", strings.TrimSpace(line))
			// An extension that was refused one answer asks its next question.
			if os.Getenv(fakeFollowEnv) != "" && msg.ID == "u1" {
				emit(`{"type":"extension_ui_request","id":"u2","method":"confirm","title":"Follow up?"}`)
			}
		}
	}
}

// harness sets up a manifest, a short runtime directory and Options that run the
// fake Pi in mode.
type harness struct {
	t       *testing.T
	store   *state.Store
	dir     string
	log     string
	session string
	reports chan string
	opts    Options
}

const testSession = "qm-1700000001"

func newHarness(t *testing.T, mode string) *harness {
	t.Helper()
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	dir := shortDir(t)
	if err := store.Create(state.Manifest{
		SessionID: testSession,
		Agents: []state.AgentManifest{{
			Name: "pi", Role: "agent", Mode: state.ModeHeadless,
			Model: "m", ReasoningEffort: "low",
		}},
	}); err != nil {
		t.Fatal(err)
	}
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	files := t.TempDir()
	h := &harness{
		t: t, store: store, dir: dir,
		log:     filepath.Join(files, "fake.log"),
		session: filepath.Join(files, "session.jsonl"),
		reports: make(chan string, 16),
	}
	h.opts = Options{
		Binary:     exe,
		RuntimeDir: dir,
		SessionID:  testSession,
		Store:      store,
		Args:       []string{"--model", "m", "--thinking", "low"},
		Env:        append(os.Environ(), fakeEnv+"="+mode, fakeLogEnv+"="+h.log, fakeSessionFileEnv+"="+h.session),
		Report: func(_ context.Context, text string) error {
			h.reports <- text
			return nil
		},
	}
	return h
}

// shortDir makes a runtime directory with a path short enough for a socket.
func shortDir(t *testing.T) string {
	t.Helper()
	dir := statetest.ShortDir(t, "qm-ph-")
	return dir
}

func (h *harness) setEnv(kv ...string) { h.opts.Env = append(h.opts.Env, kv...) }

// withDialogs makes the fake raise the given requests once it takes a prompt.
func (h *harness) withDialogs(lines ...string) {
	data, _ := json.Marshal(lines)
	h.setEnv(fakeUIEnv + "=" + string(data))
	h.opts.Prompt = "go"
}

func (h *harness) fakeLog() string {
	data, _ := os.ReadFile(h.log)
	return string(data)
}

// logHas reports whether one fake log line holds every part.
func (h *harness) logHas(parts ...string) bool {
	for _, line := range strings.Split(h.fakeLog(), "\n") {
		ok := true
		for _, part := range parts {
			ok = ok && strings.Contains(line, part)
		}
		if ok {
			return true
		}
	}
	return false
}

func (h *harness) manifestAgent() state.AgentManifest {
	h.t.Helper()
	m, err := h.store.Read(testSession)
	if err != nil {
		h.t.Fatal(err)
	}
	return m.Agents[0]
}

type running struct {
	cancel context.CancelFunc
	done   chan struct{}
	err    error
}

func (h *harness) run() *running {
	ctx, cancel := context.WithCancel(context.Background())
	r := &running{cancel: cancel, done: make(chan struct{})}
	go func() {
		r.err = Run(ctx, h.opts)
		close(r.done)
	}()
	h.t.Cleanup(func() {
		cancel()
		select {
		case <-r.done:
		case <-time.After(20 * time.Second):
		}
	})
	statetest.WaitFor(h.t, "the control socket to listen", func() bool {
		select {
		case <-r.done:
			h.t.Fatalf("Run ended before it listened: %v", r.err)
		default:
		}
		return listening(h.dir)
	})
	return r
}

// stop cancels the run and returns what Run returned.
func (r *running) stop(t *testing.T) error {
	t.Helper()
	r.cancel()
	select {
	case <-r.done:
		return r.err
	case <-time.After(20 * time.Second):
		t.Fatal("Run did not return after its context was cancelled")
		return nil
	}
}

// waitForListener waits until the control socket takes a connection. The file
// appears at bind, a moment before the listener does, so its existence is not
// enough.
func waitForListener(t *testing.T, dir string) {
	t.Helper()
	statetest.WaitFor(t, "the control socket to listen", func() bool { return listening(dir) })
}

func listening(dir string) bool {
	path, err := launcher.SocketPath(dir)
	if err != nil {
		return false
	}
	conn, err := net.Dial("unix", path)
	if err != nil {
		return false
	}
	conn.Close()
	return true
}

func (h *harness) nextReport() string {
	h.t.Helper()
	select {
	case text := <-h.reports:
		return text
	case <-time.After(10 * time.Second):
		h.t.Fatal("no report reached the master")
		return ""
	}
}

func (h *harness) answer(text string) (bool, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	return launcher.Answer(ctx, h.dir, text)
}

func TestRunStartsRPCRecordsStateAndSendsPrompt(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.opts.Prompt = "do the thing"
	r := h.run()

	statetest.WaitFor(t, "the model to be recorded", func() bool { return h.manifestAgent().ActualModel == fakeModelName })
	if name := h.manifestAgent().ActualModelName; name != "Fake Model" {
		t.Errorf("recorded model name = %q, want Pi's", name)
	}
	statetest.WaitFor(t, "the prompt to arrive", func() bool { return h.logHas("cmd prompt do the thing") })
	agent := h.manifestAgent()
	if agent.ActualReasoningEffort != "low" || agent.Mode != state.ModeHeadless {
		t.Errorf("agent = %+v, want the thinking level as effort and headless mode", agent)
	}
	id := agent.ResumeID
	if len(id) != 36 {
		t.Fatalf("conversation id %q is not a UUID", id)
	}
	if want := "args --mode rpc --model m --thinking low --session-id " + id; !h.logHas(want) {
		t.Errorf("fake Pi was not started with %q:\n%s", want, h.fakeLog())
	}
	m, err := h.store.Read(testSession)
	if err != nil {
		t.Fatal(err)
	}
	if got := m.ExtraString("pi_session_id"); got != id {
		t.Errorf("pi_session_id = %q, want %q", got, id)
	}
	if got := launcher.ChildPID(h.dir); got != 0 {
		t.Errorf("a child pid file was written for Pi: %d", got)
	}

	if err := r.stop(t); err != nil {
		t.Fatalf("Run: %v", err)
	}
	log := h.fakeLog()
	clear, abort, closed := strings.Index(log, "cmd clear_queue"), strings.Index(log, "cmd abort"), strings.Index(log, "stdin closed")
	if clear < 0 || abort < clear || closed < abort {
		t.Errorf("Pi was not stopped by clear_queue, abort, then stdin EOF:\n%s", log)
	}
	if _, err := os.Stat(filepath.Join(h.dir, launcher.SocketName)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("control socket left behind: %v", err)
	}
}

func TestRunResumesTheGivenConversation(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	const id = "11111111-2222-3333-4444-555555555555"
	h.opts.ResumeID = id
	r := h.run()
	statetest.WaitFor(t, "Pi to start", func() bool { return h.logHas("args --mode rpc") })
	if want := "--session-id " + id; !h.logHas(want) {
		t.Errorf("fake Pi lacks %q:\n%s", want, h.fakeLog())
	}
	if got := h.manifestAgent().ResumeID; got != id {
		t.Errorf("recorded resume id = %q", got)
	}
	if err := r.stop(t); err != nil {
		t.Fatalf("Run: %v", err)
	}
}

func TestRunReportsARefusedFirstPrompt(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "reject")
	h.opts.Prompt = "do the thing"
	r := h.run()
	if got := h.nextReport(); !strings.Contains(got, "did not take my assignment") || !strings.Contains(got, "no model selected") {
		t.Errorf("report = %q", got)
	}
	if err := r.stop(t); err != nil {
		t.Fatalf("Run: %v", err)
	}
}

func TestRunReportsPiFailureWithLogTail(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "fail")
	err := Run(context.Background(), h.opts)
	if err == nil || !strings.Contains(err.Error(), "boom: cannot start") || !strings.Contains(err.Error(), "exit status 3") {
		t.Fatalf("Run err = %v, want the exit status and Pi's stderr", err)
	}
}

func TestRunRefusesBadOptions(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	if err := Run(context.Background(), Options{}); err == nil {
		t.Fatal("Run accepted empty options")
	}
	missing := h.opts
	missing.Binary = filepath.Join(h.dir, "no-such-pi")
	if err := Run(context.Background(), missing); err == nil || !strings.Contains(err.Error(), "start Pi") {
		t.Fatalf("Run with a missing binary: %v", err)
	}
}

// Not parallel: it shortens lockWait.
func TestASecondLauncherGivesUpWhileTheFirstRuns(t *testing.T) {
	oldWait := lockWait
	lockWait = 300 * time.Millisecond
	t.Cleanup(func() { lockWait = oldWait })
	h := newHarness(t, "idle")
	r := h.run()
	if err := Run(context.Background(), h.opts); err == nil || !strings.Contains(err.Error(), "another launcher is still running") {
		t.Errorf("a second launcher err = %v, want it to give up", err)
	}
	// The first one is untouched.
	if _, err := launcher.Send(context.Background(), h.dir, "ping"); err == nil || !strings.Contains(err.Error(), "unknown command") {
		t.Errorf("the first launcher's socket was disturbed: %v", err)
	}
	if err := r.stop(t); err != nil {
		t.Fatalf("Run: %v", err)
	}
}

const (
	selectDialog  = `{"type":"extension_ui_request","id":"u1","method":"select","title":"Pick a colour","options":["red","green","blue"]}`
	confirmDialog = `{"type":"extension_ui_request","id":"u1","method":"confirm","title":"Delete it?","message":"This cannot be undone"}`
	inputDialog   = `{"type":"extension_ui_request","id":"u1","method":"input","title":"Name it","placeholder":"my-name"}`
	editorDialog  = `{"type":"extension_ui_request","id":"u1","method":"editor","title":"Write the note","prefill":"first draft"}`
)

func TestDialogsBecomeQuestionsAndAnswersResolveThem(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name, dialog, answer string
		report               []string
		want                 []string
	}{
		{"select by label", selectDialog, "green", []string{"Pick a colour", "red", "blue"}, []string{`"id":"u1"`, `"value":"green"`}},
		{"select by number", selectDialog, "3", nil, []string{`"value":"blue"`}},
		{"select ignores case", selectDialog, "RED", nil, []string{`"value":"red"`}},
		{"confirm yes", confirmDialog, "Yes", []string{"Delete it?", "This cannot be undone"}, []string{`"confirmed":true`}},
		{"confirm no", confirmDialog, "no", nil, []string{`"confirmed":false`}},
		{"confirm alias", confirmDialog, "y", nil, []string{`"confirmed":true`}},
		{"confirm by number", confirmDialog, "2", nil, []string{`"confirmed":false`}},
		{"input", inputDialog, "free text", []string{"Name it", "my-name"}, []string{`"value":"free text"`}},
		{"editor", editorDialog, "the new body", []string{"Write the note", "first draft"}, []string{`"value":"the new body"`}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			h := newHarness(t, "idle")
			h.withDialogs(tt.dialog)
			r := h.run()
			report := h.nextReport()
			for _, want := range tt.report {
				if !strings.Contains(report, want) {
					t.Errorf("report lacks %q:\n%s", want, report)
				}
			}
			answered, err := h.answer(tt.answer)
			if err != nil || !answered {
				t.Fatalf("answer = %v, %v", answered, err)
			}
			statetest.WaitFor(t, "Pi to get the answer", func() bool { return h.logHas(append([]string{"ui "}, tt.want...)...) })
			if answered, err := h.answer("again"); err != nil || answered {
				t.Errorf("a second answer = %v, %v, want it left for ordinary delivery", answered, err)
			}
			if err := r.stop(t); err != nil {
				t.Fatalf("Run: %v", err)
			}
		})
	}
}

func TestAnswerThatIsNotAnOptionIsRefusedAndTheQuestionStaysOpen(t *testing.T) {
	t.Parallel()
	for name, dialog := range map[string]string{"select": selectDialog, "confirm": confirmDialog} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := newHarness(t, "idle")
			h.withDialogs(dialog)
			r := h.run()
			h.nextReport()
			if answered, err := h.answer("purple, I think"); err == nil || answered || !strings.Contains(err.Error(), "not one of the options") {
				t.Fatalf("answer = %v, %v, want a refusal that names the options", answered, err)
			}
			if h.logHas("ui ") {
				t.Errorf("a refused answer reached Pi:\n%s", h.fakeLog())
			}
			answer := "red"
			if name == "confirm" {
				answer = "yes"
			}
			if answered, err := h.answer(answer); err != nil || !answered {
				t.Errorf("a valid answer after the refusal = %v, %v", answered, err)
			}
			if err := r.stop(t); err != nil {
				t.Fatalf("Run: %v", err)
			}
		})
	}
}

func TestNoOpenQuestionLeavesTheMessageForDelivery(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	r := h.run()
	if answered, err := h.answer("hello"); err != nil || answered {
		t.Errorf("answer = %v, %v, want not answered", answered, err)
	}
	if err := r.stop(t); err != nil {
		t.Fatalf("Run: %v", err)
	}
}

func TestQuestionsAreReportedInOrderOneAtATime(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	second := strings.NewReplacer(`"u1"`, `"u2"`, "Pick a colour", "Pick a size").Replace(selectDialog)
	h.withDialogs(selectDialog, second)
	r := h.run()

	if got := h.nextReport(); !strings.Contains(got, "Pick a colour") {
		t.Fatalf("first report = %q", got)
	}
	select {
	case got := <-h.reports:
		t.Fatalf("the second question was reported before the first was answered: %q", got)
	case <-time.After(200 * time.Millisecond):
	}
	if _, err := h.answer("red"); err != nil {
		t.Fatal(err)
	}
	if got := h.nextReport(); !strings.Contains(got, "Pick a size") {
		t.Fatalf("second report = %q", got)
	}
	if _, err := h.answer("blue"); err != nil {
		t.Fatal(err)
	}
	statetest.WaitFor(t, "both answers to reach Pi", func() bool {
		return h.logHas(`"id":"u1"`, `"value":"red"`) && h.logHas(`"id":"u2"`, `"value":"blue"`)
	})
	if err := r.stop(t); err != nil {
		t.Fatalf("Run: %v", err)
	}
}

func TestDialogsPastTheLimitAreCancelled(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	var dialogs []string
	for i := 1; i <= maxOpenQuestions+1; i++ {
		dialogs = append(dialogs, strings.Replace(selectDialog, `"u1"`, fmt.Sprintf(`"u%d"`, i), 1))
	}
	h.withDialogs(dialogs...)
	r := h.run()
	last := fmt.Sprintf(`"id":"u%d"`, maxOpenQuestions+1)
	statetest.WaitFor(t, "the overflowing dialog to be cancelled", func() bool { return h.logHas("ui ", last, `"cancelled":true`) })
	if h.logHas("ui ", `"id":"u1"`) {
		t.Errorf("an open question was cancelled:\n%s", h.fakeLog())
	}
	if err := r.stop(t); err != nil {
		t.Fatalf("Run: %v", err)
	}
	// Stopping cancels what was still open, so no tool is left waiting on a person.
	if !h.logHas("ui ", `"id":"u1"`, `"cancelled":true`) {
		t.Errorf("the open dialog was not cancelled at stop:\n%s", h.fakeLog())
	}
}

// A cancelled dialog can lead an extension to ask the next one before Pi stops.
// That one is cancelled too: reporting it would ask the master about a worker
// that is already on its way out.
func TestDialogsRaisedWhileStoppingAreCancelledNotReported(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.setEnv(fakeFollowEnv + "=1")
	h.withDialogs(selectDialog)
	r := h.run()
	h.nextReport()
	if err := r.stop(t); err != nil {
		t.Fatalf("Run: %v", err)
	}
	if !h.logHas("ui ", `"id":"u2"`, `"cancelled":true`) {
		t.Errorf("the follow-up dialog was not cancelled:\n%s", h.fakeLog())
	}
	select {
	case got := <-h.reports:
		t.Errorf("a dialog raised while stopping was reported: %q", got)
	default:
	}
}

func TestDialogTimeoutDropsTheQuestion(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.withDialogs(strings.Replace(selectDialog, `"options"`, `"timeout":50,"options"`, 1))
	r := h.run()
	h.nextReport()
	// Pi resolves a timed-out dialog by itself and says nothing.
	time.Sleep(500 * time.Millisecond)
	if answered, err := h.answer("red"); err != nil || answered {
		t.Errorf("answer after the dialog timed out = %v, %v, want it left for ordinary delivery", answered, err)
	}
	if h.logHas("ui ") {
		t.Errorf("a timed-out dialog was answered anyway:\n%s", h.fakeLog())
	}
	if err := r.stop(t); err != nil {
		t.Fatalf("Run: %v", err)
	}
}

func TestFireAndForgetRequestsAreIgnored(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.withDialogs(
		`{"type":"extension_ui_request","id":"n1","method":"notify","message":"hi"}`,
		`{"type":"extension_ui_request","id":"n2","method":"setStatus","statusKey":"x","statusText":"y"}`,
		`{"type":"extension_ui_request","id":"n3","method":"setWidget","widgetKey":"w"}`,
	)
	r := h.run()
	statetest.WaitFor(t, "the prompt", func() bool { return h.logHas("cmd prompt") })
	time.Sleep(100 * time.Millisecond)
	select {
	case got := <-h.reports:
		t.Errorf("a request that expects no reply was reported: %q", got)
	default:
	}
	if err := r.stop(t); err != nil {
		t.Fatalf("Run: %v", err)
	}
	if h.logHas("ui ") {
		t.Errorf("Pi was answered a request that expects nothing:\n%s", h.fakeLog())
	}
}

type execCall struct {
	path string
	argv []string
	env  []string
}

func (h *harness) captureExec() chan execCall {
	execs := make(chan execCall, 1)
	h.opts.execTUI = func(path string, argv, env []string) error {
		execs <- execCall{path, argv, env}
		return nil
	}
	return execs
}

func (h *harness) jump(execs chan execCall) execCall {
	h.t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	resp, err := launcher.Send(ctx, h.dir, launcher.OpTUI)
	if err != nil {
		h.t.Fatalf("Send tui: %v", err)
	}
	if !resp.OK || resp.Mode != state.ModeTUI {
		h.t.Fatalf("resp = %+v", resp)
	}
	select {
	case call := <-execs:
		return call
	case <-time.After(10 * time.Second):
		h.t.Fatal("the TUI was never started")
		return execCall{}
	}
}

func TestSwitchToTUIStopsPiAndResumesTheConversation(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.setEnv(fakeRecordEnv + "=1")
	h.withDialogs(selectDialog)
	h.opts.Prompt = "long task"
	execs := h.captureExec()
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()
	waitForListener(t, h.dir)
	h.nextReport() // a dialog is open and a turn is in flight
	statetest.WaitFor(t, "the model to be recorded", func() bool { return h.manifestAgent().ActualModel == fakeModelName })
	id := h.manifestAgent().ResumeID

	start := time.Now()
	call := h.jump(execs)
	// abort is acknowledged, so the switch must not wait out the grace periods.
	if elapsed := time.Since(start); elapsed > callGrace {
		t.Errorf("switch took %v, longer than the %v call grace", elapsed, callGrace)
	}
	if filepath.Base(call.path) != filepath.Base(h.opts.Binary) {
		t.Errorf("exec path = %q", call.path)
	}
	// The session recorded the assignment, so the TUI only resumes it.
	if joined := strings.Join(call.argv[1:], " "); joined != "--model m --thinking low --session-id "+id {
		t.Errorf("TUI argv = %q, want the session flags, no --mode rpc and no prompt", joined)
	}
	if err := <-runErr; err != nil {
		t.Fatalf("Run: %v", err)
	}

	log := h.fakeLog()
	cancelled := strings.Index(log, `"cancelled":true`)
	clear, abort, closed := strings.Index(log, "cmd clear_queue"), strings.Index(log, "cmd abort"), strings.Index(log, "stdin closed")
	if cancelled < 0 || clear < cancelled || abort < clear || closed < abort {
		t.Errorf("Pi was not stopped by cancel, clear_queue, abort, then EOF:\n%s", log)
	}
	if got := h.manifestAgent().Mode; got != state.ModeTUI {
		t.Errorf("manifest mode = %q, want tui", got)
	}
	if got := h.manifestAgent().ResumeID; got != id {
		t.Errorf("resume id changed to %q", got)
	}
	if _, err := launcher.Send(context.Background(), h.dir, launcher.OpTUI); !errors.Is(err, launcher.ErrNoLauncher) {
		t.Errorf("second Send err = %v, want ErrNoLauncher once the launcher is gone", err)
	}
	// Pi's shutdown hook marks the row stopped; the jump seeds the fresh start so
	// it never reads as a death while the TUI comes up.
	ss, err := state.LoadSessionStateAt(h.store.Root(), testSession)
	if err != nil || ss == nil || ss.Panes["agent"].State != "starting" || ss.Panes["agent"].Agent != "pi" {
		t.Errorf("row after the jump = %+v, %v; want the starting row", ss, err)
	}
	// The flag that kept Pi's own session_shutdown off the row ends with the
	// stop: a later exit of the TUI must still mark the worker stopped.
	m, err := h.store.Read(testSession)
	if err != nil {
		t.Fatal(err)
	}
	if state.TUISwitching(m, time.Now()) {
		t.Error("the switching flag outlived the jump")
	}
}

// jumpWithQueue runs a launcher whose Pi answers clear_queue with queue, jumps,
// and returns the TUI's arguments after the session flags.
func jumpWithQueue(t *testing.T, queue string, prompt string, record bool) string {
	t.Helper()
	return jumpWithCards(t, queue, "", "", prompt, record)
}

// jumpWithCards is jumpWithQueue for a worker whose extension also listed cards
// (the contents of pi-queued.json, written once the launcher runs) that Pi's
// clear_queue does not report. stale is the contents of that file when the
// launcher starts, as a previous Pi left it.
func jumpWithCards(t *testing.T, queue, cards, stale, prompt string, record bool) string {
	t.Helper()
	h := newHarness(t, "idle")
	h.setEnv(fakeQueueEnv + "=" + queue)
	if record {
		h.setEnv(fakeRecordEnv + "=1")
	}
	h.opts.Prompt = prompt
	if stale != "" {
		if err := os.WriteFile(queuedCardsPath(h.dir), []byte(stale), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	execs := h.captureExec()
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()
	waitForListener(t, h.dir)
	if cards != "" {
		if err := os.WriteFile(queuedCardsPath(h.dir), []byte(cards), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	statetest.WaitFor(t, "the model to be recorded", func() bool { return h.manifestAgent().ActualModel == fakeModelName })
	if prompt != "" {
		statetest.WaitFor(t, "the prompt", func() bool { return h.logHas("cmd prompt") })
	}
	id := h.manifestAgent().ResumeID
	call := h.jump(execs)
	if err := <-runErr; err != nil {
		t.Fatalf("Run: %v", err)
	}
	if !h.logHas("cmd abort") {
		t.Errorf("Pi was not aborted:\n%s", h.fakeLog())
	}
	prefix := "--model m --thinking low --session-id " + id
	joined := strings.Join(call.argv[1:], " ")
	if !strings.HasPrefix(joined, prefix) {
		t.Fatalf("TUI argv = %q, want it to start with %q", joined, prefix)
	}
	return strings.TrimPrefix(joined, prefix)
}

// A message that reached a streaming Pi was queued as steering. The jump clears
// the queue so it does not run after the abort, and the TUI gets its text.
func TestSwitchToTUICarriesQueuedMessagesToTheTUI(t *testing.T) {
	t.Parallel()
	got := jumpWithQueue(t, `{"steering":["also rename X","stop after tests"],"followUp":["then summarize"]}`, "long task", true)
	if want := " -- also rename X\n\nstop after tests\n\nthen summarize"; got != want {
		t.Errorf("TUI prompt = %q, want %q", got, want)
	}
}

// A card the messaging extension sent mid-turn is queued in Pi without a record
// clear_queue can return, so the extension lists it. The jump carries the cards
// after what Pi reported, and a message Pi reported too goes once.
func TestSwitchToTUICarriesTheCardsTheExtensionListed(t *testing.T) {
	t.Parallel()
	got := jumpWithCards(t, `{"steering":["also rename X"],"followUp":[]}`,
		`{"messages":["[MASTER:qm-1] stop after tests","also rename X","[MASTER:qm-1] stop after tests"]}`, "", "long task", true)
	if want := " -- also rename X\n\n[MASTER:qm-1] stop after tests\n\n[MASTER:qm-1] stop after tests"; got != want {
		t.Errorf("TUI prompt = %q, want %q", got, want)
	}
}

func TestSwitchToTUICarriesListedCardsWhenPiReportsNothing(t *testing.T) {
	t.Parallel()
	got := jumpWithCards(t, `{"steering":[],"followUp":[]}`, `{"messages":["first card","second card"]}`, "", "the assignment", false)
	if want := " -- the assignment\n\nfirst card\n\nsecond card"; got != want {
		t.Errorf("TUI prompt = %q, want %q", got, want)
	}
}

// Without a cleared queue the cards would still run, so none is carried.
func TestSwitchToTUICarriesNoListedCardsWhenClearQueueFails(t *testing.T) {
	t.Parallel()
	if got := jumpWithCards(t, "fail", `{"messages":["a card"]}`, "", "long task", true); got != "" {
		t.Errorf("TUI argv carries %q after a refused clear_queue", got)
	}
}

// A list left by a Pi that is gone is not this Pi's.
func TestLauncherDropsAStaleCardList(t *testing.T) {
	t.Parallel()
	if got := jumpWithCards(t, `{}`, "", `{"messages":["a card from an earlier run"]}`, "long task", true); got != "" {
		t.Errorf("TUI argv carries %q from a stale card list", got)
	}
}

// An unreadable list loses the cards, not the jump or the text Pi reported.
func TestSwitchToTUIGoesOnWhenTheCardListIsUnreadable(t *testing.T) {
	t.Parallel()
	got := jumpWithCards(t, `{"steering":["also rename X"]}`, `not json`, "", "long task", true)
	if want := " -- also rename X"; got != want {
		t.Errorf("TUI prompt = %q, want %q", got, want)
	}
}

// When Pi never recorded the assignment either, both go: the assignment first.
func TestSwitchToTUICarriesTheAssignmentAndTheQueuedMessages(t *testing.T) {
	t.Parallel()
	got := jumpWithQueue(t, `{"steering":["use sqlite"],"followUp":[]}`, "the assignment", false)
	if want := " -- the assignment\n\nuse sqlite"; got != want {
		t.Errorf("TUI prompt = %q, want %q", got, want)
	}
}

func TestSwitchToTUIWithAnEmptyQueueCarriesNothing(t *testing.T) {
	t.Parallel()
	for _, queue := range []string{`{"steering":[],"followUp":[]}`, `{"steering":["  "],"followUp":null}`, `{}`} {
		if got := jumpWithQueue(t, queue, "long task", true); got != "" {
			t.Errorf("queue %s: TUI argv carries %q, want nothing", queue, got)
		}
	}
}

func TestSwitchToTUICarriesNothingWhenClearQueueFails(t *testing.T) {
	t.Parallel()
	if got := jumpWithQueue(t, "fail", "long task", true); got != "" {
		t.Errorf("TUI argv carries %q after a refused clear_queue", got)
	}
}

func TestSwitchToTUICarriesNothingWhenClearQueueNeverAnswers(t *testing.T) {
	oldCall := callGrace
	callGrace = 200 * time.Millisecond
	t.Cleanup(func() { callGrace = oldCall })
	if got := jumpWithQueue(t, "silent", "long task", true); got != "" {
		t.Errorf("TUI argv carries %q after an unanswered clear_queue", got)
	}
}

// What the TUI is handed is bounded: whole messages, oldest first, within the cap.
func TestSwitchToTUICapsTheCarriedMessages(t *testing.T) {
	t.Parallel()
	big := strings.Repeat("a", 30000)
	queue, _ := json.Marshal(map[string][]string{"steering": {big, big + "b", big + "c"}})
	got := jumpWithQueue(t, string(queue), "long task", true)
	if want := " -- " + big + "\n\n" + big + "b"; got != want {
		t.Errorf("carried %d bytes, want the first two messages (%d bytes)", len(got), len(want))
	}
}

func TestSwitchToTUIPassesTheAssignmentAgainWhenPiNeverRecordedIt(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.opts.Prompt = "the assignment"
	execs := h.captureExec()
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()
	waitForListener(t, h.dir)
	statetest.WaitFor(t, "the model to be recorded", func() bool { return h.manifestAgent().ActualModel == fakeModelName })
	id := h.manifestAgent().ResumeID

	call := h.jump(execs)
	want := "--model m --thinking low --session-id " + id + " -- the assignment"
	if joined := strings.Join(call.argv[1:], " "); joined != want {
		t.Errorf("TUI argv = %q, want %q", joined, want)
	}
	if err := <-runErr; err != nil {
		t.Fatalf("Run: %v", err)
	}
}

func TestSwitchToTUIWithoutAnAssignmentStartsNothingNew(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	const id = "11111111-2222-3333-4444-555555555555"
	h.opts.ResumeID = id
	execs := h.captureExec()
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()
	waitForListener(t, h.dir)
	call := h.jump(execs)
	if joined := strings.Join(call.argv[1:], " "); joined != "--model m --thinking low --session-id "+id {
		t.Errorf("TUI argv = %q", joined)
	}
	if err := <-runErr; err != nil {
		t.Fatalf("Run: %v", err)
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
	if err := <-runErr; err == nil || !strings.Contains(err.Error(), "start Pi TUI") {
		t.Fatalf("Run err = %v", err)
	}
}

func TestUnknownCommandIsRefused(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	r := h.run()
	if _, err := launcher.Send(context.Background(), h.dir, "restart"); err == nil || !strings.Contains(err.Error(), "unknown command") {
		t.Errorf("err = %v, want an unknown-command refusal", err)
	}
	if err := r.stop(t); err != nil {
		t.Fatalf("Run after cancel: %v", err)
	}
}

func TestStopChildEscalatesToKill(t *testing.T) {
	oldCall, oldClose, oldTerm := callGrace, closeGrace, termGrace
	callGrace, closeGrace, termGrace = 100*time.Millisecond, 100*time.Millisecond, 100*time.Millisecond
	t.Cleanup(func() { callGrace, closeGrace, termGrace = oldCall, oldClose, oldTerm })

	h := newHarness(t, "deaf")
	r := &run{opts: h.opts, exit: make(chan error, 1), pending: map[string]chan response{}, conversation: "c-1"}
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
	r.stopChild(true)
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
	stdinR, stdinW := io.Pipe()
	defer stdinW.Close()
	written := make(chan string, 8)
	go func() {
		sc := bufio.NewScanner(stdinR)
		for sc.Scan() {
			written <- sc.Text()
		}
	}()
	r := &run{
		opts: h.opts, log: logFile, stdin: launcher.NewStdin(stdinW),
		pending: map[string]chan response{}, reports: make(chan report, 4),
	}
	reply := make(chan response, 1)
	r.pending["qm-1"] = reply

	huge := strings.Repeat("x", 3*maxHeldBytes)
	stream := strings.Join([]string{
		`{"type":"message_update","delta":"` + huge + `"}` + "\n",                                           // an ordinary line this large is drained, not held
		`{"id":"qm-9","type":"response","command":"get_state","success":true,"data":"` + huge + `"}` + "\n", // an oversize response is dropped
		`{"type":"extension_ui_request","id":"big","method":"editor","title":"t","prefill":"` + huge + `"}` + "\n",
		`{"id":"qm-1","type":"response","command":"get_state","success":true,"data":{"sessionFile":"/x"}}` + "\n",
		`{"type":"extension_ui_request","id":"ok","method":"select","title":"t","options":["a"]}` + "\n",
		`{"type":"response"`, // a torn final line must not wedge or panic
	}, "")
	r.readEvents(strings.NewReader(stream))

	select {
	case resp := <-reply:
		if !resp.Success || resp.Command != "get_state" {
			t.Errorf("response = %+v", resp)
		}
	default:
		t.Error("the response after the oversize lines was lost")
	}
	select {
	case line := <-written:
		if !strings.Contains(line, `"id":"big"`) || !strings.Contains(line, `"cancelled":true`) {
			t.Errorf("an oversize dialog was answered with %q, want a cancel", line)
		}
	case <-time.After(5 * time.Second):
		t.Error("an oversize dialog was left open")
	}
	r.mu.Lock()
	open := len(r.questions)
	r.mu.Unlock()
	if open != 1 {
		t.Errorf("%d questions open, want only the dialog within the bound", open)
	}
	if tail := logFile.Tail(); !strings.Contains(tail, "over") {
		t.Errorf("oversize records not logged: %q", tail)
	}
}

func TestClassify(t *testing.T) {
	t.Parallel()
	cases := map[string]string{
		`{"type":"extension_ui_request","id":"1","method":"select"}`:                 "ui",
		`{"type":"response","id":"1","command":"get_state"}`:                         "response",
		`{"id":"qm-1","type":"response","command":"prompt","success":true}`:          "response",
		`{"id":"qm-1","type":"event","payload":"x"}`:                                 "",
		`{"type":"message_update","m":"{\"type\":\"extension_ui_request\""}`:         "",
		`{"type":"agent_end","messages":[{"id":"a","type":"response"}]}`:             "",
		`{"id":"` + strings.Repeat("i", 300) + `","type":"response","success":true}`: "",
		``: "",
	}
	for line, want := range cases {
		if got := classify([]byte(line)); got != want {
			t.Errorf("classify(%.80q) = %q, want %q", line, got, want)
		}
	}
}

func TestNewConversationIDIsAUUID(t *testing.T) {
	t.Parallel()
	seen := map[string]bool{}
	for range 5 {
		id := launcher.NewUUID()
		if len(id) != 36 || id[14] != '4' || state.SanitizeResumeID(id) != id || seen[id] {
			t.Errorf("id %q is not a fresh version-4 UUID", id)
		}
		seen[id] = true
	}
}

func TestPromptRecordedReadsOnlyUserMessages(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	cases := map[string]struct {
		content string
		want    bool
	}{
		"missing file":     {"", false},
		"header only":      {`{"type":"session","id":"x"}` + "\n", false},
		"assistant first":  {`{"type":"session"}` + "\n" + `{"type":"message","message":{"role":"assistant"}}` + "\n", false},
		"user message":     {`{"type":"session"}` + "\n" + `{"type":"message","id":"1","message":{"role":"user","content":"hi"}}` + "\n", true},
		"after a huge row": {`{"type":"custom","data":"` + strings.Repeat("x", 2*maxSessionLineBytes) + `"}` + "\n" + `{"type":"message","message":{"role":"user"}}` + "\n", true},
	}
	for name, tt := range cases {
		path := filepath.Join(dir, strings.ReplaceAll(name, " ", "-")+".jsonl")
		if name != "missing file" {
			if err := os.WriteFile(path, []byte(tt.content), 0o600); err != nil {
				t.Fatal(err)
			}
		}
		r := &run{sessionFile: path}
		if got := r.promptRecorded(); got != tt.want {
			t.Errorf("%s: promptRecorded = %v, want %v", name, got, tt.want)
		}
	}
	if (&run{}).promptRecorded() {
		t.Error("an unknown session file counts as recorded")
	}
}

// The session's system prompt (role text, project note, parent brief) is a flag
// of the session, so it reaches the headless Pi as given, line breaks and quotes
// included, and the TUI a jump execs carries it again. Pi rebuilds its prompt
// from these flags on every start, so a resumed conversation depends on it.
func TestSystemPromptReachesHeadlessPiAndTheTUI(t *testing.T) {
	t.Parallel()
	const prompt = "Worker text.\n\n<project-instructions>\nUse 'make check' and \"fmt\".\n</project-instructions>"
	h := newHarness(t, "idle")
	h.opts.Args = []string{"--append-system-prompt", prompt, "--model", "m", "--thinking", "low"}
	execs := h.captureExec()
	runErr := make(chan error, 1)
	go func() { runErr <- Run(context.Background(), h.opts) }()
	waitForListener(t, h.dir)
	statetest.WaitFor(t, "the model to be recorded", func() bool { return h.manifestAgent().ActualModel == fakeModelName })
	call := h.jump(execs)
	if err := <-runErr; err != nil {
		t.Fatalf("Run: %v", err)
	}
	if log := h.fakeLog(); !strings.Contains(log, "--mode rpc --append-system-prompt "+prompt+" --model m") {
		t.Errorf("headless Pi did not get the system prompt:\n%s", log)
	}
	argv := call.argv[1:]
	if len(argv) < 2 || argv[0] != "--append-system-prompt" || argv[1] != prompt {
		t.Errorf("the TUI argv lost the system prompt: %q", argv)
	}
}

// stdinHook is Pi's stdin; every write first runs before.
type stdinHook struct{ before func() }

func (w stdinHook) Write(p []byte) (int, error) { w.before(); return len(p), nil }
func (stdinHook) Close() error                  { return nil }

// An answer whose question ended while it was being written (the dialog timed out
// in Pi) is not swallowed: the caller gets answered=false and delivers the text as
// an ordinary message.
func TestAnswerForAQuestionThatEndedMeanwhileIsAnOrdinaryMessage(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	logFile, err := launcher.OpenLog(h.dir, LogName, maxLogBytes)
	if err != nil {
		t.Fatal(err)
	}
	defer logFile.Close()
	r := &run{opts: h.opts, log: logFile, exit: make(chan error, 1), pending: map[string]chan response{}}
	r.held = launcher.NewHeld(h.dir, r.logf)
	r.stdin = launcher.NewStdin(stdinHook{before: func() { r.remove("u1") }})
	r.questions = []*question{{id: "u1", method: methodInput, q: launcher.Question{Text: "Name?"}}}
	r.held.Open("u1")

	resp, _, err := r.answer("blue")
	if err != nil || !resp.OK || resp.Answered {
		t.Fatalf("answer = %+v, %v; want ok and not answered", resp, err)
	}
	if launcher.QuestionHeld(h.dir) {
		t.Error("the held marker outlived the question")
	}
}

// A pane that closes while Pi is running a turn loses that work, and the empty
// pane shows nothing of it, so the launcher says so once. An idle Pi's close
// says nothing.
func TestClosingAWorkerMidTurnReportsIt(t *testing.T) {
	t.Parallel()
	for name, streaming := range map[string]bool{"mid-turn": true, "idle": false} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := newHarness(t, "idle")
			if streaming {
				h.opts.Env = append(h.opts.Env, fakeStreamingEnv+"=1")
			}
			var told atomic.Int32
			h.opts.ClosedMidTurn = func() { told.Add(1) }
			r := h.run()
			statetest.WaitFor(t, "Pi to report its state", func() bool { return h.manifestAgent().ActualModel == fakeModelName })
			if err := r.stop(t); err != nil {
				t.Fatalf("Run: %v", err)
			}
			want := int32(0)
			if streaming {
				want = 1
			}
			if got := told.Load(); got != want {
				t.Fatalf("ClosedMidTurn called %d times, want %d", got, want)
			}
		})
	}
}

// A Pi that has stopped reading its stdin must not keep a closed pane's launcher
// alive: the probe for a turn in flight is a write behind a pipe that is full,
// and the stop that frees it has to be reached. A Pi that reads (here, one that
// is deaf but has nothing pending) takes the same path.
func TestClosingAWorkerWhosePiStoppedReadingStillStops(t *testing.T) {
	oldCall, oldRefuse, oldClose, oldTerm, oldBusy := callGrace, refuseGrace, closeGrace, termGrace, busyGrace
	callGrace, refuseGrace, closeGrace, termGrace, busyGrace = 100*time.Millisecond, 100*time.Millisecond, 100*time.Millisecond, 100*time.Millisecond, 100*time.Millisecond
	t.Cleanup(func() {
		callGrace, refuseGrace, closeGrace, termGrace, busyGrace = oldCall, oldRefuse, oldClose, oldTerm, oldBusy
	})

	for name, size := range map[string]int{"prompt past the pipe buffer": 200 << 10, "small prompt": 100} {
		t.Run(name, func(t *testing.T) {
			h := newHarness(t, "deaf")
			h.opts.Prompt = strings.Repeat("x", size)
			h.opts.ClosedMidTurn = func() {}
			r := h.run()
			statetest.WaitFor(t, "the deaf child to be ready", func() bool { return strings.Contains(h.fakeLog(), "deaf ready") })
			time.Sleep(200 * time.Millisecond) // the first prompt is written, and stuck when it is large

			begin := time.Now()
			r.cancel()
			select {
			case <-r.done:
			case <-time.After(10 * time.Second):
				h.killFake()
				t.Fatal("Run has not returned 10s after the stop signal")
			}
			if elapsed := time.Since(begin); elapsed > 8*time.Second {
				t.Errorf("stop took %v", elapsed)
			}
		})
	}
}

// killFake ends a fake Pi a failed test left running.
func (h *harness) killFake() {
	_, rest, ok := strings.Cut(h.fakeLog(), "deaf ready pid ")
	if !ok {
		return
	}
	var pid int
	if _, err := fmt.Sscanf(rest, "%d", &pid); err == nil && pid > 1 {
		_ = syscall.Kill(pid, syscall.SIGKILL)
	}
}

// blockedStdin is a pipe to a Pi that does not read: a write waits until the
// pipe is closed.
type blockedStdin struct{ closed chan struct{} }

func (b blockedStdin) Write([]byte) (int, error) { <-b.closed; return 0, io.ErrClosedPipe }
func (b blockedStdin) Close() error              { close(b.closed); return nil }

// An answer to a Pi that does not read gives up after answerGrace, so the control
// goroutine is free to serve the next request (a jump to the TUI).
func TestAnswerToAPiThatStoppedReadingGivesUp(t *testing.T) {
	old := answerGrace
	answerGrace = 100 * time.Millisecond
	t.Cleanup(func() { answerGrace = old })

	h := newHarness(t, "idle")
	logFile, err := launcher.OpenLog(h.dir, LogName, maxLogBytes)
	if err != nil {
		t.Fatal(err)
	}
	defer logFile.Close()
	r := &run{opts: h.opts, log: logFile, exit: make(chan error, 1), pending: map[string]chan response{}}
	r.held = launcher.NewHeld(h.dir, r.logf)
	stdin := blockedStdin{closed: make(chan struct{})}
	r.stdin = launcher.NewStdin(stdin)
	r.questions = []*question{{id: "u1", method: methodInput, q: launcher.Question{Text: "Name?"}}}
	r.held.Open("u1")

	returned := make(chan error, 1)
	go func() {
		_, _, err := r.answer("blue")
		returned <- err
	}()
	select {
	case err := <-returned:
		if err == nil || !strings.Contains(err.Error(), "send the answer to Pi") {
			t.Errorf("answer err = %v, want a refusal to send", err)
		}
	case <-time.After(5 * time.Second):
		_ = stdin.Close()
		t.Fatal("answer did not return while Pi was not reading")
	}
	r.mu.Lock()
	open := len(r.questions)
	r.mu.Unlock()
	if open != 1 {
		t.Errorf("%d questions open, want the unanswered one to stay", open)
	}
	_ = stdin.Close()
}
