package guard

import (
	"path/filepath"
	"strings"
)

// nonReading are commands that name a path without reading its content, so a
// .env argument to them is not a read.
var nonReading = set(
	"ls", "stat", "test", "[", "[[", "touch", "rm", "rmdir", "mv", "mkdir", "chmod", "chown", "chgrp",
	"cd", "pushd", "popd", "ln", "find", "echo", "printf", "which", "type", "basename", "dirname",
	"realpath", "readlink", "file", "du", "df", "true", "false", "pwd", "export", "unset", "read",
	"tree", "xattr", "mdls", "open",
)

// gitReads are the git subcommands that print file content.
var gitReads = set("diff", "show", "log", "cat-file", "grep", "blame", "annotate", "difftool", "whatchanged", "archive")

var grepFamily = set("grep", "egrep", "fgrep", "rg", "ag", "ack", "ugrep", "zgrep")

// secrets blocks a command that reads .env, .env.* or a secrets directory.
func (ev *evaluator) secrets(name string, args []decoded, st shellState) *Violation {
	if !ev.env.Rules.On(RuleSecretRead) {
		return nil
	}
	list := args[1:]
	switch {
	case name == "git":
		var sub int
		for sub = 0; sub < len(list) && strings.HasPrefix(list[sub].text, "-"); sub++ {
			if list[sub].text == "-C" || list[sub].text == "-c" {
				sub++
			}
		}
		if sub >= len(list) || !gitReads[list[sub].text] {
			return nil
		}
		isGrep := list[sub].text == "grep"
		list = list[sub+1:]
		if isGrep {
			list = dropPattern(list)
		}
	case nonReading[name]:
		return nil
	case grepFamily[name]:
		list = dropPattern(list)
	case name == "cp":
		list = dropDestination(list)
	}
	for _, a := range list {
		if v := ev.secretArg(name, a); v != nil {
			return v
		}
	}
	return nil
}

// dropPattern removes the search pattern from a grep-style argument list: the
// value of -e/--regexp when given, else the first positional argument.
func dropPattern(list []decoded) []decoded {
	var out []decoded
	hasPattern := false
	for i := 0; i < len(list); i++ {
		t := list[i].text
		switch {
		case t == "-e" || t == "--regexp" || t == "-f" || t == "--file":
			hasPattern = true
			i++
		case strings.HasPrefix(t, "--regexp=") || strings.HasPrefix(t, "--file="):
			hasPattern = true
		case strings.HasPrefix(t, "-e") && len(t) > 2:
			hasPattern = true
		default:
			out = append(out, list[i])
		}
	}
	if hasPattern {
		return out
	}
	for i, a := range out {
		if !strings.HasPrefix(a.text, "-") {
			return append(out[:i:i], out[i+1:]...)
		}
	}
	return out
}

// dropDestination removes cp's last operand, which it writes and does not
// read: "cp .env.example .env" creates .env. Nothing is dropped with a
// -t/--target-directory option, where every operand is a source, or with
// fewer than two operands.
func dropDestination(list []decoded) []decoded {
	last, operands := -1, 0
	for i, a := range list {
		t := a.text
		if t == "--target-directory" || strings.HasPrefix(t, "--target-directory=") ||
			(len(t) > 1 && t[0] == '-' && t[1] != '-' && strings.Contains(t, "t")) {
			return list
		}
		if !strings.HasPrefix(t, "-") || t == "-" {
			last = i
			operands++
		}
	}
	if operands < 2 {
		return list
	}
	return append(list[:last:last], list[last+1:]...)
}

func (ev *evaluator) secretArg(name string, a decoded) *Violation {
	t := a.text
	if strings.HasPrefix(t, "-") {
		_, value, ok := strings.Cut(t, "=")
		if !ok {
			return nil
		}
		t = value
	}
	if t == "" {
		return nil
	}
	// git show REV:path names a file inside a revision.
	if name == "git" {
		if _, path, ok := strings.Cut(t, ":"); ok && path != "" {
			t = path
		}
	}
	if !secretPath(t, a.glob, false) {
		return nil
	}
	return ev.viol(RuleSecretRead, "%s reads %s, which holds secrets (.env, .env.*, secrets/)", name, t)
}

// checkInputs blocks a < redirection from a secret file.
func (ev *evaluator) checkInputs(inputs []decoded) *Violation {
	if !ev.env.Rules.On(RuleSecretRead) {
		return nil
	}
	for _, in := range inputs {
		if secretPath(in.text, in.glob, false) {
			return ev.viol(RuleSecretRead, "a redirection reads %s, which holds secrets (.env, .env.*, secrets/)", in.text)
		}
	}
	return nil
}

// CheckRead checks a file tool's read of path, which may be relative to cwd.
// glob says path is a pattern, as a Grep tool's glob is.
func (e *Env) CheckRead(tool, path, cwd string, glob bool) *Violation {
	if !e.Rules.On(RuleSecretRead) || path == "" {
		return nil
	}
	p := path
	if !filepath.IsAbs(p) && cwd != "" {
		p = filepath.Join(cwd, p)
	}
	if !secretPath(filepath.Clean(p), glob, glob) && !secretPath(p, glob, glob) {
		return nil
	}
	return &Violation{Rule: RuleSecretRead, Reason: tool + " reads " + path + ", which holds secrets (.env, .env.*, secrets/)"}
}

// CheckDelete checks a file tool's delete of path, which may be relative to cwd.
func (e *Env) CheckDelete(tool, path, cwd string) *Violation {
	ev := &evaluator{env: e, vars: map[string]*string{}}
	st := shellState{dir: cwd, known: cwd != ""}
	return ev.deletePath(decoded{word: word{text: path}}, st, tool)
}
