//go:build linux || darwin

package message

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// git runs git in dir with a fixed identity and no user configuration.
func git(t *testing.T, dir string, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", append([]string{"-C", dir, "-c", "user.name=Example", "-c", "user.email=dev@example.com", "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main"}, args...)...)
	cmd.Env = append(gitEnv(), "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_SYSTEM=/dev/null")
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git %v: %v\n%s", args, err, out)
	}
	return strings.TrimSpace(string(out))
}

// newCheckout returns a clone of a fresh origin with one pushed commit on main.
func newCheckout(t *testing.T) (clone string) {
	t.Helper()
	root := t.TempDir()
	origin := filepath.Join(root, "origin.git")
	clone = filepath.Join(root, "clone")
	git(t, root, "init", "--bare", origin)
	git(t, root, "clone", origin, clone)
	commitFile(t, clone, "a.txt", "a")
	git(t, clone, "push", "-u", "origin", "HEAD:main")
	git(t, clone, "branch", "--set-upstream-to=origin/main", "main")
	return clone
}

func commitFile(t *testing.T, dir, name, content string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	git(t, dir, "add", name)
	git(t, dir, "commit", "-m", "add "+name)
}

func TestWorktreeTag(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name  string
		setup func(t *testing.T) string
		want  string // regexp
	}{
		{"clean and pushed", newCheckout, `^\[worktree: main @ [0-9a-f]{7}, clean, pushed\]$`},
		{"dirty", func(t *testing.T) string {
			dir := newCheckout(t)
			if err := os.WriteFile(filepath.Join(dir, "a.txt"), []byte("changed"), 0o600); err != nil {
				t.Fatal(err)
			}
			for _, name := range []string{"b.txt", "c.txt"} {
				if err := os.WriteFile(filepath.Join(dir, name), nil, 0o600); err != nil {
					t.Fatal(err)
				}
			}
			return dir
		}, `^\[worktree: main @ [0-9a-f]{7}, 3 uncommitted files, pushed\]$`},
		{"one unpushed commit", func(t *testing.T) string {
			dir := newCheckout(t)
			commitFile(t, dir, "b.txt", "b")
			return dir
		}, `^\[worktree: main @ [0-9a-f]{7}, clean, 1 commit not pushed\]$`},
		{"dirty and unpushed", func(t *testing.T) string {
			dir := newCheckout(t)
			commitFile(t, dir, "b.txt", "b")
			commitFile(t, dir, "c.txt", "c")
			if err := os.WriteFile(filepath.Join(dir, "d.txt"), nil, 0o600); err != nil {
				t.Fatal(err)
			}
			return dir
		}, `^\[worktree: main @ [0-9a-f]{7}, 1 uncommitted file, 2 commits not pushed\]$`},
		{"behind its upstream", func(t *testing.T) string {
			dir := newCheckout(t)
			git(t, dir, "reset", "--hard", "HEAD")
			commitFile(t, dir, "b.txt", "b")
			git(t, dir, "push", "origin", "HEAD:main")
			git(t, dir, "reset", "--hard", "HEAD~1")
			return dir
		}, `^\[worktree: main @ [0-9a-f]{7}, clean, pushed\]$`},
		{"no upstream", func(t *testing.T) string {
			dir := newCheckout(t)
			git(t, dir, "checkout", "-b", "feature")
			return dir
		}, `^\[worktree: feature @ [0-9a-f]{7}, clean, no upstream\]$`},
		{"detached head", func(t *testing.T) string {
			dir := newCheckout(t)
			git(t, dir, "checkout", "--detach")
			return dir
		}, `^\[worktree: detached @ [0-9a-f]{7}, clean, no upstream\]$`},
		{"no commits yet", func(t *testing.T) string {
			dir := t.TempDir()
			git(t, dir, "init")
			return dir
		}, `^$`},
		{"not a checkout", func(t *testing.T) string { return t.TempDir() }, `^$`},
		{"missing directory", func(t *testing.T) string { return filepath.Join(t.TempDir(), "gone") }, `^$`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			dir := tc.setup(t)
			got := worktreeTag(t.Context(), dir, gitStatus)
			if !regexp.MustCompile(tc.want).MatchString(got) {
				t.Fatalf("tag = %q, want match %s", got, tc.want)
			}
		})
	}
}

func TestWorktreeTagShowsHeadSha(t *testing.T) {
	t.Parallel()
	dir := newCheckout(t)
	want := git(t, dir, "rev-parse", "--short=7", "HEAD")
	if got := worktreeTag(t.Context(), dir, gitStatus); !strings.Contains(got, " @ "+want+",") {
		t.Fatalf("tag = %q, want head %s", got, want)
	}
}

// A worker's shell may export GIT_DIR; the line is still about the recorded cwd.
func TestWorktreeTagIgnoresGitDirFromEnvironment(t *testing.T) {
	dir := newCheckout(t)
	other := newCheckout(t)
	commitFile(t, other, "z.txt", "z")
	t.Setenv("GIT_DIR", filepath.Join(other, ".git"))
	t.Setenv("GIT_WORK_TREE", other)
	if got := worktreeTag(t.Context(), dir, gitStatus); !strings.HasSuffix(got, ", clean, pushed]") {
		t.Fatalf("tag = %q, want the cwd's own clean, pushed checkout", got)
	}
}

