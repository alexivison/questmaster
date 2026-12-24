//go:build linux || darwin

package serve

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/modelsuggest"
	"github.com/alexivison/questmaster/internal/state"
)

func TestServerModelsTopicCanReturnFullNativeInventory(t *testing.T) {
	const modelCount = 205
	entries := make([]string, modelCount)
	for i := range entries {
		entries[i] = fmt.Sprintf(`{"id":"model-%03d","name":"Model %d","provider":"example"}`, i, i)
	}
	script := "#!/bin/sh\ncat <<'MODELS'\n" +
		`{"type":"response","command":"get_available_models","success":true,"data":{"models":[` + strings.Join(entries, ",") + "]}}\nMODELS\n"
	pi := filepath.Join(t.TempDir(), "pi")
	if err := os.WriteFile(pi, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PI_BIN", pi)
	t.Setenv("QUESTMASTER_STATE_ROOT", t.TempDir())
	srv := &Server{}
	for _, tc := range []struct {
		name, request string
		wantCount     int
	}{
		{"picker inventory", `{"agent":"pi","role":"worker","limit":20,"all_native":true}`, modelCount},
		{"limited suggestions", `{"agent":"pi","role":"worker","limit":20}`, 20},
	} {
		t.Run(tc.name, func(t *testing.T) {
			response, err := srv.models(t.Context(), Request{Data: json.RawMessage(tc.request)})
			if err != nil {
				t.Fatal(err)
			}
			got := response.(modelsuggest.Suggestions)
			if got.Source != modelsuggest.SourceHarness || len(got.Models) != tc.wantCount {
				t.Fatalf("source = %q, got %d models, want %d native models", got.Source, len(got.Models), tc.wantCount)
			}
		})
	}
}

func TestServerModelsTopicServesSuggestionsForOneAgent(t *testing.T) {
	env := seedServeFixture(t)
	// Never reach the network from a test: with fetching off and no cache,
	// suggestions rely only on recents and the persisted role default —
	// there is no hardcoded per-harness floor anymore.
	t.Setenv(modelsuggest.CatalogURLEnv, "off")
	if err := env.store.Create(state.Manifest{TmuxServer: "dev_previous",
		SessionID: "qm-recent-claude",
		Cwd:       t.TempDir(),
		Agents:    []state.AgentManifest{{Name: "claude", Role: "agent", Model: "claude-opus-9-unreleased"}},
	}); err != nil {
		t.Fatalf("seed recent model: %v", err)
	}
	if err := state.NewRoleDefaultsStore(env.store.Root()).Set("claude", "master", state.RoleDefault{Model: "opus"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}
	srv := &Server{
		Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
	}

	envResp := assertResponseTopic(t, sendRequest(t, srv, map[string]any{
		"id":     "models",
		"method": "models",
		"data":   map[string]any{"agent": "claude", "role": "master"},
	}), "models")
	data, ok := envResp.Data.(map[string]any)
	if !ok {
		t.Fatalf("models data = %#v, want object", envResp.Data)
	}
	if data["agent"] != "claude" || data["role"] != "master" {
		t.Fatalf("models data = %#v, want claude/master", data)
	}
	if data["default"] != "opus" {
		t.Fatalf("models default = %#v, want the persisted role default opus", data["default"])
	}
	models, ok := data["models"].([]any)
	if !ok || len(models) != 2 {
		t.Fatalf("models = %#v, want the recent model plus the backfilled persisted default", data["models"])
	}

	// limit caps the ranked, dynamic part of the list, but the persisted
	// default always survives past it (it's backfilled after truncation) —
	// so limit=1 here still yields 2: the one ranked entry plus the default.
	limited := assertResponseTopic(t, sendRequest(t, srv, map[string]any{
		"id":     "models-limit",
		"method": "models",
		"data":   map[string]any{"agent": "claude", "role": "master", "limit": 1},
	}), "models")
	limitedData, ok := limited.Data.(map[string]any)
	if !ok {
		t.Fatalf("models limit data = %#v, want object", limited.Data)
	}
	limitedModels, ok := limitedData["models"].([]any)
	if !ok || len(limitedModels) != 2 {
		t.Fatalf("models with limit=1 = %#v, want the one ranked entry plus the backfilled default", limitedData["models"])
	}

	// query filters the list: a substring that matches nothing must yield no
	// models, even the backfilled persisted default.
	matched := assertResponseTopic(t, sendRequest(t, srv, map[string]any{
		"id":     "models-query-match",
		"method": "models",
		"data":   map[string]any{"agent": "claude", "role": "master", "query": "unreleased"},
	}), "models")
	matchedData, ok := matched.Data.(map[string]any)
	if !ok {
		t.Fatalf("models query data = %#v, want object", matched.Data)
	}
	matchedModels, _ := matchedData["models"].([]any)
	if len(matchedModels) == 0 {
		t.Fatalf("models query=unreleased = %#v, want at least the recent model", matchedData["models"])
	}

	unmatched := assertResponseTopic(t, sendRequest(t, srv, map[string]any{
		"id":     "models-query-nomatch",
		"method": "models",
		"data":   map[string]any{"agent": "claude", "role": "master", "query": "zzz-does-not-match-anything"},
	}), "models")
	unmatchedData, ok := unmatched.Data.(map[string]any)
	if !ok {
		t.Fatalf("models query data = %#v, want object", unmatched.Data)
	}
	if unmatchedModels, _ := unmatchedData["models"].([]any); len(unmatchedModels) != 0 {
		t.Fatalf("models with a non-matching query = %#v, want none", unmatchedData["models"])
	}

	// refresh must decode without error (its cache-bypass effect is covered
	// at the modelsuggest package level).
	assertResponseTopic(t, sendRequest(t, srv, map[string]any{
		"id":     "models-refresh",
		"method": "models",
		"data":   map[string]any{"agent": "claude", "role": "master", "refresh": true},
	}), "models")

	// A request without an agent is a client error, not an empty list.
	errEnv := sendRequest(t, srv, map[string]any{"id": "models-missing", "method": "models"})
	if errEnv.OK == nil || *errEnv.OK || errEnv.Error == "" {
		t.Fatalf("models without an agent = %#v, want an error envelope", errEnv)
	}
}

func TestServerReasoningEffortsTopicServesLevelsForOneAgentAndModel(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{
		Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ReasoningEfforts: func(_ context.Context, agentName, model string) []string {
			if agentName == "codex" && model == "gpt-6-luna" {
				return []string{"low", "medium", "high", "xhigh", "max"}
			}
			return nil
		},
	}

	if err := state.NewRoleDefaultsStore(env.store.Root()).Set("codex", "master", state.RoleDefault{ReasoningEffort: "xhigh"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}

	envResp := assertResponseTopic(t, sendRequest(t, srv, map[string]any{
		"id":     "reasoning-efforts",
		"method": "reasoning_efforts",
		"data":   map[string]any{"agent": "codex", "role": "master", "model": "gpt-6-luna"},
	}), "reasoning_efforts")
	data, ok := envResp.Data.(map[string]any)
	if !ok {
		t.Fatalf("reasoning_efforts data = %#v, want object", envResp.Data)
	}
	if data["agent"] != "codex" || data["role"] != "master" {
		t.Fatalf("reasoning_efforts data = %#v, want codex/master", data)
	}
	if data["default"] != "xhigh" {
		t.Fatalf("reasoning_efforts default = %#v, want the persisted role default xhigh", data["default"])
	}
	efforts := stringList(data["efforts"])
	if !reflect.DeepEqual(efforts, []string{"low", "medium", "high", "xhigh", "max"}) {
		t.Fatalf("reasoning_efforts efforts = %v, want the reported gpt-6-luna levels", efforts)
	}

	// An unrecognized Codex model has no reported levels and no forced
	// default either.
	unknownResp := assertResponseTopic(t, sendRequest(t, srv, map[string]any{
		"id":     "reasoning-efforts-model-unknown",
		"method": "reasoning_efforts",
		"data":   map[string]any{"agent": "codex", "role": "worker", "model": "example-model"},
	}), "reasoning_efforts")
	unknownData, ok := unknownResp.Data.(map[string]any)
	if !ok {
		t.Fatalf("reasoning_efforts data = %#v, want object", unknownResp.Data)
	}
	if unknownData["default"] != "" {
		t.Fatalf("reasoning_efforts default = %#v, want no configured default", unknownData["default"])
	}
	if len(stringList(unknownData["efforts"])) != 0 {
		t.Fatalf("reasoning_efforts efforts = %#v, want none for an unrecognized Codex model", unknownData["efforts"])
	}

	// A request without an agent is a client error, not an empty list.
	errEnv := sendRequest(t, srv, map[string]any{"id": "reasoning-efforts-missing", "method": "reasoning_efforts"})
	if errEnv.OK == nil || *errEnv.OK || errEnv.Error == "" {
		t.Fatalf("reasoning_efforts without an agent = %#v, want an error envelope", errEnv)
	}
}

// TestServerReasoningEffortsTopicUsesPersistedModelWhenCallerModelIsEmpty
// guards the Settings sheet's first-open request: it fires a row's model and
// reasoning_efforts requests at the same time, so the very first
// reasoning_efforts call for a row goes out with an empty model (the model
// request hasn't resolved yet). If that empty model were read literally,
// model-specific levels would be missing from Efforts even though they are
// exactly the persisted override — reproducing a
// real incident where confirming Settings without touching that row silently
// cleared its already-configured reasoning effort.
func TestServerReasoningEffortsTopicUsesPersistedModelWhenCallerModelIsEmpty(t *testing.T) {
	env := seedServeFixture(t)
	if err := state.NewRoleDefaultsStore(env.store.Root()).Set("codex", "worker", state.RoleDefault{
		Model:           "gpt-5.6-luna",
		ReasoningEffort: "max",
	}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}
	srv := &Server{
		Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ReasoningEfforts: func(_ context.Context, agentName, model string) []string {
			if agentName == "codex" && model == "gpt-5.6-luna" {
				return []string{"low", "medium", "high", "xhigh", "max"}
			}
			return nil
		},
	}

	resp := assertResponseTopic(t, sendRequest(t, srv, map[string]any{
		"id":     "reasoning-efforts-empty-model",
		"method": "reasoning_efforts",
		"data":   map[string]any{"agent": "codex", "role": "worker", "model": ""},
	}), "reasoning_efforts")
	data, ok := resp.Data.(map[string]any)
	if !ok {
		t.Fatalf("reasoning_efforts data = %#v, want object", resp.Data)
	}
	if data["default"] != "max" {
		t.Fatalf("reasoning_efforts default = %#v, want max", data["default"])
	}
	efforts := stringList(data["efforts"])
	if !slices.Contains(efforts, "max") {
		t.Fatalf("reasoning_efforts efforts = %v, want the persisted override's model to shape the list (max present)", efforts)
	}
}

// TestServerModelsAndReasoningEffortsTopicsReflectPersistedRoleDefault guards
// the read side of Settings: once a default is persisted, the same topics the
// New Session sheet already polls must report it, without any wire-shape
// change.
func TestServerModelsAndReasoningEffortsTopicsReflectPersistedRoleDefault(t *testing.T) {
	env := seedServeFixture(t)
	t.Setenv(modelsuggest.CatalogURLEnv, "off")
	if err := state.NewRoleDefaultsStore(env.store.Root()).Set("claude", "worker", state.RoleDefault{
		Model:           "claude-opus-9-unreleased",
		ReasoningEffort: "low",
	}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}
	srv := &Server{
		Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ReasoningEfforts: func(_ context.Context, agentName, _ string) []string {
			if agentName == "claude" {
				return []string{"low", "medium", "high", "xhigh", "max"}
			}
			return nil
		},
	}

	modelsResp := assertResponseTopic(t, sendRequest(t, srv, map[string]any{
		"id":     "models",
		"method": "models",
		"data":   map[string]any{"agent": "claude", "role": "worker"},
	}), "models")
	modelsData, ok := modelsResp.Data.(map[string]any)
	if !ok || modelsData["default"] != "claude-opus-9-unreleased" {
		t.Fatalf("models default = %#v, want the persisted role default", modelsResp.Data)
	}

	effortsResp := assertResponseTopic(t, sendRequest(t, srv, map[string]any{
		"id":     "reasoning-efforts",
		"method": "reasoning_efforts",
		"data":   map[string]any{"agent": "claude", "role": "worker"},
	}), "reasoning_efforts")
	effortsData, ok := effortsResp.Data.(map[string]any)
	if !ok || effortsData["default"] != "low" {
		t.Fatalf("reasoning_efforts default = %#v, want the persisted role default", effortsResp.Data)
	}
}

func TestServerRoleDefaultSetMutationValidatesAndPersists(t *testing.T) {
	env := seedServeFixture(t)
	runner := &recordingMutationRunner{}
	srv := &Server{
		Snapshotter:    testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		MutationRunner: runner,
		ReasoningEfforts: func(_ context.Context, agentName, model string) []string {
			if agentName == "claude" {
				return []string{"low", "medium", "high", "xhigh", "max"}
			}
			if agentName == "codex" && model == "gpt-5.4" {
				return []string{"low", "medium", "high", "xhigh"}
			}
			return nil
		},
	}

	setResp := sendMutation(t, srv, map[string]any{
		"id":     "role-default-set",
		"method": "role_default.set",
		"data": map[string]any{
			"agent":            "claude",
			"role":             "worker",
			"model":            "claude-opus-9-unreleased",
			"reasoning_effort": "low",
		},
	})
	if !envelopeContains(setResp, `"model":"claude-opus-9-unreleased"`) || !envelopeContains(setResp, `"reasoning_effort":"low"`) {
		t.Fatalf("role_default.set response = %#v, want claude-opus-9-unreleased/low", setResp)
	}
	if got := runner.Commands(); len(got) != 0 {
		t.Fatalf("role_default.set should mutate in-process, delegated commands = %#v", got)
	}
	def, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("claude", "worker")
	if err != nil {
		t.Fatalf("get role default: %v", err)
	}
	if !ok || def.Model != "claude-opus-9-unreleased" || def.ReasoningEffort != "low" {
		t.Fatalf("persisted role default = %+v ok=%v, want claude-opus-9-unreleased/low", def, ok)
	}

	// codex's plain gpt-5.4 does not support "max" — the reasoning effort must
	// be validated against the given model before anything is persisted.
	bad := sendRequest(t, srv, map[string]any{
		"id":     "role-default-bad-effort",
		"method": "role_default.set",
		"data": map[string]any{
			"agent":            "codex",
			"role":             "worker",
			"model":            "gpt-5.4",
			"reasoning_effort": "max",
		},
	})
	if bad.Type != "response" || bad.OK == nil || *bad.OK || !strings.Contains(bad.Error, "supported: low, medium, high, xhigh") {
		t.Fatalf("role_default.set with an unsupported effort = %#v, want a validation error", bad)
	}
	if _, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("codex", "worker"); err != nil || ok {
		t.Fatalf("codex worker default after invalid set: ok=%v err=%v, want nothing persisted", ok, err)
	}

	// Sending both fields empty is rejected — there is no more implicit
	// clear now that Settings is the sole source of a default. The prior
	// entry must survive untouched.
	clearResp := sendRequest(t, srv, map[string]any{
		"id":     "role-default-clear",
		"method": "role_default.set",
		"data":   map[string]any{"agent": "claude", "role": "worker"},
	})
	if clearResp.Type != "response" || clearResp.OK == nil || *clearResp.OK || clearResp.Error == "" {
		t.Fatalf("role_default.set with both fields empty = %#v, want a validation error", clearResp)
	}
	if def, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("claude", "worker"); err != nil || !ok || def.Model != "claude-opus-9-unreleased" || def.ReasoningEffort != "low" {
		t.Fatalf("claude worker default after a rejected clear: def=%+v ok=%v err=%v, want the prior entry untouched", def, ok, err)
	}

	// Removed roles are rejected rather than falling back to another bucket.
	removedRole := sendRequest(t, srv, map[string]any{
		"id":     "role-default-set-standalone",
		"method": "role_default.set",
		"data": map[string]any{
			"agent":            "claude",
			"role":             "standalone",
			"model":            "sonnet",
			"reasoning_effort": "medium",
		},
	})
	if removedRole.OK == nil || *removedRole.OK || !strings.Contains(removedRole.Error, "role is required") {
		t.Fatalf("role_default.set with a removed role = %#v, want validation error", removedRole)
	}
	if def, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("claude", "worker"); err != nil || !ok || def.Model != "claude-opus-9-unreleased" {
		t.Fatalf("claude worker default after rejected role: def=%+v ok=%v err=%v, want prior value", def, ok, err)
	}
	if _, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("claude", "standalone"); err != nil || ok {
		t.Fatalf("removed role default persisted: ok=%v err=%v", ok, err)
	}
}

func TestServerRoleDefaultSetClearsCarriedEffortWhenModelChanges(t *testing.T) {
	env := seedServeFixture(t)
	defaults := state.NewRoleDefaultsStore(env.store.Root())
	if err := defaults.Set("codex", "master", state.RoleDefault{Model: "gpt-6-sol", ReasoningEffort: "ultra"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}
	srv := &Server{
		Snapshotter:    testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		MutationRunner: &recordingMutationRunner{},
		ReasoningEfforts: func(_ context.Context, agentName, model string) []string {
			if agentName == "codex" && model == "gpt-6-luna" {
				return []string{"low", "medium", "high", "xhigh", "max"}
			}
			return nil
		},
	}

	response := sendMutation(t, srv, map[string]any{
		"id":     "role-default-model-switch",
		"method": "role_default.set",
		"data": map[string]any{
			"agent":            "codex",
			"role":             "master",
			"model":            "gpt-6-luna",
			"reasoning_effort": "ultra",
		},
	})
	if !envelopeContains(response, `"model":"gpt-6-luna"`) || !envelopeContains(response, `"reasoning_effort":""`) {
		t.Fatalf("role_default.set model switch response = %#v, want gpt-6-luna with cleared effort", response)
	}
	if def, ok, err := defaults.Get("codex", "master"); err != nil || !ok || def.Model != "gpt-6-luna" || def.ReasoningEffort != "" {
		t.Fatalf("persisted role default = %+v ok=%v err=%v, want gpt-6-luna with cleared effort", def, ok, err)
	}
	if err := defaults.Set("codex", "worker", state.RoleDefault{Model: "gpt-6-sol", ReasoningEffort: "ultra"}); err != nil {
		t.Fatalf("seed worker role default: %v", err)
	}
	newEffort := sendRequest(t, srv, map[string]any{
		"id":     "role-default-new-invalid-effort",
		"method": "role_default.set",
		"data": map[string]any{
			"agent":            "codex",
			"role":             "worker",
			"model":            "gpt-6-luna",
			"reasoning_effort": "minimal",
		},
	})
	if newEffort.OK == nil || *newEffort.OK || !strings.Contains(newEffort.Error, "supported: low, medium, high, xhigh, max") {
		t.Fatalf("role_default.set with newly chosen invalid effort = %#v, want validation error", newEffort)
	}
	if def, ok, err := defaults.Get("codex", "worker"); err != nil || !ok || def.Model != "gpt-6-sol" || def.ReasoningEffort != "ultra" {
		t.Fatalf("worker role default = %+v ok=%v err=%v, want original value after rejection", def, ok, err)
	}
}

// TestServerRoleDefaultSetMutationMergesPartialUpdates guards a real bug:
// Set() replaces the whole persisted record, so a caller that sends only
// reasoning_effort (or only model) must not silently wipe the other,
// already-configured field. mutateRoleDefaultSet's own reasoning-effort
// validation already falls back to the persisted model when none is given —
// the write must honor that same merge, not just the validation.
func TestServerRoleDefaultSetMutationMergesPartialUpdates(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{
		Snapshotter:    testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		MutationRunner: &recordingMutationRunner{},
	}

	sendMutation(t, srv, map[string]any{
		"id":     "role-default-set-full",
		"method": "role_default.set",
		"data": map[string]any{
			"agent":            "codex",
			"role":             "master",
			"model":            "gpt-5.6-sol",
			"reasoning_effort": "high",
		},
	})

	effortOnlyResp := sendMutation(t, srv, map[string]any{
		"id":     "role-default-set-effort-only",
		"method": "role_default.set",
		"data":   map[string]any{"agent": "codex", "role": "master", "reasoning_effort": "max"},
	})
	if !envelopeContains(effortOnlyResp, `"model":"gpt-5.6-sol"`) {
		t.Fatalf("role_default.set effort-only response = %#v, want the persisted model still reported", effortOnlyResp)
	}
	if def, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("codex", "master"); err != nil || !ok || def.Model != "gpt-5.6-sol" || def.ReasoningEffort != "max" {
		t.Fatalf("codex master after effort-only update: def=%+v ok=%v err=%v, want model unaffected and effort updated", def, ok, err)
	}

	modelOnlyResp := sendMutation(t, srv, map[string]any{
		"id":     "role-default-set-model-only",
		"method": "role_default.set",
		"data":   map[string]any{"agent": "codex", "role": "master", "model": "gpt-5.6-terra"},
	})
	if !envelopeContains(modelOnlyResp, `"reasoning_effort":"max"`) {
		t.Fatalf("role_default.set model-only response = %#v, want the persisted effort still reported", modelOnlyResp)
	}
	if def, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("codex", "master"); err != nil || !ok || def.Model != "gpt-5.6-terra" || def.ReasoningEffort != "max" {
		t.Fatalf("codex master after model-only update: def=%+v ok=%v err=%v, want effort unaffected and model updated", def, ok, err)
	}
}
