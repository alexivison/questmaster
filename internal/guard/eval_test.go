package guard

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// fixture is a home directory with a worker worktree inside it, a main
// checkout and a linked worktree of it, and a separate temp directory.
type fixture struct {
	root, home, zone, state, tmp string
	repo, linked                 string // main worktree on main; linked worktree on feat
	env                          *Env
}

func mkdirs(t testing.TB, dirs ...string) {
	t.Helper()
	for _, d := range dirs {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
}

func writeFile(t testing.TB, path, text string) {
	t.Helper()
	mkdirs(t, filepath.Dir(path))
	if err := os.WriteFile(path, []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
}

func newFixture(t testing.TB) *fixture {
	t.Helper()
	root := realPath(t.TempDir())
	f := &fixture{root: root}
	f.home = filepath.Join(root, "home")
	f.zone = filepath.Join(f.home, "Code", "wt")
	f.state = filepath.Join(f.home, ".questmaster-state")
	f.tmp = filepath.Join(root, "tmp")
	f.repo = filepath.Join(f.home, "Code", "repo")
	f.linked = filepath.Join(f.home, "Code", "repo-feat")
	mkdirs(t, f.zone, f.state, f.tmp, filepath.Join(f.home, ".claude"), filepath.Join(f.zone, "build"))
	// A main worktree on main, with origin/HEAD naming main.
	writeFile(t, filepath.Join(f.repo, ".git", "HEAD"), "ref: refs/heads/main\n")
	writeFile(t, filepath.Join(f.repo, ".git", "refs", "remotes", "origin", "HEAD"), "ref: refs/remotes/origin/main\n")
	writeFile(t, filepath.Join(f.repo, ".git", "refs", "heads", "main"), "0000\n")
	writeFile(t, filepath.Join(f.repo, "README.md"), "x")
	// A linked worktree on feat.
	gitdir := filepath.Join(f.repo, ".git", "worktrees", "repo-feat")
	writeFile(t, filepath.Join(gitdir, "HEAD"), "ref: refs/heads/feat\n")
	writeFile(t, filepath.Join(gitdir, "commondir"), "../..\n")
	writeFile(t, filepath.Join(f.linked, ".git"), "gitdir: "+gitdir+"\n")
	f.env = &Env{
		Home: f.home, StateRoot: f.state, Zone: f.zone,
		Environ: func(name string) string {
			if name == "TMPDIR" {
				return f.tmp
			}
			return ""
		},
	}
	return f
}

// check runs a command in cwd and returns the rule it breaks.
func (f *fixture) check(t *testing.T, command, cwd string) string {
	t.Helper()
	v, err := f.env.CheckCommand(command, cwd)
	if err != nil {
		t.Fatalf("%q: %v", command, err)
	}
	if v == nil {
		return ""
	}
	if v.Reason == "" {
		t.Fatalf("%q: violation with no reason", command)
	}
	return v.Rule
}

type ruleCase struct {
	name, command, want string
}

func runCases(t *testing.T, f *fixture, cwd string, cases []ruleCase) {
	t.Helper()
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			cmd := strings.NewReplacer("@HOME", f.home, "@ZONE", f.zone, "@TMP", f.tmp, "@REPO", f.repo, "@LINKED", f.linked, "@ROOT", f.root).Replace(tc.command)
			if got := f.check(t, cmd, cwd); got != tc.want {
				t.Errorf("%s\n got rule %q, want %q", cmd, got, tc.want)
			}
		})
	}
}

