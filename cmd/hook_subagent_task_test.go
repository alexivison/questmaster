package cmd

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

// subagentLines is every summon, dismiss and task entry the run recorded, as
// "kind id text" and " | task" when the entry carries one.
func subagentLines(rec *recordedHookCalls) []string {
	var lines []string
	for _, event := range rec.events {
		for _, entry := range chatEntries(event) {
			kind, _ := entry["chat_kind"].(string)
			if kind != "summon" && kind != "dismiss" && kind != "task" {
				continue
			}
			line := fmt.Sprintf("%s %s %s", kind, entry["chat_subagent"], entry["chat_text"])
			if task, ok := entry["chat_summary"].(string); ok {
				line += " | " + task
			}
			lines = append(lines, line)
		}
	}
	return lines
}

func writeFile(t *testing.T, path, text string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
}

func claudeAgentEnd(id, description string) hookPayload {
	return hookPayload{
		"tool_name": "Agent", "tool_input": hookPayload{"description": description},
		"tool_response": hookPayload{"agentId": id},
	}
}

func TestClaudeSubagentTask(t *testing.T) {
	const task = "Find the callers of sortKey"
	tests := []struct {
		name string
		meta string // the sub-agent's meta.json, "" for none
		want []string
	}{
		{"read from its own hook while it runs", `{"description":"` + task + `","agentType":"Explore"}`,
			[]string{"summon a1 Explore", "task a1 " + task, "dismiss a1 Explore"}},
		{"no meta.json", "", []string{"summon a1 Explore", "dismiss a1 Explore", "task a1 " + task}},
		{"malformed meta.json", `{"description":`, []string{"summon a1 Explore", "dismiss a1 Explore", "task a1 " + task}},
		{"reshaped meta.json", `{"description":{"text":"x"}}`, []string{"summon a1 Explore", "dismiss a1 Explore", "task a1 " + task}},
		{"oversized meta.json", `{"prompt":"` + strings.Repeat("x", maxSubagentMetaBytes) + `","description":"x"}`,
			[]string{"summon a1 Explore", "dismiss a1 Explore", "task a1 " + task}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, rec, run := tickingRunner(t)
			transcript := filepath.Join(t.TempDir(), "session.jsonl")
			own := hookPayload{"agent_id": "a1", "agent_type": "Explore", "transcript_path": transcript, "tool_name": "Read"}
			run("claude", "working", hookPayload{})
			run("claude", "subagent_start", own)
			if tt.meta != "" {
				writeFile(t, strings.TrimSuffix(transcript, ".jsonl")+"/subagents/agent-a1.meta.json", tt.meta)
			}
			run("claude", "tool_start", own)
			run("claude", "tool_end", own)
			run("claude", "subagent_stop", own)
			// A foreground call returns after its sub-agent stopped.
			run("claude", "tool_end", claudeAgentEnd("a1", task))
			if got := subagentLines(rec); !slices.Equal(got, tt.want) {
				t.Errorf("entries = %q, want %q", got, tt.want)
			}
		})
	}
}

// A background call returns at launch, before or after the start event.
func TestClaudeBackgroundSubagentTaskAtLaunch(t *testing.T) {
	_, rec, run := tickingRunner(t)
	transcript := filepath.Join(t.TempDir(), "session.jsonl")
	writeFile(t, strings.TrimSuffix(transcript, ".jsonl")+"/subagents/agent-a1.meta.json", `{"description":"from the file"}`)
	own := hookPayload{"agent_id": "a1", "agent_type": "Explore", "transcript_path": transcript, "tool_name": "Read"}
	run("claude", "working", hookPayload{})
	run("claude", "tool_end", claudeAgentEnd("a1", "from the call"))
	run("claude", "subagent_start", own)
	run("claude", "tool_start", own)
	run("claude", "subagent_stop", own)
	want := []string{"task a1 from the call", "summon a1 Explore", "dismiss a1 Explore"}
	if got := subagentLines(rec); !slices.Equal(got, want) {
		t.Errorf("entries = %q, want %q", got, want)
	}
}

func TestSubagentTaskIsNotActivity(t *testing.T) {
	panes := make([]state.PaneState, 2)
	for i, description := range []string{"", "Look around"} {
		_, rec, run := tickingRunner(t)
		run("claude", "working", hookPayload{})
		run("claude", "tool_start", hookPayload{"tool_name": "Bash", "tool_input": hookPayload{"command": "ls"}})
		run("claude", "done", hookPayload{"last_assistant_message": "All done."})
		panes[i] = run("claude", "tool_end", claudeAgentEnd("a1", description))
		if got := len(subagentLines(rec)); got != i {
			t.Fatalf("description %q wrote %d entries", description, got)
		}
	}
	without, with := panes[0], panes[1]
	if !with.LastChatAt.After(without.LastMessageAt) {
		t.Errorf("chat time %v did not move, so the app would not pull the entry", with.LastChatAt)
	}
	// The hook itself is the same; only the entry's own traces differ.
	with.TaskedSubagents, with.LastChatAt = nil, without.LastChatAt
	if !reflect.DeepEqual(with, without) {
		a, _ := json.Marshal(with)
		b, _ := json.Marshal(without)
		t.Errorf("a task entry changed the pane:\n%s\n%s", a, b)
	}
}

