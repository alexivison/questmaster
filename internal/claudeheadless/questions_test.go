//go:build linux || darwin

package claudeheadless

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
)

const (
	colorQuestion = `{"questions":[{"question":"Red or blue?","header":"Color","multiSelect":false,"options":[{"label":"Red","description":"Choose red"},{"label":"Blue","description":"Choose blue"}]}]}`
	twoQuestions  = `{"questions":[` +
		`{"question":"Which color?","header":"Color","multiSelect":false,"options":[{"label":"Red"},{"label":"Blue"}]},` +
		`{"question":"Which toppings?","header":"Toppings","multiSelect":true,"options":[{"label":"Ham"},{"label":"Olives"},{"label":"Basil"}]}]}`
)

// reports collects what the launcher sends its master.
type reports struct {
	mu    sync.Mutex
	texts []string
	ch    chan string
	err   error
}

func newReports() *reports { return &reports{ch: make(chan string, 8)} }

func (r *reports) report(_ context.Context, text string) error {
	r.mu.Lock()
	r.texts = append(r.texts, text)
	err := r.err
	r.mu.Unlock()
	r.ch <- text
	return err
}

func (r *reports) next(t *testing.T) string {
	t.Helper()
	select {
	case text := <-r.ch:
		return text
	case <-time.After(10 * time.Second):
		t.Fatal("no report reached the master")
		return ""
	}
}

func (r *reports) count() int {
	r.mu.Lock()
	defer r.mu.Unlock()
	return len(r.texts)
}

// startRun runs the launcher in the background and stops it with the test.
func startRun(t *testing.T, h *harness) <-chan error {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- Run(ctx, h.opts); close(done) }()
	t.Cleanup(func() {
		cancel()
		select {
		case <-done:
		case <-time.After(15 * time.Second):
			t.Error("the launcher did not stop")
		}
	})
	return done
}

// askHarness runs a fake Claude that asks the given tool inputs on its first turn.
func askHarness(t *testing.T, mode string, inputs ...string) (*harness, *reports) {
	t.Helper()
	h := newHarness(t, mode)
	h.opts.Env = append(h.opts.Env, "QM_FAKE_ASK=["+strings.Join(inputs, ",")+"]")
	h.opts.Prompt = "start"
	rep := newReports()
	h.opts.Report = rep.report
	startRun(t, h)
	return h, rep
}

func answersOf(t *testing.T, updated map[string]any) map[string]string {
	t.Helper()
	raw, _ := updated["answers"].(map[string]any)
	out := make(map[string]string, len(raw))
	for k, v := range raw {
		out[k], _ = v.(string)
	}
	return out
}

// responses returns the control_response lines the fake Claude has received.
func (h *harness) responses() []map[string]any {
	var out []map[string]any
	for _, line := range strings.Split(h.fakeLog(), "\n") {
		if rest, ok := strings.CutPrefix(line, "response "); ok {
			var m map[string]any
			if json.Unmarshal([]byte(rest), &m) == nil {
				out = append(out, m)
			}
		}
	}
	return out
}

func decision(t *testing.T, resp map[string]any) (requestID string, behavior string, updated map[string]any) {
	t.Helper()
	inner, _ := resp["response"].(map[string]any)
	requestID, _ = inner["request_id"].(string)
	body, _ := inner["response"].(map[string]any)
	behavior, _ = body["behavior"].(string)
	updated, _ = body["updatedInput"].(map[string]any)
	return requestID, behavior, updated
}

func TestQuestionIsReportedAndAnsweredByLabelOrNumber(t *testing.T) {
	t.Parallel()
	for _, answer := range []string{"Blue", "blue", "2", "  2\n"} {
		t.Run(strings.TrimSpace(answer), func(t *testing.T) {
			t.Parallel()
			h, rep := askHarness(t, "ask", colorQuestion)
			report := rep.next(t)
			for _, want := range []string{"Red or blue?", "[Color]", "1. Red - Choose red", "2. Blue - Choose blue", "questmaster send " + testSession} {
				if !strings.Contains(report, want) {
					t.Errorf("report lacks %q:\n%s", want, report)
				}
			}
			ok, err := launcher.Answer(context.Background(), h.dir, answer)
			if err != nil || !ok {
				t.Fatalf("Answer = %v, %v", ok, err)
			}
			waitFor(t, "Claude's control_response", func() bool { return len(h.responses()) == 1 })
			id, behavior, updated := decision(t, h.responses()[0])
			if id != "req-1" || behavior != "allow" {
				t.Fatalf("decision = %q %q", id, behavior)
			}
			answers := answersOf(t, updated)
			if answers["Red or blue?"] != "Blue" {
				t.Fatalf("answers = %v, want Blue for the question", answers)
			}
			if _, kept := updated["questions"]; !kept {
				t.Errorf("updatedInput dropped the original questions: %v", updated)
			}
			// The answered question is closed: the next message is ordinary.
			if ok, err := launcher.Answer(context.Background(), h.dir, "again"); err != nil || ok {
				t.Fatalf("a closed question took another answer: %v, %v", ok, err)
			}
		})
	}
}

