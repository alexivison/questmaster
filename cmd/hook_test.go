package cmd

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/workerfeed"
	"github.com/spf13/cobra"
)

func newTestRunner(t *testing.T) (*HookRunner, *recordedHookCalls) {
	t.Helper()
	t.Setenv("CODEX_THREAD_ID", "")
	rec := &recordedHookCalls{}
	r := &HookRunner{
		Now: func() time.Time {
			// Fixed timestamp keeps assertions deterministic; the
			// production Now is time.Now.
			return time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC)
		},
		LoadTranscriptTail: func(path string) ([]byte, error) {
			rec.transcriptPaths = append(rec.transcriptPaths, path)
			return rec.transcriptTail, nil
		},
		LoadState: func(string) (*state.SessionState, error) {
			return rec.lastState, nil
		},
		Update: func(sessionID string, mutate func(*state.SessionState) bool) error {
			rec.updateCalls++
			ss := rec.lastState
			if ss == nil {
				ss = &state.SessionState{SessionID: sessionID, Version: state.SchemaVersion, Panes: map[string]state.PaneState{}}
			}
			if mutate(ss) {
				rec.lastState = ss
				rec.writeCalls++
			}
			return nil
		},
		AppendEvent: func(sessionID string, ev state.StateEvent) error {
			rec.events = append(rec.events, ev)
			return nil
		},
	}
	return r, rec
}

type recordedHookCalls struct {
	events          []state.StateEvent
	updateCalls     int
	writeCalls      int
	lastState       *state.SessionState
	transcriptPaths []string
	transcriptTail  []byte
}

func chatEntries(event state.StateEvent) []map[string]interface{} {
	if entries, ok := event.Fields["chat_entries"].([]interface{}); ok {
		out := make([]map[string]interface{}, 0, len(entries))
		for _, raw := range entries {
			if fields, ok := raw.(map[string]interface{}); ok {
				out = append(out, fields)
			}
		}
		return out
	}
	return nil
}

func chatKinds(event state.StateEvent) []string {
	entries := chatEntries(event)
	kinds := make([]string, 0, len(entries))
	for _, entry := range entries {
		kind, _ := entry["chat_kind"].(string)
		kinds = append(kinds, kind)
	}
	return kinds
}

func chatTextFor(event state.StateEvent, kind string) string {
	for _, entry := range chatEntries(event) {
		if entry["chat_kind"] == kind {
			text, _ := entry["chat_text"].(string)
			return text
		}
	}
	return ""
}

func TestHookChatEntriesForHarnesses(t *testing.T) {
	for _, tc := range []struct {
		name       string
		agent      string
		action     string
		payload    map[string]interface{}
		final      string
		finalEvent string
	}{
		{name: "claude", agent: "claude", action: "tool_start", payload: map[string]interface{}{"tool_name": "Bash"}, final: "last_assistant_message", finalEvent: "done"},
		{name: "codex", agent: "codex", action: "tool_start", payload: map[string]interface{}{"tool_name": "Bash"}, final: "last_assistant_message", finalEvent: "done"},
		{name: "pi", agent: "pi", action: "tool_execution_start", payload: map[string]interface{}{"toolName": "Bash"}, final: "text", finalEvent: "agent_end"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			runHookWithStdin(r, tc.agent, tc.action, "qm-chat", tc.payload)
			if got := chatKinds(rec.events[len(rec.events)-1]); !slices.Equal(got, []string{"status", "action"}) {
				t.Fatalf("tool event chat kinds = %v, want status and action", got)
			}

			finalText := strings.Join([]string{strings.Repeat("猫", 1501), "second paragraph", "third paragraph", "fourth"}, "\n\n")
			payload := map[string]interface{}{tc.final: finalText}
			if tc.agent == "pi" {
				payload = map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": finalText}}
			}
			runHookWithStdin(r, tc.agent, tc.finalEvent, "qm-chat", payload)
			last := rec.events[len(rec.events)-1]
			message := chatTextFor(last, "message")
			if len([]rune(message)) != 1500 || strings.Contains(message, "fourth") {
				runes := []rune(message)
				if len(runes) > 4 {
					runes = runes[len(runes)-4:]
				}
				t.Fatalf("capped final message runes=%d, suffix=%q", len([]rune(message)), string(runes))
			}
			if !slices.Contains(chatKinds(last), "status") || last.Fields["chat_summary"] != nil {
				t.Fatalf("final event chat kinds/summary = %v/%v", chatKinds(last), last.Fields["chat_summary"])
			}
		})
	}
}

func TestHookLastMessageForHarnesses(t *testing.T) {
	for _, tc := range []struct {
		name       string
		agent      string
		finalEvent string
		payload    func(text string) map[string]interface{}
	}{
		{name: "claude", agent: "claude", finalEvent: "done", payload: func(text string) map[string]interface{} {
			return map[string]interface{}{"last_assistant_message": text}
		}},
		{name: "codex", agent: "codex", finalEvent: "done", payload: func(text string) map[string]interface{} {
			return map[string]interface{}{"last_assistant_message": text}
		}},
		{name: "pi", agent: "pi", finalEvent: "agent_end", payload: func(text string) map[string]interface{} {
			return map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": text}}
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			runHookWithStdin(r, tc.agent, tc.finalEvent, "qm-chat", tc.payload("Tests pass.\n\nAPI_KEY=sk-secret-value is set.\n- next: open the PR"))
			pane := rec.lastState.Panes["agent"]
			if !strings.HasPrefix(pane.LastMessage, "Tests pass.\n\n") || !strings.HasSuffix(pane.LastMessage, "\n- next: open the PR") || strings.Contains(pane.LastMessage, "sk-secret-value") {
				t.Fatalf("last message = %q, want the text with newlines kept and the credential redacted", pane.LastMessage)
			}
			if pane.LastMessageAt.IsZero() {
				t.Fatal("last message time is unset")
			}
			if !pane.LastMessageFinal {
				t.Fatal("the turn-end reply is not marked final")
			}

			long := strings.Repeat("猫", 5000)
			runHookWithStdin(r, tc.agent, tc.finalEvent, "qm-chat", tc.payload(long))
			if got := rec.lastState.Panes["agent"].LastMessage; got != long {
				t.Fatalf("long last message has %d runes, want all %d kept: the row preview is cut when the row is built", len([]rune(got)), len([]rune(long)))
			}

			runHookWithStdin(r, tc.agent, tc.finalEvent, "qm-chat", tc.payload(strings.Repeat("猫", state.LastMessageRunes+500)))
			if got := rec.lastState.Panes["agent"].LastMessage; len([]rune(got)) != state.LastMessageRunes || !strings.HasSuffix(got, "...") {
				t.Fatalf("huge last message has %d runes, want %d ending in an ellipsis", len([]rune(got)), state.LastMessageRunes)
			}
		})
	}
}

func TestHookSubagentTaggingAndChatExclusion(t *testing.T) {
	for _, agent := range []string{"claude", "codex"} {
		t.Run(agent, func(t *testing.T) {
			r, rec := newTestRunner(t)
			runHookWithStdin(r, agent, "tool_start", "qm-chat", map[string]interface{}{
				"agent_id": "task-42", "agent_type": "explorer", "tool_name": "Bash",
			})
			event := rec.events[len(rec.events)-1]
			if event.AgentID != "task-42" || event.AgentType != "explorer" || len(chatEntries(event)) != 0 {
				t.Fatalf("subagent event = %+v, feed entries %v", event, chatEntries(event))
			}
			if event.Fields["agent_id"] != nil || event.Fields["agent_type"] != nil {
				t.Fatalf("duplicate subagent fields: %#v", event.Fields)
			}
		})
	}
}

func TestHookSubagentFeedLifecycleForHarnesses(t *testing.T) {
	t.Parallel()

	type harness struct {
		name   string
		start  func(*testing.T, *HookRunner, string)
		finish func(*testing.T, *HookRunner, string)
		spawn  func(*testing.T, *HookRunner, string)
	}
	const sessionID = "qm-subagent-feed"
	const subagentID = "child-1"
	const familiar = "Explore"
	harnesses := []harness{
		{
			name: "claude",
			start: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "claude", "subagent_start", session, map[string]interface{}{"agent_id": subagentID, "agent_type": familiar})
			},
			finish: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "claude", "subagent_stop", session, map[string]interface{}{"agent_id": subagentID, "agent_type": familiar})
			},
			spawn: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "claude", "tool_start", session, map[string]interface{}{"tool_name": "Task"})
			},
		},
		{
			name: "codex",
			start: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "codex", "subagent_start", session, map[string]interface{}{"agent_id": subagentID, "agent_type": familiar})
			},
			finish: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "codex", "subagent_stop", session, map[string]interface{}{"agent_id": subagentID, "agent_type": familiar})
			},
			spawn: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "codex", "tool_start", session, map[string]interface{}{"tool_name": "spawn_agent"})
			},
		},
		{
			name: "pi",
			start: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "pi", "subagent_start", session, map[string]interface{}{"subagent_id": subagentID, "agent_type": familiar})
			},
			finish: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "pi", "subagent_stop", session, map[string]interface{}{"subagent_id": subagentID})
			},
			spawn: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "pi", "tool_execution_start", session, map[string]interface{}{"tool_name": "Agent"})
			},
		},
	}

	for _, tc := range harnesses {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			r, rec := newParallelHookRunner()
			rec.lastState = &state.SessionState{
				SessionID: sessionID,
				Version:   state.SchemaVersion,
				Panes:     map[string]state.PaneState{"agent": {Role: "agent", Agent: tc.name, State: "working"}},
			}
			tc.start(t, r, sessionID)
			assertSubagentChat(t, latestHookEvent(t, rec), "summon", familiar)
			if got := rec.lastState.Panes["agent"].State; got != "working" {
				t.Fatalf("start changed parent state to %q", got)
			}
			tc.start(t, r, sessionID)
			if got := chatKinds(latestHookEvent(t, rec)); len(got) != 0 {
				t.Fatalf("repeated start chat kinds = %v, want none", got)
			}

			tc.finish(t, r, sessionID)
			assertSubagentChat(t, latestHookEvent(t, rec), "dismiss", familiar)
			if got := rec.lastState.Panes["agent"].State; got != "working" {
				t.Fatalf("finish changed parent state to %q", got)
			}
			tc.finish(t, r, sessionID)
			if got := chatKinds(latestHookEvent(t, rec)); len(got) != 0 {
				t.Fatalf("repeated finish chat kinds = %v, want none", got)
			}
			tc.start(t, r, sessionID)
			assertSubagentChat(t, latestHookEvent(t, rec), "summon", familiar)
			tc.finish(t, r, sessionID)
			assertSubagentChat(t, latestHookEvent(t, rec), "dismiss", familiar)

			tc.spawn(t, r, sessionID)
			if got := chatKinds(latestHookEvent(t, rec)); slices.Contains(got, "action") {
				t.Fatalf("spawn tool produced action entry: %v", got)
			}
		})
	}
}

func TestHookClaudeSubagentEventsDoNotCaptureResumeID(t *testing.T) {
	t.Parallel()
	const sessionID = "qm-claude-subagent-resume"
	r, _ := newParallelHookRunner()
	store := newManifestStoreStub(sessionID, map[string]string{"claude_session_id": "root-session"})
	store.manifest.Agents = []state.AgentManifest{{Name: "claude", Role: "agent", CLI: "claude", ResumeID: "root-session", Window: 1}}
	r.Store = store
	r.TmuxClient = &tmuxEnvStub{}

	for _, action := range []string{"subagent_start", "subagent_stop"} {
		runHookWithStdin(r, "claude", action, sessionID, map[string]interface{}{
			"session_id": "child-session", "agent_id": "child-1", "agent_type": "Explore",
		})
	}
	if got := store.manifest.ExtraString("claude_session_id"); got != "root-session" {
		t.Fatalf("manifest claude session id = %q, want root-session", got)
	}
	if got := store.manifest.Agents[0].ResumeID; got != "root-session" {
		t.Fatalf("agent resume id = %q, want root-session", got)
	}
}

func TestHookCodexSpawnToolVariantsDoNotCreateActionChat(t *testing.T) {
	t.Parallel()
	for _, tool := range []string{"spawn_agent", "collaborationspawn_agent"} {
		t.Run(tool, func(t *testing.T) {
			t.Parallel()
			r, rec := newParallelHookRunner()
			runHookWithStdin(r, "codex", "tool_start", "qm-codex-spawn-variant", map[string]interface{}{"tool_name": tool})
			if got := chatKinds(latestHookEvent(t, rec)); slices.Contains(got, "action") {
				t.Fatalf("Codex %q emitted an action entry: %v", tool, got)
			}
		})
	}
}

func newParallelHookRunner() (*HookRunner, *recordedHookCalls) {
	rec := &recordedHookCalls{}
	r := &HookRunner{
		Now:       func() time.Time { return time.Date(2026, 10, 26, 0, 0, 0, 0, time.UTC) },
		LoadState: func(string) (*state.SessionState, error) { return rec.lastState, nil },
		Update: func(sessionID string, mutate func(*state.SessionState) bool) error {
			ss := rec.lastState
			if ss == nil {
				ss = &state.SessionState{SessionID: sessionID, Version: state.SchemaVersion, Panes: map[string]state.PaneState{}}
			}
			if mutate(ss) {
				rec.lastState = ss
				rec.writeCalls++
			}
			return nil
		},
		AppendEvent: func(_ string, event state.StateEvent) error {
			rec.events = append(rec.events, event)
			return nil
		},
	}
	return r, rec
}

func assertSubagentChat(t *testing.T, event state.StateEvent, kind, familiar string) {
	t.Helper()
	entries := chatEntries(event)
	if len(entries) != 1 || entries[0]["chat_kind"] != kind || entries[0]["chat_text"] != familiar {
		t.Fatalf("subagent chat entries = %#v, want one %s entry for %q; event=%+v", entries, kind, familiar, event)
	}
}

func latestHookEvent(t *testing.T, rec *recordedHookCalls) state.StateEvent {
	t.Helper()
	if len(rec.events) == 0 {
		t.Fatal("hook action did not record an event")
	}
	return rec.events[len(rec.events)-1]
}

func TestHookClaudeMessageDisplay(t *testing.T) {
	cases := []struct {
		name   string
		inputs []struct {
			action  string
			payload map[string]interface{}
		}
		wantSay     []string
		wantMessage []string
		checkSayIn  bool
		sayInput    int
		sayInHook   string
	}{
		{
			name: "assembles indexed batches and emits in the completing hook",
			inputs: []struct {
				action  string
				payload map[string]interface{}
			}{
				{action: "say", payload: map[string]interface{}{"message_id": "m1", "prompt_id": "p1", "index": 1, "final": true, "delta": "layout."}},
				{action: "say", payload: map[string]interface{}{"message_id": "m1", "prompt_id": "p1", "index": 0, "delta": "Checking the\n"}},
			},
			wantSay:    []string{"Checking the\nlayout."},
			checkSayIn: true,
			sayInput:   1,
			sayInHook:  "Checking the\nlayout.",
		},
		{
			name: "Stop skips the final message after emitting the same say",
			inputs: []struct {
				action  string
				payload map[string]interface{}
			}{
				{action: "say", payload: map[string]interface{}{"message_id": "m2", "prompt_id": "p2", "transcript_path": "/tmp/t.jsonl", "index": 0, "final": true, "delta": "Done."}},
				{action: "done", payload: map[string]interface{}{"prompt_id": "p2", "transcript_path": "/tmp/t.jsonl", "last_assistant_message": "Done."}},
			},
			wantSay:    []string{"Done."},
			checkSayIn: true,
			sayInput:   0,
			sayInHook:  "Done.",
		},
		{
			name: "late same-turn display callback is suppressed after Stop",
			inputs: []struct {
				action  string
				payload map[string]interface{}
			}{
				{action: "done", payload: map[string]interface{}{"prompt_id": "p3", "transcript_path": "/tmp/t.jsonl", "last_assistant_message": "Done."}},
				{action: "say", payload: map[string]interface{}{"message_id": "m3", "prompt_id": "p3", "transcript_path": "/tmp/t.jsonl", "index": 0, "final": true, "delta": "Checking files"}},
			},
			wantMessage: []string{"Done."},
			checkSayIn:  true,
			sayInput:    1,
		},
		{
			name: "subagent display is excluded",
			inputs: []struct {
				action  string
				payload map[string]interface{}
			}{
				{action: "say", payload: map[string]interface{}{"agent_id": "task-1", "message_id": "m4", "index": 0, "final": true, "delta": "private subagent text"}},
			},
		},
		{
			name: "say text uses the shared cap",
			inputs: []struct {
				action  string
				payload map[string]interface{}
			}{
				{action: "say", payload: map[string]interface{}{"message_id": "m5", "index": 0, "final": true, "delta": strings.Repeat("猫", 1501)}},
			},
			wantSay:    []string{strings.Repeat("猫", 1500)},
			checkSayIn: true,
			sayInput:   0,
			sayInHook:  strings.Repeat("猫", 1500),
		},
		{
			name: "single oversized batch is capped before storage limit",
			inputs: []struct {
				action  string
				payload map[string]interface{}
			}{
				{action: "say", payload: map[string]interface{}{"message_id": "m8", "index": 0, "final": true, "delta": strings.Repeat("x", maxClaudeDisplayBytes+1)}},
			},
			wantSay:    []string{strings.Repeat("x", 1500)},
			checkSayIn: true,
			sayInput:   0,
			sayInHook:  strings.Repeat("x", 1500),
		},
		{
			name: "leading whitespace does not consume the cap",
			inputs: []struct {
				action  string
				payload map[string]interface{}
			}{
				{action: "say", payload: map[string]interface{}{"message_id": "m6", "index": 0, "final": true, "delta": strings.Repeat(" ", 2000) + "visible"}},
			},
			wantSay:    []string{"visible"},
			checkSayIn: true,
			sayInput:   0,
			sayInHook:  "visible",
		},
		{
			name: "out of order leading whitespace batches do not consume the cap",
			inputs: []struct {
				action  string
				payload map[string]interface{}
			}{
				{action: "say", payload: map[string]interface{}{"message_id": "m7", "index": 2, "final": true, "delta": "visible"}},
				{action: "say", payload: map[string]interface{}{"message_id": "m7", "index": 1, "delta": strings.Repeat(" ", 2000)}},
				{action: "say", payload: map[string]interface{}{"message_id": "m7", "index": 0, "delta": strings.Repeat(" ", 2000)}},
			},
			wantSay:    []string{"visible"},
			checkSayIn: true,
			sayInput:   2,
			sayInHook:  "visible",
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			for _, input := range tc.inputs {
				runHookWithStdin(r, "claude", input.action, "qm-chat", input.payload)
			}
			if tc.checkSayIn {
				if got := chatTextFor(rec.events[tc.sayInput], "say"); got != tc.sayInHook {
					t.Fatalf("completing hook say = %q, want %q", got, tc.sayInHook)
				}
			}
			var say, messages []string
			for _, event := range rec.events {
				for _, entry := range chatEntries(event) {
					text, _ := entry["chat_text"].(string)
					switch entry["chat_kind"] {
					case "say":
						say = append(say, text)
					case "message":
						messages = append(messages, text)
					}
				}
			}
			if !slices.Equal(say, tc.wantSay) || !slices.Equal(messages, tc.wantMessage) {
				t.Fatalf("say/messages = %#v/%#v, want %#v/%#v", say, messages, tc.wantSay, tc.wantMessage)
			}
			var lastChatAt time.Time
			if rec.lastState != nil {
				lastChatAt = rec.lastState.Panes["agent"].LastChatAt
			}
			if len(tc.wantSay)+len(tc.wantMessage) == 0 {
				if !lastChatAt.IsZero() {
					t.Fatalf("excluded narration changed LastChatAt: %s", lastChatAt)
				}
			} else if want := time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC); !lastChatAt.Equal(want) {
				t.Fatalf("LastChatAt = %s, want %s", lastChatAt, want)
			}
		})
	}
}

func TestHookClaudeSayUsesFirstBatchTimestamp(t *testing.T) {
	r, rec := newTestRunner(t)
	firstBatchAt := time.Date(2026, 10, 7, 13, 0, 0, 0, time.UTC)
	now := firstBatchAt
	r.Now = func() time.Time { return now }
	runHookWithStdin(r, "claude", "say", "qm-chat", map[string]interface{}{
		"message_id": "m1", "prompt_id": "p1", "index": 0, "delta": "Reading the README.",
	})

	now = firstBatchAt.Add(2 * time.Second)
	runHookWithStdin(r, "claude", "say", "qm-chat", map[string]interface{}{
		"message_id": "m1", "prompt_id": "p1", "index": 1, "final": true, "delta": "",
	})

	sayEvent := rec.events[len(rec.events)-1]
	if sayEvent.Ts != now {
		t.Fatalf("say hook timestamp = %s, want completion time %s", sayEvent.Ts, now)
	}
	entries := chatEntries(sayEvent)
	if len(entries) != 1 {
		t.Fatalf("say entries = %#v, want one", entries)
	}
	got, ok := entries[0]["chat_timestamp"].(time.Time)
	if !ok || !got.Equal(firstBatchAt) {
		t.Fatalf("say chat_timestamp = %#v, want first batch time %s", entries[0]["chat_timestamp"], firstBatchAt)
	}
}

func TestHookClaudeNarrationPrecedesActionsInTrace(t *testing.T) {
	store := setupStore(t)
	createFeedManifests(t, store, "qm-master", "qm-w1")
	r, setNow := newClaudeChatFeedRunner(t, store, time.Date(2026, 10, 7, 13, 44, 35, 451021000, time.UTC), "trace-turn")
	trace := []struct {
		actionOffset time.Duration
		delay        time.Duration
		tool         string
		narration    string
	}{
		{0, 25_235 * time.Microsecond, "Read", "Reading the README to understand the project's main purpose."},
		{2_971_751 * time.Microsecond, 2_869 * time.Microsecond, "Bash", "Listing packages in the internal/ directory to count them."},
		{6_181_758 * time.Microsecond, 8_144 * time.Microsecond, "Read", "Reading cmd/root.go to understand what it sets up."},
		{9_539_589 * time.Microsecond, 27_352 * time.Microsecond, "Read", "Reading the first 40 lines of AGENTS.md to identify rules."},
	}
	base := time.Date(2026, 10, 7, 13, 44, 35, 451021000, time.UTC)
	var want []string
	for i, event := range trace {
		actionAt := base.Add(event.actionOffset)
		setNow(actionAt)
		runHookWithStdin(r, "claude", "tool_start", "qm-w1", map[string]interface{}{
			"prompt_id": "trace-turn", "tool_use_id": fmt.Sprintf("trace-tool-%d", i), "tool_name": event.tool,
		})
		setNow(actionAt.Add(event.delay))
		runHookWithStdin(r, "claude", "say", "qm-w1", map[string]interface{}{
			"message_id": fmt.Sprintf("trace-%d", i), "prompt_id": "trace-turn", "index": 0,
			"final": true, "delta": event.narration,
		})
		want = append(want, "Worker qm-w1: "+event.narration, "Worker qm-w1: Cast ["+event.tool+"]")
	}

	got := runCmd(t, store, &mockRunner{}, "worker", "log", "--master", "qm-master", "--text")
	var chatLines []string
	for _, line := range strings.Split(strings.TrimSpace(got), "\n") {
		if strings.HasPrefix(line, "Worker qm-w1: ") {
			chatLines = append(chatLines, line)
		}
	}
	if !slices.Equal(chatLines, want) {
		t.Fatalf("chat --text lines = %#v, want trace narration/action pairs %#v; full output:\n%s", chatLines, want, got)
	}
}

func TestHookClaudeParallelNarrationPrecedesEarliestOpenAction(t *testing.T) {
	store := setupStore(t)
	createFeedManifests(t, store, "qm-master", "qm-w1")
	r, setNow := newClaudeChatFeedRunner(t, store, time.Date(2026, 10, 7, 13, 0, 0, 0, time.UTC), "parallel-turn")
	base := time.Date(2026, 10, 7, 13, 0, 0, 0, time.UTC)
	runHookWithStdin(r, "claude", "tool_start", "qm-w1", map[string]interface{}{
		"prompt_id": "parallel-turn", "tool_use_id": "read-1", "tool_name": "Read",
	})
	setNow(base.Add(20 * time.Millisecond))
	runHookWithStdin(r, "claude", "tool_start", "qm-w1", map[string]interface{}{
		"prompt_id": "parallel-turn", "tool_use_id": "grep-1", "tool_name": "Grep",
	})
	setNow(base.Add(25 * time.Millisecond))
	runHookWithStdin(r, "claude", "tool_end", "qm-w1", map[string]interface{}{
		"prompt_id": "parallel-turn", "tool_use_id": "grep-1", "tool_name": "Grep",
	})
	setNow(base.Add(30 * time.Millisecond))
	runHookWithStdin(r, "claude", "say", "qm-w1", map[string]interface{}{
		"message_id": "parallel", "prompt_id": "parallel-turn", "index": 0, "final": true,
		"delta": "Checking both files.",
	})

	got := runCmd(t, store, &mockRunner{}, "worker", "log", "--master", "qm-master", "--text")
	lines := []string{"Worker qm-w1: Checking both files.", "Worker qm-w1: Cast [Read] [Grep]"}
	last := -1
	for _, line := range lines {
		at := strings.Index(got, line)
		if at <= last {
			t.Fatalf("chat --text = %q; want %q after offset %d", got, line, last)
		}
		last = at
	}
	page, err := workerfeed.ReadHistory(store.Root(), "qm-master", "qm-w1", "", 10)
	if err != nil {
		t.Fatal(err)
	}
	if len(page.Entries) != 3 || page.Entries[0].Kind != "say" || !page.Entries[0].Timestamp.Equal(base.Add(-time.Millisecond)) {
		t.Fatalf("parallel history = %#v; want narration timestamp 1 ms before earliest open action", page.Entries)
	}
}