func TestTaskLine(t *testing.T) {
	t.Parallel()
	tests := []struct{ task, want string }{
		{"  \nFirst line\r\nsecond", "First line"},
		{"use password=hunter2 here", "use password=[redacted] here"},
		{strings.Repeat("é", 250), strings.Repeat("é", 200)},
		{" \n ", ""},
	}
	for _, tt := range tests {
		if got := taskLine(tt.task); got != tt.want {
			t.Errorf("taskLine(%q) = %q, want %q", tt.task, got, tt.want)
		}
	}
}

func TestTaskedSubagentsAreBounded(t *testing.T) {
	t.Parallel()
	var pane state.PaneState
	for i := range maxActiveSubagents + 3 {
		noteTaskRecorded(&pane, fmt.Sprint(i))
	}
	if len(pane.TaskedSubagents) != maxActiveSubagents || pane.TaskedSubagents[0] != "3" {
		t.Errorf("kept %d from %q, want the newest %d", len(pane.TaskedSubagents), pane.TaskedSubagents[0], maxActiveSubagents)
	}
}

// The header and tool payload shapes are Codex 0.142 (v1) and 0.170+ (v2)
// records with invented values.
func codexHeader(id, source string) string {
	return `{"timestamp":"2026-01-01T00:00:00Z","type":"session_meta","payload":{"id":"` + id +
		`","cwd":"/work/app","source":` + source + `}}` + "\n" + `{"type":"event_msg"}` + "\n"
}

func TestCodexSubagentName(t *testing.T) {
	v2 := `{"subagent":{"thread_spawn":{"parent_thread_id":"p","depth":1,"agent_path":"/root/review_auth_flow"}}}`
	tests := []struct{ name, rollout, task string }{
		{"v2", codexHeader("c1", v2), "review_auth_flow"},
		{"v1 has no path", codexHeader("c1", `{"subagent":{"thread_spawn":{"parent_thread_id":"p","agent_path":null}}}`), ""},
		{"not spawned", codexHeader("c1", `"cli"`), ""},
		{"another thread's header", codexHeader("other", v2), ""},
		{"reshaped", codexHeader("c1", `{"subagent":"review"}`), ""},
		{"malformed", "{\n", ""},
		{"first line past the bound", codexHeader("c1", `"`+strings.Repeat("x", maxCodexSessionMetaBytes)+`"`), ""},
		{"no rollout", "", ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, rec, run := tickingRunner(t)
			transcript := filepath.Join(t.TempDir(), "rollout.jsonl")
			if tt.rollout != "" {
				writeFile(t, transcript, tt.rollout)
			}
			run("codex", "working", hookPayload{})
			run("codex", "subagent_start", hookPayload{"agent_id": "c1", "agent_type": "default", "transcript_path": transcript})
			want := "summon c1 default"
			if tt.task != "" {
				want += " | " + tt.task
			}
			if got := subagentLines(rec); !slices.Equal(got, []string{want}) {
				t.Errorf("entries = %q, want %q", got, want)
			}
		})
	}
}

func TestCodexSpawnMessage(t *testing.T) {
	long := strings.Repeat("é", 250) + "\nsecond"
	tests := []struct {
		name, tool string
		response   interface{}
		want       []string
	}{
		{"v1 answers in text", "spawn_agent", `{"agent_id":"c1","nickname":"Ada"}`, []string{"task c1 " + strings.Repeat("é", 200)}},
		{"v1 answers as an object", "spawn_agent", hookPayload{"agent_id": "c1"}, []string{"task c1 " + strings.Repeat("é", 200)}},
		{"v1 failed", "spawn_agent", "spawn failed", nil},
		{"v2 message is encrypted", "collaborationspawn_agent", hookPayload{"agent_id": "c1"}, nil},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, rec, run := tickingRunner(t)
			run("codex", "working", hookPayload{})
			run("codex", "tool_end", hookPayload{"tool_name": tt.tool, "tool_input": hookPayload{"message": long}, "tool_response": tt.response})
			if got := subagentLines(rec); !slices.Equal(got, tt.want) {
				t.Errorf("entries = %q, want %q", got, tt.want)
			}
		})
	}
}

func TestPiSubagentTaskOnSummon(t *testing.T) {
	_, rec, run := tickingRunner(t)
	run("pi", "agent_start", hookPayload{})
	run("pi", "subagent_start", hookPayload{"subagent_id": "p1", "agent_type": "Explore", "description": "Map the feed\nmore"})
	run("pi", "subagent_start", hookPayload{"subagent_id": "p2", "agent_type": "Plan"})
	run("pi", "subagent_stop", hookPayload{"subagent_id": "p1", "agent_type": "Explore"})
	want := []string{"summon p1 Explore | Map the feed", "summon p2 Plan", "dismiss p1 Explore"}
	if got := subagentLines(rec); !slices.Equal(got, want) {
		t.Errorf("entries = %q, want %q", got, want)
	}
}
