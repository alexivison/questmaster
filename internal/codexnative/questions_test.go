//go:build linux || darwin

package codexnative

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/codexnative/fakecodex"
	"github.com/alexivison/questmaster/internal/launcher"
)

// Server-request shapes follow codex-rs/app-server-protocol (rust-v0.172.0):
// item/tool/requestUserInput (v2/item.rs), mcpServer/elicitation/request
// (v2/mcp.rs) and the approval requests.

const userInputAsk = `{"threadId":"thread-fake-1","turnId":"turn-1","itemId":"call-1","isBlocking":true,"questions":[
	{"id":"target","header":"Scope","question":"Which target?","isOther":true,"isSecret":false,
	 "options":[{"label":"Staging","description":"safe"},{"label":"Prod","description":"live"}]}]}`

const twoQuestionsAsk = `{"threadId":"thread-fake-1","turnId":"turn-1","itemId":"call-2","questions":[
	{"id":"name","header":"","question":"Name?","options":null},
	{"id":"size","header":"","question":"Size?","options":[{"label":"small","description":""}]}]}`

func ask(method, params string) fakecodex.Ask {
	return fakecodex.Ask{Method: method, Params: json.RawMessage(params)}
}

func (f *headlessFixture) waitReports(n int) []string {
	f.t.Helper()
	waitUntil(f.t, "a report", func() bool { return len(f.reportTexts()) >= n })
	return f.reportTexts()
}

// records is what the fake has received so far; none before it exists.
func (f *headlessFixture) records() []fakecodex.Record {
	if fake := f.fakeP.Load(); fake != nil {
		return fake.Records()
	}
	return nil
}

func (f *headlessFixture) turnActive() bool {
	fake := f.fakeP.Load()
	return fake != nil && fake.Active()
}

func (f *headlessFixture) answer(text string) (bool, error) {
	f.t.Helper()
	ctx, cancel := context.WithTimeout(f.t.Context(), 5*time.Second)
	defer cancel()
	return launcher.Answer(ctx, f.dir, text)
}

// reply returns the client's answer to the server request of method.
func (f *headlessFixture) reply(method string) json.RawMessage {
	f.t.Helper()
	var got json.RawMessage
	waitUntil(f.t, "the reply to "+method, func() bool {
		for _, r := range f.records() {
			if r.Asked == method {
				got = r.Reply
				return true
			}
		}
		return false
	})
	return got
}

func TestHeadlessUserInputQuestionIsReportedAndAnswered(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Ask: []fakecodex.Ask{ask("item/tool/requestUserInput", userInputAsk)}}, "idle-server")
	f.opts.Prompt = "deploy"
	f.run()

	report := f.waitReports(1)[0]
	for _, want := range []string{"Which target?", "[Scope]", "1. Staging - safe", "2. Prod - live", "questmaster send " + headlessSession} {
		if !strings.Contains(report, want) {
			t.Errorf("report lacks %q:\n%s", want, report)
		}
	}
	// The turn waits: Codex has had no answer.
	if !f.turnActive() {
		t.Error("the turn ended before the question was answered")
	}
	if answered, err := f.answer("2"); err != nil || !answered {
		t.Fatalf("Answer = %v, %v", answered, err)
	}
	if got := string(f.reply("item/tool/requestUserInput")); got != `{"answers":{"target":{"answers":["Prod"]}}}` {
		t.Errorf("reply = %s", got)
	}
	waitUntil(t, "the turn to end", func() bool { return !f.turnActive() })
	// Nothing is open now, so a message is an ordinary one.
	if answered, err := f.answer("thanks"); err != nil || answered {
		t.Errorf("Answer with none open = %v, %v", answered, err)
	}
	if len(f.reportTexts()) != 1 {
		t.Errorf("reports = %d", len(f.reportTexts()))
	}
}

func TestHeadlessFreeTextAnswerPassesThrough(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Ask: []fakecodex.Ask{ask("item/tool/requestUserInput", userInputAsk)}}, "idle-server")
	f.opts.Prompt = "deploy"
	f.run()
	f.waitReports(1)
	if answered, err := f.answer("the canary ring"); err != nil || !answered {
		t.Fatalf("Answer = %v, %v", answered, err)
	}
	if got := string(f.reply("item/tool/requestUserInput")); got != `{"answers":{"target":{"answers":["the canary ring"]}}}` {
		t.Errorf("reply = %s", got)
	}
}

