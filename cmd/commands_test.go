//go:build linux || darwin

package cmd

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxconfig"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

// ---------------------------------------------------------------------------
// Mock tmux runner
// ---------------------------------------------------------------------------

type mockRunner struct {
	fn func(ctx context.Context, args ...string) (string, error)
}

func (m *mockRunner) Run(ctx context.Context, args ...string) (string, error) {
	return m.fn(ctx, args...)
}

// exactSession returns the session an exact tmux target names: "=qm-x:" is
// qm-x. A bare name would match by prefix in real tmux, so it names none.
func exactSession(target string) string {
	name, ok := strings.CutPrefix(target, "=")
	if !ok {
		return ""
	}
	return strings.TrimSuffix(name, ":")
}

// answerHasSession answers has-session for a server whose sessions are live.
func answerHasSession(live, args []string) (string, error) {
	if slices.Contains(live, exactSession(args[len(args)-1])) {
		return "", nil
	}
	return "", &tmux.ExitError{Code: 1}
}

// answerListSessions answers list-sessions for a server whose sessions are live.
func answerListSessions(live []string) (string, error) {
	if len(live) == 0 {
		return "", &tmux.ExitError{Code: 1, Stderr: "no server running"}
	}
	return strings.Join(live, "\n"), nil
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func setupStore(t *testing.T) *state.Store {
	t.Helper()
	// Not t.TempDir: a spawned headless worker's launcher socket lives under the
	// state root, and Start refuses a path past the Unix socket limit.
	dir, err := os.MkdirTemp("", "qmc")
	if err != nil {
		t.Fatalf("create state root: %v", err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	store, err := state.NewStore(dir)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	return store
}

func prependStubQuestmasterToPath(t *testing.T) {
	t.Helper()
	binDir := t.TempDir()
	stubPath := filepath.Join(binDir, "questmaster")
	if err := os.WriteFile(stubPath, []byte("#!/bin/sh\nexit 0\n"), 0o755); err != nil {
		t.Fatalf("write questmaster stub: %v", err)
	}
	t.Setenv("PATH", binDir+string(os.PathListSeparator)+os.Getenv("PATH"))
}

// claudeManifest is a session with one Claude agent, on the previous dev server.
func claudeManifest(store *state.Store, id, title, cwd, sessionType string) state.Manifest {
	return state.Manifest{
		SessionID:   id,
		TmuxServer:  "dev_previous",
		RuntimeDir:  state.NewRuntimeDir(store.Root(), id),
		Title:       title,
		Cwd:         cwd,
		SessionType: sessionType,
		Agents: []state.AgentManifest{
			{Name: "claude", Role: "agent", CLI: "/usr/bin/claude", Window: 1},
		},
	}
}

func storeManifest(t *testing.T, store *state.Store, m state.Manifest) {
	t.Helper()
	if err := store.Create(m); err != nil {
		t.Fatalf("create manifest %s: %v", m.SessionID, err)
	}
}

func createManifest(t *testing.T, store *state.Store, id, title, cwd, sessionType string) {
	t.Helper()
	storeManifest(t, store, claudeManifest(store, id, title, cwd, sessionType))
}

func runCmd(t *testing.T, store *state.Store, runner tmux.Runner, args ...string) string {
	t.Helper()
	return runCmdInput(t, store, runner, nil, args...)
}

func runCmdInput(t *testing.T, store *state.Store, runner tmux.Runner, in io.Reader, args ...string) string {
	t.Helper()
	out, _ := runCmdStreams(t, store, runner, in, args...)
	return out
}

// runCmdStreams runs the command and returns what it wrote to stdout and to stderr.
func runCmdStreams(t *testing.T, store *state.Store, runner tmux.Runner, in io.Reader, args ...string) (string, string) {
	t.Helper()
	client := tmux.NewClient(ownedTestRunner{runner: runner, root: store.Root()})
	root := NewRootCmd(
		WithDeps(store, client),
		WithTmuxRouter(tmuxroute.New(store, map[string]*tmux.Client{"default": tmux.NewClient(allPassRunner()), "dev_previous": client}, func() string { return "dev_previous" }, nil)),
	)
	var out, errOut bytes.Buffer
	if in != nil {
		root.SetIn(in)
	}
	root.SetOut(&out)
	root.SetErr(&errOut)
	root.SetArgs(args)
	if err := root.Execute(); err != nil {
		t.Fatalf("execute %v: %v", args, err)
	}
	return out.String(), errOut.String()
}

func runCmdErr(t *testing.T, store *state.Store, runner tmux.Runner, args ...string) (string, error) {
	t.Helper()
	return runCmdInputErr(t, store, runner, nil, args...)
}

func runCmdInputErr(t *testing.T, store *state.Store, runner tmux.Runner, in io.Reader, args ...string) (string, error) {
	t.Helper()
	client := tmux.NewClient(ownedTestRunner{runner: runner, root: store.Root()})
	root := NewRootCmd(
		WithDeps(store, client),
		WithTmuxRouter(tmuxroute.New(store, map[string]*tmux.Client{"default": tmux.NewClient(allPassRunner()), "dev_previous": client}, func() string { return "dev_previous" }, nil)),
	)
	var out bytes.Buffer
	if in != nil {
		root.SetIn(in)
	}
	root.SetOut(&out)
	root.SetErr(&bytes.Buffer{})
	root.SetArgs(args)
	err := root.Execute()
	return out.String(), err
}

// sessionsRunner returns a mock that reports the given sessions as live.
func sessionsRunner(live ...string) *mockRunner {
	return &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "list-sessions" {
			return answerListSessions(live)
		}
		if len(args) >= 1 && args[0] == "has-session" {
			return answerHasSession(live, args)
		}
		return "", &tmux.ExitError{Code: 1}
	}}
}

// ageManifest sets the mtime of a manifest file to days ago.
func ageManifest(t *testing.T, store *state.Store, id string, days int) {
	t.Helper()
	path := filepath.Join(store.Root(), id+".json")
	old := time.Now().Add(-time.Duration(days) * 24 * time.Hour)
	if err := os.Chtimes(path, old, old); err != nil {
		t.Fatalf("age manifest: %v", err)
	}
}

func writeAgentConfig(t *testing.T, _ string) {
	t.Helper()
	t.Setenv("CLAUDE_BIN", "/bin/sh")
	t.Setenv("CODEX_BIN", "/bin/sh")
	t.Setenv("PI_BIN", "/bin/sh")
}

// listRows is `session ls` output split into live and stopped rows.
type listRows struct {
	Active    []sessionLsRow
	Resumable []sessionLsRow
}

func decodeListOutput(t *testing.T, out string) listRows {
	t.Helper()
	var rows []sessionLsRow
	if err := json.Unmarshal([]byte(out), &rows); err != nil {
		t.Fatalf("session ls output is not a JSON array: %v\n%s", err, out)
	}
	var got listRows
	for _, row := range rows {
		if row.Live {
			got.Active = append(got.Active, row)
		} else {
			got.Resumable = append(got.Resumable, row)
		}
	}
	return got
}

func decodeStatusOutput(t *testing.T, out string) statusJSONOutput {
	t.Helper()
	var got statusJSONOutput
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("status output is not JSON: %v\n%s", err, out)
	}
	return got
}

