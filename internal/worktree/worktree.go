// Package worktree makes the git worktree a new worker starts in: a fresh base,
// the ignored files .worktreeinclude names, and the repository's setup script.
//
// It creates and, for a call that fails, undoes exactly what that call created.
// Nothing here removes any other worktree or branch.
package worktree

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	// fetchTimeout bounds the two calls that ask the remote.
	fetchTimeout = 2 * time.Minute
	// setupTimeout bounds the repository's setup script.
	setupTimeout = 5 * time.Minute
	// removeTimeout bounds the undo, which runs even when the caller was interrupted.
	removeTimeout = time.Minute
)

// Options describes the worktree to make.
type Options struct {
	// Dir is any directory in a checkout of the repository.
	Dir string
	// Branch is checked out as it is when it exists, else created.
	Branch string
	// Base is the commit a new branch starts from. Empty takes the remote's
	// default branch as just fetched.
	Base string
	// NoSetup skips the repository's setup script.
	NoSetup bool
	// Log takes notes and the setup script's output.
	Log io.Writer

	fetchTimeout, setupTimeout time.Duration // zero takes the defaults above
}

// Worktree is a worktree this process made.
type Worktree struct {
	Path   string
	Branch string

	main          string // main checkout
	madeParent    bool
	madePath      bool
	createdBranch bool
}

// Create makes the worktree beside the repository's main checkout. On any
// error, an interrupted ctx included, it has removed what it made.
func Create(ctx context.Context, opts Options) (*Worktree, error) {
	if opts.fetchTimeout == 0 {
		opts.fetchTimeout = fetchTimeout
	}
	if opts.setupTimeout == 0 {
		opts.setupTimeout = setupTimeout
	}
	wt, err := create(ctx, opts)
	if err == nil && ctx.Err() != nil {
		err = context.Cause(ctx)
	}
	if err != nil {
		if wt != nil {
			err = errors.Join(err, wt.Remove())
		}
		return nil, err
	}
	return wt, nil
}

