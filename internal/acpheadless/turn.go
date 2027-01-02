//go:build linux || darwin

package acpheadless

import (
	"encoding/json"
	"strings"
	"unicode/utf8"

	"github.com/alexivison/questmaster/internal/acp"
)

const (
	// maxTextBytes bounds the text gathered for one message or thought.
	maxTextBytes = 64 << 10
	// maxPromptBytes bounds the prompt text a turn's first event carries.
	maxPromptBytes = 16 << 10
	// maxTurnTools bounds the tool calls a turn remembers.
	maxTurnTools = 4096
)

// turn is what the launcher gathers about the turn in flight. The caller of its
// methods holds run.mu.
type turn struct {
	// prompts are the requests not yet answered; the turn runs while any is.
	prompts map[int64]bool
	// latest is the last prompt sent, whose response says how the turn ended.
	latest int64
	result acp.Message
	// ended is closed when the turn ends.
	ended chan struct{}

	message, thought chunks
	tools            map[string]*tool
	subagents        []string
}

// chunks gathers the streamed pieces of one message.
type chunks struct {
	id   string
	text strings.Builder
}

type tool struct {
	name  string
	ended bool
}

func (t *turn) running() bool { return len(t.prompts) > 0 }

// prompt sends text as the next user message.
func (r *run) prompt(text string) {
	id := r.conn.NextID()
	r.mu.Lock()
	r.queued -= len(text)
	if r.stopping {
		r.mu.Unlock()
		return
	}
	session := r.session
	if !r.turn.running() {
		r.turn = turn{prompts: map[int64]bool{}, ended: make(chan struct{}), tools: map[string]*tool{}}
		shown := capText(text, maxPromptBytes)
		r.emitLocked("before_agent_start", map[string]any{"prompt": shown, "prompt_text": shown}, session)
		r.emitLocked("agent_start", nil, session)
	}
	r.turn.prompts[id], r.turn.latest = true, id
	r.mu.Unlock()
	err := r.conn.Request(id, "session/prompt", map[string]any{
		"sessionId": session,
		"prompt":    []any{map[string]any{"type": "text", "text": text}},
	})
	if err != nil {
		r.logf("send a prompt: %v", err)
		r.answered(id, acp.Message{Error: &acp.Error{Message: "the message could not be written: " + err.Error()}})
	}
}

// dispatch takes one message from the agent. It runs on the reader, so events
// are recorded in the order the agent sent them.
func (r *run) dispatch(msg acp.Message) {
	switch {
	case msg.IsResponse():
		id, ok := msg.RequestID()
		if !ok {
			return
		}
		r.mu.Lock()
		ch := r.calls[id]
		delete(r.calls, id)
		r.mu.Unlock()
		if ch != nil {
			ch <- msg
			return
		}
		r.answered(id, msg)
	case msg.IsRequest():
		switch msg.Method {
		case "session/request_permission":
			r.permit(msg)
		case "elicitation/create":
			r.ask(msg)
		default:
			r.logf("refused the agent's %s request", msg.Method)
			go func() { _ = r.conn.Refuse(msg.ID, msg.Method) }()
		}
	case msg.Method == "session/update":
		r.update(msg.Params)
	}
}

// answered takes the response to a prompt. A prompt sent mid-turn makes the
// agent answer the earlier one early, so only the last one left ends the turn.
func (r *run) answered(id int64, msg acp.Message) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.turn.prompts[id] {
		return
	}
	delete(r.turn.prompts, id)
	if id == r.turn.latest {
		r.turn.result = msg
	}
	if !r.turn.running() {
		r.endTurnLocked()
	}
}

func (r *run) endTurnLocked() {
	session := r.session
	r.flushThoughtLocked()
	// No update ends a sub-agent, and the turn stays open until each reports
	// back, so they end with it.
	for _, id := range r.turn.subagents {
		r.emitLocked("subagent_stop", map[string]any{"subagent_id": id}, session)
	}
	fields := map[string]any{}
	if text := r.turn.message.take(); text != "" {
		fields["message"] = assistant(text)
	}
	if r.context.used > 0 && r.context.window > 0 {
		fields["context"] = map[string]any{"tokens": r.context.used, "context_window": r.context.window}
	}
	if result := r.turn.result; result.Error != nil {
		fields["stopReason"], fields["errorMessage"] = "error", result.Error.Error()
	} else {
		var response struct {
			StopReason string `json:"stopReason"`
		}
		_ = json.Unmarshal(result.Result, &response)
		switch response.StopReason {
		case "end_turn", "":
		case "cancelled":
			fields["stopReason"] = "aborted"
		default:
			fields["stopReason"], fields["errorMessage"] = "error", "the turn stopped: "+response.StopReason
		}
	}
	r.emitLocked("agent_settled", fields, session)
	close(r.turn.ended)
}