// ---------------------------------------------------------------------------
// list tests
// ---------------------------------------------------------------------------

func TestList_NoSessions(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	out := runCmd(t, store, sessionsRunner(), "session", "ls")
	got := decodeListOutput(t, out)
	if len(got.Active) != 0 || len(got.Resumable) != 0 {
		t.Fatalf("expected no sessions, got: %#v", got)
	}
}

func TestColorCommands_UpdateSessionAndRepo(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-color", "color", t.TempDir(), "master")

	sessionOut := runCmd(t, store, sessionsRunner(), "session", "color", "qm-color", "violet")
	var sessionResp struct {
		SessionID string `json:"session_id"`
		Color     string `json:"color"`
		Recolored bool   `json:"recolored"`
	}
	if err := json.Unmarshal([]byte(sessionOut), &sessionResp); err != nil {
		t.Fatalf("session color output is not JSON: %v\n%s", err, sessionOut)
	}
	if sessionResp.SessionID != "qm-color" || sessionResp.Color != "violet" || !sessionResp.Recolored {
		t.Fatalf("session color response = %#v, want qm-color violet", sessionResp)
	}
	manifest, err := store.Read("qm-color")
	if err != nil {
		t.Fatalf("read session: %v", err)
	}
	if manifest.DisplayColor() != "violet" {
		t.Fatalf("session display color = %q, want violet", manifest.DisplayColor())
	}

	repoIdentity := "/repo/.git"
	repoOut := runCmd(t, store, sessionsRunner(), "project", "color", repoIdentity, "pink")
	var repoResp struct {
		RepoIdentity string `json:"repo_identity"`
		Color        string `json:"color"`
		Recolored    bool   `json:"recolored"`
	}
	if err := json.Unmarshal([]byte(repoOut), &repoResp); err != nil {
		t.Fatalf("repo color output is not JSON: %v\n%s", err, repoOut)
	}
	if repoResp.RepoIdentity != repoIdentity || repoResp.Color != "pink" || !repoResp.Recolored {
		t.Fatalf("repo color response = %#v, want pink", repoResp)
	}
	rc, ok, err := getRepoColor(store.Root(), repoIdentity)
	if err != nil {
		t.Fatalf("get repo color: %v", err)
	}
	if !ok || rc.Color != "pink" {
		t.Fatalf("repo color = %#v ok=%v, want pink", rc, ok)
	}

	runCmd(t, store, sessionsRunner(), "project", "color", repoIdentity, "")
	if _, ok, err := getRepoColor(store.Root(), repoIdentity); err != nil || ok {
		t.Fatalf("repo color after clear ok=%v err=%v, want cleared", ok, err)
	}

	if _, err := runCmdErr(t, store, sessionsRunner(), "session", "color", "qm-color", "brown"); err == nil {
		t.Fatal("session color accepted invalid color")
	}
}

