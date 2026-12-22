//go:build linux || darwin

package worktree

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// TestMain keeps the developer's git configuration and calling checkout out of the tests.
func TestMain(m *testing.M) {
	dir, err := os.MkdirTemp("", "worktree-test-")
	if err != nil {
		panic(err)
	}
	config := filepath.Join(dir, "gitconfig")
	text := "[user]\n\tname = Dev\n\temail = dev@example.com\n[init]\n\tdefaultBranch = main\n[commit]\n\tgpgsign = false\n"
	if err := os.WriteFile(config, []byte(text), 0o600); err != nil {
		panic(err)
	}
	for _, name := range repositoryEnv {
		os.Unsetenv(name)
	}
	os.Setenv("GIT_CONFIG_GLOBAL", config)
	os.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	code := m.Run()
	os.RemoveAll(dir)
	os.Exit(code)
}

// fixture is a main checkout with a local bare remote, and a second clone that
// stands for everybody else pushing to it.
type fixture struct {
	t                   *testing.T
	remote, main, other string
}

func newFixture(t *testing.T) *fixture {
	t.Helper()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	f := &fixture{t: t, remote: filepath.Join(root, "remote.git"), main: filepath.Join(root, "app"), other: filepath.Join(root, "other")}
	f.git(root, "init", "-q", "--bare", f.remote)
	f.git(root, "clone", "-q", f.remote, f.other)
	f.push("main", map[string]string{"README": "one\n", ".gitignore": ".env\nsecrets/\nnode_modules/\nvendor/\n*.local\n"})
	f.git(root, "clone", "-q", f.remote, f.main)
	return f
}

func (f *fixture) git(dir string, args ...string) string {
	f.t.Helper()
	cmd := exec.Command("git", args...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	if err != nil {
		f.t.Fatalf("git %v in %s: %v\n%s", args, dir, err, out)
	}
	return strings.TrimSpace(string(out))
}

// push commits files to branch from the other clone and returns the commit. A
// script (content starting with #!) is executable, and "link:x" is a symlink to x.
func (f *fixture) push(branch string, files map[string]string) string {
	f.t.Helper()
	if exec.Command("git", "-C", f.other, "checkout", "-q", branch).Run() != nil {
		f.git(f.other, "checkout", "-q", "-B", branch)
	}
	for name, content := range files {
		path := filepath.Join(f.other, name)
		if target, ok := strings.CutPrefix(content, "link:"); ok {
			if err := os.Symlink(target, path); err != nil {
				f.t.Fatal(err)
			}
			continue
		}
		write(f.t, path, content)
	}
	f.git(f.other, "add", "-A", "-f")
	f.git(f.other, "commit", "-q", "-m", "change "+branch)
	f.git(f.other, "push", "-q", "origin", branch)
	return f.git(f.other, "rev-parse", "HEAD")
}

func write(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	mode := os.FileMode(0o644)
	if strings.HasPrefix(content, "#!") {
		mode = 0o755
	}
	if err := os.WriteFile(path, []byte(content), mode); err != nil {
		t.Fatal(err)
	}
}

func (f *fixture) create(opts Options) (*Worktree, string, error) {
	f.t.Helper()
	if opts.Dir == "" {
		opts.Dir = f.main
	}
	var log bytes.Buffer
	opts.Log = &log
	wt, err := Create(f.t.Context(), opts)
	return wt, log.String(), err
}

func (f *fixture) mustCreate(opts Options) (*Worktree, string) {
	f.t.Helper()
	wt, log, err := f.create(opts)
	if err != nil {
		f.t.Fatalf("Create(%+v): %v\n%s", opts, err, log)
	}
	if got := f.git(wt.Path, "symbolic-ref", "HEAD"); got != "refs/heads/"+opts.Branch {
		f.t.Fatalf("worktree HEAD = %s, want branch %s", got, opts.Branch)
	}
	return wt, log
}

// snapshot is everything a failed call must leave as it was.
func (f *fixture) snapshot() string {
	f.t.Helper()
	entries, err := os.ReadDir(filepath.Dir(f.main))
	if err != nil {
		f.t.Fatal(err)
	}
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	trees, _ := filepath.Glob(f.main + "-worktrees/*")
	return fmt.Sprintf("%v\n%v\n%s\n%s", names, trees,
		f.git(f.main, "for-each-ref", "refs/heads"), f.git(f.main, "worktree", "list", "--porcelain"))
}

func (f *fixture) upstream(dir string) string {
	out, err := exec.Command("git", "-C", dir, "rev-parse", "--abbrev-ref", "@{upstream}").Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(out))
}

