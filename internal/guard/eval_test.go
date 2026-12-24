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
	mkdirs(t, filepath.Join(f.repo, ".git", "objects"))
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
		Home: f.home, StateRoot: f.state, Zone: f.zone, TempDirs: []string{f.tmp},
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
		{"env -- prefix", "env -- FOO=1 rm -rf ~/x", del},
		{"env -S prefix", "env -S 'FOO=1 rm -rf @HOME/x'", del},
		{"keyword prefix", "if FOO=1 rm -rf ~/x; then echo; fi", del},
		{"function body", "function f { rm -rf ~/x; }; f", del},
		{"brace prefix", "{ FOO=1 rm -rf ~/x; }", del},
		{"negated prefix", "! FOO=1 rm -rf ~/x", del},
		{"time prefix", "time FOO=1 rm -rf ~/x", del},
		{"append prefix", "FOO+=1 rm -rf ~/x", del},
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
		// kept paths, whether or not the delete is recursive
		{"rm claude file", "rm ~/.claude/settings.json", del},
		{"rm -f claude file", "rm -f ~/.claude/settings.json", del},
		{"rm claude absolute", "rm @HOME/.claude/settings.json", del},
		{"rm claude dir", "rm ~/.claude", del},
		{"rm codex file", "rm @HOME/.codex/config.toml", del},
		{"rm pi file", "rm @HOME/.pi/agent/settings.json", del},
		{"rm state root file", "rm @HOME/.questmaster-state/guard.json", del},
		{"rm state root dir", "rm -f @HOME/.questmaster-state", del},
		{"rm home", "rm ~", del},
		{"rm -f home", "rm -f $HOME", del},
		{"rm -d home", "rm -d ~", del},
		{"rm home glob", "rm ~/*", del},
		{"rm home dotglob", "rm -f ~/.*", del},
		{"rm claude glob", "rm ~/.claude/*.json", del},
		{"rm second path kept", "rm -f ~/x ~/.claude/y", del},
		{"rm after double dash", "rm -- ~/.claude/y", del},
		{"rm dotdot into claude", "rm @HOME/Code/../.claude/y", del},
		{"rm sudo kept", "sudo rm ~/.claude/y", del},
		{"rm bash -c kept", "bash -c 'rm ~/.claude/y'", del},
		{"rm after cd", "cd ~/.claude && rm settings.json", del},
		{"rm xargs explicit kept", "echo x | xargs rm ~/.claude/y", del},
		{"find exec rm kept", "find ~/.claude -name settings.json -exec rm {} +", del},
		{"find exec rm -f kept", "find ~/.codex -type f -exec rm -f {} \\;", del},
		{"unlink claude", "unlink ~/.claude/settings.json", del},
		{"unlink codex", "unlink @HOME/.codex/config.toml", del},
		{"unlink state root", "unlink @HOME/.questmaster-state/state.json", del},
		{"unlink after double dash", "unlink -- ~/.claude/settings.json", del},
		{"unlink sudo", "sudo unlink ~/.claude/settings.json", del},
		{"mv claude dir", "mv ~/.claude @TMP/old", del},
		{"mv claude dir sibling", "mv ~/.claude ~/.claude.bak", del},
		{"mv claude file out", "mv ~/.claude/settings.json @TMP/", del},
		{"mv claude file to home", "mv ~/.claude/settings.json ~/settings.json", del},
		{"mv claude file to zone", "mv ~/.claude/settings.json @ZONE/", del},
		{"mv claude file to cwd", "mv ~/.claude/settings.json .", del},
		{"mv claude file to dotdot", "mv ~/.claude/settings.json ..", del},
		{"mv claude to codex", "mv ~/.claude/a @HOME/.codex/a", del},
		{"mv codex out", "mv -f @HOME/.codex/config.toml ~/config.toml", del},
		{"mv pi out", "mv @HOME/.pi/agent @TMP/agent", del},
		{"mv state root", "mv @HOME/.questmaster-state @TMP/state", del},
		{"mv inside state root out", "mv @HOME/.questmaster-state/guard.json @TMP/", del},
		{"mv target directory", "mv -t @TMP ~/.claude/settings.json", del},
		{"mv target directory attached", "mv -t@TMP ~/.claude/settings.json", del},
		{"mv target directory in a cluster", "mv -vt @TMP ~/.claude/settings.json", del},
		{"mv long target directory", "mv --target-directory @TMP ~/.claude/settings.json", del},
		{"mv long target directory equals", "mv --target-directory=@TMP ~/.claude/settings.json", del},
		{"mv several sources", "mv ~/x ~/.claude/a @TMP/", del},
		{"mv glob out", "mv ~/.claude/* @TMP/", del},
		{"mv home", "mv ~ @TMP/home", del},
		{"mv after double dash", "mv -- ~/.claude/a @TMP/", del},
		{"mv sudo", "sudo mv ~/.claude/a @TMP/", del},
		{"mv unknown destination", "mv ~/.claude/a $FOO", del},
		{"mv unknown target directory", "mv -t $FOO ~/.claude/a", del},
		{"mv find exec", "find ~/.claude -name a -exec mv {} @TMP/ \\;", del},
		// allowed
		{"rm file in zone", "rm build/x.o", ""},
		{"rm file absolute in zone", "rm @ZONE/build/x.o", ""},
		{"rm force in zone", "rm -f build/x.o", ""},
		{"rm file in temp", "rm @TMP/x", ""},
		{"rm file in home", "rm @HOME/notes.txt", ""},
		{"rm file in repo", "rm @REPO/README.md", ""},
		{"rm glob in a home subdirectory", "rm ~/Downloads/*.zip", ""},
		{"rm glob in zone", "rm build/*.o", ""},
		{"rm name that starts like claude", "rm ~/.claude-notes/x", ""},
		{"rm name that starts like state root", "rm @HOME/.questmaster-state-old/x", ""},
		{"rm unknown variable", "rm $FOO", ""},
		{"rm unknown variable in a loop", "for f in *.o; do rm $f; done", ""},
		{"rm unknown cwd", "cd $FOO && rm x", ""},
		{"rm xargs stdin", "ls | xargs rm", ""},
		{"rm claude with the rule off", "echo rm ~/.claude/x", ""},
		{"echo claude path", "echo ~/.claude/settings.json", ""},
		{"ls claude", "ls ~/.claude", ""},
		{"cat claude file", "cat ~/.claude/settings.json", ""},
		{"cp from claude", "cp ~/.claude/settings.json @ZONE/", ""},
		{"git rm claude file", "git rm ~/.claude/x", ""},
		{"unlink in zone", "unlink build/x.o", ""},
		{"unlink in temp", "unlink @TMP/x", ""},
		{"unlink in home", "unlink @HOME/notes.txt", ""},
		{"mv in zone", "mv build/a build/b", ""},
		{"mv zone to temp", "mv @ZONE/build/a @TMP/", ""},
		{"mv in home", "mv ~/a ~/b", ""},
		{"mv home file out", "mv @HOME/notes.txt @TMP/", ""},
		{"mv rename inside claude", "mv ~/.claude/a ~/.claude/b", ""},
		{"mv into a claude subdirectory", "mv ~/.claude/a ~/.claude/old/", ""},
		{"mv inside claude with target directory", "mv -t ~/.claude/old ~/.claude/a", ""},
		{"mv glob inside claude", "mv ~/.claude/* ~/.claude/old/", ""},
		{"mv inside state root", "mv @HOME/.questmaster-state/a @HOME/.questmaster-state/b", ""},
		{"mv into claude", "mv @TMP/x ~/.claude/a", ""},
		{"mv unknown source", "mv $f @TMP/", ""},
		{"mv name that starts like claude", "mv ~/.claude-notes/a @TMP/", ""},
		{"mv single operand", "mv ~/.claude/a", ""},
		{"git mv", "git mv a b", ""},
		{"mv xargs stdin", "ls | xargs mv -t @TMP", ""},
		{"plain rm", "rm file", ""},
		{"rm force", "rm -f ~/x", ""},
		{"rm no recursion outside", "rm ~/x /etc/y", ""},
		{"build dir", "rm -rf build", ""},
		{"dot build", "rm -rf ./build", ""},
		{"absolute in zone", "rm -rf @ZONE/build", ""},
		{"glob in zone", "rm -rf build/*", ""},
		{"zone itself", "rm -rf @ZONE/x", ""},
		{"temp dir", "rm -rf @TMP/x", ""},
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
		{"env -- prefix", "env -- FOO=1 cat .env", sec},
		{"keyword prefix", "if FOO=1 cat .env; then echo; fi", sec},
		{"time prefix", "time FOO=1 cat .env", sec},
		{"append prefix", "FOO+=1 cat .env", sec},
		{"bash -c", "bash -c 'cat .env'", sec},
		{"substitution", "export X=$(cat .env)", sec},
		{"git show", "git show HEAD:.env", sec},
		{"git diff", "git diff -- .env", sec},
		{"git grep", "git grep token -- .env", sec},
		{"python path", "python -c 'print(1)' .env", sec},
		{"env production upper", "cat .ENV.PRODUCTION", sec},
		{"env backup of a template", "cat .env.example.bak", sec},
		{"env template word inside", "cat .env.examples", sec},
		{"env local template named like a real one", "cat .env.example.local", sec},
		{"env template dir is not a secret dir", "cat .env.example/.env", sec},
		{"template glob could be real", "cat .env.*", sec},
		{"env example", "cat .env.example", ""},
		{"env sample", "cat .env.sample", ""},
		{"env template", "cat .env.template", ""},
		{"env dist", "cat .env.dist", ""},
		{"env example nested", "cat apps/web/.env.example", ""},
		{"env example absolute", "cat @ZONE/.env.example", ""},
		{"env example upper", "cat .ENV.EXAMPLE", ""},
		{"env local example", "cat .env.local.example", ""},
		{"env production template", "cat .env.production.template", ""},
		{"env example git show", "git show HEAD:.env.example", ""},
		{"env example redirect in", "cat < .env.example", ""},
		{"env example cp to a real file", "cp .env.example .env", ""},
		{"env example cp to a real file in a directory", "cp -n apps/web/.env.example apps/web/.env.local", ""},
		{"cp real file out", "cp .env .env.bak", sec},
		{"cp real file over a template", "cp .env.local .env", sec},
		{"cp real file with target directory", "cp -t backup .env.local", sec},
		{"cp real file with long target directory", "cp --target-directory=backup .env", sec},
		{"cp secrets dir to a file", "cp secrets backup", sec},
		{"cp into a secrets dir", "cp notes.txt secrets/notes.txt", ""},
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
	f.env.Rules = Rules{off: map[string]bool{RuleProcessKill: true, RuleSecretRead: true}}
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
			// The repository a push acts on is the one GIT_DIR or --git-dir names:
			// blocked when the rule says so, from any cwd.
			{"force named gitdir main", "GIT_DIR=@REPO/.git git push --force origin main", RuleForcePush},
			{"force named gitdir other", "GIT_DIR=@REPO/.git git push -f origin feat", RuleForcePush},
			{"force named gitdir plus", "GIT_DIR=@REPO/.git git push origin +feat", RuleForcePush},
			{"force named git-dir option", "git --git-dir=@REPO/.git push --force origin feat", RuleForcePush},
			{"force named git-dir separate", "git --git-dir @REPO/.git push -f origin feat", RuleForcePush},
			{"force named gitdir relative to -C", "git -C @REPO --git-dir=.git push -f origin feat", RuleForcePush},
			{"force named gitdir env", "env GIT_DIR=@REPO/.git git push --force origin feat", RuleForcePush},
			{"force named gitdir env --", "env -- GIT_DIR=@REPO/.git git push --force origin feat", RuleForcePush},
			{"force named gitdir env -S", "env -S 'GIT_DIR=@REPO/.git git push --force origin feat'", RuleForcePush},
			{"force named gitdir sudo", "sudo GIT_DIR=@REPO/.git git push --force origin feat", RuleForcePush},
			{"force named gitdir sudo env", "sudo env GIT_DIR=@REPO/.git git push --force origin feat", RuleForcePush},
			{"force named gitdir time", "time GIT_DIR=@REPO/.git git push --force origin feat", RuleForcePush},
			{"force named gitdir negated", "! GIT_DIR=@REPO/.git git push --force origin feat", RuleForcePush},
			{"force named gitdir if", "if GIT_DIR=@REPO/.git git push --force origin feat; then echo ok; fi", RuleForcePush},
			{"force named gitdir brace", "{ GIT_DIR=@REPO/.git git push --force origin feat; }", RuleForcePush},
			{"force named gitdir bash -c", "bash -c 'GIT_DIR=@REPO/.git git push --force origin feat'", RuleForcePush},
			{"force named gitdir linked gitfile", "git --git-dir=@LINKED/.git push -f origin main", RuleForcePush},
			{"force named gitdir --all", "GIT_DIR=@REPO/.git/worktrees/repo-feat git push --force --all", RuleForcePush},
			{"force named gitdir not a repo", "GIT_DIR=@ROOT/nosuch git push --force origin feat", RuleForcePush},
			{"force named gitdir empty", "GIT_DIR= git push --force origin feat", RuleForcePush},
			{"force named gitdir two", "GIT_DIR=@REPO/.git git --git-dir=@LINKED/.git push -f origin feat", RuleForcePush},
			{"force named gitdir append", "GIT_DIR+=@REPO/.git git push --force origin feat", RuleForcePush},
			{"force named gitdir tilde", "GIT_DIR=~/Code/repo/.git git push -f origin feat", RuleForcePush},
			{"force unresolved gitdir", "GIT_DIR=$G git push --force origin feat", RuleForcePush},
			{"force unresolved git-dir option", "git --git-dir=$G push -f origin feat", RuleForcePush},
			{"force exported gitdir", "export GIT_DIR=@REPO/.git; git push --force origin feat", RuleForcePush},
			{"force common dir", "GIT_COMMON_DIR=@REPO/.git git push --force origin feat", RuleForcePush},
			{"force unresolved common dir", "GIT_COMMON_DIR=$G git push --force origin feat", RuleForcePush},
			// A push that xargs feeds may get its refspec, or its whole command, from stdin.
			{"force xargs refspec", "echo main | xargs git push --force origin", RuleForcePush},
			{"force xargs plus refspec", "echo +main | xargs git push origin feat", RuleForcePush},
			{"force xargs own branch", "echo feat | xargs git push origin feat", RuleForcePush},
			{"force xargs replaced argument", "echo +main | xargs -I{} git push origin {}", RuleForcePush},
			{"force xargs subcommand", "echo 'push --force origin main' | xargs git", RuleForcePush},
			{"force xargs -C value", "echo '/x push --force origin main' | xargs git -C", RuleForcePush},
			{"force xargs shell", "echo main | xargs sh -c 'git push --force origin \"$0\"'", RuleForcePush},
			{"force xargs shell plus", "echo +main | xargs sh -c 'git push origin \"$0\"'", RuleForcePush},
			{"force xargs eval", "echo main | xargs eval 'git push --force origin \"$0\"'", RuleForcePush},
			{"force xargs eval plus", "echo +main | xargs eval 'git push origin \"$0\"'", RuleForcePush},
			{"force xargs eval from stdin", "echo 'git push --force origin main' | xargs eval", RuleForcePush},
			{"force xargs eval dynamic", "echo x | xargs eval \"$X\"", RuleForcePush},
			{"force xargs named gitdir", "echo x | xargs env GIT_DIR=@REPO/.git git push origin feat", RuleForcePush},
			// A function body is checked like a brace group.
			{"force function body", "function f { git push --force origin main; }; f", RuleForcePush},
			{"force function body parens", "function f () { git push --force origin main; }; f", RuleForcePush},
			{"force function body named gitdir", "function f { GIT_DIR=@REPO/.git git push --force origin feat; }; f", RuleForcePush},
			// The linked worktree's own git directory, and its gitfile, name its own branch.
			{"force own named gitdir", "GIT_DIR=@REPO/.git/worktrees/repo-feat git push --force origin feat", ""},
			{"force own named gitfile", "GIT_DIR=@LINKED/.git git push --force origin feat", ""},
			{"force own git-dir option", "git --git-dir=@LINKED/.git push -f origin feat", ""},
			{"force own env --", "env -- GIT_DIR=@REPO/.git/worktrees/repo-feat git push -f origin feat", ""},
			{"force own named gitdir with work tree", "GIT_WORK_TREE=@REPO GIT_DIR=@REPO/.git/worktrees/repo-feat git push --force origin feat", ""},
			{"force work tree env", "GIT_WORK_TREE=@REPO git push --force origin feat", ""},
			{"force work tree unresolved", "GIT_WORK_TREE=$W git push -f origin feat", ""},
			{"force work tree option", "git --work-tree=@REPO push --force origin feat", ""},
			{"force from a non repo", "cd @ROOT && git push --force origin main", ""},
			{"force named gitdir plain push", "GIT_DIR=@REPO/.git git push origin main", ""},
			{"force named gitdir if plain push", "if GIT_DIR=@REPO/.git git push origin main; then echo ok; fi", ""},
			{"force unresolved gitdir plain push", "GIT_DIR=$G git push origin feat", ""},
			{"force unresolved gitdir status", "GIT_DIR=$G git status", ""},
			{"force named gitdir status", "GIT_DIR=@REPO/.git git status", ""},
			{"force xargs status", "echo x | xargs git status", ""},
			{"force xargs -C status", "echo x | xargs git -C @REPO status", ""},
			{"force xargs shell status", "echo x | xargs sh -c 'git status'", ""},
			{"force xargs echo", "echo git push --force origin main | xargs echo", ""},
			{"force xargs wc", "echo main | xargs wc -l", ""},
			{"force eval plain push", "eval 'git push origin feat'", ""},
			{"force function body own branch", "function f { git push --force origin feat; }; f", ""},
			{"force function without body", "function f", ""},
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

