//go:build linux || darwin

package cmd

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

// newSpawnRepo returns a checkout of a local bare remote whose default branch
// carries files, and a store with a master working in that checkout.
func newSpawnRepo(t *testing.T, files map[string]string) (*state.Store, string) {
	t.Helper()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	config := filepath.Join(root, "gitconfig")
	if err := os.WriteFile(config, []byte("[user]\n\tname = Dev\n\temail = dev@example.com\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("GIT_CONFIG_GLOBAL", config)
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	remote, repo := filepath.Join(root, "remote.git"), filepath.Join(root, "app")
	runGit(t, root, "init", "-q", "--bare", "-b", "main", remote)
	runGit(t, root, "clone", "-q", remote, repo)
	runGit(t, repo, "checkout", "-q", "-B", "main")
	for name, content := range files {
		path := filepath.Join(repo, name)
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	runGit(t, repo, "add", "-A")
	runGit(t, repo, "commit", "-q", "--allow-empty", "-m", "first")
	runGit(t, repo, "push", "-q", "origin", "main")

	store := setupStore(t)
	writeAgentConfig(t, repo)
	prependStubQuestmasterToPath(t)
	createManifest(t, store, "qm-master", "orch", repo, "master")
	return store, repo
}

func runGit(t *testing.T, dir string, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", args...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git %v: %v\n%s", args, err, out)
	}
	return strings.TrimSpace(string(out))
}

// requireNoWorktree fails when a refused or failed spawn left a worktree, branch or worker.
func requireNoWorktree(t *testing.T, store *state.Store, repo string) {
	t.Helper()
	if _, err := os.Lstat(repo + "-worktrees"); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("%s-worktrees was left behind (%v)", repo, err)
	}
	if got := runGit(t, repo, "for-each-ref", "--format=%(refname:short)", "refs/heads"); got != "main" {
		t.Errorf("branches = %q, want only main", got)
	}
	if got := runGit(t, repo, "worktree", "list"); strings.Contains(got, "\n") {
		t.Errorf("worktrees = %q, want only the main checkout", got)
	}
	if workers, err := store.GetWorkers("qm-master"); err != nil || len(workers) > 1 {
		t.Errorf("workers = %v, %v; want none added", workers, err)
	}
}

func failingRunner(command string, err error) *mockRunner {
	pass := allPassRunner()
	return &mockRunner{fn: func(ctx context.Context, args ...string) (string, error) {
		if len(args) > 0 && args[0] == command {
			return "", err
		}
		return pass.Run(ctx, args...)
	}}
}

