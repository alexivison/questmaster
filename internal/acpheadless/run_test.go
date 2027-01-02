//go:build linux || darwin

package acpheadless

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/acp"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/state/statetest"
)

const workerID = "qm-1700000000"

var fakeBinary string

// TestMain builds the fake agent once; each test runs its own link to it, so
// each has its own log.
func TestMain(m *testing.M) {
	dir, err := os.MkdirTemp("", "qm-fakeacp-")
	if err != nil {
		panic(err)
	}
	fakeBinary = filepath.Join(dir, "fakeacp")
	build := exec.Command("go", "build", "-buildvcs=false", "-o", fakeBinary, "../../cmd/testdata/fakeacp")
	if out, err := build.CombinedOutput(); err != nil {
		panic(fmt.Sprintf("build the fake agent: %v\n%s", err, out))
	}
	code := m.Run()
	os.RemoveAll(dir)
	os.Exit(code)
}

type recorded struct {
	action string
	fields map[string]any
}

type harness struct {
	t     *testing.T
	opts  Options
	store *state.Store
	dir   string // the fake's
	run   string // the runtime directory

	mu      sync.Mutex
	events  []recorded
	reports []string

	cancel context.CancelFunc
	done   chan error
}

func testProfile() *acp.Profile {
	return &acp.Profile{
		Args: func(home string) []string { return []string{"acp", "--gemini_dir=" + home} },
		SessionMeta: func(prompt string) map[string]any {
			return map[string]any{"append": prompt}
		},
		Tool: func(name string, args map[string]any) acp.ToolCall {
			switch name {
			case "run_command":
				return acp.ToolCall{Name: "bash", Args: map[string]any{"command": args["CommandLine"]}}
			case "invoke_subagent":
				return acp.ToolCall{Name: "Agent", Subagent: &acp.Subagent{Type: "researcher", Task: "Look around."}}
			}
			return acp.ToolCall{Name: name, Args: args}
		},
	}
}