func TestHeadlessSeveralQuestionsNeedOneAnswerEach(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Ask: []fakecodex.Ask{ask("item/tool/requestUserInput", twoQuestionsAsk)}}, "idle-server")
	f.opts.Prompt = "go"
	f.run()
	report := f.waitReports(1)[0]
	if !strings.Contains(report, "answers to 2 questions") || !strings.Contains(report, "one answer per line") {
		t.Errorf("report = %s", report)
	}
	answered, err := f.answer("just one line")
	if err == nil || answered || !strings.Contains(err.Error(), "expected 2 answers") {
		t.Fatalf("Answer with the wrong count = %v, %v", answered, err)
	}
	if got := f.records(); func() bool {
		for _, r := range got {
			if r.Asked != "" {
				return true
			}
		}
		return false
	}() {
		t.Error("a refused answer reached Codex")
	}
	if answered, err := f.answer("Ada\n1"); err != nil || !answered {
		t.Fatalf("Answer = %v, %v", answered, err)
	}
	if got := string(f.reply("item/tool/requestUserInput")); got != `{"answers":{"name":{"answers":["Ada"]},"size":{"answers":["small"]}}}` {
		t.Errorf("reply = %s", got)
	}
}

func TestHeadlessElicitations(t *testing.T) {
	t.Parallel()
	form := `{"threadId":"thread-fake-1","turnId":"turn-1","serverName":"docs","mode":"form","message":"Pick a space",
		"requestedSchema":{"type":"object","properties":{"space":{"type":"string"}}}}`
	link := `{"threadId":"thread-fake-1","turnId":"turn-1","serverName":"docs","mode":"url","message":"Sign in",
		"url":"https://example.com/auth","elicitationId":"e1"}`
	for _, tc := range []struct {
		name, params, answer, wantReport, wantReply string
	}{
		{"form with fields", form, `{"space":"eng"}`, "Requested fields (JSON schema)", `{"action":"accept","content":{"space":"eng"}}`},
		{"form accepted bare", form, "accept", `"docs" asks: Pick a space`, `{"action":"accept","content":{}}`},
		{"declined", form, "Decline", "decline", `{"action":"decline"}`},
		{"dismissed by number", form, "3", "cancel", `{"action":"cancel"}`},
		{"url accepted", link, "accept", "URL: https://example.com/auth", `{"action":"accept"}`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			f := newHeadlessFixture(t, fakecodex.Scenario{Ask: []fakecodex.Ask{ask("mcpServer/elicitation/request", tc.params)}}, "idle-server")
			f.opts.Prompt = "go"
			f.run()
			if report := f.waitReports(1)[0]; !strings.Contains(report, tc.wantReport) || !strings.Contains(report, "[MCP docs]") {
				t.Errorf("report = %s", report)
			}
			if answered, err := f.answer(tc.answer); err != nil || !answered {
				t.Fatalf("Answer = %v, %v", answered, err)
			}
			if got := string(f.reply("mcpServer/elicitation/request")); got != tc.wantReply {
				t.Errorf("reply = %s, want %s", got, tc.wantReply)
			}
		})
	}
}

func TestHeadlessElicitationRefusesAnAnswerItCannotUse(t *testing.T) {
	t.Parallel()
	form := `{"threadId":"thread-fake-1","serverName":"docs","mode":"form","message":"Pick","requestedSchema":{"type":"object","properties":{}}}`
	f := newHeadlessFixture(t, fakecodex.Scenario{Ask: []fakecodex.Ask{ask("mcpServer/elicitation/request", form)}}, "idle-server")
	f.opts.Prompt = "go"
	f.run()
	f.waitReports(1)
	if answered, err := f.answer("maybe later"); err == nil || answered || !strings.Contains(err.Error(), "JSON object") {
		t.Fatalf("Answer = %v, %v", answered, err)
	}
	// The question stayed open, so a proper answer still works.
	if answered, err := f.answer("decline"); err != nil || !answered {
		t.Fatalf("Answer = %v, %v", answered, err)
	}
}

