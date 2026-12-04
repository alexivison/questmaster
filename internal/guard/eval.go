package guard

import (
	"fmt"
	"path/filepath"
	"regexp"
	"strings"
)

// Violation is a rule a command breaks.
type Violation struct {
	Rule   string
	Reason string
}

// shellState is the working directory a command runs in, as far as the guard
// can follow it through cd.
type shellState struct {
	dir   string
	known bool
}

const maxTotalCommands = 1024

// evaluator walks a command line and its nested scripts. It never runs
// anything: it parses words and reads a few small files (git's HEAD and refs).
type evaluator struct {
	env      *Env
	vars     map[string]*string // nil: assigned something unresolvable
	cmds     int
	pipeFrom string // base name of the previous command when it ended with a pipe
	stdinFed bool   // the script being run is under xargs, so its arguments come from stdin
}

// CheckCommand inspects a shell command line that runs in cwd. It returns the
// first rule the command breaks, or nil. errTooComplex says the command is too
// large to inspect; the caller decides what to do with it.
func (e *Env) CheckCommand(command, cwd string) (*Violation, error) {
	ev := &evaluator{env: e, vars: map[string]*string{}}
	return ev.script(command, shellState{dir: cwd, known: cwd != ""}, 0)
}

// ErrTooComplex reports whether err says a command was too large to inspect.
func ErrTooComplex(err error) bool { return err == errTooComplex }

// viol builds a violation, or nil when the rule is off.
func (ev *evaluator) viol(rule, format string, args ...any) *Violation {
	if !ev.env.Rules.On(rule) {
		return nil
	}
	return &Violation{Rule: rule, Reason: fmt.Sprintf(format, args...)}
}

// uncertain is the violation for a command that touches a rule but whose
// target the guard cannot resolve.
func (ev *evaluator) uncertain(rule, what string) *Violation {
	return ev.viol(rule, "cannot tell %s because of a variable, glob or substitution: use a simple literal command", what)
}

func (ev *evaluator) lookup(st shellState) lookupFunc {
	return func(name string) (string, bool) {
		if v, ok := ev.vars[name]; ok {
			if v == nil {
				return "", false
			}
			return *v, true
		}
		switch name {
		case "HOME":
			return ev.env.Home, ev.env.Home != ""
		case "PWD":
			return st.dir, st.known
		case "TMPDIR":
			v := ev.env.environ("TMPDIR")
			return v, v != ""
		}
		return "", false
	}
}

func (ev *evaluator) script(src string, st shellState, depth int) (*Violation, error) {
	if depth > maxDepth {
		return nil, errTooComplex
	}
	stmts, err := lex(src)
	if err != nil {
		return nil, err
	}
	var stack []shellState
	for _, s := range stmts {
		switch {
		case s.paren == "(":
			stack = append(stack, st)
		case s.paren == ")":
			if n := len(stack); n > 0 {
				st = stack[n-1]
				stack = stack[:n-1]
			}
		default:
			if ev.cmds++; ev.cmds > maxTotalCommands {
				return nil, errTooComplex
			}
			if v, err := ev.command(s.cmd, &st, depth); v != nil || err != nil {
				return v, err
			}
		}
	}
	return nil, nil
}

// execCtx carries what a wrapped command inherits.
type execCtx struct {
	prefix    []decoded // the NAME=value words that set the command's environment
	stdinArgs bool      // xargs appends arguments the guard cannot see
	prevPipe  string    // base name of the command piped into this one
	subs      []string  // command substitutions in the command's words
	here      []heredoc
}

var stripKeywords = map[string]bool{
	"if": true, "then": true, "else": true, "elif": true, "fi": true, "do": true, "done": true,
	"while": true, "until": true, "{": true, "}": true, "!": true, "esac": true, "coproc": true,
}

var skipKeywords = map[string]bool{"for": true, "select": true, "case": true}

