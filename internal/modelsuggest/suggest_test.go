package modelsuggest

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/state"
)

func testCatalog(t *testing.T) Catalog {
	t.Helper()
	catalog, err := distillCatalog([]byte(upstreamFixture), time.Unix(0, 0))
	if err != nil {
		t.Fatalf("distill catalog: %v", err)
	}
	return catalog
}

func ids(models []Model) []string {
	out := make([]string, 0, len(models))
	for _, model := range models {
		out = append(out, model.ID)
	}
	return out
}

func modelsWithIDs(ids []string) []Model {
	models := make([]Model, 0, len(ids))
	for _, id := range ids {
		models = append(models, Model{ID: id})
	}
	return models
}

// TestQueryNamesEveryEntryItCan covers the display names: the harness's and the
// catalog's reach a recent launch and the configured default too, and a search
// finds a model by its name.
func TestQueryNamesEveryEntryItCan(t *testing.T) {
	t.Parallel()

	store := seedStore(t, []state.AgentManifest{{Name: "claude", Role: "agent", Model: "claude-example-1"}})
	catalog := Catalog{Providers: map[string][]CatalogModel{"anthropic": {{ID: "claude-example-1", Name: "Claude Example One"}}}}
	got := Query(context.Background(), Options{Agent: "claude", Role: agent.RoleMaster, Catalog: catalog, Store: store, Query: "example one"})
	if len(got.Models) != 1 || got.Models[0].Note != "recent" || got.Models[0].Name != "Claude Example One" {
		t.Fatalf("recent model = %+v, want it found by its catalog name", got.Models)
	}

	store = seedStore(t, nil)
	if err := state.NewRoleDefaultsStore(store.Root()).Set("pi", "master", state.RoleDefault{Model: "google/example-2"}); err != nil {
		t.Fatal(err)
	}
	probe := func(context.Context) ([]Model, error) {
		return []Model{{ID: "google/example-1", Name: "Example 1"}, {ID: "google/example-2", Name: "Example 2"}}, nil
	}
	got = Query(context.Background(), Options{Agent: "pi", Role: agent.RoleMaster, Probe: probe, Store: store, Limit: 1})
	if len(got.Models) != 2 || got.Models[0].Name != "Example 1" || got.Models[1].Name != "Example 2" {
		t.Fatalf("Pi models = %+v, want both named, the default past the limit included", got.Models)
	}
}

func TestQueryRendersCatalogInEachHarnessVocabulary(t *testing.T) {
	t.Parallel()

	catalog := testCatalog(t)
	cases := []struct {
		name      string
		agent     string
		role      agent.SessionRole
		wantFirst string
		wantIDs   []string
		absentIDs []string
	}{
		{
			// Claude takes bare concrete ids; no family aliases are offered.
			name:      "claude master",
			agent:     "claude",
			role:      agent.RoleMaster,
			wantFirst: "claude-opus-5",
			wantIDs:   []string{"claude-opus-5", "claude-sonnet-4-6"},
			absentIDs: []string{"anthropic/claude-opus-5", "text-embedding-x"},
		},
		{
			// Codex takes bare OpenAI ids and no aliases.
			name:      "codex worker",
			agent:     "codex",
			role:      agent.RoleWorker,
			wantFirst: "gpt-5.6-terra",
			wantIDs:   []string{"gpt-5.6-terra"},
			absentIDs: []string{"terra", "openai/gpt-5.6-terra", "gpt-image-2"},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()

			got := Query(context.Background(), Options{Agent: tc.agent, Role: tc.role, Catalog: catalog})
			if got.Default != "" {
				t.Errorf("default = %q, want empty with no persisted role default", got.Default)
			}
			if got.Source != SourceCatalog {
				t.Errorf("source = %q, want %q", got.Source, SourceCatalog)
			}
			if len(got.Models) == 0 || got.Models[0].ID != tc.wantFirst {
				t.Fatalf("first model = %v, want %q", ids(got.Models), tc.wantFirst)
			}
			for _, want := range tc.wantIDs {
				if !containsID(got.Models, want) {
					t.Errorf("models %v missing %q", ids(got.Models), want)
				}
			}
			for _, absent := range tc.absentIDs {
				if containsID(got.Models, absent) {
					t.Errorf("models %v should not offer %q", ids(got.Models), absent)
				}
			}
		})
	}
}

