//go:build linux || darwin

package session

import (
	"context"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/repo"
	"github.com/alexivison/questmaster/internal/state"
)

// ---------------------------------------------------------------------------
// Start tests
// ---------------------------------------------------------------------------

func TestStart_TopLevelAgentIsMaster(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	svc.Now = func() int64 { return 1234567890 }

	result, err := svc.Start(t.Context(), StartOpts{
		Title: "test-project",
		Cwd:   t.TempDir(),
	})
	if err != nil {
		t.Fatalf("start: %v", err)
	}

	if result.SessionID != "qm-1234567890" {
		t.Fatalf("unexpected session ID: %s", result.SessionID)
	}

	// Verify tmux session was created
	if !runner.sessions[result.SessionID] {
		t.Fatal("session not created in tmux")
	}

	// Verify manifest was persisted
	m, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	if m.Title != "test-project" {
		t.Fatalf("expected title 'test-project', got %q", m.Title)
	}
	if !result.Master || m.SessionType != "master" {
		t.Fatalf("top-level agent role = master:%v manifest:%q, want master", result.Master, m.SessionType)
	}
	if got := runner.envVars[result.SessionID+":"+state.SessionEnv]; got != result.SessionID {
		t.Fatalf("%s env = %q, want %q", state.SessionEnv, got, result.SessionID)
	}

	if runner.hasCall("set-hook") {
		t.Fatal("per-session cleanup hook installed")
	}
}

func TestStart_PersistsDisplayColor(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	svc.Now = func() int64 { return 1234567892 }

	result, err := svc.Start(t.Context(), StartOpts{
		Title:        "color-test",
		Cwd:          t.TempDir(),
		DisplayColor: "magenta",
	})
	if err != nil {
		t.Fatalf("start: %v", err)
	}

	m, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	if m.Display == nil {
		t.Fatal("manifest display metadata = nil, want persisted color")
	}
	if m.Display.Color != "magenta" {
		t.Fatalf("display.color = %q, want magenta", m.Display.Color)
	}
	if state.ParseColorStamp(m.Display.ColorChangedAt).IsZero() {
		t.Fatalf("display.color_changed_at = %q, want a real timestamp", m.Display.ColorChangedAt)
	}
}

func TestStart_ExplicitDisplayColorSeedsRepoColor(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	svc.Now = func() int64 { return 1234567894 }

	cwd := t.TempDir()
	makeGitDir(t, cwd)
	result, err := svc.Start(t.Context(), StartOpts{
		Title:        "repo-color-test",
		Cwd:          cwd,
		DisplayColor: "orange",
	})
	if err != nil {
		t.Fatalf("start: %v", err)
	}
	if result.SessionID == "" {
		t.Fatal("session ID is empty")
	}

	r, ok := repo.Resolve(cwd)
	if !ok {
		t.Fatalf("resolve %q: not a repo", cwd)
	}
	rc, ok, err := getRepoColor(svc.Store.Root(), r.Identity)
	if err != nil {
		t.Fatalf("get repo color: %v", err)
	}
	if !ok {
		t.Fatal("repo color missing")
	}
	if rc.Color != "orange" {
		t.Fatalf("repo color = %q, want orange", rc.Color)
	}
	if state.ParseColorStamp(rc.UpdatedAt).IsZero() {
		t.Fatalf("repo updated_at = %q, want a real timestamp", rc.UpdatedAt)
	}
}

func TestStart_ExplicitDisplayColorReplacesExistingRepoColor(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	svc.Now = func() int64 { return 1234567895 }

	cwd := t.TempDir()
	makeGitDir(t, cwd)
	r, ok := repo.Resolve(cwd)
	if !ok {
		t.Fatalf("resolve %q: not a repo", cwd)
	}
	repoColors := state.NewRepoColorStore(svc.Store.Root())
	if err := repoColors.Set(r.Identity, "green"); err != nil {
		t.Fatalf("seed repo color: %v", err)
	}

	if _, err := svc.Start(t.Context(), StartOpts{
		Title:        "repo-color-replace-test",
		Cwd:          cwd,
		DisplayColor: "magenta",
	}); err != nil {
		t.Fatalf("start: %v", err)
	}

	colors, err := repoColors.Load()
	rc, ok := colors[r.Identity]
	if err != nil {
		t.Fatalf("get repo color: %v", err)
	}
	if !ok {
		t.Fatal("repo color missing")
	}
	if rc.Color != "magenta" {
		t.Fatalf("repo color = %q, want magenta", rc.Color)
	}
}

