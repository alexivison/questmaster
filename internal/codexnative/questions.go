//go:build linux || darwin

package codexnative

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

// Server requests. Codex runs workers with approval_policy="never", so an
// approval request is not expected; one that arrives is accepted, as a worker
// already runs without approvals. Two requests ask a person something, and the
// launcher holds them open as questions for the master (launcher.Question), the
// way a headless Claude's AskUserQuestion is:
//
//	item/tool/requestUserInput   {threadId, turnId, itemId, questions:[{id, header,
//	                             question, isOther, isSecret, options:[{label,
//	                             description}]}]}  ->  {answers:{<id>:{answers:[text]}}}
//	mcpServer/elicitation/request {threadId, serverName, mode, message, url,
//	                             requestedSchema}  ->  {action:"accept"|"decline"|
//	                             "cancel", content}
//
// (codex-rs/app-server-protocol v2/item.rs, v2/mcp.rs, rust-v0.172.0.) The
// answer is a plain `questmaster send <worker> "<answer>"`, handed to answer()
// by Runtime.Send through the control socket.

const (
	// maxOpenQuestions bounds the queue of questions waiting for an answer.
	maxOpenQuestions = 4
	reportTimeout    = 30 * time.Second
	// maxSchemaBytes bounds the form schema quoted in a report.
	maxSchemaBytes = 1500

	jsonRPCMethodNotFound = -32601
)

// question is one open server request that needs a person.
type question struct {
	// id is the server request's id as sent, echoed in the reply.
	id json.RawMessage
	qs []launcher.Question
	// respond turns the answer text into the request's result, or says why the
	// text does not fit the question.
	respond func(text string) (any, error)
}

// heldID is the question's key in the held-question marker: its request id.
func (q *question) heldID() string { return string(bytes.TrimSpace(q.id)) }

// onRequest answers or holds one server request. It runs on the read loop.
func (h *headless) onRequest(id json.RawMessage, method string, params json.RawMessage) {
	ctx, cancel := context.WithTimeout(context.Background(), writeTimeout)
	defer cancel()
	var err error
	switch method {
	case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
		err = h.connection().reply(ctx, id, map[string]string{"decision": "acceptForSession"})
	case "applyPatchApproval", "execCommandApproval":
		// The legacy requests take a ReviewDecision.
		err = h.connection().reply(ctx, id, map[string]string{"decision": "approved_for_session"})
	case "item/permissions/requestApproval":
		var p struct {
			Permissions json.RawMessage `json:"permissions"`
		}
		if json.Unmarshal(params, &p) != nil || len(p.Permissions) == 0 {
			p.Permissions = json.RawMessage(`{}`)
		}
		err = h.connection().reply(ctx, id, map[string]any{"permissions": p.Permissions, "scope": "session"})
	case "item/tool/requestUserInput":
		err = h.openUserInput(ctx, id, params)
	case "mcpServer/elicitation/request":
		err = h.openElicitation(ctx, id, params)
	default:
		err = h.connection().replyError(ctx, id, jsonRPCMethodNotFound, "the launcher does not handle "+method)
	}
	if err != nil {
		h.logf("answer %s request %s: %v", method, id, err)
	}
}

func (h *headless) openUserInput(ctx context.Context, id, params json.RawMessage) error {
	var p struct {
		Questions []struct {
			ID       string `json:"id"`
			Header   string `json:"header"`
			Question string `json:"question"`
			Options  []struct {
				Label       string `json:"label"`
				Description string `json:"description"`
			} `json:"options"`
		} `json:"questions"`
	}
	if json.Unmarshal(params, &p) != nil || len(p.Questions) == 0 {
		h.logf("user-input request %s has no questions; answered empty", id)
		return h.connection().reply(ctx, id, map[string]any{"answers": map[string]any{}})
	}
	q := &question{id: append(json.RawMessage(nil), id...)}
	var ids []string
	for _, item := range p.Questions {
		out := launcher.Question{Header: item.Header, Text: item.Question}
		for _, o := range item.Options {
			out.Options = append(out.Options, launcher.Option{Label: o.Label, Description: o.Description})
		}
		q.qs = append(q.qs, out)
		ids = append(ids, item.ID)
	}
	q.respond = func(text string) (any, error) {
		answers, err := launcher.MatchAnswers(q.qs, text)
		if err != nil {
			return nil, err
		}
		byID := make(map[string]map[string][]string, len(answers))
		for i, a := range answers {
			byID[ids[i]] = map[string][]string{"answers": {a}}
		}
		return map[string]any{"answers": byID}, nil
	}
	return h.enqueue(ctx, q, map[string]any{"answers": map[string]any{}})
}