func TestSessionReclassCommand(t *testing.T) {
	t.Parallel()

	store := setupStore(t)
	createManifest(t, store, "qm-class", "class-test", t.TempDir(), "master")
	out := runCmd(t, store, sessionsRunner(), "session", "reclass", "qm-class", "Wizard")
	var got struct {
		SessionID    string `json:"session_id"`
		Class        string `json:"class"`
		Reclassified bool   `json:"reclassified"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("session reclass output is not JSON: %v\n%s", err, out)
	}
	if got.SessionID != "qm-class" || got.Class != "wizard" || !got.Reclassified {
		t.Fatalf("session reclass response = %#v, want qm-class wizard", got)
	}
	manifest, err := store.Read("qm-class")
	if err != nil {
		t.Fatal(err)
	}
	if manifest.DisplayClass() != "wizard" {
		t.Fatalf("stored class = %q, want wizard", manifest.DisplayClass())
	}
}

func TestList_ActiveSessions(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-abc", "my-project", "/home/user/code", "regular")
	createManifest(t, store, "qm-def", "other-work", "/home/user/other", "master")

	out := runCmd(t, store, sessionsRunner("qm-abc", "qm-def"), "session", "ls")
	got := decodeListOutput(t, out)
	if len(got.Active) != 2 {
		t.Fatalf("active sessions = %#v, want 2", got.Active)
	}
	byID := map[string]sessionLsRow{}
	for _, row := range got.Active {
		byID[row.SessionID] = row
	}
	if byID["qm-abc"].Title != "my-project" {
		t.Fatalf("qm-abc row mismatch: %#v", byID["qm-abc"])
	}
	if byID["qm-def"].Title != "other-work" || byID["qm-def"].SessionType != "master" {
		t.Fatalf("qm-def row mismatch: %#v", byID["qm-def"])
	}
}

func TestListAndStatus_ReportShellSessionType(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	if err := store.Create(state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-shell"}); err != nil {
		t.Fatalf("create shell manifest: %v", err)
	}

	list := decodeListOutput(t, runCmd(t, store, sessionsRunner("qm-shell"), "session", "ls"))
	if got := list.Active[0].SessionType; got != "shell" {
		t.Fatalf("list session_type = %q, want shell", got)
	}

	status := decodeStatusOutput(t, runCmd(t, store, sessionsRunner("qm-shell"), "session", "status", "qm-shell"))
	if got := status.Manifest.SessionType; got != "shell" {
		t.Fatalf("status session_type = %q, want shell", got)
	}
}

func TestList_JSON(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-live", "active", "/tmp/a", "regular")
	createManifest(t, store, "qm-stale", "stopped", "/tmp/b", "")

	out := runCmd(t, store, sessionsRunner("qm-live"), "session", "ls")

	got := decodeListOutput(t, out)
	if len(got.Active) != 1 || got.Active[0].SessionID != "qm-live" || !got.Active[0].Live || got.Active[0].Title != "active" {
		t.Fatalf("active JSON mismatch: %#v", got.Active)
	}
	if len(got.Resumable) != 1 || got.Resumable[0].SessionID != "qm-stale" || got.Resumable[0].Live || got.Resumable[0].SessionType != "master" {
		t.Fatalf("resumable JSON mismatch: %#v", got.Resumable)
	}
	// Live rows come first, in one array.
	var rows []sessionLsRow
	if err := json.Unmarshal([]byte(out), &rows); err != nil || len(rows) != 2 || !rows[0].Live || rows[1].Live {
		t.Fatalf("rows = %#v, %v; want the live row first", rows, err)
	}
}

func TestList_LiveFlagLeavesStoppedSessionsOut(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-live", "active", "/tmp/a", "regular")
	createManifest(t, store, "qm-stale", "stopped", "/tmp/b", "regular")

	got := decodeListOutput(t, runCmd(t, store, sessionsRunner("qm-live"), "session", "ls", "--live"))
	if len(got.Active) != 1 || got.Active[0].SessionID != "qm-live" || len(got.Resumable) != 0 {
		t.Fatalf("--live rows = %#v", got)
	}
}

func TestList_StaleAndActive(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-live", "active", "/tmp/a", "regular")
	createManifest(t, store, "qm-stale", "stopped", "/tmp/b", "regular")

	out := runCmd(t, store, sessionsRunner("qm-live"), "session", "ls")
	got := decodeListOutput(t, out)
	if len(got.Active) != 1 || got.Active[0].SessionID != "qm-live" {
		t.Fatalf("active sessions mismatch: %#v", got.Active)
	}
	if len(got.Resumable) != 1 || got.Resumable[0].SessionID != "qm-stale" {
		t.Fatalf("resumable sessions mismatch: %#v", got.Resumable)
	}
}

func TestList_StaleOnly(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-old", "old-work", "/tmp/old", "regular")

	out := runCmd(t, store, sessionsRunner(), "session", "ls")
	got := decodeListOutput(t, out)
	if len(got.Active) != 0 || len(got.Resumable) != 1 || got.Resumable[0].SessionID != "qm-old" {
		t.Fatalf("stale-only list mismatch: %#v", got)
	}
}

func TestList_LiveSessionsComeBeforeStoppedOnes(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-z", "zulu", "/tmp/z", "regular")
	createManifest(t, store, "qm-a", "alpha", "/tmp/a", "regular")
	createManifest(t, store, "qm-m", "mike", "/tmp/m", "regular")

	var rows []sessionLsRow
	out := runCmd(t, store, sessionsRunner("qm-z", "qm-m"), "session", "ls")
	if err := json.Unmarshal([]byte(out), &rows); err != nil || len(rows) != 3 {
		t.Fatalf("rows = %#v, %v", rows, err)
	}
	if !rows[0].Live || !rows[1].Live || rows[2].Live || rows[2].SessionID != "qm-a" {
		t.Fatalf("live rows should come first, stopped qm-a last: %#v", rows)
	}
}

// ---------------------------------------------------------------------------
// status tests
// ---------------------------------------------------------------------------

func TestStatus_ActiveSession(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-abc", "my-project", "/home/user/code", "regular")

	out := runCmd(t, store, sessionsRunner("qm-abc"), "session", "status", "qm-abc")
	got := decodeStatusOutput(t, out)
	if got.SessionID != "qm-abc" || got.Status != "active" {
		t.Fatalf("status mismatch: %#v", got)
	}
	if got.Manifest.Title != "my-project" || got.Manifest.Cwd != "/home/user/code" {
		t.Fatalf("manifest mismatch: %#v", got.Manifest)
	}
}

func TestStatus_JSON(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-abc", "my-project", "/home/user/code", "master")
	if err := store.AddWorker("qm-abc", "qm-w1"); err != nil {
		t.Fatal(err)
	}

	out := runCmd(t, store, sessionsRunner("qm-abc"), "session", "status", "qm-abc")

	var got struct {
		SessionID string `json:"session_id"`
		Status    string `json:"status"`
		Manifest  struct {
			Present     bool     `json:"present"`
			SessionType string   `json:"session_type"`
			Title       string   `json:"title"`
			Cwd         string   `json:"cwd"`
			Workers     []string `json:"workers"`
		} `json:"manifest"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("status output is not JSON: %v\n%s", err, out)
	}
	if got.SessionID != "qm-abc" || got.Status != "active" {
		t.Fatalf("status JSON mismatch: %#v", got)
	}
	if !got.Manifest.Present || got.Manifest.SessionType != "master" || got.Manifest.Title != "my-project" || got.Manifest.Cwd != "/home/user/code" {
		t.Fatalf("manifest JSON mismatch: %#v", got.Manifest)
	}
	if len(got.Manifest.Workers) != 1 || got.Manifest.Workers[0] != "qm-w1" {
		t.Fatalf("workers JSON mismatch: %#v", got.Manifest.Workers)
	}
}