func TestHookClaudeFastToolResultKeepsArrivalTime(t *testing.T) {
	store := setupStore(t)
	createFeedManifests(t, store, "qm-master", "qm-w1")
	base := time.Date(2026, 10, 7, 13, 0, 0, 0, time.UTC)
	r, setNow := newClaudeChatFeedRunner(t, store, base, "fast-turn")
	runHookWithStdin(r, "claude", "tool_start", "qm-w1", map[string]interface{}{
		"prompt_id": "fast-turn", "tool_use_id": "read-fast", "tool_name": "Read",
	})
	setNow(base.Add(40 * time.Millisecond))
	runHookWithStdin(r, "claude", "tool_end", "qm-w1", map[string]interface{}{
		"prompt_id": "fast-turn", "tool_use_id": "read-fast", "tool_name": "Read",
	})
	sayAt := base.Add(1500 * time.Millisecond)
	setNow(sayAt)
	runHookWithStdin(r, "claude", "say", "qm-w1", map[string]interface{}{
		"message_id": "fast-result", "prompt_id": "fast-turn", "index": 0, "final": true, "delta": "Read completed.",
	})

	page, err := workerfeed.ReadHistory(store.Root(), "qm-master", "qm-w1", "", 10)
	if err != nil {
		t.Fatal(err)
	}
	if len(page.Entries) != 2 || page.Entries[0].Kind != "action" || page.Entries[1].Kind != "say" || !page.Entries[1].Timestamp.Equal(sayAt) {
		t.Fatalf("fast tool history = %#v; want Cast then result narration at arrival time", page.Entries)
	}
}

func TestHookClaudeStreamedNarrationKeepsBatchZeroTime(t *testing.T) {
	store := setupStore(t)
	createFeedManifests(t, store, "qm-master", "qm-w1")
	base := time.Date(2026, 10, 7, 13, 0, 0, 0, time.UTC)
	r, setNow := newClaudeChatFeedRunner(t, store, base, "stream-turn")
	runHookWithStdin(r, "claude", "say", "qm-w1", map[string]interface{}{
		"message_id": "stream", "prompt_id": "stream-turn", "index": 0, "delta": "Reading both files.",
	})
	setNow(base.Add(10 * time.Millisecond))
	runHookWithStdin(r, "claude", "tool_start", "qm-w1", map[string]interface{}{
		"prompt_id": "stream-turn", "tool_use_id": "read-stream", "tool_name": "Read",
	})
	setNow(base.Add(2100 * time.Millisecond))
	runHookWithStdin(r, "claude", "tool_start", "qm-w1", map[string]interface{}{
		"prompt_id": "stream-turn", "tool_use_id": "grep-stream", "tool_name": "Grep",
	})
	setNow(base.Add(2200 * time.Millisecond))
	runHookWithStdin(r, "claude", "say", "qm-w1", map[string]interface{}{
		"message_id": "stream", "prompt_id": "stream-turn", "index": 1, "final": true,
	})

	got := runCmd(t, store, &mockRunner{}, "worker", "log", "--master", "qm-master", "--text")
	want := []string{"Worker qm-w1: Reading both files.", "Worker qm-w1: Cast [Read] [Grep]"}
	last := -1
	for _, line := range want {
		at := strings.Index(got, line)
		if at <= last {
			t.Fatalf("chat --text = %q; want %q after offset %d", got, line, last)
		}
		last = at
	}
	page, err := workerfeed.ReadHistory(store.Root(), "qm-master", "qm-w1", "", 10)
	if err != nil {
		t.Fatal(err)
	}
	if len(page.Entries) != 3 || page.Entries[0].Kind != "say" || !page.Entries[0].Timestamp.Equal(base) {
		t.Fatalf("streamed history = %#v; want the batch-0 timestamp before both actions", page.Entries)
	}
}

func TestHookClaudeStaleOpenActionKeepsSayArrivalTime(t *testing.T) {
	store := setupStore(t)
	createFeedManifests(t, store, "qm-master", "qm-w1")
	base := time.Date(2026, 10, 7, 13, 0, 0, 0, time.UTC)
	r, setNow := newClaudeChatFeedRunner(t, store, base, "stale-turn")
	runHookWithStdin(r, "claude", "tool_start", "qm-w1", map[string]interface{}{
		"prompt_id": "stale-turn", "tool_use_id": "read-stale", "tool_name": "Read",
	})
	sayAt := base.Add(300 * time.Millisecond)
	setNow(sayAt)
	runHookWithStdin(r, "claude", "say", "qm-w1", map[string]interface{}{
		"message_id": "stale", "prompt_id": "stale-turn", "index": 0, "final": true, "delta": "The old read is still open.",
	})

	page, err := workerfeed.ReadHistory(store.Root(), "qm-master", "qm-w1", "", 10)
	if err != nil {
		t.Fatal(err)
	}
	if len(page.Entries) != 2 || page.Entries[0].Kind != "action" || page.Entries[1].Kind != "say" || !page.Entries[1].Timestamp.Equal(sayAt) {
		t.Fatalf("stale open action history = %#v; want arrival time after Cast", page.Entries)
	}
}

func TestHookClaudeSayIgnoresActionFromDifferentTurn(t *testing.T) {
	r, rec := newTestRunner(t)
	now := time.Date(2026, 10, 7, 13, 0, 0, 0, time.UTC)
	r.Now = func() time.Time { return now }
	runHookWithStdin(r, "claude", "working", "qm-chat", map[string]interface{}{"prompt_id": "old-turn"})
	now = now.Add(time.Millisecond)
	runHookWithStdin(r, "claude", "tool_start", "qm-chat", map[string]interface{}{"prompt_id": "old-turn", "tool_use_id": "old-read", "tool_name": "Read"})
	now = now.Add(time.Millisecond)
	runHookWithStdin(r, "claude", "working", "qm-chat", map[string]interface{}{"prompt_id": "new-turn"})
	if got := rec.lastState.Panes["agent"].ClaudeOpenChatActions; len(got) != 0 {
		t.Fatalf("UserPromptSubmit left open actions: %#v", got)
	}
	now = now.Add(time.Millisecond)
	runHookWithStdin(r, "claude", "say", "qm-chat", map[string]interface{}{
		"message_id": "new-message", "prompt_id": "new-turn", "index": 0, "final": true, "delta": "New turn narration.",
	})

	event := rec.events[len(rec.events)-1]
	entries := chatEntries(event)
	if len(entries) != 1 {
		t.Fatalf("say entries = %#v, want one", entries)
	}
	if got, ok := entries[0]["chat_timestamp"].(time.Time); ok && !got.Equal(event.Ts) {
		t.Fatalf("different-turn action timestamp = %s, want say arrival %s", got, event.Ts)
	}
}

func TestHookClaudeStopClearsOpenActions(t *testing.T) {
	r, rec := newTestRunner(t)
	now := time.Date(2026, 10, 7, 13, 0, 0, 0, time.UTC)
	r.Now = func() time.Time { return now }
	runHookWithStdin(r, "claude", "working", "qm-chat", map[string]interface{}{"prompt_id": "stop-turn"})
	now = now.Add(time.Millisecond)
	runHookWithStdin(r, "claude", "tool_start", "qm-chat", map[string]interface{}{
		"prompt_id": "stop-turn", "tool_use_id": "stop-read", "tool_name": "Read",
	})
	now = now.Add(time.Millisecond)
	runHookWithStdin(r, "claude", "done", "qm-chat", map[string]interface{}{"prompt_id": "stop-turn"})
	if got := rec.lastState.Panes["agent"].ClaudeOpenChatActions; len(got) != 0 {
		t.Fatalf("Stop left open actions: %#v", got)
	}
}

func newClaudeChatFeedRunner(t *testing.T, store *state.Store, start time.Time, promptID string) (*HookRunner, func(time.Time)) {
	t.Helper()
	root := store.Root()
	var now = start
	r, _ := newTestRunner(t)
	r.Now = func() time.Time { return now }
	r.UpdateAndLog = func(ctx context.Context, sessionID string, event *state.StateEvent, mutate func(*state.SessionState) bool, extraEvents func(*state.StateEvent) []*state.StateEvent) error {
		return state.UpdateAndLogWithEventsAt(ctx, root, sessionID, event, mutate, extraEvents)
	}
	seed := state.StateEvent{Ts: start, Agent: "claude", Action: "test_seed"}
	if err := state.UpdateAndLogAt(root, "qm-w1", &seed, func(ss *state.SessionState) bool {
		ss.Panes["agent"] = state.PaneState{
			Role: "agent", Agent: "claude", State: "working", LastChatStatus: "working", ClaudePromptID: promptID,
		}
		return true
	}); err != nil {
		t.Fatalf("seed hook state: %v", err)
	}
	return r, func(at time.Time) { now = at }
}

func TestHookClaudeOutOfOrderDisplayDeltasKeepStateBounded(t *testing.T) {
	root := t.TempDir()
	r, _ := newTestRunner(t)
	r.UpdateAndLog = func(ctx context.Context, sessionID string, event *state.StateEvent, mutate func(*state.SessionState) bool, extraEvents func(*state.StateEvent) []*state.StateEvent) error {
		return state.UpdateAndLogWithEventsAt(ctx, root, sessionID, event, mutate, extraEvents)
	}
	for index := 1; index <= 2; index++ {
		runHookWithStdin(r, "claude", "say", "qm-chat", map[string]interface{}{
			"message_id": "pending", "index": index, "delta": strings.Repeat("x", 1<<20),
		})
	}
	info, err := os.Stat(state.SessionStatePath(root, "qm-chat"))
	if err != nil {
		t.Fatal(err)
	}
	if info.Size() > 32*1024 {
		t.Fatalf("state.json grew to %d bytes from out-of-order deltas", info.Size())
	}
	t.Logf("state.json after two out-of-order 1 MiB deltas: %d bytes", info.Size())
}

func TestHookCodexLargeChatEventsStayWithinReaderWindow(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	root := t.TempDir()
	var rollout strings.Builder
	for i := 0; i < 300; i++ {
		rollout.WriteString(codexCommentaryLine(strings.Repeat("x", 1_000)))
		rollout.WriteByte('\n')
	}
	if err := os.WriteFile(path, []byte(rollout.String()), 0o600); err != nil {
		t.Fatal(err)
	}
	r, _ := newTestRunner(t)
	r.UpdateAndLog = func(ctx context.Context, sessionID string, event *state.StateEvent, mutate func(*state.SessionState) bool, extraEvents func(*state.StateEvent) []*state.StateEvent) error {
		return state.UpdateAndLogWithEventsAt(ctx, root, sessionID, event, mutate, extraEvents)
	}
	runHookWithStdin(r, "codex", "tool_start", "qm-chat", map[string]interface{}{"transcript_path": path})
	data, err := os.ReadFile(state.SessionStateLogPath(root, "qm-chat"))
	if err != nil {
		t.Fatal(err)
	}
	entries, maxLineBytes := 0, 0
	lines := bytes.Split(bytes.TrimSpace(data), []byte("\n"))
	if len(lines) < 2 {
		t.Fatalf("large chat event stayed in %d state log line(s)", len(lines))
	}
	for _, line := range lines {
		var event state.StateEvent
		if err := json.Unmarshal(line, &event); err != nil {
			t.Fatal(err)
		}
		if len(line)+1 > 64*1024 {
			t.Fatalf("state log line is %d bytes, exceeds 64 KiB", len(line)+1)
		}
		if len(line)+1 > maxLineBytes {
			maxLineBytes = len(line) + 1
		}
		entries += len(chatEntries(event))
	}
	if entries != 300 {
		t.Fatalf("chat entries = %d, want 300", entries)
	}
	ss, err := state.LoadSessionStateAt(root, "qm-chat")
	if err != nil || ss == nil || ss.Panes["agent"].LastChatAt.IsZero() {
		t.Fatalf("LastChatAt not committed with split lines: state=%#v err=%v", ss, err)
	}
	t.Logf("split 300 chat entries across %d lines; max line %d bytes", len(lines), maxLineBytes)
}

func TestHookClaudeClearsAbandonedDisplayAtLifecycleBoundary(t *testing.T) {
	for _, action := range []string{"working", "done"} {
		t.Run(action, func(t *testing.T) {
			r, rec := newTestRunner(t)
			runHookWithStdin(r, "claude", "say", "qm-chat", map[string]interface{}{"message_id": "pending", "prompt_id": "p1", "index": 0, "delta": "partial"})
			payload := map[string]interface{}{"prompt_id": "p2"}
			if action == "done" {
				payload["prompt_id"] = "p1"
				payload["last_assistant_message"] = "complete final"
			}
			runHookWithStdin(r, "claude", action, "qm-chat", payload)
			pane := rec.lastState.Panes["agent"]
			if pane.ClaudeDisplayMessageID != "" || len(pane.ClaudeDisplayChunks) != 0 {
				t.Fatalf("pending display remained after %s: %+v", action, pane)
			}
		})
	}
}

func TestHookClaudeDoesNotAccumulateLateDisplayAfterStop(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "claude", "done", "qm-chat", map[string]interface{}{"prompt_id": "p1", "transcript_path": "/tmp/t.jsonl"})
	runHookWithStdin(r, "claude", "say", "qm-chat", map[string]interface{}{
		"message_id": "late", "prompt_id": "p1", "transcript_path": "/tmp/t.jsonl", "index": 0, "delta": "partial",
	})
	pane := rec.lastState.Panes["agent"]
	if pane.ClaudeDisplayMessageID != "" || len(pane.ClaudeDisplayChunks) != 0 {
		t.Fatalf("late display remained in pane state: %+v", pane)
	}
	if got := chatTextFor(rec.events[len(rec.events)-1], "say"); got != "" {
		t.Fatalf("late display narration = %q", got)
	}
}

func TestHookClaudeSayAfterTurnResumesPastStop(t *testing.T) {
	r, rec := newTestRunner(t)
	turn := map[string]interface{}{"prompt_id": "p1", "transcript_path": "/tmp/t.jsonl"}
	runHookWithStdin(r, "claude", "done", "qm-chat", turn)
	// A background task wakes the turn without a UserPromptSubmit, so the
	// next tool call and its narration carry the stopped prompt id.
	runHookWithStdin(r, "claude", "tool_start", "qm-chat", map[string]interface{}{
		"prompt_id": "p1", "transcript_path": "/tmp/t.jsonl", "tool_name": "Bash", "tool_use_id": "t1",
	})
	runHookWithStdin(r, "claude", "say", "qm-chat", map[string]interface{}{
		"message_id": "m1", "prompt_id": "p1", "transcript_path": "/tmp/t.jsonl", "index": 0, "final": true, "delta": "Checking again.",
	})
	if got := chatTextFor(rec.events[len(rec.events)-1], "say"); got != "Checking again." {
		t.Fatalf("resumed turn say = %q", got)
	}
}

func TestReadCodexCommentaryFiltersAndAdvancesOffset(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	appendCodexRollout(t, path, codexRolloutLine("commentary", "Checking layout"))
	appendCodexRollout(t, path, codexRolloutLine("final_answer", "Done"))
	commentary, offset, _, err := readCodexCommentary(path, 0, false)
	if err != nil {
		t.Fatalf("read rollout: %v", err)
	}
	if !slices.Equal(codexCommentaryTexts(commentary), []string{"Checking layout"}) {
		t.Fatalf("commentary = %#v", commentary)
	}
	appendCodexRollout(t, path, codexCommentaryLine("Reading code"))
	commentary, next, _, err := readCodexCommentary(path, offset, false)
	if err != nil {
		t.Fatalf("read next rollout chunk: %v", err)
	}
	if !slices.Equal(codexCommentaryTexts(commentary), []string{"Reading code"}) || next <= offset {
		t.Fatalf("incremental read = %#v offset %d, previous %d", commentary, next, offset)
	}
	commentary, repeated, _, err := readCodexCommentary(path, next, false)
	if err != nil || len(commentary) != 0 || repeated != next {
		t.Fatalf("repeat read = %#v offset %d err %v", commentary, repeated, err)
	}
}

func TestReadCodexCommentaryKeepsFinalAnswerWhenInputIsSteeredIntoTurn(t *testing.T) {
	const (
		steered      = `{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage"}}}`
		taskComplete = `{"type":"event_msg","payload":{"type":"task_complete"}}`
	)
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	appendCodexRollout(t, path, codexRolloutLine("final_answer", "Reviewer confirms the fix."))
	appendCodexRollout(t, path, steered)
	appendCodexRollout(t, path, codexRolloutLine("final_answer", "All done."))
	appendCodexRollout(t, path, taskComplete)
	appendCodexRollout(t, path, steered)
	commentary, _, _, err := readCodexCommentary(path, 0, false)
	if err != nil {
		t.Fatalf("read rollout: %v", err)
	}
	if got := codexCommentaryTexts(commentary); !slices.Equal(got, []string{"Reviewer confirms the fix."}) {
		t.Fatalf("commentary = %#v", got)
	}
}

func TestReadCodexCommentaryRealRolloutFixture(t *testing.T) {
	path := filepath.Join(t.TempDir(), "real-rollout.jsonl")
	data, err := os.ReadFile("testdata/codex_real_rollout_trimmed.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
	commentary, _, _, err := readCodexCommentary(path, 0, false)
	if err != nil {
		t.Fatalf("read real rollout: %v", err)
	}
	want := []string{
		"I’ll read `README.md` to identify the project’s purpose.",
		"I’ll list the immediate package directories under `internal/` and count them.",
		"I’ll read `cmd/root.go` to see what the root command configures.",
		"I’ll send the requested two-sentence findings to the master.",
	}
	if !slices.Equal(codexCommentaryTexts(commentary), want) {
		t.Fatalf("commentary = %#v, want %#v", codexCommentaryTexts(commentary), want)
	}
	if got, want := commentary[0].timestamp, time.UnixMilli(1791378229960).UTC(); !got.Equal(want) {
		t.Fatalf("first commentary timestamp = %s, want completed_at_ms %s", got, want)
	}
}

func TestHookCodexRealRolloutUsesRecordTimestamps(t *testing.T) {
	path := filepath.Join("testdata", "codex_real_rollout_trimmed.jsonl")
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "codex", "tool_start", "qm-codex", map[string]interface{}{"transcript_path": path})

	var sayEntries []map[string]interface{}
	for _, entry := range chatEntries(rec.events[len(rec.events)-1]) {
		if entry["chat_kind"] == "say" {
			sayEntries = append(sayEntries, entry)
		}
	}
	if len(sayEntries) != 4 {
		t.Fatalf("say entries = %d, want four commentary records", len(sayEntries))
	}
	got, ok := sayEntries[0]["chat_timestamp"].(time.Time)
	if !ok || !got.Equal(time.UnixMilli(1791378229960).UTC()) {
		t.Fatalf("first say timestamp = %#v, want completed_at_ms 1791378229960", sayEntries[0]["chat_timestamp"])
	}
}

func TestReadCodexCommentaryJoinsTextParts(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	appendCodexRollout(t, path, codexRolloutLineParts("commentary", "Read ", "README.md"))
	commentary, _, _, err := readCodexCommentary(path, 0, false)
	if err != nil || !slices.Equal(codexCommentaryTexts(commentary), []string{"Read README.md"}) {
		t.Fatalf("joined commentary = %#v, err %v", codexCommentaryTexts(commentary), err)
	}
}

func TestReadCodexCommentaryLongLine(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	line := []byte(codexCommentaryLine(strings.Repeat("x", 100_000)))
	if err := os.WriteFile(path, append(line, '\n'), 0o600); err != nil {
		t.Fatal(err)
	}
	commentary, offset, _, err := readCodexCommentary(path, 0, false)
	gotTextLen := 0
	if len(commentary) == 1 {
		gotTextLen = len(commentary[0].text)
	}
	if err != nil || len(commentary) != 1 || gotTextLen != 100_000 || offset != int64(len(line)+1) {
		t.Fatalf("long line read = %d entries/%d chars offset=%d err=%v", len(commentary), gotTextLen, offset, err)
	}
}

func TestReadCodexCommentarySkipsOversizedLine(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	valid := codexCommentaryLine("after oversized line")
	contents := append([]byte(strings.Repeat("x", codexRolloutReadLimit+100)+"\n"), []byte(valid+"\n")...)
	if err := os.WriteFile(path, contents, 0o600); err != nil {
		t.Fatal(err)
	}
	commentary, offset, skipping, err := readCodexCommentary(path, 0, false)
	if err != nil || len(commentary) != 0 || !skipping || offset != codexRolloutReadLimit {
		t.Fatalf("first oversized read = %#v offset=%d skipping=%t err=%v", commentary, offset, skipping, err)
	}
	commentary, offset, skipping, err = readCodexCommentary(path, offset, skipping)
	if err != nil || !slices.Equal(codexCommentaryTexts(commentary), []string{"after oversized line"}) || skipping || offset != int64(len(contents)) {
		t.Fatalf("oversized continuation = %#v offset=%d skipping=%t err=%v", commentary, offset, skipping, err)
	}
}

func TestHookCodexRolloutPathChangeAndSubagentExclusion(t *testing.T) {
	first := filepath.Join(t.TempDir(), "first.jsonl")
	second := filepath.Join(t.TempDir(), "second.jsonl")
	child := filepath.Join(t.TempDir(), "child.jsonl")
	appendCodexRollout(t, first, codexCommentaryLine("old"))
	appendCodexRollout(t, second, codexCommentaryLine("new parent rollout"))
	appendCodexRollout(t, second, codexCommentaryLine("another narration"))
	appendCodexRollout(t, child, codexCommentaryLine("child text"))
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{SessionID: "qm-codex", Version: state.SchemaVersion, Panes: map[string]state.PaneState{
		"agent": {Role: "agent", Agent: "codex", CodexTranscriptPath: first, CodexTranscriptOffset: 10_000},
	}}
	runHookWithStdin(r, "codex", "tool_end", "qm-codex", map[string]interface{}{"transcript_path": second})
	var narration []string
	for _, entry := range chatEntries(rec.events[len(rec.events)-1]) {
		if entry["chat_kind"] == "say" {
			narration = append(narration, entry["chat_text"].(string))
		}
	}
	if !slices.Equal(narration, []string{"new parent rollout", "another narration"}) {
		t.Fatalf("path-change narration = %q", narration)
	}
	pane := rec.lastState.Panes["agent"]
	if pane.CodexTranscriptPath != second {
		t.Fatalf("stored path = %q, want %q", pane.CodexTranscriptPath, second)
	}
	runHookWithStdin(r, "codex", "tool_end", "qm-codex", map[string]interface{}{"agent_id": "task-1", "transcript_path": child})
	last := rec.events[len(rec.events)-1]
	if len(chatEntries(last)) != 0 || rec.lastState.Panes["agent"].CodexTranscriptPath != second {
		t.Fatalf("subagent rollout changed feed or offset: event=%+v pane=%+v", last, rec.lastState.Panes["agent"])
	}
}

func TestHookCodexRetriesWhenRolloutOffsetChangesDuringRead(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	first := codexCommentaryLine("already consumed")
	second := codexCommentaryLine("appended during overlap")
	appendCodexRollout(t, path, first)
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{SessionID: "qm-codex", Version: state.SchemaVersion, Panes: map[string]state.PaneState{
		"agent": {Role: "agent", Agent: "codex", CodexTranscriptPath: path},
	}}
	firstCommit := true
	r.Update = func(sessionID string, mutate func(*state.SessionState) bool) error {
		rec.updateCalls++
		if firstCommit {
			firstCommit = false
			pane := rec.lastState.Panes["agent"]
			pane.CodexTranscriptOffset = int64(len(first) + 1)
			rec.lastState.Panes["agent"] = pane
			appendCodexRollout(t, path, second)
		}
		if mutate(rec.lastState) {
			rec.writeCalls++
		}
		return nil
	}

	runHookWithStdin(r, "codex", "tool_end", "qm-codex", map[string]interface{}{"transcript_path": path})
	var narration []string
	for _, event := range rec.events {
		for _, entry := range chatEntries(event) {
			if entry["chat_kind"] == "say" {
				narration = append(narration, entry["chat_text"].(string))
			}
		}
	}
	if !slices.Equal(narration, []string{"appended during overlap"}) {
		t.Fatalf("overlapping hook narration = %q", narration)
	}
	if got := rec.lastState.Panes["agent"].CodexTranscriptOffset; got != int64(len(first+"\n"+second+"\n")) {
		t.Fatalf("stored offset = %d, want %d", got, len(first+"\n"+second+"\n"))
	}
}