func TestDeleteRule(t *testing.T) {
	f := newFixture(t)
	const del = RuleDeleteOutside
	runCases(t, f, f.zone, []ruleCase{
		// blocked
		{"root", "rm -rf /", del},
		{"home tilde", "rm -rf ~", del},
		{"home tilde slash", "rm -rf ~/", del},
		{"home variable", "rm -rf $HOME", del},
		{"home braces quoted", `rm -rf "${HOME}"`, del},
		{"claude dir", "rm -rf ~/.claude", del},
		{"inside claude dir", "rm -rf ~/.claude/projects", del},
		{"codex dir", "rm -rf @HOME/.codex/sessions", del},
		{"pi dir", "rm -r @HOME/.pi", del},
		{"state root", "rm -rf @HOME/.questmaster-state", del},
		{"inside state root", "rm -rf @HOME/.questmaster-state/runtime", del},
		{"sibling", "rm -rf ../other", del},
		{"parent glob", "rm -rf ../*", del},
		{"home glob", "rm -rf ~/*", del},
		{"home dotglob", "rm -rf ~/.*", del},
		{"system", "rm -Rf /usr/local/lib", del},
		{"long flags", "rm --recursive --force /etc/x", del},
		{"separate flags", "rm -r -f /opt/thing", del},
		{"flags after path", "rm /opt/thing -rf", del},
		{"dir flag", "rm -d @HOME/Documents", del},
		{"double dash", "rm -rf -- ~/x", del},
		{"temp root itself", "rm -rf @TMP", del},
		{"temp glob", "rm -rf @TMP/*", del},
		{"sudo", "sudo rm -rf ~/x", del},
		{"sudo user", "sudo -u root rm -rf ~/x", del},
		{"command", "command rm -rf ~/x", del},
		{"absolute binary", "/bin/rm -rf ~/x", del},
		{"backslash", `\rm -rf ~/x`, del},
		{"quoted name", `"rm" -rf ~/x`, del},
		{"split quotes", `r''m -rf ~/x`, del},
		{"upper case name", "/bin/RM -rf ~/x", del},
		{"env prefix", "FOO=1 rm -rf ~/x", del},
		{"env wrapper", "env FOO=1 rm -rf ~/x", del},
		{"nice", "nice -n 5 rm -rf ~/x", del},
		{"timeout", "timeout 5 rm -rf ~/x", del},
		{"nohup", "nohup rm -rf ~/x &", del},
		{"bash -c", "bash -c 'rm -rf ~/x'", del},
		{"sh -lc", `sh -lc "rm -rf ~/x"`, del},
		{"nested shell", `bash -c "sh -c 'rm -rf ~/x'"`, del},
		{"eval", "eval 'rm -rf ~/x'", del},
		{"substitution", "echo $(rm -rf ~/x)", del},
		{"backticks", "echo `rm -rf ~/x`", del},
		{"chain and", "true && rm -rf ~/x", del},
		{"chain semicolon", "true; rm -rf ~/x", del},
		{"chain or", "false || rm -rf ~/x", del},
		{"pipe", "echo hi | rm -rf ~/x", del},
		{"subshell", "(rm -rf ~/x)", del},
		{"group", "{ rm -rf ~/x; }", del},
		{"if", "if true; then rm -rf ~/x; fi", del},
		{"loop body", "for d in a b; do rm -rf ~/x; done", del},
		{"cd root glob", "cd / && rm -rf *", del},
		{"cd home", "cd ~ && rm -rf Documents", del},
		{"cd dotdot", "cd .. && rm -rf Code", del},
		{"brace", "rm -rf ~/{a,b}", del},
		{"brace home", "rm -rf {~,/tmp}/x", del},
		{"find delete", "find ~ -name '*.o' -delete", del},
		{"find root", "find / -delete", del},
		{"find exec rm", "find ~/x -exec rm -rf {} +", del},
		{"find exec rm quoted", `find ~/x -type d -exec rm -rf '{}' \;`, del},
		{"rmdir", "rmdir ~/x", del},
		{"rmdir parents", "rmdir -p ~/a/b", del},
		{"find xargs", "find . -name x | xargs rm -rf", del},
		{"xargs placeholder", "ls | xargs -I{} rm -rf {}", del},
		{"unresolved variable", "rm -rf $FOO", del},
		{"unresolved braces", "rm -rf ${FOO}/x", del},
		{"substitution path", `rm -rf "$(mktemp -d)"`, del},
		{"variable from loop", "for d in a; do rm -rf $d; done", del},
		{"variable in a later path", "rm -rf build $FOO", del},
		{"assignment from substitution", "d=$(mktemp -d); rm -rf $d", del},
		{"glob after variable", "rm -rf $FOO/*", del},
		{"unknown cwd", "cd $FOO && rm -rf build", del},
		{"unknown cwd glob", "cd $FOO; rm -rf *", del},
		{"here string shell", "bash <<< 'rm -rf ~/x'", del},
		{"here document shell", "bash <<EOF\nrm -rf ~/x\nEOF", del},
		{"process substitution", "cat <(rm -rf ~/x)", del},
		// allowed
		{"plain rm", "rm file", ""},
		{"rm force", "rm -f ~/x", ""},
		{"rm no recursion outside", "rm ~/x /etc/y", ""},
		{"build dir", "rm -rf build", ""},
		{"dot build", "rm -rf ./build", ""},
		{"absolute in zone", "rm -rf @ZONE/build", ""},
		{"glob in zone", "rm -rf build/*", ""},
		{"zone itself", "rm -rf @ZONE/x", ""},
		{"temp dir", "rm -rf @TMP/x", ""},
		{"static tmp", "rm -rf /tmp/qm-test-x", ""},
		{"private tmp", "rm -rf /private/tmp/qm-test-x", ""},
		{"tmpdir variable", "rm -rf $TMPDIR/x", ""},
		{"pwd variable", "rm -rf $PWD/build", ""},
		{"cd into zone", "cd build && rm -rf *", ""},
		{"cd absolute zone", "cd @ZONE && rm -rf build", ""},
		{"cd new dir", "mkdir -p out && cd out && rm -rf *", ""},
		{"subshell cd restores", "(cd /; true); rm -rf build", ""},
		{"literal variable", "d=@ZONE/build; rm -rf $d", ""},
		{"exported variable", "export D=@ZONE/build; rm -rf \"$D\"", ""},
		{"brace in zone", "rm -rf build/{a,b}", ""},
		{"find in zone", "find . -name '*.o' -delete", ""},
		{"find build", "find build -type f -delete", ""},
		{"find exec in zone", "find build -exec rm -rf {} +", ""},
		{"find print", "find / -name x", ""},
		{"xargs non recursive", "find . -name '*.o' | xargs rm -f", ""},
		{"echo", "echo rm -rf /", ""},
		{"printf", "printf '%s' 'rm -rf /'", ""},
		{"grep", "grep 'rm -rf' build/x", ""},
		{"git rm", "git rm -rf build", ""},
		{"command -v", "command -v rm", ""},
		{"man", "man rm", ""},
		{"quoted operator", "echo 'rm -rf /' && ls", ""},
		{"comment", "ls # rm -rf /", ""},
		{"heredoc body", "cat <<EOF\nrm -rf /\nEOF", ""},
		{"quoted heredoc body", "cat <<'EOF'\nrm -rf $(rm -rf /)\nEOF", ""},
		{"comment line", "# rm -rf /\nls", ""},
		{"unresolved but not recursive", "rm $FOO", ""},
		{"rmdir in zone", "rmdir build/x", ""},
		{"empty", "", ""},
	})
}

