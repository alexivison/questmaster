//go:build linux || darwin

package pendingprompt

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// Claude asks through its PermissionRequest hook: the terminal dialog is shown
// while the hook runs, and the first answer wins. The hook is not stopped when
// the terminal wins, so ClaudeClosed and ClaudeEnded tell the waiter.

const (
	claudeQuestionTool = "AskUserQuestion"
	claudePlanTool     = "ExitPlanMode"
)

type claudeInput struct {
	SessionID string
	PromptID  string
	AgentID   string
	ToolName  string
	ToolInput json.RawMessage
}

// What Claude reads when a rejection has no message.
const (
	claudePlanRejection = "The user rejected this plan."
	claudeRejection     = "The user rejected this tool call."
)

// ClaudeRequest is one PermissionRequest hook payload.
type ClaudeRequest struct {
	in claudeInput
	// ambiguous is a payload whose own keys could be read two ways.
	ambiguous bool
}

// ParseClaude reads a PermissionRequest payload.
func ParseClaude(payload []byte) (ClaudeRequest, error) {
	fields, ambiguous, err := readFields(payload, "session_id", "prompt_id", "agent_id", "tool_name", "tool_input")
	if err != nil {
		return ClaudeRequest{}, fmt.Errorf("parse permission request: %w", err)
	}
	r := ClaudeRequest{in: claudeInput{ToolInput: fields["tool_input"]}, ambiguous: ambiguous}
	for name, into := range map[string]*string{
		"session_id": &r.in.SessionID, "prompt_id": &r.in.PromptID, "agent_id": &r.in.AgentID, "tool_name": &r.in.ToolName,
	} {
		if value := fields[name]; value != nil {
			if err := json.Unmarshal(value, into); err != nil {
				return ClaudeRequest{}, fmt.Errorf("parse permission request: %s: %w", name, err)
			}
		}
	}
	return r, nil
}

// Prompt is what to publish. It reports false for a request the app does not
// take part in, among them every sub-agent's: Claude awaits a background
// sub-agent's hook before it shows the dialog, so waiting would hide it, and
// the payload does not say which sub-agents run in the background.
func (r ClaudeRequest) Prompt() (Prompt, bool) {
	if r.in.AgentID != "" || r.in.ToolName == "" {
		return Prompt{}, false
	}
	var p Prompt
	switch r.in.ToolName {
	case claudeQuestionTool:
		p.Kind = KindQuestion
	case claudePlanTool:
		p.Kind = KindPlan
	default:
		p.Kind, p.Tool = KindPermission, r.in.ToolName
	}
	var err error
	switch {
	case r.ambiguous:
		err = errAmbiguous
	case len(r.in.ToolInput) > MaxContentBytes:
		err = errTooDeep
	case p.Kind == KindQuestion:
		p.Questions, err = r.questions()
	case p.Kind == KindPlan:
		p.Plan, err = r.plan()
	default:
		p.Input, err = r.indentedInput()
	}
	switch {
	case errors.Is(err, errTooDeep):
		p.Reason = reasonTooLarge
	case err != nil:
		p.Reason = reasonUnknownForm
	default:
		p.Answerable = true
	}
	return p, true
}

// plan reads the plan, which Claude adds to the tool input from the plan file.
// The input's one declared field, allowedPrompts, is unused by Claude, so the
// plan is all an approval covers.
func (r ClaudeRequest) plan() (string, error) {
	input, err := decodeObject(r.in.ToolInput)
	if err != nil {
		return "", err
	}
	plan, err := field[string](input, "plan")
	if err == nil && strings.TrimSpace(plan) == "" {
		err = errForm
	}
	if err != nil {
		return "", err
	}
	return plan, nil
}

// indentedInput is the whole tool input, only re-indented, so every key shows.
func (r ClaudeRequest) indentedInput() (string, error) {
	if deeperThan(r.in.ToolInput) {
		return "", errTooDeep
	}
	var out bytes.Buffer
	if err := json.Indent(&out, r.in.ToolInput, "", "  "); err != nil {
		return "", err
	}
	return out.String(), nil
}