func (ev *evaluator) command(c *simpleCmd, st *shellState, depth int) (*Violation, error) {
	prevPipe := ev.pipeFrom
	ev.pipeFrom = ""
	lookup := ev.lookup(*st)
	words := make([]decoded, len(c.words))
	var subs []string
	for i, raw := range c.words {
		words[i] = decode(raw, lookup)
		subs = append(subs, words[i].subs...)
	}
	inputs := make([]decoded, len(c.inputs))
	for i, raw := range c.inputs {
		inputs[i] = decode(raw, lookup)
		subs = append(subs, inputs[i].subs...)
	}
	for _, h := range c.here {
		if h.str {
			subs = append(subs, decode(h.body, lookup).subs...)
		} else if !h.quoted {
			subs = append(subs, extractSubs(h.body)...)
		}
	}
	for _, s := range subs {
		if v, err := ev.script(s, *st, depth+1); v != nil || err != nil {
			return v, err
		}
	}

	i := 0
	var prefix []decoded
	for i < len(words) && assignmentName(c.words[i]) != "" {
		prefix = append(prefix, words[i])
		i++
	}
	args := words[i:]
	if len(args) == 0 {
		for _, w := range prefix {
			ev.assign(assignmentName(w.text), w)
		}
		return ev.checkInputs(inputs), nil
	}
	for len(args) > 0 {
		if stripKeywords[args[0].text] && !args[0].dyn {
			args = args[1:]
			continue
		}
		if args[0].text == "function" && !args[0].dyn {
			// function NAME { body }: drop the name; the body is checked like a brace group.
			args = args[1:]
			if len(args) > 0 {
				args = args[1:]
			}
			continue
		}
		if skipKeywords[args[0].text] && !args[0].dyn {
			args = nil
		}
		break
	}
	if len(args) == 0 {
		return ev.checkInputs(inputs), nil
	}

	name := cmdBase(args[0])
	switch name {
	case "cd", "pushd":
		ev.cd(args, c, st)
	case "popd":
		st.known = false
	case "export", "declare", "local", "readonly", "typeset":
		for _, a := range args[1:] {
			if n := assignmentName(a.text); n != "" {
				ev.assign(n, a)
			}
		}
	}
	if c.sep == "|" {
		defer func() { ev.pipeFrom = name }()
	}
	if v := ev.checkInputs(inputs); v != nil {
		return v, nil
	}
	ctx := execCtx{prefix: prefix, prevPipe: prevPipe, subs: subs, here: c.here}
	return ev.exec(args, ctx, *st, depth)
}

// assignmentName returns NAME for a word NAME=value or NAME+=value, or "".
func assignmentName(raw string) string {
	eq := strings.IndexByte(raw, '=')
	if eq <= 0 {
		return ""
	}
	name := strings.TrimSuffix(raw[:eq], "+")
	if name == "" {
		return ""
	}
	for i := 0; i < len(name); i++ {
		if !(isNameChar(name[i]) && (i > 0 || isNameStart(name[i]))) {
			return ""
		}
	}
	return name
}

// takeAssignments moves the NAME=value words that lead args into ctx.prefix.
// They set the environment of the command after them, whether a keyword (if,
// !, {), a wrapper (time, sudo) or env's -- or -S put them in front of it.
func takeAssignments(args []decoded, ctx *execCtx) []decoded {
	for len(args) > 0 && assignmentName(args[0].text) != "" {
		ctx.prefix = append(ctx.prefix, args[0])
		args = args[1:]
	}
	return args
}

// assign records a standalone NAME=value. A value the guard cannot resolve
// leaves the name unresolved, and so does an append (NAME+=value), which adds
// to a value the guard may not know.
func (ev *evaluator) assign(name string, w decoded) {
	if w.dyn || w.glob || strings.HasPrefix(w.text, name+"+=") {
		ev.vars[name] = nil
		return
	}
	value := strings.TrimPrefix(w.text, name+"=")
	ev.vars[name] = &value
}

func (ev *evaluator) cd(args []decoded, c *simpleCmd, st *shellState) {
	if c.sep == "|" || c.sep == "&" {
		return
	}
	rest := args[1:]
	for len(rest) > 0 && (rest[0].text == "-L" || rest[0].text == "-P" || rest[0].text == "-e" || rest[0].text == "--") {
		rest = rest[1:]
	}
	var target string
	switch {
	case len(rest) == 0:
		home, ok := ev.lookup(*st)("HOME")
		if !ok {
			st.known = false
			return
		}
		target = home
	case rest[0].dyn || rest[0].glob || rest[0].text == "-":
		st.known = false
		return
	default:
		target = rest[0].text
	}
	if dir, ok := absPath(target, st.dir, st.known); ok {
		st.dir, st.known = dir, true
		return
	}
	st.known = false
}