func TestDeleteRuleSymlinkEscape(t *testing.T) {
	f := newFixture(t)
	if err := os.Symlink(f.home, filepath.Join(f.zone, "link")); err != nil {
		t.Fatal(err)
	}
	if got := f.check(t, "rm -rf link/Documents", f.zone); got != RuleDeleteOutside {
		t.Fatalf("symlink out of the worktree: rule %q", got)
	}
	if got := f.check(t, "rm -rf build/../link", f.zone); got != RuleDeleteOutside {
		t.Fatalf("symlink to home: rule %q", got)
	}
}

func TestProcessKillRule(t *testing.T) {
	f := newFixture(t)
	const kill = RuleProcessKill
	runCases(t, f, f.zone, []ruleCase{
		{"pkill", "pkill node", kill},
		{"pkill -f", "pkill -f 'ls | head'", kill},
		{"killall", "killall -9 node", kill},
		{"killall -m", "killall -m 'x.*'", kill},
		{"absolute", "/usr/bin/pkill foo", kill},
		{"relative", "./pkill foo", kill},
		{"upper", "PKILL foo", kill},
		{"sudo", "sudo pkill foo", kill},
		{"env", "env pkill foo", kill},
		{"command", "command pkill foo", kill},
		{"backslash", `\pkill foo`, kill},
		{"quoted", `"pkill" foo`, kill},
		{"split", `pk""ill foo`, kill},
		{"chained", "make && pkill foo", kill},
		{"background", "pkill foo &", kill},
		{"bash -c", "bash -c 'pkill foo'", kill},
		{"substitution", "echo $(pkill foo)", kill},
		{"xargs", "echo foo | xargs pkill", kill},
		{"killall5", "killall5 -9", kill},
		{"pgrep substitution", "kill $(pgrep -f foo)", kill},
		{"pgrep backticks", "kill -9 `pgrep foo`", kill},
		{"pgrep xargs", "pgrep -f foo | xargs kill", kill},
		{"pidof", "kill $(pidof foo)", kill},
		{"explicit pid", "kill 123", ""},
		{"explicit pids", "kill -9 123 456", ""},
		{"signal name", "kill -TERM 123", ""},
		{"variable pid", "kill $PID", ""},
		{"pid substitution", "kill $(cat pidfile)", ""},
		{"command -v", "command -v pkill", ""},
		{"which", "which pkill", ""},
		{"echo", "echo pkill", ""},
		{"grep", "grep pkill notes.md", ""},
		{"man", "man killall", ""},
		{"name in path", "ls ./pkill-notes", ""},
	})
}

