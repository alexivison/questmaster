//go:build linux || darwin

package session

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

func TestSpawn_UsesAgentOnlyLayout(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	svc.Now = func() int64 { return 4444 }
	createTestManifest(t, svc.Store, "qm-master", "master", t.TempDir(), "master")

	result, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{
		Title:    "app-worker",
		Registry: svc.Registry,
	})
	if err != nil {
		t.Fatalf("spawn from app: %v", err)
	}

	assertAgentOnlyLayout(t, runner, result.SessionID)
}

func assertAgentOnlyLayout(t *testing.T, runner *mockRunner, sessionID string) {
	t.Helper()
	if runner.paneRoles[sessionID+":0.0"] != "agent" {
		t.Fatalf("expected agent in pane 0.0, got %q", runner.paneRoles[sessionID+":0.0"])
	}
	if got := runner.paneRoles[sessionID+":0.1"]; got != "" {
		t.Fatalf("unexpected role in pane 0.1: %q", got)
	}
	if got := runner.paneTitles[sessionID+":0.0"]; got == "Tracker" {
		t.Fatalf("layout should not title pane 0.0 as Tracker")
	}
	if runner.hasCall("split-window") {
		t.Fatalf("launch should not split a companion pane, calls=%v", runner.calls)
	}
	if runner.hasCall("resize-pane") {
		t.Fatalf("launch should not resize panes, calls=%v", runner.calls)
	}
	if runner.hasCall("set-hook", "-t", tmux.SessionTarget(sessionID), "client-attached") {
		t.Fatalf("launch should not install client-attached resize hook, calls=%v", runner.calls)
	}
	if runner.hasCall("set-hook", "-t", tmux.SessionTarget(sessionID), "client-resized") {
		t.Fatalf("launch should not install client-resized resize hook, calls=%v", runner.calls)
	}
}

// ---------------------------------------------------------------------------
// Spawn tests
// ---------------------------------------------------------------------------

func TestSpawn_FromMaster(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	counter := int64(5000)
	svc.Now = func() int64 { counter++; return counter }

	cwd := t.TempDir()
	createTestManifest(t, svc.Store, "qm-master", "orch", cwd, "")

	result, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{
		Title: "worker-1",
	})
	if err != nil {
		t.Fatalf("spawn: %v", err)
	}

	// Verify worker registered
	workers, err := svc.Store.GetWorkers("qm-master")
	if err != nil {
		t.Fatalf("get workers: %v", err)
	}
	if len(workers) != 1 || workers[0] != result.SessionID {
		t.Fatalf("expected worker %s, got %v", result.SessionID, workers)
	}

	// Worker inherits master's cwd
	wm, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read worker manifest: %v", err)
	}
	if wm.Cwd != cwd {
		t.Fatalf("expected cwd %s, got %s", cwd, wm.Cwd)
	}
}

// A spawn prompt is the worker's first instructions; a worker spawned without one has
// none to answer.
func TestSpawn_RecordsWhenTheWorkerWasBriefed(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	counter := int64(5100)
	svc.Now = func() int64 { counter++; return counter }
	createTestManifest(t, svc.Store, "qm-master", "orch", t.TempDir(), "")

	for title, prompt := range map[string]string{"briefed": "fix the parser", "unbriefed": ""} {
		before := time.Now().UTC()
		result, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: title, Prompt: prompt})
		if err != nil {
			t.Fatalf("spawn: %v", err)
		}
		ss, err := state.LoadSessionStateAt(svc.Store.Root(), result.SessionID)
		if err != nil {
			t.Fatal(err)
		}
		var briefed time.Time
		if ss != nil {
			briefed = ss.Panes["agent"].BriefedAt
		}
		if briefed.IsZero() != (prompt == "") || prompt != "" && briefed.Before(before) {
			t.Fatalf("prompt %q: briefed %v, spawned from %v", prompt, briefed, before)
		}
	}
}