// create returns a non-nil Worktree with an error once there may be something to undo.
func create(ctx context.Context, opts Options) (*Worktree, error) {
	if err := validateBranch(ctx, opts.Branch); err != nil {
		return nil, err
	}
	if strings.HasPrefix(opts.Base, "-") {
		return nil, fmt.Errorf("invalid base %q", opts.Base)
	}
	main, err := mainCheckout(ctx, opts.Dir)
	if err != nil {
		return nil, err
	}
	path := Path(main, opts.Branch)
	if _, err := os.Lstat(path); err == nil {
		return nil, fmt.Errorf("the worktree path %s already exists; use --cwd to start a worker in an existing worktree", path)
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	if err := requireUnused(ctx, main, opts.Branch, path); err != nil {
		return nil, err
	}
	local, err := commitOf(ctx, main, "refs/heads/"+opts.Branch)
	if err != nil {
		return nil, err
	}
	if local != "" && opts.Base != "" {
		return nil, baseWithBranchError(opts.Branch)
	}

	remote, err := fetchRemote(ctx, main, opts.Branch, opts.fetchTimeout)
	if err != nil {
		return nil, err
	}
	var branchArgs []string // makes the branch, when it is not there yet
	switch {
	case local != "":
	case remote.hasBranch && opts.Base != "":
		return nil, baseWithBranchError(opts.Branch)
	case remote.hasBranch:
		branchArgs = []string{"branch", "--track", opts.Branch, "refs/remotes/" + remote.name + "/" + opts.Branch}
	case opts.Base != "":
		// A relative base such as HEAD is the caller's checkout's, not the main one's.
		base, err := commitOf(ctx, opts.Dir, opts.Base)
		if err != nil {
			return nil, err
		}
		if base == "" {
			return nil, fmt.Errorf("base %q names no commit here; a branch that is only on the remote is %s/<branch>", opts.Base, remote.name)
		}
		branchArgs = []string{"branch", "--no-track", opts.Branch, base}
	default:
		branchArgs = []string{"branch", "--no-track", opts.Branch, remote.commit}
	}
	files, err := readRepoFiles(ctx, main, remote.commit)
	if err != nil {
		return nil, err
	}

	for _, note := range files.notes {
		fmt.Fprintf(opts.Log, "questmaster: %s on %s/%s %s\n", note.path, remote.name, remote.branch, note.text)
	}

	wt := &Worktree{Path: path, Branch: opts.Branch, main: main}
	if err := wt.claimPath(); err != nil {
		return wt, err
	}
	if len(branchArgs) > 0 {
		// Never interrupted, so whether this call made the branch is always known.
		if _, err := git(context.WithoutCancel(ctx), main, branchArgs...); err != nil {
			return wt, err
		}
		wt.createdBranch = true
	}
	hooks, err := hooksPathArgs(ctx, main)
	if err != nil {
		return wt, err
	}
	if _, err := git(ctx, main, append(hooks, "worktree", "add", path, opts.Branch)...); err != nil {
		return wt, err
	}
	if err := copyIncluded(ctx, main, path, files.include, opts.Log); err != nil {
		return wt, fmt.Errorf("copy the files %s names: %w", includeFile, err)
	}
	if files.setup != nil && !opts.NoSetup {
		if err := runSetup(ctx, main, path, files.setup, opts.setupTimeout, opts.Log); err != nil {
			return wt, err
		}
	}
	return wt, nil
}

// Path is where the worktree for branch goes: beside the main checkout, with the
// branch's slashes turned to dashes.
func Path(main, branch string) string {
	return filepath.Join(main+"-worktrees", strings.ReplaceAll(branch, "/", "-"))
}

func baseWithBranchError(branch string) error {
	return fmt.Errorf("branch %q already exists and is checked out as it is; a base is only for a new branch", branch)
}

func validateBranch(ctx context.Context, branch string) error {
	if branch == "" {
		return errors.New("a worktree needs a branch name")
	}
	if !strings.HasPrefix(branch, "-") && branch != "HEAD" {
		_, err := git(ctx, "", "check-ref-format", "refs/heads/"+branch)
		if err == nil {
			return nil
		}
		if exitCode(err) != 1 {
			return err
		}
	}
	return fmt.Errorf("%q is not a valid branch name", branch)
}

// mainCheckout returns the main checkout of the repository that holds dir, also
// when dir is in a linked worktree.
func mainCheckout(ctx context.Context, dir string) (string, error) {
	out, err := git(ctx, dir, "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir", "--show-toplevel")
	if err != nil {
		return "", fmt.Errorf("%s is not in a git checkout: %w", dir, err)
	}
	lines := strings.Split(strings.TrimSuffix(out, "\n"), "\n")
	if len(lines) != 3 {
		return "", fmt.Errorf("unexpected git rev-parse output for %s: %q", dir, out)
	}
	if lines[0] == lines[1] {
		return lines[2], nil
	}
	trees, err := listWorktrees(ctx, dir)
	if err != nil {
		return "", err
	}
	if len(trees) == 0 || trees[0].bare {
		return "", fmt.Errorf("the repository of %s has no main checkout to put a worktree beside", dir)
	}
	return trees[0].path, nil
}

type listed struct {
	path, branch string
	bare         bool
}

// listWorktrees returns the repository's worktrees, the main one first.
func listWorktrees(ctx context.Context, dir string) ([]listed, error) {
	out, err := git(ctx, dir, "worktree", "list", "--porcelain", "-z")
	if err != nil {
		return nil, err
	}
	var trees []listed
	for _, field := range splitNUL(out) {
		name, value, _ := strings.Cut(field, " ")
		if name == "worktree" {
			trees = append(trees, listed{path: value})
			continue
		}
		if len(trees) == 0 {
			continue
		}
		switch last := &trees[len(trees)-1]; name {
		case "branch":
			last.branch = strings.TrimPrefix(value, "refs/heads/")
		case "bare":
			last.bare = true
		}
	}
	return trees, nil
}

// requireUnused refuses a branch that is checked out somewhere, and a path git
// still records for a worktree whose directory is gone.
func requireUnused(ctx context.Context, main, branch, path string) error {
	trees, err := listWorktrees(ctx, main)
	if err != nil {
		return err
	}
	for _, tree := range trees {
		if tree.branch != branch && tree.path != path {
			continue
		}
		if _, err := os.Lstat(tree.path); errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("git still records a worktree at %s, whose directory is gone; if it is not coming back, run: git worktree prune", tree.path)
		}
		return fmt.Errorf("branch %q is already checked out at %s", branch, tree.path)
	}
	return nil
}

// commitOf resolves rev to a commit ID, or "" when it names none.
func commitOf(ctx context.Context, dir, rev string) (string, error) {
	out, err := git(ctx, dir, "rev-parse", "--verify", "--quiet", rev+"^{commit}")
	if err != nil {
		if exitCode(err) >= 0 {
			return "", nil
		}
		return "", err
	}
	return strings.TrimSpace(out), nil
}

// remoteState is what the remote said just now.
type remoteState struct {
	name      string
	branch    string // default branch
	commit    string // its fetched commit
	hasBranch bool   // the requested branch exists there
}