// cmdBase is the lowercased base name of a command word, quotes and a leading
// path removed.
func cmdBase(w decoded) string {
	return strings.ToLower(filepath.Base(w.text))
}

var shells = map[string]bool{"bash": true, "sh": true, "zsh": true, "dash": true, "ksh": true, "ash": true, "fish": true, "csh": true, "tcsh": true}

// exec checks one command, after unwrapping the wrappers that run another one.
func (ev *evaluator) exec(args []decoded, ctx execCtx, st shellState, depth int) (*Violation, error) {
	for layer := 0; ; layer++ {
		args = takeAssignments(args, &ctx)
		if len(args) == 0 || args[0].dyn || layer == 8 {
			break
		}
		rest, ok := ev.unwrap(args, &ctx, &st)
		if !ok {
			break
		}
		args = rest
	}
	if len(args) == 0 || args[0].dyn {
		return nil, nil
	}
	name := cmdBase(args[0])
	var v *Violation
	switch {
	case name == "pkill" || name == "killall" || name == "killall5":
		v = ev.viol(RuleProcessKill, "%s kills by name or pattern and can take down other agents; kill explicit PIDs instead", name)
	case name == "kill":
		v = ev.kill(ctx)
	case name == "rm":
		v = ev.rm(args, ctx, st)
	case name == "rmdir":
		v = ev.rmdir(args, ctx, st)
	case name == "unlink":
		v = ev.unlink(args, st)
	case name == "mv":
		v = ev.mv(args, ctx, st)
	case name == "find":
		return ev.find(args, ctx, st, depth)
	case name == "git":
		v = ev.git(args, ctx, st)
	case shells[name]:
		return ev.shell(args, ctx, st, depth)
	case name == "eval":
		return ev.eval(args, ctx, st, depth)
	}
	if v != nil {
		return v, nil
	}
	return ev.secrets(name, args, st), nil
}

var pgrepSub = regexp.MustCompile(`(^|[^A-Za-z0-9_-])(pgrep|pidof)([^A-Za-z0-9_-]|$)`)

// kill blocks a kill whose PIDs come from a name lookup: that is pkill by
// another spelling. A kill of explicit PIDs is fine.
func (ev *evaluator) kill(ctx execCtx) *Violation {
	fromLookup := ctx.stdinArgs && (ctx.prevPipe == "pgrep" || ctx.prevPipe == "pidof")
	for _, s := range ctx.subs {
		if pgrepSub.MatchString(s) {
			fromLookup = true
		}
	}
	if !fromLookup {
		return nil
	}
	return ev.viol(RuleProcessKill, "kill with PIDs from pgrep or pidof kills by name or pattern and can take down other agents; kill explicit PIDs instead")
}

// valueOpts are the options of each wrapper that take a separate value.
var wrapperValueOpts = map[string]map[string]bool{
	"sudo":       set("-u", "-g", "-h", "-p", "-r", "-t", "-C", "-D", "-T", "--user", "--group", "--host", "--prompt", "--role", "--type", "--chdir", "--close-from"),
	"doas":       set("-u", "-C"),
	"exec":       set("-a"),
	"nice":       set("-n", "--adjustment"),
	"ionice":     set("-c", "-n", "-p", "-P", "-u", "--class", "--classdata"),
	"time":       set("-f", "-o", "--format", "--output"),
	"timeout":    set("-s", "-k", "--signal", "--kill-after"),
	"stdbuf":     set("-i", "-o", "-e", "--input", "--output", "--error"),
	"caffeinate": set("-t", "-w"),
	"nohup":      set(),
	"setsid":     set(),
	"builtin":    set(),
	"unbuffer":   set(),
	"chronic":    set(),
	"xargs": set("-I", "-L", "-l", "-n", "-P", "-s", "-d", "-a", "-E", "-e", "-J", "-R", "-S",
		"--max-args", "--max-procs", "--delimiter", "--arg-file", "--eof", "--max-lines", "--max-chars", "--process-slot-var"),
}

