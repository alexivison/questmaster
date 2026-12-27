package cmd

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/pendingprompt"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

// `questmaster hook claude prompt` is Claude's PermissionRequest hook for a
// master. It runs while the terminal dialog is open: it publishes the prompt,
// waits, and either prints the app's answer or, when the dialog closes some
// other way, prints nothing. It never fails: exit code 2 would deny the call.

const (
	// maxPromptInput bounds the payload read. Content over
	// pendingprompt.MaxContentBytes is published as terminal-only.
	maxPromptInput = 4 << 20
	// promptWait ends the wait before the installed hook's own timeout.
	promptWait = 24*time.Hour - time.Minute
	promptPoll = 200 * time.Millisecond
)

type promptHook struct {
	store hookManifestStore
	root  string
	// harness returns the process running this hook and whether it is in the
	// foreground of its terminal, as the one showing a dialog is.
	harness func(ctx context.Context) (pid int, foreground bool, err error)
	// closed watches for the dialog closing without a hook event.
	closed   func(pid int, conversation string, since time.Time) func() bool
	poll     time.Duration
	logError func(sessionID, text string) error
}

func newPromptHook() promptHook {
	root := state.StateRoot()
	return promptHook{
		store:    state.OpenStore(root),
		root:     root,
		harness:  harnessProcess,
		closed:   claudeDialogClosed,
		poll:     promptPoll,
		logError: state.AppendHookError,
	}
}

