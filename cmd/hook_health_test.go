package cmd

import (
	"os"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

func TestSessionHealthFollowsNativeConversation(t *testing.T) {
	for _, tc := range []struct{ agent, replacementAction string }{
		{"claude", "starting"},
		{"codex", "working"},
	} {
		t.Run(tc.agent, func(t *testing.T) {
			const id = "qm-health"
			agent := tc.agent
			root := setTestStateRoot(t)
			t.Setenv("CODEX_THREAD_ID", "")
			store := state.OpenStore(root)
			if err := store.Create(state.Manifest{
				SessionID: id, TmuxServer: "dev_previous",
				Agents: []state.AgentManifest{{Name: agent, Role: "agent"}},
			}); err != nil {
				t.Fatal(err)
			}
			runner := newHookRunner(store, &tmuxEnvStub{})
			now := time.Now().UTC()
			start := now
			runner.Now = func() time.Time { return now }
			fire := func(action string, payload map[string]interface{}) {
				t.Helper()
				now = now.Add(time.Second)
				if stderr := runHookWithStdin(runner, agent, action, id, payload); stderr != "" {
					t.Fatalf("%s: %s", action, stderr)
				}
			}
			load := func() *state.SessionState {
				t.Helper()
				ss, err := state.LoadSessionStateAt(root, id)
				if err != nil || ss == nil {
					t.Fatalf("load state: %v", err)
				}
				return ss
			}

			fire("starting", map[string]interface{}{"source": "startup", "session_id": "old-context"})
			fire("working", map[string]interface{}{"session_id": "old-context"})
			before := load()
			fire("compacted", map[string]interface{}{
				"session_id": "old-context", "trigger": "manual", "compact_summary": "Private compaction summary",
			})
			firstCompacted := load()
			if !reflect.DeepEqual(before.Panes, firstCompacted.Panes) {
				t.Fatal("compaction changed pane state")
			}
			fire("starting", map[string]interface{}{"source": "compact", "session_id": "old-context"})
			fire("compacted", map[string]interface{}{"session_id": "old-context", "trigger": "auto"})
			lastCompactionAt := now
			fire("compacted", map[string]interface{}{"session_id": "old-context", "agent_id": "child-agent"})
			fire("compacted", map[string]interface{}{"session_id": "unrelated-context"})
			fire("starting", map[string]interface{}{"source": "resume", "session_id": "old-context"})

			health := load().Health
			if health.ID != "old-context" || health.Compactions != 2 || health.AutomaticCompactions != 1 ||
				!health.LastCompactionAt.Equal(lastCompactionAt) || !health.LastAutomaticCompactionAt.Equal(lastCompactionAt) ||
				!health.ObservedSince.Equal(start.Add(time.Second)) || !health.LastStartedAt.Equal(now) {
				t.Fatalf("resumed health = %+v", health)
			}
			log, err := os.ReadFile(state.SessionStateLogPath(root, id))
			if err != nil || strings.Contains(string(log), "Private compaction summary") {
				t.Fatalf("compaction summary leaked to state log or log could not be read: %v", err)
			}

			client := tmux.NewClient(allPassRunner())
			router := tmuxroute.New(store, map[string]*tmux.Client{"dev_previous": client}, func() string { return "dev_previous" }, nil)
			status, err := collectStatusRouted(t.Context(), store, router, id)
			if err != nil || status.Health.CreatedAt == "" || status.Health.Conversation != health.ConversationHealth {
				t.Fatalf("status health = %+v, err = %v", status.Health, err)
			}

			if err := store.ResetHandoffActivity(t.Context(), id, agent); err != nil {
				t.Fatal(err)
			}
			if healthAfterPreparation := load().Health; healthAfterPreparation != health {
				t.Fatalf("health after handoff preparation = %+v, want %+v", healthAfterPreparation, health)
			}
			const launchID = "replacement-launch"
			if err := store.Update(id, func(m *state.Manifest) { m.AgentLaunchID = launchID }); err != nil {
				t.Fatal(err)
			}
			t.Setenv(state.AgentLaunchEnv, launchID)
			fire(tc.replacementAction, map[string]interface{}{"source": "startup", "session_id": "fresh-context"})
			replacementAt := now
			fire("compacted", map[string]interface{}{"session_id": "old-context"})
			health = load().Health
			if health.ID != "fresh-context" || health.Compactions != 0 || health.AutomaticCompactions != 0 ||
				!health.LastCompactionAt.IsZero() || !health.LastAutomaticCompactionAt.IsZero() ||
				!health.ObservedSince.Equal(replacementAt) {
				t.Fatalf("replacement health = %+v", health)
			}
		})
	}
}

func TestPiBatchedSessionHealth(t *testing.T) {
	runner, rec := newTestRunner(t)
	batch := func(events ...map[string]interface{}) {
		t.Helper()
		if stderr := runHookWithStdin(runner, "pi", "batch", "qm-health", map[string]interface{}{"events": events}); stderr != "" {
			t.Fatalf("Pi batch: %s", stderr)
		}
	}
	batch(map[string]interface{}{
		"action": "session_start", "payload": map[string]interface{}{
			"pi_session_id": "pi-context", "context": map[string]interface{}{"tokens": 850, "context_window": 1000},
		},
	})
	if usage := rec.lastState.Health.ContextUsage; usage.Tokens != 850 || usage.Window != 1000 {
		t.Fatalf("initial context usage = %+v", usage)
	}
	batch(map[string]interface{}{
		"action": "compacted", "payload": map[string]interface{}{
			"pi_session_id": "pi-context", "compaction_reason": "overflow",
		},
	})
	if health := rec.lastState.Health; health.Compactions != 1 || health.AutomaticCompactions != 1 ||
		!health.ContextUsage.ObservedAt.IsZero() {
		t.Fatalf("compacted health = %+v", health)
	}
	// Pi reported no size for this compaction, so the last sample stands in.
	if health := rec.lastState.Health; health.SummarisedTokens != 850 || health.SizedCompactions != 1 {
		t.Fatalf("summarised after a compaction with no size = %d over %d, want 850 over 1", health.SummarisedTokens, health.SizedCompactions)
	}
	batch(map[string]interface{}{
		"action": "turn_end", "payload": map[string]interface{}{
			"pi_session_id": "pi-context", "context": map[string]interface{}{"tokens": 120, "context_window": 1000},
		},
	})
	if health := rec.lastState.Health; health.Compactions != 1 || health.ContextUsage.Tokens != 120 {
		t.Fatalf("health after new context sample = %+v", health)
	}
	// Pi's own figure for what a compaction summarised wins over the sample.
	batch(map[string]interface{}{
		"action": "compacted", "payload": map[string]interface{}{
			"pi_session_id": "pi-context", "compaction_reason": "manual", "tokens_before": 400,
		},
	})
	if health := rec.lastState.Health; health.Compactions != 2 || health.SummarisedTokens != 1250 || health.SizedCompactions != 2 {
		t.Fatalf("health after a compaction with tokens_before = %+v, want 2 compactions summarising 1250", health)
	}
	// With no sample and no figure, the compaction's size stays unknown: it is
	// scored as one full context.
	batch(map[string]interface{}{
		"action": "compacted", "payload": map[string]interface{}{"pi_session_id": "pi-context", "compaction_reason": "manual"},
	})
	if health := rec.lastState.Health; health.Compactions != 3 || health.SummarisedTokens != 1250 || health.SizedCompactions != 2 {
		t.Fatalf("health after a compaction of unknown size = %+v", health)
	}
}

func TestPiFirstSampleIsTheStart(t *testing.T) {
	runner, rec := newTestRunner(t)
	sample := func(action string, tokens interface{}) {
		t.Helper()
		events := []map[string]interface{}{{"action": action, "payload": map[string]interface{}{
			"pi_session_id": "pi-start", "context": map[string]interface{}{"tokens": tokens, "context_window": 200000},
		}}}
		if stderr := runHookWithStdin(runner, "pi", "batch", "qm-health", map[string]interface{}{"events": events}); stderr != "" {
			t.Fatalf("Pi batch: %s", stderr)
		}
	}
	// A fresh session has no size until its first response.
	sample("session_start", 0)
	if start := rec.lastState.Health.StartTokens; start != 0 {
		t.Fatalf("start = %d before any response, want none", start)
	}
	sample("turn_end", 15000)
	sample("turn_end", nil)
	sample("turn_end", 42000)
	if health := rec.lastState.Health; health.StartTokens != 15000 || health.ContextUsage.Tokens != 42000 {
		t.Fatalf("start = %d with context %d, want 15000 with 42000", health.StartTokens, health.ContextUsage.Tokens)
	}
}

func TestSessionHealthSizeFollowsTranscript(t *testing.T) {
	claudeLine := func(id string, context, output int64) string {
		return `{"type":"assistant","requestId":"req-` + id + `","message":{"id":"msg-` + id + `","model":"claude-example","usage":{"input_tokens":2,"output_tokens":` +
			strconv.FormatInt(output, 10) + `,"cache_read_input_tokens":` + strconv.FormatInt(context-2, 10) + `,"cache_creation_input_tokens":0}}}` + "\n"
	}
	codexLine := func(total, last int64) string {
		return `{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":` + strconv.FormatInt(total, 10) +
			`,"cached_input_tokens":0,"cache_write_input_tokens":0,"output_tokens":10,"total_tokens":` + strconv.FormatInt(total+10, 10) +
			`},"last_token_usage":{"input_tokens":` + strconv.FormatInt(last, 10) + `},"model_context_window":200000}}}` + "\n"
	}
	for _, tc := range []struct {
		agent string
		line  func(id string, context int64) string
	}{
		{"claude", func(id string, context int64) string { return claudeLine(id, context, 10) }},
		{"codex", func(id string, context int64) string {
			n, _ := strconv.ParseInt(id, 10, 64)
			return codexLine(n*1000, context)
		}},
	} {
		t.Run(tc.agent, func(t *testing.T) {
			const id = "qm-size"
			root := setTestStateRoot(t)
			t.Setenv("CODEX_THREAD_ID", "")
			store := state.OpenStore(root)
			if err := store.Create(state.Manifest{
				SessionID: id, Agents: []state.AgentManifest{{Name: tc.agent, Role: "agent"}},
			}); err != nil {
				t.Fatal(err)
			}
			runner := newHookRunner(store, &tmuxEnvStub{})
			now := time.Now().UTC()
			runner.Now = func() time.Time { return now }
			fire := func(action string, payload map[string]interface{}) {
				t.Helper()
				now = now.Add(time.Second)
				if stderr := runHookWithStdin(runner, tc.agent, action, id, payload); stderr != "" {
					t.Fatalf("%s: %s", action, stderr)
				}
			}
			size := func() state.SessionSize {
				t.Helper()
				ss, err := state.LoadSessionStateAt(root, id)
				if err != nil || ss == nil {
					t.Fatalf("load state: %v", err)
				}
				return ss.Health.Size
			}
			summarised := func() (int64, uint64) {
				t.Helper()
				ss, err := state.LoadSessionStateAt(root, id)
				if err != nil || ss == nil {
					t.Fatalf("load state: %v", err)
				}
				return ss.Health.SummarisedTokens, ss.Health.SizedCompactions
			}
			transcript := filepath.Join(t.TempDir(), "conversation.jsonl")
			if err := os.WriteFile(transcript, []byte(tc.line("1", 5000)), 0o600); err != nil {
				t.Fatal(err)
			}
			hook := func(conversation string) map[string]interface{} {
				return map[string]interface{}{"session_id": conversation, "transcript_path": transcript}
			}

			// Before the conversation is observed, a tool hook measures nothing.
			fire("tool_end", hook("first"))
			if got := size(); got != (state.SessionSize{}) {
				t.Fatalf("size before the conversation started = %+v", got)
			}
			fire("starting", map[string]interface{}{"source": "startup", "session_id": "first", "transcript_path": transcript})
			if got := size(); got.Requests != 1 || got.ContextTokens != 5000 {
				t.Fatalf("size after start = %+v", got)
			}

			ss, err := state.LoadSessionStateAt(root, id)
			if err != nil {
				t.Fatal(err)
			}
			scored := state.SessionHealthFromState(tc.agent, "", ss, state.HealthScoring{Now: now})
			if scored.Score == nil || *scored.Score <= 0 || scored.BudgetTokens == 0 || scored.ScoreReason == "" {
				t.Fatalf("health score = %+v", scored)
			}

			appendTranscript := func(text string) {
				t.Helper()
				f, err := os.OpenFile(transcript, os.O_APPEND|os.O_WRONLY, 0o600)
				if err != nil {
					t.Fatal(err)
				}
				defer f.Close()
				if _, err := f.WriteString(text); err != nil {
					t.Fatal(err)
				}
			}
			appendTranscript(tc.line("2", 7000))
			fire("tool_end", hook("first"))
			if got := size(); got.Requests != 2 || got.ContextTokens != 7000 {
				t.Fatalf("size after a tool hook = %+v", got)
			}
			// A sub-agent's hook, or another conversation's, does not measure.
			appendTranscript(tc.line("3", 9000))
			subagent := hook("first")
			subagent["agent_id"] = "child"
			fire("tool_end", subagent)
			fire("tool_end", hook("unrelated"))
			if got := size(); got.Requests != 2 {
				t.Fatalf("size after foreign hooks = %+v", got)
			}
			// A resume keeps the measurements and reads on from the offset.
			fire("starting", map[string]interface{}{"source": "resume", "session_id": "first", "transcript_path": transcript})
			if got := size(); got.Requests != 3 || got.ContextTokens != 9000 {
				t.Fatalf("size after resume = %+v", got)
			}
			// Compaction clears the context size and keeps the totals.
			fire("compacted", map[string]interface{}{"session_id": "first", "trigger": "auto", "transcript_path": transcript})
			if got := size(); got.ContextTokens != 0 || got.Requests != 3 {
				t.Fatalf("size after compaction = %+v", got)
			}
			// No boundary entry to read: the last context size recorded stands in.
			if tokens, sized := summarised(); tokens != 9000 || sized != 1 {
				t.Fatalf("summarised after compaction = %d over %d compactions, want 9000 over 1", tokens, sized)
			}
			appendTranscript(tc.line("4", 3000))
			fire("tool_end", hook("first"))
			if got := size(); got.Requests != 4 || got.ContextTokens != 3000 {
				t.Fatalf("size after the next request = %+v", got)
			}

			// A handoff's fresh conversation starts new totals from its own file.
			const launchID = "replacement-launch"
			if err := store.Update(id, func(m *state.Manifest) { m.AgentLaunchID = launchID }); err != nil {
				t.Fatal(err)
			}
			t.Setenv(state.AgentLaunchEnv, launchID)
			fresh := filepath.Join(t.TempDir(), "fresh.jsonl")
			if err := os.WriteFile(fresh, []byte(tc.line("1", 1200)), 0o600); err != nil {
				t.Fatal(err)
			}
			fire("starting", map[string]interface{}{"source": "startup", "session_id": "second", "transcript_path": fresh})
			if got := size(); got.Requests != 1 || got.ContextTokens != 1200 {
				t.Fatalf("size after handoff = %+v", got)
			}
			if tokens, sized := summarised(); tokens != 0 || sized != 0 {
				t.Fatalf("summarised after handoff = %d over %d, want a fresh conversation's 0", tokens, sized)
			}
		})
	}
}

func TestSessionHealthSizeIgnoresMissingTranscript(t *testing.T) {
	const id = "qm-size-missing"
	root := setTestStateRoot(t)
	store := state.OpenStore(root)
	if err := store.Create(state.Manifest{SessionID: id, Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}}); err != nil {
		t.Fatal(err)
	}
	runner := newHookRunner(store, &tmuxEnvStub{})
	missing := filepath.Join(t.TempDir(), "missing.jsonl")
	if stderr := runHookWithStdin(runner, "claude", "starting", id, map[string]interface{}{
		"source": "startup", "session_id": "first", "transcript_path": missing,
	}); stderr != "" {
		t.Fatal(stderr)
	}
	ss, err := state.LoadSessionStateAt(root, id)
	if err != nil || ss == nil || ss.Health.ID != "first" || ss.Health.Size != (state.SessionSize{}) {
		t.Fatalf("state = %+v, err = %v", ss, err)
	}
}
