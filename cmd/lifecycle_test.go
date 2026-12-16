//go:build linux || darwin

package cmd

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// allPassRunner returns a mock that accepts any tmux command and reports
// has-session as false (no existing sessions).
func allPassRunner() *mockRunner {
	return &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) > 0 && args[0] == "has-session" {
			return "", &tmux.ExitError{Code: 1, Stderr: "no server running"}
		}
		if len(args) > 0 && args[0] == "list-sessions" {
			return "", &tmux.ExitError{Code: 1, Stderr: "no server running"}
		}
		if len(args) > 0 && args[0] == "new-session" {
			return "%1", nil
		}
		return "", nil
	}}
}

// hasSessionRunner returns a mock where has-session succeeds for the given sessions.
func hasSessionRunner(live ...string) *mockRunner {
	set := make(map[string]bool)
	for _, s := range live {
		set[s] = true
	}
	return &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 3 && args[0] == "has-session" {
			if set[exactSession(args[2])] {
				return "", nil
			}
			return "", &tmux.ExitError{Code: 1}
		}
		if len(args) >= 1 && args[0] == "list-sessions" {
			if len(live) == 0 {
				return "", &tmux.ExitError{Code: 1, Stderr: "no server running"}
			}
			return strings.Join(live, "\n"), nil
		}
		if len(args) >= 1 && args[0] == "new-session" {
			return "%1", nil
		}
		return "", nil
	}}
}

func readOnlyNewManifest(t *testing.T, store *state.Store, exclude ...string) state.Manifest {
	t.Helper()

	ignored := make(map[string]struct{}, len(exclude))
	for _, id := range exclude {
		ignored[id] = struct{}{}
	}

	var ids []string
	entries, err := os.ReadDir(store.Root())
	if err != nil {
		t.Fatalf("ReadDir(%s): %v", store.Root(), err)
	}
	for _, entry := range entries {
		if entry.IsDir() || filepath.Ext(entry.Name()) != ".json" || !state.IsValidSessionID(strings.TrimSuffix(entry.Name(), ".json")) {
			continue
		}
		id := strings.TrimSuffix(entry.Name(), ".json")
		if _, skip := ignored[id]; skip {
			continue
		}
		ids = append(ids, id)
	}
	if len(ids) != 1 {
		t.Fatalf("expected exactly one new manifest, got %v", ids)
	}

	m, err := store.Read(ids[0])
	if err != nil {
		t.Fatalf("Read(%s): %v", ids[0], err)
	}
	return m
}

func manifestResumeID(agents []state.AgentManifest, role string) string {
	for _, spec := range agents {
		if spec.Role == role {
			return spec.ResumeID
		}
	}
	return ""
}

// ---------------------------------------------------------------------------
// start command tests
// ---------------------------------------------------------------------------

func TestStartCmd_RejectsLegacyPrimaryFlag(t *testing.T) {
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	_, err = runCmdErr(t, store, allPassRunner(), "session", "new", "--primary", "codex")
	if err == nil || !strings.Contains(err.Error(), "unknown flag: --primary") {
		t.Fatalf("start --agent error = %v, want unknown flag", err)
	}
}

func TestStartCmd_Basic(t *testing.T) {
	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	prependStubQuestmasterToPath(t)

	out := runCmd(t, store, allPassRunner(), "session", "new", "--cwd", cwd, "test-title")
	var got struct {
		SessionID string `json:"session_id"`
		Cwd       string `json:"cwd"`
		Title     string `json:"title"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("start output is not JSON: %v\n%s", err, out)
	}
	if got.SessionID == "" || got.Cwd != cwd || got.Title != "test-title" {
		t.Fatalf("start JSON mismatch: %#v", got)
	}
}

func TestStartCmd_JSONAndPromptFile(t *testing.T) {
	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	prependStubQuestmasterToPath(t)
	promptPath := filepath.Join(t.TempDir(), "prompt.txt")
	if err := os.WriteFile(promptPath, []byte("inspect the JSON mode"), 0o644); err != nil {
		t.Fatalf("write prompt file: %v", err)
	}

	out := runCmd(t, store, allPassRunner(), "session", "new", "--cwd", cwd, "--prompt-file", promptPath, "json-title")

	var got struct {
		SessionID  string `json:"session_id"`
		RuntimeDir string `json:"runtime_dir"`
		Cwd        string `json:"cwd"`
		Master     bool   `json:"master"`
		Title      string `json:"title"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("start output is not JSON: %v\n%s", err, out)
	}
	if got.SessionID == "" || got.RuntimeDir == "" || got.Cwd != cwd || !got.Master || got.Title != "json-title" {
		t.Fatalf("start JSON mismatch: %#v", got)
	}
	m, err := store.Read(got.SessionID)
	if err != nil {
		t.Fatalf("read created manifest: %v", err)
	}
	if prompt := m.ExtraString("initial_prompt"); prompt != "inspect the JSON mode" {
		t.Fatalf("initial_prompt = %q, want prompt-file content", prompt)
	}
}