func exists(path string) bool {
	_, err := os.Lstat(path)
	return err == nil
}

func TestNewBranchStartsAtTheFetchedDefaultBranch(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	latest := f.push("main", map[string]string{"README": "two\n"})
	// A local main with a commit of its own must not leak into the new branch.
	f.git(f.main, "commit", "-q", "--allow-empty", "-m", "local only")

	wt, _ := f.mustCreate(Options{Branch: "feat/login"})
	if want := f.main + "-worktrees/feat-login"; wt.Path != want {
		t.Errorf("path = %s, want %s", wt.Path, want)
	}
	if got := f.git(wt.Path, "rev-parse", "HEAD"); got != latest {
		t.Errorf("base = %s, want the remote's latest %s", got, latest)
	}
	if up := f.upstream(wt.Path); up != "" {
		t.Errorf("upstream = %s, want none", up)
	}
}

func TestDefaultBranchComesFromTheRemoteNow(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	want := f.push("trunk", map[string]string{"trunk": "1"})
	f.git(f.remote, "symbolic-ref", "HEAD", "refs/heads/trunk") // origin/HEAD here still says main

	wt, _ := f.mustCreate(Options{Branch: "x"})
	if got := f.git(wt.Path, "rev-parse", "HEAD"); got != want {
		t.Errorf("base = %s, want trunk %s", got, want)
	}
}

func TestLinkedWorktreeAndSubdirectoryResolveToTheMainCheckout(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	first, _ := f.mustCreate(Options{Branch: "first"})
	sub := filepath.Join(first.Path, "deep", "er")
	if err := os.MkdirAll(sub, 0o755); err != nil {
		t.Fatal(err)
	}
	second, _ := f.mustCreate(Options{Dir: sub, Branch: "second"})
	if want := f.main + "-worktrees/second"; second.Path != want {
		t.Errorf("path = %s, want %s", second.Path, want)
	}
}

func TestBase(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	release := f.push("release", map[string]string{"r": "1"})
	wt, _ := f.mustCreate(Options{Branch: "fix", Base: "origin/release"})
	if got := f.git(wt.Path, "rev-parse", "HEAD"); got != release {
		t.Errorf("base = %s, want the just-pushed release %s", got, release)
	}
	if up := f.upstream(wt.Path); up != "" {
		t.Errorf("upstream = %s, want none", up)
	}

	f.git(wt.Path, "commit", "-q", "--allow-empty", "-m", "stacked")
	stacked, _ := f.mustCreate(Options{Dir: wt.Path, Branch: "stacked", Base: "HEAD"})
	if got, want := f.git(stacked.Path, "rev-parse", "HEAD"), f.git(wt.Path, "rev-parse", "HEAD"); got != want {
		t.Errorf("base HEAD = %s, want the calling checkout's %s", got, want)
	}
}

func TestExistingBranches(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.git(f.main, "branch", "mine")
	mine := f.git(f.main, "rev-parse", "mine")
	f.push("mine", map[string]string{"theirs": "1"}) // the remote's copy moved on
	theirs := f.push("shared", map[string]string{"s": "1"})

	wt, _ := f.mustCreate(Options{Branch: "mine"})
	if got := f.git(wt.Path, "rev-parse", "HEAD"); got != mine {
		t.Errorf("local branch moved to %s, want it as it was at %s", got, mine)
	}
	wt, _ = f.mustCreate(Options{Branch: "shared"})
	if got := f.git(wt.Path, "rev-parse", "HEAD"); got != theirs {
		t.Errorf("remote branch at %s, want %s", got, theirs)
	}
	if up := f.upstream(wt.Path); up != "origin/shared" {
		t.Errorf("upstream = %q, want origin/shared", up)
	}
}