func TestStatus_AcceptsQMIDs(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-abc", "my-project", "/home/user/code", "regular")

	out := runCmd(t, store, sessionsRunner("qm-abc"), "session", "status", "qm-abc")
	got := decodeStatusOutput(t, out)
	if got.SessionID != "qm-abc" || got.Status != "active" {
		t.Fatalf("status mismatch: %#v", got)
	}
}

func TestStatus_StaleSession(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-old", "stale-project", "/tmp/old", "regular")

	out := runCmd(t, store, sessionsRunner(), "session", "status", "qm-old")
	got := decodeStatusOutput(t, out)
	if got.SessionID != "qm-old" || got.Status != "stopped" {
		t.Fatalf("status mismatch: %#v", got)
	}
}

func TestStatus_UsesHookDerivedPaneState(t *testing.T) {
	setTestStateRoot(t)
	store := setupStore(t)

	tests := []struct {
		name      string
		sessionID string
		live      bool
		state     string
		want      string
	}{
		{
			name:      "live working state",
			sessionID: "qm-status-working",
			live:      true,
			state:     "working",
			want:      "working",
		},
		{
			name:      "live idle state",
			sessionID: "qm-status-idle",
			live:      true,
			state:     "idle",
			want:      "idle",
		},
		{
			name:      "live without hook state falls back to active",
			sessionID: "qm-status-hookless",
			live:      true,
			want:      "active",
		},
		{
			name:      "dead session ignores hook state",
			sessionID: "qm-status-dead",
			state:     "working",
			want:      "stopped",
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			createManifest(t, store, tc.sessionID, tc.sessionID, "/tmp", "regular")
			if tc.state != "" {
				writeSessionStateFixture(t, tc.sessionID, tc.state, tc.state, "PreToolUse", time.Now().UTC())
			}

			var live []string
			if tc.live {
				live = append(live, tc.sessionID)
			}
			out := runCmd(t, store, sessionsRunner(live...), "session", "status", tc.sessionID)
			got := decodeStatusOutput(t, out)
			if got.Status != tc.want {
				t.Fatalf("status = %q, want %q (output: %s)", got.Status, tc.want, out)
			}
		})
	}
}

