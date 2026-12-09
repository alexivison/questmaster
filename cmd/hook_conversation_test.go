package cmd

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/conversation"
	"github.com/alexivison/questmaster/internal/state"
)

// conversationRunner is a hook runner for a master session whose conversation writes are captured.
func conversationRunner(t *testing.T, agentName string, mutate func(*manifestStoreStub)) (*HookRunner, *recordedHookCalls, *[]state.ConversationEntry) {
	t.Helper()
	t.Setenv(state.AgentLaunchEnv, "")
	r, rec := newTestRunner(t)
	store := newManifestStoreStub("qm-t", nil)
	store.manifest.Agents = []state.AgentManifest{{Name: agentName, Role: "agent"}}
	if mutate != nil {
		mutate(store)
	}
	r.Store = store
	r.TmuxClient = &tmuxEnvStub{}
	var got []state.ConversationEntry
	r.RecordConversation = func(_ context.Context, sessionID string, entry state.ConversationEntry) error {
		if sessionID != "qm-t" {
			t.Errorf("recorded for %q", sessionID)
		}
		got = append(got, entry)
		return nil
	}
	return r, rec, &got
}

type convoWant struct{ role, text string }

func assertConversation(t *testing.T, got []state.ConversationEntry, want []convoWant) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("recorded %+v, want %+v", got, want)
	}
	for i, w := range want {
		if got[i].Role != w.role || got[i].Text != w.text || got[i].At.IsZero() {
			t.Fatalf("entry %d = %+v, want %+v", i, got[i], w)
		}
	}
}

// Claude and Codex fire UserPromptSubmit as the "working" action and Stop as "done"; both carry
// the prompt, and Stop the final reply.
func TestHookConversationClaudeAndCodexRecordPromptAndFinalReply(t *testing.T) {
	for _, harness := range []string{"claude", "codex"} {
		t.Run(harness, func(t *testing.T) {
			r, _, got := conversationRunner(t, harness, nil)
			runHookWithStdin(r, harness, "working", "qm-t", map[string]interface{}{"prompt": "fix the\nflaky test"})
			runHookWithStdin(r, harness, "tool_start", "qm-t", map[string]interface{}{"tool_name": "Bash"})
			runHookWithStdin(r, harness, "done", "qm-t", map[string]interface{}{"last_assistant_message": "All fixed.\n\nSee the PR."})
			assertConversation(t, *got, []convoWant{{"user", "fix the\nflaky test"}, {"agent", "All fixed.\n\nSee the PR."}})
		})
	}
}

// Claude hands a bracketed paste to the hook wrapped in <pasted_content id="…">; the user's
// words are what is inside, with any text typed beside it.
func TestHookConversationUnwrapsAPaste(t *testing.T) {
	r, _, got := conversationRunner(t, "claude", nil)
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]interface{}{"prompt": "<pasted_content id=\"c7f2\">\nThe layout can stay.\n\nIs the fix in?\n</pasted_content id=\"c7f2\">"})
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]interface{}{"prompt": "and\n<pasted_content id=\"a1\">\nthis\n</pasted_content id=\"a1\">"})
	assertConversation(t, *got, []convoWant{{"user", "The layout can stay.\n\nIs the fix in?"}, {"user", "and\nthis"}})
}

func TestHookConversationSkipsPromptsThatAreNotTheUsers(t *testing.T) {
	prompts := []string{
		"[WORKER:qm-9] finished",
		"[WORKER BLOCKED:qm-9] Worker needs attention.",
		"[WORKER INACTIVE:qm-9] Worker is still marked working",
		"[FROM:qm-8] hi",
		"[MASTER:qm-8] go",
		"[PR owner/repo#4] 1 comment",
		"Message available at /tmp/qm-relay-1.md. Read it if relevant.",
		"Read and follow the instructions in /tmp/qm-relay-1.md. Act on them now, then report back with results.",
		"<task-notification>\n<task-id>x</task-id>\n</task-notification>",
		"<cross-session-message from-name=\"Questmaster\">\n[WORKER:qm-9] finished\n</cross-session-message>",
		"<cross-session-message from-name=\"someone\">\nno Questmaster tag\n</cross-session-message>",
		"<pasted_content id=\"c7f2\">\n[FROM:qm-8] hi\n</pasted_content id=\"c7f2\">",
		"   ",
		"",
	}
	for _, harness := range []string{"claude", "codex"} {
		for _, prompt := range prompts {
			r, _, got := conversationRunner(t, harness, nil)
			runHookWithStdin(r, harness, "working", "qm-t", map[string]interface{}{"prompt": prompt})
			if len(*got) != 0 {
				t.Errorf("%s recorded %+v for %q", harness, *got, prompt)
			}
		}
	}
	r, _, got := conversationRunner(t, "pi", nil)
	runHookWithStdin(r, "pi", "before_agent_start", "qm-t", map[string]interface{}{"prompt": "[FROM:qm-8] hi", "prompt_text": "[FROM:qm-8] hi"})
	if len(*got) != 0 {
		t.Errorf("pi recorded %+v for a peer message", *got)
	}
}

