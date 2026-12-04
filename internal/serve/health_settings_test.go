package serve

import (
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func TestHealthSettingsMutationSavesTheLimitAndRefusesBadInput(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })}
	root := env.store.Root()
	send := func(data map[string]any) Envelope {
		t.Helper()
		return srv.HandleRequest(t.Context(), Request{Method: "health.settings", Data: rawJSON(t, data)})
	}

	reply := send(map[string]any{"context_limit_tokens": 175000})
	if reply.OK == nil || !*reply.OK {
		t.Fatalf("health.settings failed: %+v", reply)
	}
	if result, ok := reply.Data.(HealthSettingsResult); !ok || result.ContextLimitTokens != 175000 {
		t.Fatalf("reply data = %#v, want the saved limit", reply.Data)
	}
	if got := state.ReadContextLimit(root); got != 175000 {
		t.Fatalf("saved limit = %d, want 175000", got)
	}

	for _, data := range []map[string]any{{}, {"context_limit_tokens": 0}, {"context_limit_tokens": -1}, {"context_limit_tokens": "250000"}, {"context_limit_tokens": nil}, {"context_limit_tokens": 1.5}} {
		reply := send(data)
		if reply.OK == nil || *reply.OK || strings.TrimSpace(reply.Error) == "" {
			t.Errorf("health.settings %#v = %+v, want a validation error", data, reply)
		}
	}
	if got := state.ReadContextLimit(root); got != 175000 {
		t.Fatalf("a refused request changed the limit to %d", got)
	}
}

func TestTrackerReportsTheHealthLimitAndScoresWithIt(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })}
	limit := func() int64 {
		t.Helper()
		tracker, err := srv.Snapshotter.fullTracker()
		if err != nil {
			t.Fatalf("fullTracker: %v", err)
		}
		return tracker.HealthLimitTokens
	}
	if got := limit(); got != state.DefaultContextLimitTokens {
		t.Fatalf("limit = %d, want the default", got)
	}
	if err := state.WriteContextLimit(env.store.Root(), 400000); err != nil {
		t.Fatal(err)
	}
	if got := limit(); got != 400000 {
		t.Fatalf("limit = %d after a change, want 400000", got)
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