func TestHookCodexStopCatchesUpAfterRepeatedRolloutConflicts(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	rolloutLine := codexCommentaryLine
	appendCodexRollout(t, path, rolloutLine("seed"))
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{SessionID: "qm-codex", Version: state.SchemaVersion, Panes: map[string]state.PaneState{
		"agent": {Role: "agent", Agent: "codex", CodexTranscriptPath: path},
	}}
	conflicts := []string{"after stop", "after retry 1", "after retry 2", "after retry 3"}
	updateCalls := 0
	r.Update = func(sessionID string, mutate func(*state.SessionState) bool) error {
		updateCalls++
		if updateCalls <= len(conflicts) {
			info, err := os.Stat(path)
			if err != nil {
				t.Fatal(err)
			}
			pane := rec.lastState.Panes["agent"]
			pane.CodexTranscriptOffset = info.Size()
			rec.lastState.Panes["agent"] = pane
			appendCodexRollout(t, path, rolloutLine(conflicts[updateCalls-1]))
		}
		if mutate(rec.lastState) {
			rec.writeCalls++
		}
		return nil
	}

	runHookWithStdin(r, "codex", "done", "qm-codex", map[string]interface{}{
		"transcript_path":        path,
		"last_assistant_message": "Stop final",
	})
	var narration []string
	for _, event := range rec.events {
		for _, entry := range chatEntries(event) {
			if entry["chat_kind"] == "say" {
				narration = append(narration, entry["chat_text"].(string))
			}
		}
	}
	if !slices.Equal(narration, []string{"after retry 3"}) {
		t.Fatalf("Stop catch-up narration = %q", narration)
	}
	if updateCalls != maxCodexRolloutRetries+2 {
		t.Fatalf("state updates = %d, want Stop + %d retries + final catch-up", updateCalls, maxCodexRolloutRetries)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if got := rec.lastState.Panes["agent"].CodexTranscriptOffset; got != info.Size() {
		t.Fatalf("stored offset = %d, want end of rollout %d", got, info.Size())
	}
}

func TestHookCodexMissingAndRotatedRollout(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "codex", "tool_end", "qm-codex", map[string]interface{}{"transcript_path": path})
	if rec.lastState.Panes["agent"].CodexTranscriptPath != path {
		t.Fatalf("missing rollout path = %q", rec.lastState.Panes["agent"].CodexTranscriptPath)
	}
	appendCodexRollout(t, path, codexCommentaryLine("first"))
	runHookWithStdin(r, "codex", "tool_end", "qm-codex", map[string]interface{}{"transcript_path": path})
	if got := chatTextFor(rec.events[len(rec.events)-1], "say"); got != "first" {
		t.Fatalf("first rollout narration = %q", got)
	}
	oldOffset := rec.lastState.Panes["agent"].CodexTranscriptOffset
	short := codexCommentaryLine("new") + "\n"
	if err := os.WriteFile(path, []byte(short), 0o600); err != nil {
		t.Fatal(err)
	}
	if int64(len(short)) >= oldOffset {
		t.Fatalf("test setup failed: replacement size %d >= old offset %d", len(short), oldOffset)
	}
	runHookWithStdin(r, "codex", "tool_end", "qm-codex", map[string]interface{}{"transcript_path": path})
	if got := chatTextFor(rec.events[len(rec.events)-1], "say"); got != "new" {
		t.Fatalf("rotated rollout narration = %q", got)
	}
}

func appendCodexRollout(t *testing.T, path, line string) {
	t.Helper()
	f, err := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteString(line + "\n"); err != nil {
		f.Close()
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
}

func codexCommentaryLine(text string) string {
	return codexRolloutLine("commentary", text)
}

func codexRolloutLine(phase, text string) string {
	return codexRolloutLineParts(phase, text)
}

func codexRolloutLineParts(phase string, parts ...string) string {
	content := make([]map[string]string, len(parts))
	for i, text := range parts {
		content[i] = map[string]string{"type": "Text", "text": text}
	}
	line, err := json.Marshal(map[string]interface{}{
		"timestamp": "2026-10-07T13:03:49.961Z",
		"ordinal":   11,
		"type":      "event_msg",
		"payload": map[string]interface{}{
			"type":            "item_completed",
			"thread_id":       "thread_123",
			"turn_id":         "turn_123",
			"item":            map[string]interface{}{"type": "AgentMessage", "id": "msg_123", "content": content, "phase": phase},
			"started_at_ms":   int64(1791378229501),
			"completed_at_ms": int64(1791378229960),
		},
	})
	if err != nil {
		panic(err)
	}
	return string(line)
}

func codexCommentaryTexts(entries []codexCommentaryEntry) []string {
	texts := make([]string, len(entries))
	for i, entry := range entries {
		texts[i] = entry.text
	}
	return texts
}

func TestHookClaudeTaskNotificationDoesNotExposePrompt(t *testing.T) {
	r, rec := newTestRunner(t)
	prompt := "<task-notification>private task details</task-notification>"
	runHookWithStdin(r, "claude", "working", "qm-chat", map[string]interface{}{"prompt": prompt})
	if got := rec.lastState.Panes["agent"].Activity; got != "Background agent resumed" {
		t.Fatalf("notification activity = %q", got)
	}
	if strings.Contains(rec.events[0].Activity, prompt) || strings.Contains(rec.events[0].Activity, "private task details") {
		t.Fatalf("task notification leaked in event: %+v", rec.events[0])
	}
}

func TestHookChatStatusDedupesAcrossStarting(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{SessionID: "qm-chat", Version: state.SchemaVersion, Panes: map[string]state.PaneState{
		"agent": {Role: "agent", Agent: "claude", State: "starting", LastChatStatus: "working"},
	}}
	for _, action := range []string{"working", "blocked", "blocked", "done"} {
		runHookWithStdin(r, "claude", action, "qm-chat", map[string]interface{}{"last_assistant_message": "finished"})
	}
	var statuses []string
	for _, event := range rec.events {
		for _, entry := range chatEntries(event) {
			if entry["chat_kind"] == "status" {
				status, _ := entry["chat_text"].(string)
				statuses = append(statuses, status)
			}
		}
	}
	if !slices.Equal(statuses, []string{"blocked", "done"}) {
		t.Fatalf("status feed = %v, want blocked then done (no duplicate working or idle)", statuses)
	}
}

type manifestStoreStub struct {
	manifest    state.Manifest
	readCalls   int
	updateCalls int
	readErr     error
	updateErr   error
	afterUpdate func(*state.Manifest)
}

func newManifestStoreStub(sessionID string, extras map[string]string) *manifestStoreStub {
	m := state.Manifest{TmuxServer: "dev_previous", SessionID: sessionID}
	for key, value := range extras {
		m.SetExtra(key, value)
	}
	return &manifestStoreStub{manifest: m}
}

func manifestHasExtra(m state.Manifest, key string) bool {
	_, ok := m.Extra[key]
	return ok
}

func (s *manifestStoreStub) Read(sessionID string) (state.Manifest, error) {
	s.readCalls++
	if s.readErr != nil {
		return state.Manifest{TmuxServer: "dev_previous"}, s.readErr
	}
	return s.manifest, nil
}

func (s *manifestStoreStub) Update(sessionID string, fn func(*state.Manifest)) error {
	s.updateCalls++
	if s.updateErr != nil {
		return s.updateErr
	}
	fn(&s.manifest)
	s.manifest.SessionID = sessionID
	if s.afterUpdate != nil {
		s.afterUpdate(&s.manifest)
	}
	return nil
}

type tmuxEnvCall struct {
	session string
	key     string
	value   string
}

type tmuxRenameCall struct {
	target string
	name   string
}

type tmuxPaneOptionCall struct {
	target string
	key    string
	value  string
}

type tmuxEnvStub struct {
	calls           []tmuxEnvCall
	renameCalls     []tmuxRenameCall
	paneTitleCalls  []tmuxRenameCall
	paneOptionCalls []tmuxPaneOptionCall
	resolvedPane    string
	err             error
}

func (s *tmuxEnvStub) SetEnvironment(_ context.Context, session, key, value string) error {
	s.calls = append(s.calls, tmuxEnvCall{session: session, key: key, value: value})
	return s.err
}

func (s *tmuxEnvStub) RenameWindow(_ context.Context, target, name string) error {
	s.renameCalls = append(s.renameCalls, tmuxRenameCall{target: target, name: name})
	return s.err
}

func (s *tmuxEnvStub) SelectPaneTitle(_ context.Context, target, title string) error {
	s.paneTitleCalls = append(s.paneTitleCalls, tmuxRenameCall{target: target, name: title})
	return s.err
}

func (s *tmuxEnvStub) SetManagedPaneTitle(ctx context.Context, target, title string) error {
	return s.SelectPaneTitle(ctx, target, title)
}

func (s *tmuxEnvStub) ResolveRole(_ context.Context, sessionID, _ string, _ int) (string, error) {
	if s.err != nil {
		return "", s.err
	}
	if s.resolvedPane != "" {
		return s.resolvedPane, nil
	}
	return tmux.PaneTarget(sessionID, tmux.WindowWorkspace, 0), nil
}

func (s *tmuxEnvStub) SetPaneOption(_ context.Context, target, key, value string) error {
	s.paneOptionCalls = append(s.paneOptionCalls, tmuxPaneOptionCall{target: target, key: key, value: value})
	return s.err
}

func runHookWithStdin(r *HookRunner, agent, action, session string, payload interface{}) (stderr string) {
	var data []byte
	if payload != nil {
		data, _ = json.Marshal(payload)
	}
	var buf bytes.Buffer
	opts := hookOptions{agent: agent, action: action, session: session, stdin: data}
	runHook(r, opts, &buf)
	return buf.String()
}

type failOnRead struct{}

func (failOnRead) Read([]byte) (int, error) {
	return 0, errors.New("read should not be called")
}

func TestReadStdinNonBlockingSkipsInteractiveInput(t *testing.T) {
	orig := stdinLooksInteractive
	t.Cleanup(func() { stdinLooksInteractive = orig })
	stdinLooksInteractive = func(io.Reader) bool { return true }

	data, err := readStdinNonBlocking(failOnRead{})
	if err != nil {
		t.Fatalf("readStdinNonBlocking: %v", err)
	}
	if data != nil {
		t.Fatalf("data = %q, want nil for interactive stdin", data)
	}
}

func TestReadStdinNonBlockingReadsPipedInput(t *testing.T) {
	orig := stdinLooksInteractive
	t.Cleanup(func() { stdinLooksInteractive = orig })
	stdinLooksInteractive = func(io.Reader) bool { return false }

	data, err := readStdinNonBlocking(strings.NewReader("payload"))
	if err != nil {
		t.Fatalf("readStdinNonBlocking: %v", err)
	}
	if string(data) != "payload" {
		t.Fatalf("data = %q, want payload", data)
	}
}

func TestReadStdinNonBlockingAcceptsPayloadsOver64KiB(t *testing.T) {
	orig := stdinLooksInteractive
	t.Cleanup(func() { stdinLooksInteractive = orig })
	stdinLooksInteractive = func(io.Reader) bool { return false }

	want := strings.Repeat("x", 128*1024)
	data, err := readStdinNonBlocking(strings.NewReader(want))
	if err != nil {
		t.Fatalf("readStdinNonBlocking: %v", err)
	}
	if string(data) != want {
		t.Fatalf("read %d bytes, want %d", len(data), len(want))
	}
}

func TestHookFastPathLogsOversizedStdin(t *testing.T) {
	var stderr bytes.Buffer
	handled, err := executeHookFastPath([]string{"pi", "batch"}, io.LimitReader(repeatedHookByte{value: 'x'}, (64<<20)+1), &stderr)
	if err != nil || !handled {
		t.Fatalf("executeHookFastPath = %t, %v", handled, err)
	}
	if !strings.Contains(stderr.String(), "stdin exceeds 67108864-byte limit") {
		t.Fatalf("stderr = %q", stderr.String())
	}
}

func TestHookNoSessionExitsCleanly(t *testing.T) {
	t.Setenv("QUESTMASTER_SESSION", "")
	r, rec := newTestRunner(t)
	stderr := runHookWithStdin(r, "claude", "starting", "", nil)
	if stderr != "" {
		t.Errorf("unexpected stderr: %q", stderr)
	}
	if rec.updateCalls != 0 || len(rec.events) != 0 {
		t.Errorf("no-session call should be a no-op, got updates=%d events=%d", rec.updateCalls, len(rec.events))
	}
}

func TestHookInvalidSessionIsRejected(t *testing.T) {
	t.Setenv("QUESTMASTER_SESSION", "")
	r, rec := newTestRunner(t)
	stderr := runHookWithStdin(r, "claude", "starting", "../escape", nil)
	if !strings.Contains(stderr, "invalid QUESTMASTER_SESSION") {
		t.Errorf("expected invalid-session warning, got %q", stderr)
	}
	if rec.updateCalls != 0 {
		t.Errorf("invalid session must not touch state, got %d updates", rec.updateCalls)
	}
}

func TestHookAcceptsQMSessionIDs(t *testing.T) {
	t.Setenv("QUESTMASTER_SESSION", "")
	r, rec := newTestRunner(t)
	stderr := runHookWithStdin(r, "claude", "starting", "qm-hook", nil)
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if rec.updateCalls == 0 {
		t.Fatal("expected hook to update state")
	}
}

func TestHookSessionFromEnv(t *testing.T) {
	t.Setenv("QUESTMASTER_SESSION", "qm-env")
	r, rec := newTestRunner(t)
	stderr := runHookWithStdin(r, "claude", "starting", "", nil)
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if rec.lastState == nil || rec.lastState.SessionID != "qm-env" {
		t.Fatalf("SessionID = %#v, want qm-env", rec.lastState)
	}
}

// TestHookStartingSnippetIsStarted pins the starting-state Activity snippet
// to "started" (not "starting…") for every agent. The tracker renders the
// state as "idle (started)" with the idle glyph, so the snippet has to
// match — anything else (the old ellipsis variant included) would either
// look like a stale pre-PR string or fight the new render.
func TestHookStartingSnippetIsStarted(t *testing.T) {
	cases := []struct {
		agent  string
		action string
	}{
		{agent: "claude", action: "starting"},
		{agent: "codex", action: "starting"},
		{agent: "pi", action: "session_start"},
		{agent: "pi", action: "before_agent_start"},
	}
	for _, tc := range cases {
		t.Run(tc.agent+"/"+tc.action, func(t *testing.T) {
			r, rec := newTestRunner(t)
			stderr := runHookWithStdin(r, tc.agent, tc.action, "qm-abc", nil)
			if stderr != "" {
				t.Fatalf("stderr: %q", stderr)
			}
			pane := rec.lastState.Panes["agent"]
			if pane.State != "starting" {
				t.Fatalf("state = %q, want starting", pane.State)
			}
			if pane.Activity != "started" {
				t.Fatalf("activity = %q, want %q", pane.Activity, "started")
			}
		})
	}
}

func TestHookClaudeStartingSetsState(t *testing.T) {
	r, rec := newTestRunner(t)
	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", nil)
	if stderr != "" {
		t.Errorf("stderr: %q", stderr)
	}
	if rec.updateCalls != 1 || rec.writeCalls != 1 {
		t.Errorf("want one update+write, got %d/%d", rec.updateCalls, rec.writeCalls)
	}
	pane := rec.lastState.Panes["agent"]
	if pane.State != "starting" || pane.Activity != "started" || pane.LastKind != "SessionStart" {
		t.Errorf("starting pane: %+v", pane)
	}
}

func TestHookClaudeStrayStartingDoesNotRegressWorkingPane(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "claude", "starting", "qm-abc", nil)
	runHookWithStdin(r, "claude", "working", "qm-abc", map[string]interface{}{"prompt": "do the thing"})
	if got := rec.lastState.Panes["agent"].State; got != "working" {
		t.Fatalf("setup: pane state = %q, want working", got)
	}

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", nil)
	if stderr != "" {
		t.Errorf("stderr: %q", stderr)
	}
	if got := rec.lastState.Panes["agent"].State; got != "working" {
		t.Errorf("stray SessionStart regressed pane state to %q, want working", got)
	}
}

func TestHookClaudeStartingAllowedAfterStopped(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "claude", State: "stopped", LastKind: "SessionEnd"},
		},
	}

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", nil)
	if stderr != "" {
		t.Errorf("stderr: %q", stderr)
	}
	if got := rec.lastState.Panes["agent"].State; got != "starting" {
		t.Errorf("genuine resume: pane state = %q, want starting", got)
	}
}

// A jump marks the row blocked when the TUI never opens its inbox (a trust dialog
// is up). The TUI's SessionStart only fires once that is answered, so it clears
// the mark, and the master's attention episode ends with it.
func TestHookStartingClearsAJumpsDialogWaitBlock(t *testing.T) {
	for _, agent := range []string{"claude", "codex"} {
		t.Run(agent, func(t *testing.T) {
			r, rec := newTestRunner(t)
			since := time.Now().UTC().Add(-time.Minute)
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes: map[string]state.PaneState{
					"agent": {
						Role: "agent", Agent: agent, State: "blocked", Activity: "The TUI has not started",
						LastKind: state.LastKindTUIDialogWait, LastEvent: since, BlockedSince: since, BlockedAlerted: true,
					},
				},
			}
			if stderr := runHookWithStdin(r, agent, "starting", "qm-abc", nil); stderr != "" {
				t.Fatalf("stderr: %q", stderr)
			}
			pane := rec.lastState.Panes["agent"]
			if pane.State != "starting" || pane.HasBlockedEpisode() || !pane.BlockedSince.IsZero() || pane.BlockedAlerted {
				t.Errorf("pane after SessionStart = %+v, want a fresh start with the block cleared", pane)
			}
		})
	}
}

// Any other block is a real one: a stray SessionStart does not clear it.
func TestHookStartingKeepsOtherBlocks(t *testing.T) {
	for _, agent := range []string{"claude", "codex"} {
		t.Run(agent, func(t *testing.T) {
			r, rec := newTestRunner(t)
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes: map[string]state.PaneState{
					"agent": {Role: "agent", Agent: agent, State: "blocked", Activity: "Notification: permission", LastKind: "Notification"},
				},
			}
			runHookWithStdin(r, agent, "starting", "qm-abc", nil)
			if got := rec.lastState.Panes["agent"].State; got != "blocked" {
				t.Errorf("a stray SessionStart cleared a real block: state = %q", got)
			}
		})
	}
}

// The harness's SessionEnd fires while the launcher stops it for a jump to the
// TUI. That is a mode change, not a worker ending, so it leaves the row alone; any
// other SessionEnd (no flag, or a flag from a launcher that died long ago) still
// marks the worker stopped.
func TestHookStoppedLeavesAJumpingWorkersRowAlone(t *testing.T) {
	cases := []struct {
		name      string
		agent     string
		action    string
		flagAge   time.Duration // negative: no flag
		wantState string
	}{
		{"claude switching", "claude", "stopped", 3 * time.Second, "working"},
		{"claude no switch", "claude", "stopped", -1, "stopped"},
		{"claude stale flag", "claude", "stopped", time.Hour, "stopped"},
		{"pi switching", "pi", "session_shutdown", 3 * time.Second, "working"},
		{"pi no switch", "pi", "session_shutdown", -1, "stopped"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			store := newManifestStoreStub("qm-abc", nil)
			if tc.flagAge >= 0 {
				state.SetTUISwitching(&store.manifest, r.Now().Add(-tc.flagAge))
			}
			r.Store = store
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes: map[string]state.PaneState{
					"agent": {Role: "agent", Agent: tc.agent, State: "working", Activity: "running", LastKind: "UserPromptSubmit"},
				},
			}
			runHookWithStdin(r, tc.agent, tc.action, "qm-abc", nil)
			if got := rec.lastState.Panes["agent"].State; got != tc.wantState {
				t.Errorf("state after %s = %q, want %q", tc.action, got, tc.wantState)
			}
		})
	}
}

func TestHookClaudeUserPromptSubmit(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "claude", State: "starting", Activity: "started"},
		},
	}
	runHookWithStdin(r, "claude", "working", "qm-abc", map[string]interface{}{
		"prompt": "What's the time?\nSecond line ignored",
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "working" {
		t.Errorf("want state=working, got %q", pane.State)
	}
	if pane.Activity != "started" {
		t.Errorf("activity: want previous value %q, got %q", "started", pane.Activity)
	}
	if pane.LastKind != "UserPromptSubmit" {
		t.Errorf("last_kind: %q", pane.LastKind)
	}
}

func TestHookCodexUserPromptSubmitLeavesActivityUnchanged(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "codex", State: "idle", Activity: "previous activity"},
		},
	}
	runHookWithStdin(r, "codex", "working", "qm-abc", map[string]interface{}{"prompt": "keep this prompt private"})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "working" {
		t.Fatalf("state = %q, want working", pane.State)
	}
	if pane.Activity != "previous activity" {
		t.Fatalf("activity = %q, want previous activity", pane.Activity)
	}
	if pane.LastKind != "UserPromptSubmit" {
		t.Fatalf("last_kind = %q, want UserPromptSubmit", pane.LastKind)
	}
}

func TestHookPiBeforeAgentStartLeavesActivityUnchanged(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "pi", State: "starting", Activity: "started"},
		},
	}
	runHookWithStdin(r, "pi", "session_start", "qm-abc", map[string]interface{}{"prompt": "session prompt"})
	if got := rec.lastState.Panes["agent"].Activity; got != "started" {
		t.Fatalf("session_start activity = %q, want started", got)
	}
	runHookWithStdin(r, "pi", "before_agent_start", "qm-abc", map[string]interface{}{"prompt": "keep this prompt private"})
	pane := rec.lastState.Panes["agent"]
	if pane.Activity != "started" {
		t.Fatalf("before_agent_start activity = %q, want previous value %q", pane.Activity, "started")
	}
	runHookWithStdin(r, "pi", "before_agent_start", "qm-abc", map[string]interface{}{"text": "private fallback prompt"})
	if got := rec.lastState.Panes["agent"].Activity; got != "started" {
		t.Fatalf("before_agent_start fallback activity = %q, want previous value %q", got, "started")
	}
	runHookWithStdin(r, "pi", "agent_start", "qm-abc", nil)
	pane = rec.lastState.Panes["agent"]
	if pane.State != "working" || pane.Activity != "started" {
		t.Fatalf("agent_start pane = %+v, want working with previous activity", pane)
	}
}

func TestHookClaudePreToolUseEdit(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "claude", "tool_start", "qm-abc", map[string]interface{}{
		"tool_name":  "Edit",
		"tool_input": map[string]interface{}{"file_path": "/long/path/to/foo.go"},
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "working" {
		t.Errorf("state: %q", pane.State)
	}
	if pane.Activity != "Edit: foo.go" {
		t.Errorf("activity: %q", pane.Activity)
	}
	if pane.Tool != "Edit" {
		t.Errorf("tool: %q", pane.Tool)
	}
	if pane.LastKind != "PreToolUse" {
		t.Errorf("last_kind: %q", pane.LastKind)
	}
}

func TestHookClaudePreToolUseBashStripsEnvAssignments(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "claude", "tool_start", "qm-abc", map[string]interface{}{
		"tool_name":  "Bash",
		"tool_input": map[string]interface{}{"command": "OPENAI_API_KEY=sk-xxx do-thing arg1 arg2"},
	})
	pane := rec.lastState.Panes["agent"]
	if strings.Contains(pane.Activity, "sk-xxx") {
		t.Errorf("leaked env value into Activity: %q", pane.Activity)
	}
	if !strings.HasPrefix(pane.Activity, "Bash: do-thing") {
		t.Errorf("unexpected activity: %q", pane.Activity)
	}
}

func TestHookClaudeToolStartWritesChatTimestamp(t *testing.T) {
	r, rec := newTestRunner(t)
	prior := time.Date(2026, 5, 20, 11, 59, 0, 0, time.UTC)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {
				Role:         "agent",
				Agent:        "claude",
				State:        "working",
				Activity:     "Edit: foo.go",
				Tool:         "Edit",
				LastKind:     "PreToolUse",
				LastEvent:    prior,
				WorkingSince: prior,
			},
		},
	}

	stderr := runHookWithStdin(r, "claude", "tool_start", "qm-abc", map[string]interface{}{
		"tool_name":  "Edit",
		"tool_input": map[string]interface{}{"file_path": "/tmp/foo.go"},
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if rec.updateCalls != 1 {
		t.Fatalf("updateCalls = %d, want 1", rec.updateCalls)
	}
	if rec.writeCalls != 1 {
		t.Fatalf("writeCalls = %d, want 1 for LastChatAt", rec.writeCalls)
	}
	if got := rec.lastState.Panes["agent"].LastChatAt; !got.Equal(r.Now()) {
		t.Fatalf("LastChatAt = %s, want %s", got, r.Now())
	}
	if len(rec.events) != 1 {
		t.Fatalf("events = %d, want 1", len(rec.events))
	}
}

func TestHookClaudePostToolUseDoesNotClobberActivity(t *testing.T) {
	r, rec := newTestRunner(t)
	// Seed an in-flight Edit then post.
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "claude", State: "working", Activity: "Edit: foo.go", Tool: "Edit", LastKind: "PreToolUse"},
		},
	}
	runHookWithStdin(r, "claude", "tool_end", "qm-abc", map[string]interface{}{"tool_name": "Edit"})
	pane := rec.lastState.Panes["agent"]
	if pane.Activity != "Edit: foo.go" {
		t.Errorf("PostToolUse clobbered activity: %q", pane.Activity)
	}
	if pane.Tool != "" {
		t.Errorf("PostToolUse did not clear Tool: %q", pane.Tool)
	}
	if pane.LastKind != "PostToolUse" {
		t.Errorf("PostToolUse did not update LastKind: %q", pane.LastKind)
	}
}