// questions reads the tool input. It returns an error when an answer could not
// be given faithfully: Claude names questions and options by their text.
func (r ClaudeRequest) questions() ([]Question, error) {
	input, err := decodeObject(r.in.ToolInput)
	if err != nil {
		return nil, err
	}
	list, err := field[[]any](input, "questions")
	if err == nil && len(list) == 0 {
		err = errForm
	}
	if err != nil {
		return nil, err
	}
	var questions []Question
	var form error
	asked := map[string]bool{}
	for _, item := range list {
		in, ok := item.(object)
		if !ok {
			return nil, errForm
		}
		text, textErr := field[string](in, "question")
		header, headerErr := field[string](in, "header")
		kind, kindErr := field[string](in, "kind")
		multi, multiErr := field[bool](in, "multiSelect")
		choices, optionsErr := options(in)
		if err := errors.Join(textErr, headerErr, kindErr, multiErr, optionsErr); err != nil {
			return nil, err
		}
		if text == "" || asked[text] || (kind != "" && kind != "choice") {
			form = errForm
		}
		asked[text] = true
		labels := map[string]bool{}
		for _, option := range choices {
			if option.Label == "" || labels[option.Label] {
				form = errForm
			}
			labels[option.Label] = true
		}
		questions = append(questions, Question{Header: header, Text: text, Multi: multi, FreeText: true, Options: choices})
	}
	return questions, form
}

// Match identifies the request among the harness's later events.
func (r ClaudeRequest) Match() Match {
	return Match{Conversation: r.in.SessionID, Turn: r.in.PromptID, Call: claudeCall(r.in.ToolName, r.in.ToolInput)}
}

// Output is what the hook prints to give Claude an answer already checked
// against the prompt.
func (r ClaudeRequest) Output(a Answer) ([]byte, error) {
	if r.in.ToolName != claudeQuestionTool {
		return r.decide(a)
	}
	var input map[string]json.RawMessage
	if err := json.Unmarshal(r.in.ToolInput, &input); err != nil {
		return nil, fmt.Errorf("answer %s: %w", r.in.ToolName, err)
	}
	questions, err := r.questions()
	if err != nil || len(questions) != len(a.Answers) {
		return nil, fmt.Errorf("answer %s: %d answers for %d questions", r.in.ToolName, len(a.Answers), len(questions))
	}
	answers := make(map[string]string, len(questions))
	for i, q := range questions {
		value, err := claudeAnswer(q, a.Answers[i])
		if err != nil {
			return nil, err
		}
		answers[q.Text] = value
	}
	encoded, err := marshalPlain(answers)
	if err != nil {
		return nil, err
	}
	input["answers"] = encoded
	return claudeDecision(map[string]any{"behavior": "allow", "updatedInput": input})
}

// decide approves or rejects a plan or a tool call. Only an approval the user
// sent allows anything. Claude ignores an allow of a plan without the input, so
// that one carries it back unchanged.
func (r ClaudeRequest) decide(a Answer) ([]byte, error) {
	plan := r.in.ToolName == claudePlanTool
	switch a.Decision {
	case DecisionApprove:
		allow := map[string]any{"behavior": "allow"}
		if plan {
			allow["updatedInput"] = r.in.ToolInput
		}
		return claudeDecision(allow)
	case DecisionReject:
		message := a.Message
		switch {
		case message != "":
		case plan:
			message = claudePlanRejection
		default:
			message = claudeRejection
		}
		return claudeDecision(map[string]any{"behavior": "deny", "message": message})
	}
	return nil, fmt.Errorf("answer %s: no decision", r.in.ToolName)
}

func claudeDecision(decision map[string]any) ([]byte, error) {
	return marshalPlain(map[string]any{"hookSpecificOutput": map[string]any{
		"hookEventName": "PermissionRequest",
		"decision":      decision,
	}})
}

// claudeAnswer writes an answer as Claude Code 2.1.358's own dialog does: one
// string, and for a question that takes several, the picks and then the free
// text joined by ", ", each quoted if it holds that separator or a quote.
func claudeAnswer(q Question, a QuestionAnswer) (string, error) {
	items := a.Selected
	if a.Text != "" {
		items = append(append([]string{}, items...), a.Text)
	}
	if len(items) == 0 {
		return "", fmt.Errorf("answer %s: no answer to %q", claudeQuestionTool, q.Header)
	}
	if !q.Multi {
		return items[0], nil
	}
	joined := make([]string, len(items))
	for i, item := range items {
		if strings.Contains(item, ", ") || strings.Contains(item, `"`) {
			quoted, err := marshalPlain(item)
			if err != nil {
				return "", err
			}
			item = string(quoted)
		}
		joined[i] = item
	}
	return strings.Join(joined, ", "), nil
}