func fetchRemote(ctx context.Context, main, branch string, timeout time.Duration) (remoteState, error) {
	out, err := git(ctx, main, "remote")
	if err != nil {
		return remoteState{}, err
	}
	names := strings.Fields(out)
	var r remoteState
	for _, name := range names {
		if name == "origin" || len(names) == 1 {
			r.name = name
		}
	}
	if r.name == "" {
		return remoteState{}, fmt.Errorf("%s needs a remote named origin, or exactly one remote, to branch from; it has %d", main, len(names))
	}

	ctx, cancel := context.WithTimeoutCause(ctx, timeout, fmt.Errorf("no answer from %s within %s", r.name, timeout))
	defer cancel()
	// The remote names its default branch: the local copy of that (origin/HEAD) can be
	// missing or out of date, and so can a tracking ref for a branch since deleted.
	out, err = git(ctx, main, "ls-remote", "--symref", r.name, "HEAD", "refs/heads/"+branch)
	if err != nil {
		return remoteState{}, fmt.Errorf("ask %s for its branches: %w", r.name, err)
	}
	for line := range strings.Lines(out) {
		value, ref, _ := strings.Cut(strings.TrimSuffix(line, "\n"), "\t")
		if target, ok := strings.CutPrefix(value, "ref: refs/heads/"); ok && ref == "HEAD" {
			r.branch = target
		}
		r.hasBranch = r.hasBranch || ref == "refs/heads/"+branch
	}
	if r.branch == "" {
		return remoteState{}, fmt.Errorf("%s does not name a default branch", r.name)
	}
	if err := fetch(ctx, main, r.name); err != nil {
		return remoteState{}, fmt.Errorf("fetch %s: %w", r.name, err)
	}
	ref := "refs/remotes/" + r.name + "/" + r.branch
	if r.commit, err = commitOf(ctx, main, ref); err != nil {
		return remoteState{}, err
	}
	if r.commit == "" {
		return remoteState{}, fmt.Errorf("fetching %s did not bring its default branch %s; check remote.%s.fetch", r.name, r.branch, r.name)
	}
	return r, nil
}

// fetch runs git fetch, once more when it lost a race for a ref: two spawns at
// once fetch the same branches, and git fails the slower one.
func fetch(ctx context.Context, main, remote string) error {
	_, err := git(ctx, main, "fetch", "--no-recurse-submodules", remote)
	var failed *gitError
	if errors.As(err, &failed) && strings.Contains(failed.stderr, "cannot lock ref") {
		_, err = git(ctx, main, "fetch", "--no-recurse-submodules", remote)
	}
	return err
}

// hooksPathArgs pins a relative core.hooksPath to the main checkout. git resolves
// one against the new worktree, so its post-checkout hook would be whatever the
// branch being checked out carries there.
func hooksPathArgs(ctx context.Context, main string) ([]string, error) {
	out, err := git(ctx, main, "config", "--type=path", "--get", "core.hooksPath")
	if err != nil {
		if exitCode(err) == 1 {
			return nil, nil // not set
		}
		return nil, err
	}
	path := strings.TrimSuffix(out, "\n")
	if path == "" || filepath.IsAbs(path) {
		return nil, nil
	}
	return []string{"-c", "core.hooksPath=" + filepath.Join(main, path)}, nil
}

// claimPath makes the worktree's directory itself, so a path another process
// makes first is refused and never undone.
func (w *Worktree) claimPath() error {
	parent := filepath.Dir(w.Path)
	if err := os.Mkdir(parent, 0o755); err == nil {
		w.madeParent = true
	} else if !errors.Is(err, os.ErrExist) {
		return err
	}
	if err := os.Mkdir(w.Path, 0o755); err != nil {
		return err
	}
	w.madePath = true
	return nil
}

// Remove deletes the worktree and, when Create made it, the branch. It is for a
// worker that never started, and ignores the caller's cancellation.
func (w *Worktree) Remove() error {
	ctx, cancel := context.WithTimeout(context.Background(), removeTimeout)
	defer cancel()
	var errs []error
	if w.madePath {
		// Forced twice: git locks a worktree while it is being added.
		_, gitErr := git(ctx, w.main, "worktree", "remove", "--force", "--force", w.Path)
		if err := os.RemoveAll(w.Path); err != nil {
			errs = append(errs, err)
		} else if gitErr != nil {
			// git refused a half-made worktree; with its directory gone it only drops the record.
			if err := w.dropRecord(ctx); err != nil {
				errs = append(errs, err)
			}
		}
	}
	if w.madeParent {
		_ = os.Remove(filepath.Dir(w.Path)) // refused when another worktree is in it
	}
	if w.createdBranch {
		if _, err := git(ctx, w.main, "branch", "-D", w.Branch); err != nil {
			errs = append(errs, err)
		}
	}
	if err := errors.Join(errs...); err != nil {
		return fmt.Errorf("remove the new worktree %s (branch %s): %w", w.Path, w.Branch, err)
	}
	return nil
}

func (w *Worktree) dropRecord(ctx context.Context) error {
	trees, err := listWorktrees(ctx, w.main)
	if err != nil {
		return err
	}
	for _, tree := range trees {
		if tree.path == w.Path {
			_, err := git(ctx, w.main, "worktree", "remove", "--force", "--force", w.Path)
			return err
		}
	}
	return nil
}