func TestStartCmd_RejectsPromptAndPromptFile(t *testing.T) {
	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	promptPath := filepath.Join(t.TempDir(), "prompt.txt")
	if err := os.WriteFile(promptPath, []byte("from file"), 0o644); err != nil {
		t.Fatalf("write prompt file: %v", err)
	}

	_, err := runCmdErr(t, store, allPassRunner(), "session", "new", "--cwd", cwd, "--prompt", "inline", "--prompt-file", promptPath)
	if err == nil || !strings.Contains(err.Error(), "only one of --prompt or --prompt-file") {
		t.Fatalf("start with duplicate prompt sources error = %v", err)
	}
}

func TestStartCmd_RejectsMissingCwd(t *testing.T) {
	store := setupStore(t)
	missing := filepath.Join(t.TempDir(), "missing")
	writeAgentConfig(t, missing)

	_, err := runCmdErr(t, store, allPassRunner(), "session", "new", "--cwd", missing)
	if err == nil || !strings.Contains(err.Error(), "working directory does not exist") {
		t.Fatalf("start with missing cwd error = %v", err)
	}
}

func TestStartCmd_RejectsRemovedNoCompanionFlag(t *testing.T) {
	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)

	_, err := runCmdErr(t, store, allPassRunner(),
		"session", "new", "--cwd", cwd, "--agent", "codex", "--no-companion", "solo",
	)
	if err == nil {
		t.Fatal("expected error for removed --no-companion flag")
	}
	if !strings.Contains(err.Error(), "unknown flag") || !strings.Contains(err.Error(), "no-companion") {
		t.Fatalf("expected 'unknown flag --no-companion', got: %v", err)
	}
}