func TestPiQueryUsesOnlyNativeAvailableModels(t *testing.T) {
	t.Parallel()

	for _, role := range []agent.SessionRole{agent.RoleMaster, agent.RoleWorker} {
		t.Run(agent.RoleDefaultsKey(role), func(t *testing.T) {
			t.Parallel()
			store := seedStore(t, []state.AgentManifest{{Name: "pi", Role: "agent", Model: "signed-out/old-model"}})
			if err := state.NewRoleDefaultsStore(store.Root()).Set("pi", agent.RoleDefaultsKey(role), state.RoleDefault{Model: "custom-provider/vendor/model:v1"}); err != nil {
				t.Fatal(err)
			}
			available := []string{"anthropic/claude-example", "custom-provider/vendor/model:v1"}
			probe := func(context.Context) ([]Model, error) { return modelsWithIDs(available), nil }
			got := Query(context.Background(), Options{
				Agent: "pi", Role: role, Catalog: testCatalog(t), Probe: probe, Store: store,
			})
			if got.Source != SourceHarness || !slices.Equal(ids(got.Models), available) {
				t.Fatalf("Pi models = %+v, want only its authorized models %v", got, available)
			}
			if got.Default != "custom-provider/vendor/model:v1" {
				t.Fatal("configured default metadata was lost")
			}
			got = Query(context.Background(), Options{Agent: "pi", Role: role, Probe: probe, Query: "claude", Limit: 1})
			if !slices.Equal(ids(got.Models), available[:1]) {
				t.Fatalf("Claude search = %v", ids(got.Models))
			}
			for _, probe := range []Prober{
				func(context.Context) ([]Model, error) { return nil, nil },
				func(context.Context) ([]Model, error) { return nil, fmt.Errorf("Pi unavailable") },
			} {
				got = Query(context.Background(), Options{Agent: "pi", Role: role, Catalog: testCatalog(t), Probe: probe, Store: store})
				if len(got.Models) != 1 || got.Models[0].ID != got.Default || !strings.Contains(got.Models[0].Note, "not reported by Pi") {
					t.Fatalf("signed-out Pi should retain only its labeled configured selection: %+v", got)
				}
			}
		})
	}
}

// TestQueryOffersNoFamilyAliases guards the harness declarations: no built-in
// provider currently offers family aliases (see ModelPolicy.Sources.Aliases),
// so the catalog must never contribute one.
func TestQueryOffersNoFamilyAliases(t *testing.T) {
	t.Parallel()

	got := Query(context.Background(), Options{Agent: "claude", Role: agent.RoleMaster, Catalog: testCatalog(t)})
	for _, model := range got.Models {
		if strings.HasPrefix(model.Note, "alias ·") {
			t.Errorf("models %v should offer no family alias, found one at %q", ids(got.Models), model.ID)
		}
	}
}

// TestQueryEmptyWhenNothingConfiguredAndEveryDynamicSourceIsEmpty guards the
// fully-unconfigured, degraded-mode case: with no persisted role default and
// every dynamic source empty, the list can legitimately be empty — there is
// no hardcoded fallback left to keep it non-blank.
func TestQueryEmptyWhenNothingConfiguredAndEveryDynamicSourceIsEmpty(t *testing.T) {
	t.Parallel()

	probe := func(context.Context) ([]Model, error) {
		return nil, fmt.Errorf("model listing unavailable")
	}
	got := Query(context.Background(), Options{Agent: "claude", Role: agent.RoleMaster, Probe: probe})

	if got.Source != SourceBuiltin {
		t.Errorf("source = %q, want %q", got.Source, SourceBuiltin)
	}
	if got.Default != "" {
		t.Errorf("default = %q, want empty with nothing configured", got.Default)
	}
	if len(got.Models) != 0 {
		t.Errorf("models = %v, want none", ids(got.Models))
	}
}

