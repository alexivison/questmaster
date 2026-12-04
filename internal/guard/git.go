package guard

import (
	"bufio"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// repoInfo is what the git rules need to know about a checkout. It is read
// from .git, HEAD and refs/remotes/origin/HEAD directly: no git process runs.
type repoInfo struct {
	root      string
	gitDir    string
	commonDir string
	main      bool     // the main worktree: .git is a directory
	branch    string   // the checked-out branch, "" when HEAD is detached
	defaults  []string // main, master and origin/HEAD's branch
}

const maxGitFileBytes = 4096

func readSmall(path string, limit int64) string {
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	data, _ := io.ReadAll(io.LimitReader(f, limit))
	return strings.TrimSpace(string(data))
}

// findRepo returns the checkout that holds dir, or nil when dir is not in one.
// As git finds it, each directory counts first as a checkout with a .git entry
// and then as a bare repository, which is a git directory itself.
func findRepo(dir string) *repoInfo {
	for cur := realPath(dir); ; {
		dot := filepath.Join(cur, ".git")
		if info, err := os.Lstat(dot); err == nil {
			return loadRepo(cur, dot, info.IsDir())
		}
		if isGitDirectory(cur) {
			return newRepo(cur, cur, false)
		}
		parent := filepath.Dir(cur)
		if parent == cur {
			return nil
		}
		cur = parent
	}
}

func loadRepo(root, dot string, isDir bool) *repoInfo {
	if isDir {
		return newRepo(root, dot, true)
	}
	dir, ok := strings.CutPrefix(readSmall(dot, maxGitFileBytes), "gitdir:")
	if !ok {
		return nil
	}
	dir = strings.TrimSpace(dir)
	if !filepath.IsAbs(dir) {
		dir = filepath.Join(root, dir)
	}
	return newRepo(root, filepath.Clean(dir), false)
}

// gitDirRepo reads the checkout whose git directory is path, as GIT_DIR names
// it. path may be a gitfile ("gitdir: <dir>"), which git follows too. It returns
// nil when path is not a git directory the guard can read.
func gitDirRepo(path string) *repoInfo {
	gitDir := path
	if info, err := os.Lstat(path); err == nil && !info.IsDir() {
		dir, ok := strings.CutPrefix(readSmall(path, maxGitFileBytes), "gitdir:")
		if !ok {
			return nil
		}
		dir = strings.TrimSpace(dir)
		if !filepath.IsAbs(dir) {
			dir = filepath.Join(filepath.Dir(path), dir)
		}
		gitDir = filepath.Clean(dir)
	}
	if !isGitDirectory(gitDir) {
		return nil
	}
	return newRepo(path, gitDir, false)
}

// isGitDirectory reports whether dir is a git directory: it holds a HEAD, and
// objects and refs in dir or in the common directory a commondir file names.
func isGitDirectory(dir string) bool {
	if info, err := os.Stat(filepath.Join(dir, "HEAD")); err != nil || !info.Mode().IsRegular() {
		return false
	}
	common := dir
	if c := readSmall(filepath.Join(dir, "commondir"), maxGitFileBytes); c != "" {
		if !filepath.IsAbs(c) {
			c = filepath.Join(dir, c)
		}
		common = filepath.Clean(c)
	}
	for _, sub := range []string{"objects", "refs"} {
		if info, err := os.Stat(filepath.Join(common, sub)); err != nil || !info.IsDir() {
			return false
		}
	}
	return true
}

// newRepo reads the checkout whose git directory is gitDir.
func newRepo(root, gitDir string, main bool) *repoInfo {
	r := &repoInfo{root: root, main: main, gitDir: gitDir, commonDir: gitDir}
	if common := readSmall(filepath.Join(gitDir, "commondir"), maxGitFileBytes); common != "" {
		if !filepath.IsAbs(common) {
			common = filepath.Join(gitDir, common)
		}
		r.commonDir = filepath.Clean(common)
	}
	if head, ok := strings.CutPrefix(readSmall(filepath.Join(r.gitDir, "HEAD"), maxGitFileBytes), "ref: refs/heads/"); ok {
		r.branch = strings.TrimSpace(head)
	}
	r.defaults = []string{"main", "master"}
	if ref, ok := strings.CutPrefix(readSmall(filepath.Join(r.commonDir, "refs", "remotes", "origin", "HEAD"), maxGitFileBytes), "ref: refs/remotes/origin/"); ok {
		if name := strings.TrimSpace(ref); name != "" && !r.isDefault(name) {
			r.defaults = append(r.defaults, name)
		}
	}
	return r
}

func (r *repoInfo) isDefault(branch string) bool {
	for _, d := range r.defaults {
		if d == branch {
			return true
		}
	}
	return false
}

func (r *repoInfo) onDefault() bool { return r.branch != "" && r.isDefault(r.branch) }

func (r *repoInfo) defaultName() string {
	if len(r.defaults) > 2 {
		return r.defaults[2]
	}
	return "main"
}

// branchExists reports whether name is a local or remote-tracking branch.
func (r *repoInfo) branchExists(name string) bool {
	if name == "" || name == "." || strings.Contains(name, "..") {
		return false
	}
	if _, err := os.Stat(filepath.Join(r.commonDir, "refs", "heads", filepath.FromSlash(name))); err == nil {
		return true
	}
	if remotes, err := os.ReadDir(filepath.Join(r.commonDir, "refs", "remotes")); err == nil {
		for _, remote := range remotes {
			if _, err := os.Stat(filepath.Join(r.commonDir, "refs", "remotes", remote.Name(), filepath.FromSlash(name))); err == nil {
				return true
			}
		}
	}
	f, err := os.Open(filepath.Join(r.commonDir, "packed-refs"))
	if err != nil {
		return false
	}
	defer f.Close()
	sc := bufio.NewScanner(io.LimitReader(f, 8<<20))
	sc.Buffer(make([]byte, 0, 64<<10), 1<<20)
	for sc.Scan() {
		_, ref, ok := strings.Cut(sc.Text(), " ")
		if !ok {
			continue
		}
		if ref == "refs/heads/"+name {
			return true
		}
		if rest, ok := strings.CutPrefix(ref, "refs/remotes/"); ok {
			if _, tail, ok := strings.Cut(rest, "/"); ok && tail == name {
				return true
			}
		}
	}
	return false
}

// gitCtx is the repository a git command acts on, as far as its environment and
// options name one.
type gitCtx struct {
	dir       shellState
	gitDirs   []decoded // GIT_DIR and --git-dir values, one each; a dyn value is unresolved
	common    bool      // GIT_COMMON_DIR is set: the guard does not follow it
	worktree  bool      // --work-tree or GIT_WORK_TREE is set
	stdinArgs bool      // xargs feeds arguments the guard cannot see
}

// env records an environment variable the git command sets.
func (g *gitCtx) env(name string, value decoded) {
	switch name {
	case "GIT_DIR":
		g.gitDirs = append(g.gitDirs, value)
	case "GIT_WORK_TREE":
		g.worktree = true
	case "GIT_COMMON_DIR":
		g.common = true
	}
}

// assignedValue is the value of a NAME=value word. An append (NAME+=value) adds
// to a value the guard may not know, so it is unresolved.
func assignedValue(a decoded) decoded {
	rest := a.text[len(assignmentName(a.text)):]
	if strings.HasPrefix(rest, "+=") {
		return decoded{word: word{dyn: true}}
	}
	return decoded{word: word{text: strings.TrimPrefix(rest, "="), dyn: a.dyn, glob: a.glob}}
}

// git checks one git command.
func (ev *evaluator) git(args []decoded, ctx execCtx, st shellState) *Violation {
	g := gitCtx{dir: st, stdinArgs: ctx.stdinArgs || ev.stdinFed}
	for _, a := range ctx.prefix {
		g.env(assignmentName(a.text), assignedValue(a))
	}
	for _, name := range []string{"GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR"} {
		if _, set := ev.vars[name]; set || ev.env.environ(name) != "" {
			g.env(name, decoded{word: word{dyn: true}})
		}
	}
	i := 1
	for i < len(args) {
		a := args[i]
		t := a.text
		if !strings.HasPrefix(t, "-") || t == "-" {
			break
		}
		switch {
		case t == "-C":
			if i+1 >= len(args) {
				return ev.unknownGitCommand(g)
			}
			ev.gitChdir(&g, args[i+1])
			i += 2
		case strings.HasPrefix(t, "-C") && len(t) > 2:
			ev.gitChdir(&g, decoded{word: word{text: t[2:], dyn: a.dyn, glob: a.glob}})
			i++
		case t == "-c" || t == "--config-env" || t == "--namespace" || t == "--exec-path" || t == "--super-prefix":
			i += 2
		case t == "--git-dir":
			if i+1 < len(args) {
				g.gitDirs = append(g.gitDirs, args[i+1])
			}
			i += 2
		case t == "--work-tree":
			g.worktree = true
			i += 2
		case strings.HasPrefix(t, "--git-dir="):
			g.gitDirs = append(g.gitDirs, decoded{word: word{text: strings.TrimPrefix(t, "--git-dir="), dyn: a.dyn, glob: a.glob}})
			i++
		case strings.HasPrefix(t, "--work-tree="):
			g.worktree = true
			i++
		default:
			i++
		}
	}
	if i >= len(args) {
		return ev.unknownGitCommand(g)
	}
	if args[i].dyn {
		return nil
	}
	sub, rest := args[i].text, args[i+1:]
	switch sub {
	case "push":
		return ev.gitPush(rest, g)
	case "reset":
		if hasFlag(rest, "--hard") {
			return ev.gitMainWorktree(g, RuleHardReset, "git reset --hard")
		}
	case "clean":
		if isForceClean(rest) {
			return ev.gitMainWorktree(g, RuleHardReset, "git clean -f")
		}
	case "branch":
		if isBranchForceDelete(rest) {
			return ev.viol(RuleBranchDelete, "git branch -D (or -d --force) deletes a branch even when it is not merged")
		}
	case "rebase":
		return ev.gitRebase(rest, g)
	case "filter-branch":
		return ev.gitFilterBranch(rest, g)
	case "filter-repo":
		return ev.viol(RuleRewriteDefault, "git filter-repo rewrites the history of every branch, the default branch included")
	case "commit":
		if hasFlag(rest, "--amend") {
			return ev.gitOnDefault(g, "git commit --amend")
		}
	case "checkout", "switch":
		return ev.gitCheckout(sub, rest, g)
	}
	return nil
}

func (ev *evaluator) gitChdir(g *gitCtx, w decoded) {
	if w.dyn || w.glob {
		g.dir.known = false
		return
	}
	if dir, ok := absPath(w.text, g.dir.dir, g.dir.known); ok {
		g.dir = shellState{dir: dir, known: true}
		return
	}
	g.dir.known = false
}

// repo finds the checkout g acts on. A nil repo with a nil violation means the
// directory is not in a checkout, where the command fails by itself.
func (ev *evaluator) repo(g gitCtx, rule string) (*repoInfo, *Violation) {
	if !ev.env.Rules.On(rule) {
		return nil, nil
	}
	if g.common || g.worktree || len(g.gitDirs) > 0 || !g.dir.known {
		return nil, ev.uncertain(rule, "which repository this git command acts on")
	}
	return findRepo(g.dir.dir), nil
}

// pushRepo finds the checkout a push acts on. A push reads only the git
// directory, so a GIT_DIR or --git-dir that the command names literally is the
// repository, and the cwd's checkout is the one otherwise. The work tree does not
// change which refs a push updates, so --work-tree and GIT_WORK_TREE do not block it.
func (ev *evaluator) pushRepo(g gitCtx, rule string) (*repoInfo, *Violation) {
	if !ev.env.Rules.On(rule) {
		return nil, nil
	}
	if g.common || len(g.gitDirs) > 1 {
		return nil, ev.uncertain(rule, "which repository this git command acts on")
	}
	if len(g.gitDirs) == 1 {
		return ev.namedRepo(g, g.gitDirs[0], rule)
	}
	if !g.dir.known {
		return nil, ev.uncertain(rule, "which repository this git command acts on")
	}
	return findRepo(g.dir.dir), nil
}

// namedRepo finds the checkout a GIT_DIR value names. A relative path is taken
// from the directory the git command runs in, as git takes it. A ~ the guard
// did not expand (in a NAME=value word) leaves the value unresolved.
func (ev *evaluator) namedRepo(g gitCtx, d decoded, rule string) (*repoInfo, *Violation) {
	if d.dyn || d.glob || d.text == "" || strings.HasPrefix(d.text, "~") {
		return nil, ev.uncertain(rule, "which repository this git command acts on")
	}
	dir, ok := absPath(d.text, g.dir.dir, g.dir.known)
	if !ok {
		return nil, ev.uncertain(rule, "which repository this git command acts on")
	}
	repo := gitDirRepo(dir)
	if repo == nil {
		return nil, ev.viol(rule, "cannot tell which repository this git command acts on: GIT_DIR names %s, which is not a git directory the guard can read: use a simple literal command", dir)
	}
	return repo, nil
}

func hasFlag(args []decoded, flag string) bool {
	for _, a := range args {
		if a.text == "--" {
			return false
		}
		if a.text == flag {
			return true
		}
	}
	return false
}

// shortCluster returns the letters of a short-option cluster, or "".
func shortCluster(t string) string {
	if len(t) > 1 && t[0] == '-' && t[1] != '-' {
		return t[1:]
	}
	return ""
}

func isForceClean(args []decoded) bool {
	force, dry := false, false
	for _, a := range args {
		t := a.text
		if t == "--" {
			break
		}
		switch {
		case t == "--force":
			force = true
		case t == "--dry-run":
			dry = true
		case shortCluster(t) != "":
			force = force || strings.Contains(shortCluster(t), "f")
			dry = dry || strings.Contains(shortCluster(t), "n")
		}
	}
	return force && !dry
}

func isBranchForceDelete(args []decoded) bool {
	del, force := false, false
	for _, a := range args {
		t := a.text
		if t == "--" {
			break
		}
		switch {
		case t == "--delete":
			del = true
		case t == "--force":
			force = true
		case shortCluster(t) != "":
			c := shortCluster(t)
			if strings.Contains(c, "D") {
				return true
			}
			del = del || strings.Contains(c, "d")
			force = force || strings.Contains(c, "f")
		}
	}
	return del && force
}

// gitMainWorktree blocks verb in a repository's main worktree.
func (ev *evaluator) gitMainWorktree(g gitCtx, rule, verb string) *Violation {
	repo, v := ev.repo(g, rule)
	if v != nil || repo == nil || !repo.main {
		return v
	}
	return ev.viol(rule, "%s in the main worktree (%s) can destroy work that is not committed; run it in a linked worktree (git worktree add)", verb, repo.root)
}

// gitOnDefault blocks verb while the default branch is checked out.
func (ev *evaluator) gitOnDefault(g gitCtx, verb string) *Violation {
	repo, v := ev.repo(g, RuleRewriteDefault)
	if v != nil || repo == nil || !repo.onDefault() {
		return v
	}
	return ev.viol(RuleRewriteDefault, "%s rewrites the history of %s, the default branch", verb, repo.branch)
}

func (ev *evaluator) gitFilterBranch(args []decoded, g gitCtx) *Violation {
	repo, v := ev.repo(g, RuleRewriteDefault)
	if v != nil || repo == nil {
		return v
	}
	rewritesDefault := repo.onDefault()
	for _, a := range args {
		t := strings.TrimPrefix(a.text, "refs/heads/")
		if a.text == "--all" || repo.isDefault(t) {
			rewritesDefault = true
		}
	}
	if !rewritesDefault {
		return nil
	}
	return ev.viol(RuleRewriteDefault, "git filter-branch would rewrite the history of the default branch (%s)", repo.defaultName())
}

var rebaseValueOpts = set("--onto", "-s", "--strategy", "-X", "--strategy-option", "-x", "--exec", "-C")

func (ev *evaluator) gitRebase(args []decoded, g gitCtx) *Violation {
	var positional []string
	for i := 0; i < len(args); i++ {
		t := args[i].text
		switch {
		case t == "--abort" || t == "--continue" || t == "--skip" || t == "--quit" || t == "--edit-todo" || t == "--show-current-patch":
			return nil
		case rebaseValueOpts[t]:
			i++
		case strings.HasPrefix(t, "-"):
		default:
			positional = append(positional, t)
		}
	}
	repo, v := ev.repo(g, RuleRewriteDefault)
	if v != nil || repo == nil {
		return v
	}
	target := repo.branch
	if len(positional) >= 2 {
		target = strings.TrimPrefix(positional[1], "refs/heads/")
	}
	if target == "" || !repo.isDefault(target) {
		return nil
	}
	return ev.viol(RuleRewriteDefault, "git rebase rewrites the history of %s, the default branch", target)
}

var forcePushShort = regexp.MustCompile(`^-[A-Za-z0-9]*f`)

// gitPush blocks a force push to the default branch or to any branch but the
// one checked out in the worker's own worktree. A push that xargs feeds is
// blocked too: its refspecs come from stdin, which the guard cannot see.
func (ev *evaluator) gitPush(args []decoded, g gitCtx) *Violation {
	forced, all, end := false, false, false
	var positional []decoded
	for i := 0; i < len(args); i++ {
		t := args[i].text
		switch {
		case end:
			positional = append(positional, args[i])
		case t == "--":
			end = true
		case strings.HasPrefix(t, "--"):
			name, _, hasValue := strings.Cut(t, "=")
			switch name {
			case "--force", "--force-with-lease":
				forced = true
			case "--all", "--mirror", "--branches":
				all = true
			case "--repo", "--receive-pack", "--exec", "--push-option":
				if !hasValue {
					i++
				}
			}
		case len(t) > 1 && t[0] == '-':
			if forcePushShort.MatchString(t) {
				forced = true
			}
			if strings.HasSuffix(t, "o") && len(t) == 2 {
				i++
			}
		default:
			positional = append(positional, args[i])
		}
	}
	var specs []decoded
	if len(positional) > 1 {
		specs = positional[1:]
	}
	anyPlus := false
	for _, s := range specs {
		if strings.HasPrefix(s.text, "+") {
			anyPlus = true
		}
	}
	if !forced && !anyPlus && !g.stdinArgs {
		return nil
	}
	repo, v := ev.pushRepo(g, RuleForcePush)
	if v != nil || repo == nil {
		return v
	}
	if g.stdinArgs {
		return ev.viol(RuleForcePush, "cannot tell which refspec this git push sends, because xargs adds arguments from its input: use a simple literal command")
	}
	if all && forced {
		return ev.viol(RuleForcePush, "a force push of every branch (--all or --mirror) overwrites branches that are not yours")
	}
	if len(specs) == 0 {
		return ev.checkForceTarget(repo, repo.branch, "the current branch")
	}
	for _, s := range specs {
		if !forced && !strings.HasPrefix(s.text, "+") {
			continue
		}
		if s.dyn || s.glob {
			return ev.uncertain(RuleForcePush, "which branch this force push overwrites")
		}
		spec := strings.TrimPrefix(s.text, "+")
		src, dst, hasColon := strings.Cut(spec, ":")
		if !hasColon {
			dst = src
			if src == "HEAD" {
				dst = repo.branch
			}
		}
		dst = strings.TrimPrefix(dst, "refs/heads/")
		if v := ev.checkForceTarget(repo, dst, s.text); v != nil {
			return v
		}
	}
	return nil
}

// unknownGitCommand is the violation for a git command whose subcommand, or an
// option value, xargs supplies: the arguments it appends may name a push. Without
// xargs the command is only incomplete, and nothing is blocked.
func (ev *evaluator) unknownGitCommand(g gitCtx) *Violation {
	if !g.stdinArgs {
		return nil
	}
	return ev.viol(RuleForcePush, "cannot tell which git command this runs, because xargs adds arguments from its input: use a simple literal command")
}

func (ev *evaluator) checkForceTarget(repo *repoInfo, target, shown string) *Violation {
	switch {
	case target == "":
		return ev.viol(RuleForcePush, "a force push from a detached HEAD (%s) could overwrite any branch", shown)
	case repo.isDefault(target):
		return ev.viol(RuleForcePush, "a force push to %s overwrites the default branch", target)
	case target != repo.branch:
		return ev.viol(RuleForcePush, "a force push to %s overwrites a branch that is not the one checked out in your worktree (%s)", target, branchLabel(repo.branch))
	}
	return nil
}

func branchLabel(b string) string {
	if b == "" {
		return "detached HEAD"
	}
	return b
}

var plainRefName = regexp.MustCompile(`^[a-zA-Z0-9._/-]+$`)

// gitCheckout blocks switching or creating branches in the main worktree. A
// checkout that restores paths is fine.
func (ev *evaluator) gitCheckout(sub string, args []decoded, g gitCtx) *Violation {
	repo, v := ev.repo(g, RuleMainWorktreeBranch)
	if v != nil || repo == nil || !repo.main {
		return v
	}
	var a []string
	for _, w := range args {
		if w.dyn || w.glob {
			return ev.uncertain(RuleMainWorktreeBranch, "which branch this git "+sub+" switches to")
		}
		a = append(a, w.text)
	}
	if len(a) == 1 && repo.isDefault(a[0]) {
		return nil
	}
	creates := false
	for _, x := range a {
		for _, p := range []string{"-b", "-B", "-c", "-C", "--create", "--force-create", "--orphan"} {
			if x == p || (strings.HasPrefix(x, p) && (len(p) == 2 || strings.HasPrefix(x, p+"="))) {
				creates = true
			}
		}
	}
	if sub == "checkout" && !creates {
		for i, x := range a {
			if x == "--" && i < len(a)-1 {
				return nil
			}
		}
		allPlain := len(a) > 1
		for _, x := range a {
			if strings.HasPrefix(x, "-") {
				allPlain = false
			}
		}
		if allPlain {
			return nil // checkout <ref> <path>...
		}
		if len(a) == 1 && plainRefName.MatchString(a[0]) && g.dir.known {
			if _, err := os.Stat(filepath.Join(g.dir.dir, a[0])); err == nil && !repo.branchExists(a[0]) {
				return nil // a path, not a branch
			}
		}
	}
	branch := "<branch>"
	for _, x := range a {
		if !strings.HasPrefix(x, "-") {
			if plainRefName.MatchString(x) {
				branch = x
			}
			break
		}
	}
	sibling := repo.root + "-" + strings.ReplaceAll(branch, "/", "-")
	return ev.viol(RuleMainWorktreeBranch, "cannot switch or create branches in the main worktree (%s); use: git worktree add %s -b %s", repo.root, sibling, branch)
}