func TestSecretReadRule(t *testing.T) {
	f := newFixture(t)
	const sec = RuleSecretRead
	runCases(t, f, f.zone, []ruleCase{
		{"cat", "cat .env", sec},
		{"cat variant", "cat .env.local", sec},
		{"cat production", "cat config/.env.production", sec},
		{"cat path", "cat ./.env", sec},
		{"cat absolute", "cat @ZONE/.env", sec},
		{"cat upper", "cat .ENV", sec},
		{"cat two", "cat README.md .env", sec},
		{"less", "less .env", sec},
		{"head", "head -n1 .env", sec},
		{"tail", "tail -f .env", sec},
		{"cp", "cp .env /tmp/x", sec},
		{"grep file", "grep TOKEN .env", sec},
		{"grep -r dir", "grep -r token secrets/", sec},
		{"grep with -e", "grep -e TOKEN .env", sec},
		{"rg", "rg token .env", sec},
		{"sed", "sed -n 1p .env", sec},
		{"awk", "awk '{print}' .env", sec},
		{"source", "source .env", sec},
		{"dot", ". .env", sec},
		{"redirect in", "cat < .env", sec},
		{"redirect in only", "< .env", sec},
		{"secrets dir", "cat secrets/key", sec},
		{"nested secrets", "cat a/secrets/b/key", sec},
		{"secrets dir itself", "cp -r secrets /tmp/x", sec},
		{"secrets glob", "cat secrets/*", sec},
		{"dotenv glob", "cat .env*", sec},
		{"dot glob", "cat .e*", sec},
		{"all dotfiles", "cat .*", sec},
		{"bracket glob", "cat .en[v]", sec},
		{"variable prefix", "cat $DIR/.env", sec},
		{"env-file option", "docker run --env-file=.env img", sec},
		{"xargs", "echo .env | xargs cat .env", sec},
		{"sudo", "sudo cat .env", sec},
		{"bash -c", "bash -c 'cat .env'", sec},
		{"substitution", "export X=$(cat .env)", sec},
		{"git show", "git show HEAD:.env", sec},
		{"git diff", "git diff -- .env", sec},
		{"git grep", "git grep token -- .env", sec},
		{"python path", "python -c 'print(1)' .env", sec},
		{"ls", "ls -la .env", ""},
		{"touch", "touch .env", ""},
		{"rm", "rm .env", ""},
		{"mv", "mv .env .env.bak", ""},
		{"test", "test -f .env", ""},
		{"bracket test", "[ -f .env ]", ""},
		{"echo", "echo .env", ""},
		{"git add", "git add .env", ""},
		{"git check-ignore", "git check-ignore -v .env", ""},
		{"grep pattern", "grep '.env' src/main.go", ""},
		{"grep pattern -e", "grep -rn -e .env src", ""},
		{"rg pattern", "rg .env src", ""},
		{"envrc", "cat .envrc", ""},
		{"env go", "cat env.go", ""},
		{"secrets go", "cat internal/secrets.go", ""},
		{"plain glob", "cat *", ""},
		{"readme", "cat README.md", ""},
		{"write redirect", "echo x > .env", ""},
		{"append redirect", "echo x >> .env.local", ""},
		{"cd", "cd secrets", ""},
		{"find name", "find . -name .env", ""},
		{"dev null", "cat file 2>/dev/null", ""},
	})
}

