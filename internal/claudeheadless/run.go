//go:build linux || darwin

// Package claudeheadless is the Claude launcher: it runs a worker's Claude Code
// without a terminal UI (claude -p with stream-json in and out) as a child of the
// pane's process, holds its stdin open so it keeps running, and switches the
// conversation to an interactive TUI in the same pane when a jump asks for it.
//
// The pane stays empty while headless. Claude's stderr goes to a capped log in
// the runtime directory. Everything Questmaster tracks about the worker (state,
// Worker Log, health, resume IDs) still comes from Claude's hooks, which run in
// the pane's environment. The launcher reads the event stream for the
// conversation ID, model and reasoning effort in the first system/init event,
// and for permission requests: Claude, started with --permission-prompt-tool
// stdio, asks the launcher before a tool that needs a person. The launcher
// allows every ordinary request and holds AskUserQuestion open as a question
// for the master (see questions.go).
package claudeheadless

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
)

const (
	// LogName is the launcher's diagnostics file in the runtime directory.
	LogName      = "claude-headless.log"
	maxLogBytes  = 1 << 20
	readBuffer   = 64 << 10
	maxInitBytes = 1 << 20
	// maxRequestBytes bounds a permission request held in memory; a larger one
	// is allowed (or, for a question, refused) without being read.
	maxRequestBytes = 256 << 10
	// headBytes is how much of a line is inspected to classify its event.
	headBytes = 256
)

// The stop sequence's waits; tests shorten them.
var (
	interruptGrace = 1500 * time.Millisecond
	closeGrace     = 5 * time.Second
	termGrace      = 2 * time.Second
)

// headlessFlags make Claude run without a UI, take stream-json user turns on
// stdin and write stream-json events on stdout. --verbose is required by
// stream-json output. --thinking-display summarized keeps thinking text in the
// transcript, which the Worker Log narration reads. No flag turns hooks off:
// --bare is opt-in, and hooks are how the worker is tracked.
// --permission-prompt-tool stdio makes Claude ask on stdout before a tool that
// needs a person, and load AskUserQuestion, which plain -p leaves out.
var headlessFlags = []string{
	"-p",
	"--input-format", "stream-json",
	"--output-format", "stream-json",
	"--verbose",
	"--thinking", "adaptive",
	"--thinking-display", "summarized",
	"--permission-prompt-tool", "stdio",
}

// Options configures one launcher process.
type Options struct {
	// Binary is the resolved Claude executable.
	Binary string
	// RuntimeDir is the session's runtime directory; it holds the control
	// socket and the diagnostics log.
	RuntimeDir string
	// SessionID is the Questmaster session whose manifest records the mode and
	// the model and effort Claude reports.
	SessionID string
	// Store is the manifest store for SessionID.
	Store *state.Store
	// ResumeID is the Claude conversation to resume, empty for a new one.
	ResumeID string
	// Prompt is the first user turn, sent once Claude is up.
	Prompt string
	// Args are the session flags shared by the headless and TUI launches
	// (permission mode, settings, model, effort, system prompt, name).
	Args []string
	// Env is the child environment; nil means the launcher's own.
	Env []string
	// Report sends text to the worker's master as a report. The launcher uses it
	// to pass on a question; nil only logs the question.
	Report func(ctx context.Context, text string) error

	// execTUI replaces the launcher process with the TUI. Tests inject it.
	execTUI func(path string, argv, env []string) error
}