func TestFreeTextAnswerPassesThrough(t *testing.T) {
	t.Parallel()
	h, rep := askHarness(t, "ask", colorQuestion)
	rep.next(t)
	if ok, err := launcher.Answer(context.Background(), h.dir, "Green, actually"); err != nil || !ok {
		t.Fatalf("Answer = %v, %v", ok, err)
	}
	waitFor(t, "Claude's control_response", func() bool { return len(h.responses()) == 1 })
	_, _, updated := decision(t, h.responses()[0])
	if got := answersOf(t, updated)["Red or blue?"]; got != "Green, actually" {
		t.Fatalf("answer = %q", got)
	}
}

func TestNoOpenQuestionMeansAnOrdinaryMessage(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	startRun(t, h)
	waitFor(t, "the launcher to answer that nothing is open", func() bool {
		ok, err := launcher.Answer(context.Background(), h.dir, "hello")
		return err == nil && !ok && launcher.ChildPID(h.dir) != 0
	})
}

func TestWrongAnswerCountIsRefusedAndTheQuestionStaysOpen(t *testing.T) {
	t.Parallel()
	h, rep := askHarness(t, "ask", twoQuestions)
	report := rep.next(t)
	for _, want := range []string{"Question 1 [Color]: Which color?", "Question 2 [Toppings]: Which toppings?", "one answer per line"} {
		if !strings.Contains(report, want) {
			t.Errorf("report lacks %q:\n%s", want, report)
		}
	}
	ok, err := launcher.Answer(context.Background(), h.dir, "Red")
	if err == nil || ok || !strings.Contains(err.Error(), "expected 2 answers") {
		t.Fatalf("one line for two questions: ok=%v err=%v", ok, err)
	}
	if len(h.responses()) != 0 {
		t.Fatalf("a refused answer reached Claude: %v", h.responses())
	}
	ok, err = launcher.Answer(context.Background(), h.dir, "1\nham, 3, Pineapple")
	if err != nil || !ok {
		t.Fatalf("Answer = %v, %v", ok, err)
	}
	waitFor(t, "Claude's control_response", func() bool { return len(h.responses()) == 1 })
	_, _, updated := decision(t, h.responses()[0])
	answers := answersOf(t, updated)
	if answers["Which color?"] != "Red" || answers["Which toppings?"] != "Ham, Basil, Pineapple" {
		t.Errorf("answers = %v", answers)
	}
}

func TestSecondQuestionWaitsForItsTurnAndIsReportedThen(t *testing.T) {
	t.Parallel()
	second := `{"questions":[{"question":"Large or small?","options":[{"label":"Large"},{"label":"Small"}]}]}`
	h, rep := askHarness(t, "ask", colorQuestion, second)
	if first := rep.next(t); !strings.Contains(first, "Red or blue?") {
		t.Fatalf("first report = %s", first)
	}
	time.Sleep(200 * time.Millisecond)
	if rep.count() != 1 {
		t.Fatalf("the queued question was reported early: %d reports", rep.count())
	}
	if ok, err := launcher.Answer(context.Background(), h.dir, "Red"); err != nil || !ok {
		t.Fatalf("Answer 1 = %v, %v", ok, err)
	}
	if next := rep.next(t); !strings.Contains(next, "Large or small?") {
		t.Fatalf("second report = %s", next)
	}
	if ok, err := launcher.Answer(context.Background(), h.dir, "small"); err != nil || !ok {
		t.Fatalf("Answer 2 = %v, %v", ok, err)
	}
	waitFor(t, "both responses", func() bool { return len(h.responses()) == 2 })
	id1, _, _ := decision(t, h.responses()[0])
	id2, _, upd2 := decision(t, h.responses()[1])
	if id1 != "req-1" || id2 != "req-2" {
		t.Fatalf("answers went to %q then %q, want req-1 then req-2", id1, id2)
	}
	if got := answersOf(t, upd2)["Large or small?"]; got != "Small" {
		t.Fatalf("second answer = %q", got)
	}
}

