// Command fakeacp stands in for an Agent Client Protocol agent in tests: JSON-RPC
// over stdin and stdout, a model and a thought_level setting, conversations it
// can resume (kept under --gemini_dir), and turns picked by words in the prompt:
//
//	RUN-TOOL      a shell tool call that asks permission
//	SUB-AGENT     a sub-agent call
//	ASK-QUESTION  a form elicitation with two options and a free-text field
//	HANG          no response until it is cancelled or steered
//	FAIL-TURN     an error response
//	DIE           it exits
//
// A prompt sent while one is unanswered answers the earlier one with end_turn,
// as Antigravity does. Anything else gets a thought, a message "GOT <text>" and
// end_turn. It exits when stdin closes.
//
// Everything it does is appended to fake-acp.log next to the executable.
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

var logPath string

func logf(format string, args ...any) {
	f, err := os.OpenFile(logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return
	}
	defer f.Close()
	fmt.Fprintf(f, format+"\n", args...)
}

type message struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
	Result  json.RawMessage `json:"result,omitempty"`
}

type agent struct {
	home    string
	session string
	model   string
	level   string
	// open are the unanswered prompts, oldest first.
	open []json.RawMessage
	// waiting is what to do with the client's next response, by request id.
	waiting map[string]func(json.RawMessage)
	next    int
}

func send(v map[string]any) {
	v["jsonrpc"] = "2.0"
	data, _ := json.Marshal(v)
	os.Stdout.Write(append(data, '\n'))
}

func respond(id json.RawMessage, result any) { send(map[string]any{"id": id, "result": result}) }

func fail(id json.RawMessage, text string) {
	send(map[string]any{"id": id, "error": map[string]any{"code": -32603, "message": text}})
}

func (a *agent) update(fields map[string]any) {
	send(map[string]any{"method": "session/update", "params": map[string]any{"sessionId": a.session, "update": fields}})
}

func (a *agent) chunk(kind, id, text string) {
	a.update(map[string]any{"sessionUpdate": kind, "messageId": id, "content": map[string]any{"type": "text", "text": text}})
}

// request asks the client, and then runs with its answer.
func (a *agent) request(method string, params map[string]any, then func(json.RawMessage)) {
	a.next++
	id := fmt.Sprintf("agent-%d", a.next)
	params["sessionId"] = a.session
	raw, _ := json.Marshal(id)
	a.waiting[string(raw)] = then
	send(map[string]any{"id": id, "method": method, "params": params})
}

func (a *agent) config() []any {
	option := func(id, category, current string, values ...string) map[string]any {
		var options []any
		for _, v := range values {
			options = append(options, map[string]any{"value": v, "name": "Fake " + v})
		}
		return map[string]any{"id": id, "category": category, "type": "select", "currentValue": current, "options": options}
	}
	return []any{
		option("model", "model", a.model, "fake-model", "other-model"),
		option("thought_level", "thought_level", a.level, "low", "high"),
	}
}

// end answers the newest unanswered prompt.
func (a *agent) end(reason string) {
	if len(a.open) == 0 {
		return
	}
	id := a.open[len(a.open)-1]
	a.open = a.open[:len(a.open)-1]
	a.update(map[string]any{"sessionUpdate": "usage_update", "used": 1200, "size": 100000})
	respond(id, map[string]any{"stopReason": reason})
}