// Run supervises one headless Claude until it exits, the launcher is signalled,
// or a jump replaces the launcher with a TUI (Run does not return then).
func Run(ctx context.Context, opts Options) error {
	if opts.Binary == "" || opts.RuntimeDir == "" || opts.SessionID == "" || opts.Store == nil {
		return errors.New("headless Claude requires a binary, a runtime directory and a session")
	}
	if opts.execTUI == nil {
		opts.execTUI = syscall.Exec
	}
	logFile, err := launcher.OpenLog(opts.RuntimeDir, LogName, maxLogBytes)
	if err != nil {
		return fmt.Errorf("open launcher log: %w", err)
	}
	defer logFile.Close()
	server, err := launcher.Listen(opts.RuntimeDir)
	if err != nil {
		return err
	}
	defer server.Close()

	ctx, stop := signal.NotifyContext(ctx, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()

	r := &run{opts: opts, log: logFile, exit: make(chan error, 1)}
	r.sessionID = opts.ResumeID
	if err := r.start(); err != nil {
		return err
	}
	defer launcher.RemoveChildPID(opts.RuntimeDir)

	go server.Serve(ctx, r.handle)
	if opts.Prompt != "" {
		if err := r.send(userTurn(opts.Prompt)); err != nil {
			r.logf("send first turn: %v", err)
		}
	}

	select {
	case err := <-r.exit:
		return err
	case <-ctx.Done():
		r.stopChild(false)
		return nil
	case <-r.done:
		if r.switching.Load() {
			// The control handler owns the shutdown; only a failed exec returns.
			return <-r.exit
		}
		return r.exitError()
	}
}

type run struct {
	opts Options
	log  *launcher.Log

	cmd   *exec.Cmd
	stdin io.WriteCloser
	done  chan struct{}
	// waitErr is the child's exit status, set before done closes.
	waitErr error

	writeMu   sync.Mutex
	closeOnce sync.Once

	mu        sync.Mutex
	sessionID string
	model     string
	// questions are the open AskUserQuestion requests, oldest first; the head
	// has been reported to the master and takes the next answer.
	questions []*question
	// settled signals a finished turn or an acknowledged interrupt.
	settled chan struct{}

	switching atomic.Bool
	exit      chan error
}

func (r *run) logf(format string, args ...any) {
	fmt.Fprintf(r.log, "launcher: "+format+"\n", args...)
}

func (r *run) start() error {
	args := append(append([]string{}, headlessFlags...), r.opts.Args...)
	if r.opts.ResumeID != "" {
		args = append(args, "--resume", r.opts.ResumeID)
	}
	cmd := exec.Command(r.opts.Binary, args...)
	cmd.Env = childEnv(r.opts.Env)
	// Claude gets its own process group so a stray terminal signal reaches the
	// launcher, which stops Claude in order, instead of both at once.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Stderr = r.log
	cmd.WaitDelay = 2 * time.Second
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	// An *os.File stdout is handed to the child directly, so Wait never closes
	// it under the reader.
	stdout, stdoutWriter, err := os.Pipe()
	if err != nil {
		return err
	}
	cmd.Stdout = stdoutWriter
	err = cmd.Start()
	stdoutWriter.Close()
	if err != nil {
		stdout.Close()
		return fmt.Errorf("start Claude: %w", err)
	}
	r.cmd, r.stdin, r.done = cmd, stdin, make(chan struct{})
	r.settled = make(chan struct{}, 1)
	if err := launcher.WriteChildPID(r.opts.RuntimeDir, cmd.Process.Pid); err != nil {
		r.logf("record child pid: %v", err)
	}
	r.logf("started claude pid %d", cmd.Process.Pid)
	events := make(chan struct{})
	go func() {
		defer close(events)
		defer stdout.Close()
		r.readEvents(stdout)
	}()
	go func() {
		r.waitErr = cmd.Wait()
		// Let the reader drain what Claude wrote last; a descendant that kept
		// the pipe open must not hold the launcher.
		select {
		case <-events:
		case <-time.After(time.Second):
			stdout.Close()
		}
		close(r.done)
	}()
	return nil
}

// childEnv drops the variables that would start Claude nested or minimal: a
// bare Claude skips the hooks the worker is tracked by.
func childEnv(env []string) []string {
	if env == nil {
		env = os.Environ()
	}
	out := make([]string, 0, len(env))
	for _, kv := range env {
		if strings.HasPrefix(kv, "CLAUDECODE=") || strings.HasPrefix(kv, "CLAUDE_CODE_SIMPLE=") {
			continue
		}
		out = append(out, kv)
	}
	return out
}

func (r *run) exitError() error {
	if r.waitErr == nil {
		return nil
	}
	tail := strings.TrimSpace(r.log.Tail())
	if tail != "" {
		return fmt.Errorf("Claude exited: %v\n%s", r.waitErr, tail)
	}
	return fmt.Errorf("Claude exited: %w", r.waitErr)
}

// userTurn encodes one user message for Claude's stream-json input.
func userTurn(text string) []byte {
	msg := struct {
		Type    string `json:"type"`
		Message struct {
			Role    string `json:"role"`
			Content string `json:"content"`
		} `json:"message"`
	}{Type: "user"}
	msg.Message.Role, msg.Message.Content = "user", text
	data, _ := json.Marshal(msg)
	return append(data, '\n')
}

const interruptRequest = `{"type":"control_request","request_id":"qm-interrupt","request":{"subtype":"interrupt"}}` + "\n"

func (r *run) send(line []byte) error {
	r.writeMu.Lock()
	defer r.writeMu.Unlock()
	_, err := r.stdin.Write(line)
	return err
}

func (r *run) closeStdin() {
	r.closeOnce.Do(func() {
		r.writeMu.Lock()
		defer r.writeMu.Unlock()
		_ = r.stdin.Close()
	})
}

// readEvents reads Claude's stream-json output a line at a time, keeping only
// what the launcher uses: the system/init event and permission requests, in full
// up to a bound; a signal when a turn ends (a result event) or the interrupt is
// acknowledged (a control_response); and the cancellation of a request. Every
// other line is drained without being held.
func (r *run) readEvents(out io.Reader) {
	br := bufio.NewReaderSize(out, readBuffer)
	var held, head []byte
	for {
		held, head = held[:0], head[:0]
		kind := ""
		for first := true; ; first = false {
			frag, err := br.ReadSlice('\n')
			if first {
				kind = classify(frag)
				head = append(head, frag[:min(len(frag), headBytes)]...)
			}
			limit := 0
			switch kind {
			case "init":
				limit = maxInitBytes
			case "request":
				limit = maxRequestBytes
			}
			if limit > 0 && len(held)+len(frag) <= limit {
				held = append(held, frag...)
			} else if limit > 0 {
				kind += "-oversize"
			}
			if errors.Is(err, bufio.ErrBufferFull) {
				continue
			}
			if err != nil {
				if kind == "init" || kind == "request" {
					r.dispatch(kind, held, head)
				}
				return
			}
			break
		}
		r.dispatch(kind, held, head)
	}
}

func (r *run) dispatch(kind string, line, head []byte) {
	switch kind {
	case "init":
		r.handleInit(line)
	case "init-oversize":
		r.logf("system/init event exceeds %d bytes; ignored", maxInitBytes)
	case "request":
		r.handleRequest(line)
	case "request-oversize":
		r.handleOversizeRequest(head)
	case "cancel":
		r.handleCancel(head)
	case "result":
		r.dropQuestions("the turn ended")
		r.signalSettled()
	case "response":
		r.signalSettled()
	}
}

func (r *run) signalSettled() {
	select {
	case r.settled <- struct{}{}:
	default:
	}
}

// classify names the event a line's head identifies. A can_use_tool control
// request is Claude asking the launcher whether a tool may run.
func classify(head []byte) string {
	if len(head) > headBytes {
		head = head[:headBytes]
	}
	switch {
	case bytes.Contains(head, []byte(`"type":"system"`)) && bytes.Contains(head, []byte(`"subtype":"init"`)):
		return "init"
	case bytes.Contains(head, []byte(`"type":"control_request"`)) && bytes.Contains(head, []byte(`"subtype":"can_use_tool"`)):
		return "request"
	case bytes.Contains(head, []byte(`"type":"control_cancel_request"`)):
		return "cancel"
	case bytes.Contains(head, []byte(`"type":"result"`)):
		return "result"
	case bytes.Contains(head, []byte(`"type":"control_response"`)):
		return "response"
	}
	return ""
}

type initEvent struct {
	SessionID       string `json:"session_id"`
	Model           string `json:"model"`
	Effort          string `json:"effort"`
	ReasoningEffort string `json:"reasoning_effort"`
}

func (r *run) handleInit(line []byte) {
	var ev initEvent
	if err := json.Unmarshal(bytes.TrimSpace(line), &ev); err != nil {
		r.logf("decode system/init: %v", err)
		return
	}
	// Claude's init event reports the model but no reasoning effort (2.1.334),
	// so the effort it was started with is the one on its command line.
	effort := ev.Effort
	if effort == "" {
		effort = ev.ReasoningEffort
	}
	if effort == "" {
		effort = flagValue(r.opts.Args, "--effort")
	}
	r.mu.Lock()
	id := state.SanitizeResumeID(ev.SessionID)
	changed := (id != "" && id != r.sessionID) || ev.Model != r.model
	if id != "" {
		r.sessionID = id
	}
	r.model = ev.Model
	r.mu.Unlock()
	if !changed {
		return // init repeats every turn
	}
	r.logf("init: session %s model %q effort %q", ev.SessionID, ev.Model, effort)
	if ev.Model == "" && effort == "" {
		return
	}
	if err := recordActual(r.opts.Store, r.opts.SessionID, ev.Model, effort); err != nil {
		r.logf("record model and effort: %v", err)
	}
}

// flagValue returns the value after the last occurrence of flag in args.
func flagValue(args []string, flag string) string {
	value := ""
	for i := 0; i+1 < len(args); i++ {
		if args[i] == flag {
			value = args[i+1]
		}
	}
	return value
}

func (r *run) conversationID() string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.sessionID
}