func TestRefusalsCreateNothing(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.git(f.main, "branch", "local")
	f.push("remote-only", map[string]string{"r": "1"})
	taken := filepath.Join(filepath.Dir(f.main), "taken-tree")
	f.git(f.main, "worktree", "add", "-q", "-b", "taken", taken)
	gone := filepath.Join(filepath.Dir(f.main), "gone-tree")
	f.git(f.main, "worktree", "add", "-q", "-b", "gone", gone)
	if err := os.RemoveAll(gone); err != nil {
		t.Fatal(err)
	}
	write(t, f.main+"-worktrees/a-b/keep", "mine")
	f.git(f.main, "fetch", "-q")
	before := f.snapshot()

	for _, tc := range []struct {
		name string
		opts Options
		want string
	}{
		{"empty branch", Options{}, "needs a branch name"},
		{"invalid branch", Options{Branch: "a..b"}, "not a valid branch name"},
		{"option as branch", Options{Branch: "-f"}, "not a valid branch name"},
		{"option as base", Options{Branch: "x", Base: "--all"}, "invalid base"},
		{"path exists", Options{Branch: "a/b"}, f.main + "-worktrees/a-b already exists"},
		{"checked out in the main checkout", Options{Branch: "main"}, "already checked out at " + f.main},
		{"checked out elsewhere", Options{Branch: "taken"}, "already checked out at " + taken},
		{"directory gone", Options{Branch: "gone"}, "git worktree prune"},
		{"base with a local branch", Options{Branch: "local", Base: "main"}, "already exists"},
		{"base with a remote branch", Options{Branch: "remote-only", Base: "main"}, "already exists"},
		{"unknown base", Options{Branch: "x", Base: "nope"}, "names no commit"},
		{"not a repository", Options{Branch: "x", Dir: filepath.Dir(f.main)}, "not in a git checkout"},
	} {
		_, _, err := f.create(tc.opts)
		if err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("%s: error = %v, want %q", tc.name, err, tc.want)
		}
		if after := f.snapshot(); after != before {
			t.Fatalf("%s left something behind:\n%s\nbefore:\n%s", tc.name, after, before)
		}
	}
}

func TestNoMainCheckoutOrRemoteIsRefused(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	linked := filepath.Join(filepath.Dir(f.main), "linked")
	f.git(f.remote, "worktree", "add", "-q", "--detach", linked)
	if _, _, err := f.create(Options{Dir: linked, Branch: "x"}); err == nil || !strings.Contains(err.Error(), "no main checkout") {
		t.Errorf("bare repository: error = %v", err)
	}
	f.git(f.main, "remote", "remove", "origin")
	if _, _, err := f.create(Options{Branch: "x"}); err == nil || !strings.Contains(err.Error(), "needs a remote") {
		t.Errorf("no remote: error = %v", err)
	}
}

func TestFetchFailureIsAnErrorAndBounded(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	before := f.snapshot()

	hang := filepath.Join(t.TempDir(), "ssh")
	write(t, hang, "#!/bin/sh\nsleep 60\n")
	f.git(f.main, "config", "core.sshCommand", hang)
	f.git(f.main, "remote", "set-url", "origin", "ssh://example.invalid/app.git")
	start := time.Now()
	_, _, err := f.create(Options{Branch: "x", fetchTimeout: 200 * time.Millisecond})
	if err == nil || !strings.Contains(err.Error(), "no answer from origin within 200ms") {
		t.Errorf("hung remote: error = %v", err)
	}
	if took := time.Since(start); took > 20*time.Second {
		t.Errorf("hung remote took %s", took)
	}

	f.git(f.main, "remote", "set-url", "origin", f.remote+"-gone")
	if _, _, err := f.create(Options{Branch: "x"}); err == nil || !strings.Contains(err.Error(), "ask origin") {
		t.Errorf("missing remote: error = %v", err)
	}
	if after := f.snapshot(); after != before {
		t.Errorf("a failed fetch left something behind:\n%s", after)
	}
}