func TestHookClaudeToolFailureClosesToolAndPreventsBackdating(t *testing.T) {
	base := time.Date(2026, 10, 7, 13, 0, 0, 0, time.UTC)
	r, rec := newTestRunner(t)
	r.Now = func() time.Time { return base.Add(50 * time.Millisecond) }
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {
				Role: "agent", Agent: "claude", State: "working", Activity: "Read: file.go", Tool: "Read",
				ClaudePromptID: "failure-turn",
				ClaudeOpenChatActions: []state.ClaudeOpenChatAction{{
					ToolUseID: "read-failed", PromptID: "failure-turn", StartedAt: base,
				}, {
					ToolUseID: "other-tool", PromptID: "other-turn", StartedAt: base,
				}},
			},
		},
	}
	runHookWithStdin(r, "claude", "tool_end", "qm-abc", map[string]interface{}{
		"prompt_id": "failure-turn", "tool_use_id": "read-failed", "tool_name": "Read",
		"error": "Exit code 1", "is_interrupt": false,
	})
	if entries := chatEntries(rec.events[len(rec.events)-1]); len(entries) != 0 {
		t.Fatalf("failed tool end added chat entries: %#v", entries)
	}
	pane := rec.lastState.Panes["agent"]
	if pane.Tool != "" {
		t.Fatalf("tool = %q, want cleared", pane.Tool)
	}
	if len(pane.ClaudeOpenChatActions) != 1 || pane.ClaudeOpenChatActions[0].ToolUseID != "other-tool" {
		t.Fatalf("open actions = %#v, want only unrelated action left", pane.ClaudeOpenChatActions)
	}

	sayAt := base.Add(100 * time.Millisecond)
	r.Now = func() time.Time { return sayAt }
	runHookWithStdin(r, "claude", "say", "qm-abc", map[string]interface{}{
		"message_id": "failure-result", "prompt_id": "failure-turn", "index": 0,
		"final": true, "delta": "The read failed.",
	})
	entries := chatEntries(rec.events[len(rec.events)-1])
	if len(entries) != 1 {
		t.Fatalf("failure narration entries = %#v, want one", entries)
	}
	if got, ok := entries[0]["chat_timestamp"].(time.Time); ok && !got.Equal(sayAt) {
		t.Fatalf("failure narration timestamp = %s, want arrival time %s", got, sayAt)
	}
}

// TestHookClaudePostToolUseClearsStaleNotificationActivity simulates the
// production sequence: PreToolUse (working/"Edit: foo.go") → Notification
// (blocked/"Notification: …") → user grants permission → PostToolUse.
// The PreToolUse snippet is already lost (Notification overwrote it),
// so the pane must NOT keep showing "Notification: …" — clear it
// instead so the next PreToolUse / UserPromptSubmit can refill it.
func TestHookClaudePostToolUseClearsStaleNotificationActivity(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "claude", "tool_start", "qm-abc", map[string]interface{}{
		"tool_name":  "Edit",
		"tool_input": map[string]interface{}{"file_path": "/repo/foo.go"},
	})
	runHookWithStdin(r, "claude", "blocked", "qm-abc", map[string]interface{}{
		"message": "Permission needed: edit /repo/foo.go",
	})
	pane := rec.lastState.Panes["agent"]
	if !strings.HasPrefix(pane.Activity, "Notification: ") {
		t.Fatalf("precondition: Notification did not overwrite Activity, got %q", pane.Activity)
	}
	runHookWithStdin(r, "claude", "tool_end", "qm-abc", map[string]interface{}{"tool_name": "Edit"})
	pane = rec.lastState.Panes["agent"]
	if pane.Activity != "" {
		t.Errorf("PostToolUse left stale Notification snippet: %q", pane.Activity)
	}
	if pane.State != "working" {
		t.Errorf("PostToolUse should flip State back to working, got %q", pane.State)
	}
	if pane.LastKind != "PostToolUse" {
		t.Errorf("PostToolUse did not update LastKind: %q", pane.LastKind)
	}
}

func TestHookClaudeStopReadsTranscriptTail(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.transcriptTail = []byte(`{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"All done — let me know."}]}}` + "\n")
	runHookWithStdin(r, "claude", "done", "qm-abc", map[string]interface{}{
		"transcript_path": "/tmp/whatever.jsonl",
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "done" {
		t.Errorf("state: %q", pane.State)
	}
	if !strings.HasPrefix(pane.Activity, "All done") {
		t.Errorf("activity: %q", pane.Activity)
	}
	if len(rec.transcriptPaths) == 0 {
		t.Error("transcript_path was not consulted")
	}
}

// TestHookClaudeStopPrefersLastAssistantMessage covers the regression
// where Claude's Stop fires before the transcript flush completes and
// saidSnippet returns "". The hook must read the payload's
// last_assistant_message field (mirrors the Codex pattern) and skip
// the transcript tail entirely when the payload field is populated.
func TestHookClaudeStopPrefersLastAssistantMessage(t *testing.T) {
	r, rec := newTestRunner(t)
	// Set a transcript tail that would otherwise win — this assertion
	// proves the payload field takes precedence.
	rec.transcriptTail = []byte(`{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"transcript snippet"}]}}` + "\n")
	runHookWithStdin(r, "claude", "done", "qm-abc", map[string]interface{}{
		"transcript_path":        "/tmp/whatever.jsonl",
		"last_assistant_message": "Why do Finns make great secret agents?",
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "done" {
		t.Errorf("state: %q", pane.State)
	}
	if pane.Activity != "Why do Finns make great secret agents?" {
		t.Errorf("activity: %q, want 'Why do Finns make great secret agents?'", pane.Activity)
	}
}

// TestHookClaudeStopFallsBackToTranscriptTail asserts the transcript
// fallback still runs when the payload omits last_assistant_message.
func TestHookClaudeStopFallsBackToTranscriptTail(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.transcriptTail = []byte(`{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"from transcript"}]}}` + "\n")
	runHookWithStdin(r, "claude", "done", "qm-abc", map[string]interface{}{
		"transcript_path": "/tmp/whatever.jsonl",
	})
	pane := rec.lastState.Panes["agent"]
	if pane.Activity != "from transcript" {
		t.Errorf("activity: %q, want 'from transcript'", pane.Activity)
	}
	if len(rec.transcriptPaths) == 0 {
		t.Error("transcript_path was not consulted in fallback path")
	}
}

func TestHookClaudeStopWithMissingTranscriptStillSucceeds(t *testing.T) {
	r, rec := newTestRunner(t)
	// LoadTranscriptTail in newTestRunner returns rec.transcriptTail (nil by default).
	runHookWithStdin(r, "claude", "done", "qm-abc", map[string]interface{}{"transcript_path": "/nope.jsonl"})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "done" {
		t.Errorf("state: %q", pane.State)
	}
	if pane.Activity != "" {
		t.Errorf("activity should be empty when transcript missing: %q", pane.Activity)
	}
}

func TestHookClaudeSubagentSuppressesParentState(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "claude", State: "working", Activity: "Edit: foo.go", LastKind: "PreToolUse"},
		},
	}
	// Subagent Stop must not flip parent to done.
	runHookWithStdin(r, "claude", "done", "qm-abc", map[string]interface{}{
		"agent_id":        "task-42",
		"transcript_path": "/tmp/whatever.jsonl",
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "working" {
		t.Errorf("subagent should not flip parent State: got %q", pane.State)
	}
	if pane.Activity != "Edit: foo.go" {
		t.Errorf("subagent done should not clobber parent Activity: got %q", pane.Activity)
	}
}

func TestHookClaudeSubagentToolEventDoesNotFlipAlreadyWorkingParentState(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "claude", State: "working", Activity: "old", LastKind: "PreToolUse"},
		},
	}
	runHookWithStdin(r, "claude", "tool_start", "qm-abc", map[string]interface{}{
		"agent_id":   "task-99",
		"tool_name":  "Read",
		"tool_input": map[string]interface{}{"file_path": "/x/y.go"},
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "working" {
		t.Errorf("subagent tool_start on an already-working parent should not touch State: got %q", pane.State)
	}
	// Activity / Tool / LastKind still update so renderer can show what's happening.
	if pane.Activity != "Read: y.go" {
		t.Errorf("subagent activity not recorded: %q", pane.Activity)
	}
}

// TestHookClaudeSubagentToolEventRecoversParentStateFromIdle covers the
// Group C regression: once the parent has gone idle/done, a sub-agent's
// real tool activity must be able to flip the border back to working
// instead of leaving it stuck on the stale idle/done state.
func TestHookClaudeSubagentToolEventRecoversParentStateFromIdle(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "claude", State: "idle", Activity: "old", LastKind: "Stop"},
		},
	}
	runHookWithStdin(r, "claude", "tool_start", "qm-abc", map[string]interface{}{
		"agent_id":   "task-99",
		"tool_name":  "Read",
		"tool_input": map[string]interface{}{"file_path": "/x/y.go"},
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "working" {
		t.Errorf("subagent tool_start should recover parent State from idle to working: got %q", pane.State)
	}
	if pane.Activity != "Read: y.go" {
		t.Errorf("subagent activity not recorded: %q", pane.Activity)
	}
}

func TestHookClaudeSubagentStopDoesNotChangePane(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "claude", State: "working", Activity: "Edit: foo.go", Tool: "Edit", LastKind: "PreToolUse"},
		},
	}
	runHookWithStdin(r, "claude", "subagent_stop", "qm-abc", map[string]interface{}{
		"agent_id":   "task-42",
		"agent_type": "general-purpose",
		"result":     "Reviewed 12 files.\nDetails follow…",
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "working" {
		t.Errorf("subagent_stop should never change State, got %q", pane.State)
	}
	if pane.Activity != "Edit: foo.go" {
		t.Errorf("subagent_stop changed Activity: %q", pane.Activity)
	}
	if pane.Tool != "Edit" {
		t.Errorf("subagent_stop changed Tool: %q", pane.Tool)
	}
	if pane.LastKind != "SubagentStop" {
		t.Errorf("subagent_stop LastKind: %q", pane.LastKind)
	}
	event := rec.events[len(rec.events)-1]
	if event.AgentType != "general-purpose" {
		t.Errorf("subagent_stop agent_type = %q", event.AgentType)
	}
	if got := event.Fields["subagent_result"]; got != "Reviewed 12 files.\nDetails follow…" {
		t.Errorf("subagent_stop result field = %#v", got)
	}
}

func TestHookClaudeSubagentWakeLifecycle(t *testing.T) {
	type hookEvent struct {
		action  string
		payload map[string]interface{}
	}
	tests := []struct {
		name           string
		initial        state.PaneState
		events         []hookEvent
		wantAfter      []string
		wantState      string
		wantActivity   string
		wantEventState string
	}{
		{
			name:           "stopped parent returns to done after subagent stops",
			initial:        state.PaneState{Role: "agent", Agent: "claude", State: "working", Activity: "Parent thinking"},
			wantAfter:      []string{"done", "working", "done"},
			wantState:      "done",
			wantActivity:   "Parent reply",
			wantEventState: "done",
			events: []hookEvent{
				{action: "done", payload: map[string]interface{}{"last_assistant_message": "Parent reply"}},
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "a11a80f848bab30c9", "tool_name": "Bash", "tool_input": map[string]interface{}{"command": "git status --short | wc -l"}}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "a11a80f848bab30c9"}},
			},
		},
		{
			name:         "two waking subagents restore after both stop",
			initial:      state.PaneState{Role: "agent", Agent: "claude", State: "idle", Activity: "Parent reply"},
			wantAfter:    []string{"working", "working", "working", "idle"},
			wantState:    "idle",
			wantActivity: "Parent reply",
			events: []hookEvent{
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "task-1", "tool_name": "Read"}},
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "task-2", "tool_name": "Read"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "task-1"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "task-2"}},
			},
		},
		{
			name:         "parent prompt cancels the wake restore",
			initial:      state.PaneState{Role: "agent", Agent: "claude", State: "done", Activity: "Previous reply"},
			wantAfter:    []string{"working", "working", "working"},
			wantState:    "working",
			wantActivity: "Previous reply",
			events: []hookEvent{
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "task-1", "tool_name": "Read"}},
				{action: "working", payload: map[string]interface{}{"prompt": "continue"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "task-1"}},
			},
		},
		{
			name:         "subagent while parent is working stays suppressed",
			initial:      state.PaneState{Role: "agent", Agent: "claude", State: "working", Activity: "Parent tool"},
			wantAfter:    []string{"working", "working"},
			wantState:    "working",
			wantActivity: "Read: ",
			events: []hookEvent{
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "task-1", "tool_name": "Read"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "task-1"}},
			},
		},
	}

	base := time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC)
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes:     map[string]state.PaneState{"agent": tc.initial},
			}
			var tick int
			r.Now = func() time.Time {
				tick++
				return base.Add(time.Duration(tick) * time.Second)
			}

			for i, event := range tc.events {
				runHookWithStdin(r, "claude", event.action, "qm-abc", event.payload)
				if got := rec.lastState.Panes["agent"].State; got != tc.wantAfter[i] {
					t.Fatalf("after %s state = %q, want %q", event.action, got, tc.wantAfter[i])
				}
			}

			pane := rec.lastState.Panes["agent"]
			if pane.State != tc.wantState || pane.Activity != tc.wantActivity {
				t.Errorf("final pane state/activity = %q / %q, want %q / %q", pane.State, pane.Activity, tc.wantState, tc.wantActivity)
			}
			if pane.SubagentWake != nil {
				t.Errorf("wake state was not cleared: %+v", pane.SubagentWake)
			}
			if len(tc.events) > 0 {
				wantLastEvent := base.Add(time.Duration(len(tc.events)) * time.Second)
				if !pane.LastEvent.Equal(wantLastEvent) || pane.Seq != wantLastEvent.UnixNano() {
					t.Errorf("last event/seq = %v/%d, want %v/%d", pane.LastEvent, pane.Seq, wantLastEvent, wantLastEvent.UnixNano())
				}
				lastEvent := rec.events[len(rec.events)-1]
				if tc.wantEventState != "" && lastEvent.State != tc.wantEventState {
					t.Errorf("last event state = %q, want %q", lastEvent.State, tc.wantEventState)
				}
			}
		})
	}
}

func TestHookClaudeSubagentWakeIDsAreBounded(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "claude", State: "done", Activity: "Parent reply"},
		},
	}
	for i := 0; i < maxSubagentWakeIDs+2; i++ {
		runHookWithStdin(r, "claude", "tool_start", "qm-abc", map[string]interface{}{
			"agent_id":  fmt.Sprintf("task-%d", i),
			"tool_name": "Read",
		})
	}
	pane := rec.lastState.Panes["agent"]
	if pane.SubagentWake == nil || len(pane.SubagentWake.IDs) != maxSubagentWakeIDs {
		t.Fatalf("tracked wake ids = %v, want cap %d", pane.SubagentWake, maxSubagentWakeIDs)
	}
	for _, id := range slices.Clone(pane.SubagentWake.IDs) {
		runHookWithStdin(r, "claude", "subagent_stop", "qm-abc", map[string]interface{}{"agent_id": id})
	}
	if got := rec.lastState.Panes["agent"].State; got != "done" {
		t.Errorf("state after tracked agents stop = %q, want done", got)
	}
}

func TestHookCodexSubagentWakeLifecycle(t *testing.T) {
	type hookEvent struct {
		action  string
		payload map[string]interface{}
	}
	tests := []struct {
		name         string
		initial      state.PaneState
		events       []hookEvent
		wantAfter    []string
		wantState    string
		wantActivity string
	}{
		{
			name:         "stopped parent returns to done after subagent stops",
			initial:      state.PaneState{Role: "agent", Agent: "codex", State: "working", Activity: "Parent thinking"},
			wantAfter:    []string{"done", "working", "done"},
			wantState:    "done",
			wantActivity: "Parent reply",
			events: []hookEvent{
				{action: "done", payload: map[string]interface{}{"last_assistant_message": "Parent reply"}},
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "child-1", "tool_name": "Read"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "child-1"}},
			},
		},
		{
			name:         "two waking subagents restore after both stop",
			initial:      state.PaneState{Role: "agent", Agent: "codex", State: "idle", Activity: "Parent reply"},
			wantAfter:    []string{"working", "working", "working", "idle"},
			wantState:    "idle",
			wantActivity: "Parent reply",
			events: []hookEvent{
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "task-1", "tool_name": "Read"}},
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "task-2", "tool_name": "Read"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "task-1"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "task-2"}},
			},
		},
		{
			name:         "parent prompt cancels the wake restore",
			initial:      state.PaneState{Role: "agent", Agent: "codex", State: "done", Activity: "Previous reply"},
			wantAfter:    []string{"working", "working", "working"},
			wantState:    "working",
			wantActivity: "Previous reply",
			events: []hookEvent{
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "task-1", "tool_name": "Read"}},
				{action: "working", payload: map[string]interface{}{"prompt": "continue"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "task-1"}},
			},
		},
		{
			name:         "subagent while parent is working stays suppressed",
			initial:      state.PaneState{Role: "agent", Agent: "codex", State: "working", Activity: "Parent tool"},
			wantAfter:    []string{"working", "working"},
			wantState:    "working",
			wantActivity: "Read: ",
			events: []hookEvent{
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "task-1", "tool_name": "Read"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "task-1"}},
			},
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes:     map[string]state.PaneState{"agent": tc.initial},
			}

			for i, event := range tc.events {
				runHookWithStdin(r, "codex", event.action, "qm-abc", event.payload)
				if got := rec.lastState.Panes["agent"].State; got != tc.wantAfter[i] {
					t.Fatalf("after %s state = %q, want %q", event.action, got, tc.wantAfter[i])
				}
			}

			pane := rec.lastState.Panes["agent"]
			if pane.State != tc.wantState || pane.Activity != tc.wantActivity {
				t.Errorf("final pane state/activity = %q / %q, want %q / %q", pane.State, pane.Activity, tc.wantState, tc.wantActivity)
			}
			if pane.SubagentWake != nil {
				t.Errorf("wake state was not cleared: %+v", pane.SubagentWake)
			}
		})
	}
}

func TestHookClaudeAskUserQuestionShowsQuestionSnippet(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "claude", "tool_start", "qm-abc", map[string]interface{}{
		"tool_name": "AskUserQuestion",
		"tool_input": map[string]interface{}{
			"questions": []interface{}{
				map[string]interface{}{
					"question": "What is your favorite color?",
					"header":   "Color",
				},
			},
		},
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "blocked" {
		t.Errorf("state: %q, want blocked", pane.State)
	}
	if pane.Activity != "Question: What is your favorite color?" {
		t.Errorf("activity: %q", pane.Activity)
	}
	if pane.Tool != "AskUserQuestion" {
		t.Errorf("tool: %q", pane.Tool)
	}
}

func TestHookClaudeAskUserQuestionNotificationPreservesQuestionActivity(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "claude", State: "blocked", Activity: "Question: What is your favorite color?", Tool: "AskUserQuestion", LastKind: "PreToolUse"},
		},
	}
	runHookWithStdin(r, "claude", "blocked", "qm-abc", map[string]interface{}{
		"message": "Claude needs your permission",
	})
	pane := rec.lastState.Panes["agent"]
	if pane.Activity != "Question: What is your favorite color?" {
		t.Errorf("Notification clobbered Question activity: %q", pane.Activity)
	}
	if pane.State != "blocked" {
		t.Errorf("state: %q, want blocked", pane.State)
	}
}

func TestHookClaudeBlocked(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "claude", "blocked", "qm-abc", map[string]interface{}{
		"message": "Permission needed: edit /etc/hosts",
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "blocked" {
		t.Errorf("state: %q", pane.State)
	}
	if !strings.HasPrefix(pane.Activity, "Notification: Permission needed") {
		t.Errorf("activity: %q", pane.Activity)
	}
}

// TestStopReadsAssistantBeyond4KB enforces that the Stop tail is large
// enough to find an assistant message that sits past the original 4 KiB
// limit. Real Claude transcripts append many post-message metadata
// records, so the assistant message can land tens of KiB before EOF.
func TestStopReadsAssistantBeyond4KB(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "transcript.jsonl")
	f, err := os.Create(path)
	if err != nil {
		t.Fatalf("create transcript: %v", err)
	}
	// Assistant message first, then ~30 KiB of trailing metadata
	// records — total payload sits between the old 4 KiB tail and the
	// new 64 KiB tail.
	assistantLine := `{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"All done — let me know."}]}}` + "\n"
	if _, err := f.WriteString(assistantLine); err != nil {
		t.Fatalf("write assistant: %v", err)
	}
	metaLine := `{"type":"system","kind":"attachment","payload":"` + strings.Repeat("x", 300) + `"}` + "\n"
	for i := 0; i < 100; i++ { // ~30 KiB of trailing metadata
		if _, err := f.WriteString(metaLine); err != nil {
			t.Fatalf("write meta: %v", err)
		}
	}
	if err := f.Close(); err != nil {
		t.Fatalf("close: %v", err)
	}

	root := setTestStateRoot(t)
	seedHookSession(t, root, "qm-tail")
	r := defaultHookRunner()
	r.Now = func() time.Time { return time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC) }

	payload, _ := json.Marshal(map[string]interface{}{"transcript_path": path})
	var buf bytes.Buffer
	runHook(r, hookOptions{agent: "claude", action: "done", session: "qm-tail", stdin: payload}, &buf)
	if s := buf.String(); s != "" {
		t.Errorf("stderr: %q", s)
	}

	ss, err := state.LoadSessionState("qm-tail")
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	pane := ss.Panes["agent"]
	if pane.State != "done" {
		t.Errorf("state: %q", pane.State)
	}
	if !strings.HasPrefix(pane.Activity, "All done") {
		t.Errorf("activity: %q (assistant message not extracted from 64 KiB tail)", pane.Activity)
	}
}

// TestNotificationIdleDoesNotFlipState reproduces the false-positive
// flow from production logs: Stop fires (state=done), then ~60s later
// Claude fires Notification with "Claude is waiting for your input" —
// the agent is idle, not blocked. State must stay done.
func TestNotificationIdleDoesNotFlipState(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "claude", State: "done", Activity: "All done.", LastKind: "Stop"},
		},
	}
	runHookWithStdin(r, "claude", "blocked", "qm-abc", map[string]interface{}{
		"message": "Claude is waiting for your input",
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "done" {
		t.Errorf("idle-waiting Notification should not flip State, got %q", pane.State)
	}
	if pane.Activity != "All done." {
		t.Errorf("idle-waiting Notification should not clobber Activity, got %q", pane.Activity)
	}
	if pane.LastKind != "Notification" {
		t.Errorf("LastKind should record the Notification arrived, got %q", pane.LastKind)
	}
}

// TestNotificationGenuineFlipsBlocked confirms permission/approval
// Notifications still produce state=blocked.
func TestNotificationGenuineFlipsBlocked(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "claude", "blocked", "qm-abc", map[string]interface{}{
		"message": "Permission required for X",
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "blocked" {
		t.Errorf("genuine Notification should flip blocked, got %q", pane.State)
	}
	if !strings.HasPrefix(pane.Activity, "Notification: Permission required") {
		t.Errorf("activity: %q", pane.Activity)
	}
	if pane.LastKind != "Notification" {
		t.Errorf("LastKind: %q", pane.LastKind)
	}
}

func TestHookClaudeUnknownActionWarnsButDoesNotPanic(t *testing.T) {
	r, rec := newTestRunner(t)
	stderr := runHookWithStdin(r, "claude", "no-such-action", "qm-abc", nil)
	if !strings.Contains(stderr, "unknown action") {
		t.Errorf("want unknown-action warning, got %q", stderr)
	}
	if rec.updateCalls != 0 {
		t.Error("unknown action should not write state")
	}
}

func TestHookClaudeTolerantPayload(t *testing.T) {
	r, _ := newTestRunner(t)
	// Garbage stdin: a non-JSON byte stream. The hook must still record
	// the event without panicking.
	opts := hookOptions{agent: "claude", action: "tool_start", session: "qm-abc", stdin: []byte("not json at all")}
	var buf bytes.Buffer
	runHook(r, opts, &buf)
	// Either silently tolerated or warning emitted — both acceptable.
	// What's NOT acceptable is a panic, which would fail the test
	// outright via recover-less crash.
}

func TestHookClaudeCapturesSessionIDInManifest(t *testing.T) {
	t.Setenv("CLAUDE_SESSION_ID", "")
	root := setTestStateRoot(t)
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	if err := store.Create(state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-abc"}); err != nil {
		t.Fatalf("create manifest: %v", err)
	}

	r := defaultHookRunner()
	r.Now = func() time.Time { return time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC) }
	r.LoadTranscriptTail = func(string) ([]byte, error) { return nil, nil }
	r.TmuxClient = &tmuxEnvStub{}
	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}

	m, err := store.Read("qm-abc")
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	if got := m.ExtraString("claude_session_id"); got != "claude-session-1" {
		t.Fatalf("claude_session_id: got %q, want %q", got, "claude-session-1")
	}
}