func TestStartCmd_ShellFlagCreatesAgentlessSession(t *testing.T) {
	t.Parallel()

	store := setupStore(t)
	cwd := t.TempDir()

	out := runCmd(t, store, allPassRunner(), "session", "new", "--cwd", cwd, "--shell", "plain")
	var got struct {
		SessionID string `json:"session_id"`
		Cwd       string `json:"cwd"`
		Title     string `json:"title"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("start shell output is not JSON: %v\n%s", err, out)
	}
	if got.SessionID == "" || got.Cwd != cwd || got.Title != "plain" {
		t.Fatalf("start shell JSON mismatch: %#v", got)
	}
	m, err := store.Read(got.SessionID)
	if err != nil {
		t.Fatalf("read created manifest: %v", err)
	}
	if len(m.Agents) != 0 {
		t.Fatalf("shell manifest agents = %+v, want none", m.Agents)
	}
}

func TestStartCmd_RejectsShellConflicts(t *testing.T) {
	t.Parallel()

	tests := map[string][]string{
		"prompt":           {"session", "new", "--shell", "--prompt", "hello"},
		"prompt-file":      {"session", "new", "--shell", "--prompt-file", "-"},
		"agent":            {"session", "new", "--shell", "--agent", "codex"},
		"resume-agent":     {"session", "new", "--shell", "--resume-agent", "abc"},
		"model":            {"session", "new", "--shell", "--model", "gpt-5.6-sol"},
		"reasoning-effort": {"session", "new", "--shell", "--reasoning-effort", "ultra"},
	}
	for name, args := range tests {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			_, err := runCmdInputErr(t, setupStore(t), allPassRunner(), strings.NewReader("prompt"), args...)
			if err == nil || !strings.Contains(err.Error(), "session new --shell") {
				t.Fatalf("start shell conflict error = %v, want session new --shell guard", err)
			}
		})
	}
}

func TestStartCmd_ModelAndReasoningEffortReachAgent(t *testing.T) {
	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	prependStubQuestmasterToPath(t)
	codexHome := t.TempDir()
	if err := os.WriteFile(filepath.Join(codexHome, "models_cache.json"), []byte(`{"models":[{"slug":"gpt-6-luna","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"high"},{"effort":"xhigh"},{"effort":"max"}]}]}`), 0o600); err != nil {
		t.Fatalf("write Codex effort fixture: %v", err)
	}
	t.Setenv("CODEX_HOME", codexHome)

	var calls []string
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		calls = append(calls, strings.Join(args, " "))
		if len(args) > 0 && args[0] == "has-session" {
			return "", &tmux.ExitError{Code: 1}
		}
		if len(args) > 0 && args[0] == "new-session" {
			return "%1", nil
		}
		return "", nil
	}}
	runCmd(t, store, runner, "session", "new", "--cwd", cwd, "--agent", "codex", "--model", "gpt-6-luna", "--reasoning-effort", "max")

	launch := strings.Join(calls, "\n")
	// tmux receives a short command that runs the staged launch script; the
	// script is never run here, so it still holds the full command.
	if _, rest, ok := strings.Cut(launch, "exec /bin/sh '"); ok {
		path, _, _ := strings.Cut(rest, "'")
		script, err := os.ReadFile(path)
		if err != nil {
			t.Fatalf("read the staged launch script: %v", err)
		}
		launch += "\n" + string(script)
	}
	for _, want := range []string{`--config 'model="gpt-6-luna"'`, `model_reasoning_effort="max"`} {
		if !strings.Contains(launch, want) {
			t.Fatalf("start launch missing %q in:\n%s", want, launch)
		}
	}
	if _, err := runCmdErr(t, store, runner, "session", "new", "--cwd", cwd, "--agent", "codex", "--model", "gpt-6-luna", "--reasoning-effort", "minimal"); err == nil || !strings.Contains(err.Error(), "supported: low, medium, high, xhigh, max") {
		t.Fatalf("unsupported Codex effort = %v, want the cache-reported levels", err)
	}
}

func TestStartCmdDoesNotExposeMasterFlag(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	for _, args := range [][]string{{"session", "new", "--master"}, {"session", "new", "--master-id", "qm-master"}} {
		if _, err := runCmdErr(t, store, allPassRunner(), args...); err == nil || !strings.Contains(err.Error(), "unknown flag") {
			t.Fatalf("command %v master flag error = %v, want unknown flag", args, err)
		}
	}
}

func TestSessionCommandsDoNotExposeCompanionFlag(t *testing.T) {
	t.Parallel()

	root := NewRootCmd(
		WithDeps(setupStore(t), tmux.NewClient(allPassRunner())),
	)
	for _, path := range [][]string{{"session", "new"}, {"worker", "spawn"}, {"session", "continue"}} {
		name := strings.Join(path, " ")
		cmd, _, err := root.Find(path)
		if err != nil {
			t.Fatalf("find %s: %v", name, err)
		}
		if cmd.Flags().Lookup("companion") != nil {
			t.Fatalf("%s exposes removed --companion flag", name)
		}
	}
}

func TestStartCmd_MasterUsesAgentOnly(t *testing.T) {
	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	prependStubQuestmasterToPath(t)

	runCmd(t, store, allPassRunner(), "session", "new", "--cwd", cwd, "--agent", "codex", "orchestrator")

	m := readOnlyNewManifest(t, store)
	if len(m.Agents) != 1 {
		t.Fatalf("expected master manifest with one agent, got %+v", m.Agents)
	}
	if m.Agents[0].Role != "agent" || m.Agents[0].Name != "codex" {
		t.Fatalf("master agent = %+v, want codex", m.Agents[0])
	}
	if m.SessionType != "master" {
		t.Fatalf("session type = %q, want master", m.SessionType)
	}
}

func TestStartCmd_ColorFlagPersistsMetadata(t *testing.T) {
	store := setupStore(t)
	t.Setenv("QUESTMASTER_STATE_ROOT", store.Root())
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	prependStubQuestmasterToPath(t)

	out := runCmd(t, store, allPassRunner(),
		"session", "new",
		"--cwd", cwd,
		"--color", "violet",
		"native modal",
	)
	var got struct {
		SessionID string `json:"session_id"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("start output is not JSON: %v\n%s", err, out)
	}
	if got.SessionID == "" {
		t.Fatalf("start JSON mismatch: %#v", got)
	}

	m, err := store.Read(got.SessionID)
	if err != nil {
		t.Fatalf("read created manifest: %v", err)
	}
	if got := m.DisplayColor(); got != "violet" {
		t.Fatalf("display color = %q, want violet", got)
	}
}

// Note: master start is tested at the session-service level (TestStart_Master)
// where CLIResolver is mockable. The cmd layer only verifies cobra wiring.

// ---------------------------------------------------------------------------
// continue command tests
// ---------------------------------------------------------------------------

func TestContinueCmd_AlreadyRunning(t *testing.T) {
	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	createManifest(t, store, "qm-alive", "alive", cwd, "regular")

	out := runCmd(t, store, hasSessionRunner("qm-alive"), "session", "continue", "qm-alive")
	var got struct {
		SessionID string `json:"session_id"`
		Reattach  bool   `json:"reattach"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("continue output is not JSON: %v\n%s", err, out)
	}
	if got.SessionID != "qm-alive" || !got.Reattach {
		t.Fatalf("continue JSON mismatch: %#v", got)
	}
}

func TestContinueCmd_JSON(t *testing.T) {
	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	createManifest(t, store, "qm-alive", "alive", cwd, "regular")

	out := runCmd(t, store, hasSessionRunner("qm-alive"), "session", "continue", "qm-alive")

	var got struct {
		SessionID string `json:"session_id"`
		Reattach  bool   `json:"reattach"`
		Master    bool   `json:"master"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("continue output is not JSON: %v\n%s", err, out)
	}
	if got.SessionID != "qm-alive" || !got.Reattach || !got.Master {
		t.Fatalf("continue JSON mismatch: %#v", got)
	}
}

func TestContinueCmd_MissingManifest(t *testing.T) {
	t.Parallel()
	store := setupStore(t)

	_, err := runCmdErr(t, store, allPassRunner(), "session", "continue", "qm-ghost")
	if err == nil {
		t.Fatal("expected error for missing manifest")
	}
}

// ---------------------------------------------------------------------------
// delete command tests
// ---------------------------------------------------------------------------

func TestDeleteCmd_Basic(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-del", "deleteme", t.TempDir(), "regular")

	out := runCmd(t, store, hasSessionRunner("qm-del"), "session", "delete", "qm-del")
	var got struct {
		SessionID string `json:"session_id"`
		Deleted   bool   `json:"deleted"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("delete output is not JSON: %v\n%s", err, out)
	}
	if got.SessionID != "qm-del" || !got.Deleted {
		t.Fatalf("delete JSON mismatch: %#v", got)
	}
}

func TestDeleteCmd_JSON(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-del", "deleteme", t.TempDir(), "regular")
	ref, _ := state.ParsePullRequestRef("owner/repo#1")
	if _, err := state.WatchPullRequest(store.Root(), "qm-del", ref, time.Now()); err != nil {
		t.Fatal(err)
	}

	out := runCmd(t, store, hasSessionRunner("qm-del"), "session", "delete", "qm-del")

	var got struct {
		SessionID      string `json:"session_id"`
		Deleted        bool   `json:"deleted"`
		DroppedWatches int    `json:"dropped_watches"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("delete output is not JSON: %v\n%s", err, out)
	}
	if got.SessionID != "qm-del" || !got.Deleted || got.DroppedWatches != 1 {
		t.Fatalf("delete JSON mismatch: %#v", got)
	}
}

func TestDeleteCmd_NoArgs(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	_, err := runCmdErr(t, store, allPassRunner(), "session", "delete")
	if err == nil {
		t.Fatal("expected error with no args")
	}
}

func TestResizeCmd_Removed(t *testing.T) {
	t.Parallel()
	store := setupStore(t)

	_, err := runCmdErr(t, store, allPassRunner(), "resize", "qm-r")
	if err == nil {
		t.Fatal("expected removed resize command to be unknown")
	}
	if !strings.Contains(err.Error(), "unknown command") {
		t.Fatalf("resize error = %v, want unknown command", err)
	}
}

// ---------------------------------------------------------------------------
// spawn command tests
// ---------------------------------------------------------------------------

func TestSpawnCmd_Basic(t *testing.T) {
	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	prependStubQuestmasterToPath(t)
	createManifest(t, store, "qm-master", "orch", cwd, "master")

	out := runCmd(t, store, allPassRunner(), "worker", "spawn", "--master", "qm-master", "worker-title")
	var got struct {
		SessionID string `json:"session_id"`
		MasterID  string `json:"master_id"`
		Title     string `json:"title"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("spawn output is not JSON: %v\n%s", err, out)
	}
	if got.SessionID == "" || got.MasterID != "qm-master" || got.Title != "worker-title" {
		t.Fatalf("spawn JSON mismatch: %#v", got)
	}
}

func TestSpawnCmd_RejectsWorkerTitleOverRuneLimit(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "orch", t.TempDir(), "master")
	_, err := runCmdErr(t, store, allPassRunner(), "worker", "spawn", "--master", "qm-master", strings.Repeat("界", 17))
	if err == nil || !strings.Contains(err.Error(), "worker title") {
		t.Fatalf("spawn error = %v, want worker title validation", err)
	}
}