// executePromptHook runs `hook <agent> prompt`, and reports false for any other
// invocation. It reads its input whole and writes to stdout, unlike the state
// hooks.
func executePromptHook(args []string, in io.Reader, out, stderr io.Writer) bool {
	session, positionals, ok := parseHookArgs(args)
	if !ok || len(positionals) != 2 || positionals[0] != "claude" || positionals[1] != "prompt" {
		return false
	}
	if session == "" {
		session = state.SessionIDFromEnv()
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
	defer stop()
	ctx, cancel := context.WithTimeout(ctx, promptWait)
	defer cancel()
	newPromptHook().run(ctx, session, in, out, stderr)
	return true
}

func (p promptHook) run(ctx context.Context, sessionID string, in io.Reader, out, stderr io.Writer) {
	if !state.IsValidSessionID(sessionID) {
		return
	}
	logf := func(format string, args ...any) {
		text := fmt.Sprintf(format, args...)
		fmt.Fprintf(stderr, "questmaster hook claude prompt: %s\n", text)
		_ = p.logError(sessionID, "claude/prompt "+text)
	}
	defer func() {
		if v := recover(); v != nil {
			logf("panic: %v", v)
		}
	}()
	if !p.masterHook(sessionID) {
		return
	}
	payload, err := io.ReadAll(io.LimitReader(in, maxPromptInput+1))
	if err != nil {
		logf("read stdin: %v", err)
		return
	}
	if len(payload) > maxPromptInput {
		logf("input is over %d bytes; answer in the terminal", maxPromptInput)
		return
	}
	request, err := pendingprompt.ParseClaude(payload)
	if err != nil {
		logf("%v", err)
		return
	}
	prompt, ok := request.Prompt()
	if !ok {
		return
	}
	start := time.Now()
	pid, foreground, err := p.harness(ctx)
	if err != nil {
		logf("find claude: %v", err)
		return
	}
	// A claude run by the master's own tools has no dialog to stand in for.
	if !foreground {
		return
	}
	match := request.Match()
	held, err := pendingprompt.Publish(p.root, sessionID, prompt, match)
	if err != nil {
		logf("%v", err)
		return
	}
	defer held.Close()
	answer, ok := held.Wait(ctx, p.poll, p.closed(pid, match.Conversation, start))
	if !ok {
		return
	}
	output, err := request.Output(answer)
	if err != nil {
		logf("%v", err)
		return
	}
	if _, err := out.Write(append(output, '\n')); err != nil {
		logf("write answer: %v", err)
		return
	}
	held.Delivered()
}

// masterHook reports whether this hook belongs to a master's own Claude. Every
// other session's returns at once with no decision.
func (p promptHook) masterHook(sessionID string) bool {
	m, err := p.store.Read(sessionID)
	if err != nil || m.AgentSessionType() != "master" || !manifestTracksAgent(m, "claude") || m.AgentMode() == state.ModeHeadless {
		return false
	}
	if m.AgentLaunchID != "" && m.AgentLaunchID != os.Getenv(state.AgentLaunchEnv) {
		return false
	}
	origin := os.Getenv("QUESTMASTER_TMUX_SERVER")
	return tmux.ValidateNamedLabel(origin) == nil && origin == string(m.TmuxServer)
}

func claudeDialogClosed(pid int, conversation string, since time.Time) func() bool {
	configDir := os.Getenv("CLAUDE_CONFIG_DIR")
	if configDir == "" {
		configDir = filepath.Join(os.Getenv("HOME"), ".claude")
	}
	record := pendingprompt.ClaudeClosed(configDir, pid, conversation, since)
	return func() bool {
		// A killed Claude does not stop its hook.
		return errors.Is(syscall.Kill(pid, 0), syscall.ESRCH) || record()
	}
}

type processInfo struct {
	ppid, pgid, tpgid int
	tty, command      string
}

func harnessProcess(ctx context.Context) (int, bool, error) {
	return findHarness(os.Getppid(), func(pid int) (processInfo, error) {
		out, err := exec.CommandContext(ctx, "ps", "-o", "ppid=,pgid=,tpgid=,tty=,comm=", "-p", strconv.Itoa(pid)).Output()
		if err != nil {
			return processInfo{}, fmt.Errorf("ps %d: %w", pid, err)
		}
		return parseProcessInfo(string(out))
	})
}

func parseProcessInfo(line string) (processInfo, error) {
	fields := strings.Fields(line)
	if len(fields) < 5 {
		return processInfo{}, fmt.Errorf("unexpected ps output %q", line)
	}
	var numbers [3]int
	for i := range numbers {
		n, err := strconv.Atoi(fields[i])
		if err != nil {
			return processInfo{}, fmt.Errorf("unexpected ps output %q", line)
		}
		numbers[i] = n
	}
	command := filepath.Base(strings.TrimPrefix(strings.Join(fields[4:], " "), "-"))
	return processInfo{ppid: numbers[0], pgid: numbers[1], tpgid: numbers[2], tty: fields[3], command: command}, nil
}

// findHarness walks up from pid past the shells a hook command runs in.
func findHarness(pid int, lookup func(int) (processInfo, error)) (int, bool, error) {
	for range 4 {
		info, err := lookup(pid)
		if err != nil {
			return 0, false, err
		}
		switch info.command {
		case "sh", "bash", "zsh", "dash":
			pid = info.ppid
			continue
		}
		onTerminal := info.tty != "?" && info.tty != "??"
		return pid, onTerminal && info.pgid == info.tpgid, nil
	}
	return 0, false, fmt.Errorf("no harness process above pid %d", pid)
}

// endClaudePrompts ends the prompts a state hook event of the master's own
// agent shows are closed.
func (r *HookRunner) endClaudePrompts(sessionID, action string, payload claudePayload, stderr io.Writer) {
	if r.EndPrompts == nil {
		return
	}
	event := pendingprompt.ClaudeEvent{Action: action, Conversation: payload.SessionID, Turn: payload.PromptID, Tool: payload.ToolName}
	switch action {
	case "tool_end":
		event.ToolInput, _ = json.Marshal(payload.ToolInput)
	case "working":
		event.Busy = agentBusy(r, sessionID)
	}
	ends := pendingprompt.ClaudeEnded(event)
	if ends == nil {
		return
	}
	if err := r.EndPrompts(sessionID, ends); err != nil {
		fmt.Fprintf(stderr, "questmaster hook claude: end prompts: %v\n", err)
	}
}

// agentBusy reports whether the agent is mid-turn, at work or waiting on the
// user.
func agentBusy(r *HookRunner, sessionID string) bool {
	if r.LoadState == nil {
		return false
	}
	ss, err := r.LoadState(sessionID)
	if err != nil || ss == nil {
		return false
	}
	paneState := ss.Panes["agent"].State
	return paneState == "working" || paneState == "blocked"
}
