//go:build linux || darwin

package acpheadless

// The agent's questions. With elicitation forms advertised, an agent asks with
//
//	elicitation/create {"mode":"form","message":"...","requestedSchema":{
//	  "type":"object","properties":{"q1":{"type":"string","title":"...",
//	  "oneOf":[{"const":"1","title":"red"}]},"q1_other":{"type":"string"}}}}
//
// and waits for {"action":"accept","content":{"q1":"1"}}, "decline" or "cancel".
// A form is held as one item, reported to the master, and answered by a plain
// `questmaster send <worker> "<answer>"`, one line per question.

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/acp"
	"github.com/alexivison/questmaster/internal/launcher"
)

const (
	// maxOpenQuestions bounds the queue; a form past it is declined.
	maxOpenQuestions = 4
	// maxFields bounds the questions read from one form.
	maxFields     = 8
	reportTimeout = 30 * time.Second
	// otherSuffix marks the free-text field beside a field that has options.
	otherSuffix = "_other"
)

// question is one open form.
type question struct {
	id     json.RawMessage
	fields []field
}

// field is one question of a form.
type field struct {
	name, other string
	kind        string
	q           launcher.Question
	// values are what each of q's options puts in the answer.
	values []json.RawMessage
}

type choice struct {
	Const json.RawMessage `json:"const"`
	Title string          `json:"title"`
}

type property struct {
	Type        string            `json:"type"`
	Title       string            `json:"title"`
	Description string            `json:"description"`
	OneOf       []choice          `json:"oneOf"`
	Enum        []json.RawMessage `json:"enum"`
	Items       *struct {
		AnyOf []choice          `json:"anyOf"`
		OneOf []choice          `json:"oneOf"`
		Enum  []json.RawMessage `json:"enum"`
	} `json:"items"`
}

// ask holds a form for the master.
func (r *run) ask(msg acp.Message) {
	var params struct {
		Mode    string `json:"mode"`
		Message string `json:"message"`
		Schema  struct {
			Properties json.RawMessage `json:"properties"`
		} `json:"requestedSchema"`
	}
	var fields []field
	err := json.Unmarshal(msg.Params, &params)
	if err == nil && params.Mode == "form" {
		fields, err = formFields(params.Schema.Properties, params.Message)
	}
	if err != nil || len(fields) == 0 {
		r.logf("declined a question that is not a form the launcher reads: %v", err)
		r.reply(msg.ID, map[string]any{"action": "decline"})
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	switch {
	case r.stopping:
		r.reply(msg.ID, map[string]any{"action": "cancel"})
		return
	case len(r.questions) >= maxOpenQuestions:
		r.logf("too many open questions; declined one")
		r.reply(msg.ID, map[string]any{"action": "decline"})
		return
	}
	q := &question{id: msg.ID, fields: fields}
	r.questions = append(r.questions, q)
	r.held.Open(string(q.id)) // under mu: an answer must not close it first
	if len(r.questions) == 1 {
		r.reportHeadLocked()
	}
}

// formFields reads a form's properties in the order it lists them.
func formFields(properties json.RawMessage, message string) ([]field, error) {
	dec := json.NewDecoder(bytes.NewReader(properties))
	if token, err := dec.Token(); err != nil || token != json.Delim('{') {
		return nil, errors.New("the form lists no properties")
	}
	var fields []field
	others := map[string]string{}
	for dec.More() {
		token, err := dec.Token()
		if err != nil {
			return nil, err
		}
		name, ok := token.(string)
		if !ok {
			return nil, errors.New("the form's properties are malformed")
		}
		var p property
		if err := dec.Decode(&p); err != nil {
			return nil, err
		}
		if base, found := strings.CutSuffix(name, otherSuffix); found && p.Type == "string" && len(p.OneOf) == 0 && len(p.Enum) == 0 {
			others[base] = name
			continue
		}
		if len(fields) >= maxFields {
			return nil, fmt.Errorf("the form asks more than %d questions", maxFields)
		}
		fields = append(fields, newField(name, p, message))
	}
	// A free-text property with no field it belongs to is a question itself.
	for base, name := range others {
		found := false
		for i := range fields {
			if fields[i].name == base && len(fields[i].values) > 0 {
				fields[i].other, fields[i].q.OptionsOnly, found = name, false, true
			}
		}
		if !found {
			fields = append(fields, newField(name, property{Type: "string"}, message))
		}
	}
	return fields, nil
}

func newField(name string, p property, message string) field {
	f := field{name: name, kind: p.Type, q: launcher.Question{Text: p.Title}}
	for _, text := range []string{p.Description, message, name} {
		if f.q.Text == "" {
			f.q.Text = text
		}
	}
	choices, enum := p.OneOf, p.Enum
	if p.Type == "array" && p.Items != nil {
		choices, enum = append(p.Items.AnyOf, p.Items.OneOf...), p.Items.Enum
		f.q.Multi = true
	}
	add := func(value json.RawMessage, label string) {
		if label == "" {
			label = strings.Trim(string(value), `"`)
		}
		f.values = append(f.values, value)
		f.q.Options = append(f.q.Options, launcher.Option{Label: label})
	}
	for _, c := range choices {
		add(c.Const, c.Title)
	}
	for _, value := range enum {
		add(value, "")
	}
	if p.Type == "boolean" {
		add(json.RawMessage("true"), "Yes")
		add(json.RawMessage("false"), "No")
	}
	f.q.OptionsOnly = len(f.values) > 0
	return f
}

// content maps a message to the form's answer.
func (q *question) content(text string) (map[string]any, error) {
	qs := make([]launcher.Question, len(q.fields))
	for i, f := range q.fields {
		qs[i] = f.q
	}
	answers, err := launcher.MatchAnswers(qs, text)
	if err != nil {
		return nil, err
	}
	content := map[string]any{}
	for i, f := range q.fields {
		answer := answers[i]
		value := func(label string) (json.RawMessage, bool) {
			for j, o := range f.q.Options {
				if o.Label == label {
					return f.values[j], true
				}
			}
			return nil, false
		}
		switch {
		case f.q.Multi:
			picked, free := []json.RawMessage{}, []string{}
			for _, part := range strings.Split(answer, ", ") {
				if v, ok := value(part); ok {
					picked = append(picked, v)
				} else {
					free = append(free, part)
				}
			}
			content[f.name] = picked
			if len(free) > 0 && f.other != "" {
				content[f.other] = strings.Join(free, ", ")
			}
		case len(f.values) > 0:
			if v, ok := value(answer); ok {
				content[f.name] = v
			} else {
				content[f.other] = answer
			}
		case f.kind == "number" || f.kind == "integer":
			n, err := strconv.ParseFloat(answer, 64)
			if err != nil {
				return nil, fmt.Errorf("%q is not a number", answer)
			}
			content[f.name] = n
		default:
			content[f.name] = answer
		}
	}
	return content, nil
}

// reportHeadLocked shows the oldest open question as the row's wait and passes
// it to the master.
func (r *run) reportHeadLocked() {
	q := r.questions[0]
	qs := make([]launcher.Question, len(q.fields))
	for i, f := range q.fields {
		qs[i] = f.q
	}
	r.emitLocked("waiting_for_user", map[string]any{"prompt": qs[0].Text}, r.session)
	r.logf("question open; reporting to the master")
	select {
	case r.reports <- report{string(q.id), launcher.FormatQuestions(r.opts.SessionID, qs)}:
	default:
		r.logf("report dropped: the queue is full")
	}
}

// report is a question on its way to the master.
type report struct{ id, text string }

// reportLoop passes questions on one at a time. A question is marked held only
// once its report arrived; one whose report failed is alerted as any block is.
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
			} else {
				r.held.Reported(next.id)
			}
			cancel()
		case <-r.done:
			return
		}
	}
}