// marshalPlain is json.Marshal without HTML escaping, so that < > and & reach
// the agent as written.
func marshalPlain(v any) ([]byte, error) {
	var out bytes.Buffer
	encoder := json.NewEncoder(&out)
	encoder.SetEscapeHTML(false)
	if err := encoder.Encode(v); err != nil {
		return nil, err
	}
	return bytes.TrimSuffix(out.Bytes(), []byte("\n")), nil
}

// claudeCall identifies a tool call: the request carries no tool_use_id. An
// answered question's input gains the answers, so only the questions count, and
// a plan can be edited in the terminal before it is approved, so its tool alone
// does.
func claudeCall(tool string, input json.RawMessage) string {
	if tool == claudePlanTool {
		return tool
	}
	var fields map[string]any
	if err := json.Unmarshal(input, &fields); err != nil {
		return tool
	}
	var identity any = asStateHooksRead(fields)
	if tool == claudeQuestionTool {
		identity = asStateHooksRead(fields["questions"])
	}
	canonical, err := json.Marshal(identity)
	if err != nil {
		return tool
	}
	sum := sha256.Sum256(canonical)
	return tool + ":" + hex.EncodeToString(sum[:8])
}

// asStateHooksRead is v as a state hook gets it from a large payload, where its
// stdin reader blanks strings over 64 KiB and drops tool_response values.
func asStateHooksRead(v any) any {
	switch v := v.(type) {
	case string:
		if len(v) > 64<<10 {
			return ""
		}
	case []any:
		for i := range v {
			v[i] = asStateHooksRead(v[i])
		}
	case map[string]any:
		for key := range v {
			if key == "tool_response" {
				v[key] = nil
			} else {
				v[key] = asStateHooksRead(v[key])
			}
		}
	}
	return v
}

// ClaudeEvent is a state hook's event from the master's own Claude agent.
type ClaudeEvent struct {
	// Action is the hook action, as `questmaster hook` takes it.
	Action       string
	Conversation string
	Turn         string
	Tool         string
	ToolInput    json.RawMessage
	// Busy is whether the agent was mid-turn before the event.
	Busy bool
}

// ClaudeEnded reports which prompts the event shows are closed. It returns nil
// for an event that closes none. Events of another conversation, such as a
// nested claude run's, close none.
func ClaudeEnded(e ClaudeEvent) func(Prompt, Match) bool {
	same := func(m Match) bool { return m.Conversation == e.Conversation }
	switch e.Action {
	case "tool_end":
		call := claudeCall(e.Tool, e.ToolInput)
		return func(_ Prompt, m Match) bool { return same(m) && m.Call == call }
	case "done", "interrupted", "failed", "stopped":
		return func(_ Prompt, m Match) bool { return same(m) }
	case "working":
		// UserPromptSubmit also fires when a prompt typed mid-turn is queued,
		// while the dialog is still open.
		if e.Busy {
			return nil
		}
		return func(_ Prompt, m Match) bool { return same(m) && m.Turn != e.Turn }
	}
	return nil
}

// ClaudeClosed watches Claude's record of its own state for the dialog closing.
// The record, <config dir>/sessions/<pid>.json, is undocumented (read on Claude
// Code 2.1.358), so it is one signal of several: only a change from "waiting"
// to a status known to follow a dialog closes the prompt. A missing or
// unreadable record, an unknown field or status, means no signal.
func ClaudeClosed(configDir string, pid int, conversation string, since time.Time) func() bool {
	path := filepath.Join(configDir, "sessions", strconv.Itoa(pid)+".json")
	var waiting int64
	return func() bool {
		var record struct {
			SessionID       string `json:"sessionId"`
			Status          string `json:"status"`
			StatusUpdatedAt int64  `json:"statusUpdatedAt"`
		}
		data, err := os.ReadFile(path)
		if err != nil || json.Unmarshal(data, &record) != nil || record.SessionID != conversation {
			return false
		}
		switch record.Status {
		case "waiting":
			// An older stamp is an earlier dialog's.
			if waiting == 0 && record.StatusUpdatedAt >= since.Add(-2*time.Second).UnixMilli() {
				waiting = record.StatusUpdatedAt
			}
		case "busy", "idle":
			return waiting != 0 && record.StatusUpdatedAt > waiting
		}
		return false
	}
}
