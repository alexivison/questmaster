package agent

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// writeLines writes a conversation record, oldest line first.
func writeLines(t *testing.T, path string, lines ...string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
}

// recordPane stores what a harness's hooks record about the agent pane.
func recordPane(t *testing.T, root, id string, pane state.PaneState) {
	t.Helper()
	pane.Role = "agent"
	err := state.UpdateAndLogAt(root, id, &state.StateEvent{Ts: time.Date(2026, 12, 3, 9, 0, 0, 0, time.UTC), Action: "test"}, func(ss *state.SessionState) bool {
		ss.Panes["agent"] = pane
		return true
	})
	if err != nil {
		t.Fatal(err)
	}
}

func conversationManifest(name, id, resumeID string) state.Manifest {
	return state.Manifest{SessionID: id, Agents: []state.AgentManifest{{Name: name, Role: "agent", ResumeID: resumeID}}}
}

func commandOutput(text string) string {
	return `{"type":"user","message":{"role":"user","content":"<local-command-stdout>` + text + `</local-command-stdout>"}}`
}

func assistantLine(model string, sidechain bool) string {
	side := "false"
	if sidechain {
		side = "true"
	}
	return `{"type":"assistant","isSidechain":` + side + `,"message":{"model":"` + model + `","content":[]}}`
}

func TestClaudeConversationRuntime(t *testing.T) {
	const id = "qm-conversation"
	m := conversationManifest("claude", id, "6f1c2d3e-0000-4000-8000-000000000001")

	t.Run("the newest main-conversation model and the newest command's effort", func(t *testing.T) {
		root := t.TempDir()
		path := filepath.Join(t.TempDir(), "conversation.jsonl")
		writeLines(t, path,
			assistantLine("claude-sonnet-5-5", false),
			commandOutput("Set effort level to high (saved as your default)"),
			assistantLine("claude-haiku-5-5", false),
			commandOutput("Set model to `Haiku 5.5` (claude-haiku-5-5) with `low` effort"),
			assistantLine("claude-opus-5-5", true), // a sub-agent's turn
			assistantLine("<synthetic>", false),    // Claude's own error text
			`{"type":"user","message":{"content":"a plain prompt"}}`,
			`not json at all`,
		)
		recordPane(t, root, id, state.PaneState{ClaudeLastStopTranscript: path})
		model, effort := SpecOf("claude").Runtime.ConversationRuntime(root, m)
		if model != "claude-haiku-5-5" || effort != "low" {
			t.Fatalf("model, effort = %q, %q; want claude-haiku-5-5, low", model, effort)
		}
	})

	t.Run("an effort command alone leaves the model to the turns", func(t *testing.T) {
		root := t.TempDir()
		path := filepath.Join(t.TempDir(), "conversation.jsonl")
		writeLines(t, path,
			assistantLine("claude-haiku-5-5", false),
			commandOutput("Set effort level to medium"),
		)
		recordPane(t, root, id, state.PaneState{ClaudeLastSayTranscript: path})
		model, effort := claudeConversationRuntime(root, m)
		if model != "claude-haiku-5-5" || effort != "medium" {
			t.Fatalf("model, effort = %q, %q", model, effort)
		}
	})

	t.Run("a record that says nothing gives nothing", func(t *testing.T) {
		root := t.TempDir()
		path := filepath.Join(t.TempDir(), "conversation.jsonl")
		writeLines(t, path, `{"type":"user","message":{"content":"hi"}}`, commandOutput("Cleared"))
		recordPane(t, root, id, state.PaneState{ClaudeLastStopTranscript: path})
		if model, effort := claudeConversationRuntime(root, m); model != "" || effort != "" {
			t.Fatalf("model, effort = %q, %q; want none", model, effort)
		}
	})

	t.Run("the transcript is found by the conversation id when no hook named it", func(t *testing.T) {
		cfg := t.TempDir()
		t.Setenv("CLAUDE_CONFIG_DIR", cfg)
		writeLines(t, filepath.Join(cfg, "projects", "-some-project", "6f1c2d3e-0000-4000-8000-000000000001.jsonl"),
			assistantLine("claude-sonnet-5-5", false))
		model, _ := claudeConversationRuntime(t.TempDir(), m)
		if model != "claude-sonnet-5-5" {
			t.Fatalf("model = %q, want the one in the project directory's transcript", model)
		}
	})

	t.Run("no transcript, no conversation id, no answer", func(t *testing.T) {
		t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
		if model, effort := claudeConversationRuntime(t.TempDir(), conversationManifest("claude", id, "")); model != "" || effort != "" {
			t.Fatalf("model, effort = %q, %q; want none", model, effort)
		}
	})

	t.Run("a relative or missing recorded path is not followed", func(t *testing.T) {
		t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
		root := t.TempDir()
		recordPane(t, root, id, state.PaneState{ClaudeLastStopTranscript: "relative/path.jsonl", ClaudeLastSayTranscript: "/nonexistent/x.jsonl"})
		if model, _ := claudeConversationRuntime(root, conversationManifest("claude", id, "")); model != "" {
			t.Fatalf("model = %q from a path that is not a file", model)
		}
	})
}

