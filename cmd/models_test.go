//go:build linux || darwin

package cmd

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/modelsuggest"
	"github.com/alexivison/questmaster/internal/state"
)

// offlineCatalog keeps these tests off the network: with fetching disabled and
// no cache, suggestions fall back to each harness's declared role defaults,
// which is also the shape a user sees on a plane.
func offlineCatalog(t *testing.T) {
	t.Helper()
	t.Setenv(modelsuggest.CatalogURLEnv, "off")
}

// idleRunner answers every tmux call with empty output: `models` reads no
// tmux state, so nothing should reach it.
func idleRunner() *mockRunner {
	return &mockRunner{fn: func(context.Context, ...string) (string, error) { return "", nil }}
}

// TestModelsCmdJSONReportsRoleDefault guards that the models command reports
// a persisted role default. There is no hardcoded per-harness floor anymore
// — Settings is the sole source of a default — so this seeds one first.
func TestModelsCmdJSONReportsRoleDefault(t *testing.T) {
	offlineCatalog(t)
	store := setupStore(t)
	runner := idleRunner()

	if err := state.NewRoleDefaultsStore(store.Root()).Set("claude", "master", state.RoleDefault{Model: "opus", ReasoningEffort: "high"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}

	out := runCmd(t, store, runner, "agent", "models", "claude", "--role", "master")

	var got modelsuggest.Suggestions
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("decode models JSON: %v\n%s", err, out)
	}
	if got.Agent != "claude" || got.Role != "master" {
		t.Fatalf("suggestions = %+v, want claude/master", got)
	}
	if got.Default != "opus" {
		t.Errorf("default = %q, want the persisted role default opus", got.Default)
	}
	if got.DefaultReasoningEffort != "high" {
		t.Errorf("default reasoning effort = %q, want the persisted role default high", got.DefaultReasoningEffort)
	}
	if !slices.ContainsFunc(got.Models, func(m modelsuggest.Model) bool { return m.ID == "opus" }) {
		t.Errorf("models = %v, want the persisted default backfilled as a selectable option", got.Models)
	}
}

