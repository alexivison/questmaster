//go:build linux || darwin

package pendingprompt

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const claudeQuestions = `[{"question":"Which color?","header":"Color","options":[{"label":"Red","description":"warm"},{"label":"Blue","description":"cool"}],"multiSelect":false},` +
	`{"question":"Which <toppings>?","header":"Toppings","options":[{"label":"Ham, smoked","description":""},{"label":"Olives","description":""},{"label":"Say \"hi\"","description":""},{"label":"a,b","description":""}],"multiSelect":true}]`

func claudeRequest(t *testing.T, fields map[string]any) ClaudeRequest {
	t.Helper()
	payload := map[string]any{
		"session_id": "conv-1", "prompt_id": "turn-1", "hook_event_name": "PermissionRequest",
		"tool_name": "AskUserQuestion", "tool_input": json.RawMessage(`{"questions":` + claudeQuestions + `}`),
	}
	for k, v := range fields {
		payload[k] = v
	}
	data, err := marshalPlain(payload)
	if err != nil {
		t.Fatal(err)
	}
	r, err := ParseClaude(data)
	if err != nil {
		t.Fatal(err)
	}
	return r
}

func TestClaudeQuestionPrompt(t *testing.T) {
	t.Parallel()
	p, ok := claudeRequest(t, nil).Prompt()
	if !ok || !p.Answerable || p.Kind != KindQuestion || len(p.Questions) != 2 {
		t.Fatalf("Prompt() = %+v, %v", p, ok)
	}
	first := p.Questions[0]
	if first.Text != "Which color?" || first.Header != "Color" || first.Multi || !first.FreeText ||
		len(first.Options) != 2 || first.Options[0] != (Option{Label: "Red", Description: "warm"}) {
		t.Fatalf("question = %+v", first)
	}
	if !p.Questions[1].Multi {
		t.Fatal("second question is not multi")
	}
}

func TestClaudePromptNotPublished(t *testing.T) {
	t.Parallel()
	for name, fields := range map[string]map[string]any{
		"sub-agent":            {"agent_id": "agent-1"},
		"sub-agent permission": {"agent_id": "agent-1", "tool_name": "Bash", "tool_input": map[string]any{"command": "ls"}},
		"no tool":              {"tool_name": ""},
	} {
		if p, ok := claudeRequest(t, fields).Prompt(); ok {
			t.Errorf("%s: Prompt() = %+v, want none", name, p)
		}
	}
}

func TestClaudePromptNotAnswerable(t *testing.T) {
	t.Parallel()
	question := func(extra string) string {
		return fmt.Sprintf(`{"questions":[{"question":"Which?","options":[{"label":"a"}]%s}]}`, extra)
	}
	tests := []struct {
		name, input, reason string
		questions           int
	}{
		{name: "too large", input: `{"questions":[{"question":"` + strings.Repeat("a", MaxContentBytes) + `"}]}`, reason: reasonTooLarge},
		{name: "not questions", input: `{"questions":"x"}`, reason: reasonUnknownForm},
		{name: "none", input: `{"questions":[]}`, reason: reasonUnknownForm},
		{name: "unknown kind", input: question(`,"kind":"number"`), reason: reasonUnknownForm, questions: 1},
		{name: "same question twice", input: `{"questions":[{"question":"Which?"},{"question":"Which?"}]}`, reason: reasonUnknownForm, questions: 2},
		{name: "same label twice", input: `{"questions":[{"question":"Which?","options":[{"label":"a"},{"label":"a"}]}]}`, reason: reasonUnknownForm, questions: 1},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			p, ok := claudeRequest(t, map[string]any{"tool_input": json.RawMessage(tc.input)}).Prompt()
			if !ok || p.Answerable || p.Reason != tc.reason || len(p.Questions) != tc.questions {
				t.Fatalf("Prompt() = answerable %v reason %q questions %d, %v", p.Answerable, p.Reason, len(p.Questions), ok)
			}
		})
	}
}