func set(items ...string) map[string]bool {
	m := make(map[string]bool, len(items))
	for _, i := range items {
		m[i] = true
	}
	return m
}

// skipOptions drops the leading options of a wrapper and their values.
func skipOptions(args []decoded, valueOpts map[string]bool) []decoded {
	for len(args) > 0 {
		t := args[0].text
		switch {
		case t == "--":
			return args[1:]
		case strings.HasPrefix(t, "-") && len(t) > 1:
			if valueOpts[t] && len(args) > 1 {
				args = args[2:]
			} else {
				args = args[1:]
			}
		default:
			return args
		}
	}
	return args
}

// unwrap handles wrappers such as sudo, env, command, nohup, timeout and
// xargs: it returns the command they run. ok is false when args[0] is not a
// wrapper.
func (ev *evaluator) unwrap(args []decoded, ctx *execCtx, st *shellState) ([]decoded, bool) {
	name := cmdBase(args[0])
	rest := args[1:]
	switch name {
	case "sudo", "doas", "exec", "nice", "ionice", "time", "stdbuf", "caffeinate", "nohup", "setsid", "builtin", "unbuffer", "chronic":
		return skipOptions(rest, wrapperValueOpts[name]), true
	case "timeout":
		rest = skipOptions(rest, wrapperValueOpts[name])
		if len(rest) > 0 {
			rest = rest[1:] // the duration
		}
		return rest, true
	case "xargs":
		ctx.stdinArgs = true
		return skipOptions(rest, wrapperValueOpts[name]), true
	case "command":
		for len(rest) > 0 && strings.HasPrefix(rest[0].text, "-") {
			if strings.ContainsAny(rest[0].text, "vV") {
				return nil, true // a lookup, not a run
			}
			rest = rest[1:]
		}
		return rest, true
	case "env":
		return ev.unwrapEnv(rest, ctx, st), true
	}
	return nil, false
}

func (ev *evaluator) unwrapEnv(rest []decoded, ctx *execCtx, st *shellState) []decoded {
	for len(rest) > 0 {
		t := rest[0].text
		switch {
		case t == "--":
			return rest[1:]
		case t == "-u" || t == "--unset" || t == "-P":
			if len(rest) < 2 {
				return nil
			}
			rest = rest[2:]
		case t == "-C" || t == "--chdir":
			if len(rest) < 2 {
				return nil
			}
			if dir, ok := absPath(rest[1].text, st.dir, st.known); ok && !rest[1].dyn {
				st.dir, st.known = dir, true
			} else {
				st.known = false
			}
			rest = rest[2:]
		case strings.HasPrefix(t, "--chdir="):
			if dir, ok := absPath(strings.TrimPrefix(t, "--chdir="), st.dir, st.known); ok {
				st.dir, st.known = dir, true
			} else {
				st.known = false
			}
			rest = rest[1:]
		case t == "-S" || t == "--split-string":
			if len(rest) < 2 {
				return nil
			}
			split := splitFields(rest[1].text)
			return append(split, rest[2:]...)
		case strings.HasPrefix(t, "-S") && len(t) > 2:
			return append(splitFields(t[2:]), rest[1:]...)
		case strings.HasPrefix(t, "-") && len(t) > 1:
			rest = rest[1:]
		case assignmentName(t) != "":
			ctx.prefix = append(ctx.prefix, rest[0])
			rest = rest[1:]
		default:
			return rest
		}
	}
	return rest
}

// splitFields splits an env -S string into words, with quotes removed.
func splitFields(s string) []decoded {
	var out []decoded
	l := &lexer{src: s, cur: &simpleCmd{}}
	l.run()
	for _, st := range l.out {
		if st.cmd == nil {
			continue
		}
		for _, raw := range st.cmd.words {
			out = append(out, decode(raw, nil))
		}
	}
	return out
}