// answer gives the oldest open question its answer. With none open it says so,
// and the caller delivers the text as a message. An answer that does not fit is
// refused and the question stays open.
func (r *run) answer(text string) (launcher.Response, func(), error) {
	r.mu.Lock()
	if len(r.questions) == 0 {
		r.mu.Unlock()
		return launcher.Response{OK: true}, nil, nil
	}
	q := r.questions[0]
	r.mu.Unlock()

	content, err := q.content(text)
	if err != nil {
		return launcher.Response{}, nil, fmt.Errorf("the open question was not answered: %w", err)
	}
	sent := make(chan error, 1)
	go func() { sent <- r.conn.Reply(q.id, map[string]any{"action": "accept", "content": content}) }()
	select {
	case err := <-sent:
		if err != nil {
			return launcher.Response{}, nil, fmt.Errorf("send the answer: %w", err)
		}
	case <-time.After(writeGrace):
		return launcher.Response{}, nil, fmt.Errorf("send the answer: %s is not reading its input", r.opts.DisplayName)
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if len(r.questions) == 0 || r.questions[0] != q {
		// The question ended while the answer was written, so the text is an
		// ordinary message.
		return launcher.Response{OK: true}, nil, nil
	}
	r.questions = r.questions[1:]
	r.held.Close(string(q.id))
	if len(r.questions) > 0 {
		r.reportHeadLocked()
	} else {
		r.emitLocked("ui_prompt_end", map[string]any{"busy": r.turn.running()}, r.session)
	}
	return launcher.Response{OK: true, Answered: true}, nil, nil
}

// cancelQuestions cancels every open form, so nothing waits on a person while
// the turn is being stopped.
func (r *run) cancelQuestions() {
	r.mu.Lock()
	open := r.questions
	r.questions = nil
	r.held.Clear()
	r.mu.Unlock()
	for _, q := range open {
		if err := r.conn.Reply(q.id, map[string]any{"action": "cancel"}); err != nil {
			r.logf("cancel a question: %v", err)
		}
	}
}