func TestOrdinaryPermissionRequestsAreAllowedWithoutHoldingThem(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "perm")
	h.opts.Prompt = "start"
	rep := newReports()
	h.opts.Report = rep.report
	startRun(t, h)
	waitFor(t, "both requests to be allowed", func() bool { return len(h.responses()) == 2 })
	seen := map[string]bool{}
	for _, resp := range h.responses() {
		id, behavior, updated := decision(t, resp)
		if behavior != "allow" || updated != nil {
			t.Errorf("request %s: behavior %q updatedInput %v; want a bare allow", id, behavior, updated)
		}
		seen[id] = true
	}
	if !seen["req-big"] || !seen["req-small"] {
		t.Fatalf("answered %v, want the oversize Write and the small Bash request", seen)
	}
	if rep.count() != 0 {
		t.Fatalf("an ordinary permission request was reported as a question: %v", rep.texts)
	}
}

func TestJumpToTheTUIWithAQuestionOpenInterruptsIt(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "ask")
	h.opts.Env = append(h.opts.Env, "QM_FAKE_ASK=["+colorQuestion+"]")
	h.opts.Prompt = "start"
	rep := newReports()
	h.opts.Report = rep.report
	execed := make(chan execCall, 1)
	h.opts.execTUI = func(path string, argv, env []string) error {
		execed <- execCall{path, argv, env}
		return nil
	}
	runErr := startRun(t, h)
	rep.next(t)

	if _, err := launcher.Send(context.Background(), h.dir, launcher.OpTUI); err != nil {
		t.Fatalf("Send tui with a question open: %v", err)
	}
	call := <-execed
	if joined := strings.Join(call.argv[1:], " "); !strings.HasSuffix(joined, "--resume "+fakeSession) {
		t.Errorf("TUI argv = %q", joined)
	}
	if err := <-runErr; err != nil {
		t.Fatalf("Run: %v", err)
	}
	if log := h.fakeLog(); !strings.Contains(log, "control interrupt") || len(h.responses()) != 0 {
		t.Errorf("the open question was not interrupted (or was answered):\n%s", log)
	}
	if got := h.manifestAgent().Mode; got != "tui" {
		t.Errorf("mode = %q, want tui", got)
	}
}

func TestCancelledQuestionIsForgottenAndTheNextOneReported(t *testing.T) {
	t.Parallel()
	logFile, err := launcher.OpenLog(t.TempDir(), LogName, maxLogBytes)
	if err != nil {
		t.Fatal(err)
	}
	defer logFile.Close()
	rep := newReports()
	r := &run{opts: Options{SessionID: testSession, Report: rep.report}, log: logFile, settled: make(chan struct{}, 1)}
	ask := func(id, q string) string {
		return `{"type":"control_request","request_id":"` + id + `","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[{"question":"` + q + `","options":[{"label":"Yes"}]}]}}}` + "\n"
	}
	r.readEvents(strings.NewReader(ask("r1", "First?") + ask("r2", "Second?")))
	if first := rep.next(t); !strings.Contains(first, "First?") {
		t.Fatalf("first report = %s", first)
	}
	// Reports go out on their own goroutines, so the cancel waits for the first
	// one to arrive: the master reads them in the order they were asked.
	r.readEvents(strings.NewReader(`{"type":"control_cancel_request","request_id":"r1"}` + "\n"))
	if next := rep.next(t); !strings.Contains(next, "Second?") {
		t.Fatalf("after the first was cancelled the report was %s", next)
	}
	r.mu.Lock()
	open := len(r.questions)
	r.mu.Unlock()
	if open != 1 {
		t.Fatalf("%d questions open, want the second only", open)
	}
	// The end of the turn closes whatever is left.
	r.readEvents(strings.NewReader(`{"type":"result","subtype":"success"}` + "\n"))
	r.mu.Lock()
	open = len(r.questions)
	r.mu.Unlock()
	if open != 0 {
		t.Fatalf("%d questions open after the turn ended", open)
	}
}

func TestQuestionsAreBoundedAndTheReportFailureIsSurvived(t *testing.T) {
	t.Parallel()
	var inputs []string
	for i := 0; i < maxOpenQuestions+2; i++ {
		inputs = append(inputs, `{"questions":[{"question":"Q`+string(rune('a'+i))+`?","options":[{"label":"Yes"}]}]}`)
	}
	h := newHarness(t, "ask")
	h.opts.Env = append(h.opts.Env, "QM_FAKE_ASK=["+strings.Join(inputs, ",")+"]")
	h.opts.Prompt = "start"
	rep := newReports()
	rep.err = context.DeadlineExceeded // the master cannot be reached
	h.opts.Report = rep.report
	startRun(t, h)
	rep.next(t)
	// Requests past the bound are refused at once, so Claude is not left hanging.
	waitFor(t, "the surplus questions to be refused", func() bool { return len(h.responses()) == 2 })
	for _, resp := range h.responses() {
		if _, behavior, _ := decision(t, resp); behavior != "deny" {
			t.Errorf("surplus question got %q, want deny", behavior)
		}
	}
	// The question stays answerable although its report failed.
	if ok, err := launcher.Answer(context.Background(), h.dir, "yes"); err != nil || !ok {
		t.Fatalf("Answer after a failed report = %v, %v", ok, err)
	}
}

