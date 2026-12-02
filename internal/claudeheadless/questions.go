//go:build linux || darwin

package claudeheadless

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
)

// Permission requests. With --permission-prompt-tool stdio, Claude writes
//
//	{"type":"control_request","request_id":"R","request":{"subtype":"can_use_tool",
//	 "tool_name":"...","input":{...},"tool_use_id":"..."}}
//
// before a tool that needs a person, and waits for the launcher's
//
//	{"type":"control_response","response":{"subtype":"success","request_id":"R",
//	 "response":{"behavior":"allow"[,"updatedInput":{...}]}}}
//
// (checked against claude 2.1.334). Allow with no updatedInput runs the tool with
// its own input, so an ordinary request is allowed without holding it.
// AskUserQuestion takes its answers through updatedInput: the original input plus
// "answers", a map from each question's text to the chosen label or free text.
// An interrupt makes Claude send {"type":"control_cancel_request","request_id":
// "R"} for a request still open and end the turn.

const (
	toolAskUserQuestion = "AskUserQuestion"
	// maxOpenQuestions bounds the queue of questions waiting for an answer.
	maxOpenQuestions = 4
	reportTimeout    = 30 * time.Second
)

// question is one open AskUserQuestion request.
type question struct {
	requestID string
	qs        []launcher.Question
	input     json.RawMessage
	// keys are the question texts the answers map is keyed by, in order.
	keys []string
}

// report is a question's text on its way to the master.
type report struct {
	id, text string
}

type controlRequest struct {
	RequestID string `json:"request_id"`
	Request   struct {
		ToolName string          `json:"tool_name"`
		Input    json.RawMessage `json:"input"`
	} `json:"request"`
}

type askInput struct {
	Questions []struct {
		Question    string `json:"question"`
		Header      string `json:"header"`
		MultiSelect bool   `json:"multiSelect"`
		Options     []struct {
			Label       string `json:"label"`
			Description string `json:"description"`
		} `json:"options"`
	} `json:"questions"`
}

func (r *run) handleRequest(line []byte) {
	var req controlRequest
	if err := json.Unmarshal(bytes.TrimSpace(line), &req); err != nil || req.RequestID == "" {
		r.logf("decode permission request: %v", err)
		return
	}
	if req.Request.ToolName != toolAskUserQuestion {
		r.respond(req.RequestID, map[string]any{"behavior": "allow"})
		return
	}
	var in askInput
	if err := json.Unmarshal(req.Request.Input, &in); err != nil || len(in.Questions) == 0 {
		// Nothing a person could answer; Claude reports that nothing was answered.
		r.logf("AskUserQuestion request %s has no questions; allowed unanswered", req.RequestID)
		r.respond(req.RequestID, map[string]any{"behavior": "allow"})
		return
	}
	q := &question{requestID: req.RequestID, input: append(json.RawMessage(nil), req.Request.Input...)}
	for _, item := range in.Questions {
		out := launcher.Question{Header: item.Header, Text: item.Question, Multi: item.MultiSelect}
		for _, o := range item.Options {
			out.Options = append(out.Options, launcher.Option{Label: o.Label, Description: o.Description})
		}
		q.qs = append(q.qs, out)
		q.keys = append(q.keys, item.Question)
	}
	r.mu.Lock()
	if len(r.questions) >= maxOpenQuestions {
		r.mu.Unlock()
		r.logf("too many open questions; refusing %s", req.RequestID)
		r.respond(req.RequestID, map[string]any{"behavior": "deny", "message": "Too many questions are open at once. Ask again after they are answered."})
		return
	}
	r.questions = append(r.questions, q)
	r.held.Open(q.requestID) // under mu: an answer must not close it first
	first := len(r.questions) == 1
	r.mu.Unlock()
	if first {
		r.reportHead()
	}
}

// handleOversizeRequest answers a request too large to read. Only its ID is
// taken from the head: it is allowed unless it names AskUserQuestion, which is
// refused (a question that large is not one a person can answer).
func (r *run) handleOversizeRequest(head []byte) {
	id := jsonString(head, `"request_id":"`)
	if id == "" {
		r.logf("permission request over %d bytes has no readable request_id", maxRequestBytes)
		return
	}
	if bytes.Contains(head, []byte(`"tool_name":"`+toolAskUserQuestion+`"`)) {
		r.respond(id, map[string]any{"behavior": "deny", "message": "The question is too large to pass on."})
		return
	}
	r.respond(id, map[string]any{"behavior": "allow"})
}

// handleCancel drops a request Claude no longer waits on.
func (r *run) handleCancel(head []byte) {
	id := jsonString(head, `"request_id":"`)
	r.mu.Lock()
	removedHead := false
	for i, q := range r.questions {
		if q.requestID == id {
			r.questions = append(r.questions[:i], r.questions[i+1:]...)
			removedHead = i == 0
			break
		}
	}
	more := removedHead && len(r.questions) > 0
	r.mu.Unlock()
	r.held.Close(id)
	if more {
		r.reportHead()
	}
}

// dropQuestions forgets every open question: the turn that asked them is over.
func (r *run) dropQuestions(why string) {
	r.mu.Lock()
	n := len(r.questions)
	r.questions = nil
	r.mu.Unlock()
	r.held.Clear()
	if n > 0 {
		r.logf("%d open question(s) dropped: %s", n, why)
	}
}