func TestStart_DoesNotPersistDefaultDisplayColor(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	svc.Now = func() int64 { return 1234567893 }

	result, err := svc.Start(t.Context(), StartOpts{
		Title: "no-color-test",
		Cwd:   t.TempDir(),
	})
	if err != nil {
		t.Fatalf("start: %v", err)
	}

	m, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	if m.Display == nil || m.Display.Color != "" {
		t.Fatalf("manifest display metadata = %#v, want class metadata without a default color", m.Display)
	}
	if _, err := state.ValidateSessionClass(m.DisplayClass()); err != nil {
		t.Fatalf("manifest class = %q, want a supported class", m.DisplayClass())
	}
}

func TestStart_MasterUsesMasterPrompt(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	svc.Now = func() int64 { return 1234567891 }

	task := "inspect the project session"
	if _, err := svc.Start(t.Context(), StartOpts{
		Title:  "solo",
		Cwd:    t.TempDir(),
		Prompt: task,
	}); err != nil {
		t.Fatalf("start master: %v", err)
	}

	launch := findLaunchArgContaining(runner, task)
	if launch == "" {
		t.Fatal("expected master launch command containing task prompt")
	}
	if !strings.Contains(launch, "This is a master session") {
		t.Fatalf("expected master launch command to include master system prompt, got %q", launch)
	}
	if strings.Contains(launch, "This is a worker session") {
		t.Fatalf("master launch command must not include worker prompt, got %q", launch)
	}
	if strings.Count(launch, task) != 1 {
		t.Fatalf("expected task prompt once in launch command, got %q", launch)
	}
}

// TestStart_RecordsExplicitModelButNotRoleDefault guards the subtlest part of
// model recording: an explicit --model override is stored verbatim in the
// manifest (so modelsuggest's recents source can offer it again), but a
// launch that took its role default records an empty Model — the manifest
// deliberately does not resolve/store the harness's implicit default, only
// what was explicitly asked for.
func TestStart_RecordsExplicitModelButNotRoleDefault(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	svc.Now = func() int64 { return 1234567895 }

	withOverride, err := svc.Start(t.Context(), StartOpts{
		Cwd:   t.TempDir(),
		Model: "claude-opus-9-unreleased",
	})
	if err != nil {
		t.Fatalf("start with model override: %v", err)
	}
	m, err := svc.Store.Read(withOverride.SessionID)
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	if got := manifestAgentModel(m.Agents, "agent"); got != "claude-opus-9-unreleased" {
		t.Fatalf("agent model = %q, want the explicit override recorded verbatim", got)
	}

	svc.Now = func() int64 { return 1234567896 }
	withoutOverride, err := svc.Start(t.Context(), StartOpts{Cwd: t.TempDir()})
	if err != nil {
		t.Fatalf("start without model override: %v", err)
	}
	m, err = svc.Store.Read(withoutOverride.SessionID)
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	if got := manifestAgentModel(m.Agents, "agent"); got != "" {
		t.Fatalf("agent model = %q, want empty for a role-default launch", got)
	}
}

// TestStart_AppliesPersistedRoleDefault guards the launch-time resolution
// order: explicit opts win, then a persisted state.RoleDefaultsStore entry,
// then the harness's own behavior. It must apply to any provider, not just Codex.
func TestStart_AppliesPersistedRoleDefault(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	svc.Now = func() int64 { return 5401 }

	if err := state.NewRoleDefaultsStore(svc.Store.Root()).Set("claude", "master", state.RoleDefault{
		Model:           "claude-opus-9-unreleased",
		ReasoningEffort: "low",
	}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}

	result, err := svc.Start(t.Context(), StartOpts{Cwd: t.TempDir(), Prompt: "use the persisted default"})
	if err != nil {
		t.Fatalf("start: %v", err)
	}

	m, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	if got := manifestAgentModel(m.Agents, "agent"); got != "claude-opus-9-unreleased" {
		t.Fatalf("agent model = %q, want the persisted role default recorded", got)
	}

	launch := launchContaining(runner.calls, "use the persisted default")
	if !strings.Contains(launch, "--model 'claude-opus-9-unreleased'") || !strings.Contains(launch, "--effort 'low'") {
		t.Fatalf("launch should apply the persisted role default, got %q", launch)
	}
}