// TestQueryBackfillsAPersistedDefaultMissingFromEveryOtherSource guards the
// one required (not optional) piece of the removed defaultModels() fallback:
// a persisted override that isn't independently present in recents, the
// catalog, or harness enumeration must still be backfilled as a selectable
// concrete option, or a genuinely configured row could misrender as
// unconfigured.
func TestQueryBackfillsAPersistedDefaultMissingFromEveryOtherSource(t *testing.T) {
	t.Parallel()

	store := seedStore(t, nil)
	if err := state.NewRoleDefaultsStore(store.Root()).Set("claude", "master", state.RoleDefault{Model: "claude-opus-9-unreleased"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}
	probe := func(context.Context) ([]Model, error) {
		return nil, fmt.Errorf("model listing unavailable")
	}
	got := Query(context.Background(), Options{Agent: "claude", Role: agent.RoleMaster, Probe: probe, Store: store})

	if got.Default != "claude-opus-9-unreleased" {
		t.Fatalf("default = %q, want the persisted override", got.Default)
	}
	if count := countID(got.Models, "claude-opus-9-unreleased"); count != 1 {
		t.Fatalf("models %v contains the persisted override %d times, want exactly 1", ids(got.Models), count)
	}
}

// TestQueryReportsThePersistedDefaultReasoningEffort guards the CLI/app's
// only way to discover a role's configured reasoning-effort default:
// Settings persists it alongside the model in the same RoleDefault row, and
// Query must surface both, not just the model.
func TestQueryReportsThePersistedDefaultReasoningEffort(t *testing.T) {
	t.Parallel()

	store := seedStore(t, nil)
	if err := state.NewRoleDefaultsStore(store.Root()).Set("codex", "worker", state.RoleDefault{Model: "gpt-5.6-luna", ReasoningEffort: "xhigh"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}
	got := Query(context.Background(), Options{Agent: "codex", Role: agent.RoleWorker, Store: store})

	if got.DefaultReasoningEffort != "xhigh" {
		t.Fatalf("default reasoning effort = %q, want the persisted override", got.DefaultReasoningEffort)
	}
}

// TestQueryBackfillsAPersistedDefaultPastTheRankingLimit guards the same
// backfill against a second way it can go missing: a full dynamic list that
// already meets Limit before the default is even considered, which would
// otherwise get truncated away right after being appended.
func TestQueryBackfillsAPersistedDefaultPastTheRankingLimit(t *testing.T) {
	t.Parallel()

	store := seedStore(t, []state.AgentManifest{
		{Name: "claude", Role: "agent", Model: "claude-opus-5"},
		{Name: "claude", Role: "agent", Model: "claude-sonnet-5"},
	})
	if err := state.NewRoleDefaultsStore(store.Root()).Set("claude", "master", state.RoleDefault{Model: "claude-opus-9-unreleased"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}
	probe := func(context.Context) ([]Model, error) {
		return nil, fmt.Errorf("model listing unavailable")
	}
	got := Query(context.Background(), Options{Agent: "claude", Role: agent.RoleMaster, Probe: probe, Store: store, Limit: 2})

	if got.Default != "claude-opus-9-unreleased" {
		t.Fatalf("default = %q, want the persisted override", got.Default)
	}
	if !containsID(got.Models, "claude-opus-9-unreleased") {
		t.Fatalf("models %v missing the persisted override — truncation must not drop it", ids(got.Models))
	}
}

func TestQueryLeadsWithRecentlyLaunchedModels(t *testing.T) {
	t.Parallel()

	store := seedStore(t, []state.AgentManifest{
		{Name: "claude", Role: "agent", Model: "claude-opus-9-unreleased"},
	})
	got := Query(context.Background(), Options{
		Agent:   "claude",
		Role:    agent.RoleMaster,
		Catalog: testCatalog(t),
		Store:   store,
	})

	// A model no catalog knows about is a one-time cost: typed once, offered
	// first from then on.
	if len(got.Models) == 0 || got.Models[0].ID != "claude-opus-9-unreleased" {
		t.Fatalf("models = %v, want the recent model first", ids(got.Models))
	}
	if got.Models[0].Note != "recent" {
		t.Errorf("note = %q, want recent", got.Models[0].Note)
	}
}

// TestQueryDedupsAcrossRecentsAndCatalog guards the merge order itself: recents
// are collected first, so when the same id also appears in the catalog, the
// recents entry (and its "recent" note) must win rather than the list
// carrying the id twice.
func TestQueryDedupsAcrossRecentsAndCatalog(t *testing.T) {
	t.Parallel()

	store := seedStore(t, []state.AgentManifest{
		{Name: "claude", Role: "agent", Model: "claude-opus-5"},
	})
	got := Query(context.Background(), Options{
		Agent:   "claude",
		Role:    agent.RoleMaster,
		Catalog: testCatalog(t),
		Store:   store,
	})

	if count := countID(got.Models, "claude-opus-5"); count != 1 {
		t.Fatalf("models %v contains claude-opus-5 %d times, want exactly 1", ids(got.Models), count)
	}
	if got.Models[0].ID != "claude-opus-5" || got.Models[0].Note != "recent" {
		t.Fatalf("first model = %+v, want claude-opus-5 with the recent note winning", got.Models[0])
	}
}

// TestQueryReportsPersistedRoleDefault guards the one place Default is ever
// set: a persisted state.RoleDefaultsStore entry for this exact agent+role.
// Nothing is reported when nothing is persisted — there is no hardcoded
// fallback to report instead.
func TestQueryIgnoresRemovedRoleDefault(t *testing.T) {
	t.Parallel()

	store := seedStore(t, nil)
	if err := state.NewRoleDefaultsStore(store.Root()).Set("claude", "standalone", state.RoleDefault{Model: "claude-opus-9-unreleased"}); err != nil {
		t.Fatalf("seed old role default: %v", err)
	}

	got := Query(context.Background(), Options{
		Agent:   "claude",
		Role:    agent.RoleMaster,
		Catalog: testCatalog(t),
		Store:   store,
	})
	if got.Default != "" {
		t.Fatalf("master default = %q, want the old role default ignored", got.Default)
	}
}

// Master and worker defaults remain independent.
func TestQueryMasterAndWorkerRoleDefaultsAreIndependent(t *testing.T) {
	t.Parallel()

	store := seedStore(t, nil)
	if err := state.NewRoleDefaultsStore(store.Root()).Set("claude", "worker", state.RoleDefault{Model: "claude-opus-9-unreleased"}); err != nil {
		t.Fatalf("seed worker role default: %v", err)
	}

	master := Query(context.Background(), Options{
		Agent:   "claude",
		Role:    agent.RoleMaster,
		Catalog: testCatalog(t),
		Store:   store,
	})
	if master.Default == "claude-opus-9-unreleased" {
		t.Fatalf("master query picked up the worker-only override: %+v", master)
	}
}

func TestQueryFiltersAndCaps(t *testing.T) {
	t.Parallel()

	catalog := testCatalog(t)

	filtered := Query(context.Background(), Options{Agent: "claude", Role: agent.RoleMaster, Catalog: catalog, Query: "SONNET"})
	if len(filtered.Models) == 0 {
		t.Fatal("filtered models are empty")
	}
	for _, model := range filtered.Models {
		if !strings.Contains(strings.ToLower(model.ID), "sonnet") {
			t.Errorf("model %q does not match the query", model.ID)
		}
	}

	capped := Query(context.Background(), Options{Agent: "claude", Role: agent.RoleMaster, Catalog: catalog, Limit: 2})
	if len(capped.Models) != 2 {
		t.Errorf("capped models = %d, want 2", len(capped.Models))
	}
}

func TestQueryUnknownAgentOffersNothingButFailsSoftly(t *testing.T) {
	t.Parallel()

	got := Query(context.Background(), Options{Agent: "brand-new-harness", Role: agent.RoleMaster, Catalog: testCatalog(t)})
	if got.Default != "" {
		t.Errorf("default = %q, want empty", got.Default)
	}
	if len(got.Models) != 0 {
		t.Errorf("models = %v, want none", ids(got.Models))
	}
}

func TestRecentModelsAreScopedPerAgentAndDeduped(t *testing.T) {
	t.Parallel()

	store := seedStore(t, []state.AgentManifest{
		{Name: "claude", Role: "agent", Model: "claude-opus-5"},
		{Name: "codex", Role: "agent", Model: "gpt-5.6-sol"},
		{Name: "claude", Role: "agent", Model: "claude-opus-5"},
		{Name: "claude", Role: "agent"},
	})

	got := RecentModels(store, "claude", 5)
	if len(got) != 1 || got[0] != "claude-opus-5" {
		t.Errorf("claude recents = %v, want [claude-opus-5]", got)
	}
	if got := RecentModels(store, "codex", 5); len(got) != 1 || got[0] != "gpt-5.6-sol" {
		t.Errorf("codex recents = %v, want [gpt-5.6-sol]", got)
	}
	if got := RecentModels(nil, "claude", 5); got != nil {
		t.Errorf("recents without a store = %v, want nil", got)
	}
}

func TestRoleNamesRoundTrip(t *testing.T) {
	t.Parallel()

	for _, role := range []agent.SessionRole{agent.RoleMaster, agent.RoleWorker} {
		got, err := ParseRole(RoleName(role))
		if err != nil || got != role {
			t.Errorf("ParseRole(RoleName(%v)) = %v", role, got)
		}
	}
	if _, err := ParseRole("standalone"); err == nil {
		t.Error("ParseRole(standalone) succeeded, want role validation error")
	}
	if _, err := ParseRole("agent"); err == nil {
		t.Error("ParseRole(agent) succeeded, want role validation error")
	}
	if got, err := ParseRole(""); err != nil || got != agent.RoleMaster {
		t.Errorf("ParseRole(empty) = %v, want master", got)
	}
}

func containsID(models []Model, id string) bool {
	for _, model := range models {
		if model.ID == id {
			return true
		}
	}
	return false
}

func countID(models []Model, id string) int {
	count := 0
	for _, model := range models {
		if model.ID == id {
			count++
		}
	}
	return count
}

// seedStore writes one session manifest per agent entry, newest last, so
// recents ordering is exercised through the real manifest discovery path.
func seedStore(t *testing.T, agents []state.AgentManifest) *state.Store {
	t.Helper()

	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatalf("create store: %v", err)
	}
	for i, agentManifest := range agents {
		id := fmt.Sprintf("qm-seed-%d", i)
		if err := store.Create(state.Manifest{
			SessionID: id,
			Cwd:       t.TempDir(),
			Agents:    []state.AgentManifest{agentManifest},
		}); err != nil {
			t.Fatalf("create manifest %s: %v", id, err)
		}
	}
	return store
}