func TestSpawn_InheritsMasterDisplayColor(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	counter := int64(5050)
	svc.Now = func() int64 { counter++; return counter }

	cwd := t.TempDir()
	createTestManifest(t, svc.Store, "qm-master", "orch", cwd, "master")
	if err := svc.Store.Update("qm-master", func(m *state.Manifest) {
		m.Display = &state.DisplayMetadata{Color: "cyan"}
	}); err != nil {
		t.Fatalf("set master display color: %v", err)
	}

	result, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: "worker-color"})
	if err != nil {
		t.Fatalf("spawn: %v", err)
	}

	wm, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read worker manifest: %v", err)
	}
	if wm.Display == nil {
		t.Fatal("worker display metadata = nil, want inherited color")
	}
	if wm.Display.Color != "cyan" {
		t.Fatalf("worker display.color = %q, want cyan", wm.Display.Color)
	}
}

func TestWorkerStartRequiresExplicitTitleWithinRuneLimit(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name  string
		title string
	}{
		{name: "missing title", title: ""},
		{name: "whitespace title", title: "  \t "},
		{name: "too many ASCII runes", title: strings.Repeat("w", 17)},
		{name: "too many multibyte runes", title: strings.Repeat("界", 17)},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			for _, startDirectly := range []bool{false, true} {
				svc, _ := setupService(t)
				createTestManifest(t, svc.Store, "qm-master", "orch", t.TempDir(), "master")
				opts := StartOpts{Title: tc.title, MasterID: "qm-master", Prompt: "derive a plausible title from this prompt"}
				var err error
				if startDirectly {
					_, err = svc.Start(t.Context(), opts)
				} else {
					_, err = svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: tc.title, Prompt: opts.Prompt})
				}
				if err == nil || !strings.Contains(err.Error(), "worker title") {
					t.Fatalf("startDirectly=%v error = %v, want worker title validation", startDirectly, err)
				}
			}
		})
	}
}

func TestWorkerStartAllowsSixteenUnicodeRunes(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	cwd := t.TempDir()
	createTestManifest(t, svc.Store, "qm-master", "orch", cwd, "master")
	title := strings.Repeat("界", 16)
	result, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: title})
	if err != nil {
		t.Fatalf("spawn with 16-rune title: %v", err)
	}
	manifest, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatal(err)
	}
	if manifest.Title != title {
		t.Fatalf("worker title = %q, want %q", manifest.Title, title)
	}
}

func TestSpawn_ExplicitDisplayColorOverridesMasterDisplayColor(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	counter := int64(5100)
	svc.Now = func() int64 { counter++; return counter }

	cwd := t.TempDir()
	createTestManifest(t, svc.Store, "qm-master", "orch", cwd, "master")
	if err := svc.Store.Update("qm-master", func(m *state.Manifest) {
		m.Display = &state.DisplayMetadata{Color: "cyan"}
	}); err != nil {
		t.Fatalf("set master display color: %v", err)
	}

	result, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{
		Title:        "explicit-color",
		DisplayColor: "pink",
	})
	if err != nil {
		t.Fatalf("spawn: %v", err)
	}

	wm, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read worker manifest: %v", err)
	}
	if wm.Display == nil {
		t.Fatal("worker display metadata = nil, want explicit color")
	}
	if wm.Display.Color != "pink" {
		t.Fatalf("worker display.color = %q, want pink", wm.Display.Color)
	}
	if state.ParseColorStamp(wm.Display.ColorChangedAt).IsZero() {
		t.Fatalf("worker display.color_changed_at = %q, want a real timestamp", wm.Display.ColorChangedAt)
	}
}

func TestSpawn_DoesNotInheritMissingMasterDisplayColor(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	counter := int64(5150)
	svc.Now = func() int64 { counter++; return counter }

	cwd := t.TempDir()
	createTestManifest(t, svc.Store, "qm-master", "orch", cwd, "master")

	result, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: "worker-no-color"})
	if err != nil {
		t.Fatalf("spawn: %v", err)
	}

	wm, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read worker manifest: %v", err)
	}
	if wm.Display != nil {
		t.Fatalf("worker display metadata = %#v, want nil when master has no display color", wm.Display)
	}
}

