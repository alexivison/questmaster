package cmd

import (
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/alexivison/questmaster/internal/state"
)

// feedRunner is a runner for a session whose working directory is cwd.
func feedRunner(t *testing.T, cwd string) (*HookRunner, *recordedHookCalls, func(agent, action string, payload hookPayload)) {
	t.Helper()
	r, rec := newTestRunner(t)
	r.Store = &manifestStoreStub{manifest: state.Manifest{SessionID: "qm-feed", Cwd: cwd}}
	return r, rec, func(agent, action string, payload hookPayload) {
		t.Helper()
		if stderr := runHookWithStdin(r, agent, action, "qm-feed", payload); stderr != "" {
			t.Fatalf("%s %s: %s", agent, action, stderr)
		}
	}
}

func TestHookActionEntryDetail(t *testing.T) {
	long := strings.Repeat("é", 250)
	claudeTool := func(name, key, value string) hookPayload {
		return hookPayload{"tool_name": name, "tool_input": hookPayload{key: value}}
	}
	piTool := func(name string, args hookPayload) hookPayload {
		return hookPayload{"tool_name": name, "args": args}
	}
	tests := []struct {
		name, agent, action string
		payload             hookPayload
		summary, activity   string
	}{
		{"claude command past the activity cut", "claude", "tool_start", claudeTool("Bash", "command", long),
			"Bash: " + strings.Repeat("é", 200), "Bash: " + strings.Repeat("é", 60)},
		{"claude command's first line without env or secrets", "claude", "tool_start",
			claudeTool("Bash", "command", "API_TOKEN=abc curl -H 'Authorization: Bearer abc123' example.test\nsecond"),
			"Bash: curl -H 'Authorization: [redacted]' example.test", "Bash: curl -H 'Authorization: [redacted]' example.test"},
		{"claude file under cwd", "claude", "tool_start", claudeTool("Read", "file_path", "/work/app/internal/serve/feed.go"),
			"Read: internal/serve/feed.go", "Read: feed.go"},
		{"claude file beside cwd", "claude", "tool_start", claudeTool("Edit", "file_path", "/work/app-old/feed.go"),
			"Edit: /work/app-old/feed.go", "Edit: feed.go"},
		{"claude pattern", "claude", "tool_start", claudeTool("Grep", "pattern", "sortKey"),
			"Search: sortKey", "Search: sortKey"},
		{"claude question", "claude", "tool_start", hookPayload{"tool_name": "AskUserQuestion", "tool_input": hookPayload{
			"questions": []hookPayload{{"question": long}}}},
			"Question: " + strings.Repeat("é", 200), "Question: " + strings.Repeat("é", 60)},
		{"codex command", "codex", "tool_start", claudeTool("exec_command", "cmd", "go test ./internal/serve -run Golden -count=1 -timeout=120s -v"),
			"Bash: go test ./internal/serve -run Golden -count=1 -timeout=120s -v",
			"Bash: go test ./internal/serve -run Golden -count=1 -timeout=120s "},
		{"codex file under cwd", "codex", "tool_start", claudeTool("Read", "path", "/work/app/a/b.go"),
			"Read: a/b.go", "Read: b.go"},
		{"pi command", "pi", "tool_execution_start", piTool("bash", hookPayload{"command": "echo " + long}),
			"Bash: echo " + strings.Repeat("é", 195), "Bash: echo " + strings.Repeat("é", 55)},
		{"pi file under cwd", "pi", "tool_execution_start", piTool("read", hookPayload{"path": "/work/app/a/b.go"}),
			"Read: a/b.go", "Read: b.go"},
		{"pi file outside cwd", "pi", "tool_execution_start", piTool("write", hookPayload{"path": "/tmp/out.txt"}),
			"Edit: /tmp/out.txt", "Edit: out.txt"},
		{"pi sidecar that sends only a summary", "pi", "tool_execution_start",
			hookPayload{"tool_name": "read", "args": hookPayload{}, "tool": hookPayload{"summary": "read: /work/app/c.go"}},
			"Read: c.go", "Read: c.go"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, rec, run := feedRunner(t, "/work/app")
			run(tt.agent, tt.action, tt.payload)
			event := rec.events[len(rec.events)-1]
			var summary string
			for _, entry := range chatEntries(event) {
				if entry["chat_kind"] == "action" {
					summary, _ = entry["chat_summary"].(string)
					if summary == "" {
						summary = event.Activity
					}
				}
			}
			if summary != tt.summary {
				t.Errorf("summary = %q, want %q", summary, tt.summary)
			}
			if event.Activity != tt.activity {
				t.Errorf("activity = %q, want %q", event.Activity, tt.activity)
			}
			if !utf8.ValidString(summary) || !utf8.ValidString(event.Activity) {
				t.Errorf("a cut split a character")
			}
		})
	}
}