func TestHookClaudeSessionIDMatchesExistingSkipsManifestWrite(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "claude-session-1")
	store := newManifestStoreStub("qm-abc", map[string]string{"claude_session_id": "claude-session-1"})
	store.manifest.Agents = []state.AgentManifest{{
		Name: "claude", Role: "agent", CLI: "claude", ResumeID: "claude-session-1", Window: tmux.WindowWorkspace,
	}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	stderr := runHookWithStdin(r, "claude", "working", "qm-abc", map[string]interface{}{
		"prompt":     "continue",
		"session_id": "claude-session-1",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if store.readCalls != 2 {
		t.Fatalf("manifest reads: got %d, want 2", store.readCalls)
	}
	if store.updateCalls != 0 {
		t.Fatalf("manifest update should be skipped when unchanged, got %d updates", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 0 {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestHookClaudeSessionIDDifferentUpdatesManifest(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	store := newManifestStoreStub("qm-abc", map[string]string{"claude_session_id": "old-session"})
	r.Store = store
	r.TmuxClient = &tmuxEnvStub{}

	stderr := runHookWithStdin(r, "claude", "tool_start", "qm-abc", map[string]interface{}{
		"tool_name":  "Read",
		"tool_input": map[string]interface{}{"file_path": "/tmp/file.go"},
		"session_id": "new-session",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want 1", store.updateCalls)
	}
	if got := store.manifest.ExtraString("claude_session_id"); got != "new-session" {
		t.Fatalf("claude_session_id: got %q, want %q", got, "new-session")
	}
}

func TestHookClaudeNoSessionIDLeavesManifestUntouched(t *testing.T) {
	r, _ := newTestRunner(t)
	store := newManifestStoreStub("qm-abc", nil)
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", nil)
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if store.readCalls != 1 || store.updateCalls != 0 {
		t.Fatalf("manifest should only be read for the session check, reads=%d updates=%d", store.readCalls, store.updateCalls)
	}
	if len(tmuxEnv.calls) != 0 {
		t.Fatalf("tmux env should be untouched, got %+v", tmuxEnv.calls)
	}
}

func TestHookClaudeManifestWriteFailureStillCompletes(t *testing.T) {
	r, rec := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	store := newManifestStoreStub("qm-abc", nil)
	store.updateErr = errors.New("disk full")
	r.Store = store
	r.TmuxClient = &tmuxEnvStub{}

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if !strings.Contains(stderr, "update manifest") {
		t.Fatalf("expected manifest update warning, got %q", stderr)
	}
	if len(rec.events) != 1 {
		t.Fatalf("event log writes: got %d, want 1", len(rec.events))
	}
	if rec.lastState == nil || rec.lastState.Panes["agent"].State != "starting" {
		t.Fatalf("state update did not complete: %+v", rec.lastState)
	}
}

func TestHookClaudeTmuxEnvFailureStillCompletes(t *testing.T) {
	r, rec := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	store := newManifestStoreStub("qm-abc", nil)
	r.Store = store
	r.TmuxClient = &tmuxEnvStub{err: errors.New("tmux unavailable")}

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if !strings.Contains(stderr, "set tmux env") {
		t.Fatalf("expected tmux env warning, got %q", stderr)
	}
	if len(rec.events) != 1 {
		t.Fatalf("event log writes: got %d, want 1", len(rec.events))
	}
	if rec.lastState == nil || rec.lastState.Panes["agent"].State != "starting" {
		t.Fatalf("state update did not complete: %+v", rec.lastState)
	}
}

func TestCaptureResumeIDFirstEventWritesManifestAndTmuxEnv(t *testing.T) {
	t.Setenv("CLAUDE_SESSION_ID", "")
	store := newManifestStoreStub("qm-abc", nil)
	tmuxEnv := &tmuxEnvStub{}
	r := &HookRunner{Store: store, TmuxClient: tmuxEnv}

	var stderr bytes.Buffer
	captureResumeID(context.Background(), r, &stderr, "qm-abc", "claude_session_id", "CLAUDE_SESSION_ID", "claude-session-1", "claude")

	if stderr.String() != "" {
		t.Fatalf("stderr: %q", stderr.String())
	}
	if store.readCalls != 1 {
		t.Fatalf("manifest reads: got %d, want 1", store.readCalls)
	}
	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want 1", store.updateCalls)
	}
	if got := store.manifest.ExtraString("claude_session_id"); got != "claude-session-1" {
		t.Fatalf("claude_session_id: got %q, want %q", got, "claude-session-1")
	}
	if len(tmuxEnv.calls) != 1 || tmuxEnv.calls[0] != (tmuxEnvCall{session: "qm-abc", key: "CLAUDE_SESSION_ID", value: "claude-session-1"}) {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestCaptureResumeIDCurrentEnvPersistsMissingManifestAndSkipsTmuxEnv(t *testing.T) {
	t.Setenv("CLAUDE_SESSION_ID", "claude-session-1")
	store := newManifestStoreStub("qm-abc", nil)
	tmuxEnv := &tmuxEnvStub{}
	r := &HookRunner{Store: store, TmuxClient: tmuxEnv}

	var stderr bytes.Buffer
	captureResumeID(context.Background(), r, &stderr, "qm-abc", "claude_session_id", "CLAUDE_SESSION_ID", "claude-session-1", "claude")

	if stderr.String() != "" {
		t.Fatalf("stderr: %q", stderr.String())
	}
	if store.readCalls != 1 {
		t.Fatalf("manifest reads: got %d, want 1", store.readCalls)
	}
	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want 1", store.updateCalls)
	}
	if got := store.manifest.ExtraString("claude_session_id"); got != "claude-session-1" {
		t.Fatalf("claude_session_id: got %q, want %q", got, "claude-session-1")
	}
	if len(tmuxEnv.calls) != 0 {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestCaptureResumeIDPersistedManifestSkipsSecondTmuxEnv(t *testing.T) {
	t.Setenv("CLAUDE_SESSION_ID", "")
	store := newManifestStoreStub("qm-abc", nil)
	tmuxEnv := &tmuxEnvStub{}
	r := &HookRunner{Store: store, TmuxClient: tmuxEnv}

	var stderr bytes.Buffer
	captureResumeID(context.Background(), r, &stderr, "qm-abc", "claude_session_id", "CLAUDE_SESSION_ID", "claude-session-1", "claude")
	captureResumeID(context.Background(), r, &stderr, "qm-abc", "claude_session_id", "CLAUDE_SESSION_ID", "claude-session-1", "claude")

	if stderr.String() != "" {
		t.Fatalf("stderr: %q", stderr.String())
	}
	if store.readCalls != 2 {
		t.Fatalf("manifest reads: got %d, want 2", store.readCalls)
	}
	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want 1", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 1 {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestHookClaudeSessionStartAdoptsAgentlessManifestAndTagsPane(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	t.Setenv("TMUX_PANE", "%7")
	store := newManifestStoreStub("qm-abc", nil)
	store.manifest.Cwd = "/old"
	adoptedCwd := t.TempDir()
	t.Chdir(adoptedCwd)
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	payload := map[string]interface{}{"session_id": "claude-session-1"}
	if stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", payload); stderr != "" {
		t.Fatalf("first stderr: %q", stderr)
	}
	if stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", payload); stderr != "" {
		t.Fatalf("second stderr: %q", stderr)
	}

	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want 1", store.updateCalls)
	}
	if len(store.manifest.Agents) != 1 {
		t.Fatalf("agents = %+v, want one adopted agent", store.manifest.Agents)
	}
	agent := store.manifest.Agents[0]
	if agent.Name != "claude" || agent.Role != "agent" || agent.CLI != "claude" ||
		agent.ResumeID != "claude-session-1" || agent.Window != tmux.WindowWorkspace {
		t.Fatalf("adopted agent = %+v", agent)
	}
	if got := store.manifest.ExtraString("claude_session_id"); got != "claude-session-1" {
		t.Fatalf("claude_session_id: got %q, want claude-session-1", got)
	}
	if store.manifest.Cwd != adoptedCwd {
		t.Fatalf("adopted cwd = %q, want %q", store.manifest.Cwd, adoptedCwd)
	}
	if got := store.manifest.ExtraString("adopted_pane"); got != "%7" {
		t.Fatalf("adopted_pane: got %q, want %%7", got)
	}
	if len(tmuxEnv.paneOptionCalls) != 1 || tmuxEnv.paneOptionCalls[0] != (tmuxPaneOptionCall{target: "%7", key: tmux.PaneRoleOption, value: tmux.RoleAgent}) {
		t.Fatalf("pane option calls: %+v", tmuxEnv.paneOptionCalls)
	}
	if len(tmuxEnv.calls) != 1 || tmuxEnv.calls[0] != (tmuxEnvCall{session: "qm-abc", key: "CLAUDE_SESSION_ID", value: "claude-session-1"}) {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestHookClaudeAdoptsAgentlessManifestWithoutPaneTagOutsideTmux(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	t.Setenv("TMUX_PANE", "")
	store := newManifestStoreStub("qm-abc", nil)
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if len(store.manifest.Agents) != 1 || store.manifest.Agents[0].Name != "claude" {
		t.Fatalf("agents = %+v, want adopted claude", store.manifest.Agents)
	}
	if !manifestHasExtra(store.manifest, "adopted_pane") || store.manifest.ExtraString("adopted_pane") != "" {
		t.Fatalf("adopted_pane should be recorded empty outside tmux, extras=%+v", store.manifest.Extra)
	}
	if len(tmuxEnv.paneOptionCalls) != 0 {
		t.Fatalf("pane option calls: %+v", tmuxEnv.paneOptionCalls)
	}
}

func TestHookClaudeLeavesPersistedAgentManifestUntouched(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	t.Setenv("TMUX_PANE", "%7")
	store := newManifestStoreStub("qm-abc", map[string]string{"claude_session_id": "claude-session-1"})
	store.manifest.Cwd = "/old"
	store.manifest.Agents = []state.AgentManifest{{
		Name: "claude", Role: "agent", CLI: "claude", ResumeID: "claude-session-1", Window: tmux.WindowWorkspace,
	}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv
	before, err := json.Marshal(store.manifest)
	if err != nil {
		t.Fatalf("marshal before: %v", err)
	}

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	after, err := json.Marshal(store.manifest)
	if err != nil {
		t.Fatalf("marshal after: %v", err)
	}
	if !bytes.Equal(after, before) {
		t.Fatalf("manifest changed\nbefore: %s\nafter:  %s", before, after)
	}
	if store.updateCalls != 0 {
		t.Fatalf("manifest updates: got %d, want 0", store.updateCalls)
	}
	if len(tmuxEnv.paneOptionCalls) != 0 {
		t.Fatalf("pane option calls: %+v", tmuxEnv.paneOptionCalls)
	}
}

func TestHookClaudeExistingAgentDoesNotRehomeCwd(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	store := newManifestStoreStub("qm-abc", map[string]string{"claude_session_id": "old-session"})
	store.manifest.Cwd = "/old"
	store.manifest.Agents = []state.AgentManifest{{
		Name: "claude", Role: "agent", CLI: "claude", ResumeID: "old-session", Window: tmux.WindowWorkspace,
	}}
	adoptedCwd := t.TempDir()
	t.Chdir(adoptedCwd)
	r.Store = store
	r.TmuxClient = &tmuxEnvStub{}

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{
		"session_id": "new-session",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if store.manifest.Cwd != "/old" {
		t.Fatalf("existing agent cwd = %q, want /old", store.manifest.Cwd)
	}
	if got := store.manifest.ExtraString("claude_session_id"); got != "new-session" {
		t.Fatalf("claude_session_id: got %q, want new-session", got)
	}
}

func TestHookClaudeLeavesDifferentAgentManifestUntouched(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	t.Setenv("TMUX_PANE", "%7")
	store := newManifestStoreStub("qm-abc", nil)
	store.manifest.Agents = []state.AgentManifest{{
		Name: "codex", Role: "agent", CLI: "codex", ResumeID: "codex-thread-1", Window: tmux.WindowWorkspace,
	}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv
	before, err := json.Marshal(store.manifest)
	if err != nil {
		t.Fatalf("marshal before: %v", err)
	}

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	after, err := json.Marshal(store.manifest)
	if err != nil {
		t.Fatalf("marshal after: %v", err)
	}
	if !bytes.Equal(after, before) {
		t.Fatalf("manifest changed\nbefore: %s\nafter:  %s", before, after)
	}
	if store.updateCalls != 0 {
		t.Fatalf("manifest updates: got %d, want 0", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 0 || len(tmuxEnv.paneOptionCalls) != 0 {
		t.Fatalf("tmux calls: env=%+v pane=%+v", tmuxEnv.calls, tmuxEnv.paneOptionCalls)
	}
}

func TestHookAdoptedSessionSamePaneSuccession(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	t.Setenv("TMUX_PANE", "%7")
	store := newManifestStoreStub("qm-abc", map[string]string{
		"adopted_pane":    "%7",
		"codex_thread_id": "codex-thread-1",
	})
	store.manifest.Cwd = "/old"
	store.manifest.Agents = []state.AgentManifest{{
		Name: "codex", Role: "agent", CLI: "codex", ResumeID: "codex-thread-1", Window: tmux.WindowWorkspace,
	}}
	newCwd := t.TempDir()
	t.Chdir(newCwd)
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}

	if len(store.manifest.Agents) != 1 {
		t.Fatalf("agents = %+v, want one successor", store.manifest.Agents)
	}
	agent := store.manifest.Agents[0]
	if agent.Name != "claude" || agent.Role != "agent" || agent.CLI != "claude" ||
		agent.ResumeID != "claude-session-1" || agent.Window != tmux.WindowWorkspace {
		t.Fatalf("successor agent = %+v", agent)
	}
	if store.manifest.Cwd != newCwd {
		t.Fatalf("cwd = %q, want %q", store.manifest.Cwd, newCwd)
	}
	if got := store.manifest.ExtraString("adopted_pane"); got != "%7" {
		t.Fatalf("adopted_pane: got %q, want %%7", got)
	}
	if got := store.manifest.ExtraString("claude_session_id"); got != "claude-session-1" {
		t.Fatalf("claude_session_id: got %q, want claude-session-1", got)
	}
	if got := store.manifest.ExtraString("title_provisional"); got != "1" {
		t.Fatalf("title_provisional: got %q, want 1", got)
	}
	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want 1", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 1 || tmuxEnv.calls[0] != (tmuxEnvCall{session: "qm-abc", key: "CLAUDE_SESSION_ID", value: "claude-session-1"}) {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestHookAdoptedSessionDifferentPaneDoesNotSucceed(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	t.Setenv("TMUX_PANE", "%8")
	store := newManifestStoreStub("qm-abc", map[string]string{"adopted_pane": "%7"})
	store.manifest.Cwd = "/old"
	store.manifest.Agents = []state.AgentManifest{{
		Name: "codex", Role: "agent", CLI: "codex", ResumeID: "codex-thread-1", Window: tmux.WindowWorkspace,
	}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv
	before, err := json.Marshal(store.manifest)
	if err != nil {
		t.Fatalf("marshal before: %v", err)
	}

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	after, err := json.Marshal(store.manifest)
	if err != nil {
		t.Fatalf("marshal after: %v", err)
	}
	if !bytes.Equal(after, before) {
		t.Fatalf("manifest changed\nbefore: %s\nafter:  %s", before, after)
	}
	if store.updateCalls != 0 {
		t.Fatalf("manifest updates: got %d, want 0", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 0 || len(tmuxEnv.paneOptionCalls) != 0 {
		t.Fatalf("tmux calls: env=%+v pane=%+v", tmuxEnv.calls, tmuxEnv.paneOptionCalls)
	}
}

func TestHookSpawnedSessionSamePaneForeignAgentDoesNotSucceed(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	t.Setenv("TMUX_PANE", "%7")
	store := newManifestStoreStub("qm-abc", nil)
	store.manifest.Cwd = "/old"
	store.manifest.Agents = []state.AgentManifest{{
		Name: "codex", Role: "agent", CLI: "codex", ResumeID: "codex-thread-1", Window: tmux.WindowWorkspace,
	}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv
	before, err := json.Marshal(store.manifest)
	if err != nil {
		t.Fatalf("marshal before: %v", err)
	}

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	after, err := json.Marshal(store.manifest)
	if err != nil {
		t.Fatalf("marshal after: %v", err)
	}
	if !bytes.Equal(after, before) {
		t.Fatalf("manifest changed\nbefore: %s\nafter:  %s", before, after)
	}
	if store.updateCalls != 0 {
		t.Fatalf("manifest updates: got %d, want 0", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 0 || len(tmuxEnv.paneOptionCalls) != 0 {
		t.Fatalf("tmux calls: env=%+v pane=%+v", tmuxEnv.calls, tmuxEnv.paneOptionCalls)
	}
}

func TestHookAdoptedSessionSuccessorSecondEventSkipsManifestWork(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	t.Setenv("TMUX_PANE", "%7")
	store := newManifestStoreStub("qm-abc", map[string]string{"adopted_pane": "%7"})
	store.manifest.Agents = []state.AgentManifest{{
		Name: "codex", Role: "agent", CLI: "codex", ResumeID: "codex-thread-1", Window: tmux.WindowWorkspace,
	}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv
	payload := map[string]interface{}{"session_id": "claude-session-1"}

	if stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", payload); stderr != "" {
		t.Fatalf("first stderr: %q", stderr)
	}
	if stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", payload); stderr != "" {
		t.Fatalf("second stderr: %q", stderr)
	}

	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want one succession update", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 1 {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestHookClaudeSessionEndPreservesLockedTitle(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("TMUX_PANE", "%7")
	store := newManifestStoreStub("qm-abc", map[string]string{"adopted_pane": "%7", "title_locked": "1"})
	store.manifest.Title = "Old title"
	store.manifest.WindowName = "party (Old title)"
	store.manifest.Agents = []state.AgentManifest{{
		Name: "claude", Role: "agent", CLI: "claude", ResumeID: "claude-session-1", Window: tmux.WindowWorkspace,
	}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	stderr := runHookWithStdin(r, "claude", "stopped", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if len(store.manifest.Agents) != 0 {
		t.Fatalf("agents = %+v, want cleared", store.manifest.Agents)
	}
	if manifestHasExtra(store.manifest, "adopted_pane") {
		t.Fatalf("adopted_pane should be cleared, extras=%+v", store.manifest.Extra)
	}
	if store.manifest.Title != "Old title" {
		t.Fatalf("title = %q, want Old title", store.manifest.Title)
	}
	if store.manifest.WindowName != "" {
		t.Fatalf("window_name = %q, want blank", store.manifest.WindowName)
	}
	if got := store.manifest.ExtraString("title_provisional"); got != "" {
		t.Fatalf("title_provisional: got %q, want cleared", got)
	}
	if got := store.manifest.ExtraString("title_locked"); got != "1" {
		t.Fatalf("title_locked: got %q, want 1", got)
	}
	// One read asks whether a jump to the TUI is stopping the harness, then the
	// adopted-agent cleanup's two.
	if store.readCalls != 3 {
		t.Fatalf("manifest reads: got %d, want 3", store.readCalls)
	}
	if len(tmuxEnv.paneOptionCalls) != 1 || tmuxEnv.paneOptionCalls[0] != (tmuxPaneOptionCall{target: "%7", key: tmux.PaneRoleOption, value: tmux.RoleShell}) {
		t.Fatalf("pane option calls: %+v", tmuxEnv.paneOptionCalls)
	}
	if len(tmuxEnv.paneTitleCalls) != 1 || tmuxEnv.paneTitleCalls[0] != (tmuxRenameCall{target: "%7", name: ""}) {
		t.Fatalf("managed title was not cleared: %+v", tmuxEnv.paneTitleCalls)
	}
	if len(tmuxEnv.renameCalls) != 0 {
		t.Fatalf("rename calls: %+v", tmuxEnv.renameCalls)
	}
}

func TestHookClaudeSessionEndDoesNotClearSpawnedAgent(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("TMUX_PANE", "%7")
	store := newManifestStoreStub("qm-abc", nil)
	store.manifest.Title = "Old title"
	store.manifest.WindowName = "party (Old title)"
	store.manifest.Agents = []state.AgentManifest{{
		Name: "claude", Role: "agent", CLI: "claude", ResumeID: "claude-session-1", Window: tmux.WindowWorkspace,
	}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	stderr := runHookWithStdin(r, "claude", "stopped", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if len(store.manifest.Agents) != 1 || store.manifest.Agents[0].Name != "claude" {
		t.Fatalf("agents = %+v, want untouched claude", store.manifest.Agents)
	}
	if store.updateCalls != 0 {
		t.Fatalf("manifest updates: got %d, want 0", store.updateCalls)
	}
	if store.manifest.Title != "Old title" || store.manifest.WindowName != "party (Old title)" {
		t.Fatalf("title/window changed: title=%q window=%q", store.manifest.Title, store.manifest.WindowName)
	}
	if len(tmuxEnv.paneOptionCalls) != 0 || len(tmuxEnv.renameCalls) != 0 {
		t.Fatalf("tmux calls: pane=%+v rename=%+v", tmuxEnv.paneOptionCalls, tmuxEnv.renameCalls)
	}
}

func TestHookPiStyleSessionShutdownClearsAdoptedAgent(t *testing.T) {
	for _, agentName := range []string{"pi"} {
		t.Run(agentName, func(t *testing.T) {
			r, _ := newTestRunner(t)
			t.Setenv("TMUX_PANE", "%7")
			store := newManifestStoreStub("qm-abc", map[string]string{"adopted_pane": "%7"})
			store.manifest.Title = "Old title"
			store.manifest.WindowName = "party (Old title)"
			store.manifest.Agents = []state.AgentManifest{{
				Name: agentName, Role: "agent", CLI: agentName, ResumeID: agentName + "-session-1", Window: tmux.WindowWorkspace,
			}}
			tmuxEnv := &tmuxEnvStub{}
			r.Store = store
			r.TmuxClient = tmuxEnv

			stderr := runHookWithStdin(r, agentName, "session_shutdown", "qm-abc", nil)
			if stderr != "" {
				t.Fatalf("stderr: %q", stderr)
			}
			if len(store.manifest.Agents) != 0 {
				t.Fatalf("agents = %+v, want cleared", store.manifest.Agents)
			}
			if manifestHasExtra(store.manifest, "adopted_pane") {
				t.Fatalf("adopted_pane should be cleared, extras=%+v", store.manifest.Extra)
			}
			if store.manifest.Title != "Shell" || store.manifest.WindowName != "" {
				t.Fatalf("title/window = %q/%q, want Shell/blank", store.manifest.Title, store.manifest.WindowName)
			}
			if got := store.manifest.ExtraString("title_provisional"); got != "1" {
				t.Fatalf("title_provisional: got %q, want 1", got)
			}
			if len(tmuxEnv.paneOptionCalls) != 1 || tmuxEnv.paneOptionCalls[0] != (tmuxPaneOptionCall{target: "%7", key: tmux.PaneRoleOption, value: tmux.RoleShell}) {
				t.Fatalf("pane option calls: %+v", tmuxEnv.paneOptionCalls)
			}
			if len(tmuxEnv.renameCalls) != 0 {
				t.Fatalf("rename calls: %+v", tmuxEnv.renameCalls)
			}
		})
	}
}

func TestHookCodexCapturesThreadIDInManifest(t *testing.T) {
	t.Setenv("CODEX_THREAD_ID", "codex-thread-1")
	root := setTestStateRoot(t)
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	if err := store.Create(state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-abc"}); err != nil {
		t.Fatalf("create manifest: %v", err)
	}

	r := defaultHookRunner()
	r.Now = func() time.Time { return time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC) }
	r.LoadTranscriptTail = func(string) ([]byte, error) { return nil, nil }
	r.TmuxClient = &tmuxEnvStub{}
	stderr := runHookWithStdin(r, "codex", "starting", "qm-abc", nil)
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}

	m, err := store.Read("qm-abc")
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	if got := m.ExtraString("codex_thread_id"); got != "codex-thread-1" {
		t.Fatalf("codex_thread_id: got %q, want %q", got, "codex-thread-1")
	}
}

func TestHookCodexAdoptsAgentlessManifestFromThreadID(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CODEX_THREAD_ID", "")
	t.Setenv("TMUX_PANE", "%8")
	store := newManifestStoreStub("qm-abc", nil)
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	resumeID := "019e7173-dce6-7951-a780-ec5331cd9ca9"
	stderr := runHookWithStdin(r, "codex", "starting", "qm-abc", map[string]interface{}{
		"thread_id": resumeID,
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if len(store.manifest.Agents) != 1 {
		t.Fatalf("agents = %+v, want one adopted agent", store.manifest.Agents)
	}
	agent := store.manifest.Agents[0]
	if agent.Name != "codex" || agent.Role != "agent" || agent.CLI != "codex" ||
		agent.ResumeID != resumeID || agent.Window != tmux.WindowWorkspace {
		t.Fatalf("adopted agent = %+v", agent)
	}
	if got := store.manifest.ExtraString("codex_thread_id"); got != resumeID {
		t.Fatalf("codex_thread_id: got %q, want %q", got, resumeID)
	}
	if len(tmuxEnv.paneOptionCalls) != 1 || tmuxEnv.paneOptionCalls[0] != (tmuxPaneOptionCall{target: "%8", key: tmux.PaneRoleOption, value: tmux.RoleAgent}) {
		t.Fatalf("pane option calls: %+v", tmuxEnv.paneOptionCalls)
	}
}

func TestHookCodexCapturesThreadIDFromPayloadSessionID(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CODEX_THREAD_ID", "")
	store := newManifestStoreStub("qm-abc", nil)
	store.manifest.Agents = []state.AgentManifest{{Name: "codex", Role: "agent"}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	resumeID := "019e7173-dce6-7951-a780-ec5331cd9ca9"
	stderr := runHookWithStdin(r, "codex", "starting", "qm-abc", map[string]interface{}{
		"session_id": resumeID,
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if got := store.manifest.ExtraString("codex_thread_id"); got != resumeID {
		t.Fatalf("codex_thread_id: got %q, want %q", got, resumeID)
	}
	if got := manifestResumeID(store.manifest.Agents, "agent"); got != resumeID {
		t.Fatalf("agent resume_id: got %q, want %q", got, resumeID)
	}
	if len(tmuxEnv.calls) != 1 || tmuxEnv.calls[0] != (tmuxEnvCall{session: "qm-abc", key: "CODEX_THREAD_ID", value: resumeID}) {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestHookCodexCapturesThreadIDFromTranscriptPathWhenEnvUnset(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CODEX_THREAD_ID", "")
	store := newManifestStoreStub("qm-abc", nil)
	store.manifest.Agents = []state.AgentManifest{{Name: "codex", Role: "agent"}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	resumeID := "019e7173-dce6-7951-a780-ec5331cd9ca9"
	stderr := runHookWithStdin(r, "codex", "working", "qm-abc", map[string]interface{}{
		"prompt":          "continue",
		"transcript_path": "/Users/aleksi.tuominen/.codex/sessions/2026/05/29/rollout-2026-05-29T10-57-59-" + resumeID + ".jsonl",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if got := store.manifest.ExtraString("codex_thread_id"); got != resumeID {
		t.Fatalf("codex_thread_id: got %q, want %q", got, resumeID)
	}
	if got := manifestResumeID(store.manifest.Agents, "agent"); got != resumeID {
		t.Fatalf("agent resume_id: got %q, want %q", got, resumeID)
	}
	if len(tmuxEnv.calls) != 1 || tmuxEnv.calls[0] != (tmuxEnvCall{session: "qm-abc", key: "CODEX_THREAD_ID", value: resumeID}) {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestHookCodexThreadIDMatchesExistingSkipsManifestWrite(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CODEX_THREAD_ID", "codex-thread-1")
	store := newManifestStoreStub("qm-abc", map[string]string{"codex_thread_id": "codex-thread-1"})
	store.manifest.Agents = []state.AgentManifest{{
		Name: "codex", Role: "agent", CLI: "codex", ResumeID: "codex-thread-1", Window: tmux.WindowWorkspace,
	}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	stderr := runHookWithStdin(r, "codex", "working", "qm-abc", map[string]interface{}{"prompt": "continue"})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if store.readCalls != 2 {
		t.Fatalf("manifest reads: got %d, want 2", store.readCalls)
	}
	if store.updateCalls != 0 {
		t.Fatalf("manifest update should be skipped when unchanged, got %d updates", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 0 {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestHookCodexThreadIDDifferentUpdatesManifest(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CODEX_THREAD_ID", "new-thread")
	store := newManifestStoreStub("qm-abc", map[string]string{"codex_thread_id": "old-thread"})
	r.Store = store
	r.TmuxClient = &tmuxEnvStub{}

	stderr := runHookWithStdin(r, "codex", "tool_start", "qm-abc", map[string]interface{}{
		"tool_name":  "Read",
		"tool_input": map[string]interface{}{"file_path": "/tmp/file.go"},
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want 1", store.updateCalls)
	}
	if got := store.manifest.ExtraString("codex_thread_id"); got != "new-thread" {
		t.Fatalf("codex_thread_id: got %q, want %q", got, "new-thread")
	}
}

func TestHookCodexThreadIDUnsetLeavesManifestUntouched(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CODEX_THREAD_ID", "")
	store := newManifestStoreStub("qm-abc", nil)
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	stderr := runHookWithStdin(r, "codex", "starting", "qm-abc", nil)
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if store.readCalls != 1 || store.updateCalls != 0 {
		t.Fatalf("manifest should only be read for the session check, reads=%d updates=%d", store.readCalls, store.updateCalls)
	}
	if len(tmuxEnv.calls) != 0 {
		t.Fatalf("tmux env should be untouched, got %+v", tmuxEnv.calls)
	}
}

func TestHookCodexEndToEnd(t *testing.T) {
	r, rec := newTestRunner(t)
	for _, step := range []struct {
		name         string
		action       string
		payload      map[string]interface{}
		wantState    string
		wantActivity string
		wantTool     string
		wantKind     string
	}{
		{
			name:         "session start",
			action:       "starting",
			payload:      map[string]interface{}{"hook_event_name": "SessionStart"},
			wantState:    "starting",
			wantActivity: "started",
			wantKind:     "SessionStart",
		},
		{
			name:         "user prompt",
			action:       "working",
			payload:      map[string]interface{}{"hook_event_name": "UserPromptSubmit", "prompt": "What changed?\nignore"},
			wantState:    "working",
			wantActivity: "started",
			wantKind:     "UserPromptSubmit",
		},
		{
			name:         "pre tool",
			action:       "tool_start",
			payload:      map[string]interface{}{"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": map[string]interface{}{"command": "OPENAI_API_KEY=sk-test echo hi"}},
			wantState:    "working",
			wantActivity: "Bash: echo hi",
			wantTool:     "Bash",
			wantKind:     "PreToolUse",
		},
		{
			name:         "post tool",
			action:       "tool_end",
			payload:      map[string]interface{}{"hook_event_name": "PostToolUse", "tool_name": "Bash"},
			wantState:    "working",
			wantActivity: "Bash: echo hi",
			wantKind:     "PostToolUse",
		},
		{
			name:         "stop",
			action:       "done",
			payload:      map[string]interface{}{"hook_event_name": "Stop", "agent_id": "ignored-by-codex", "last_assistant_message": "All set.\nignore"},
			wantState:    "done",
			wantActivity: "All set.",
			wantKind:     "Stop",
		},
	} {
		stderr := runHookWithStdin(r, "codex", step.action, "qm-abc", step.payload)
		if stderr != "" {
			t.Fatalf("%s stderr: %q", step.name, stderr)
		}
		pane := rec.lastState.Panes["agent"]
		if pane.State != step.wantState {
			t.Errorf("%s state: want %q got %q", step.name, step.wantState, pane.State)
		}
		if pane.Activity != step.wantActivity {
			t.Errorf("%s activity: want %q got %q", step.name, step.wantActivity, pane.Activity)
		}
		if pane.Tool != step.wantTool {
			t.Errorf("%s tool: want %q got %q", step.name, step.wantTool, pane.Tool)
		}
		if pane.LastKind != step.wantKind {
			t.Errorf("%s last_kind: want %q got %q", step.name, step.wantKind, pane.LastKind)
		}
	}
	if len(rec.events) != 5 {
		t.Fatalf("events: want 5 got %d", len(rec.events))
	}
	for _, ev := range rec.events {
		if ev.Agent != "codex" {
			t.Errorf("event agent: %+v", ev)
		}
	}
}

func TestHookCodexStrayStartingDoesNotRegressWorkingPane(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "codex", "starting", "qm-abc", nil)
	runHookWithStdin(r, "codex", "working", "qm-abc", map[string]interface{}{"prompt": "do the thing"})
	if got := rec.lastState.Panes["agent"].State; got != "working" {
		t.Fatalf("setup: pane state = %q, want working", got)
	}

	// Codex re-fires SessionStart mid-task (e.g. around compaction/reconnect);
	// it must not flap an active pane back to "starting".
	stderr := runHookWithStdin(r, "codex", "starting", "qm-abc", nil)
	if stderr != "" {
		t.Errorf("stderr: %q", stderr)
	}
	if got := rec.lastState.Panes["agent"].State; got != "working" {
		t.Errorf("stray SessionStart regressed pane state to %q, want working", got)
	}
}

func TestHookCodexStartingAllowedAfterDone(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "codex", State: "done", LastKind: "Stop"},
		},
	}

	// A genuine resume of a finished session must still be able to move the
	// pane off "done" — continue.go doesn't reset PaneState.State on resume.
	stderr := runHookWithStdin(r, "codex", "starting", "qm-abc", nil)
	if stderr != "" {
		t.Errorf("stderr: %q", stderr)
	}
	if got := rec.lastState.Panes["agent"].State; got != "starting" {
		t.Errorf("genuine resume: pane state = %q, want starting", got)
	}
}

func TestHookCodexPermissionRequestBlocked(t *testing.T) {
	tests := []struct {
		name    string
		payload map[string]interface{}
		want    string
	}{
		{
			name: "message",
			payload: map[string]interface{}{
				"message":    "Allow Codex to run this command?\nsecond line",
				"permission": "ignored because message wins",
			},
			want: "Permission: Allow Codex to run this command?",
		},
		{
			name: "tool input command",
			payload: map[string]interface{}{
				"tool_input": map[string]interface{}{"command": "OPENAI_API_KEY=sk-test git status --short"},
			},
			want: "Permission: git status --short",
		},
		{
			name:    "permission fallback",
			payload: map[string]interface{}{"permission": "approval required"},
			want:    "Permission: approval required",
		},
		{
			name:    "generic fallback",
			payload: map[string]interface{}{},
			want:    "Permission: Permission required",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			stderr := runHookWithStdin(r, "codex", "permission", "qm-abc", tt.payload)
			if stderr != "" {
				t.Fatalf("stderr: %q", stderr)
			}
			pane := rec.lastState.Panes["agent"]
			if pane.State != "blocked" {
				t.Errorf("state: %q", pane.State)
			}
			if pane.Activity != tt.want {
				t.Errorf("activity: want %q got %q", tt.want, pane.Activity)
			}
			if !strings.HasPrefix(pane.Activity, "Permission: ") {
				t.Errorf("activity should start with Permission: got %q", pane.Activity)
			}
			if pane.LastKind != "PermissionRequest" {
				t.Errorf("last_kind: %q", pane.LastKind)
			}
		})
	}
}

func TestHookCodexRequestUserInputBlocksWithQuestion(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "codex", "tool_start", "qm-abc", map[string]interface{}{
		"tool_name": "functions.request_user_input",
		"tool_input": map[string]interface{}{
			"questions": []interface{}{
				map[string]interface{}{
					"question": "Pick a deployment target\nignored",
					"header":   "Deploy",
				},
			},
		},
	})

	pane := rec.lastState.Panes["agent"]
	if pane.State != "blocked" {
		t.Fatalf("state: want %q, got %+v", "blocked", pane)
	}
	if pane.Activity != "Question: Pick a deployment target" {
		t.Fatalf("activity: want %q, got %q", "Question: Pick a deployment target", pane.Activity)
	}
	if pane.Tool != "functions.request_user_input" {
		t.Fatalf("tool: want %q, got %q", "functions.request_user_input", pane.Tool)
	}
	if pane.LastKind != "PreToolUse" {
		t.Fatalf("last_kind: want %q, got %q", "PreToolUse", pane.LastKind)
	}

	ev := rec.events[len(rec.events)-1]
	if ev.State != "blocked" || ev.Activity != "Question: Pick a deployment target" {
		t.Fatalf("event should carry blocked question, got %+v", ev)
	}
}

func TestHookCodexRequestUserInputToolEndClearsQuestion(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {
				Role:     "agent",
				Agent:    "codex",
				State:    "blocked",
				Activity: "Question: Pick a deployment target",
				Tool:     "functions.request_user_input",
				LastKind: "PreToolUse",
			},
		},
	}

	runHookWithStdin(r, "codex", "tool_end", "qm-abc", map[string]interface{}{"tool_name": "functions.request_user_input"})

	pane := rec.lastState.Panes["agent"]
	if pane.State != "working" {
		t.Fatalf("state: want %q, got %+v", "working", pane)
	}
	if pane.Activity != "" {
		t.Fatalf("activity should clear stale question, got %q", pane.Activity)
	}
	if pane.Tool != "" {
		t.Fatalf("tool should clear after tool_end, got %q", pane.Tool)
	}
	if pane.LastKind != "PostToolUse" {
		t.Fatalf("last_kind: want %q, got %q", "PostToolUse", pane.LastKind)
	}
}

func TestHookCodexAsyncQuestionStaysBlockedUntilTheNextPrompt(t *testing.T) {
	r, rec := newTestRunner(t)
	asked := map[string]interface{}{
		"tool_name": "request_user_input_async",
		"tool_input": map[string]interface{}{
			"questions": []interface{}{
				map[string]interface{}{"title": "Did you see every pose?", "options": []interface{}{"Yes", "No"}},
			},
		},
	}
	steps := []struct {
		action    string
		payload   map[string]interface{}
		wantState string
		wantAct   string
	}{
		{"working", map[string]interface{}{"prompt": "demo"}, "working", ""},
		{"tool_start", asked, "blocked", "Question: Did you see every pose?"},
		{"tool_end", map[string]interface{}{"tool_name": "request_user_input_async"}, "blocked", "Question: Did you see every pose?"},
		{"done", map[string]interface{}{"last_assistant_message": "Summary of the run."}, "blocked", "Question: Did you see every pose?"},
		{"working", map[string]interface{}{"prompt": "Yes"}, "working", "Question: Did you see every pose?"},
	}
	for _, step := range steps {
		runHookWithStdin(r, "codex", step.action, "qm-abc", step.payload)
		pane := rec.lastState.Panes["agent"]
		if pane.State != step.wantState {
			t.Fatalf("after %s: state = %q, want %q", step.action, pane.State, step.wantState)
		}
		if step.wantAct != "" && pane.Activity != step.wantAct {
			t.Fatalf("after %s: activity = %q, want %q", step.action, pane.Activity, step.wantAct)
		}
		if ev := rec.events[len(rec.events)-1]; ev.State != step.wantState {
			t.Fatalf("after %s: logged state = %q, want %q", step.action, ev.State, step.wantState)
		}
	}
	var messages []string
	for _, ev := range rec.events {
		for _, entry := range chatEntries(ev) {
			if entry["chat_kind"] == "message" {
				messages = append(messages, entry["chat_text"].(string))
			}
		}
	}
	if len(messages) != 1 || messages[0] != "Summary of the run." {
		t.Fatalf("the turn's final message should still reach the chat, got %q", messages)
	}
}

func TestHookCodexQuestionEndsWhenTheTurnMovesOn(t *testing.T) {
	asked := map[string]interface{}{
		"tool_name":  "request_user_input_async",
		"tool_input": map[string]interface{}{"questions": []interface{}{map[string]interface{}{"title": "Continue?"}}},
	}
	tests := []struct {
		name  string
		steps []struct {
			action  string
			payload map[string]interface{}
		}
		want string
	}{
		{
			// A blocking question that the user answers ends with its tool.
			name: "blocking question answered",
			steps: []struct {
				action  string
				payload map[string]interface{}
			}{
				{"tool_start", map[string]interface{}{"tool_name": "request_user_input", "tool_input": map[string]interface{}{"questions": []interface{}{map[string]interface{}{"question": "Continue?"}}}}},
				{"tool_end", map[string]interface{}{"tool_name": "request_user_input"}},
			},
			want: "working",
		},
		{
			name: "work after an async question",
			steps: []struct {
				action  string
				payload map[string]interface{}
			}{
				{"tool_start", asked},
				{"tool_end", map[string]interface{}{"tool_name": "request_user_input_async"}},
				{"tool_start", map[string]interface{}{"tool_name": "Bash", "tool_input": map[string]interface{}{"command": "ls"}}},
				{"tool_end", map[string]interface{}{"tool_name": "Bash"}},
				{"done", map[string]interface{}{}},
			},
			want: "done",
		},
		{
			// A call that never returned (a malformed one) leaves nothing open.
			name: "async question that never returned",
			steps: []struct {
				action  string
				payload map[string]interface{}
			}{
				{"tool_start", asked},
				{"done", map[string]interface{}{}},
			},
			want: "done",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			runHookWithStdin(r, "codex", "working", "qm-abc", map[string]interface{}{"prompt": "go"})
			for _, step := range tt.steps {
				runHookWithStdin(r, "codex", step.action, "qm-abc", step.payload)
			}
			if got := rec.lastState.Panes["agent"].State; got != tt.want {
				t.Fatalf("state = %q, want %q", got, tt.want)
			}
		})
	}
}

// A prompt that arrives while the session works (a worker's report typed in mid-turn) continues the
// same working stretch, so the class avatar's bow counts the whole turn.
func TestHookPromptWhileWorkingKeepsTheWorkingStretch(t *testing.T) {
	for _, agent := range []string{"claude", "codex"} {
		t.Run(agent, func(t *testing.T) {
			r, rec := newTestRunner(t)
			since := r.Now().Add(-80 * time.Second)
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes: map[string]state.PaneState{
					"agent": {Role: "agent", Agent: agent, State: "working", Activity: "Bash: sleep 5", Tool: "Bash",
						LastKind: "PostToolUse", LastEvent: since.Add(70 * time.Second), WorkingSince: since},
				},
			}
			runHookWithStdin(r, agent, "working", "qm-abc", map[string]interface{}{"prompt": "[WORKER:qm-1] Report: done."})
			pane := rec.lastState.Panes["agent"]
			if pane.State != "working" || !pane.WorkingSince.Equal(since) {
				t.Fatalf("state %q working_since %v, want working since %v", pane.State, pane.WorkingSince, since)
			}
		})
	}
}

func TestPiToolActivityUsesClaudeVocabulary(t *testing.T) {
	tests := []struct {
		name    string
		payload piPayload
		want    string
	}{
		{
			name:    "edit",
			payload: piPayload{ToolName: "write", Args: map[string]interface{}{"path": "/tmp/foo.go"}},
			want:    "Edit: foo.go",
		},
		{
			name:    "apply patch",
			payload: piPayload{ToolName: "apply_patch", Args: map[string]interface{}{"file_path": "/tmp/patch.go"}},
			want:    "Edit: patch.go",
		},
		{
			name:    "read from summary",
			payload: piPayload{Tool: piToolPayload{Name: "read", Summary: "read: /tmp/bar.md"}},
			want:    "Read: bar.md",
		},
		{
			name:    "bash",
			payload: piPayload{Name: "shell", Arguments: map[string]interface{}{"cmd": "OPENAI_API_KEY=sk-test echo hi"}},
			want:    "Bash: echo hi",
		},
		{
			name:    "agent",
			payload: piPayload{ToolNameSnake: "Task", Input: map[string]interface{}{"description": "check this\nignore"}},
			want:    "Agent: check this",
		},
		{
			name:    "search",
			payload: piPayload{Tool: piToolPayload{ToolName: "grep"}, Args: map[string]interface{}{"pattern": "needle\nignore"}},
			want:    "Search: needle",
		},
		{
			name:    "unknown raw name",
			payload: piPayload{Name: "custom_tool", Args: map[string]interface{}{"query": "ignored"}},
			want:    "custom_tool",
		},
		{
			name:    "summary fallback",
			payload: piPayload{Tool: piToolPayload{Summary: "tool summary"}},
			want:    "tool summary",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := piToolCall(tt.payload).activity(); got != tt.want {
				t.Fatalf("piToolCall().activity() = %q, want %q", got, tt.want)
			}
		})
	}
}

func TestHookPiMessageActivityUsesStreamingText(t *testing.T) {
	tests := []struct {
		action  string
		payload map[string]interface{}
		want    string
	}{
		{
			action: "message_update",
			payload: map[string]interface{}{
				"assistantMessageEvent": map[string]interface{}{"type": "text_end", "content": "Streaming answer\nignored"},
			},
			want: "Streaming answer",
		},
		{
			action: "message_end",
			payload: map[string]interface{}{
				"message": map[string]interface{}{
					"role":    "assistant",
					"content": []interface{}{map[string]interface{}{"type": "text", "text": "Finished answer\nignored"}},
				},
			},
			want: "Finished answer",
		},
	}

	for _, tt := range tests {
		t.Run(tt.action, func(t *testing.T) {
			r, rec := newTestRunner(t)
			runHookWithStdin(r, "pi", tt.action, "qm-abc", tt.payload)
			pane := rec.lastState.Panes["agent"]
			if pane.Activity != tt.want {
				t.Fatalf("activity: want %q, got %q", tt.want, pane.Activity)
			}
		})
	}
}

func TestHookPiMessageActivityFallsBackWhenTextMissing(t *testing.T) {
	for _, action := range []string{"message_update", "message_end"} {
		t.Run(action, func(t *testing.T) {
			r, rec := newTestRunner(t)
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes: map[string]state.PaneState{
					"agent": {Role: "agent", Agent: "pi", State: "working", Activity: "previous activity"},
				},
			}
			runHookWithStdin(r, "pi", action, "qm-abc", nil)
			pane := rec.lastState.Panes["agent"]
			if pane.Activity != "previous activity" {
				t.Fatalf("activity: want previous value %q, got %q", "previous activity", pane.Activity)
			}
		})
	}
}

func TestHookPiPromptOnlyFallbackDoesNotUpdateActivityOrSay(t *testing.T) {
	for _, action := range []string{"message_update", "message_end", "say"} {
		t.Run(action, func(t *testing.T) {
			r, rec := newTestRunner(t)
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes: map[string]state.PaneState{
					"agent": {Role: "agent", Agent: "pi", State: "working", Activity: "previous activity"},
				},
			}
			runHookWithStdin(r, "pi", action, "qm-abc", map[string]interface{}{
				"prompt": "private prompt", "text": "private prompt", "snippet": "You: private prompt",
				"recent": []string{"private prompt"},
			})
			pane := rec.lastState.Panes["agent"]
			if pane.Activity != "previous activity" {
				t.Fatalf("activity = %q, want previous value %q", pane.Activity, "previous activity")
			}
			if got := chatTextFor(rec.events[len(rec.events)-1], "say"); got != "" {
				t.Fatalf("prompt-only event emitted say entry %q", got)
			}
		})
	}
}

// agent_settled is the idle report; agent_end is not, because Pi may still retry.
// A dialog that closes resumes the run only when the run is still open.
func TestHookPiAgentSettledIsIdleAndDialogEndResumes(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "agent_start", "qm-abc", map[string]interface{}{})
	runHookWithStdin(r, "pi", "agent_settled", "qm-abc", map[string]interface{}{
		"message": map[string]interface{}{"role": "assistant", "content": "Done."},
		"busy":    false,
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "done" || pane.Activity != "Done." {
		t.Fatalf("settled pane = state %q activity %q, want done with the final text", pane.State, pane.Activity)
	}

	runHookWithStdin(r, "pi", "waiting_for_user", "qm-abc", map[string]interface{}{"prompt": "Pick a target"})
	runHookWithStdin(r, "pi", "ui_prompt_end", "qm-abc", map[string]interface{}{"busy": false})
	if pane = rec.lastState.Panes["agent"]; pane.State != "done" || pane.Activity != "" {
		t.Fatalf("closed dialog while idle = state %q activity %q, want done with the question cleared", pane.State, pane.Activity)
	}

	runHookWithStdin(r, "pi", "agent_start", "qm-abc", map[string]interface{}{})
	runHookWithStdin(r, "pi", "waiting_for_user", "qm-abc", map[string]interface{}{"prompt": "Pick a target"})
	runHookWithStdin(r, "pi", "ui_prompt_end", "qm-abc", map[string]interface{}{"busy": true})
	if pane = rec.lastState.Panes["agent"]; pane.State != "working" {
		t.Fatalf("closed dialog during a run = state %q, want working", pane.State)
	}
}

func TestHookPiWaitingForUserBlocksWithQuestion(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "waiting_for_user", "qm-abc", map[string]interface{}{
		"prompt": "Pick a deployment target\nignored",
		"tool":   map[string]interface{}{"name": "ask_user", "summary": "Fallback question"},
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "blocked" {
		t.Fatalf("state: want %q, got %+v", "blocked", pane)
	}
	if !strings.HasPrefix(pane.Activity, "Question: ") {
		t.Fatalf("activity should start with Question: got %q", pane.Activity)
	}
	if pane.Activity != "Question: Pick a deployment target" {
		t.Fatalf("activity: want %q, got %q", "Question: Pick a deployment target", pane.Activity)
	}
	if pane.Tool != "ask_user" {
		t.Fatalf("tool: want %q, got %q", "ask_user", pane.Tool)
	}
	if pane.LastKind != "waiting_for_user" {
		t.Fatalf("last_kind: want %q, got %q", "waiting_for_user", pane.LastKind)
	}

	runHookWithStdin(r, "pi", "tool_execution_start", "qm-abc", map[string]interface{}{"toolName": "ask_user"})
	pane = rec.lastState.Panes["agent"]
	if pane.State != "blocked" || pane.Activity != "Question: Pick a deployment target" || pane.LastKind != "waiting_for_user" {
		t.Fatalf("tool heartbeat should preserve blocked question, got %+v", pane)
	}
	if got := chatKinds(rec.events[len(rec.events)-1]); !slices.Equal(got, []string{"action"}) {
		t.Fatalf("blocked tool action chat kinds = %v, want [action]", got)
	}

	runHookWithStdin(r, "pi", "tool_execution_end", "qm-abc", map[string]interface{}{"toolName": "ask_user"})
	pane = rec.lastState.Panes["agent"]
	if pane.State != "working" || pane.Activity != "" || pane.Tool != "" || pane.LastKind != "tool_execution_end" {
		t.Fatalf("tool end should clear blocked question, got %+v", pane)
	}
}

func TestHookPiEventsEndToEnd(t *testing.T) {
	r, rec := newTestRunner(t)
	command := "OPENAI_API_KEY=sk-xxx echo hello from pi"
	steps := []struct {
		action       string
		payload      map[string]interface{}
		wantState    string
		wantActivity string
		wantTool     string
	}{
		{
			action: "session_start",
			payload: map[string]interface{}{
				"session_file":  "2026-05-20T12-00-00-000Z_123e4567-e89b-12d3-a456-426614174000.jsonl",
				"pi_session_id": "123e4567-e89b-12d3-a456-426614174000",
				"recent":        []string{"previous line"},
			},
			wantState:    "starting",
			wantActivity: "started",
		},
		{action: "before_agent_start", wantState: "starting", wantActivity: "started"},
		{action: "agent_start", wantState: "working", wantActivity: "started"},
		{action: "message_update", wantState: "working", wantActivity: "started"},
		{
			action: "message_end",
			payload: map[string]interface{}{
				"message": map[string]interface{}{
					"role":    "assistant",
					"content": []interface{}{map[string]interface{}{"type": "text", "text": "Hello\nfrom Pi"}},
				},
			},
			wantState:    "working",
			wantActivity: "Hello",
		},
		{
			action: "tool_execution_start",
			payload: map[string]interface{}{
				"toolName": "bash",
				"args":     map[string]interface{}{"command": command},
			},
			wantState:    "working",
			wantActivity: "Bash: echo hello from pi",
			wantTool:     "bash",
		},
		{action: "tool_execution_end", payload: map[string]interface{}{"toolName": "bash"}, wantState: "working", wantActivity: "Bash: echo hello from pi"},
		{
			action: "agent_end",
			payload: map[string]interface{}{
				"messages": []interface{}{
					map[string]interface{}{"role": "user", "content": "ignored"},
					map[string]interface{}{"role": "assistant", "content": []interface{}{map[string]interface{}{"type": "text", "text": "Final answer\nsecond line ignored"}}},
				},
			},
			wantState:    "done",
			wantActivity: "Final answer",
		},
		{action: "session_shutdown", wantState: "stopped", wantActivity: "Final answer"},
	}

	for _, step := range steps {
		stderr := runHookWithStdin(r, "pi", step.action, "qm-abc", step.payload)
		if stderr != "" {
			t.Fatalf("%s stderr: %q", step.action, stderr)
		}
		pane := rec.lastState.Panes["agent"]
		if pane.State != step.wantState {
			t.Fatalf("%s state: want %q, got %+v", step.action, step.wantState, pane)
		}
		if pane.Activity != step.wantActivity {
			t.Fatalf("%s activity: want %q, got %q", step.action, step.wantActivity, pane.Activity)
		}
		if pane.Tool != step.wantTool {
			t.Fatalf("%s tool: want %q, got %q", step.action, step.wantTool, pane.Tool)
		}
		if pane.Agent != "pi" || pane.Role != "agent" {
			t.Fatalf("%s pane identity: %+v", step.action, pane)
		}
		if pane.LastKind != step.action {
			t.Fatalf("%s last_kind: %q", step.action, pane.LastKind)
		}
	}

	pane := rec.lastState.Panes["agent"]
	if pane.SessionFile != "2026-05-20T12-00-00-000Z_123e4567-e89b-12d3-a456-426614174000.jsonl" {
		t.Errorf("session_file not carried through: %q", pane.SessionFile)
	}
	if pane.PiSessionID != "123e4567-e89b-12d3-a456-426614174000" {
		t.Errorf("pi_session_id not carried through: %q", pane.PiSessionID)
	}
	if len(pane.Recent) == 0 || pane.Recent[len(pane.Recent)-1] != "second line ignored" {
		t.Errorf("recent not carried through/derived: %+v", pane.Recent)
	}
	if len(rec.events) != len(steps) {
		t.Errorf("event count: want %d, got %d", len(steps), len(rec.events))
	}
	if rec.updateCalls != len(steps) || rec.writeCalls != len(steps) {
		t.Errorf("updates/writes: want %d/%d, got %d/%d", len(steps), len(steps), rec.updateCalls, rec.writeCalls)
	}
}

func TestHookPiDiscreteChatEventsAndMetadata(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "session_start", "qm-chat", nil)
	runHookWithStdin(r, "pi", "agent_start", "qm-chat", nil)
	if got := rec.lastState.Panes["agent"].State; got != "working" {
		t.Fatalf("agent_start state = %q, want working", got)
	}

	pane := rec.lastState.Panes["agent"]
	pane.LastChatAt = time.Time{}
	rec.lastState.Panes["agent"] = pane
	runHookWithStdin(r, "pi", "say", "qm-chat", map[string]interface{}{
		"message": map[string]interface{}{"role": "assistant", "content": "Checking the config\nbefore editing"},
		"recent":  []string{"Checking the config", "before editing"},
		"turn":    map[string]interface{}{"index": float64(1), "status": "running"},
		"usage":   map[string]interface{}{"last": map[string]interface{}{"input": float64(12)}},
	})
	say := rec.events[len(rec.events)-1]
	if got := chatKinds(say); !slices.Equal(got, []string{"say"}) {
		t.Fatalf("say chat kinds = %v, want [say]", got)
	}
	if got := chatTextFor(say, "say"); got != "Checking the config\nbefore editing" {
		t.Fatalf("say text = %q", got)
	}
	if say.Fields["turn"] == nil || say.Fields["usage"] == nil {
		t.Fatalf("turn/usage metadata missing from event fields: %#v", say.Fields)
	}
	if got := rec.lastState.Panes["agent"].LastChatAt; !got.Equal(r.Now()) {
		t.Fatalf("say LastChatAt = %s, want %s", got, r.Now())
	}

	pane = rec.lastState.Panes["agent"]
	pane.LastChatAt = time.Time{}
	rec.lastState.Panes["agent"] = pane
	runHookWithStdin(r, "pi", "tool_execution_start", "qm-chat", map[string]interface{}{
		"tool": map[string]interface{}{"name": "bash", "summary": "bash: go test ./..."},
	})
	tool := rec.events[len(rec.events)-1]
	if !slices.Contains(chatKinds(tool), "action") || chatTextFor(tool, "action") != "bash" {
		t.Fatalf("tool chat entries = %#v", chatEntries(tool))
	}
	if got := rec.lastState.Panes["agent"].LastChatAt; !got.Equal(r.Now()) {
		t.Fatalf("action LastChatAt = %s, want %s", got, r.Now())
	}
	runHookWithStdin(r, "pi", "tool_execution_end", "qm-chat", nil)
	if rec.lastState.Panes["agent"].Tool != "" || len(chatEntries(rec.events[len(rec.events)-1])) != 0 {
		t.Fatalf("tool end did not clear tool without a chat entry: pane=%+v event=%+v", rec.lastState.Panes["agent"], rec.events[len(rec.events)-1])
	}

	runHookWithStdin(r, "pi", "agent_end", "qm-chat", map[string]interface{}{
		"message": map[string]interface{}{"role": "assistant", "content": "All tests passed.\nReady to merge."},
		"snippet": "Ready to merge.",
		"recent":  []string{"All tests passed.", "Ready to merge."},
	})
	final := rec.events[len(rec.events)-1]
	if got := chatTextFor(final, "message"); got != "All tests passed.\nReady to merge." {
		t.Fatalf("final message = %q", got)
	}
	if got := rec.lastState.Panes["agent"].Activity; got != "Ready to merge." {
		t.Fatalf("final activity snippet = %q", got)
	}
	if got := rec.lastState.Panes["agent"].LastChatAt; !got.Equal(r.Now()) {
		t.Fatalf("message LastChatAt = %s, want %s", got, r.Now())
	}
	if !slices.Contains(chatKinds(final), "status") || rec.lastState.Panes["agent"].State != "done" {
		t.Fatalf("final event/state = %#v/%q", chatEntries(final), rec.lastState.Panes["agent"].State)
	}

	runHookWithStdin(r, "pi", "waiting_for_user", "qm-chat", map[string]interface{}{"prompt": "Choose a target"})
	blocked := rec.events[len(rec.events)-1]
	if rec.lastState.Panes["agent"].State != "blocked" || chatTextFor(blocked, "status") != "blocked" {
		t.Fatalf("blocked event/state = %#v/%q", chatEntries(blocked), rec.lastState.Panes["agent"].State)
	}
	runHookWithStdin(r, "pi", "session_shutdown", "qm-chat", nil)
	if rec.lastState.Panes["agent"].State != "stopped" {
		t.Fatalf("shutdown state = %q, want stopped", rec.lastState.Panes["agent"].State)
	}
}

func TestSidecarHookPreservesAgentIdentity(t *testing.T) {
	for _, tc := range []struct {
		action       string
		payload      string
		wantEvents   []string
		wantProgress string
	}{
		{action: "agent_start", payload: `{}`, wantEvents: []string{"agent_start"}},
		{
			action: "batch",
			payload: `{"events":[
				{"action":"agent_start","payload":{}},
				{"action":"progress","payload":{"progress":"Reading files"}}
			]}`,
			wantEvents:   []string{"agent_start", "progress"},
			wantProgress: "Reading files",
		},
	} {
		t.Run(tc.action, func(t *testing.T) {
			runner, recorded := newTestRunner(t)
			const agentName = "example-agent"
			handlePi(runner, "qm-sidecar", hookOptions{
				ctx: t.Context(), agent: agentName, action: tc.action, stdin: []byte(tc.payload),
			}, io.Discard)
			var actions []string
			for _, event := range recorded.events {
				if event.Agent != agentName {
					t.Fatalf("event %q owned by %q, want %q", event.Action, event.Agent, agentName)
				}
				actions = append(actions, event.Action)
			}
			if !slices.Equal(actions, tc.wantEvents) {
				t.Fatalf("sidecar actions = %v, want %v", actions, tc.wantEvents)
			}
			if recorded.lastState == nil || recorded.lastState.Panes["agent"].Agent != agentName {
				t.Fatalf("sidecar state = %+v, want pane owned by %q", recorded.lastState, agentName)
			}
			if progress := recorded.lastState.Panes["agent"].PiProgress; progress != tc.wantProgress {
				t.Fatalf("sidecar progress = %q, want %q", progress, tc.wantProgress)
			}
		})
	}
}

func TestHookPiBatchPreservesEventOrderAndChatEntries(t *testing.T) {
	r, rec := newTestRunner(t)
	stderr := runHookWithStdin(r, "pi", "batch", "qm-chat", map[string]interface{}{
		"events": []interface{}{
			map[string]interface{}{"action": "session_start", "payload": map[string]interface{}{}},
			map[string]interface{}{"action": "agent_start", "payload": map[string]interface{}{}},
			map[string]interface{}{"action": "say", "payload": map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": "Checking the config"}}},
			map[string]interface{}{"action": "tool_execution_start", "payload": map[string]interface{}{"tool": map[string]interface{}{"name": "bash"}}},
			map[string]interface{}{"action": "waiting_for_user", "payload": map[string]interface{}{"prompt": "Continue?"}},
			map[string]interface{}{"action": "tool_execution_end", "payload": map[string]interface{}{}},
			map[string]interface{}{"action": "agent_end", "payload": map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": "Finished."}}},
		},
	})
	if stderr != "" {
		t.Fatalf("batch stderr: %q", stderr)
	}
	if len(rec.events) != 7 || rec.updateCalls != 1 {
		t.Fatalf("batch events/updates = %d/%d, want 7/1", len(rec.events), rec.updateCalls)
	}
	if got := chatTextFor(rec.events[2], "say"); got != "Checking the config" {
		t.Fatalf("say entry = %q", got)
	}
	if got := chatTextFor(rec.events[3], "action"); got != "bash" {
		t.Fatalf("action entry = %q", got)
	}
	if got := chatTextFor(rec.events[4], "status"); got != "blocked" {
		t.Fatalf("blocked status entry = %q", got)
	}
	if got := chatTextFor(rec.events[6], "message"); got != "Finished." {
		t.Fatalf("message entry = %q", got)
	}
	if got := rec.lastState.Panes["agent"].State; got != "done" {
		t.Fatalf("final pane state = %q", got)
	}
	if got := rec.lastState.Panes["agent"].LastChatAt; !got.Equal(r.Now()) {
		t.Fatalf("batch LastChatAt = %s, want %s", got, r.Now())
	}
}

func TestHookPiBatchProductionPathFeedsWorkerChat(t *testing.T) {
	t.Setenv("QUESTMASTER_TMUX_SERVER", "dev_previous")
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	t.Setenv("QUESTMASTER_SESSION", "qm-pi-worker")
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new state store: %v", err)
	}
	if err := store.Create(state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-pi-master", Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}, Workers: []string{"qm-pi-worker"}}); err != nil {
		t.Fatalf("create master manifest: %v", err)
	}
	workerManifest := state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-pi-worker", Title: "Pi worker"}
	workerManifest.SetExtra("parent_session", "qm-pi-master")
	if err := store.Create(workerManifest); err != nil {
		t.Fatalf("create worker manifest: %v", err)
	}
	input := `{"events":[
		{"action":"agent_start","payload":{}},
		{"action":"tool_execution_start","payload":{"toolName":"bash","args":{"command":"go test ./..."}}},
		{"action":"say","payload":{"message":{"role":"assistant","content":"Running the checks."}}},
		{"action":"agent_end","payload":{"message":{"role":"assistant","content":"All checks passed."}}}
	]}`
	var stderr bytes.Buffer
	if err := executeWithArgs([]string{"hook", "pi", "batch"}, strings.NewReader(input), &bytes.Buffer{}, &stderr, func() *cobra.Command { return NewRootCmd() }); err != nil {
		t.Fatalf("execute real hook fast path: %v", err)
	}
	if stderr.Len() != 0 {
		t.Fatalf("hook stderr: %q", stderr.String())
	}

	logData, err := os.ReadFile(state.SessionStateLogPath(root, "qm-pi-worker"))
	if err != nil {
		t.Fatalf("read event log: %v", err)
	}
	var events []state.StateEvent
	for _, line := range bytes.Split(bytes.TrimSpace(logData), []byte("\n")) {
		var event state.StateEvent
		if err := json.Unmarshal(line, &event); err != nil {
			t.Fatalf("decode event: %v", err)
		}
		events = append(events, event)
	}
	if len(events) != 4 {
		t.Fatalf("event count = %d, want 4", len(events))
	}
	if got := []string{events[0].Action, events[1].Action, events[2].Action, events[3].Action}; !slices.Equal(got, []string{"agent_start", "tool_execution_start", "say", "agent_end"}) {
		t.Fatalf("event order = %v", got)
	}
	ss, err := state.LoadSessionStateAt(root, "qm-pi-worker")
	if err != nil {
		t.Fatalf("load worker state: %v", err)
	}
	if pane := ss.Panes["agent"]; pane.State != "done" || pane.LastChatAt.IsZero() {
		t.Fatalf("saved worker pane = %+v", pane)
	}

	history, err := workerfeed.ReadHistory(root, "qm-pi-master", "qm-pi-worker", "", 50)
	if err != nil {
		t.Fatalf("read worker chat: %v", err)
	}
	kinds := make(map[string]bool)
	for _, entry := range history.Entries {
		kinds[entry.Kind] = true
	}
	for _, kind := range []string{"status", "action", "say", "message"} {
		if !kinds[kind] {
			t.Errorf("chat history missing %q: %#v", kind, history.Entries)
		}
	}
	if rendered := workerfeed.RenderText(history.Entries, true); !strings.Contains(rendered, "Bash: go test ./...") || !strings.Contains(rendered, "Running the checks.") || !strings.Contains(rendered, "All checks passed.") {
		t.Fatalf("rendered worker chat = %q", rendered)
	}
}

func TestHookPiBatchedEntriesKeepOccurrenceOrderBeforeReport(t *testing.T) {
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new state store: %v", err)
	}
	createFeedManifests(t, store, "qm-master", "qm-pi-worker")
	base := time.Date(2026, 10, 8, 1, 0, 0, 0, time.UTC)
	sayAt, actionAt, reportAt, processedAt := base, base.Add(100*time.Millisecond), base.Add(200*time.Millisecond), base.Add(time.Second)
	if err := state.UpdateAndLogAt(root, "qm-pi-worker", &state.StateEvent{Ts: base.Add(-time.Second), Action: "seed"}, func(ss *state.SessionState) bool {
		ss.Panes["agent"] = state.PaneState{Role: "agent", Agent: "pi", State: "working", LastChatStatus: "working"}
		return true
	}); err != nil {
		t.Fatalf("seed worker state: %v", err)
	}
	if err := state.AppendStateEventAt(root, "qm-pi-worker", state.StateEvent{
		Ts: reportAt, Action: "report", Fields: map[string]interface{}{
			"chat_entries": []interface{}{map[string]interface{}{"chat_kind": "report", "chat_text": "Finished the smoke test."}},
		},
	}); err != nil {
		t.Fatalf("append report event: %v", err)
	}
	r, _ := newTestRunner(t)
	r.Now = func() time.Time { return processedAt }
	r.UpdateAndLog = func(ctx context.Context, sessionID string, event *state.StateEvent, mutate func(*state.SessionState) bool, extraEvents func(*state.StateEvent) []*state.StateEvent) error {
		return state.UpdateAndLogAt(root, sessionID, event, mutate)
	}
	r.UpdateAndLogEvents = state.UpdateAndLogBatch
	stderr := runHookWithStdin(r, "pi", "batch", "qm-pi-worker", map[string]interface{}{
		"events": []interface{}{
			map[string]interface{}{"action": "say", "payload": map[string]interface{}{
				"message": map[string]interface{}{"role": "assistant", "content": "Running the final smoke test."}, "occurred_at_ms": sayAt.UnixMilli(),
			}},
			map[string]interface{}{"action": "tool_execution_start", "payload": map[string]interface{}{
				"occurred_at_ms": actionAt.UnixMilli(), "tool": map[string]interface{}{"name": "bash", "summary": "bash: questmaster send master"},
			}},
		},
	})
	if stderr != "" {
		t.Fatalf("Pi hook stderr: %q", stderr)
	}
	history, err := workerfeed.ReadHistory(root, "qm-master", "qm-pi-worker", "", 50)
	if err != nil {
		t.Fatalf("read worker chat: %v", err)
	}
	rendered := workerfeed.RenderText(history.Entries, true)
	sayIndex := strings.Index(rendered, "Running the final smoke test.")
	actionIndex := strings.Index(rendered, "Cast [bash]")
	reportIndex := strings.Index(rendered, "[Report] Finished the smoke test.")
	if sayIndex < 0 || actionIndex < 0 || reportIndex < 0 || !(sayIndex < actionIndex && actionIndex < reportIndex) {
		t.Fatalf("rendered worker chat = %q, want say, Cast, then Report", rendered)
	}
	if !history.Entries[0].Timestamp.Equal(sayAt) || !history.Entries[1].Timestamp.Equal(actionAt) || !history.Entries[2].Timestamp.Equal(reportAt) {
		t.Fatalf("entry timestamps = %v, want say %s, action %s, report %s", []time.Time{history.Entries[0].Timestamp, history.Entries[1].Timestamp, history.Entries[2].Timestamp}, sayAt, actionAt, reportAt)
	}
}

func TestHookPiBatchStateWriteFailureKeepsFeedRecords(t *testing.T) {
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	const sessionID = "qm-pi-atomic"
	const masterID = "qm-pi-atomic-master"
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new state store: %v", err)
	}
	if err := store.Create(state.Manifest{TmuxServer: "dev_previous", SessionID: masterID, Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}, Workers: []string{sessionID}}); err != nil {
		t.Fatalf("create master manifest: %v", err)
	}
	workerManifest := state.Manifest{TmuxServer: "dev_previous", SessionID: sessionID, Title: "Pi worker"}
	workerManifest.SetExtra("parent_session", masterID)
	if err := store.Create(workerManifest); err != nil {
		t.Fatalf("create worker manifest: %v", err)
	}
	initial := &state.SessionState{
		SessionID: sessionID,
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "pi", State: "idle", LastKind: "agent_end"},
		},
	}
	if err := state.SaveSessionState(sessionID, initial); err != nil {
		t.Fatalf("save initial state: %v", err)
	}
	if err := state.AppendStateEventAt(root, sessionID, state.StateEvent{Action: "before"}); err != nil {
		t.Fatalf("seed event log: %v", err)
	}
	statePath := state.SessionStatePath(root, sessionID)
	logPath := state.SessionStateLogPath(root, sessionID)
	stateBefore, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatalf("read initial state: %v", err)
	}
	logBefore, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatalf("read initial event log: %v", err)
	}
	initialFeed, err := workerfeed.ReadSince(root, masterID, nil)
	if err != nil {
		t.Fatalf("read initial worker feed: %v", err)
	}
	if err := os.Mkdir(statePath+".tmp", 0o700); err != nil {
		t.Fatalf("make state write fail: %v", err)
	}
	r := newHookRunner(state.OpenStore(root), &tmuxEnvStub{})
	stderr := runHookWithStdin(r, "pi", "batch", sessionID, map[string]interface{}{
		"events": []interface{}{
			map[string]interface{}{"action": "agent_start", "payload": map[string]interface{}{}},
			map[string]interface{}{"action": "tool_execution_start", "payload": map[string]interface{}{"toolName": "bash"}},
		},
	})
	if !strings.Contains(stderr, "write tmp state") {
		t.Fatalf("batch failure stderr = %q", stderr)
	}
	stateAfter, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatalf("read state after failed batch: %v", err)
	}
	logAfter, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatalf("read event log after failed batch: %v", err)
	}
	if !bytes.Equal(stateAfter, stateBefore) {
		t.Fatalf("state changed after failed batch:\nbefore %s\nafter  %s", stateBefore, stateAfter)
	}
	if bytes.Equal(logAfter, logBefore) {
		t.Fatal("complete batch records were removed after state write failure")
	}
	var actions []string
	for _, line := range bytes.Split(bytes.TrimSpace(logAfter), []byte("\n")) {
		var event state.StateEvent
		if err := json.Unmarshal(line, &event); err != nil {
			t.Fatalf("decode retained event: %v", err)
		}
		actions = append(actions, event.Action)
	}
	if !slices.Equal(actions, []string{"before", "agent_start", "tool_execution_start"}) {
		t.Fatalf("retained event order = %v", actions)
	}
	failedFeed, err := workerfeed.ReadSince(root, masterID, initialFeed.Cursors)
	if err != nil {
		t.Fatalf("read feed after state write failure: %v", err)
	}
	if len(failedFeed.Entries) != 2 || failedFeed.Entries[0].Kind != "status" || failedFeed.Entries[1].Kind != "action" {
		t.Fatalf("feed after failed state write = %#v, want status and action once", failedFeed.Entries)
	}
	duplicateFeed, err := workerfeed.ReadSince(root, masterID, failedFeed.Cursors)
	if err != nil {
		t.Fatalf("read feed again after failed state write: %v", err)
	}
	if len(duplicateFeed.Entries) != 0 {
		t.Fatalf("batch records repeated after cursor advance: %#v", duplicateFeed.Entries)
	}
	if err := os.Remove(statePath + ".tmp"); err != nil {
		t.Fatalf("remove state write blocker: %v", err)
	}
	if stderr := runHookWithStdin(r, "pi", "agent_end", sessionID, map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": "Finished."}}); stderr != "" {
		t.Fatalf("follow-up hook stderr: %q", stderr)
	}
	laterFeed, err := workerfeed.ReadSince(root, masterID, failedFeed.Cursors)
	if err != nil {
		t.Fatalf("read feed after later append: %v", err)
	}
	if len(laterFeed.Entries) != 2 || laterFeed.Entries[0].Kind != "message" || laterFeed.Entries[1].Kind != "status" {
		t.Fatalf("later feed = %#v, want only final message and done status", laterFeed.Entries)
	}
}

func TestHookPiThinkingIsNotChat(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "message_update", "qm-chat", map[string]interface{}{
		"assistantMessageEvent": map[string]interface{}{"type": "thinking_delta", "delta": "private reasoning"},
	})
	if got := chatEntries(rec.events[len(rec.events)-1]); len(got) != 1 || got[0]["chat_kind"] != "status" {
		t.Fatalf("thinking produced unexpected chat entries: %#v", got)
	}
	if pane := rec.lastState.Panes["agent"]; pane.PiProgress != "" || pane.Activity != "" || pane.Narration != "" || len(pane.Recent) != 0 {
		t.Fatalf("thinking reached display state: %+v", pane)
	}
}

func TestHookPiProgressFollowsTurnBoundaries(t *testing.T) {
	r, rec := newTestRunner(t)
	const sessionID = "qm-progress"
	hook := func(action string, payload map[string]interface{}) {
		t.Helper()
		if stderr := runHookWithStdin(r, "pi", action, sessionID, payload); stderr != "" {
			t.Fatalf("%s: %s", action, stderr)
		}
	}
	hook("agent_start", nil)
	hook("say", map[string]interface{}{
		"message": map[string]interface{}{"role": "assistant", "content": "I will review the change."},
		"recent":  []string{"visible text"},
	})
	before := rec.lastState.Panes["agent"]
	const label = "Reviewing the index changes"
	hook("progress", map[string]interface{}{"progress": label})
	after := rec.lastState.Panes["agent"]
	if after.PiProgress != label || after.Narration != before.Narration || !slices.Equal(after.Recent, before.Recent) ||
		after.LastKind != before.LastKind || after.LastChatAt != before.LastChatAt || after.Activity != before.Activity {
		t.Fatalf("progress altered the ordinary activity or feed: before %+v, after %+v", before, after)
	}
	event := rec.events[len(rec.events)-1]
	if event.Activity != "" || len(event.Fields) != 0 {
		t.Fatalf("progress was written into the event history: %+v", event)
	}

	steps := []struct {
		action  string
		payload map[string]interface{}
		want    string
	}{
		{"message_update", map[string]interface{}{
			"assistantMessageEvent": map[string]interface{}{"type": "thinking_end", "content": "**Private label**"},
		}, label},
		{"tool_execution_start", map[string]interface{}{"tool_name": "bash", "tool_call_id": "sample"}, label},
		{"tool_execution_end", map[string]interface{}{"tool_name": "bash", "tool_call_id": "sample"}, label},
		{"turn_end", nil, ""},
		{"progress", map[string]interface{}{"progress": "Checking the test run"}, "Checking the test run"},
		{"progress", map[string]interface{}{"progress": ""}, ""},
		{"progress", map[string]interface{}{"progress": label}, label},
		{"waiting_for_user", map[string]interface{}{"prompt": "Choose a target"}, ""},
		{"progress", map[string]interface{}{"progress": label}, ""},
		{"ui_prompt_end", map[string]interface{}{"busy": true}, ""},
		{"progress", map[string]interface{}{"progress": label}, label},
		{"agent_settled", nil, ""},
		{"progress", map[string]interface{}{"progress": label}, ""},
	}
	for _, step := range steps {
		hook(step.action, step.payload)
		pane := rec.lastState.Panes["agent"]
		if pane.PiProgress != step.want || pane.Narration != before.Narration || pane.Activity == "**Private label**" {
			t.Fatalf("after %s, want progress %q and original narration, got %+v", step.action, step.want, pane)
		}
	}
}

func TestHookPiProgressBatchKeepsSourceOrder(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "batch", "qm-progress", map[string]interface{}{
		"events": []map[string]interface{}{
			{"action": "agent_start"},
			{"action": "progress", "payload": map[string]interface{}{"progress": "First heading"}},
			{"action": "turn_end"},
			{"action": "progress", "payload": map[string]interface{}{"progress": "Second heading"}},
			{"action": "tool_execution_start", "payload": map[string]interface{}{"tool_name": "read"}},
		},
	})
	pane := rec.lastState.Panes["agent"]
	if pane.PiProgress != "Second heading" || pane.LastKind != "tool_execution_start" {
		t.Fatalf("batch did not preserve progress and tool order: %+v", pane)
	}
}

func TestHookPiAgentEndDoesNotUseActivityFallbackForChat(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "tool_execution_start", "qm-chat", map[string]interface{}{
		"tool": map[string]interface{}{"name": "bash", "summary": "bash: echo done"},
	})
	previousActivity := rec.lastState.Panes["agent"].Activity
	runHookWithStdin(r, "pi", "agent_end", "qm-chat", map[string]interface{}{
		"prompt":  "You are a smoke-test worker",
		"text":    "You are a smoke-test worker",
		"snippet": "You: You are a smoke-test worker",
		"recent":  []string{"You are a smoke-test worker"},
	})
	final := rec.events[len(rec.events)-1]
	if got := chatTextFor(final, "message"); got != "" {
		t.Fatalf("empty turn message = %q, want no message", got)
	}
	if !slices.Contains(chatKinds(final), "status") || chatTextFor(final, "status") != "done" {
		t.Fatalf("empty turn entries = %#v, want only done status", chatEntries(final))
	}
	if got := rec.lastState.Panes["agent"].State; got != "done" {
		t.Fatalf("empty turn state = %q, want done", got)
	}
	if got := rec.lastState.Panes["agent"].Activity; got != previousActivity {
		t.Fatalf("empty turn activity = %q, want previous %q", got, previousActivity)
	}
}

func TestHookPiAgentEndReplaysAuthErrorTurnWithoutPromptEcho(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "agent_start", "qm-chat", nil)
	working := rec.events[len(rec.events)-1]
	if got := chatTextFor(working, "status"); got != "working" {
		t.Fatalf("agent start status = %q, want working", got)
	}
	prompt := "You are a smoke-test worker"
	errorMessage := "Your authentication token has expired. Please try refreshing it."
	runHookWithStdin(r, "pi", "agent_end", "qm-chat", map[string]interface{}{
		"prompt":       prompt,
		"text":         prompt,
		"snippet":      "You: " + prompt,
		"recent":       []string{prompt},
		"stopReason":   "error",
		"errorMessage": errorMessage,
	})
	final := rec.events[len(rec.events)-1]
	if got := rec.lastState.Panes["agent"].State; got != "blocked" {
		t.Fatalf("error turn state = %q, want blocked", got)
	}
	if got := chatTextFor(final, "status"); got != "blocked" {
		t.Fatalf("error turn status = %q, want blocked", got)
	}
	want := "Error: " + errorMessage
	if got := chatTextFor(final, "message"); got != want {
		t.Fatalf("error turn message = %q, want %q", got, want)
	}
	if strings.Contains(chatTextFor(final, "message"), prompt) {
		t.Fatalf("error turn echoed prompt in chat entry: %#v", chatEntries(final))
	}
	if got := rec.lastState.Panes["agent"].Activity; !strings.HasPrefix(got, "Error: Your authentication token has expired.") || len([]rune(got)) > 180 {
		t.Fatalf("error turn activity = %q, want a capped Error line", got)
	}
}

func TestHookPiAgentEndErrorKeepsLastMessage(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "say", "qm-chat", map[string]interface{}{
		"message": map[string]interface{}{"role": "assistant", "content": "Running the suite."},
	})
	before := rec.lastState.Panes["agent"]
	runHookWithStdin(r, "pi", "agent_end", "qm-chat", map[string]interface{}{"stopReason": "error", "errorMessage": "Token expired."})
	after := rec.lastState.Panes["agent"]
	if before.LastMessage != "Running the suite." || after.LastMessage != before.LastMessage || !after.LastMessageAt.Equal(before.LastMessageAt) {
		t.Fatalf("last message before %q at %v, after %q at %v: an error is not the agent's text", before.LastMessage, before.LastMessageAt, after.LastMessage, after.LastMessageAt)
	}
}

func TestHookPiLastMessageIsFinalOnlyAtTurnEnd(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "say", "qm-chat", map[string]interface{}{
		"message": map[string]interface{}{"role": "assistant", "content": "Running the suite."},
	})
	if pane := rec.lastState.Panes["agent"]; pane.LastMessage != "Running the suite." || pane.LastMessageFinal {
		t.Fatalf("mid-turn message %q final = %v, want a message that is not final", pane.LastMessage, pane.LastMessageFinal)
	}
	runHookWithStdin(r, "pi", "agent_end", "qm-chat", map[string]interface{}{"stopReason": "error", "errorMessage": "Token expired."})
	if pane := rec.lastState.Panes["agent"]; pane.LastMessageFinal {
		t.Fatal("an error turn end marked the mid-turn message final")
	}
	runHookWithStdin(r, "pi", "agent_end", "qm-chat", map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": "All done."}})
	if pane := rec.lastState.Panes["agent"]; pane.LastMessage != "All done." || !pane.LastMessageFinal {
		t.Fatalf("turn-end reply %q final = %v, want final", pane.LastMessage, pane.LastMessageFinal)
	}
}

func TestHookPiAgentEndAbortDoesNotReportError(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "tool_execution_start", "qm-chat", map[string]interface{}{
		"tool": map[string]interface{}{"name": "bash", "summary": "bash: echo done"},
	})
	previousActivity := rec.lastState.Panes["agent"].Activity
	runHookWithStdin(r, "pi", "agent_start", "qm-chat", nil)
	runHookWithStdin(r, "pi", "agent_end", "qm-chat", map[string]interface{}{
		"prompt":       "You are a smoke-test worker",
		"message":      map[string]interface{}{"role": "assistant", "content": "Partial output before cancellation"},
		"snippet":      "You: You are a smoke-test worker",
		"recent":       []string{"You are a smoke-test worker"},
		"stopReason":   "aborted",
		"errorMessage": "Request aborted",
	})

	final := rec.events[len(rec.events)-1]
	if got := rec.lastState.Panes["agent"].State; got != "done" || chatTextFor(final, "status") != "done" {
		t.Fatalf("aborted turn state/status = %q/%q, want done/done", got, chatTextFor(final, "status"))
	}
	if got := chatTextFor(final, "message"); got != "" {
		t.Fatalf("aborted turn message = %q, want no message", got)
	}
	if got := rec.lastState.Panes["agent"].Activity; got != previousActivity {
		t.Fatalf("aborted turn activity = %q, want previous %q", got, previousActivity)
	}
}

func TestHookPiOccurredAtOutsideWindowFallsBackToHookTime(t *testing.T) {
	r, rec := newTestRunner(t)
	now := r.Now()
	for _, tc := range []struct {
		name string
		at   time.Time
	}{
		{name: "far past", at: now.Add(-6 * time.Minute)},
		{name: "far future", at: now.Add(6 * time.Minute)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			runHookWithStdin(r, "pi", "say", "qm-chat", map[string]interface{}{
				"message":        map[string]interface{}{"role": "assistant", "content": "Reply"},
				"occurred_at_ms": tc.at.UnixMilli(),
			})
			entries := chatEntries(rec.events[len(rec.events)-1])
			var sayEntry map[string]interface{}
			for _, entry := range entries {
				if entry["chat_kind"] == "say" {
					sayEntry = entry
					break
				}
			}
			if sayEntry == nil {
				t.Fatalf("say entries = %#v, want a say", entries)
			}
			if got, ok := sayEntry["chat_timestamp"].(time.Time); ok && !got.Equal(now) {
				t.Fatalf("chat timestamp = %s, want hook time %s", got, now)
			}
		})
	}
}

func TestHookPiAgentEndErrorCanBeInferredFromEitherField(t *testing.T) {
	for _, payload := range []map[string]interface{}{
		{"errorMessage": "provider failed"},
		{"stopReason": "error"},
	} {
		r, rec := newTestRunner(t)
		runHookWithStdin(r, "pi", "agent_start", "qm-chat", nil)
		runHookWithStdin(r, "pi", "agent_end", "qm-chat", payload)
		final := rec.events[len(rec.events)-1]
		if got := rec.lastState.Panes["agent"].State; got != "blocked" || chatTextFor(final, "status") != "blocked" {
			t.Fatalf("error payload %#v state/status = %q/%q, want blocked/blocked", payload, got, chatTextFor(final, "status"))
		}
		if got := chatTextFor(final, "message"); !strings.HasPrefix(got, "Error: ") {
			t.Fatalf("error payload %#v message = %q, want Error prefix", payload, got)
		}
	}
}

// TestHookDoesNotCallDiscoverSessions enforces that the hook hot path
// never enumerates sessions. We parse the source and walk the AST for
// any reference to "DiscoverSessions".
func TestHookDoesNotCallDiscoverSessions(t *testing.T) {
	src, err := os.ReadFile("hook.go")
	if err != nil {
		t.Fatalf("read hook.go: %v", err)
	}
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, "hook.go", src, 0)
	if err != nil {
		t.Fatalf("parse hook.go: %v", err)
	}
	ast.Inspect(f, func(n ast.Node) bool {
		switch node := n.(type) {
		case *ast.SelectorExpr:
			if node.Sel != nil && node.Sel.Name == "DiscoverSessions" {
				t.Errorf("hook.go references DiscoverSessions at %s", fset.Position(node.Pos()))
			}
		case *ast.Ident:
			if node.Name == "DiscoverSessions" {
				t.Errorf("hook.go references DiscoverSessions at %s", fset.Position(node.Pos()))
			}
		}
		return true
	})
}

// TestRoundTripState writes via UpdateSessionState then loads via
// LoadSessionState. This double-checks the runHook path against the real
// disk-backed store (no fake HookRunner).
func TestHookEndToEndOnDisk(t *testing.T) {
	root := setTestStateRoot(t)
	seedHookSession(t, root, "qm-disk")

	r := defaultHookRunner()
	r.Now = func() time.Time { return time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC) }
	r.LoadTranscriptTail = func(string) ([]byte, error) { return nil, nil }

	for _, step := range []struct {
		action  string
		payload map[string]interface{}
	}{
		{"starting", nil},
		{"working", map[string]interface{}{"prompt": "hi there"}},
		{"tool_start", map[string]interface{}{"tool_name": "Edit", "tool_input": map[string]interface{}{"file_path": "/x/y.go"}}},
		{"tool_end", map[string]interface{}{"tool_name": "Edit"}},
		{"done", nil},
	} {
		var data []byte
		if step.payload != nil {
			data, _ = json.Marshal(step.payload)
		}
		var buf bytes.Buffer
		runHook(r, hookOptions{agent: "claude", action: step.action, session: "qm-disk", stdin: data}, &buf)
		if s := buf.String(); s != "" {
			t.Errorf("step %s stderr: %q", step.action, s)
		}
	}

	ss, err := state.LoadSessionState("qm-disk")
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	if ss.Panes["agent"].State != "done" {
		t.Errorf("final state: %+v", ss.Panes["agent"])
	}
	if _, err := os.Stat(filepath.Join(root, "qm-disk", "state.jsonl")); err != nil {
		t.Errorf("state.jsonl missing: %v", err)
	}
}

// TestHookClaudeWorkingSinceLifecycle exercises all three WorkingSince
// transitions in one test against the Claude hook path, which is
// structurally identical to the Codex and Pi setState branches:
//
//  1. idle → working: WorkingSince is stamped with `now`.
//  2. working → working (PreTool → PostTool roundtrip): WorkingSince is
//     PRESERVED. This is the critical case — every tool event during a
//     turn lands here, and the renderer's duration suffix relies on a
//     stable origin.
//  3. working → done: WorkingSince is cleared back to the zero value.
func TestHookClaudeWorkingSinceLifecycle(t *testing.T) {
	fixedNow := time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC)

	t.Run("first transition stamps WorkingSince", func(t *testing.T) {
		r, rec := newTestRunner(t)
		runHookWithStdin(r, "claude", "working", "qm-abc", map[string]interface{}{"prompt": "go"})
		pane := rec.lastState.Panes["agent"]
		if pane.State != "working" {
			t.Fatalf("state = %q, want working", pane.State)
		}
		if !pane.WorkingSince.Equal(fixedNow) {
			t.Fatalf("WorkingSince = %v, want %v", pane.WorkingSince, fixedNow)
		}
	})

	t.Run("working→working preserves WorkingSince", func(t *testing.T) {
		r, rec := newTestRunner(t)
		// Seed an already-working pane with a prior WorkingSince well
		// before the runner's fixed Now. If the hook overwrote it,
		// pane.WorkingSince would jump to fixedNow.
		prior := fixedNow.Add(-90 * time.Second)
		rec.lastState = &state.SessionState{
			SessionID: "qm-abc",
			Version:   state.SchemaVersion,
			Panes: map[string]state.PaneState{
				"agent": {Role: "agent", Agent: "claude", State: "working", Activity: "Edit: foo.go", Tool: "Edit", LastKind: "PreToolUse", WorkingSince: prior},
			},
		}
		// PostToolUse (working → working) is the everyday case.
		runHookWithStdin(r, "claude", "tool_end", "qm-abc", map[string]interface{}{"tool_name": "Edit"})
		pane := rec.lastState.Panes["agent"]
		if pane.State != "working" {
			t.Fatalf("state = %q, want working", pane.State)
		}
		if !pane.WorkingSince.Equal(prior) {
			t.Fatalf("WorkingSince was clobbered: got %v, want %v (preserved across working→working)", pane.WorkingSince, prior)
		}
	})

	t.Run("working→working backfills missing WorkingSince from prior event", func(t *testing.T) {
		r, rec := newTestRunner(t)
		prior := fixedNow.Add(-5 * time.Minute)
		rec.lastState = &state.SessionState{
			SessionID: "qm-abc",
			Version:   state.SchemaVersion,
			Panes: map[string]state.PaneState{
				"agent": {Role: "agent", Agent: "claude", State: "working", Activity: "Edit: foo.go", Tool: "Edit", LastKind: "PreToolUse", LastEvent: prior},
			},
		}
		// Older state files can already be working with no working_since.
		runHookWithStdin(r, "claude", "tool_end", "qm-abc", map[string]interface{}{"tool_name": "Edit"})
		pane := rec.lastState.Panes["agent"]
		if pane.State != "working" {
			t.Fatalf("state = %q, want working", pane.State)
		}
		if !pane.WorkingSince.Equal(prior) {
			t.Fatalf("WorkingSince = %v, want prior last_event %v", pane.WorkingSince, prior)
		}
	})

	t.Run("state-preserving subagent hook backfills missing WorkingSince", func(t *testing.T) {
		r, rec := newTestRunner(t)
		prior := fixedNow.Add(-7 * time.Minute)
		rec.lastState = &state.SessionState{
			SessionID: "qm-abc",
			Version:   state.SchemaVersion,
			Panes: map[string]state.PaneState{
				"agent": {Role: "agent", Agent: "claude", State: "working", Activity: "Thinking", LastKind: "UserPromptSubmit", LastEvent: prior},
			},
		}
		runHookWithStdin(r, "claude", "tool_start", "qm-abc", map[string]interface{}{
			"agent_id":   "subagent-1",
			"tool_name":  "Read",
			"tool_input": map[string]interface{}{"file_path": "/tmp/foo.go"},
		})
		pane := rec.lastState.Panes["agent"]
		if pane.State != "working" {
			t.Fatalf("state = %q, want working", pane.State)
		}
		if !pane.WorkingSince.Equal(prior) {
			t.Fatalf("WorkingSince = %v, want prior last_event %v", pane.WorkingSince, prior)
		}
		if !pane.LastEvent.Equal(fixedNow) {
			t.Fatalf("LastEvent = %v, want current hook time %v", pane.LastEvent, fixedNow)
		}
	})

	t.Run("working→done clears WorkingSince", func(t *testing.T) {
		r, rec := newTestRunner(t)
		rec.transcriptTail = []byte("ok done")
		prior := fixedNow.Add(-30 * time.Second)
		rec.lastState = &state.SessionState{
			SessionID: "qm-abc",
			Version:   state.SchemaVersion,
			Panes: map[string]state.PaneState{
				"agent": {Role: "agent", Agent: "claude", State: "working", LastKind: "PreToolUse", WorkingSince: prior},
			},
		}
		runHookWithStdin(r, "claude", "done", "qm-abc", map[string]interface{}{
			"transcript_path": filepath.Join(t.TempDir(), "transcript.jsonl"),
		})
		pane := rec.lastState.Panes["agent"]
		if pane.State != "done" {
			t.Fatalf("state = %q, want done", pane.State)
		}
		if !pane.WorkingSince.IsZero() {
			t.Fatalf("WorkingSince = %v, want zero (cleared on leaving working)", pane.WorkingSince)
		}
	})
}

func TestHookWorkingSinceOnlyBackfillWritesState(t *testing.T) {
	fixedNow := time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC)

	cases := []struct {
		name     string
		agent    string
		action   string
		lastKind string
		payload  map[string]interface{}
	}{
		{name: "claude", agent: "claude", action: "tool_end", lastKind: "PostToolUse", payload: map[string]interface{}{"tool_name": "Edit"}},
		{name: "codex", agent: "codex", action: "tool_end", lastKind: "PostToolUse", payload: map[string]interface{}{"tool_name": "Edit"}},
		{name: "pi", agent: "pi", action: "tool_execution_end", lastKind: "tool_execution_end"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes: map[string]state.PaneState{
					"agent": {Role: "agent", Agent: tc.agent, State: "working", LastKind: tc.lastKind, LastEvent: fixedNow},
				},
			}

			runHookWithStdin(r, tc.agent, tc.action, "qm-abc", tc.payload)
			if rec.writeCalls != 1 {
				t.Fatalf("writeCalls = %d, want 1 for WorkingSince-only renderer-visible change", rec.writeCalls)
			}
			pane := rec.lastState.Panes["agent"]
			if !pane.WorkingSince.Equal(fixedNow) {
				t.Fatalf("WorkingSince = %v, want %v", pane.WorkingSince, fixedNow)
			}
		})
	}
}

func TestHookClaudeSubagentsCountRunningChildrenUntilTheyStop(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "claude", State: "working"},
		},
	}
	start := func(agentID, agentType string) {
		runHookWithStdin(r, "claude", "subagent_start", "qm-abc", map[string]interface{}{"agent_id": agentID, "agent_type": agentType})
	}
	stop := func(agentID string) {
		runHookWithStdin(r, "claude", "subagent_stop", "qm-abc", map[string]interface{}{"agent_id": agentID, "agent_type": "general-purpose"})
	}
	running := func() int { return len(rec.lastState.Panes["agent"].ActiveSubagents) }
	expectRunning := func(want int, step string) {
		t.Helper()
		if got := running(); got != want {
			t.Fatalf("%s: running sub-agents = %d, want %d", step, got, want)
		}
	}
	start("task-1", "general-purpose")
	start("task-2", "general-purpose")
	expectRunning(2, "two starts")
	stop("helper-9")
	expectRunning(2, "a stop with no matching start")
	start("helper-10", "internal")
	expectRunning(2, "an internal helper start")
	stop("task-1")
	expectRunning(1, "one stop")
	stop("task-2")
	expectRunning(0, "the last stop")
}

func TestHookClaudeSessionStartAndStopClearRunningSubagents(t *testing.T) {
	r, rec := newTestRunner(t)
	running := func() int { return len(rec.lastState.Panes["agent"].ActiveSubagents) }
	seed := func(phase string) {
		rec.lastState = &state.SessionState{
			SessionID: "qm-abc",
			Version:   state.SchemaVersion,
			Panes: map[string]state.PaneState{
				"agent": {
					Role:                    "agent",
					Agent:                   "claude",
					State:                   phase,
					ActiveSubagents:         map[string]string{"task-1": "general-purpose"},
					ActiveSubagentStartedAt: map[string]time.Time{"task-1": time.Now()},
				},
			},
		}
	}
	seed("done")
	runHookWithStdin(r, "claude", "done", "qm-abc", map[string]interface{}{})
	if got := running(); got != 1 {
		t.Fatalf("a finished turn cleared the running sub-agents: %d left, want 1", got)
	}
	seed("working")
	runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{})
	if got := running(); got != 0 {
		t.Fatalf("session start left %d running sub-agents, want 0", got)
	}
	seed("working")
	runHookWithStdin(r, "claude", "stopped", "qm-abc", map[string]interface{}{})
	if got := running(); got != 0 {
		t.Fatalf("session stop left %d running sub-agents, want 0", got)
	}
}