// TestSpawn_SeedsStartingStateForCodex verifies that spawning a codex
// worker pre-populates state.json with State="starting" and
// Activity="started" for the agent pane, so the tracker never renders
// "unknown" in the gap between spawn and the SessionStart hook.
func TestSpawn_SeedsStartingStateForCodex(t *testing.T) {
	svc, _ := setupService(t)
	setTestStateRoot(t, t.TempDir())
	counter := int64(5500)
	svc.Now = func() int64 { counter++; return counter }

	cwd := t.TempDir()
	createTestManifest(t, svc.Store, "qm-master", "orch", cwd, "master")
	if err := svc.Store.Update("qm-master", func(m *state.Manifest) {
		m.Agents = []state.AgentManifest{{
			Name:   "codex",
			Role:   "agent",
			CLI:    "/bin/sh",
			Window: 0,
		}}
		m.Extra = nil
	}); err != nil {
		t.Fatalf("update master manifest: %v", err)
	}

	result, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: "codex-worker"})
	if err != nil {
		t.Fatalf("spawn: %v", err)
	}

	ss, err := state.LoadSessionState(result.SessionID)
	if err != nil {
		t.Fatalf("load session state: %v", err)
	}
	if ss == nil {
		t.Fatal("expected seeded state.json, got nil")
	}
	pane, ok := ss.Panes["agent"]
	if !ok {
		t.Fatalf("expected agent pane in seeded state, got %+v", ss.Panes)
	}
	if pane.State != "starting" {
		t.Errorf("agent State = %q, want \"starting\"", pane.State)
	}
	if pane.Activity != "started" {
		t.Errorf("agent Activity = %q, want \"started\"", pane.Activity)
	}
	if pane.Agent != "codex" {
		t.Errorf("agent Agent = %q, want \"codex\"", pane.Agent)
	}
}

func TestSpawn_FromMasterPassesPromptAsFirstTurn(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	counter := int64(5100)
	svc.Now = func() int64 { counter++; return counter }

	cwd := t.TempDir()
	createTestManifest(t, svc.Store, "qm-master", "orch", cwd, "master")

	task := "inspect the worker startup flow"
	result, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{
		Title:  "worker-1",
		Prompt: task,
	})
	if err != nil {
		t.Fatalf("spawn: %v", err)
	}

	wm, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read worker manifest: %v", err)
	}
	if got := wm.ExtraString("initial_prompt"); got != task {
		t.Fatalf("initial_prompt: got %q, want %q", got, task)
	}

	var launch string
	for _, call := range runner.calls {
		for _, arg := range call.args {
			if strings.Contains(arg, task) {
				launch = arg
				break
			}
		}
	}
	if launch == "" {
		t.Fatal("expected worker launch command containing prompt")
	}
	if !strings.Contains(launch, strings.Trim(config.ShellQuote(agent.NewClaude(agent.AgentConfig{}).WorkerPrompt()), "'")) {
		t.Fatalf("expected worker launch command to include worker system prompt, got %q", launch)
	}
	if !strings.Contains(launch, "--prompt '"+task+"'") {
		t.Fatalf("expected worker prompt as the launcher's first user turn, got %q", launch)
	}
	if strings.Count(launch, task) != 1 {
		t.Fatalf("expected worker prompt exactly once in launch command, got %q", launch)
	}
}