func TestSpawnWorktreeStartsTheWorkerThere(t *testing.T) {
	store, repo := newSpawnRepo(t, nil)
	out := runCmd(t, store, allPassRunner(), "worker", "spawn", "--master", "qm-master", "--worktree", "feat/x", "Build")
	var got struct {
		SessionID string `json:"session_id"`
		Cwd       string `json:"cwd"`
		Worktree  string `json:"worktree"`
		Branch    string `json:"branch"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatal(err)
	}
	want := repo + "-worktrees/feat-x"
	if got.Worktree != want || got.Cwd != want || got.Branch != "feat/x" {
		t.Errorf("output = %+v, want the worktree %s on feat/x", got, want)
	}
	m, err := store.Read(got.SessionID)
	if err != nil || m.Cwd != want {
		t.Errorf("manifest cwd = %q, %v; want %s", m.Cwd, err, want)
	}
	if head := runGit(t, want, "symbolic-ref", "--short", "HEAD"); head != "feat/x" {
		t.Errorf("worktree is on %s", head)
	}

	// Without the flag the output is what it was.
	out = runCmd(t, store, allPassRunner(), "worker", "spawn", "--master", "qm-master", "Plain")
	if strings.Contains(out, `"worktree"`) || strings.Contains(out, `"branch"`) {
		t.Errorf("plain spawn output gained worktree fields: %s", out)
	}
}

func TestSpawnWorktreeChecksEverythingBeforeCreating(t *testing.T) {
	// The setup script would show that the worktree was made and then removed.
	marker := filepath.Join(t.TempDir(), "setup-ran")
	store, repo := newSpawnRepo(t, map[string]string{".questmaster/worktree-setup": "#!/bin/sh\ntouch " + marker + "\n"})
	if err := store.Create(state.Manifest{SessionID: "qm-taken", TmuxServer: "dev_previous", Title: "Taken", Cwd: repo}); err != nil {
		t.Fatal(err)
	}
	if err := store.AddWorker("qm-master", "qm-taken"); err != nil {
		t.Fatal(err)
	}
	if err := store.Create(state.Manifest{SessionID: "qm-shell", TmuxServer: "dev_previous", Cwd: repo}); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name string
		args []string
		want string
	}{
		{"no title", []string{"--master", "qm-master"}, "title is required"},
		{"long title", []string{"--master", "qm-master", strings.Repeat("x", 17)}, "at most 16"},
		{"title clash", []string{"--master", "qm-master", "taken"}, "qm-taken"},
		{"unknown agent", []string{"--master", "qm-master", "--agent", "nope", "New"}, "nope"},
		{"agent refuses a flag", []string{"--master", "qm-master", "--agent", "codex", "--chrome", "New"}, "--chrome is not supported"},
		{"not a master", []string{"--master", "qm-shell", "New"}, "not a master"},
		{"missing master", []string{"--master", "qm-absent", "New"}, "read master manifest"},
	} {
		_, err := runCmdErr(t, store, allPassRunner(), append([]string{"worker", "spawn", "--worktree", "x"}, tc.args...)...)
		if err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("%s: error = %v, want %q", tc.name, err, tc.want)
		}
	}
	if _, err := os.Stat(marker); err == nil {
		t.Error("a refused spawn had made the worktree first")
	}
	requireNoWorktree(t, store, repo)

	for _, args := range [][]string{{"--base", "main"}, {"--no-setup"}, {"--worktree", ""}} {
		args = append([]string{"worker", "spawn", "--master", "qm-master", "New"}, args...)
		if _, err := runCmdErr(t, store, allPassRunner(), args...); err == nil || !strings.Contains(err.Error(), "--worktree") {
			t.Errorf("%v: error = %v, want a refusal that names --worktree", args, err)
		}
	}
}

func TestSpawnWorktreeIsRemovedWhenTheLaunchFails(t *testing.T) {
	for _, command := range []string{"new-session", "respawn-pane"} {
		t.Run(command, func(t *testing.T) {
			store, repo := newSpawnRepo(t, nil)
			runner := failingRunner(command, &tmux.ExitError{Code: 1, Stderr: "no space for a pane"})
			_, err := runCmdErr(t, store, runner, "worker", "spawn", "--master", "qm-master", "--worktree", "x", "New")
			if err == nil || !strings.Contains(err.Error(), "no space for a pane") {
				t.Fatalf("error = %v, want the tmux failure", err)
			}
			requireNoWorktree(t, store, repo)
		})
	}
}

func TestSpawnWorktreeStaysOnceTheAgentHasStarted(t *testing.T) {
	store, repo := newSpawnRepo(t, nil)
	respawned := false
	pass := allPassRunner()
	runner := &mockRunner{fn: func(ctx context.Context, args ...string) (string, error) {
		if respawned && args[0] != "kill-session" {
			return "", &tmux.ExitError{Code: 1, Stderr: "lost the server"}
		}
		respawned = respawned || args[0] == "respawn-pane"
		return pass.Run(ctx, args...)
	}}
	_, err := runCmdErr(t, store, runner, "worker", "spawn", "--master", "qm-master", "--worktree", "x", "New")
	if !respawned || err == nil || !strings.Contains(err.Error(), "was left in place") {
		t.Fatalf("respawned = %v, error = %v; want a failure after the agent started", respawned, err)
	}
	if head := runGit(t, repo+"-worktrees/x", "symbolic-ref", "--short", "HEAD"); head != "x" {
		t.Errorf("worktree is on %s, want x", head)
	}
}

func TestSpawnWorktreeInterruptRollsBack(t *testing.T) {
	started := filepath.Join(t.TempDir(), "started")
	store, repo := newSpawnRepo(t, map[string]string{".questmaster/worktree-setup": "#!/bin/sh\ntouch " + started + "\nexec sleep 60\n"})
	go func() {
		for {
			if _, err := os.Stat(started); err == nil {
				_ = syscall.Kill(os.Getpid(), syscall.SIGTERM) // the spawn has taken the signal by now
				return
			}
			time.Sleep(5 * time.Millisecond)
		}
	}()
	_, err := runCmdErr(t, store, allPassRunner(), "worker", "spawn", "--master", "qm-master", "--worktree", "x", "New")
	if err == nil || !strings.Contains(err.Error(), "terminated") {
		t.Fatalf("error = %v, want the signal named", err)
	}
	requireNoWorktree(t, store, repo)
}