func TestWorktreeTagOmittedOnFailure(t *testing.T) {
	t.Parallel()
	for name, run := range map[string]gitStatusFunc{
		"git fails":      func(context.Context, string) (string, error) { return "", errors.New("exit status 128") },
		"git is missing": func(context.Context, string) (string, error) { return "", exec.ErrNotFound },
		"garbage output": func(context.Context, string) (string, error) { return "fatal: odd\n", nil },
		"empty output":   func(context.Context, string) (string, error) { return "", nil },
	} {
		if got := worktreeTag(t.Context(), "/tmp", run); got != "" {
			t.Errorf("%s: tag = %q, want none", name, got)
		}
	}
	if got := worktreeTag(t.Context(), "", func(context.Context, string) (string, error) {
		t.Error("git ran with no cwd")
		return "", nil
	}); got != "" {
		t.Errorf("no cwd: tag = %q", got)
	}
}

// A hung git costs the send at most worktreeTimeout, and never fails it.
func TestGitStatusIsBounded(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "git")
	if err := os.WriteFile(script, []byte("#!/bin/sh\nexec sleep 30\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	start := time.Now()
	if got := worktreeTag(t.Context(), "/tmp", gitStatus); got != "" {
		t.Fatalf("tag = %q, want none", got)
	}
	if elapsed := time.Since(start); elapsed > worktreeTimeout+2*time.Second {
		t.Fatalf("git ran %s, want at most about %s", elapsed, worktreeTimeout)
	}
}

func TestFormatWorktreeFromPorcelain(t *testing.T) {
	t.Parallel()
	const header = "# branch.oid 1a2b3c4d5e6f1a2b3c4d5e6f1a2b3c4d5e6f1a2b\n# branch.head feat\n"
	for _, tc := range []struct{ name, status, want string }{
		{"clean pushed", header + "# branch.upstream origin/feat\n# branch.ab +0 -0\n", "[worktree: feat @ 1a2b3c4, clean, pushed]"},
		{"entries of every kind", header + "# branch.upstream origin/feat\n# branch.ab +2 -1\n1 .M N... 100644 100644 100644 a b x\n2 R. N... 100644 100644 100644 a b R100 y\tz\nu UU N... 1 2 3 4 a b c w\n? new\n", "[worktree: feat @ 1a2b3c4, 4 uncommitted files, 2 commits not pushed]"},
		{"no upstream", header, "[worktree: feat @ 1a2b3c4, clean, no upstream]"},
		{"initial", "# branch.oid (initial)\n# branch.head main\n", ""},
	} {
		if got := formatWorktree(tc.status); got != tc.want {
			t.Errorf("%s: got %q, want %q", tc.name, got, tc.want)
		}
	}
}

func setCwd(t *testing.T, store *state.Store, id, cwd string) {
	t.Helper()
	if err := store.Update(id, func(m *state.Manifest) { m.Cwd = cwd }); err != nil {
		t.Fatal(err)
	}
}

// The line rides on the tmux fallback: the message is multi-line, so it goes by file, with
// the report's first line in the pointer and the line last in the file.
func TestReport_TmuxPathAppendsWorktreeLine(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	setCwd(t, store, "qm-w1", "/work/example-app")
	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	svc.gitStatus = func(_ context.Context, cwd string) (string, error) {
		if cwd != "/work/example-app" {
			t.Errorf("git ran in %q, want the worker's recorded cwd", cwd)
		}
		return "# branch.oid 1a2b3c4d5e6f\n# branch.head feat\n# branch.upstream origin/feat\n# branch.ab +0 -0\n", nil
	}
	if _, err := svc.Report(t.Context(), "qm-w1", "Status: DONE"); err != nil {
		t.Fatal(err)
	}
	if len(sent) != 1 || !strings.HasSuffix(sent[0], " First line: Status: DONE") {
		t.Fatalf("sent = %v", sent)
	}
	path := relayFilePathFromPointer(t, sent[0])
	t.Cleanup(func() { os.Remove(path) })
	content, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if want := "[WORKER:qm-w1] Status: DONE\n[worktree: feat @ 1a2b3c4, clean, pushed]\n"; string(content) != want {
		t.Fatalf("relay file = %q, want %q", content, want)
	}
}

func TestReport_GoesWithoutLineWhenGitFails(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	svc.gitStatus = func(context.Context, string) (string, error) { return "", errors.New("git exploded") }
	delivery, err := svc.Report(t.Context(), "qm-w1", "done")
	if err != nil || delivery.Delivery != DeliverySubmitted {
		t.Fatalf("report = %q, %v", delivery, err)
	}
	if len(sent) != 1 || sent[0] != "[WORKER:qm-w1] done" {
		t.Fatalf("sent = %v, want the bare report", sent)
	}
}

// The native inbox takes the whole message, line included, with no file and no pointer.
func TestReport_NativePathAppendsWorktreeLine(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-claude-native", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-claude-native")
	setCwd(t, store, "qm-w1", "/work/example-app")
	runner, frames, sent := claudeSocketFixture(t, store, "qm-claude-native")
	svc := newService(store, runner)
	svc.gitStatus = func(context.Context, string) (string, error) {
		return "# branch.oid 1a2b3c4d5e6f\n# branch.head feat\n1 .M N... 100644 100644 100644 a b x\n", nil
	}
	delivery, err := svc.Report(t.Context(), "qm-w1", "Status: DONE")
	if err != nil || delivery.Delivery != DeliveryAccepted {
		t.Fatalf("report = %q, %v; want accepted", delivery, err)
	}
	select {
	case frame := <-frames:
		if want := "<cross-session-message from-name=\"Questmaster\">\n[WORKER:qm-w1] Status: DONE\n[worktree: feat @ 1a2b3c4, 1 uncommitted file, no upstream]\n</cross-session-message>"; frame.Message.Content != want {
			t.Fatalf("frame = %q, want %q", frame.Message.Content, want)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the native socket got no frame")
	}
	if len(*sent) != 0 {
		t.Fatalf("typed %v, want nothing", *sent)
	}
}