// permit allows one call. Refusing is the guard's job: a rejected permission
// ends the whole turn.
func (r *run) permit(msg acp.Message) {
	var params struct {
		Options []struct {
			OptionID string `json:"optionId"`
			Kind     string `json:"kind"`
		} `json:"options"`
	}
	if err := json.Unmarshal(msg.Params, &params); err == nil {
		for _, option := range params.Options {
			if option.Kind == "allow_once" {
				r.reply(msg.ID, map[string]any{"outcome": map[string]any{"outcome": "selected", "optionId": option.OptionID}})
				return
			}
		}
	}
	r.logf("a permission request offered no single allowance; cancelled")
	r.reply(msg.ID, map[string]any{"outcome": map[string]any{"outcome": "cancelled"}})
}

// update records what one session/update says. Only the kinds the activity
// hooks have words for are read; an agent reports no compaction.
func (r *run) update(params json.RawMessage) {
	var body struct {
		Update struct {
			Kind string `json:"sessionUpdate"`
			// Content is an object on a message chunk and a list on a tool call.
			Content    json.RawMessage `json:"content"`
			MessageID  string          `json:"messageId"`
			ToolCallID string          `json:"toolCallId"`
			Name       string          `json:"name"`
			ToolKind   string          `json:"kind"`
			Title      string          `json:"title"`
			Status     string          `json:"status"`
			Args       map[string]any  `json:"args"`
			RawInput   map[string]any  `json:"rawInput"`
			Used       int64           `json:"used"`
			Size       int64           `json:"size"`
		} `json:"update"`
	}
	if err := json.Unmarshal(params, &body); err != nil {
		r.logf("decode session/update: %v", err)
		return
	}
	u := body.Update
	r.mu.Lock()
	defer r.mu.Unlock()
	if u.Kind == "usage_update" {
		r.context.used, r.context.window = u.Used, u.Size
		return
	}
	// Outside a turn there is nothing for an event to end it.
	if !r.turn.running() {
		return
	}
	switch u.Kind {
	case "agent_message_chunk", "agent_thought_chunk":
		var content struct {
			Text string `json:"text"`
		}
		if json.Unmarshal(u.Content, &content) != nil || content.Text == "" {
			return
		}
		if u.Kind == "agent_thought_chunk" {
			r.flushMessageLocked()
			if r.turn.thought.id != u.MessageID {
				r.flushThoughtLocked()
			}
			r.turn.thought.add(u.MessageID, content.Text)
			return
		}
		r.flushThoughtLocked()
		if r.turn.message.id != u.MessageID {
			r.flushMessageLocked()
		}
		r.turn.message.add(u.MessageID, content.Text)
	case "tool_call", "tool_call_update":
		if u.ToolCallID == "" {
			return
		}
		session := r.session
		t := r.turn.tools[u.ToolCallID]
		if t == nil {
			name := u.Name
			for _, fallback := range []string{u.ToolKind, u.Title} {
				if name == "" {
					name = fallback
				}
			}
			if name == "" || len(r.turn.tools) >= maxTurnTools {
				return
			}
			args := u.Args
			if args == nil {
				args = u.RawInput
			}
			call := acp.ToolCall{Name: name}
			if r.opts.Profile.Tool != nil {
				call = r.opts.Profile.Tool(name, args)
			}
			r.flushThoughtLocked()
			r.flushMessageLocked()
			t = &tool{name: call.Name}
			r.turn.tools[u.ToolCallID] = t
			r.emitLocked("tool_execution_start", map[string]any{"tool_name": call.Name, "tool_call_id": u.ToolCallID, "args": call.Args}, session)
			if sub := call.Subagent; sub != nil {
				r.turn.subagents = append(r.turn.subagents, u.ToolCallID)
				r.emitLocked("subagent_start", map[string]any{"subagent_id": u.ToolCallID, "agent_type": sub.Type, "description": capText(sub.Task, maxPromptBytes)}, session)
			}
		}
		if !t.ended && (u.Status == "completed" || u.Status == "failed") {
			t.ended = true
			r.emitLocked("tool_execution_end", map[string]any{"tool_name": t.name, "tool_call_id": u.ToolCallID}, session)
		}
	}
}

// flushMessageLocked records the message gathered so far as one the turn went on
// from.
func (r *run) flushMessageLocked() {
	if text := r.turn.message.take(); text != "" {
		r.emitLocked("say", map[string]any{"message": assistant(text)}, r.session)
	}
}

func (r *run) flushThoughtLocked() {
	if text := r.turn.thought.take(); text != "" {
		r.emitLocked("thinking", map[string]any{"message": assistant(text)}, r.session)
	}
}

func assistant(text string) map[string]any {
	return map[string]any{"role": "assistant", "content": text}
}

func (c *chunks) add(id, text string) {
	c.id = id
	if room := maxTextBytes - c.text.Len(); room > 0 {
		c.text.WriteString(capText(text, room))
	}
}

func (c *chunks) take() string {
	text := strings.TrimSpace(c.text.String())
	c.id = ""
	c.text.Reset()
	return text
}

// capText cuts text to at most limit bytes on a rune boundary.
func capText(text string, limit int) string {
	if len(text) <= limit {
		return text
	}
	for limit > 0 && !utf8.RuneStart(text[limit]) {
		limit--
	}
	return text[:limit]
}