func TestConversationRuntimeReadsOnlyTheTailOfALargeRecord(t *testing.T) {
	const id = "qm-big"
	root := t.TempDir()
	path := filepath.Join(t.TempDir(), "conversation.jsonl")
	filler := `{"type":"user","message":{"content":"` + strings.Repeat("x", 1000) + `"}}`
	lines := []string{assistantLine("claude-old-model", false)}
	for size := 0; size < conversationTailBytes+(1<<20); size += len(filler) + 1 {
		lines = append(lines, filler)
	}
	writeLines(t, path, lines...)
	recordPane(t, root, id, state.PaneState{ClaudeLastStopTranscript: path})
	if model, _ := claudeConversationRuntime(root, conversationManifest("claude", id, "")); model != "" {
		t.Fatalf("model = %q, want the answer outside the tail left unread", model)
	}

	// The same record with a turn inside the tail answers, and the line the cut
	// lands in is not decoded as if it were whole.
	writeLines(t, path, append(lines, assistantLine("claude-new-model", false))...)
	if model, _ := claudeConversationRuntime(root, conversationManifest("claude", id, "")); model != "claude-new-model" {
		t.Fatalf("model = %q, want the newest turn in the tail", model)
	}
}

func TestPiConversationRuntime(t *testing.T) {
	const id = "qm-pi"
	m := conversationManifest("pi", id, "session-1")

	t.Run("the newest model and thinking level win", func(t *testing.T) {
		root := t.TempDir()
		path := filepath.Join(t.TempDir(), "session.jsonl")
		writeLines(t, path,
			`{"type":"model_change","provider":"anthropic","modelId":"claude-sonnet-5-5"}`,
			`{"type":"thinking_level_change","thinkingLevel":"high"}`,
			`{"type":"message","message":{"role":"user"}}`,
			`{"type":"model_change","provider":"anthropic","modelId":"claude-haiku-5-5"}`,
			`{"type":"thinking_level_change","thinkingLevel":"low"}`,
		)
		recordPane(t, root, id, state.PaneState{SessionFile: path})
		model, effort := SpecOf("pi").Runtime.ConversationRuntime(root, m)
		if model != "anthropic/claude-haiku-5-5" || effort != "low" {
			t.Fatalf("model, effort = %q, %q; want anthropic/claude-haiku-5-5, low", model, effort)
		}
	})

	t.Run("a model with no provider is its id, and a bad level is skipped", func(t *testing.T) {
		root := t.TempDir()
		path := filepath.Join(t.TempDir(), "session.jsonl")
		writeLines(t, path,
			`{"type":"thinking_level_change","thinkingLevel":"medium"}`,
			`{"type":"model_change","modelId":"local-model"}`,
			`{"type":"thinking_level_change","thinkingLevel":"Not A Level!"}`,
		)
		recordPane(t, root, id, state.PaneState{SessionFile: path})
		model, effort := piConversationRuntime(root, m)
		if model != "local-model" || effort != "medium" {
			t.Fatalf("model, effort = %q, %q; want local-model, medium", model, effort)
		}
	})

	t.Run("no session file gives nothing", func(t *testing.T) {
		if model, effort := piConversationRuntime(t.TempDir(), m); model != "" || effort != "" {
			t.Fatalf("model, effort = %q, %q", model, effort)
		}
	})
}

func TestCodexConversationRuntime(t *testing.T) {
	const id = "qm-codex"
	m := conversationManifest("codex", id, "thread-1")

	t.Run("the newest turn context", func(t *testing.T) {
		root := t.TempDir()
		path := filepath.Join(t.TempDir(), "rollout.jsonl")
		writeLines(t, path,
			`{"type":"turn_context","payload":{"model":"gpt-old","effort":"high"}}`,
			`{"type":"event_msg","payload":{"type":"agent_message"}}`,
			`{"type":"turn_context","payload":{"model":"gpt-new","effort":"low"}}`,
			`{"type":"event_msg","payload":{"type":"task_complete"}}`,
		)
		recordPane(t, root, id, state.PaneState{CodexTranscriptPath: path})
		model, effort := SpecOf("codex").Runtime.ConversationRuntime(root, m)
		if model != "gpt-new" || effort != "low" {
			t.Fatalf("model, effort = %q, %q; want gpt-new, low", model, effort)
		}
	})

	t.Run("a turn context with no model is passed over", func(t *testing.T) {
		root := t.TempDir()
		path := filepath.Join(t.TempDir(), "rollout.jsonl")
		writeLines(t, path,
			`{"type":"turn_context","payload":{"model":"gpt-kept","effort":"medium"}}`,
			`{"type":"turn_context","payload":{"effort":"high"}}`,
		)
		recordPane(t, root, id, state.PaneState{CodexTranscriptPath: path})
		model, effort := codexConversationRuntime(root, m)
		if model != "gpt-kept" || effort != "medium" {
			t.Fatalf("model, effort = %q, %q", model, effort)
		}
	})
}

func TestConversationRuntimeWithoutAReader(t *testing.T) {
	if model, effort := (Runtime{}).ConversationRuntime(t.TempDir(), conversationManifest("claude", "qm-x", "")); model != "" || effort != "" {
		t.Fatalf("model, effort = %q, %q; want none from a harness with no reader", model, effort)
	}
}