// shell inspects bash -c 'script' and the scripts a shell reads from a here
// document or string.
func (ev *evaluator) shell(args []decoded, ctx execCtx, st shellState, depth int) (*Violation, error) {
	rest := args[1:]
	for len(rest) > 0 {
		t := rest[0].text
		if t == "--" || !(strings.HasPrefix(t, "-") || strings.HasPrefix(t, "+")) || len(t) < 2 {
			break
		}
		if !strings.HasPrefix(t, "--") && strings.HasPrefix(t, "-") && strings.Contains(t[1:], "c") {
			// the script is the first word after this cluster
			rest = rest[1:]
			for len(rest) > 0 && rest[0].text != "--" && (strings.HasPrefix(rest[0].text, "-") || strings.HasPrefix(rest[0].text, "+")) && len(rest[0].text) > 1 {
				rest = rest[1:]
			}
			if len(rest) > 0 && rest[0].text == "--" {
				rest = rest[1:]
			}
			if len(rest) > 0 && !rest[0].dyn {
				return ev.nested(rest[0].text, ctx.stdinArgs, st, depth+1)
			}
			return nil, nil
		}
		switch t {
		case "-o", "+o", "-O", "+O", "--rcfile", "--init-file":
			if len(rest) > 1 {
				rest = rest[1:]
			}
		}
		rest = rest[1:]
	}
	for _, h := range ctx.here {
		body := h.body
		if h.str {
			d := decode(h.body, ev.lookup(st))
			if d.dyn {
				continue
			}
			body = d.text
		}
		if v, err := ev.script(body, st, depth+1); v != nil || err != nil {
			return v, err
		}
	}
	return nil, nil
}

func (ev *evaluator) eval(args []decoded, ctx execCtx, st shellState, depth int) (*Violation, error) {
	stdin := ctx.stdinArgs || ev.stdinFed
	var parts []string
	for _, a := range args[1:] {
		if a.dyn {
			return ev.unknownEval(stdin), nil
		}
		parts = append(parts, a.text)
	}
	if len(parts) == 0 {
		return ev.unknownEval(stdin), nil
	}
	return ev.nested(strings.Join(parts, " "), stdin, st, depth+1)
}

// unknownEval is the violation for an eval whose code is missing or dynamic
// while xargs supplies its arguments: they may name a push. Without xargs
// there is no code to check, and nothing is blocked.
func (ev *evaluator) unknownEval(stdinArgs bool) *Violation {
	if !stdinArgs {
		return nil
	}
	return ev.viol(RuleForcePush, "cannot tell what eval runs, because xargs adds arguments from its input: use a simple literal command")
}

// nested runs src, a script that a wrapper runs. Under xargs its arguments come
// from stdin, so the git commands in it are treated as xargs-fed too.
func (ev *evaluator) nested(src string, stdinArgs bool, st shellState, depth int) (*Violation, error) {
	prev := ev.stdinFed
	ev.stdinFed = prev || stdinArgs
	defer func() { ev.stdinFed = prev }()
	return ev.script(src, st, depth)
}

// rm blocks a recursive delete outside the worker's worktree, and any delete,
// recursive or not, of the home directory or of agent configuration and state.
func (ev *evaluator) rm(args []decoded, ctx execCtx, st shellState) *Violation {
	recursive := false
	var paths []decoded
	end := false
	for _, a := range args[1:] {
		t := a.text
		switch {
		case end:
			paths = append(paths, a)
		case t == "--":
			end = true
		case strings.HasPrefix(t, "--"):
			if t == "--recursive" || t == "--dir" {
				recursive = true
			}
		case len(t) > 1 && t[0] == '-':
			if strings.ContainsAny(t[1:], "rRd") {
				recursive = true
			}
		default:
			paths = append(paths, a)
		}
	}
	if !recursive {
		return ev.deleteKept(paths, st, "rm")
	}
	return ev.deleteAll(paths, ctx, st, "rm -r")
}

func (ev *evaluator) rmdir(args []decoded, ctx execCtx, st shellState) *Violation {
	return ev.deleteAll(operands(args), ctx, st, "rmdir")
}

func (ev *evaluator) unlink(args []decoded, st shellState) *Violation {
	return ev.deleteKept(operands(args), st, "unlink")
}