// The values are the ones Claude Code 2.1.358's own dialog reports.
func TestClaudeOutput(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name    string
		answers []QuestionAnswer
		want    map[string]string
	}{
		{
			name:    "picks",
			answers: []QuestionAnswer{{Selected: []string{"Blue"}}, {Selected: []string{"Ham, smoked", "Olives"}}},
			want:    map[string]string{"Which color?": "Blue", "Which <toppings>?": `"Ham, smoked", Olives`},
		},
		{
			name:    "quotes and free text",
			answers: []QuestionAnswer{{Text: "x, y"}, {Selected: []string{`Say "hi"`, "a,b"}, Text: `say "yo" ok`}},
			want:    map[string]string{"Which color?": "x, y", "Which <toppings>?": `"Say \"hi\"", a,b, "say \"yo\" ok"`},
		},
	}
	r := claudeRequest(t, nil)
	p, _ := r.Prompt()
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			checked, err := p.Check(Answer{Answers: tc.answers})
			if err != nil {
				t.Fatal(err)
			}
			out, err := r.Output(checked)
			if err != nil {
				t.Fatal(err)
			}
			var got struct {
				Hook struct {
					Event    string `json:"hookEventName"`
					Decision struct {
						Behavior string `json:"behavior"`
						Input    struct {
							Questions json.RawMessage   `json:"questions"`
							Answers   map[string]string `json:"answers"`
						} `json:"updatedInput"`
					} `json:"decision"`
				} `json:"hookSpecificOutput"`
			}
			if err := json.Unmarshal(out, &got); err != nil {
				t.Fatal(err)
			}
			decision := got.Hook.Decision
			if got.Hook.Event != "PermissionRequest" || decision.Behavior != "allow" {
				t.Fatalf("output = %s", out)
			}
			if string(decision.Input.Questions) != claudeQuestions {
				t.Fatalf("questions changed: %s", decision.Input.Questions)
			}
			if len(decision.Input.Answers) != len(tc.want) {
				t.Fatalf("answers = %v", decision.Input.Answers)
			}
			for q, want := range tc.want {
				if decision.Input.Answers[q] != want {
					t.Errorf("answer to %q = %q, want %q", q, decision.Input.Answers[q], want)
				}
			}
		})
	}
}

func TestClaudeEnded(t *testing.T) {
	t.Parallel()
	r := claudeRequest(t, nil)
	p, _ := r.Prompt()
	answered := json.RawMessage(`{"answers":{"Which color?":"Red"},"annotations":{},"questions":` + claudeQuestions + `}`)
	base := ClaudeEvent{Conversation: "conv-1", Turn: "turn-2"}
	tests := []struct {
		name  string
		event ClaudeEvent
		want  bool
	}{
		{name: "tool end", event: ClaudeEvent{Action: "tool_end", Conversation: "conv-1", Tool: "AskUserQuestion", ToolInput: answered}, want: true},
		{name: "another call ends", event: ClaudeEvent{Action: "tool_end", Conversation: "conv-1", Tool: "AskUserQuestion", ToolInput: json.RawMessage(`{"questions":[]}`)}},
		{name: "another tool ends", event: ClaudeEvent{Action: "tool_end", Conversation: "conv-1", Tool: "Read", ToolInput: json.RawMessage(`{}`)}},
		{name: "turn done", event: ClaudeEvent{Action: "done"}, want: true},
		{name: "interrupted", event: ClaudeEvent{Action: "interrupted"}, want: true},
		{name: "failed", event: ClaudeEvent{Action: "failed"}, want: true},
		{name: "session ended", event: ClaudeEvent{Action: "stopped"}, want: true},
		{name: "new prompt while idle", event: ClaudeEvent{Action: "working"}, want: true},
		{name: "prompt queued mid-turn", event: ClaudeEvent{Action: "working", Busy: true}},
		{name: "same turn", event: ClaudeEvent{Action: "working", Turn: "turn-1"}},
		{name: "tool start", event: ClaudeEvent{Action: "tool_start"}},
		{name: "plan ends elsewhere", event: ClaudeEvent{Action: "tool_end", Conversation: "conv-1", Tool: "ExitPlanMode", ToolInput: json.RawMessage(`{"plan":"1. Do it"}`)}},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			e := tc.event
			if e.Conversation == "" {
				e.Conversation = base.Conversation
			}
			if e.Turn == "" {
				e.Turn = base.Turn
			}
			ends := ClaudeEnded(e)
			if got := ends != nil && ends(p, r.Match()); got != tc.want {
				t.Fatalf("ends = %v, want %v", got, tc.want)
			}
			e.Conversation = "nested-run"
			if ends := ClaudeEnded(e); ends != nil && ends(p, r.Match()) {
				t.Fatal("another conversation's event ends the prompt")
			}
		})
	}
}