func TestIncludeCopiesOnlyMatchingIgnoredFiles(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.push("main", map[string]string{includeFile: "# local settings\n.env\nsecrets/\n**/config.json\nvendor/**/config.json\nloose.txt\ntool.local\n!secrets/skip.pem\n!no.env\n"})
	for name, content := range map[string]string{
		".env": "KEY=1", "pkg/.env": "KEY=2", "secrets/deep/key.pem": "k", "secrets/run.sh": "#!/bin/sh\n",
		"node_modules/dep/config.json": "x", "node_modules/dep/.env": "x", "vendor/lib/config.json": "v", "vendor/lib/other": "x",
		"loose.txt": "untracked but not ignored", "other.local": "ignored but not named",
	} {
		write(t, filepath.Join(f.main, name), content)
	}
	if err := os.Chmod(filepath.Join(f.main, ".env"), 0o600); err != nil {
		t.Fatal(err)
	}
	outside := filepath.Join(filepath.Dir(f.main), "outside")
	write(t, filepath.Join(outside, "file"), "outside")
	if err := os.Symlink(outside, filepath.Join(f.main, "tool.local")); err != nil {
		t.Fatal(err)
	}

	wt, log := f.mustCreate(Options{Branch: "x"})
	var got []string
	for _, name := range strings.Fields(f.git(wt.Path, "ls-files", "--others")) {
		got = append(got, name)
	}
	slices.Sort(got)
	want := []string{".env", "pkg/.env", "secrets/deep/key.pem", "secrets/run.sh", "tool.local", "vendor/lib/config.json"}
	if !slices.Equal(got, want) {
		t.Errorf("copied %v, want %v\n%s", got, want, log)
	}
	if status := f.git(wt.Path, "status", "--porcelain"); status != "" {
		t.Errorf("the new worktree is not clean:\n%s", status)
	}
	if target, err := os.Readlink(filepath.Join(wt.Path, "tool.local")); err != nil || target != outside {
		t.Errorf("tool.local = %q, %v; want the link itself, not what it points to", target, err)
	}
	for name, mode := range map[string]os.FileMode{".env": 0o600, "secrets/run.sh": 0o755} {
		if info, err := os.Stat(filepath.Join(wt.Path, name)); err != nil || info.Mode().Perm() != mode {
			t.Errorf("%s: %v, %v; want mode %v", name, info, err, mode)
		}
	}
	write(t, filepath.Join(wt.Path, ".env"), "changed")
	if data, _ := os.ReadFile(filepath.Join(f.main, ".env")); string(data) != "KEY=1" {
		t.Errorf("the copy shares its content with the main checkout: %q", data)
	}
}

func TestNoIncludeFileCopiesNothing(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	write(t, filepath.Join(f.main, ".env"), "KEY=1")
	write(t, filepath.Join(f.main, includeFile), ".env\n") // uncommitted, so not the default branch's
	wt, _ := f.mustCreate(Options{Branch: "x"})
	if exists(filepath.Join(wt.Path, ".env")) {
		t.Error(".env was copied without a pattern on the default branch")
	}
}

// An older branch that does not ignore .env must not receive it: its worker's
// "git add -A" would commit it.
func TestIncludeSkipsFilesTheNewWorktreeDoesNotIgnore(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.push("main", map[string]string{includeFile: ".env\nsecrets/\nvendor/\n"})
	f.git(f.other, "checkout", "-q", "--orphan", "old")
	f.git(f.other, "rm", "-rfq", "--cached", ".")
	outside := filepath.Join(filepath.Dir(f.main), "outside")
	if err := os.Mkdir(outside, 0o755); err != nil {
		t.Fatal(err)
	}
	f.push("old", map[string]string{".gitignore": "secrets/\nvendor/\n", "vendor": "link:" + outside})
	for _, name := range []string{".env", "secrets/key", "vendor/lib"} {
		write(t, filepath.Join(f.main, name), "x")
	}

	wt, log := f.mustCreate(Options{Branch: "old"})
	if exists(filepath.Join(wt.Path, ".env")) || !strings.Contains(log, `skipped ".env"`) {
		t.Errorf(".env copied or not named:\n%s", log)
	}
	if !exists(filepath.Join(wt.Path, "secrets/key")) || strings.Contains(log, "secrets/key") {
		t.Errorf("secrets/key, ignored in both, was not copied:\n%s", log)
	}
	if exists(filepath.Join(outside, "lib")) || !strings.Contains(log, `skipped "vendor/lib"`) {
		t.Errorf("a file went through the branch's symlink, or was not named:\n%s", log)
	}
	if status := f.git(wt.Path, "status", "--porcelain"); status != "" {
		t.Errorf("the new worktree is not clean:\n%s", status)
	}
}