func TestStatus_MissingManifest(t *testing.T) {
	t.Parallel()
	store := setupStore(t)

	_, err := runCmdErr(t, store, sessionsRunner(), "session", "status", "qm-ghost")
	if err == nil {
		t.Fatal("expected error for missing manifest")
	}
}

func TestStatus_MasterWithWorkers(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "orchestrator", "/tmp/m", "master")
	if err := store.AddWorker("qm-master", "qm-w1"); err != nil {
		t.Fatal(err)
	}
	if err := store.AddWorker("qm-master", "qm-w2"); err != nil {
		t.Fatal(err)
	}

	out := runCmd(t, store, sessionsRunner("qm-master"), "session", "status", "qm-master")
	got := decodeStatusOutput(t, out)
	if got.Manifest.SessionType != "master" {
		t.Fatalf("session type = %q, want master", got.Manifest.SessionType)
	}
	if strings.Join(got.Manifest.Workers, ",") != "qm-w1,qm-w2" {
		t.Fatalf("workers = %#v, want qm-w1/qm-w2", got.Manifest.Workers)
	}
}

func TestStatus_NoArgs(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	_, err := runCmdErr(t, store, sessionsRunner(), "session", "status")
	if err == nil {
		t.Fatal("expected error when no session ID given")
	}
}

