package serve

import (
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func TestHealthSettingsMutationSavesEitherSettingAndRefusesBadInput(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })}
	root := env.store.Root()
	send := func(data map[string]any) Envelope {
		t.Helper()
		return srv.HandleRequest(t.Context(), Request{Method: "health.settings", Data: rawJSON(t, data)})
	}
	saved := func(reply Envelope) HealthSettingsResult {
		t.Helper()
		if reply.OK == nil || !*reply.OK {
			t.Fatalf("health.settings failed: %+v", reply)
		}
		result, ok := reply.Data.(HealthSettingsResult)
		if !ok {
			t.Fatalf("reply data = %#v, want the saved settings", reply.Data)
		}
		return result
	}

	if got := saved(send(map[string]any{"context_limit_tokens": 175000})); got != (HealthSettingsResult{175000, state.DefaultBudgetContexts}) {
		t.Fatalf("limit alone replied %+v", got)
	}
	if got := saved(send(map[string]any{"budget_contexts": 6})); got != (HealthSettingsResult{175000, 6}) {
		t.Fatalf("budget alone replied %+v, want the limit kept", got)
	}
	if got := saved(send(map[string]any{"context_limit_tokens": 300000, "budget_contexts": 3})); got != (HealthSettingsResult{300000, 3}) {
		t.Fatalf("both replied %+v", got)
	}
	if got := state.ReadHealthSettings(root); got != (state.HealthSettings{ContextLimitTokens: 300000, BudgetContexts: 3}) {
		t.Fatalf("saved settings = %+v", got)
	}

	for _, data := range []map[string]any{
		{},
		{"context_limit_tokens": 0}, {"context_limit_tokens": -1}, {"context_limit_tokens": "250000"}, {"context_limit_tokens": nil}, {"context_limit_tokens": 1.5},
		{"budget_contexts": 0}, {"budget_contexts": 11}, {"budget_contexts": -1}, {"budget_contexts": 2.5}, {"budget_contexts": "4"}, {"budget_contexts": nil},
		{"context_limit_tokens": 200000, "budget_contexts": 0},
	} {
		reply := send(data)
		if reply.OK == nil || *reply.OK || strings.TrimSpace(reply.Error) == "" {
			t.Errorf("health.settings %#v = %+v, want a validation error", data, reply)
		}
	}
	if got := state.ReadHealthSettings(root); got != (state.HealthSettings{ContextLimitTokens: 300000, BudgetContexts: 3}) {
		t.Fatalf("a refused request changed the settings to %+v", got)
	}
}

func TestTrackerReportsTheHealthSettingsAndScoresWithThem(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })}
	settings := func() (int64, int) {
		t.Helper()
		tracker, err := srv.Snapshotter.fullTracker()
		if err != nil {
			t.Fatalf("fullTracker: %v", err)
		}
		return tracker.HealthLimitTokens, tracker.HealthBudgetContexts
	}
	if limit, budget := settings(); limit != state.DefaultContextLimitTokens || budget != state.DefaultBudgetContexts {
		t.Fatalf("settings = %d, %d, want the defaults", limit, budget)
	}
	limit := int64(400000)
	budget := 7
	if _, err := state.WriteHealthSettings(env.store.Root(), &limit, &budget); err != nil {
		t.Fatal(err)
	}
	if got, contexts := settings(); got != 400000 || contexts != 7 {
		t.Fatalf("settings = %d, %d after a change, want 400000, 7", got, contexts)
	}
}

func TestFileChangeSourceRebuildsTheTrackerWhenTheHealthLimitChanges(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	source, err := NewFileChangeSource(t.Context(), testSnapshotter(state.OpenStore(root), nil, nil), time.Hour)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	change := source.classify(filepath.Join(root, state.HealthSettingsFile))
	if !change.BroadTracker || !strings.Contains(strings.Join(change.Topics, ","), topicTracker) {
		t.Fatalf("change = %+v, want a broad tracker change", change)
	}
}