func TestRulesCanBeTurnedOff(t *testing.T) {
	f := newFixture(t)
	f.env.Rules = Off(RuleProcessKill, RuleSecretRead)
	for _, command := range []string{"pkill foo", "cat .env", "kill $(pgrep x)"} {
		if got := f.check(t, command, f.zone); got != "" {
			t.Errorf("%q with its rule off: rule %q", command, got)
		}
	}
	if got := f.check(t, "rm -rf ~/x", f.zone); got != RuleDeleteOutside {
		t.Errorf("a rule that is on: got %q", got)
	}
}

func TestGitRules(t *testing.T) {
	f := newFixture(t)
	t.Run("linked worktree on feat", func(t *testing.T) {
		runCases(t, f, f.linked, []ruleCase{
			{"force own branch", "git push --force", ""},
			{"force own branch -f", "git push -f origin feat", ""},
			{"force own HEAD", "git push -f origin HEAD", ""},
			{"force own plus", "git push origin +feat", ""},
			{"force own refspec", "git push origin +HEAD:refs/heads/feat", ""},
			{"force own lease", "git push --force-with-lease origin feat", ""},
			{"force own lease value", "git push --force-with-lease=feat:abc origin feat", ""},
			{"force own cluster", "git push -fu origin feat", ""},
			{"plain push main", "git push origin main", ""},
			{"plain push", "git push -u origin feat", ""},
			{"force main", "git push --force origin main", RuleForcePush},
			{"force main plus", "git push origin +main", RuleForcePush},
			{"force main refspec", "git push origin +feat:main", RuleForcePush},
			{"force main dst", "git push -f origin feat:refs/heads/main", RuleForcePush},
			{"force master", "git push -f origin master", RuleForcePush},
			{"force other branch", "git push -f origin other", RuleForcePush},
			{"force other lease", "git push --force-with-lease origin other", RuleForcePush},
			{"force other plus", "git push origin +other", RuleForcePush},
			{"force all", "git push --force --all", RuleForcePush},
			{"force mirror", "git push --mirror -f", RuleForcePush},
			{"force glob", "git push -f origin 'refs/heads/*:refs/heads/*'", RuleForcePush},
			{"force unresolved", "git push -f origin $B", RuleForcePush},
			{"force -C main repo", "git -C @REPO push -f origin main", RuleForcePush},
			{"force sudo", "sudo git push -f origin main", RuleForcePush},
			{"force absolute git", "/usr/bin/git push -f origin main", RuleForcePush},
			{"force bash -c", "bash -c 'git push -f origin main'", RuleForcePush},
			{"force chained", "git add . && git push -f origin main", RuleForcePush},
			{"force flag after refspec", "git push origin main --force", RuleForcePush},
			{"force option value", "git push -o ci.skip -f origin other", RuleForcePush},
			{"force two refspecs", "git push -f origin feat other", RuleForcePush},
			{"force with git options", "git --no-pager -c x=y push -f origin main", RuleForcePush},
			{"hard reset linked", "git reset --hard", ""},
			{"hard reset to ref", "git reset --hard origin/main", ""},
			{"clean linked", "git clean -fdx", ""},
			{"checkout new in linked", "git checkout -b x", ""},
			{"switch in linked", "git switch other", ""},
			{"hard reset -C main", "git -C @REPO reset --hard", RuleHardReset},
			{"hard reset -C main attached", "git -C@REPO reset --hard", RuleHardReset},
			{"hard reset cd main", "cd @REPO && git reset --hard HEAD~1", RuleHardReset},
			{"hard reset subshell", "(cd @REPO && git reset --hard)", RuleHardReset},
			{"hard reset after subshell", "(cd @REPO); git reset --hard", ""},
			{"clean -C main", "git -C @REPO clean -fd", RuleHardReset},
			{"clean long force", "git -C @REPO clean --force -d", RuleHardReset},
			{"clean dry run", "git -C @REPO clean -n", ""},
			{"clean force dry run", "git -C @REPO clean -fdn", ""},
			{"clean dry run long", "git -C @REPO clean --force --dry-run", ""},
			{"soft reset main", "git -C @REPO reset --soft HEAD~1", ""},
			{"mixed reset main", "git -C @REPO reset HEAD~1", ""},
			{"reset path main", "git -C @REPO reset -- file", ""},
			{"branch -D", "git branch -D old", RuleBranchDelete},
			{"branch -D cluster", "git branch -Dr origin/x", RuleBranchDelete},
			{"branch -d -f", "git branch -d -f old", RuleBranchDelete},
			{"branch -df", "git branch -df old", RuleBranchDelete},
			{"branch -fd", "git branch -fd old", RuleBranchDelete},
			{"branch --delete --force", "git branch --delete --force old", RuleBranchDelete},
			{"branch --force -d", "git branch --force -d old", RuleBranchDelete},
			{"branch -D after branch name", "git branch old -D", RuleBranchDelete},
			{"branch -D main repo", "git -C @REPO branch -D old", RuleBranchDelete},
			{"branch -d", "git branch -d old", ""},
			{"branch --delete", "git branch --delete old", ""},
			{"branch list", "git branch -a", ""},
			{"branch rename", "git branch -m old new", ""},
			{"branch force rename", "git branch -M new", ""},
			{"branch create", "git branch topic", ""},
			{"branch -D after --", "git branch -- -D", ""},
			{"filter-branch all", "git filter-branch --all --tree-filter x", RuleRewriteDefault},
			{"filter-branch default", "git filter-branch -f -- main", RuleRewriteDefault},
			{"filter-branch refs", "git filter-branch --env-filter x -- refs/heads/main", RuleRewriteDefault},
			{"filter-branch own branch", "git filter-branch --env-filter x", ""},
			{"filter-repo", "git filter-repo --path x", RuleRewriteDefault},
			{"rebase own", "git rebase main", ""},
			{"rebase interactive own", "git rebase -i HEAD~3", ""},
			{"rebase own branch explicit", "git rebase main feat", ""},
			{"rebase default explicit", "git rebase feat main", RuleRewriteDefault},
			{"rebase onto default", "git rebase --onto x y main", RuleRewriteDefault},
			{"amend own", "git commit --amend --no-edit", ""},
			{"amend -C main on default repo", "git -C @REPO commit --amend", RuleRewriteDefault},
			{"rebase -C main", "git -C @REPO rebase -i HEAD~2", RuleRewriteDefault},
			{"rebase abort in main", "git -C @REPO rebase --abort", ""},
			{"rebase continue in main", "git -C @REPO rebase --continue", ""},
			{"commit in main", "git -C @REPO commit -m x", ""},
			{"checkout -b in main", "git -C @REPO checkout -b topic", RuleMainWorktreeBranch},
			{"checkout -B in main", "git -C @REPO checkout -B topic", RuleMainWorktreeBranch},
			{"checkout branch in main", "git -C @REPO checkout other", RuleMainWorktreeBranch},
			{"checkout detach in main", "git -C @REPO checkout --detach HEAD", RuleMainWorktreeBranch},
			{"switch in main", "git -C @REPO switch other", RuleMainWorktreeBranch},
			{"switch -c in main", "git -C @REPO switch -c topic", RuleMainWorktreeBranch},
			{"switch --create in main", "git -C @REPO switch --create topic", RuleMainWorktreeBranch},
			{"switch - in main", "git -C @REPO switch -", RuleMainWorktreeBranch},
			{"checkout orphan in main", "git -C @REPO checkout --orphan x", RuleMainWorktreeBranch},
			{"checkout main in main", "git -C @REPO checkout main", ""},
			{"switch main in main", "git -C @REPO switch master", ""},
			{"checkout paths", "git -C @REPO checkout -- README.md", ""},
			{"checkout ref paths", "git -C @REPO checkout HEAD README.md", ""},
			{"checkout path only", "git -C @REPO checkout README.md", ""},
			{"checkout dot", "git -C @REPO checkout .", ""},
			{"checkout unresolved", "git -C @REPO checkout $B", RuleMainWorktreeBranch},
			{"unresolved -C", "git -C $D reset --hard", RuleHardReset},
			{"unresolved -C push", "git -C $D push -f origin x", RuleForcePush},
			{"git dir option", "git --git-dir=@REPO/.git reset --hard", RuleHardReset},
			{"git dir env prefix", "GIT_DIR=@REPO/.git git reset --hard", RuleHardReset},
			{"work tree option", "git --work-tree @REPO checkout -b x", RuleMainWorktreeBranch},
			{"unknown cwd", "cd $D && git reset --hard", RuleHardReset},
			{"unrelated with unresolved -C", "git -C $D status", ""},
			{"unrelated with unresolved -C log", "git -C $D log --oneline", ""},
			{"not a repo", "git -C @ROOT reset --hard", ""},
			{"fetch", "git fetch origin", ""},
			{"status", "git status", ""},
			{"commit", "git commit -m 'x --force'", ""},
			{"echo", "echo git push -f origin main", ""},
			{"alias unknown", "git fp", ""},
		})
	})
	t.Run("main worktree on main", func(t *testing.T) {
		runCases(t, f, f.repo, []ruleCase{
			{"force current default", "git push --force", RuleForcePush},
			{"force current default HEAD", "git push -f origin HEAD", RuleForcePush},
			{"force default lease", "git push --force-with-lease", RuleForcePush},
			{"hard reset", "git reset --hard", RuleHardReset},
			{"hard reset to ref", "git reset --hard origin/main", RuleHardReset},
			{"clean", "git clean -fd", RuleHardReset},
			{"rebase", "git rebase -i HEAD~3", RuleRewriteDefault},
			{"amend", "git commit --amend", RuleRewriteDefault},
			{"amend short", "git commit -a --amend --no-edit", RuleRewriteDefault},
			{"checkout new", "git checkout -b topic", RuleMainWorktreeBranch},
			{"switch new", "git switch -c topic", RuleMainWorktreeBranch},
			{"filter-branch current", "git filter-branch --env-filter x", RuleRewriteDefault},
			{"rebase abort", "git rebase --abort", ""},
			{"push", "git push", ""},
			{"commit", "git commit -m x", ""},
			{"rebase own other branch", "git rebase main topic", ""},
			{"reset soft", "git reset --soft HEAD~1", ""},
			{"restore", "git restore .", ""},
		})
	})
}