// TestStart_RoleDefaultsKeepMasterWorkerBucketsAndIgnoreRemovedRole checks
// that master and worker preferences stay separate and old standalone values
// are not read.
func TestStart_RoleDefaultsKeepMasterWorkerBucketsAndIgnoreRemovedRole(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	svc.Now = func() int64 { return 5405 }
	createTestManifest(t, svc.Store, "qm-master", "master", t.TempDir(), "master")

	defaults := state.NewRoleDefaultsStore(svc.Store.Root())
	if err := defaults.Set("claude", "worker", state.RoleDefault{Model: "worker-only-model"}); err != nil {
		t.Fatalf("seed worker role default: %v", err)
	}
	if err := defaults.Set("claude", "standalone", state.RoleDefault{Model: "old-role-model"}); err != nil {
		t.Fatalf("seed old role default: %v", err)
	}

	master, err := svc.Start(t.Context(), StartOpts{Cwd: t.TempDir()})
	if err != nil {
		t.Fatalf("start master: %v", err)
	}
	m, err := svc.Store.Read(master.SessionID)
	if err != nil {
		t.Fatalf("read master manifest: %v", err)
	}
	if got := manifestAgentModel(m.Agents, "agent"); got != "" {
		t.Fatalf("master agent model = %q, want the old role default ignored", got)
	}

	worker, err := svc.Start(t.Context(), StartOpts{Title: "worker-role", Cwd: t.TempDir(), MasterID: "qm-master"})
	if err != nil {
		t.Fatalf("start worker: %v", err)
	}
	m, err = svc.Store.Read(worker.SessionID)
	if err != nil {
		t.Fatalf("read worker manifest: %v", err)
	}
	if got := manifestAgentModel(m.Agents, "agent"); got != "worker-only-model" {
		t.Fatalf("worker agent model = %q, want its own persisted default", got)
	}
}

// TestStart_ExplicitModelOverridesPersistedRoleDefault guards precedence: an
// explicit --model/--reasoning-effort must still win over a persisted default.
func TestStart_ExplicitModelOverridesPersistedRoleDefault(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	svc.Now = func() int64 { return 5402 }

	if err := state.NewRoleDefaultsStore(svc.Store.Root()).Set("claude", "master", state.RoleDefault{
		Model: "claude-opus-9-unreleased",
	}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}

	result, err := svc.Start(t.Context(), StartOpts{Cwd: t.TempDir(), Prompt: "explicit wins", Model: "opus"})
	if err != nil {
		t.Fatalf("start: %v", err)
	}

	m, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	if got := manifestAgentModel(m.Agents, "agent"); got != "opus" {
		t.Fatalf("agent model = %q, want the explicit override, not the persisted default", got)
	}

	launch := launchContaining(runner.calls, "explicit wins")
	if !strings.Contains(launch, "--model 'opus'") {
		t.Fatalf("launch should use the explicit override, got %q", launch)
	}
}