// operands returns the arguments of a command that takes no option values:
// everything that is not an option, and everything after "--".
func operands(args []decoded) []decoded {
	var out []decoded
	end := false
	for _, a := range args[1:] {
		switch t := a.text; {
		case end:
			out = append(out, a)
		case t == "--":
			end = true
		case strings.HasPrefix(t, "-") && len(t) > 1:
		default:
			out = append(out, a)
		}
	}
	return out
}

// deleteKept blocks a delete of a single file, or a glob of files, only when
// it reaches the home directory or the agent configuration and state that
// deleteAll also protects. A single-file delete elsewhere is not checked, and
// a path that cannot be resolved, or that arrives on stdin, is let through:
// the recursive check, not this one, treats an unknown path as a risk.
func (ev *evaluator) deleteKept(paths []decoded, st shellState, verb string) *Violation {
	if !ev.env.Rules.On(RuleDeleteOutside) {
		return nil
	}
	for _, w := range paths {
		if w.text == "" {
			continue
		}
		p, glob, ok := ev.targetPath(w, st)
		if !ok {
			continue
		}
		if why := ev.env.keptReason(p); why != "" {
			shown := p
			if glob {
				shown = p + "/<glob>"
			}
			return ev.viol(RuleDeleteOutside, "%s would delete %s, which is protected: %s", verb, shown, why)
		}
	}
	return nil
}

// mv blocks moving or renaming the home directory, or anything in agent
// configuration and state, to a place outside the protected directory it
// came from: the content is gone from there, as after a delete. A move within
// that directory is allowed, and so is a move of anything else.
func (ev *evaluator) mv(args []decoded, ctx execCtx, st shellState) *Violation {
	if !ev.env.Rules.On(RuleDeleteOutside) || ctx.stdinArgs {
		return nil
	}
	var ops []decoded
	var target *decoded
	end := false
	for i := 1; i < len(args); i++ {
		a := args[i]
		t := a.text
		switch {
		case end:
			ops = append(ops, a)
		case t == "--":
			end = true
		case t == "--target-directory" || t == "--suffix":
			if i+1 < len(args) {
				if t == "--target-directory" {
					target = &args[i+1]
				}
				i++
			}
		case strings.HasPrefix(t, "--target-directory="):
			target = &decoded{word: word{text: strings.TrimPrefix(t, "--target-directory="), dyn: a.dyn, glob: a.glob}}
		case strings.HasPrefix(t, "--"):
		case len(t) > 1 && t[0] == '-':
			// A short cluster: -t and -S take the rest of the cluster, else the next word.
			if n := strings.IndexAny(t[1:], "tS"); n >= 0 {
				letter, rest := t[1+n], t[2+n:]
				switch {
				case rest != "" && letter == 't':
					target = &decoded{word: word{text: rest, dyn: a.dyn, glob: a.glob}}
				case rest == "" && i+1 < len(args):
					if letter == 't' {
						target = &args[i+1]
					}
					i++
				}
			}
		default:
			ops = append(ops, a)
		}
	}
	sources, dest := ops, target
	if dest == nil {
		if len(ops) < 2 {
			return nil
		}
		sources, dest = ops[:len(ops)-1], &ops[len(ops)-1]
	}
	for _, w := range sources {
		if w.text == "" {
			continue
		}
		p, glob, ok := ev.targetPath(w, st)
		if !ok {
			continue
		}
		root, why := ev.env.keptRoot(p)
		if why == "" {
			continue
		}
		if !glob && p == root {
			return ev.viol(RuleDeleteOutside, "mv would move %s, which is protected: %s", p, why)
		}
		dp, _, dok := ev.targetPath(*dest, st)
		if !dok {
			return ev.uncertain(RuleDeleteOutside, "where mv moves "+p)
		}
		if !withinOrEqual(dp, root) {
			return ev.viol(RuleDeleteOutside, "mv would move %s out of %s, which is protected: %s", p, root, why)
		}
	}
	return nil
}

func (ev *evaluator) deleteAll(paths []decoded, ctx execCtx, st shellState, verb string) *Violation {
	if ctx.stdinArgs {
		return ev.uncertain(RuleDeleteOutside, "which paths "+verb+" deletes")
	}
	for _, p := range paths {
		if v := ev.deletePath(p, st, verb); v != nil {
			return v
		}
	}
	return nil
}