// ---------------------------------------------------------------------------
// prune tests
// ---------------------------------------------------------------------------

func TestPrune_RemovesStaleManifests(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-stale", "old", "/tmp/old", "regular")
	ageManifest(t, store, "qm-stale", 8)

	out := runCmd(t, store, sessionsRunner(), "session", "prune")
	var pruned pruneResult
	if err := json.Unmarshal([]byte(out), &pruned); err != nil {
		t.Fatalf("prune output is not JSON: %v\n%s", err, out)
	}
	if pruned.Pruned != 2 { // the manifest and the lock file Create left
		t.Fatalf("pruned = %d, want 2", pruned.Pruned)
	}
	if _, err := store.Read("qm-stale"); err == nil {
		t.Fatal("expected manifest to be deleted")
	}
}

func TestPrune_SkipsLiveSessions(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-live", "active", "/tmp/a", "regular")
	ageManifest(t, store, "qm-live", 8)

	out := runCmd(t, store, sessionsRunner("qm-live"), "session", "prune")
	if strings.Contains(out, "Pruned") {
		t.Fatalf("should not prune live session, got: %s", out)
	}
	if _, err := store.Read("qm-live"); err != nil {
		t.Fatal("live manifest should still exist")
	}
}

func TestPrune_SkipsMasterWithWorkers(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "orch", "/tmp/m", "master")
	createManifest(t, store, "qm-w1", "worker", "/tmp/w", "regular")
	if err := store.AddWorker("qm-master", "qm-w1"); err != nil {
		t.Fatal(err)
	}
	ageManifest(t, store, "qm-master", 8)

	out := runCmd(t, store, sessionsRunner(), "session", "prune")
	var pruned pruneResult
	if err := json.Unmarshal([]byte(out), &pruned); err != nil {
		t.Fatalf("prune output is not JSON: %v\n%s", err, out)
	}
	if pruned.Pruned != 0 {
		t.Fatalf("pruned = %d, want 0", pruned.Pruned)
	}
	if _, err := store.Read("qm-master"); err != nil {
		t.Fatal("master manifest should still exist")
	}
}

func TestPrune_KeepsRecentManifests(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-recent", "new", "/tmp/new", "regular")

	out := runCmd(t, store, sessionsRunner(), "session", "prune")
	var pruned pruneResult
	if err := json.Unmarshal([]byte(out), &pruned); err != nil {
		t.Fatalf("prune output is not JSON: %v\n%s", err, out)
	}
	if pruned.Pruned != 0 {
		t.Fatalf("pruned = %d, want 0", pruned.Pruned)
	}
	if _, err := store.Read("qm-recent"); err != nil {
		t.Fatal("recent manifest should still exist")
	}
}