// A spawn prompt stays in the worker feed as instructions but does not set the
// exchange; only the master's later message does.
func TestSpawn_PromptLeavesExchangeUntilMasterRelays(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	counter := int64(5200)
	svc.Now = func() int64 { counter++; return counter }
	masterID := "qm-master"
	createTestManifest(t, svc.Store, masterID, "orch", t.TempDir(), "master")

	prompt := "inspect the worker startup flow"
	result, err := svc.Spawn(t.Context(), masterID, SpawnOpts{Title: "worker-1", Prompt: prompt})
	if err != nil {
		t.Fatalf("spawn: %v", err)
	}
	requireExchange := func(stage, wantKind string) {
		t.Helper()
		ss, err := state.LoadSessionStateAt(svc.Store.Root(), result.SessionID)
		if err != nil || ss == nil {
			t.Fatalf("%s: load worker state = %v, %v", stage, ss, err)
		}
		pane := ss.Panes["agent"]
		if pane.LastExchangeKind != wantKind {
			t.Fatalf("%s: exchange kind = %q, want %q", stage, pane.LastExchangeKind, wantKind)
		}
		if wantKind != "" && pane.LastExchangeAt.IsZero() {
			t.Fatalf("%s: exchange time is unset for %q", stage, wantKind)
		}
		if wantKind == "" && !pane.LastExchangeAt.IsZero() {
			t.Fatalf("%s: exchange time = %s, want unset", stage, pane.LastExchangeAt)
		}
	}
	requireExchange("after spawn", "")

	page, err := workerfeed.ReadSince(svc.Store.Root(), masterID, nil)
	if err != nil {
		t.Fatalf("read feed after spawn: %v", err)
	}
	if len(page.Entries) != 1 || page.Entries[0].Kind != "instructions" || page.Entries[0].Text != prompt {
		t.Fatalf("feed after spawn = %#v, want one instructions entry for the prompt", page.Entries)
	}

	// The exchange does not depend on the transport. A headless worker takes
	// messages over Claude's own socket, which this test has no process for, so the
	// worker is a TUI worker here and the relay types into the fake pane.
	if err := svc.Store.Update(result.SessionID, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
		t.Fatalf("make the worker a TUI worker: %v", err)
	}
	svc.Router = tmuxroute.New(svc.Store, map[string]*tmux.Client{"questmaster": svc.Client}, func() string { return "questmaster" }, nil)
	// The fake pane is at its prompt, as a worker is when it takes a relay.
	base := runner.fn
	runner.fn = func(ctx context.Context, args ...string) (string, error) {
		if args[0] == "capture-pane" {
			return idleClaudeScreen, nil
		}
		return base(ctx, args...)
	}
	relay := message.NewServiceWithRouter(svc.Store, svc.Router)
	if _, err := relay.RelayFrom(t.Context(), masterID, result.SessionID, "follow up"); err != nil {
		t.Fatalf("relay from master: %v", err)
	}
	requireExchange("after master relay", "instructions")
}

// Spawn threads a persisted role default model (and any --model override) all
// the way through SpawnOpts → StartOpts → CmdOpts → the launched claude
// command. There is no hardcoded fallback anymore, so the "default" case
// seeds one via state.RoleDefaultsStore first.
func TestSpawn_WorkerModelDefaultAndOverride(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	counter := int64(5200)
	svc.Now = func() int64 { counter++; return counter }

	cwd := t.TempDir()
	createTestManifest(t, svc.Store, "qm-master", "orch", cwd, "master")
	if err := state.NewRoleDefaultsStore(svc.Store.Root()).Set("claude", "worker", state.RoleDefault{Model: "sonnet"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}

	defaultTask := "run the default model worker"
	if _, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: "w1", Prompt: defaultTask}); err != nil {
		t.Fatalf("spawn default: %v", err)
	}
	overrideTask := "run the escalated worker"
	if _, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: "w2", Prompt: overrideTask, Model: "opus"}); err != nil {
		t.Fatalf("spawn override: %v", err)
	}

	if def := launchContaining(runner.calls, defaultTask); !strings.Contains(def, "--model 'sonnet'") {
		t.Fatalf("default worker should pin the persisted role default model, got %q", def)
	}
	if over := launchContaining(runner.calls, overrideTask); !strings.Contains(over, "--model 'opus'") {
		t.Fatalf("--model override should thread through spawn, got %q", over)
	}
}