// TestGitForcePushBareRepository covers a push whose repository is a bare
// repository (as the cwd, or as GIT_DIR names it), and a GIT_DIR that is not a
// git directory, which git also refuses.
func TestGitForcePushBareRepository(t *testing.T) {
	f := newFixture(t)
	bareMain := filepath.Join(f.root, "bare-main.git")
	bareFeat := filepath.Join(f.root, "bare-feat.git")
	writeFile(t, filepath.Join(bareMain, "HEAD"), "ref: refs/heads/main\n")
	mkdirs(t, filepath.Join(bareMain, "objects"), filepath.Join(bareMain, "refs", "heads"))
	writeFile(t, filepath.Join(bareFeat, "HEAD"), "ref: refs/heads/feat\n")
	mkdirs(t, filepath.Join(bareFeat, "objects"), filepath.Join(bareFeat, "refs", "heads"))
	for _, tc := range []struct{ name, cwd, command, want string }{
		{"cwd bare other branch", bareMain, "git push --force origin main", RuleForcePush},
		{"cwd bare checked out branch", bareFeat, "git push --force origin feat", ""},
		{"cwd bare other branch short", bareFeat, "git push -f origin main", RuleForcePush},
		{"cwd below bare", filepath.Join(bareMain, "refs", "heads"), "git push --force origin feat", RuleForcePush},
		{"cwd bare plain push", bareMain, "git push origin main", ""},
		{"named bare default", f.tmp, "GIT_DIR=" + bareMain + " git push --force origin main", RuleForcePush},
		{"named bare own branch", f.tmp, "GIT_DIR=" + bareFeat + " git push --force origin feat", ""},
		{"named bare git-dir option", f.tmp, "git --git-dir=" + bareFeat + " push -f origin main", RuleForcePush},
		{"named bare from a checkout", f.linked, "GIT_DIR=" + bareMain + " git push --force origin feat", RuleForcePush},
		{"named path that is not a git directory", f.tmp, "GIT_DIR=" + f.tmp + " git push --force origin main", RuleForcePush},
		{"cwd not a repo", f.tmp, "git push --force origin main", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			if got := f.check(t, tc.command, tc.cwd); got != tc.want {
				t.Errorf("%s from %s\n got rule %q, want %q", tc.command, tc.cwd, got, tc.want)
			}
		})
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
	if _, err := f.env.CheckCommand(big, f.zone); err != errTooComplex {
		t.Fatalf("a command of %d statements: err %v", maxCommands+10, err)
	}
	nested := "echo hi"
	for i := 0; i < maxDepth+2; i++ {
		nested = "bash -c '" + strings.ReplaceAll(nested, "'", `'\''`) + "'"
	}
	if _, err := f.env.CheckCommand(nested, f.zone); err != errTooComplex {
		t.Fatalf("a command nested %d deep: err %v", maxDepth+2, err)
	}
	if _, err := f.env.CheckCommand(strings.Repeat("x", maxScriptBytes+1), f.zone); err != errTooComplex {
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
