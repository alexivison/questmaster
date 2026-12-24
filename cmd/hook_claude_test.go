package cmd

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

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
	createFeedManifests(t, store, "qm-w1")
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
	createFeedManifests(t, store, "qm-w1")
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
	createFeedManifests(t, store, "qm-w1")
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
	createFeedManifests(t, store, "qm-w1")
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
	createFeedManifests(t, store, "qm-w1")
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
	writeToStore(r, root)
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
	writeToStore(r, root)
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
	if len(tmuxEnv.paneOptionCalls) != 0 {
		t.Fatalf("pane option calls: %+v", tmuxEnv.paneOptionCalls)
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