func TestMalformedQuestionIsAllowedUnanswered(t *testing.T) {
	t.Parallel()
	h, rep := askHarness(t, "ask", `{"questions":[]}`)
	waitFor(t, "the empty question to be allowed", func() bool { return len(h.responses()) == 1 })
	if _, behavior, updated := decision(t, h.responses()[0]); behavior != "allow" || updated != nil {
		t.Fatalf("behavior %q updated %v", behavior, updated)
	}
	if rep.count() != 0 {
		t.Fatalf("an empty question was reported: %v", rep.texts)
	}
}

func TestClassifyPermissionEvents(t *testing.T) {
	t.Parallel()
	cases := map[string]string{
		`{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash"}}`: "request",
		`{"type":"control_request","request_id":"r1","request":{"subtype":"interrupt"}}`:                       "",
		`{"type":"control_cancel_request","request_id":"r1"}`:                                                  "cancel",
		`{"type":"result","subtype":"success"}`:                                                                "result",
		`{"type":"control_response","response":{}}`:                                                            "response",
	}
	for line, want := range cases {
		if got := classify([]byte(line)); got != want {
			t.Errorf("classify(%s) = %q, want %q", line, got, want)
		}
	}
	if got := jsonString([]byte(`{"type":"control_cancel_request","request_id":"abc-1"}`), `"request_id":"`); got != "abc-1" {
		t.Errorf("jsonString = %q", got)
	}
	if got := jsonString([]byte(`{"request_id":"a\"b"}`), `"request_id":"`); got != "" {
		t.Errorf("escaped value = %q, want none", got)
	}
}

// A question stays open until Claude has the answer: if the write fails, the
// answer was not delivered and the question can be answered again.
func TestAnAnswerThatCannotBeSentLeavesTheQuestionOpen(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	logFile, err := launcher.OpenLog(h.dir, LogName, maxLogBytes)
	if err != nil {
		t.Fatal(err)
	}
	defer logFile.Close()
	r := &run{opts: h.opts, log: logFile, exit: make(chan error, 1)}
	if err := r.start(); err != nil {
		t.Fatal(err)
	}
	defer r.stopChild(false)
	r.closeStdin() // Claude can no longer be written to
	r.questions = []*question{{
		requestID: "r1", keys: []string{"Color?"}, input: json.RawMessage(`{"questions":[{"question":"Color?"}]}`),
		qs: []launcher.Question{{Text: "Color?", Options: []launcher.Option{{Label: "Red"}}}},
	}}
	if _, _, err := r.answer("Red"); err == nil || !strings.Contains(err.Error(), "send the answer to Claude") {
		t.Fatalf("answer = %v, want the failed write reported", err)
	}
	r.mu.Lock()
	open := len(r.questions)
	r.mu.Unlock()
	if open != 1 {
		t.Fatalf("%d questions open after a failed answer, want it kept", open)
	}
}

// Reports reach the master in the order the questions were asked, even when the
// first is slow to send.
func TestReportsLeaveInTheOrderTheQuestionsWereAsked(t *testing.T) {
	t.Parallel()
	logFile, err := launcher.OpenLog(t.TempDir(), LogName, maxLogBytes)
	if err != nil {
		t.Fatal(err)
	}
	defer logFile.Close()
	release := make(chan struct{})
	var mu sync.Mutex
	var order []string
	sent := make(chan struct{}, 4)
	r := &run{opts: Options{SessionID: testSession, Report: func(_ context.Context, text string) error {
		<-release // the first report is slow
		mu.Lock()
		order = append(order, text)
		mu.Unlock()
		sent <- struct{}{}
		return nil
	}}, log: logFile}
	for _, text := range []string{"First?", "Second?", "Third?"} {
		r.mu.Lock()
		r.questions = []*question{{qs: []launcher.Question{{Text: text}}}}
		r.mu.Unlock()
		r.reportHead()
	}
	close(release)
	for range 3 {
		select {
		case <-sent:
		case <-time.After(5 * time.Second):
			t.Fatal("reports were not sent")
		}
	}
	mu.Lock()
	defer mu.Unlock()
	for i, want := range []string{"First?", "Second?", "Third?"} {
		if !strings.Contains(order[i], want) {
			t.Fatalf("report %d = %q, want %q (order %q)", i, order[i], want, order)
		}
	}
}