// Spawn threads a persisted role default reasoning effort (and any override)
// all the way through SpawnOpts → StartOpts → CmdOpts → the launched Claude
// command. There is no hardcoded fallback anymore, so the "default" case
// seeds one via state.RoleDefaultsStore first.
func TestSpawn_WorkerReasoningEffortDefaultAndOverride(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	counter := int64(5300)
	svc.Now = func() int64 { counter++; return counter }

	cwd := t.TempDir()
	createTestManifest(t, svc.Store, "qm-master", "orch", cwd, "master")
	if err := state.NewRoleDefaultsStore(svc.Store.Root()).Set("claude", "worker", state.RoleDefault{ReasoningEffort: "xhigh"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}

	defaultTask := "use the default reasoning effort"
	if _, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: "w1", Prompt: defaultTask}); err != nil {
		t.Fatalf("spawn default: %v", err)
	}
	overrideTask := "use lower reasoning effort"
	if _, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: "w2", Prompt: overrideTask, ReasoningEffort: "high"}); err != nil {
		t.Fatalf("spawn override: %v", err)
	}

	if def := launchContaining(runner.calls, defaultTask); !strings.Contains(def, "--effort 'xhigh'") {
		t.Fatalf("default worker should keep the persisted xhigh reasoning, got %q", def)
	}
	if over := launchContaining(runner.calls, overrideTask); !strings.Contains(over, "--effort 'high'") {
		t.Fatalf("--reasoning-effort override should thread through spawn, got %q", over)
	}
}

func launchContaining(calls []callRecord, needle string) string {
	for _, call := range calls {
		for _, arg := range call.args {
			if strings.Contains(arg, needle) {
				return arg
			}
		}
	}
	return ""
}

// Spawn with no flags must inherit the master's agent.
func TestSpawn_FromMasterInheritsAgent(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	counter := int64(6000)
	svc.Now = func() int64 { counter++; return counter }

	cwd := t.TempDir()
	createTestManifest(t, svc.Store, "qm-master", "orch", cwd, "master")
	if err := svc.Store.Update("qm-master", func(m *state.Manifest) {
		m.Agents = []state.AgentManifest{{
			Name:   "codex",
			Role:   "agent",
			CLI:    "/bin/sh",
			Window: 0,
		}}
		m.Extra = nil
	}); err != nil {
		t.Fatalf("update master manifest: %v", err)
	}

	result, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: "wizard-worker"})
	if err != nil {
		t.Fatalf("spawn: %v", err)
	}

	wm, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read worker manifest: %v", err)
	}
	if len(wm.Agents) != 1 {
		t.Fatalf("expected single-agent worker, got %+v", wm.Agents)
	}
	if wm.Agents[0].Role != "agent" || wm.Agents[0].Name != "codex" {
		t.Fatalf("expected codex agent worker, got %+v", wm.Agents[0])
	}
}

func TestSpawn_AgentOverride(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	counter := int64(6100)
	svc.Now = func() int64 { counter++; return counter }

	cwd := t.TempDir()
	createTestManifest(t, svc.Store, "qm-master", "orch", cwd, "master")

	master, err := svc.Store.Read("qm-master")
	if err != nil {
		t.Fatalf("read master: %v", err)
	}
	registry, err := WorkerSpawnRegistryWithBase(master, svc.Registry, &agent.ConfigOverrides{Agent: "codex"})
	if err != nil {
		t.Fatalf("WorkerSpawnRegistry: %v", err)
	}

	result, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{
		Title:    "agent-only",
		Registry: registry,
	})
	if err != nil {
		t.Fatalf("spawn: %v", err)
	}
	wm, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read worker manifest: %v", err)
	}
	if len(wm.Agents) != 1 {
		t.Fatalf("expected single-agent worker, got %+v", wm.Agents)
	}
	if wm.Agents[0].Role != "agent" || wm.Agents[0].Name != "codex" {
		t.Fatalf("expected codex agent, got %+v", wm.Agents[0])
	}
}

func TestSpawn_FromNonMaster(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)

	worker := state.Manifest{TmuxServer: "questmaster", SessionID: "qm-worker", Title: "regular", Cwd: t.TempDir(), Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}}
	worker.SetExtra("parent_session", "qm-parent")
	if err := svc.Store.Create(worker); err != nil {
		t.Fatal(err)
	}

	_, err := svc.Spawn(t.Context(), "qm-worker", SpawnOpts{Title: "x"})
	if err == nil {
		t.Fatal("expected error spawning from non-master")
	}
	if !strings.Contains(err.Error(), "not a master") {
		t.Fatalf("expected 'not a master' error, got: %v", err)
	}
}

func TestSpawn_InvalidMasterID(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)

	_, err := svc.Spawn(t.Context(), "invalid", SpawnOpts{Title: "x"})
	if err == nil {
		t.Fatal("expected error for invalid master ID")
	}
}