func TestHookPiThinkingIsRedactedOnThePlateAndFeed(t *testing.T) {
	t.Setenv("QUESTMASTER_TMUX_SERVER", "dev_previous")
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	t.Setenv("QUESTMASTER_SESSION", "qm-pi-thinker")
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new state store: %v", err)
	}
	createFeedManifests(t, store, "qm-master", "qm-pi-thinker")
	chatAt := time.Date(2026, 12, 2, 9, 0, 0, 0, time.UTC)
	if err := state.UpdateAndLogAt(root, "qm-pi-thinker", &state.StateEvent{Ts: chatAt, Action: "seed"}, func(ss *state.SessionState) bool {
		ss.Panes["agent"] = state.PaneState{Role: "agent", Agent: "pi", State: "working", Activity: "bash: go test", LastChatAt: chatAt, Narration: "Running tests."}
		return true
	}); err != nil {
		t.Fatalf("seed worker state: %v", err)
	}
	before, err := state.LoadSessionStateAt(root, "qm-pi-thinker")
	if err != nil {
		t.Fatal(err)
	}

	thought := "I should read the token. API_KEY=sk-secret-value is set.\n\nThen run the tests."
	input, err := json.Marshal(map[string]interface{}{"events": []interface{}{
		map[string]interface{}{"action": "thinking", "payload": map[string]interface{}{
			"session_id": "qm-pi-thinker", "message": map[string]interface{}{"role": "assistant", "content": thought},
		}},
		map[string]interface{}{"action": "thinking", "payload": map[string]interface{}{
			"session_id": "qm-pi-thinker", "message": map[string]interface{}{"role": "assistant", "content": "   "},
		}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	var stderr bytes.Buffer
	if err := executeWithArgs([]string{"hook", "pi", "batch"}, bytes.NewReader(input), &bytes.Buffer{}, &stderr, func() *cobra.Command { return NewRootCmd() }); err != nil {
		t.Fatalf("execute hook: %v", err)
	}
	if stderr.Len() != 0 {
		t.Fatalf("hook stderr: %q", stderr.String())
	}

	after, err := state.LoadSessionStateAt(root, "qm-pi-thinker")
	if err != nil {
		t.Fatal(err)
	}
	pane := after.Panes["agent"]
	if !pane.LastChatAt.After(before.Panes["agent"].LastChatAt) || !strings.Contains(pane.Narration, "Then run the tests.") || strings.Contains(pane.Narration, "sk-secret-value") {
		t.Fatalf("thinking did not reach the plate, redacted:\nbefore %+v\nafter  %+v", before.Panes["agent"], pane)
	}

	app, err := workerfeed.ReadSince(root, "qm-master", nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, entry := range app.Entries {
		if entry.Kind == workerfeed.KindThinking {
			t.Fatalf("thinking reached the app feed: %#v", entry)
		}
	}
	history, err := workerfeed.ReadHistory(root, "qm-master", "qm-pi-thinker", "", 10)
	if err != nil {
		t.Fatal(err)
	}
	var thinking []workerfeed.Entry
	for _, entry := range history.Entries {
		if entry.Kind == workerfeed.KindThinking {
			thinking = append(thinking, entry)
		}
	}
	if len(thinking) != 1 {
		t.Fatalf("thinking entries = %#v, want the one non-empty block", history.Entries)
	}
	if strings.Contains(thinking[0].Text, "sk-secret-value") || !strings.Contains(thinking[0].Text, "Then run the tests.") {
		t.Fatalf("thinking text = %q, want the block with the credential redacted", thinking[0].Text)
	}
}