// deletePath checks one path a command deletes.
func (ev *evaluator) deletePath(w decoded, st shellState, verb string) *Violation {
	if !ev.env.Rules.On(RuleDeleteOutside) {
		return nil
	}
	if w.text == "" && !w.dyn {
		return nil
	}
	p, glob, ok := ev.targetPath(w, st)
	if !ok {
		return ev.uncertain(RuleDeleteOutside, "which path "+verb+" deletes")
	}
	shown := p
	if glob {
		shown = p + "/<glob>"
	}
	if why := ev.env.protectedReason(p); why != "" {
		return ev.viol(RuleDeleteOutside, "%s would delete %s, which is protected: %s", verb, shown, why)
	}
	if ev.env.inZone(p) || ev.env.inTemp(p) {
		return nil
	}
	zone := ev.env.Zone
	if zone == "" {
		zone = "(unknown)"
	}
	return ev.viol(RuleDeleteOutside, "%s would delete %s, which is outside your worktree (%s) and the temp directories", verb, shown, zone)
}

// targetPath resolves a word to an absolute path. For a glob it returns the
// literal directory before the first wildcard. ok is false when the word holds
// an unresolved expansion or a relative path has no known directory.
func (ev *evaluator) targetPath(w decoded, st shellState) (p string, glob, ok bool) {
	if w.dyn {
		return "", false, false
	}
	text := w.text
	if w.glob {
		comps := strings.Split(text, "/")
		idx := -1
		for i, c := range comps {
			if strings.ContainsAny(c, "*?[") {
				idx = i
				break
			}
		}
		if idx < 0 {
			idx = len(comps)
		} else {
			for _, c := range comps[idx+1:] {
				if c == ".." {
					return "", false, false
				}
			}
			glob = true
		}
		text = strings.Join(comps[:idx], "/")
		if text == "" {
			if strings.HasPrefix(w.text, "/") {
				text = "/"
			} else {
				text = "."
			}
		}
	}
	abs, ok := absPath(text, st.dir, st.known)
	return abs, glob, ok
}

// find checks -delete and the commands -exec runs.
func (ev *evaluator) find(args []decoded, ctx execCtx, st shellState, depth int) (*Violation, error) {
	i := 1
	var starts []decoded
	for i < len(args) {
		t := args[i].text
		if t == "-H" || t == "-L" || t == "-P" || t == "-E" || t == "-X" || t == "-x" || t == "-s" || t == "-d" {
			i++
			continue
		}
		if t == "-f" && i+1 < len(args) {
			starts = append(starts, args[i+1])
			i += 2
			continue
		}
		break
	}
	for i < len(args) {
		t := args[i].text
		if (strings.HasPrefix(t, "-") && len(t) > 1) || t == "(" || t == "!" || t == ")" || t == "," {
			break
		}
		starts = append(starts, args[i])
		i++
	}
	if len(starts) == 0 {
		starts = []decoded{{word: word{text: "."}}}
	}
	expr := args[i:]
	for j := 0; j < len(expr); j++ {
		switch expr[j].text {
		case "-delete":
			for _, s := range starts {
				if v := ev.deletePath(s, st, "find -delete"); v != nil {
					return v, nil
				}
			}
		case "-exec", "-execdir", "-ok", "-okdir":
			k := j + 1
			for k < len(expr) && expr[k].text != ";" && expr[k].text != "+" {
				k++
			}
			cmd := expr[j+1 : k]
			j = k
			if len(cmd) == 0 {
				continue
			}
			for _, s := range starts {
				sub := make([]decoded, len(cmd))
				for n, a := range cmd {
					sub[n] = replacePlaceholder(a, s)
				}
				if v, err := ev.exec(sub, execCtx{}, st, depth); v != nil || err != nil {
					return v, err
				}
			}
		}
	}
	return nil, nil
}

func replacePlaceholder(a, start decoded) decoded {
	if a.text == "{}" {
		return start
	}
	if !strings.Contains(a.text, "{}") {
		return a
	}
	return decoded{word: word{
		text: strings.ReplaceAll(a.text, "{}", start.text),
		dyn:  a.dyn || start.dyn,
		glob: a.glob || start.glob,
	}}
}