func TestPrune_MixedStaleAndRecent(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-old", "old", "/tmp/old", "regular")
	createManifest(t, store, "qm-new", "new", "/tmp/new", "regular")
	ageManifest(t, store, "qm-old", 8)

	out := runCmd(t, store, sessionsRunner(), "session", "prune")
	var pruned pruneResult
	if err := json.Unmarshal([]byte(out), &pruned); err != nil {
		t.Fatalf("prune output is not JSON: %v\n%s", err, out)
	}
	if pruned.Pruned != 2 { // the manifest and the lock file Create left
		t.Fatalf("pruned = %d, want 2", pruned.Pruned)
	}
	if _, err := store.Read("qm-old"); err == nil {
		t.Fatal("old manifest should be deleted")
	}
	if _, err := store.Read("qm-new"); err != nil {
		t.Fatal("new manifest should still exist")
	}
}

// ---------------------------------------------------------------------------
// Regression: status on live session without manifest (F1)
// ---------------------------------------------------------------------------

func TestStatus_LiveSessionNoManifest(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	out := runCmd(t, store, sessionsRunner("qm-live"), "session", "status", "qm-live")
	got := decodeStatusOutput(t, out)
	if got.SessionID != "qm-live" || got.Status != "active" {
		t.Fatalf("status mismatch: %#v", got)
	}
	if got.Manifest.Present || got.Manifest.Error != "missing" {
		t.Fatalf("manifest = %#v, want missing", got.Manifest)
	}
}

func TestStatus_LiveSessionCorruptManifest(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	// Write corrupt manifest
	corrupt := filepath.Join(store.Root(), "qm-bad.json")
	if err := os.WriteFile(corrupt, []byte(`{invalid`), 0o644); err != nil {
		t.Fatalf("write corrupt: %v", err)
	}

	out := runCmd(t, store, sessionsRunner("qm-bad"), "session", "status", "qm-bad")
	got := decodeStatusOutput(t, out)
	if got.Status != "active" {
		t.Fatalf("status = %q, want active", got.Status)
	}
	if !got.Manifest.Corrupt {
		t.Fatalf("manifest = %#v, want corrupt", got.Manifest)
	}
}

// ---------------------------------------------------------------------------
// Regression: list sorts stale sessions by mtime newest first (F2)
// ---------------------------------------------------------------------------

func TestList_StaleSortedByMtime(t *testing.T) {
	t.Parallel()
	store := setupStore(t)

	// Create 12 stale manifests with different ages
	for i := range 12 {
		id := fmt.Sprintf("qm-%c", 'a'+i)
		createManifest(t, store, id, "", "/tmp", "regular")
	}
	// Make qm-k and qm-l the newest (age 1 day), rest are older (age 3 days)
	for i := range 12 {
		id := fmt.Sprintf("qm-%c", 'a'+i)
		if id == "qm-k" || id == "qm-l" {
			ageManifest(t, store, id, 1)
		} else {
			ageManifest(t, store, id, 3)
		}
	}

	out := runCmd(t, store, sessionsRunner(), "session", "ls")
	got := decodeListOutput(t, out)
	if len(got.Resumable) != 12 {
		t.Fatalf("resumable sessions = %d, want 12", len(got.Resumable))
	}
	firstTwo := map[string]bool{
		got.Resumable[0].SessionID: true,
		got.Resumable[1].SessionID: true,
	}
	if !firstTwo["qm-k"] || !firstTwo["qm-l"] {
		t.Fatalf("first two resumable sessions = %#v, want qm-k/qm-l", got.Resumable[:2])
	}
}

// ---------------------------------------------------------------------------
// Prune can remove an old corrupt manifest when the server view is complete.
// ---------------------------------------------------------------------------

func TestPruneRemovesStaleCorruptManifest(t *testing.T) {
	t.Parallel()
	store := setupStore(t)

	// Write a corrupt manifest file directly
	corrupt := filepath.Join(store.Root(), "qm-corrupt.json")
	if err := os.WriteFile(corrupt, []byte(`{invalid json`), 0o644); err != nil {
		t.Fatalf("write corrupt: %v", err)
	}
	// Age it past the threshold
	old := time.Now().Add(-8 * 24 * time.Hour)
	if err := os.Chtimes(corrupt, old, old); err != nil {
		t.Fatalf("age corrupt: %v", err)
	}

	out := runCmd(t, store, sessionsRunner(), "session", "prune")
	var pruned pruneResult
	if err := json.Unmarshal([]byte(out), &pruned); err != nil {
		t.Fatalf("prune output is not JSON: %v\n%s", err, out)
	}
	if pruned.Pruned != 1 {
		t.Fatalf("pruned = %d, want 1", pruned.Pruned)
	}
	if _, err := os.Stat(corrupt); !os.IsNotExist(err) {
		t.Fatalf("corrupt manifest should be removed: %v", err)
	}
}