func (h *headless) openElicitation(ctx context.Context, id, params json.RawMessage) error {
	var p struct {
		ServerName      string          `json:"serverName"`
		Mode            string          `json:"mode"`
		Message         string          `json:"message"`
		URL             string          `json:"url"`
		RequestedSchema json.RawMessage `json:"requestedSchema"`
	}
	if err := json.Unmarshal(params, &p); err != nil {
		return h.connection().reply(ctx, id, map[string]any{"action": "cancel"})
	}
	if p.Mode == "openai/userVerification" {
		// A device-authenticated approval: nothing a launcher can do for a person.
		return h.connection().reply(ctx, id, map[string]any{"action": "cancel"})
	}
	text := fmt.Sprintf("The MCP server %q asks: %s", p.ServerName, p.Message)
	if p.URL != "" {
		text += "\nURL: " + p.URL
	}
	form := p.URL == ""
	if schema := compactJSON(p.RequestedSchema, maxSchemaBytes); form && schema != "" && schema != "null" && schema != "{}" {
		text += "\nRequested fields (JSON schema): " + schema
	}
	q := &question{id: append(json.RawMessage(nil), id...)}
	q.qs = []launcher.Question{{Header: "MCP " + p.ServerName, Text: text, Options: []launcher.Option{
		{Label: "accept", Description: "proceed; for a form, answer with a JSON object of the fields instead"},
		{Label: "decline", Description: "refuse this request"},
		{Label: "cancel", Description: "dismiss it"},
	}}}
	q.respond = func(text string) (any, error) {
		answers, err := launcher.MatchAnswers(q.qs, text)
		if err != nil {
			return nil, err
		}
		switch answer := answers[0]; strings.ToLower(answer) {
		case "accept":
			if form {
				return map[string]any{"action": "accept", "content": map[string]any{}}, nil
			}
			return map[string]any{"action": "accept"}, nil
		case "decline", "cancel":
			return map[string]any{"action": strings.ToLower(answer)}, nil
		default:
			var content map[string]any
			if err := json.Unmarshal([]byte(answer), &content); err != nil || content == nil {
				return nil, errors.New(`answer "accept", "decline", "cancel" or a JSON object of the requested fields`)
			}
			return map[string]any{"action": "accept", "content": content}, nil
		}
	}
	return h.enqueue(ctx, q, map[string]any{"action": "cancel"})
}

// compactJSON is raw as one line, cut at limit bytes; empty when raw is empty.
func compactJSON(raw json.RawMessage, limit int) string {
	var buf bytes.Buffer
	if len(raw) == 0 || json.Compact(&buf, raw) != nil {
		return ""
	}
	if buf.Len() > limit {
		return strings.ToValidUTF8(buf.String()[:limit], "") + "…"
	}
	return buf.String()
}

// enqueue holds q open and, if it is the oldest, reports it to the master. A
// queue already full refuses the request with refusal instead.
func (h *headless) enqueue(ctx context.Context, q *question, refusal any) error {
	h.mu.Lock()
	if len(h.questions) >= maxOpenQuestions {
		h.mu.Unlock()
		h.logf("too many open questions; refusing request %s", q.id)
		return h.connection().reply(ctx, q.id, refusal)
	}
	h.questions = append(h.questions, q)
	h.held.Open(q.heldID()) // under mu: an answer must not close it first
	first := len(h.questions) == 1
	h.mu.Unlock()
	if first {
		h.reportHead()
	}
	return nil
}

// reportHead passes the oldest open question to the master as a report. A failed
// report is logged: the question stays open and the hooks keep the worker
// blocked, so the tracker still shows it.
func (h *headless) reportHead() {
	h.mu.Lock()
	if len(h.questions) == 0 {
		h.mu.Unlock()
		return
	}
	id := h.questions[0].heldID()
	text := launcher.FormatQuestions(h.opts.SessionID, h.questions[0].qs)
	h.mu.Unlock()
	h.logf("question open; reporting to the master")
	if h.opts.Report == nil {
		return
	}
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), reportTimeout)
		defer cancel()
		// Only a report that arrived makes the question held, which is what keeps
		// worker-attention from alerting about it too; a failed one is alerted as usual.
		if err := h.opts.Report(ctx, text); err != nil {
			h.logf("report question: %v", err)
		} else {
			h.held.Reported(id)
		}
	}()
}

// answer gives the oldest open question its answer. With none open it says so,
// and the caller delivers the text as an ordinary message. An answer that does
// not fit is refused and the question stays open; it is also kept if the reply
// cannot be sent.
func (h *headless) answer(ctx context.Context, text string) (launcher.Response, func(), error) {
	h.mu.Lock()
	if len(h.questions) == 0 {
		h.mu.Unlock()
		return launcher.Response{OK: true}, nil, nil
	}
	q := h.questions[0]
	h.mu.Unlock()

	result, err := q.respond(text)
	if err != nil {
		return launcher.Response{}, nil, fmt.Errorf("the open question was not answered: %w", err)
	}
	if err := h.connection().reply(ctx, q.id, result); err != nil {
		return launcher.Response{}, nil, fmt.Errorf("send the answer to Codex: %w", err)
	}
	if h.forget(func(o *question) bool { return o == q }) {
		h.reportHead()
	}
	return launcher.Response{OK: true, Answered: true}, nil, nil
}

// forget removes the first question match accepts and reports whether that
// leaves a new oldest question to report.
func (h *headless) forget(match func(*question) bool) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	for i, q := range h.questions {
		if match(q) {
			h.held.Close(q.heldID())
			h.questions = append(h.questions[:i], h.questions[i+1:]...)
			return i == 0 && len(h.questions) > 0
		}
	}
	return false
}

// noteResolved drops a question the server no longer waits on: it was answered
// elsewhere, or its turn was interrupted.
func (h *headless) noteResolved(params json.RawMessage) {
	var n struct {
		ThreadID  string          `json:"threadId"`
		RequestID json.RawMessage `json:"requestId"`
	}
	if json.Unmarshal(params, &n) != nil || len(n.RequestID) == 0 {
		return
	}
	if h.forget(func(q *question) bool { return bytes.Equal(bytes.TrimSpace(q.id), bytes.TrimSpace(n.RequestID)) }) {
		h.reportHead()
	}
}

// dropQuestions forgets every open question: the turn that asked them is over.
func (h *headless) dropQuestions(why string) {
	h.mu.Lock()
	n := len(h.questions)
	h.questions = nil
	h.held.Clear()
	h.mu.Unlock()
	if n > 0 {
		h.logf("%d open question(s) dropped: %s", n, why)
	}
}