func TestModelsCmdTextAndRecents(t *testing.T) {
	offlineCatalog(t)
	store := setupStore(t)
	runner := idleRunner()

	// A model recorded by an earlier session is offered again even though no
	// catalog and no harness knows it.
	if err := store.Create(state.Manifest{
		SessionID: "qm-recent",
		Cwd:       t.TempDir(),
		Agents:    []state.AgentManifest{{Name: "codex", Role: "agent", Model: "gpt-9-unreleased"}},
	}); err != nil {
		t.Fatalf("create manifest: %v", err)
	}

	if err := state.NewRoleDefaultsStore(store.Root()).Set("codex", "master", state.RoleDefault{Model: "gpt-9-unreleased", ReasoningEffort: "xhigh"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}

	out := runCmd(t, store, runner, "agent", "models", "codex", "--text")
	if !strings.Contains(out, "codex (master)") {
		t.Errorf("text output missing the header:\n%s", out)
	}
	if !strings.Contains(out, "gpt-9-unreleased") {
		t.Errorf("text output missing the recent model:\n%s", out)
	}
	if !strings.Contains(out, "reasoning: xhigh") {
		t.Errorf("text output missing the default reasoning effort:\n%s", out)
	}
}

func TestModelsCmdRequiresAnAgent(t *testing.T) {
	offlineCatalog(t)
	store := setupStore(t)
	runner := idleRunner()

	if _, err := runCmdErr(t, store, runner, "agent", "models"); err == nil {
		t.Fatal("expected an error naming the available agents")
	}
}

func TestModelsCmdHintListsOnlyEnabledAgents(t *testing.T) {
	store := setupStore(t)
	if err := state.NewAgentAvailabilityStore(store.Root()).Set("codex", false); err != nil {
		t.Fatalf("disable codex: %v", err)
	}
	_, err := runCmdErr(t, store, idleRunner(), "agent", "models")
	if err == nil || !strings.Contains(err.Error(), "claude, pi") || strings.Contains(err.Error(), "codex") {
		t.Fatalf("models hint error = %v, want enabled agents only", err)
	}
}

func TestModelsCmdWithAllAgentsDisabledExplainsRecovery(t *testing.T) {
	store := setupStore(t)
	availability := state.NewAgentAvailabilityStore(store.Root())
	for _, name := range agent.Names() {
		if err := availability.Set(name, false); err != nil {
			t.Fatalf("disable %s: %v", name, err)
		}
	}
	_, err := runCmdErr(t, store, idleRunner(), "agent", "models")
	if err == nil || !strings.Contains(err.Error(), "no agents are enabled") || !strings.Contains(err.Error(), "Settings") {
		t.Fatalf("bare models with all agents disabled = %v, want recovery guidance", err)
	}
}

func TestModelsCmdRejectsDisabledAgentBeforeSuggestions(t *testing.T) {
	store := setupStore(t)
	if err := state.NewAgentAvailabilityStore(store.Root()).Set("codex", false); err != nil {
		t.Fatalf("disable codex: %v", err)
	}
	_, err := runCmdErr(t, store, idleRunner(), "agent", "models", "codex")
	if err == nil || !strings.Contains(err.Error(), `agent "codex" is disabled`) {
		t.Fatalf("models for disabled codex = %v, want disabled error", err)
	}
}

func TestModelsCmdRejectsUnsupportedAgentWithSavedDefaults(t *testing.T) {
	offlineCatalog(t)
	store := setupStore(t)
	const name = "retired-agent"
	if err := state.NewRoleDefaultsStore(store.Root()).Set(name, "worker", state.RoleDefault{Model: "example-model"}); err != nil {
		t.Fatal(err)
	}
	availability := state.NewAgentAvailabilityStore(store.Root())
	for _, enabled := range []bool{true, false} {
		if err := availability.Set(name, enabled); err != nil {
			t.Fatal(err)
		}
		_, err := runCmdErr(t, store, idleRunner(), "agent", "models", name, "--role", "worker")
		if err == nil || !strings.Contains(err.Error(), "unknown agent") {
			t.Fatalf("models for unsupported agent with enabled=%t: %v, want unknown agent", enabled, err)
		}
	}
}

func TestModelsCmdDoesNotProbeDisabledHarness(t *testing.T) {
	store := setupStore(t)
	if err := state.NewAgentAvailabilityStore(store.Root()).Set("pi", false); err != nil {
		t.Fatalf("disable pi: %v", err)
	}
	t.Setenv(modelsuggest.CatalogURLEnv, "off")
	marker := filepath.Join(t.TempDir(), "pi-probed")
	binary := filepath.Join(t.TempDir(), "pi")
	script := "#!/bin/sh\nprintf called > " + strconv.Quote(marker) + "\n"
	if err := os.WriteFile(binary, []byte(script), 0o700); err != nil {
		t.Fatalf("write Pi fixture: %v", err)
	}
	t.Setenv("PI_BIN", binary)
	_, err := runCmdErr(t, store, idleRunner(), "agent", "models", "pi")
	if err == nil || !strings.Contains(err.Error(), "disabled") {
		t.Fatalf("models for disabled Pi = %v, want disabled error", err)
	}
	if _, err := os.Stat(marker); !os.IsNotExist(err) {
		t.Fatalf("Pi probe marker stat = %v, want no harness probe", err)
	}
}

func TestModelsCmdRejectsInvalidRole(t *testing.T) {
	offlineCatalog(t)
	store := setupStore(t)
	runner := idleRunner()

	for _, role := range []string{"wrker", "standalone", "agent"} {
		if _, err := runCmdErr(t, store, runner, "agent", "models", "claude", "--role", role); err == nil {
			t.Fatalf("expected an error for invalid --role %q", role)
		}
	}
}

func TestModelsCmdPiUsesAuthorizedNativeInventory(t *testing.T) {
	binary := filepath.Join(t.TempDir(), "pi")
	script := `#!/bin/sh
[ "$*" = "--mode rpc --no-session --offline" ] || exit 19
cat <<'MODELS'
{"type":"response","command":"get_available_models","success":true,"data":{"models":[{"id":"claude-example","name":"Claude Example","provider":"anthropic"},{"id":"vendor/custom-model","provider":"custom-host"}]}}
MODELS
`
	if err := os.WriteFile(binary, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PI_BIN", binary)
	store := setupStore(t)
	modelsCatalogFetch = func(context.Context, string) ([]byte, error) {
		t.Error("Pi fetched an external catalog")
		return nil, nil
	}
	t.Cleanup(func() { modelsCatalogFetch = nil })
	for _, role := range []string{"master", "worker"} {
		out := runCmd(t, store, idleRunner(), "agent", "models", "pi", "--role", role, "--query", "claude", "--refresh")
		var got modelsuggest.Suggestions
		if err := json.Unmarshal([]byte(out), &got); err != nil {
			t.Fatal(err)
		}
		if got.Source != modelsuggest.SourceHarness || len(got.Models) != 1 || got.Models[0].ID != "anthropic/claude-example" || got.Models[0].Name != "Claude Example" {
			t.Fatalf("Pi %s models = %+v", role, got)
		}
	}
}

// minimalCatalogFixture is a fetch response just large enough for
// distillCatalog to keep one model: tool-calling, text output.
const minimalCatalogFixture = `{
  "anthropic": {
    "id": "anthropic",
    "models": {
      "claude-opus-5": {
        "id": "claude-opus-5",
        "name": "Claude Opus 5",
        "family": "claude-opus",
        "release_date": "2026-01-01",
        "tool_call": true,
        "modalities": {"output": ["text"]}
      }
    }
  }
}`

// TestModelsCmdRefreshForcesRefetchPastFreshCache proves --refresh at the CLI
// layer, not just at modelsuggest.LoadCatalog's own level: a second `models`
// call without --refresh must reuse the cache seeded by the first (no new
// fetch), while --refresh must force a new fetch even though the cache is
// still fresh. modelsCatalogFetch substitutes for the network entirely, so
// this never reaches models.dev.
func TestModelsCmdRefreshForcesRefetchPastFreshCache(t *testing.T) {
	// Deliberately not offlineCatalog(t): this test needs fetching enabled,
	// just pointed at a stub instead of the network.
	store := setupStore(t)
	runner := idleRunner()

	calls := 0
	modelsCatalogFetch = func(context.Context, string) ([]byte, error) {
		calls++
		return []byte(minimalCatalogFixture), nil
	}
	t.Cleanup(func() { modelsCatalogFetch = nil })

	runCmd(t, store, runner, "agent", "models", "claude")
	if calls != 1 {
		t.Fatalf("fetch calls after first run = %d, want 1", calls)
	}

	runCmd(t, store, runner, "agent", "models", "claude")
	if calls != 1 {
		t.Fatalf("fetch calls after a second run with no --refresh = %d, want 1 (cache still fresh)", calls)
	}

	runCmd(t, store, runner, "agent", "models", "claude", "--refresh")
	if calls != 2 {
		t.Fatalf("fetch calls after --refresh = %d, want 2 (refresh bypasses the fresh cache)", calls)
	}
}
