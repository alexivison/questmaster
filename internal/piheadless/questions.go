//go:build linux || darwin

package piheadless

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
)

// Extension dialogs. In RPC mode an extension's ctx.ui.select, confirm, input and
// editor calls become
//
//	{"type":"extension_ui_request","id":"I","method":"select","title":"...","options":["a","b"],"timeout":10000}
//
// on stdout, and the extension waits for
//
//	{"type":"extension_ui_response","id":"I","value":"a"}        select, input, editor
//	{"type":"extension_ui_response","id":"I","confirmed":true}   confirm
//	{"type":"extension_ui_response","id":"I","cancelled":true}   any dialog
//
// (Pi 1.6.1, docs/rpc-extension-ui.md). The launcher holds each dialog open as a
// question for the master, reported through the normal report path, and a plain
// `questmaster send <worker> "<answer>"` answers the oldest. The other requests
// (notify, setStatus, setWidget, setTitle, set_editor_text) expect no reply and
// are ignored. A dialog with a timeout resolves itself in Pi when it expires, with
// no word to the client, so the launcher drops the question on the same clock.

const (
	// maxOpenQuestions bounds the queue; a dialog past it is cancelled.
	maxOpenQuestions = 4
	reportTimeout    = 30 * time.Second
	// maxPrefillChars bounds an editor's prefilled text in the report.
	maxPrefillChars = 1500
)

const (
	methodSelect  = "select"
	methodConfirm = "confirm"
	methodInput   = "input"
	methodEditor  = "editor"
)

var yesNo = []launcher.Option{{Label: "Yes"}, {Label: "No"}}

// question is one open dialog.
type question struct {
	id     string
	method string
	q      launcher.Question
	timer  *time.Timer
}

type uiRequest struct {
	ID          string   `json:"id"`
	Method      string   `json:"method"`
	Title       string   `json:"title"`
	Message     string   `json:"message"`
	Placeholder string   `json:"placeholder"`
	Prefill     string   `json:"prefill"`
	Options     []string `json:"options"`
	Timeout     int64    `json:"timeout"`
}

func (r *run) handleUIRequest(line []byte) {
	var req uiRequest
	if err := json.Unmarshal(bytes.TrimSpace(line), &req); err != nil {
		// Whatever it was, Pi may be waiting on it.
		if id := launcher.JSONString(line, `"id":"`); id != "" {
			r.logf("undecodable dialog %s cancelled: %v", id, err)
			r.refuse(id)
		}
		return
	}
	switch req.Method {
	case methodSelect, methodConfirm, methodInput, methodEditor:
	default:
		return // fire-and-forget: notify, setStatus, setWidget, setTitle, set_editor_text
	}
	q := &question{id: req.ID, method: req.Method, q: describe(req)}
	r.mu.Lock()
	if r.stopping || len(r.questions) >= maxOpenQuestions {
		stopping := r.stopping
		// Registered under mu, with the stopping check: stopChild's wait for
		// refusals must not miss a dialog this call has already seen.
		r.refuseLocked(req.ID)
		r.mu.Unlock()
		if stopping {
			r.logf("dialog %s cancelled: Pi is being stopped", req.ID)
		} else {
			r.logf("too many open questions; cancelling dialog %s", req.ID)
		}
		return
	}
	if req.Timeout > 0 {
		// Set under mu, before the question can be looked up: expire, remove and
		// cancelQuestions read the timer under it. A timeout that fires at once
		// waits here for the question to be listed.
		q.timer = time.AfterFunc(time.Duration(req.Timeout)*time.Millisecond, func() { r.expire(q.id) })
	}
	r.questions = append(r.questions, q)
	r.held.Open(q.id) // under mu: an answer must not close it first
	first := len(r.questions) == 1
	r.mu.Unlock()
	if first {
		r.reportHead()
	}
}

// describe turns a dialog into the neutral question the master is asked.
func describe(req uiRequest) launcher.Question {
	q := launcher.Question{Text: req.Title}
	switch req.Method {
	case methodSelect:
		for _, o := range req.Options {
			q.Options = append(q.Options, launcher.Option{Label: o})
		}
		q.OptionsOnly = true
	case methodConfirm:
		if req.Message != "" {
			q.Text += "\n" + req.Message
		}
		q.Options, q.OptionsOnly = yesNo, true
	case methodInput:
		if req.Placeholder != "" {
			q.Text += "\n(hint: " + req.Placeholder + ")"
		}
	case methodEditor:
		if req.Prefill != "" {
			prefill := []rune(req.Prefill)
			if len(prefill) > maxPrefillChars {
				prefill = append(prefill[:maxPrefillChars], '…')
			}
			q.Text += "\nCurrent text:\n" + string(prefill)
		}
	}
	return q
}

// expire drops a question whose dialog Pi has already resolved on its timeout.
func (r *run) expire(id string) {
	if r.remove(id) {
		r.logf("question %s timed out in Pi", id)
	}
}

// remove forgets a question, reporting the next when it was the oldest, and says
// whether it was open.
func (r *run) remove(id string) bool {
	r.mu.Lock()
	removed, wasHead := false, false
	for i, q := range r.questions {
		if q.id == id {
			if q.timer != nil {
				q.timer.Stop()
			}
			r.questions = append(r.questions[:i], r.questions[i+1:]...)
			removed, wasHead = true, i == 0
			break
		}
	}
	more := wasHead && len(r.questions) > 0
	r.mu.Unlock()
	if removed {
		r.held.Close(id)
	}
	if more {
		r.reportHead()
	}
	return removed
}