// handle runs one control command from Questmaster.
func (r *run) handle(_ context.Context, req launcher.Request) (launcher.Response, func(), error) {
	switch req.Op {
	case launcher.OpTUI:
		return r.switchToTUI()
	case launcher.OpAnswer:
		return r.answer(req.Text)
	}
	return launcher.Response{}, nil, fmt.Errorf("unknown command %q", req.Op)
}

// switchToTUI stops the headless Claude and replaces this process with
// claude --resume in the same pane. The conversation survives: the interrupt
// ends the turn in flight and the transcript is on disk. Nothing before the
// manifest write can leave the session half switched; after it the switch
// completes or the pane dies and Continue resumes as a TUI.
func (r *run) switchToTUI() (launcher.Response, func(), error) {
	path, err := exec.LookPath(r.opts.Binary)
	if err != nil {
		return launcher.Response{}, nil, fmt.Errorf("find Claude: %w", err)
	}
	if err := recordMode(r.opts.Store, r.opts.SessionID, state.ModeTUI); err != nil {
		return launcher.Response{}, nil, fmt.Errorf("record TUI mode: %w", err)
	}
	r.switching.Store(true)
	r.logf("switching to TUI")
	r.stopChild(true)
	launcher.RemoveChildPID(r.opts.RuntimeDir)

	id := r.conversationID()
	argv := append([]string{r.opts.Binary}, r.opts.Args...)
	if id != "" {
		argv = append(argv, "--resume", id)
	}
	env := childEnv(r.opts.Env)
	return launcher.Response{OK: true, Mode: state.ModeTUI}, func() {
		// The reply is out. Release the socket and signal handlers, then become Claude.
		_ = os.Remove(socketPath(r.opts.RuntimeDir))
		signal.Reset(os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
		r.log.Close()
		// syscall.Exec returns only on failure; an injected stand-in returns nil.
		err := r.opts.execTUI(path, argv, env)
		if err != nil {
			err = fmt.Errorf("start Claude TUI: %w", err)
		}
		r.exit <- err
	}, nil
}

// stopChild ends Claude in order: optionally interrupt the turn in flight,
// close stdin (Claude exits when it closes), then SIGTERM and SIGKILL if it
// lingers. The whole sequence is bounded.
func (r *run) stopChild(interrupt bool) {
	if interrupt {
		select {
		case <-r.settled: // a finished turn's signal must not end the wait early
		default:
		}
		if err := r.send([]byte(interruptRequest)); err == nil {
			select {
			case <-r.settled:
			case <-r.done:
			case <-time.After(interruptGrace):
			}
		}
	}
	r.closeStdin()
	if r.waitDone(closeGrace) {
		return
	}
	r.signalChild(syscall.SIGTERM)
	if r.waitDone(termGrace) {
		return
	}
	r.signalChild(syscall.SIGKILL)
	r.waitDone(termGrace)
}

func (r *run) waitDone(d time.Duration) bool {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-r.done:
		return true
	case <-timer.C:
		return false
	}
}

func (r *run) signalChild(sig syscall.Signal) {
	if r.cmd.Process != nil {
		_ = syscall.Kill(-r.cmd.Process.Pid, sig)
	}
}

func socketPath(dir string) string {
	path, _ := launcher.SocketPath(dir)
	return path
}

// recordActual stores what Claude reported at start, only when it changed.
func recordActual(store *state.Store, sessionID, model, effort string) error {
	current, err := store.Read(sessionID)
	if err != nil {
		return err
	}
	if m, e := current.ActualAgentRuntime(); m == model && e == effort {
		return nil
	}
	return store.Update(sessionID, func(m *state.Manifest) {
		for i := range m.Agents {
			if m.Agents[i].Role == "agent" && m.Agents[i].Name == "claude" {
				m.Agents[i].ActualModel, m.Agents[i].ActualReasoningEffort = model, effort
			}
		}
	})
}

// recordMode stores the worker's mode; a TUI stays a TUI.
func recordMode(store *state.Store, sessionID, mode string) error {
	return store.Update(sessionID, func(m *state.Manifest) {
		for i := range m.Agents {
			if m.Agents[i].Role == "agent" && m.Agents[i].Name == "claude" {
				m.Agents[i].Mode = mode
			}
		}
	})
}