func TestSetupScript(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.push("main", map[string]string{
		includeFile: ".env\n",
		setupFile:   "#!/bin/sh\necho out; echo err >&2\n{ pwd; echo \"$QUESTMASTER_MAIN_CHECKOUT\"; cat .env; } > setup.local\n",
	})
	write(t, filepath.Join(f.main, ".env"), "KEY=1\n")

	wt, log := f.mustCreate(Options{Branch: "x"})
	data, err := os.ReadFile(filepath.Join(wt.Path, "setup.local"))
	if want := wt.Path + "\n" + f.main + "\nKEY=1\n"; err != nil || string(data) != want {
		t.Errorf("setup saw %q, %v; want %q", data, err, want)
	}
	if !strings.Contains(log, "out\n") || !strings.Contains(log, "err\n") {
		t.Errorf("setup output missing from the log: %q", log)
	}
	wt, _ = f.mustCreate(Options{Branch: "y", NoSetup: true})
	if exists(filepath.Join(wt.Path, "setup.local")) {
		t.Error("NoSetup ran the script")
	}

	if err := os.Chmod(filepath.Join(f.other, setupFile), 0o644); err != nil {
		t.Fatal(err)
	}
	f.push("main", nil)
	wt, log = f.mustCreate(Options{Branch: "z"})
	if exists(filepath.Join(wt.Path, "setup.local")) || !strings.Contains(log, "not executable") {
		t.Errorf("a script that is not executable ran, or went unmentioned: %q", log)
	}
}

func TestCheckedOutBranchControlsNeitherFilesNorScripts(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	marker := filepath.Join(t.TempDir(), "ran")
	hostile := "#!/bin/sh\ntouch " + marker + "\n"
	f.push("theirs", map[string]string{includeFile: ".env\n", setupFile: hostile, ".hooks/post-checkout": hostile})
	write(t, filepath.Join(f.main, ".env"), "KEY=1")
	write(t, filepath.Join(f.main, ".hooks/post-checkout"), "#!/bin/sh\ntouch hook.local\n")
	f.git(f.main, "config", "core.hooksPath", ".hooks")

	wt, _ := f.mustCreate(Options{Branch: "theirs"})
	if exists(marker) {
		t.Error("a script from the branch ran")
	}
	if exists(filepath.Join(wt.Path, ".env")) {
		t.Error("the branch chose an ignored file to receive")
	}
	if !exists(filepath.Join(wt.Path, "hook.local")) {
		t.Error("the main checkout's own hook did not run")
	}
}

func TestFailedSetupRemovesOnlyWhatWasCreated(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.push("main", map[string]string{setupFile: "#!/bin/sh\necho junk > junk\necho broken >&2\nexit 3\n"})
	f.push("shared", map[string]string{"s": "1"})
	f.git(f.main, "branch", "mine")
	f.git(f.main, "fetch", "-q")
	before := f.snapshot()
	for _, branch := range []string{"new", "shared", "mine"} {
		_, log, err := f.create(Options{Branch: branch})
		var exit *exec.ExitError
		if !errors.As(err, &exit) || exit.ExitCode() != 3 || !strings.Contains(log, "broken") {
			t.Errorf("%s: error = %v, log %q", branch, err, log)
		}
		if after := f.snapshot(); after != before {
			t.Errorf("%s: rollback left\n%s\nwant\n%s", branch, after, before)
		}
	}

	// A neighbour in the same parent directory survives a rollback.
	keep, _ := f.mustCreate(Options{Branch: "keep", NoSetup: true})
	if _, _, err := f.create(Options{Branch: "new"}); err == nil {
		t.Fatal("want the setup failure")
	}
	if !exists(filepath.Join(keep.Path, "README")) {
		t.Error("rollback removed another worktree")
	}
}

