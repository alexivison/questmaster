//go:build linux || darwin

package message

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"time"
)

// worktreeTimeout bounds the git call behind a report's worktree line. The line is a
// courtesy to the master: a slow or hung repository costs the report this long, not more.
const worktreeTimeout = 2 * time.Second

// gitStatusFunc returns `git status --porcelain=v2 --branch` for the checkout at cwd.
type gitStatusFunc func(ctx context.Context, cwd string) (string, error)

// gitStatus runs git read-only (no index lock, no pager) and ignores the repository
// variables a worker's shell may export, so the answer is about cwd's own checkout.
func gitStatus(ctx context.Context, cwd string) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, worktreeTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "git", "-C", cwd, "--no-optional-locks", "status", "--porcelain=v2", "--branch")
	cmd.Env = gitEnv()
	cmd.WaitDelay = 200 * time.Millisecond
	var out bytes.Buffer
	cmd.Stdout = &out
	if err := cmd.Run(); err != nil {
		return "", err
	}
	return out.String(), nil
}

// gitEnv is the process environment without the variables that point git at another repository.
func gitEnv() []string {
	var env []string
	for _, kv := range os.Environ() {
		name, _, _ := strings.Cut(kv, "=")
		switch name {
		case "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_PREFIX":
			continue
		}
		env = append(env, kv)
	}
	return append(env, "GIT_TERMINAL_PROMPT=0")
}

// worktreeTag is the line the master reads under a worker's report: the checkout the
// worker reports from, as git sees it when the report is sent, for example
// `[worktree: feat @ 1a2b3c4, clean, pushed]`. It is empty when cwd is not a checkout, has no
// commit yet, or git fails or runs out of time: the report goes without it.
func worktreeTag(ctx context.Context, cwd string, run gitStatusFunc) string {
	if cwd == "" {
		return ""
	}
	out, err := run(ctx, cwd)
	if err != nil {
		return ""
	}
	return formatWorktree(out)
}

// formatWorktree renders the headers and entries of `git status --porcelain=v2 --branch`.
func formatWorktree(status string) string {
	var oid, head, upstream string
	var ahead int
	var files int
	for _, line := range strings.Split(status, "\n") {
		switch {
		case strings.HasPrefix(line, "# branch.oid "):
			oid = strings.TrimPrefix(line, "# branch.oid ")
		case strings.HasPrefix(line, "# branch.head "):
			head = strings.TrimPrefix(line, "# branch.head ")
		case strings.HasPrefix(line, "# branch.upstream "):
			upstream = strings.TrimPrefix(line, "# branch.upstream ")
		case strings.HasPrefix(line, "# branch.ab "):
			var behind int
			if _, err := fmt.Sscanf(strings.TrimPrefix(line, "# branch.ab "), "+%d -%d", &ahead, &behind); err != nil {
				ahead = 0
			}
		case line != "" && !strings.HasPrefix(line, "#"):
			files++
		}
	}
	if oid == "" || oid == "(initial)" || head == "" {
		return ""
	}
	if head == "(detached)" {
		head = "detached"
	}
	short := oid
	if len(short) > 7 {
		short = short[:7]
	}
	tree := "clean"
	if files > 0 {
		tree = plural(files, "uncommitted file", "uncommitted files")
	}
	pushed := "no upstream"
	switch {
	case upstream == "":
	case ahead > 0:
		pushed = plural(ahead, "commit not pushed", "commits not pushed")
	default:
		pushed = "pushed"
	}
	return fmt.Sprintf("[worktree: %s @ %s, %s, %s]", cleanLine(head), short, tree, pushed)
}

func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return fmt.Sprintf("%d %s", n, many)
}

// cleanLine turns tabs into spaces and drops other control characters so a value read from git cannot break the one-line tag.
func cleanLine(s string) string {
	return strings.Map(func(r rune) rune {
		if r == '\t' {
			return ' '
		}
		if r < 0x20 || r == 0x7f {
			return -1
		}
		return r
	}, s)
}