// ---------------------------------------------------------------------------
// Regression: list on nonexistent state dir does not create it (Codex F1)
// ---------------------------------------------------------------------------

func TestList_NonexistentStateDir_NoCreate(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "does-not-exist")
	store := state.OpenStore(dir)

	out := runCmd(t, store, sessionsRunner(), "session", "ls")
	got := decodeListOutput(t, out)
	if len(got.Active) != 0 || len(got.Resumable) != 0 {
		t.Fatalf("expected empty list, got: %#v", got)
	}
	if _, err := os.Stat(dir); err == nil {
		t.Fatal("list should not have created the state directory")
	}
}

// ---------------------------------------------------------------------------
// Regression: status rejects non-questmaster session IDs (Codex F2)
// ---------------------------------------------------------------------------

func TestStatus_NonQuestmasterSession_Rejected(t *testing.T) {
	t.Parallel()
	store := setupStore(t)

	_, err := runCmdErr(t, store, sessionsRunner("dev"), "session", "status", "dev")
	if err == nil {
		t.Fatal("expected error for non-questmaster session ID")
	}
}

// Creation now always verifies a dedicated server's root marker.
type ownedTestRunner struct {
	runner tmux.Runner
	root   string
}

func (r ownedTestRunner) Run(ctx context.Context, args ...string) (string, error) {
	if len(args) > 0 && args[0] == "show-options" {
		return tmuxconfig.RootMarker(r.root, "dev_previous"), nil
	}
	return r.runner.Run(ctx, args...)
}

func TestStatus_ReportsModeModelAndEffort(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	m := state.Manifest{
		SessionID: "qm-hl", TmuxServer: "dev_previous", Title: "headless", Cwd: "/home/user/code", SessionType: "worker",
		Agents: []state.AgentManifest{{
			Name: "claude", Role: "agent", CLI: "/usr/bin/claude", Mode: state.ModeHeadless,
			Model: "haiku", ReasoningEffort: "medium", ActualModel: "claude-haiku-5-5", ActualReasoningEffort: "medium", ActualModelName: "Haiku",
		}},
	}
	if err := store.Create(m); err != nil {
		t.Fatal(err)
	}
	out := runCmd(t, store, sessionsRunner("qm-hl"), "session", "status", "qm-hl")
	var got map[string]any
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("status output is not JSON: %v\n%s", err, out)
	}
	for key, want := range map[string]string{
		"mode": "headless", "model": "claude-haiku-5-5", "reasoning_effort": "medium", "model_name": "Haiku",
		"requested_model": "haiku", "requested_reasoning_effort": "medium",
	} {
		if got[key] != want {
			t.Errorf("status %s = %v, want %q\n%s", key, got[key], want, out)
		}
	}

	// A session that took the defaults reports no model keys: the fields only add.
	createManifest(t, store, "qm-plain", "plain", "/home/user/code", "regular")
	var plain map[string]any
	if err := json.Unmarshal([]byte(runCmd(t, store, sessionsRunner("qm-plain"), "session", "status", "qm-plain")), &plain); err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"model", "model_name", "reasoning_effort", "requested_model", "requested_reasoning_effort"} {
		if _, ok := plain[key]; ok {
			t.Errorf("a default launch reports %s", key)
		}
	}
	if plain["mode"] != "tui" {
		t.Errorf("mode = %v, want tui", plain["mode"])
	}
}

// getRepoColor returns a repo's color under root and whether one is set.
func getRepoColor(root, identity string) (state.RepoColor, bool, error) {
	m, err := state.NewRepoColorStore(root).Load()
	rc, ok := m[identity]
	return rc, ok, err
}