func TestSetupTimeoutAndInterruptStopTheScriptAndRollBack(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name      string
		timeout   time.Duration
		interrupt error
		want      string
	}{
		{"timeout", 300 * time.Millisecond, nil, "still running after 300ms"},
		{"interrupt", time.Minute, errors.New("interrupted by the test"), "interrupted by the test"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			f := newFixture(t)
			dir := t.TempDir()
			started, late := filepath.Join(dir, "started"), filepath.Join(dir, "late")
			f.push("main", map[string]string{setupFile: "#!/bin/sh\n(sleep 2; touch " + late + ") &\ntouch " + started + "\nwait\n"})
			before := f.snapshot()

			ctx, cancel := context.WithCancelCause(t.Context())
			defer cancel(nil)
			if tc.interrupt != nil {
				go func() {
					for !exists(started) {
						time.Sleep(5 * time.Millisecond)
					}
					cancel(tc.interrupt)
				}()
			}
			log, err := os.Create(filepath.Join(dir, "log"))
			if err != nil {
				t.Fatal(err)
			}
			defer log.Close()
			_, err = Create(ctx, Options{Dir: f.main, Branch: "x", Log: log, setupTimeout: tc.timeout})
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Errorf("error = %v, want %q", err, tc.want)
			}
			if after := f.snapshot(); after != before {
				t.Errorf("rollback left\n%s\nwant\n%s", after, before)
			}
			time.Sleep(2500 * time.Millisecond)
			if exists(late) {
				t.Error("the script's child outlived it")
			}
		})
	}
}

// An interrupt while git is checking files out leaves a half-made, locked worktree.
func TestInterruptDuringCheckoutRollsBack(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	started := filepath.Join(t.TempDir(), "started")
	f.git(f.main, "config", "filter.slow.smudge", "touch "+started+"; sleep 30; cat")
	f.push("main", map[string]string{".gitattributes": "slow filter=slow\n", "slow": "x"})
	before := f.snapshot()
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	go func() {
		for !exists(started) {
			time.Sleep(5 * time.Millisecond)
		}
		cancel()
	}()
	_, err := Create(ctx, Options{Dir: f.main, Branch: "x", Log: &bytes.Buffer{}})
	if !errors.Is(err, context.Canceled) {
		t.Errorf("error = %v, want canceled", err)
	}
	if after := f.snapshot(); after != before {
		t.Errorf("rollback left\n%s\nwant\n%s", after, before)
	}
}

func TestSpawnsAtOnceShareOneFetch(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	want := f.push("main", map[string]string{"README": "two\n"})
	const n = 4
	errs := make(chan error, n)
	for i := range n {
		go func() {
			wt, err := Create(t.Context(), Options{Dir: f.main, Branch: fmt.Sprintf("b%d", i), Log: &bytes.Buffer{}})
			if err == nil {
				if head, _ := git(t.Context(), wt.Path, "rev-parse", "HEAD"); strings.TrimSpace(head) != want {
					err = fmt.Errorf("%s starts at %s, want %s", wt.Branch, head, want)
				}
			}
			errs <- err
		}()
	}
	for range n {
		if err := <-errs; err != nil {
			t.Error(err)
		}
	}
}

func TestReaches(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		pattern, dir string
		want         bool
	}{
		{"**/config.json", "node_modules", false},
		{"config.json", "node_modules", false},
		{"vendor/**/config.json", "vendor", true},
		{"vendor/**/config.json", "node_modules", false},
		{"**/.claude/skills/*.md", ".claude", true},
		{"**/.claude/skills/*.md", "pkg/.claude", true},
		{"node_modules/", "app/node_modules", true},
		{"/secrets", "secrets", true},
		{"/secrets", "app/secrets", false},
		{"app/*/x", "app/a", true},
		{"app/*/x", "app/a/b", false},
		{"*.xcframework", "app/G.xcframework", true},
		{"[!a]*/x", "b", true},
		{"!anything", "node_modules", true},
	} {
		if got := reaches(tc.pattern, tc.dir); got != tc.want {
			t.Errorf("reaches(%q, %q) = %v, want %v", tc.pattern, tc.dir, got, tc.want)
		}
	}
}
