package cmd

import (
	"os"
	"reflect"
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
			status, err := collectStatusRouted(t.Context(), store, client, router, id)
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
	batch(map[string]interface{}{
		"action": "turn_end", "payload": map[string]interface{}{
			"pi_session_id": "pi-context", "context": map[string]interface{}{"tokens": 120, "context_window": 1000},
		},
	})
	if health := rec.lastState.Health; health.Compactions != 1 || health.ContextUsage.Tokens != 120 {
		t.Fatalf("health after new context sample = %+v", health)
	}
}