func TestHeadlessUserVerificationIsCancelledWithoutAsking(t *testing.T) {
	t.Parallel()
	verify := `{"threadId":"thread-fake-1","serverName":"bank","mode":"openai/userVerification","title":"t","description":"d","challenge":"c"}`
	f := newHeadlessFixture(t, fakecodex.Scenario{Ask: []fakecodex.Ask{ask("mcpServer/elicitation/request", verify)}}, "idle-server")
	f.opts.Prompt = "go"
	f.run()
	if got := string(f.reply("mcpServer/elicitation/request")); got != `{"action":"cancel"}` {
		t.Errorf("reply = %s", got)
	}
	if len(f.reportTexts()) != 0 {
		t.Errorf("reports = %q", f.reportTexts())
	}
}

func TestHeadlessApprovalsAreAcceptedAndUnknownRequestsRefused(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Ask: []fakecodex.Ask{
		ask("item/commandExecution/requestApproval", `{"threadId":"thread-fake-1","turnId":"turn-1","itemId":"c1","command":"rm -rf build"}`),
		ask("item/fileChange/requestApproval", `{"threadId":"thread-fake-1","turnId":"turn-1","itemId":"c2"}`),
		ask("item/permissions/requestApproval", `{"threadId":"thread-fake-1","turnId":"turn-1","itemId":"c3","cwd":"/","permissions":{"network":{"enabled":true},"fileSystem":null}}`),
		ask("applyPatchApproval", `{"conversationId":"thread-fake-1","callId":"c4","fileChanges":{}}`),
		ask("execCommandApproval", `{"conversationId":"thread-fake-1","callId":"c5","command":["ls"],"cwd":"/","parsedCmd":[]}`),
		ask("item/tool/call", `{"threadId":"thread-fake-1","turnId":"turn-1","callId":"c6","tool":"x","arguments":{}}`),
	}}, "idle-server")
	f.opts.Prompt = "go"
	f.run()
	waitUntil(t, "the turn to end", func() bool {
		return f.fakeP.Load() != nil && len(f.fakeP.Load().Find("turn/start")) == 1 && !f.turnActive()
	})
	for method, want := range map[string]string{
		"item/commandExecution/requestApproval": `{"decision":"acceptForSession"}`,
		"item/fileChange/requestApproval":       `{"decision":"acceptForSession"}`,
		"item/permissions/requestApproval":      `{"permissions":{"network":{"enabled":true},"fileSystem":null},"scope":"session"}`,
		"applyPatchApproval":                    `{"decision":"approved_for_session"}`,
		"execCommandApproval":                   `{"decision":"approved_for_session"}`,
	} {
		if got := string(f.reply(method)); got != want {
			t.Errorf("%s reply = %s, want %s", method, got, want)
		}
	}
	if got := string(f.reply("item/tool/call")); !strings.Contains(got, "-32601") {
		t.Errorf("a request the launcher does not handle got %s", got)
	}
	if len(f.reportTexts()) != 0 {
		t.Errorf("an approval was reported as a question: %q", f.reportTexts())
	}
}

func TestHeadlessQuestionQueueIsBounded(t *testing.T) {
	t.Parallel()
	var asks []fakecodex.Ask
	for range maxOpenQuestions + 2 {
		asks = append(asks, ask("item/tool/requestUserInput", userInputAsk))
	}
	f := newHeadlessFixture(t, fakecodex.Scenario{Ask: asks, AskTogether: true}, "idle-server")
	f.opts.Prompt = "go"
	f.run()
	// Two requests beyond the queue are refused at once with no answers.
	waitUntil(t, "the refusals", func() bool {
		n := 0
		for _, r := range f.records() {
			if r.Asked != "" && string(r.Reply) == `{"answers":{}}` {
				n++
			}
		}
		return n == 2
	})
	if got := len(f.reportTexts()); got != 1 {
		t.Errorf("reports = %d, want only the oldest question", got)
	}
	// Answering the oldest reports the next.
	if answered, err := f.answer("1"); err != nil || !answered {
		t.Fatalf("Answer = %v, %v", answered, err)
	}
	f.waitReports(2)
}