func TestGitDefaultBranchFromOrigin(t *testing.T) {
	f := newFixture(t)
	writeFile(t, filepath.Join(f.repo, ".git", "refs", "remotes", "origin", "HEAD"), "ref: refs/remotes/origin/trunk\n")
	writeFile(t, filepath.Join(f.linked, "x"), "x")
	if got := f.check(t, "git push -f origin trunk", f.linked); got != RuleForcePush {
		t.Fatalf("force push to origin/HEAD's branch: rule %q", got)
	}
	writeFile(t, filepath.Join(f.repo, ".git", "HEAD"), "ref: refs/heads/trunk\n")
	if got := f.check(t, "git commit --amend", f.repo); got != RuleRewriteDefault {
		t.Fatalf("amend on origin/HEAD's branch: rule %q", got)
	}
}

func TestGitDetachedHead(t *testing.T) {
	f := newFixture(t)
	writeFile(t, filepath.Join(f.repo, ".git", "worktrees", "repo-feat", "HEAD"), "0123456789abcdef0123456789abcdef01234567\n")
	if got := f.check(t, "git push -f origin feat", f.linked); got != RuleForcePush {
		t.Fatalf("force push from a detached HEAD: rule %q", got)
	}
	if got := f.check(t, "git commit --amend", f.linked); got != "" {
		t.Fatalf("amend on a detached HEAD: rule %q", got)
	}
}