// TestStart_CodexReasoningEffortValidatesAgainstPersistedModel extends
// TestStart_CodexReasoningEffortUsesEffectiveModel's proof to a persisted
// default: reasoning-effort validation must use whatever model actually
// launches, whether that came from an explicit --model or a persisted
// default, not just the harness's hardcoded fallback.
func TestStart_CodexReasoningEffortValidatesAgainstPersistedModel(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	svc.Now = func() int64 { return 5403 }

	registry, err := agent.NewRegistry(&agent.Config{
		Agents: map[string]agent.AgentConfig{"codex": {CLI: "/bin/sh"}},
		Agent:  "codex",
	})
	if err != nil {
		t.Fatalf("NewRegistry: %v", err)
	}
	svc.Registry = registry
	var probedBinary string
	svc.ReasoningEfforts = func(_ context.Context, agentName, model, binary string) []string {
		if agentName == "codex" && model == "gpt-5.4" {
			probedBinary = binary
			return []string{"low", "medium", "high", "xhigh"}
		}
		return nil
	}

	if err := state.NewRoleDefaultsStore(svc.Store.Root()).Set("codex", "master", state.RoleDefault{Model: "gpt-5.4"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}

	started := len(runner.sessions)
	if _, err := svc.Start(t.Context(), StartOpts{Cwd: t.TempDir(), Prompt: "invalid effort for persisted model", ReasoningEffort: "max"}); err == nil ||
		!strings.Contains(err.Error(), "supported: low, medium, high, xhigh") {
		t.Fatalf("Start(persisted gpt-5.4, max) = %v, want a validation error against the persisted model", err)
	}
	if len(runner.sessions) != started {
		t.Fatalf("invalid effort against a persisted model must fail before creating a tmux session: %+v", runner.sessions)
	}
	if probedBinary != "/bin/sh" {
		t.Fatalf("effort probe binary = %q, want configured CLI /bin/sh", probedBinary)
	}
}

func TestStartSkipsHelpOnlyEffortValidation(t *testing.T) {
	t.Parallel()

	for _, agentName := range []string{"claude", "pi"} {
		t.Run(agentName, func(t *testing.T) {
			t.Parallel()
			svc, _ := setupService(t)
			registry, err := agent.NewRegistry(&agent.Config{
				Agents: map[string]agent.AgentConfig{agentName: {CLI: "/bin/sh"}},
				Agent:  agentName,
			})
			if err != nil {
				t.Fatalf("NewRegistry: %v", err)
			}
			svc.Registry = registry
			calls := 0
			svc.ReasoningEfforts = func(context.Context, string, string, string) []string {
				calls++
				return []string{"low"}
			}
			if _, err := svc.Start(t.Context(), StartOpts{
				Cwd:             t.TempDir(),
				Model:           "future-model",
				ReasoningEffort: "unreported",
			}); err != nil {
				t.Fatalf("Start(%s, unreported effort) = %v, want pass-through", agentName, err)
			}
			if calls != 0 {
				t.Fatalf("help-derived effort probes on launch = %d, want 0", calls)
			}
		})
	}
}

func TestStartSkipsDefaultModelEffortValidationWhenModelIsEmpty(t *testing.T) {
	t.Parallel()

	svc, runner := setupService(t)
	registry, err := agent.NewRegistry(&agent.Config{
		Agents: map[string]agent.AgentConfig{"codex": {CLI: "/bin/sh"}},
		Agent:  "codex",
	})
	if err != nil {
		t.Fatalf("NewRegistry: %v", err)
	}
	svc.Registry = registry
	calls := 0
	svc.ReasoningEfforts = func(context.Context, string, string, string) []string {
		calls++
		return []string{"low"}
	}
	result, err := svc.Start(t.Context(), StartOpts{Cwd: t.TempDir(), ReasoningEffort: "custom"})
	if err != nil {
		t.Fatalf("Start(empty model, custom effort) = %v, want pass-through", err)
	}
	if calls != 0 {
		t.Fatalf("default-model effort probes on launch = %d, want 0", calls)
	}
	if launch := findLaunchArgContaining(runner, "custom"); !strings.Contains(launch, `model_reasoning_effort="custom"`) {
		t.Fatalf("unvalidated empty-model effort was not passed through: %q", launch)
	}
	if !runner.sessions[result.SessionID] {
		t.Fatalf("expected tmux session %q", result.SessionID)
	}
}

func TestStart_Master(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	svc.Now = func() int64 { return 9999 }

	result, err := svc.Start(t.Context(), StartOpts{
		Title: "orchestrator",
		Cwd:   t.TempDir(),
	})
	if err != nil {
		t.Fatalf("start master: %v", err)
	}

	m, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	if m.SessionType != "master" {
		t.Fatalf("expected master session type, got %q", m.SessionType)
	}
	if !result.Master {
		t.Fatal("top-level agent result did not mark master")
	}

	assertAgentOnlyLayout(t, runner, result.SessionID)
}

func TestStart_Worker(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	counter := int64(1000)
	svc.Now = func() int64 { counter++; return counter }

	// Create master first
	masterResult, err := svc.Start(t.Context(), StartOpts{
		Title: "master",
		Cwd:   t.TempDir(),
	})
	if err != nil {
		t.Fatalf("start master: %v", err)
	}

	// Start worker with master-id
	workerResult, err := svc.Start(t.Context(), StartOpts{
		Title:    "worker-1",
		Cwd:      t.TempDir(),
		MasterID: masterResult.SessionID,
	})
	if err != nil {
		t.Fatalf("start worker: %v", err)
	}

	// Verify worker registered with master
	workers, err := svc.Store.GetWorkers(masterResult.SessionID)
	if err != nil {
		t.Fatalf("get workers: %v", err)
	}
	if len(workers) != 1 || workers[0] != workerResult.SessionID {
		t.Fatalf("expected worker %s, got %v", workerResult.SessionID, workers)
	}
}

func TestStart_DoesNotLaunchTrackerPane(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	svc.Now = func() int64 { return 4242 }

	result, err := svc.Start(t.Context(), StartOpts{
		Title: "tracker-title",
		Cwd:   t.TempDir(),
	})
	if err != nil {
		t.Fatalf("start: %v", err)
	}

	assertAgentOnlyLayout(t, runner, result.SessionID)
}

func TestStart_UsesAgentOnlyLayout(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	svc.Now = func() int64 { return 4343 }

	result, err := svc.Start(t.Context(), StartOpts{
		Title: "app-session",
		Cwd:   t.TempDir(),
	})
	if err != nil {
		t.Fatalf("start from app: %v", err)
	}

	assertAgentOnlyLayout(t, runner, result.SessionID)
	agentLaunched := false
	for _, call := range runner.calls {
		if len(call.args) > 0 && call.args[0] == "respawn-pane" && flagVal(call.args, "-t") == runner.sessionPane(result.SessionID) {
			agentLaunched = true
			break
		}
	}
	if !agentLaunched {
		t.Fatalf("expected agent to launch in the session's pane, calls=%v", runner.calls)
	}
}

func TestStart_TitledSessionDoesNotSetTmuxWindowName(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	svc.Now = func() int64 { return 4545 }

	result, err := svc.Start(t.Context(), StartOpts{
		Title: "Add GLM 5.2",
		Cwd:   t.TempDir(),
	})
	if err != nil {
		t.Fatalf("start: %v", err)
	}

	m, err := svc.Store.Read(result.SessionID)
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	if m.Title != "Add GLM 5.2" {
		t.Fatalf("title = %q, want original", m.Title)
	}
	if m.WindowName != "" {
		t.Fatalf("window_name = %q, want blank", m.WindowName)
	}
	if got := runner.windowNames[result.SessionID+":0"]; got != "" {
		t.Fatalf("rename-window name = %q, want no custom name", got)
	}
	if got := runner.paneTitles[result.SessionID+":0.0"]; got != "Add GLM 5.2" {
		t.Fatalf("pane title = %q, want session title", got)
	}
	if !runner.hasCall("set-option", "-p", "-t", runner.sessionPane(result.SessionID), "@questmaster_title", "Add GLM 5.2") {
		t.Fatalf("managed pane title option missing: %+v", runner.calls)
	}

	for _, call := range runner.calls {
		if len(call.args) > 0 && call.args[0] == "new-session" {
			if got := flagVal(call.args, "-n"); got != "" {
				t.Fatalf("new-session -n = %q, want omitted", got)
			}
			return
		}
	}
	t.Fatalf("new-session call not found: %+v", runner.calls)
}

// ---------------------------------------------------------------------------
// Start with agent-only layout
// ---------------------------------------------------------------------------

func TestStart_MasterLayoutUsesAgentOnlyPane(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	svc.Now = func() int64 { return 7777 }

	result, err := svc.Start(t.Context(), StartOpts{
		Title: "layout-test",
		Cwd:   t.TempDir(),
	})
	if err != nil {
		t.Fatalf("start: %v", err)
	}

	// Verify session exists
	if !runner.sessions[result.SessionID] {
		t.Fatal("session not created")
	}

	assertAgentOnlyLayout(t, runner, result.SessionID)
	if got := runner.paneRoles[result.SessionID+":1.0"]; got != "" {
		t.Errorf("unexpected extra window role in 1.0: %q", got)
	}
}

// getRepoColor returns a repo's color under root and whether one is set.
func getRepoColor(root, identity string) (state.RepoColor, bool, error) {
	m, err := state.NewRepoColorStore(root).Load()
	rc, ok := m[identity]
	return rc, ok, err
}