func newHarness(t *testing.T) *harness {
	t.Helper()
	root := statetest.ShortDir(t, "qma")
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	if err := store.Create(state.Manifest{
		SessionID: workerID,
		Agents:    []state.AgentManifest{{Name: "example", Role: "agent", Mode: state.ModeHeadless}},
	}); err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	binary := filepath.Join(dir, "fakeacp")
	if err := os.Link(fakeBinary, binary); err != nil {
		data, readErr := os.ReadFile(fakeBinary)
		if readErr != nil {
			t.Fatal(readErr)
		}
		if err := os.WriteFile(binary, data, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	h := &harness{t: t, store: store, dir: dir, run: statetest.ShortDir(t, "qmar")}
	h.opts = Options{
		Agent: "example", ResumeKey: "example_session_id", DisplayName: "Example", Profile: testProfile(),
		Binary: binary, RuntimeDir: h.run, Home: filepath.Join(root, workerID, "acp"), SessionID: workerID,
		Store: store, Questmaster: "/nonexistent/qm", SystemPrompt: "You are a worker.",
		Report: func(_ context.Context, text string) error {
			h.mu.Lock()
			defer h.mu.Unlock()
			h.reports = append(h.reports, text)
			return nil
		},
		Emit: func(action string, payload []byte) {
			var fields map[string]any
			if err := json.Unmarshal(payload, &fields); err != nil {
				t.Errorf("payload of %s: %v", action, err)
			}
			h.mu.Lock()
			defer h.mu.Unlock()
			h.events = append(h.events, recorded{action, fields})
		},
	}
	t.Cleanup(func() {
		if t.Failed() {
			data, _ := os.ReadFile(filepath.Join(h.run, LogName))
			t.Logf("launcher log:\n%s\nfake log:\n%s\nevents: %v", data, h.log(), h.actions())
		}
	})
	return h
}

func (h *harness) start() {
	h.t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	h.cancel, h.done = cancel, make(chan error, 1)
	opts := h.opts
	go func() { h.done <- Run(ctx, opts) }()
	h.t.Cleanup(cancel)
}

func (h *harness) stop() error {
	h.t.Helper()
	h.cancel()
	return h.wait()
}

func (h *harness) wait() error {
	h.t.Helper()
	select {
	case err := <-h.done:
		return err
	case <-time.After(30 * time.Second):
		h.t.Fatal("the launcher did not end")
		return nil
	}
}

func (h *harness) log() string {
	data, _ := os.ReadFile(filepath.Join(h.dir, "fake-acp.log"))
	return string(data)
}

func (h *harness) waitLog(want string) {
	h.t.Helper()
	statetest.WaitFor(h.t, "the fake log to show "+want, func() bool { return strings.Contains(h.log(), want) })
}

// recordedAs returns the payloads of every event of action so far.
func (h *harness) recordedAs(action string) []map[string]any {
	h.mu.Lock()
	defer h.mu.Unlock()
	var out []map[string]any
	for _, e := range h.events {
		if e.action == action {
			out = append(out, e.fields)
		}
	}
	return out
}

func (h *harness) actions() []string {
	h.mu.Lock()
	defer h.mu.Unlock()
	var out []string
	for _, e := range h.events {
		out = append(out, e.action)
	}
	return out
}

// waitEvent waits for the nth event of action and returns its payload.
func (h *harness) waitEvent(action string, n int) map[string]any {
	h.t.Helper()
	statetest.WaitFor(h.t, fmt.Sprintf("event %s #%d", action, n), func() bool { return len(h.recordedAs(action)) >= n })
	return h.recordedAs(action)[n-1]
}

func (h *harness) send(text string) {
	h.t.Helper()
	statetest.WaitFor(h.t, "the launcher's socket", func() bool {
		return launcher.SendMessage(context.Background(), h.run, text, nil) == nil
	})
}

func content(fields map[string]any) string {
	message, _ := fields["message"].(map[string]any)
	text, _ := message["content"].(string)
	return text
}

func TestFirstTurnAndResume(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.opts.Prompt, h.opts.Model, h.opts.ReasoningEffort = "first assignment", "other-model", "low"
	h.start()
	settled := h.waitEvent("agent_settled", 1)
	if got := content(settled); got != "GOT first assignment" || settled["stopReason"] != nil {
		t.Fatalf("agent_settled = %v", settled)
	}
	if context, _ := settled["context"].(map[string]any); context["tokens"] != float64(1200) || context["context_window"] != float64(100000) {
		t.Fatalf("context = %v", settled["context"])
	}
	want := []string{"session_start", "before_agent_start", "agent_start", "thinking", "agent_settled"}
	if got := h.actions(); !slices.Equal(got, want) {
		t.Fatalf("events = %v, want %v", got, want)
	}
	if prompt := h.recordedAs("before_agent_start")[0]["prompt"]; prompt != "first assignment" {
		t.Fatalf("prompt = %v", prompt)
	}
	for _, line := range []string{"set model=other-model", "set thought_level=low", `meta={"append":"You are a worker."}`} {
		h.waitLog(line)
	}
	m, err := h.store.Read(workerID)
	if err != nil {
		t.Fatal(err)
	}
	conversation := m.Agents[0].ResumeID
	model, effort := m.ActualAgentRuntime()
	if conversation == "" || m.ExtraString("example_session_id") != conversation || model != "other-model" || effort != "low" {
		t.Fatalf("manifest = resume %q model %q effort %q", conversation, model, effort)
	}
	if err := h.stop(); err != nil {
		t.Fatalf("Run: %v", err)
	}
	h.waitLog("stdin closed")
	if got := h.actions(); got[len(got)-1] != "session_shutdown" {
		t.Fatalf("events = %v, want session_shutdown last", got)
	}

	// The same home resumes the conversation, with no prompt and no replay.
	h.opts.Prompt, h.opts.ResumeID = "", conversation
	h.events = nil
	h.start()
	if start := h.waitEvent("session_start", 1); start["start_reason"] != "resume" {
		t.Fatalf("session_start = %v", start)
	}
	h.waitLog("session/resume " + conversation + ` meta={"append":"You are a worker."}`)
	h.send("back again")
	if got := content(h.waitEvent("agent_settled", 1)); got != "GOT back again" {
		t.Fatalf("after resume = %q", got)
	}
	if err := h.stop(); err != nil {
		t.Fatalf("Run: %v", err)
	}
}

func TestUnknownConversationFailsTheLaunch(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.opts.ResumeID = "gone"
	h.start()
	if err := h.wait(); err == nil || !strings.Contains(err.Error(), "Failed to read session gone") {
		t.Fatalf("Run = %v", err)
	}
	if strings.Contains(h.log(), "session/new") {
		t.Fatal("a failed resume started a new conversation")
	}
}

func TestToolsPermissionsAndSubagents(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.start()
	h.send("RUN-TOOL")
	settled := h.waitEvent("agent_settled", 1)
	if content(settled) != "Ran it." {
		t.Fatalf("agent_settled = %v", settled)
	}
	h.waitLog(`permission: {"outcome":{"optionId":"yes","outcome":"selected"}}`)
	if say := h.recordedAs("say"); len(say) != 1 || content(say[0]) != "Running a command." {
		t.Fatalf("say = %v", say)
	}
	start, end := h.recordedAs("tool_execution_start"), h.recordedAs("tool_execution_end")
	if len(start) != 1 || len(end) != 1 || start[0]["tool_name"] != "bash" || start[0]["tool_call_id"] != end[0]["tool_call_id"] {
		t.Fatalf("tool events = %v, %v", start, end)
	}
	if args, _ := start[0]["args"].(map[string]any); args["command"] != "echo hello" {
		t.Fatalf("args = %v", start[0]["args"])
	}

	h.send("SUB-AGENT")
	h.waitEvent("agent_settled", 2)
	started, stopped := h.recordedAs("subagent_start"), h.recordedAs("subagent_stop")
	if len(started) != 1 || len(stopped) != 1 || started[0]["subagent_id"] != stopped[0]["subagent_id"] || started[0]["agent_type"] != "researcher" {
		t.Fatalf("subagent events = %v, %v", started, stopped)
	}
	if err := h.stop(); err != nil {
		t.Fatalf("Run: %v", err)
	}
}

// A message sent mid-turn goes to the agent at once, which answers the earlier
// prompt early. The turn ends only with the last one.
func TestMidTurnMessagesSteerAndInterruptCancels(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.start()
	h.send("HANG one")
	h.waitEvent("tool_execution_start", 1)
	h.send("HANG two")
	h.waitEvent("tool_execution_start", 2)
	if got := h.recordedAs("agent_settled"); len(got) != 0 {
		t.Fatalf("the turn ended on the earlier prompt's early response: %v", got)
	}
	h.send("wrap up")
	if got := content(h.waitEvent("agent_settled", 1)); got != "GOT wrap up" {
		t.Fatalf("agent_settled = %q", got)
	}
	if n := len(h.recordedAs("agent_start")); n != 1 {
		t.Fatalf("agent_start recorded %d times for one turn", n)
	}

	interrupt := func() launcher.Response {
		resp, err := launcher.Send(context.Background(), h.run, launcher.OpInterrupt)
		if err != nil {
			t.Fatal(err)
		}
		return resp
	}
	if resp := interrupt(); resp.Outcome != launcher.OutcomeIdle {
		t.Fatalf("interrupt while idle = %+v", resp)
	}
	h.send("HANG three")
	h.waitEvent("tool_execution_start", 3)
	if resp := interrupt(); resp.Outcome != launcher.OutcomeInterrupted {
		t.Fatalf("interrupt = %+v", resp)
	}
	if settled := h.waitEvent("agent_settled", 2); settled["stopReason"] != "aborted" {
		t.Fatalf("agent_settled = %v", settled)
	}
	h.send("still there")
	if got := content(h.waitEvent("agent_settled", 3)); got != "GOT still there" {
		t.Fatalf("after the interrupt = %q", got)
	}
	if err := h.stop(); err != nil {
		t.Fatalf("Run: %v", err)
	}
}

func TestQuestionIsHeldUntilAnswered(t *testing.T) {
	t.Parallel()
	for name, test := range map[string]struct{ answer, want string }{
		"an option":  {"blue", `{"action":"accept","content":{"q1":"2"}}`},
		"by number":  {"1", `{"action":"accept","content":{"q1":"1"}}`},
		"free words": {"green, please", `{"action":"accept","content":{"q1_other":"green, please"}}`},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := newHarness(t)
			h.start()
			h.send("ASK-QUESTION")
			h.waitEvent("waiting_for_user", 1)
			statetest.WaitFor(t, "the held-question marker", func() bool { return launcher.QuestionHeld(h.run) })
			h.mu.Lock()
			report := h.reports[0]
			h.mu.Unlock()
			for _, part := range []string{"Which colour?", "1. red", "2. blue", "questmaster send " + workerID} {
				if !strings.Contains(report, part) {
					t.Fatalf("report lacks %q:\n%s", part, report)
				}
			}
			resp, err := launcher.Send(context.Background(), h.run, launcher.OpInterrupt)
			if err != nil || resp.Outcome != launcher.OutcomeRefused {
				t.Fatalf("interrupt on a question = %+v, %v", resp, err)
			}
			answered, err := launcher.Answer(context.Background(), h.run, test.answer)
			if err != nil || !answered {
				t.Fatalf("answer = %v, %v", answered, err)
			}
			h.waitLog("elicitation: " + test.want)
			h.waitEvent("agent_settled", 1)
			if len(h.recordedAs("ui_prompt_end")) != 1 || launcher.QuestionHeld(h.run) {
				t.Fatalf("the question did not close: %v", h.actions())
			}
			if err := h.stop(); err != nil {
				t.Fatalf("Run: %v", err)
			}
		})
	}
}

func TestFailedTurnAndExitingAgent(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.start()
	h.send("FAIL-TURN")
	settled := h.waitEvent("agent_settled", 1)
	if message, _ := settled["errorMessage"].(string); settled["stopReason"] != "error" || !strings.Contains(message, "the fake quota is used up") {
		t.Fatalf("agent_settled = %v", settled)
	}
	h.send("DIE")
	if err := h.wait(); err == nil || !strings.Contains(err.Error(), "fake agent dying") {
		t.Fatalf("Run = %v", err)
	}
}

func TestStopMidTurnCancelsAndClosesStdin(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	closed := make(chan struct{}, 1)
	h.opts.ClosedMidTurn = func() { closed <- struct{}{} }
	h.start()
	h.send("HANG")
	h.waitEvent("tool_execution_start", 1)
	if err := h.stop(); err != nil {
		t.Fatalf("Run: %v", err)
	}
	select {
	case <-closed:
	default:
		t.Fatal("ClosedMidTurn was not called")
	}
	h.waitLog("cancel")
	h.waitLog("stdin closed")
}