func (a *agent) prompt(id json.RawMessage, text string) {
	logf("prompt: %s", strings.ReplaceAll(text, "\n", " "))
	for _, earlier := range a.open {
		respond(earlier, map[string]any{"stopReason": "end_turn"})
	}
	a.open = []json.RawMessage{id}
	call := func(name, kind string, args map[string]any, status string) map[string]any {
		a.next++
		return map[string]any{
			"sessionUpdate": "tool_call", "toolCallId": fmt.Sprintf("call-%d", a.next), "name": name,
			"kind": kind, "title": name, "status": status, "args": args, "rawInput": args,
		}
	}
	done := func(tool map[string]any, status string) {
		tool["sessionUpdate"], tool["status"] = "tool_call_update", status
		a.update(tool)
	}
	finish := func(text string) {
		a.chunk("agent_message_chunk", "step-final", text)
		a.end("end_turn")
	}
	switch {
	case strings.Contains(text, "RUN-TOOL"):
		a.chunk("agent_message_chunk", "step-1", "Running ")
		a.chunk("agent_message_chunk", "step-1", "a command.")
		tool := call("run_command", "execute", map[string]any{"CommandLine": "echo hello", "toolSummary": "Say hello"}, "pending")
		a.update(tool)
		a.request("session/request_permission", map[string]any{
			"toolCall": tool,
			"options": []any{
				map[string]any{"optionId": "no", "name": "Deny", "kind": "reject_once"},
				map[string]any{"optionId": "yes", "name": "Allow", "kind": "allow_once"},
			},
		}, func(result json.RawMessage) {
			logf("permission: %s", result)
			done(tool, "completed")
			finish("Ran it.")
		})
	case strings.Contains(text, "SUB-AGENT"):
		tool := call("invoke_subagent", "other", map[string]any{"TypeName": "researcher", "Prompt": "Look around."}, "in_progress")
		a.update(tool)
		done(tool, "completed")
		finish("Delegated.")
	case strings.Contains(text, "ASK-QUESTION"):
		tool := call("ask_question", "other", map[string]any{}, "in_progress")
		a.update(tool)
		a.request("elicitation/create", map[string]any{
			"toolCallId": tool["toolCallId"], "mode": "form", "message": "A question",
			"requestedSchema": map[string]any{"type": "object", "properties": map[string]any{
				"q1": map[string]any{"type": "string", "title": "Which colour?", "oneOf": []any{
					map[string]any{"const": "1", "title": "red"}, map[string]any{"const": "2", "title": "blue"},
				}},
				"q1_other": map[string]any{"type": "string", "title": "Other"},
			}},
		}, func(result json.RawMessage) {
			logf("elicitation: %s", result)
			if strings.Contains(string(result), `"cancel"`) {
				return
			}
			done(tool, "completed")
			finish("Thanks.")
		})
	case strings.Contains(text, "HANG"):
		tool := call("run_command", "execute", map[string]any{"CommandLine": "sleep 600"}, "in_progress")
		a.update(tool)
	case strings.Contains(text, "FAIL-TURN"):
		a.open = nil
		fail(id, "the fake quota is used up")
	case strings.Contains(text, "DIE"):
		fmt.Fprintln(os.Stderr, "fake agent dying")
		os.Exit(3)
	default:
		a.chunk("agent_thought_chunk", "step-0", "Thinking about it.")
		finish("GOT " + text)
	}
}

func (a *agent) handle(msg message) {
	var params struct {
		SessionID string          `json:"sessionId"`
		ConfigID  string          `json:"configId"`
		Value     string          `json:"value"`
		Meta      json.RawMessage `json:"_meta"`
		Prompt    []struct {
			Text string `json:"text"`
		} `json:"prompt"`
	}
	_ = json.Unmarshal(msg.Params, &params)
	store := filepath.Join(a.home, "conversations")
	switch msg.Method {
	case "":
		if then := a.waiting[string(msg.ID)]; then != nil {
			delete(a.waiting, string(msg.ID))
			then(msg.Result)
		}
	case "initialize":
		respond(msg.ID, map[string]any{"protocolVersion": 1})
	case "session/new":
		a.session = fmt.Sprintf("fake-conversation-%d", os.Getpid())
		data, _ := os.ReadFile(store)
		_ = os.WriteFile(store, append(data, (a.session+"\n")...), 0o600)
		logf("session/new %s meta=%s", a.session, params.Meta)
		respond(msg.ID, map[string]any{"sessionId": a.session, "configOptions": a.config()})
	case "session/resume":
		data, _ := os.ReadFile(store)
		if !slices.Contains(strings.Fields(string(data)), params.SessionID) {
			fail(msg.ID, "Failed to read session "+params.SessionID)
			return
		}
		a.session = params.SessionID
		logf("session/resume %s meta=%s", a.session, params.Meta)
		respond(msg.ID, map[string]any{"configOptions": a.config()})
	case "session/set_config_option":
		logf("set %s=%s", params.ConfigID, params.Value)
		if params.ConfigID == "model" {
			a.model = params.Value
		} else {
			a.level = params.Value
		}
		respond(msg.ID, map[string]any{"configOptions": a.config()})
	case "session/prompt":
		var text string
		for _, block := range params.Prompt {
			text += block.Text
		}
		a.prompt(msg.ID, text)
	case "session/cancel":
		logf("cancel")
		for _, id := range a.open {
			respond(id, map[string]any{"stopReason": "cancelled"})
		}
		a.open = nil
	}
}

func main() {
	exe, _ := os.Executable()
	logPath = filepath.Join(filepath.Dir(exe), "fake-acp.log")
	a := &agent{model: "fake-model", level: "high", waiting: map[string]func(json.RawMessage){}}
	for _, arg := range os.Args[1:] {
		if dir, ok := strings.CutPrefix(arg, "--gemini_dir="); ok {
			a.home = dir
		}
	}
	logf("start pid=%d args=%s", os.Getpid(), strings.Join(os.Args[1:], " "))
	in := bufio.NewReaderSize(os.Stdin, 1<<20)
	for {
		line, err := in.ReadBytes('\n')
		if err != nil {
			logf("stdin closed")
			return
		}
		var msg message
		if json.Unmarshal(line, &msg) == nil {
			a.handle(msg)
		}
	}
}