// cancelQuestions cancels every open dialog, so no tool is left waiting on a
// person while the run is being stopped.
func (r *run) cancelQuestions() {
	r.mu.Lock()
	open := r.questions
	r.questions = nil
	r.held.Clear()
	r.mu.Unlock()
	for _, q := range open {
		if q.timer != nil {
			q.timer.Stop()
		}
		if err := r.sendUI(q.id, map[string]any{"cancelled": true}); err != nil {
			r.logf("cancel dialog %s: %v", q.id, err)
		}
	}
}

// refuse cancels a dialog the launcher will not hold. The write runs apart from
// the reader, which must keep draining Pi's output: Pi may have stopped reading
// its stdin, and a write to it then blocks. stopChild waits for these writes
// before it closes stdin (waitRefusals), so a refusal made while the run is
// being stopped still reaches Pi first.
func (r *run) refuse(id string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.refuseLocked(id)
}

// refuseLocked is refuse with r.mu held.
func (r *run) refuseLocked(id string) {
	r.refusing++
	go func() {
		defer r.refusalDone()
		if err := r.sendUI(id, map[string]any{"cancelled": true}); err != nil {
			r.logf("cancel dialog %s: %v", id, err)
		}
	}()
}

func (r *run) refusalDone() {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.refusing--
	if r.refusing == 0 && r.refusalsIdle != nil {
		close(r.refusalsIdle)
		r.refusalsIdle = nil
	}
}

// waitRefusals waits, for at most d, until every refusal in flight has been
// written. The wait ends early when Pi has exited, since a write then fails.
func (r *run) waitRefusals(d time.Duration) {
	r.mu.Lock()
	if r.refusing == 0 {
		r.mu.Unlock()
		return
	}
	if r.refusalsIdle == nil {
		r.refusalsIdle = make(chan struct{})
	}
	idle := r.refusalsIdle
	r.mu.Unlock()
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-idle:
	case <-r.done:
	case <-timer.C:
	}
}

// sendUI writes a dialog's response.
func (r *run) sendUI(id string, fields map[string]any) error {
	msg := map[string]any{"type": "extension_ui_response", "id": id}
	for k, v := range fields {
		msg[k] = v
	}
	line, err := json.Marshal(msg)
	if err != nil {
		return err
	}
	return r.stdin.Send(append(line, '\n'))
}

// reportHead passes the oldest open question to the master as a report. Reports
// go out one at a time in the order they were made. Once a question's report has
// arrived the launcher marks it held (launcher.Held), and only then is the
// blocked alert withheld; a report that fails is logged and the worker's block is
// alerted as usual.
func (r *run) reportHead() {
	r.mu.Lock()
	if len(r.questions) == 0 {
		r.mu.Unlock()
		return
	}
	id := r.questions[0].id
	text := launcher.FormatQuestions(r.opts.SessionID, []launcher.Question{r.questions[0].q})
	r.mu.Unlock()
	r.logf("question open; reporting to the master")
	r.report(id, text)
}

// report is a message on its way to the master. It stands for a held question
// when id is not empty.
type report struct {
	id, text string
}

func (r *run) report(id, text string) {
	select {
	case r.reports <- report{id, text}:
	default:
		r.logf("report dropped: the queue is full")
	}
}

func (r *run) reportLoop() {
	for {
		select {
		case next := <-r.reports:
			if r.opts.Report == nil {
				continue
			}
			ctx, cancel := context.WithTimeout(context.Background(), reportTimeout)
			if err := r.opts.Report(ctx, next.text); err != nil {
				r.logf("report: %v", err)
			} else if next.id != "" {
				r.held.Reported(next.id)
			}
			cancel()
		case <-r.done:
			return
		}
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
	r.mu.Unlock()

	fields, err := q.resolve(text)
	if err != nil {
		return launcher.Response{}, nil, fmt.Errorf("the open question was not answered: %w", err)
	}
	// The question stays open until Pi has the answer. The write runs apart and
	// is waited on for answerGrace: a Pi that stopped reading holds it, and this
	// goroutine serves every control request, the jump included.
	sent := make(chan error, 1)
	go func() { sent <- r.sendUI(q.id, fields) }()
	select {
	case err := <-sent:
		if err != nil {
			return launcher.Response{}, nil, fmt.Errorf("send the answer to Pi: %w", err)
		}
	case <-time.After(answerGrace):
		return launcher.Response{}, nil, errors.New("send the answer to Pi: Pi is not reading its input")
	}
	if !r.remove(q.id) {
		// The question ended while the answer was written (the dialog timed out in
		// Pi, the run was stopped): Pi has nothing to give it to, so the text is an
		// ordinary message for the caller to deliver.
		r.logf("question %s ended before its answer was taken; delivered as a message", q.id)
		return launcher.Response{OK: true}, nil, nil
	}
	return launcher.Response{OK: true, Answered: true}, nil, nil
}

// resolve maps a message to the dialog's response fields.
func (q *question) resolve(text string) (map[string]any, error) {
	if q.method == methodConfirm {
		switch strings.ToLower(strings.TrimSpace(text)) {
		case "y", "true":
			text = "Yes"
		case "n", "false":
			text = "No"
		}
	}
	answers, err := launcher.MatchAnswers([]launcher.Question{q.q}, text)
	if err != nil {
		return nil, err
	}
	if q.method == methodConfirm {
		return map[string]any{"confirmed": answers[0] == "Yes"}, nil
	}
	return map[string]any{"value": answers[0]}, nil
}