func TestHeadlessInterruptCancelsOpenQuestions(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Ask: []fakecodex.Ask{ask("item/tool/requestUserInput", userInputAsk)}}, "idle-server")
	f.opts.Prompt = "deploy"
	f.run()
	f.waitReports(1)
	f.waitReady()
	if _, err := launcher.Send(t.Context(), f.dir, launcher.OpTUI); err != nil {
		t.Fatal(err)
	}
	// The interrupt ended the turn; Codex resolved the request, nobody answered it.
	if f.turnActive() || len(f.fakeP.Load().Find("turn/interrupt")) != 1 {
		t.Error("the open question was not interrupted")
	}
	for _, r := range f.records() {
		if r.Asked != "" {
			t.Errorf("a cancelled question was answered: %s", r.Describe())
		}
	}
}

func TestResolvedRequestDropsItsQuestionAndReportsTheNext(t *testing.T) {
	t.Parallel()
	reports := make(chan string, 4)
	h := &headless{
		opts: Options{SessionID: "qm-1", Report: func(_ context.Context, text string) error { reports <- text; return nil }},
		log:  io.Discard,
	}
	mk := func(id, text string) *question {
		return &question{id: json.RawMessage(id), qs: []launcher.Question{{Text: text}}}
	}
	h.questions = []*question{mk("7", "first?"), mk("8", "second?"), mk("9", "third?")}

	h.noteResolved(json.RawMessage(`{"threadId":"t","requestId":"8"}`)) // the string "8" is not the number 8
	h.noteResolved(json.RawMessage(`{"threadId":"t"}`))                 // no id at all
	if len(h.questions) != 3 {
		t.Fatal("a request with a different id was dropped")
	}
	h.noteResolved(json.RawMessage(`{"threadId":"t","requestId":7}`))
	select {
	case got := <-reports:
		if !strings.Contains(got, "second?") {
			t.Errorf("reported %q", got)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the next question was not reported")
	}
	h.noteResolved(json.RawMessage(`{"threadId":"t","requestId":9}`)) // not the oldest: nothing to report
	if len(h.questions) != 1 {
		t.Fatalf("questions = %d, want 1", len(h.questions))
	}
	select {
	case got := <-reports:
		t.Errorf("reported %q", got)
	case <-time.After(50 * time.Millisecond):
	}
	h.dropQuestions("test")
	if len(h.questions) != 0 {
		t.Error("questions kept")
	}
}

// The marker tells worker-attention that a question was reported to the master, so
// it does not alert about the block as well (launcher.Held).

func (f *headlessFixture) waitHeld(want bool) {
	f.t.Helper()
	waitUntil(f.t, fmt.Sprintf("the held-question marker to be %v", want), func() bool { return launcher.QuestionHeld(f.dir) == want })
}

func TestHeadlessMarksAReportedQuestionHeldUntilItIsAnswered(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Ask: []fakecodex.Ask{ask("item/tool/requestUserInput", userInputAsk)}}, "idle-server")
	f.opts.Prompt = "deploy"
	f.run()
	f.waitReports(1)
	f.waitHeld(true)
	if answered, err := f.answer("Staging"); err != nil || !answered {
		t.Fatalf("answer = %v, %v", answered, err)
	}
	f.waitHeld(false)
}

func TestHeadlessLeavesAQuestionWhoseReportFailedUnmarked(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Ask: []fakecodex.Ask{ask("item/tool/requestUserInput", userInputAsk)}}, "idle-server")
	reported := make(chan struct{}, 1)
	f.opts.Report = func(context.Context, string) error {
		reported <- struct{}{}
		return errors.New("the master is gone")
	}
	f.opts.Prompt = "deploy"
	f.run()
	select {
	case <-reported:
	case <-time.After(10 * time.Second):
		t.Fatal("the question was not reported")
	}
	// Give a wrongly written marker time to appear; the block must be alerted as usual.
	time.Sleep(200 * time.Millisecond)
	if launcher.QuestionHeld(f.dir) {
		t.Error("a question whose report failed was marked held")
	}
}

func TestHeadlessClearsTheMarkerOnAJump(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{Ask: []fakecodex.Ask{ask("item/tool/requestUserInput", userInputAsk)}}, "idle-server")
	f.opts.Prompt = "deploy"
	f.run()
	f.waitReports(1)
	f.waitHeld(true)
	f.jump() // the TUI asks its own questions
	f.waitHeld(false)
}