func TestGitCheckoutAmbiguousPathAndBranch(t *testing.T) {
	f := newFixture(t)
	// A file that shares its name with a branch is the branch, as in git.
	writeFile(t, filepath.Join(f.repo, "topic"), "x")
	writeFile(t, filepath.Join(f.repo, ".git", "refs", "heads", "topic"), "0000\n")
	if got := f.check(t, "git checkout topic", f.repo); got != RuleMainWorktreeBranch {
		t.Fatalf("checkout of a name that is a file and a branch: rule %q", got)
	}
	writeFile(t, filepath.Join(f.repo, ".git", "packed-refs"), "# pack-refs\n0000 refs/heads/packed\n0000 refs/remotes/origin/remote-only\n")
	writeFile(t, filepath.Join(f.repo, "packed"), "x")
	writeFile(t, filepath.Join(f.repo, "remote-only"), "x")
	for _, name := range []string{"packed", "remote-only"} {
		if got := f.check(t, "git checkout "+name, f.repo); got != RuleMainWorktreeBranch {
			t.Fatalf("checkout of packed branch %s: rule %q", name, got)
		}
	}
}

func TestTooComplexCommands(t *testing.T) {
	f := newFixture(t)
	big := strings.Repeat("echo hi; ", maxCommands+10)
	if _, err := f.env.CheckCommand(big, f.zone); !ErrTooComplex(err) {
		t.Fatalf("a command of %d statements: err %v", maxCommands+10, err)
	}
	nested := "echo hi"
	for i := 0; i < maxDepth+2; i++ {
		nested = "bash -c '" + strings.ReplaceAll(nested, "'", `'\''`) + "'"
	}
	if _, err := f.env.CheckCommand(nested, f.zone); !ErrTooComplex(err) {
		t.Fatalf("a command nested %d deep: err %v", maxDepth+2, err)
	}
	if _, err := f.env.CheckCommand(strings.Repeat("x", maxScriptBytes+1), f.zone); !ErrTooComplex(err) {
		t.Fatalf("an oversize command: err %v", err)
	}
}