func TestHookBlockedStatusReason(t *testing.T) {
	type step struct {
		action  string
		payload hookPayload
	}
	one := func(action string, payload hookPayload) []step { return []step{{action, payload}} }
	question := func(q string) hookPayload {
		return hookPayload{"questions": []hookPayload{{"question": q}}}
	}
	long := "Should the release notes mention the change to how long command lines are cut?"
	tests := []struct {
		name, agent, reason string
		steps               []step
	}{
		{"claude question", "claude", "Question: " + long,
			one("tool_start", hookPayload{"tool_name": "AskUserQuestion", "tool_input": question(long)})},
		{"claude question without text", "claude", "",
			one("tool_start", hookPayload{"tool_name": "AskUserQuestion", "tool_input": hookPayload{}})},
		{"claude notification", "claude", "Notification: Claude needs your permission to use Bash",
			one("blocked", hookPayload{"notification_type": "permission_prompt", "message": "Claude needs your permission to use Bash"})},
		{"claude failed turn", "claude", "Error: API key password=[redacted] rejected",
			one("failed", hookPayload{"error": "API key password=hunter2 rejected\nretry later"})},
		{"claude block restored after a sub-agent", "claude", "Notification: may I", []step{
			{"working", hookPayload{}},
			{"tool_start", hookPayload{"tool_name": "Bash"}},
			{"blocked", hookPayload{"agent_id": "a1", "message": "may I"}},
			{"tool_start", hookPayload{"agent_id": "a2", "tool_name": "Read"}},
			{"subagent_stop", hookPayload{"agent_id": "a2"}},
		}},
		{"codex question", "codex", "Question: " + long,
			one("tool_start", hookPayload{"tool_name": "request_user_input", "tool_input": question(long)})},
		{"codex permission", "codex", "Permission: git push --set-upstream origin a-branch-with-a-rather-long-name-here",
			one("permission", hookPayload{"tool_input": hookPayload{"command": "git push --set-upstream origin a-branch-with-a-rather-long-name-here"}})},
		{"codex permission naming nothing", "codex", "", one("permission", hookPayload{})},
		{"pi question", "pi", "Question: " + long, one("waiting_for_user", hookPayload{"prompt": long})},
		{"pi question without text", "pi", "", one("waiting_for_user", hookPayload{})},
		{"pi failed run", "pi", "Error: Your token expired.",
			one("agent_settled", hookPayload{"stopReason": "error", "errorMessage": "Your token expired."})},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, rec, run := feedRunner(t, "/work/app")
			for _, s := range tt.steps {
				run(tt.agent, s.action, s.payload)
			}
			blocked, reason := false, ""
			for _, entry := range chatEntries(rec.events[len(rec.events)-1]) {
				if entry["chat_kind"] == "status" && entry["chat_text"] == "blocked" {
					blocked = true
					reason, _ = entry["chat_reason"].(string)
				}
			}
			if !blocked {
				t.Fatalf("the last event wrote no blocked status: %+v", rec.events[len(rec.events)-1])
			}
			if reason != tt.reason {
				t.Errorf("reason = %q, want %q", reason, tt.reason)
			}
		})
	}
}

func TestActivityCutsCountCharacters(t *testing.T) {
	t.Parallel()
	long := strings.Repeat("é", 61)
	want := strings.Repeat("é", 60)
	if got := truncatePromptLine(long); got != want {
		t.Errorf("truncatePromptLine = %q, want %q", got, want)
	}
	if got := truncatePath("/work/" + long); got != want {
		t.Errorf("truncatePath = %q, want %q", got, want)
	}
}

// Stripping before redacting would leave half of a quoted secret behind.
func TestFeedLineRedactsAQuotedAssignment(t *testing.T) {
	t.Parallel()
	got := toolCall{word: "Bash", arg: `API_TOKEN="a secret" run`}.line("")
	if got != "Bash: run" {
		t.Errorf("line = %q, want %q", got, "Bash: run")
	}
}