func TestHookConversationSkipsSubagentsWorkersAndUnrecordedRunners(t *testing.T) {
	// A subagent's own prompt and Stop are not the conversation.
	r, _, got := conversationRunner(t, "claude", nil)
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]interface{}{"prompt": "dig into it", "agent_id": "sub-1"})
	runHookWithStdin(r, "claude", "done", "qm-t", map[string]interface{}{"last_assistant_message": "found it", "agent_id": "sub-1"})
	r, _, got2 := conversationRunner(t, "codex", nil)
	runHookWithStdin(r, "codex", "working", "qm-t", map[string]interface{}{"prompt": "dig into it", "agent_id": "sub-1"})
	*got = append(*got, *got2...)
	if len(*got) != 0 {
		t.Fatalf("subagent recorded %+v", *got)
	}

	// A worker keeps its Worker Log; its conversation is not recorded.
	r, _, got = conversationRunner(t, "claude", func(s *manifestStoreStub) { s.manifest.SetExtra("parent_session", "qm-master") })
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]interface{}{"prompt": "assignment text"})
	runHookWithStdin(r, "claude", "done", "qm-t", map[string]interface{}{"last_assistant_message": "done"})
	if len(*got) != 0 {
		t.Fatalf("worker recorded %+v", *got)
	}

	// No manifest, or no recorder: nothing, and the hook still works.
	r, _, got = conversationRunner(t, "claude", func(s *manifestStoreStub) { s.readErr = os.ErrNotExist })
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]interface{}{"prompt": "hello"})
	if len(*got) != 0 {
		t.Fatalf("unreadable manifest: recorded %+v", *got)
	}
	r, _, _ = conversationRunner(t, "claude", nil)
	r.RecordConversation = nil
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]interface{}{"prompt": "hello"})
}

// A prompt that is not the user's never alters state: the pane after a hook is the same with or
// without the conversation recorder.
func TestHookConversationDoesNotChangeTheHookState(t *testing.T) {
	run := func(withRecorder bool) state.PaneState {
		r, rec, _ := conversationRunner(t, "claude", nil)
		if !withRecorder {
			r.RecordConversation = nil
		}
		runHookWithStdin(r, "claude", "working", "qm-t", map[string]interface{}{"prompt": "do it"})
		runHookWithStdin(r, "claude", "done", "qm-t", map[string]interface{}{"last_assistant_message": "done"})
		pane := rec.lastState.Panes["agent"]
		return pane
	}
	with, without := run(true), run(false)
	if with.State != without.State || with.Activity != without.Activity || with.Narration != without.Narration ||
		with.LastMessage != without.LastMessage || !with.LastChatAt.Equal(without.LastChatAt) || with.LastKind != without.LastKind {
		t.Fatalf("recording changed the pane:\n with    %+v\n without %+v", with, without)
	}
}

func TestHookConversationRedactsAndCaps(t *testing.T) {
	r, _, got := conversationRunner(t, "claude", nil)
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]interface{}{"prompt": "use GITHUB_TOKEN=ghp_abc123 for it"})
	runHookWithStdin(r, "claude", "done", "qm-t", map[string]interface{}{"last_assistant_message": strings.Repeat("猫", state.ConversationEntryRunes+50)})
	if len(*got) != 2 || strings.Contains((*got)[0].Text, "ghp_abc123") || !strings.Contains((*got)[0].Text, "[redacted]") {
		t.Fatalf("prompt not redacted: %+v", *got)
	}
	if n := len([]rune((*got)[1].Text)); n != state.ConversationEntryRunes || !strings.HasSuffix((*got)[1].Text, "...") {
		t.Fatalf("reply cut to %d runes", n)
	}
}