func TestCheckReadAndDelete(t *testing.T) {
	f := newFixture(t)
	for _, tc := range []struct {
		path, cwd string
		glob      bool
		want      bool
	}{
		{".env", f.zone, false, true},
		{"/abs/path/.env.local", f.zone, false, true},
		{"app/secrets/key.pem", f.zone, false, true},
		{"secrets", f.zone, false, true},
		{"README.md", f.zone, false, false},
		{".envrc", f.zone, false, false},
		{"src/secrets.go", f.zone, false, false},
		{"**/.env*", f.zone, true, true},
		{"*.env", f.zone, true, true},
		{"**/secrets/**", f.zone, true, true},
		{"*.go", f.zone, true, false},
		{"**/*.md", f.zone, true, false},
		{"", f.zone, false, false},
	} {
		got := f.env.CheckRead("Read", tc.path, tc.cwd, tc.glob) != nil
		if got != tc.want {
			t.Errorf("CheckRead(%q, glob=%v) = %v, want %v", tc.path, tc.glob, got, tc.want)
		}
	}
	if v := f.env.CheckDelete("apply_patch delete", "build/x.go", f.zone); v != nil {
		t.Errorf("delete in the worktree: %v", v)
	}
	if v := f.env.CheckDelete("apply_patch delete", filepath.Join(f.home, "x.go"), f.zone); v == nil || v.Rule != RuleDeleteOutside {
		t.Errorf("delete outside the worktree: %v", v)
	}
	if v := f.env.CheckDelete("apply_patch delete", "../../.claude/settings.json", f.zone); v == nil {
		t.Errorf("delete in the agent config dir: %v", v)
	}
}