func TestClaudeClosed(t *testing.T) {
	t.Parallel()
	since := time.UnixMilli(1_000_000)
	record := func(session, status string, at int64) string {
		return fmt.Sprintf(`{"sessionId":%q,"status":%q,"statusUpdatedAt":%d}`, session, status, at)
	}
	tests := []struct {
		name    string
		records []string // "" is no file
		want    bool
	}{
		{name: "dialog closes to busy", records: []string{record("conv", "waiting", 1_000_100), record("conv", "busy", 1_000_200)}, want: true},
		{name: "dialog closes to idle", records: []string{record("conv", "waiting", 1_000_100), record("conv", "idle", 1_000_200)}, want: true},
		{name: "still open", records: []string{record("conv", "waiting", 1_000_100), record("conv", "waiting", 1_000_100)}},
		{name: "no record", records: []string{"", ""}},
		{name: "record goes missing", records: []string{record("conv", "waiting", 1_000_100), ""}},
		{name: "record goes unreadable", records: []string{record("conv", "waiting", 1_000_100), "{"}},
		{name: "unknown status", records: []string{record("conv", "waiting", 1_000_100), record("conv", "thinking", 1_000_200)}},
		{name: "unknown fields only", records: []string{record("conv", "waiting", 1_000_100), `{"sessionId":"conv","state":"busy"}`}},
		{name: "never seen waiting", records: []string{record("conv", "busy", 1_000_100), record("conv", "idle", 1_000_200)}},
		{name: "earlier dialog", records: []string{record("conv", "waiting", 100), record("conv", "busy", 1_000_200)}},
		{name: "another conversation", records: []string{record("other", "waiting", 1_000_100), record("other", "busy", 1_000_200)}},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			dir := t.TempDir()
			path := filepath.Join(dir, "sessions", "42.json")
			if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
				t.Fatal(err)
			}
			closed := ClaudeClosed(dir, 42, "conv", since)
			got := false
			for _, r := range tc.records {
				os.Remove(path) //nolint:errcheck
				if r != "" {
					if err := os.WriteFile(path, []byte(r), 0o600); err != nil {
						t.Fatal(err)
					}
				}
				got = closed()
			}
			if got != tc.want {
				t.Fatalf("closed = %v, want %v", got, tc.want)
			}
		})
	}
}

func claudePlan(t *testing.T, input string) ClaudeRequest {
	t.Helper()
	return claudeRequest(t, map[string]any{"tool_name": "ExitPlanMode", "tool_input": json.RawMessage(input)})
}

func TestClaudePlanPrompt(t *testing.T) {
	t.Parallel()
	p, ok := claudePlan(t, `{"plan":"# Plan\n1. Do it","planFilePath":"/tmp/plans/example.md"}`).Prompt()
	if !ok || !p.Answerable || p.Kind != KindPlan || p.Plan != "# Plan\n1. Do it" {
		t.Fatalf("Prompt() = %+v, %v", p, ok)
	}
	for name, tc := range map[string]struct{ input, reason string }{
		"no plan":   {`{"planFilePath":"/tmp/plans/example.md"}`, reasonUnknownForm},
		"too large": {`{"plan":"` + strings.Repeat("a", MaxContentBytes) + `"}`, reasonTooLarge},
	} {
		p, ok := claudePlan(t, tc.input).Prompt()
		if !ok || p.Answerable || p.Reason != tc.reason || p.Plan != "" {
			t.Errorf("%s: Prompt() = answerable %v reason %q, %v", name, p.Answerable, p.Reason, ok)
		}
	}
}