// The user's long or multi-line message reaches a Codex or Pi TUI as a pointer to a relay file;
// the conversation shows the message, from one source.
func TestHookConversationResolvesTheUserPointer(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "qm-relay-77.md")
	if err := os.WriteFile(file, []byte("line one\nline two\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	pointer := conversation.UserPointer(file)

	for _, harness := range []string{"claude", "codex"} {
		r, _, got := conversationRunner(t, harness, nil)
		runHookWithStdin(r, harness, "working", "qm-t", map[string]interface{}{"prompt": pointer})
		assertConversation(t, *got, []convoWant{{"user", "line one\nline two"}})
	}
	r, _, got := conversationRunner(t, "pi", nil)
	runHookWithStdin(r, "pi", "before_agent_start", "qm-t", map[string]interface{}{"prompt": "My message is in /x…", "prompt_text": pointer})
	assertConversation(t, *got, []convoWant{{"user", "line one\nline two"}})

	// A pointer whose file is gone shows nothing rather than the pointer.
	if err := os.Remove(file); err != nil {
		t.Fatal(err)
	}
	r, _, got = conversationRunner(t, "codex", nil)
	runHookWithStdin(r, "codex", "working", "qm-t", map[string]interface{}{"prompt": pointer})
	if len(*got) != 0 {
		t.Fatalf("recorded %+v for a missing message file", *got)
	}
}

func TestHookConversationPiRecordsPromptTextAndFinalReply(t *testing.T) {
	r, _, got := conversationRunner(t, "pi", nil)
	runHookWithStdin(r, "pi", "before_agent_start", "qm-t", map[string]interface{}{"prompt": "Check the config then report", "prompt_text": "Check the config\n\nthen report"})
	runHookWithStdin(r, "pi", "agent_start", "qm-t", map[string]interface{}{})
	runHookWithStdin(r, "pi", "say", "qm-t", map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": "Looking."}})
	runHookWithStdin(r, "pi", "agent_settled", "qm-t", map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": "All good."}})
	assertConversation(t, *got, []convoWant{{"user", "Check the config\n\nthen report"}, {"agent", "All good."}})

	// An extension that predates prompt_text sends the flattened line: that is what there is.
	r, _, got = conversationRunner(t, "pi", nil)
	runHookWithStdin(r, "pi", "before_agent_start", "qm-t", map[string]interface{}{"prompt": "Check the config"})
	assertConversation(t, *got, []convoWant{{"user", "Check the config"}})

	// A failed or aborted run's error is not the agent's reply.
	r, _, got = conversationRunner(t, "pi", nil)
	runHookWithStdin(r, "pi", "agent_settled", "qm-t", map[string]interface{}{"stopReason": "error", "errorMessage": "boom", "message": map[string]interface{}{"role": "assistant", "content": "partial"}})
	runHookWithStdin(r, "pi", "agent_settled", "qm-t", map[string]interface{}{"stopReason": "aborted", "message": map[string]interface{}{"role": "assistant", "content": "partial"}})
	if len(*got) != 0 {
		t.Fatalf("recorded %+v for an error or aborted run", *got)
	}
}

// A handoff launch types the previous agent's note as the new conversation's first user turn.
func TestHookConversationSkipsTheHandoffNoteTurn(t *testing.T) {
	setup := func(t *testing.T, harness string) (*HookRunner, *recordedHookCalls, *[]state.ConversationEntry) {
		r, rec, got := conversationRunner(t, harness, func(s *manifestStoreStub) { s.manifest.SetExtra(state.HandoffNoteSubmittedKey, "launch-1") })
		t.Setenv(state.AgentLaunchEnv, "launch-1")
		return r, rec, got
	}
	for _, harness := range []string{"claude", "codex"} {
		t.Run(harness, func(t *testing.T) {
			r, rec, got := setup(t, harness)
			rec.lastState = &state.SessionState{SessionID: "qm-t", Version: state.SchemaVersion, Panes: map[string]state.PaneState{}}
			runHookWithStdin(r, harness, "working", "qm-t", map[string]interface{}{"prompt": "Handoff note: continue the release"})
			if len(*got) != 0 {
				t.Fatalf("the note was recorded: %+v", *got)
			}
			// The first turn marks the launch as seen: the user's next prompt counts.
			rec.lastState.HandoffTurn = "launch-1"
			runHookWithStdin(r, harness, "working", "qm-t", map[string]interface{}{"prompt": "thanks, now test it"})
			assertConversation(t, *got, []convoWant{{"user", "thanks, now test it"}})
		})
	}

	// A launch that is not a note launch records its first prompt.
	r, rec, got := conversationRunner(t, "claude", func(s *manifestStoreStub) { s.manifest.SetExtra(state.HandoffNoteSubmittedKey, "other-launch") })
	t.Setenv(state.AgentLaunchEnv, "launch-1")
	rec.lastState = &state.SessionState{SessionID: "qm-t", Version: state.SchemaVersion, Panes: map[string]state.PaneState{}}
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]interface{}{"prompt": "first words"})
	assertConversation(t, *got, []convoWant{{"user", "first words"}})
}