// jsonString returns the string value following key in raw JSON, up to its
// closing quote; "" when absent or escaped.
func jsonString(data []byte, key string) string {
	i := bytes.Index(data, []byte(key))
	if i < 0 {
		return ""
	}
	rest := data[i+len(key):]
	end := bytes.IndexByte(rest, '"')
	if end < 0 || bytes.IndexByte(rest[:end], '\\') >= 0 {
		return ""
	}
	return string(rest[:end])
}

// respond writes a permission decision. It runs on its own goroutine: this is
// called from the reader, and a blocked stdin write there would stop the
// reading that lets Claude finish its own stdout write.
func (r *run) respond(requestID string, decision map[string]any) {
	line, err := json.Marshal(map[string]any{
		"type": "control_response",
		"response": map[string]any{
			"subtype": "success", "request_id": requestID, "response": decision,
		},
	})
	if err != nil {
		r.logf("encode permission response: %v", err)
		return
	}
	go func() {
		if err := r.send(append(line, '\n')); err != nil {
			r.logf("answer permission request %s: %v", requestID, err)
		}
	}()
}

// reportHead passes the oldest open question to the master as a report. The
// report is how the question reaches the master. Once it has arrived the
// launcher marks the question held (launcher.Held), and only then is the blocked
// alert withheld; a report that fails is logged and the worker's block is alerted
// as usual. Reports leave in the order the questions were asked, one at a time,
// off the reader's goroutine.
func (r *run) reportHead() {
	r.mu.Lock()
	if len(r.questions) == 0 {
		r.mu.Unlock()
		return
	}
	next := report{id: r.questions[0].requestID, text: launcher.FormatQuestions(r.opts.SessionID, r.questions[0].qs)}
	r.mu.Unlock()
	r.logf("question open; reporting to the master")
	if r.opts.Report == nil {
		return
	}
	r.reportMu.Lock()
	if len(r.reports) >= maxOpenQuestions {
		r.reportMu.Unlock()
		r.logf("too many reports waiting; dropped one")
		return
	}
	r.reports = append(r.reports, next)
	start := !r.reporting
	r.reporting = true
	r.reportMu.Unlock()
	if start {
		go r.sendReports()
	}
}

// sendReports delivers queued reports in order until none are left.
func (r *run) sendReports() {
	for {
		r.reportMu.Lock()
		if len(r.reports) == 0 {
			r.reporting = false
			r.reportMu.Unlock()
			return
		}
		next := r.reports[0]
		r.reports = r.reports[1:]
		r.reportMu.Unlock()
		ctx, cancel := context.WithTimeout(context.Background(), reportTimeout)
		if err := r.opts.Report(ctx, next.text); err != nil {
			r.logf("report question: %v", err)
		} else {
			r.held.Reported(next.id)
		}
		cancel()
	}
}

// answer gives the oldest open question its answer. With no question open it
// reports that, and the caller delivers the text as an ordinary message. An
// answer that does not fit the question is refused and the question stays open.
func (r *run) answer(text string) (launcher.Response, func(), error) {
	r.mu.Lock()
	if len(r.questions) == 0 {
		r.mu.Unlock()
		return launcher.Response{OK: true}, nil, nil
	}
	q := r.questions[0]
	answers, err := launcher.MatchAnswers(q.qs, text)
	r.mu.Unlock()
	if err != nil {
		return launcher.Response{}, nil, fmt.Errorf("the open question was not answered: %w", err)
	}

	updated, err := withAnswers(q, answers)
	if err != nil {
		return launcher.Response{}, nil, err
	}
	line, err := json.Marshal(map[string]any{
		"type": "control_response",
		"response": map[string]any{
			"subtype": "success", "request_id": q.requestID,
			"response": map[string]any{"behavior": "allow", "updatedInput": updated},
		},
	})
	if err != nil {
		return launcher.Response{}, nil, err
	}
	// The question stays open until Claude has the answer: a failed write leaves
	// it answerable.
	if err := r.send(append(line, '\n')); err != nil {
		return launcher.Response{}, nil, fmt.Errorf("send the answer to Claude: %w", err)
	}
	r.mu.Lock()
	for i, open := range r.questions {
		if open == q {
			r.questions = append(r.questions[:i], r.questions[i+1:]...)
			break
		}
	}
	more := len(r.questions) > 0
	r.mu.Unlock()
	r.held.Close(q.requestID)
	if more {
		r.reportHead()
	}
	return launcher.Response{OK: true, Answered: true}, nil, nil
}

// withAnswers is the question's original input plus its answers map.
func withAnswers(q *question, answers []string) (map[string]json.RawMessage, error) {
	input := map[string]json.RawMessage{}
	if err := json.Unmarshal(q.input, &input); err != nil {
		return nil, fmt.Errorf("decode question input: %w", err)
	}
	byQuestion := make(map[string]string, len(answers))
	for i, a := range answers {
		byQuestion[q.keys[i]] = a
	}
	encoded, err := json.Marshal(byQuestion)
	if err != nil {
		return nil, err
	}
	input["answers"] = encoded
	return input, nil
}