func TestClaudePlanOutput(t *testing.T) {
	t.Parallel()
	r := claudePlan(t, `{"plan":"a < b","planFilePath":"/tmp/plans/example.md"}`)
	const head = `{"hookSpecificOutput":{"decision":{`
	const tail = `},"hookEventName":"PermissionRequest"}}`
	for name, tc := range map[string]struct {
		answer Answer
		want   string
	}{
		"approve":              {Answer{Decision: DecisionApprove}, `"behavior":"allow","updatedInput":{"plan":"a < b","planFilePath":"/tmp/plans/example.md"}`},
		"reject":               {Answer{Decision: DecisionReject}, `"behavior":"deny","message":"` + claudePlanRejection + `"`},
		"reject with a reason": {Answer{Decision: DecisionReject, Message: "add a test"}, `"behavior":"deny","message":"add a test"`},
	} {
		out, err := r.Output(tc.answer)
		if err != nil || string(out) != head+tc.want+tail {
			t.Errorf("%s: Output() = %s, %v", name, out, err)
		}
	}
	if out, err := r.Output(Answer{}); err == nil {
		t.Errorf("Output() without a decision = %s", out)
	}
}

// A plan edited in the terminal before approval still ends its prompt.
func TestClaudePlanEnded(t *testing.T) {
	t.Parallel()
	r := claudePlan(t, `{"plan":"1. Do it"}`)
	p, _ := r.Prompt()
	ends := ClaudeEnded(ClaudeEvent{Action: "tool_end", Conversation: "conv-1", Tool: "ExitPlanMode", ToolInput: json.RawMessage(`{"plan":"1. Do it better"}`)})
	if !ends(p, r.Match()) {
		t.Fatal("the plan's tool end does not end its prompt")
	}
}

func TestClaudePermission(t *testing.T) {
	t.Parallel()
	bash := func(input string) ClaudeRequest {
		return claudeRequest(t, map[string]any{"tool_name": "Bash", "tool_input": json.RawMessage(input)})
	}
	r := bash(`{"command":"make <all> && echo done","description":"Build"}`)
	p, ok := r.Prompt()
	if !ok || !p.Answerable || p.Kind != KindPermission || p.Tool != "Bash" ||
		p.Input != "{\n  \"command\": \"make <all> && echo done\",\n  \"description\": \"Build\"\n}" {
		t.Fatalf("Prompt() = %+v, %v", p, ok)
	}
	p, ok = bash(`{"command":"` + strings.Repeat("a", MaxContentBytes) + `"}`).Prompt()
	if !ok || p.Answerable || p.Reason != reasonTooLarge || p.Input != "" || p.Tool != "Bash" {
		t.Fatalf("too large: Prompt() = answerable %v reason %q input %d bytes", p.Answerable, p.Reason, len(p.Input))
	}

	const head = `{"hookSpecificOutput":{"decision":{`
	const tail = `},"hookEventName":"PermissionRequest"}}`
	for name, tc := range map[string]struct {
		answer Answer
		want   string
	}{
		"approve": {Answer{Decision: DecisionApprove}, `"behavior":"allow"`},
		"reject":  {Answer{Decision: DecisionReject}, `"behavior":"deny","message":"` + claudeRejection + `"`},
	} {
		out, err := r.Output(tc.answer)
		if err != nil || string(out) != head+tc.want+tail {
			t.Errorf("%s: Output() = %s, %v", name, out, err)
		}
	}
	for _, a := range []Answer{{}, {Decision: "allow"}, {Answers: []QuestionAnswer{{Text: "yes"}}}} {
		if out, err := r.Output(a); err == nil {
			t.Errorf("Output(%+v) = %s, want an error", a, out)
		}
	}

	ran := ClaudeEvent{Action: "tool_end", Conversation: "conv-1", Tool: "Bash", ToolInput: json.RawMessage(`{"description":"Build","command":"make <all> && echo done"}`)}
	if !ClaudeEnded(ran)(p, r.Match()) {
		t.Error("the call's tool end does not end its prompt")
	}
	ran.ToolInput = json.RawMessage(`{"command":"make other"}`)
	if ClaudeEnded(ran)(p, r.Match()) {
		t.Error("another call's tool end ends the prompt")
	}
}