func TestSpawnCmd_RequiresWorkerTitle(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "orch", t.TempDir(), "master")
	_, err := runCmdErr(t, store, allPassRunner(), "worker", "spawn", "--master", "qm-master", "")
	if err == nil || !strings.Contains(err.Error(), "worker title is required") {
		t.Fatalf("spawn error = %v, want explicit worker title validation", err)
	}
}

func TestSpawnCmd_JSONAndPromptFileStdin(t *testing.T) {
	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	prependStubQuestmasterToPath(t)
	createManifest(t, store, "qm-master", "orch", cwd, "master")

	out := runCmdInput(t, store, allPassRunner(), strings.NewReader("from stdin prompt"), "worker", "spawn", "--master", "qm-master", "worker-title", "--prompt-file", "-")

	var got struct {
		SessionID  string `json:"session_id"`
		MasterID   string `json:"master_id"`
		RuntimeDir string `json:"runtime_dir"`
		Cwd        string `json:"cwd"`
		Title      string `json:"title"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("spawn output is not JSON: %v\n%s", err, out)
	}
	if got.SessionID == "" || got.MasterID != "qm-master" || got.RuntimeDir == "" || got.Cwd != cwd || got.Title != "worker-title" {
		t.Fatalf("spawn JSON mismatch: %#v", got)
	}
	m, err := store.Read(got.SessionID)
	if err != nil {
		t.Fatalf("read spawned manifest: %v", err)
	}
	if prompt := m.ExtraString("initial_prompt"); prompt != "from stdin prompt" {
		t.Fatalf("initial_prompt = %q, want stdin prompt", prompt)
	}
}

func TestSpawnCmd_PromptSetsInitialPrompt(t *testing.T) {
	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	prependStubQuestmasterToPath(t)
	createManifest(t, store, "qm-master", "orch", cwd, "master")

	task := "inspect the worker startup flow"
	out := runCmd(t, store, allPassRunner(), "worker", "spawn", "--prompt", task, "--master", "qm-master", "worker-title")

	m := readOnlyNewManifest(t, store, "qm-master")
	if got := m.ExtraString("initial_prompt"); got != task {
		t.Fatalf("initial_prompt = %q, want %q", got, task)
	}
	var spawned struct {
		SessionID string `json:"session_id"`
	}
	if err := json.Unmarshal([]byte(out), &spawned); err != nil {
		t.Fatalf("decode spawn result: %v", err)
	}
	page, err := workerfeed.ReadSince(store.Root(), "qm-master", nil)
	if err != nil || len(page.Entries) != 1 || page.Entries[0].WorkerID != spawned.SessionID || page.Entries[0].Kind != "instructions" || page.Entries[0].Text != task {
		t.Fatalf("spawn worker chat entries = %#v, %v", page.Entries, err)
	}
}

func TestSpawnCmd_ResumeAgentUsesResolvedRole(t *testing.T) {
	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	prependStubQuestmasterToPath(t)
	createManifest(t, store, "qm-master", "orch", cwd, "master")

	runCmd(t, store, allPassRunner(),
		"worker", "spawn",
		"--cwd", cwd,
		"--agent", "codex",
		"--resume-agent", "codex-thread",
		"--master", "qm-master",
		"worker-title",
	)

	m := readOnlyNewManifest(t, store, "qm-master")
	if got := manifestResumeID(m.Agents, "agent"); got != "codex-thread" {
		t.Fatalf("agent resume = %q, want codex-thread", got)
	}
}

func TestSpawnCmd_Chrome(t *testing.T) {
	for _, tc := range []struct {
		name    string
		args    []string
		want    bool
		wantErr string
	}{
		{name: "claude with chrome", args: []string{"--chrome"}, want: true},
		{name: "default", args: nil},
		{name: "codex refused", args: []string{"--agent", "codex", "--chrome"}, wantErr: "--chrome is not supported for the Codex agent"},
		{name: "pi refused", args: []string{"--agent", "pi", "--chrome"}, wantErr: "--chrome is not supported for the Pi agent"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			store := setupStore(t)
			cwd := t.TempDir()
			writeAgentConfig(t, cwd)
			prependStubQuestmasterToPath(t)
			createManifest(t, store, "qm-master", "orch", cwd, "master")

			args := append([]string{"worker", "spawn", "--cwd", cwd}, tc.args...)
			args = append(args, "--master", "qm-master", "worker-title")
			if tc.wantErr != "" {
				if _, err := runCmdErr(t, store, allPassRunner(), args...); err == nil || !strings.Contains(err.Error(), tc.wantErr) {
					t.Fatalf("spawn %v err = %v, want %q", tc.args, err, tc.wantErr)
				}
				return
			}
			runCmd(t, store, allPassRunner(), args...)
			m := readOnlyNewManifest(t, store, "qm-master")
			for _, spec := range m.Agents {
				if spec.Role == "agent" && spec.Chrome != tc.want {
					t.Fatalf("manifest chrome = %v, want %v", spec.Chrome, tc.want)
				}
			}
		})
	}
}

func TestSpawnCmd_NonMaster(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	if err := store.Create(state.Manifest{SessionID: "qm-regular", TmuxServer: "dev_previous", Cwd: t.TempDir()}); err != nil {
		t.Fatal(err)
	}

	_, err := runCmdErr(t, store, allPassRunner(), "worker", "spawn", "--master", "qm-regular", "title")
	if err == nil || !strings.Contains(err.Error(), "is not a master") {
		t.Fatalf("spawn from a shell session error = %v, want a not-a-master refusal", err)
	}
}

func TestResumeAgentFlag_RejectsRoleSyntax(t *testing.T) {

	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	createManifest(t, store, "qm-master", "orch", cwd, "master")
	_, err := runCmdErr(t, store, allPassRunner(), "worker", "spawn", "--resume-agent", "agent=abc123", "--master", "qm-master", "worker-title")
	if err == nil || !strings.Contains(err.Error(), "pass an ID without a role") {
		t.Fatalf("role syntax error = %v, want an ID-only error", err)
	}
}

func TestResumeAgentFlag_RejectsBlankID(t *testing.T) {
	store := setupStore(t)
	cwd := t.TempDir()
	writeAgentConfig(t, cwd)
	createManifest(t, store, "qm-master", "orch", cwd, "master")
	_, err := runCmdErr(t, store, allPassRunner(), "worker", "spawn", "--resume-agent", "", "--master", "qm-master", "worker-title")
	if err == nil || !strings.Contains(err.Error(), "missing resume ID") {
		t.Fatalf("blank resume ID error = %v, want missing ID", err)
	}
}
