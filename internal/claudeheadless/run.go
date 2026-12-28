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
// for the plan quota in rate_limit_event, and for permission requests: Claude, started with --permission-prompt-tool
// stdio, asks the launcher before a tool that needs a person. The launcher
// allows every request (see permissions.go). A worker asks its master through
// questmaster send, so AskUserQuestion, which stdio mode would otherwise load, is
// disallowed (headlessFlags).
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
	// maxResultBytes bounds a line held to read its type and, for a result, its
	// outcome. A result carries the turn's final text, so it can be large; a
	// longer line is read through without being held.
	maxResultBytes = 1 << 20
	// headBytes is how much of a line is inspected to classify the events whose
	// type leads the line. A result does not (see classify).
	headBytes = 256
)

// The stop sequence's waits and the wait for a previous launcher; tests shorten
// them. A stopping launcher takes at most interruptGrace + drainGrace +
// closeGrace + 2*termGrace to let go of the runtime directory, which lockWait
// covers.
var (
	interruptGrace = 1500 * time.Millisecond
	// drainGrace is how long a stop waits, once the interrupt is acknowledged, for
	// the turns queued behind the interrupted one to be interrupted too.
	drainGrace = 3 * time.Second
	closeGrace = 5 * time.Second
	termGrace  = 2 * time.Second
	lockWait   = 15 * time.Second
)

// headlessFlags make Claude run without a UI, take stream-json user turns on
// stdin and write stream-json events on stdout. --verbose is required by
// stream-json output. --thinking-display summarized keeps thinking text in the
// transcript, which the Worker Log narration reads. No flag turns hooks off:
// --bare is opt-in, and hooks are how the worker is tracked.
// --permission-prompt-tool stdio makes Claude ask on stdout before a tool that
// needs a person, and it also loads AskUserQuestion, which plain -p leaves out:
// --disallowedTools AskUserQuestion keeps it from being offered, since nobody
// reads a dialog and a worker's rules send questions to its master.
var headlessFlags = []string{
	"-p",
	"--input-format", "stream-json",
	"--output-format", "stream-json",
	"--verbose",
	"--thinking", "adaptive",
	"--thinking-display", "summarized",
	"--disallowedTools", toolAskUserQuestion,
	"--permission-prompt-tool", "stdio",
}

// Options configures one launcher process.
type Options struct {
	// Binary is the resolved Claude executable.
	Binary string
	// RuntimeDir is the session's runtime directory; it holds the control
	// socket and the diagnostics log.
	RuntimeDir string
	// SessionID is the Questmaster session whose manifest records the mode, the
	// model Claude reports and the effort it was started with.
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
	// RecordFailure puts a failed turn (an expired login, a usage limit, an error
	// result) where the worker's master and the user can see it: the pane is
	// empty, so nothing else shows why a worker went quiet. nil only logs it.
	RecordFailure func(text string) error
	// ClosedMidTurn is called once, when a stop signal (the pane closing) ends the
	// launcher while a turn is running: the work in flight is lost, and the empty
	// pane shows nothing of it. nil does nothing.
	ClosedMidTurn func()
	// RecordUsage stores the plan quota Claude reports. A TUI gets it from its
	// status line, which a headless Claude does not run. nil drops it.
	RecordUsage func(state.UsageReading) error
	// RenewUsage says the last reported quota still holds. Claude reports the
	// quota only when it changes, so a finished turn without a new report is the
	// only sign that the figures are current. nil skips it.
	RenewUsage func(state.UsageReading) error

	// execTUI replaces the launcher process with the TUI, and newID picks a new
	// conversation's ID. Tests inject both.
	execTUI func(path string, argv, env []string) error
	newID   func() string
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
	// One launcher at a time owns the runtime directory. A previous launcher that
	// is still stopping its Claude (a Continue right after a close) holds the lock
	// until its cleanup is done, so it cannot delete this one's socket or PID file.
	release, err := launcher.Lock(ctx, opts.RuntimeDir, lockWait)
	if err != nil {
		return err
	}
	defer release()
	// The log is opened (and truncated) only once the lock is held: the previous
	// launcher may still be writing to it while it stops.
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

	r := &run{opts: opts, log: logFile, server: server, exit: make(chan error, 1), wake: make(chan struct{}, 1)}
	if opts.ResumeID != "" && opts.Prompt != "" {
		// A resumed conversation may already hold the prompt's words: a jump looks
		// for it only in what this launch writes.
		r.mark = markTranscript(opts.Env, opts.ResumeID)
	}
	if err := r.start(); err != nil {
		return err
	}
	childPID := r.cmd.Process.Pid
	defer launcher.RemoveChildPID(opts.RuntimeDir, childPID)

	go server.Serve(ctx, r.handle)
	if opts.Prompt != "" {
		// Off this goroutine: a Claude that never reads its stdin must not keep the
		// launcher from acting on a signal.
		go func() {
			if err := r.stdin.Send(userTurn(opts.Prompt)); err != nil {
				r.logf("send first turn: %v", err)
			}
		}()
	}

	select {
	case err := <-r.exit:
		return err
	case <-ctx.Done():
		// Say so before the interrupt ends the turn, and before the stop sequence
		// that a kill can cut short.
		if opts.ClosedMidTurn != nil && r.turnRunning() {
			opts.ClosedMidTurn()
		}
		// Closing a busy worker must stop its work: Claude finishes the turn it is
		// in when only its stdin closes, tools included.
		r.stopChild()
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
	// server is the control socket this launcher bound; a jump closes it
	// before the exec so only its own socket file is unlinked.
	server *launcher.Server

	cmd   *exec.Cmd
	stdin *launcher.Stdin
	done  chan struct{}
	// waitErr is the child's exit status, set before done closes.
	waitErr error

	mu sync.Mutex
	// sessionID is the conversation: chosen up front for a new one, then whatever
	// system/init reports. started is true once init has been seen, which Claude
	// emits when it takes its first turn and not before.
	sessionID string
	started   bool
	model     string
	// running is false once Claude reports itself idle: no turn and nothing
	// queued. Claude reports it (session_state_changed) because the launcher asks
	// for it in the child's environment; stateEvents says it ever has, and inits
	// counts the turns Claude has started. A stop uses all three to wait out the
	// turns queued behind the one it interrupts (see interruptAndDrain).
	running, stateEvents bool
	inits                int
	// wake is signalled when running or inits changes.
	wake chan struct{}
	// settled signals a finished turn or an acknowledged interrupt.
	settled chan struct{}

	switching atomic.Bool
	// stopping is set once the launcher interrupts Claude to stop it: the error
	// results that interrupt causes are not failed turns.
	stopping atomic.Bool
	// interrupted is set when such an error result arrives: the stop cut a turn
	// short, which the TUI is told to carry on (see tuiPrompt).
	interrupted atomic.Bool
	// pausing is set while a pause stops the turn in flight, and paused once one
	// has: neither's error result is a failed turn, and a paused turn is not
	// carried on. paused covers a result that arrives after the pause gave up
	// waiting, which its terminal_reason names as aborted.
	pausing, paused atomic.Bool
	// mark is the resumed conversation's transcript as it stood at launch.
	mark transcriptMark
	// usage is the quota Claude last reported; only the reader touches it.
	usage state.UsageReading
	exit  chan error
}

func (r *run) logf(format string, args ...any) {
	fmt.Fprintf(r.log, "launcher: "+format+"\n", args...)
}

func (r *run) start() error {
	args := append(append([]string{}, headlessFlags...), r.opts.Args...)
	if r.opts.ResumeID != "" {
		r.sessionID = r.opts.ResumeID
		args = append(args, "--resume", r.opts.ResumeID)
	} else {
		newID := r.opts.newID
		if newID == nil {
			newID = launcher.NewUUID
		}
		// Chosen up front, so the launcher knows it before Claude's first turn.
		r.sessionID = newID()
		args = append(args, "--session-id", r.sessionID)
	}
	cmd := exec.Command(r.opts.Binary, args...)
	// Claude reports when it is idle only when asked (see running).
	cmd.Env = append(childEnv(r.opts.Env), "CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS=1")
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
	r.cmd, r.stdin, r.done = cmd, launcher.NewStdin(stdin), make(chan struct{})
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

// exitError is what the launcher returns when Claude ends on its own: the
// launcher never closes its stdin except to stop it, so even a clean exit is a
// worker that stopped without being asked to.
func (r *run) exitError() error {
	if r.waitErr == nil {
		return errors.New("Claude exited on its own")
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

// readEvents reads Claude's stream-json output a line at a time, keeping only
// what the launcher uses: the system/init event, permission requests and the
// events that say a turn is over, in full up to a bound; and the small signals
// (the interrupt's acknowledgement, a state change).
// Every other line is drained without being held.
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
			if limit := holdLimit(kind); limit > 0 && len(held)+len(frag) <= limit {
				held = append(held, frag...)
			} else if limit > 0 {
				kind += "-oversize"
			}
			if errors.Is(err, bufio.ErrBufferFull) {
				continue
			}
			if err != nil {
				if holdLimit(kind) > 0 {
					r.dispatch(kind, held, head)
				}
				return
			}
			break
		}
		r.dispatch(kind, held, head)
	}
}

// holdLimit is how much of a line of this kind the launcher keeps to read it.
func holdLimit(kind string) int {
	switch kind {
	case kindInit:
		return maxInitBytes
	case kindRequest:
		return maxRequestBytes
	case kindResult, kindKeyed:
		return maxResultBytes
	case kindRateLimit:
		return maxRequestBytes
	}
	return 0
}

func (r *run) dispatch(kind string, line, head []byte) {
	switch kind {
	case kindInit:
		r.handleInit(line)
	case kindInit + "-oversize":
		r.logf("system/init event exceeds %d bytes; ignored", maxInitBytes)
	case kindRequest:
		r.handleRequest(line)
	case kindRequest + "-oversize":
		r.handleOversizeRequest(head)
	case kindResult, kindKeyed:
		r.handleResult(line)
	case kindResult + "-oversize":
		// Too large to read its outcome, but a result all the same.
		r.logf("result event exceeds %d bytes; its outcome was not read", maxResultBytes)
		r.turnEnded()
	case kindKeyed + "-oversize":
		r.logf("event exceeds %d bytes and is not a type-first line; ignored", maxResultBytes)
	case kindRateLimit:
		r.handleRateLimit(line)
	case kindResponse:
		r.signalSettled()
	case kindRunning, kindIdle:
		r.handleState(kind == kindRunning)
	}
}

func (r *run) signalSettled() {
	select {
	case r.settled <- struct{}{}:
	default:
	}
}

// notify wakes a stop that waits on running or inits.
func (r *run) notify() {
	select {
	case r.wake <- struct{}{}:
	default:
	}
}

// The events classify tells apart.
const (
	kindInit     = "init"
	kindRequest  = "request"
	kindResult   = "result"
	kindResponse = "response"
	kindRunning  = "running"
	kindIdle     = "idle"
	// kindRateLimit is the plan quota, which Claude sends when it first learns
	// it and again when it changes.
	kindRateLimit = "rate_limit"
	// kindKeyed is a line whose first key is not "type". Claude writes its result
	// event that way: the usage and model usage come first and "type":"result"
	// follows them, past any bounded head (byte 1170 of 1365 on a failed turn,
	// 1489 of 2146 on a successful one, in claude 2.1.334). Such a line is held
	// and its type read from the whole of it.
	kindKeyed = "keyed"
)

// classify names the event a line's head identifies. Every other event leads
// with its type, so its first bytes say what it is: system/init, a can_use_tool
// control request (Claude asking the launcher whether a tool may run), a
// control response, a state change. A line that does
// not lead with its type is a candidate for the result and is held (kindKeyed).
func classify(head []byte) string {
	if len(head) > headBytes {
		head = head[:headBytes]
	}
	const typeFirst = `{"type":"`
	if !bytes.HasPrefix(head, []byte(typeFirst)) {
		if bytes.HasPrefix(head, []byte(`{"`)) {
			return kindKeyed
		}
		return ""
	}
	switch rest := head[len(typeFirst):]; {
	case bytes.HasPrefix(rest, []byte(`system"`)):
		switch {
		case bytes.Contains(head, []byte(`"subtype":"init"`)):
			return kindInit
		case bytes.Contains(head, []byte(`"subtype":"session_state_changed"`)):
			if launcher.JSONString(head, `"state":"`) == "idle" {
				return kindIdle
			}
			return kindRunning
		}
	case bytes.HasPrefix(rest, []byte(`control_request"`)) && bytes.Contains(head, []byte(`"subtype":"can_use_tool"`)):
		return kindRequest
	case bytes.HasPrefix(rest, []byte(`result"`)):
		return kindResult
	case bytes.HasPrefix(rest, []byte(`control_response"`)):
		return kindResponse
	case bytes.HasPrefix(rest, []byte(`rate_limit_event"`)):
		return kindRateLimit
	}
	return ""
}

// rateLimitEvent is the part of Claude's rate_limit_event the launcher reads.
// The event is undocumented, so any field of it can be missing.
type rateLimitEvent struct {
	Info struct {
		Windows struct {
			FiveHour *rateLimitWindow `json:"five_hour"`
			SevenDay *rateLimitWindow `json:"seven_day"`
		} `json:"unifiedWindows"`
	} `json:"rate_limit_info"`
}

type rateLimitWindow struct {
	// Utilization is the fraction used, 0 to 1.
	Utilization *float64 `json:"utilization"`
	ResetsAt    *float64 `json:"resetsAt"`
}

func (w *rateLimitWindow) sample() *state.UsageSample {
	if w == nil || w.Utilization == nil || w.ResetsAt == nil {
		return nil
	}
	return &state.UsageSample{UsedPercent: *w.Utilization * 100, ResetsAt: int64(*w.ResetsAt)}
}

// handleRateLimit records the plan quota. It stays on the reader, which keeps
// reports in order: the store gives up on a busy lock instead of waiting.
func (r *run) handleRateLimit(line []byte) {
	if r.opts.RecordUsage == nil {
		return
	}
	var ev rateLimitEvent
	if err := json.Unmarshal(bytes.TrimSpace(line), &ev); err != nil {
		r.logf("decode rate_limit_event: %v", err)
		return
	}
	windows := ev.Info.Windows
	reading := state.UsageReading{FiveHour: windows.FiveHour.sample(), Weekly: windows.SevenDay.sample()}
	if reading.FiveHour != nil || reading.Weekly != nil {
		r.usage = reading
	}
	if err := r.opts.RecordUsage(reading); err != nil {
		r.logf("record plan usage: %v", err)
	}
}

// renewUsage repeats the last reported quota after a turn that succeeded.
func (r *run) renewUsage() {
	if r.opts.RenewUsage == nil || (r.usage.FiveHour == nil && r.usage.Weekly == nil) {
		return
	}
	if err := r.opts.RenewUsage(r.usage); err != nil {
		r.logf("renew plan usage: %v", err)
	}
}

// resultEvent is the part of Claude's result event the launcher reads.
type resultEvent struct {
	Type           string `json:"type"`
	Subtype        string `json:"subtype"`
	IsError        bool   `json:"is_error"`
	Result         string `json:"result"`
	APIErrorStatus int    `json:"api_error_status"`
	// TerminalReason is "aborted_…" for a turn an interrupt ended.
	TerminalReason string `json:"terminal_reason"`
}

// handleResult ends the turn a result closes: a stop waiting on it goes on, and
// a failed turn is recorded. A line that is not a result is ignored.
func (r *run) handleResult(line []byte) {
	var ev resultEvent
	if err := json.Unmarshal(bytes.TrimSpace(line), &ev); err != nil {
		r.logf("decode result: %v", err)
		return
	}
	if ev.Type != "result" {
		return
	}
	// The interrupt that stops the launcher's own Claude ends its turn with an
	// error result; that is no failure, but it is a turn cut short. Say so before
	// the stop waiting on this result goes on.
	if ev.IsError && r.stopping.Load() {
		r.interrupted.Store(true)
	}
	r.turnEnded()
	if !ev.IsError {
		r.renewUsage()
		return
	}
	if r.stopping.Load() || r.pausing.Load() || r.paused.Load() && strings.HasPrefix(ev.TerminalReason, "aborted") {
		return
	}
	text := failureText(ev)
	r.logf("turn failed: %s", text)
	if r.opts.RecordFailure == nil {
		return
	}
	// Off the reader: recording takes the state lock.
	go func() {
		if err := r.opts.RecordFailure(text); err != nil {
			r.logf("record the failure: %v", err)
		}
	}()
}

// turnEnded is what a finished turn does, whatever its outcome: it lets a stop
// waiting on the turn go on.
func (r *run) turnEnded() {
	r.signalSettled()
}

// maxFailureBytes bounds the failure text kept for the feed.
const maxFailureBytes = 1000

// failureText is what a failed turn says: Claude's own message (an expired login
// is "Invalid API key · Fix external API key"), else the result's subtype, with
// the HTTP status of an API error.
func failureText(ev resultEvent) string {
	text := strings.TrimSpace(ev.Result)
	if text == "" {
		text = ev.Subtype
	}
	if text == "" {
		text = "the turn ended in an error"
	}
	if len(text) > maxFailureBytes {
		text = strings.ToValidUTF8(text[:maxFailureBytes], "") + "…"
	}
	if ev.APIErrorStatus != 0 {
		text += fmt.Sprintf(" (HTTP %d)", ev.APIErrorStatus)
	}
	return text
}

// turnRunning reports whether Claude says it is running a turn or has work
// queued. A Claude that never reported its state (see running) has none to tell.
func (r *run) turnRunning() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.running
}

// handleState records what Claude says about itself: a turn or queued work
// (running), or nothing left to do (idle).
func (r *run) handleState(running bool) {
	r.mu.Lock()
	r.running, r.stateEvents = running, true
	r.mu.Unlock()
	r.notify()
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
	r.started = true
	r.model = ev.Model
	r.inits++
	r.mu.Unlock()
	r.notify()
	if !changed {
		return // init repeats every turn
	}
	r.logf("init: session %s model %q effort %q", ev.SessionID, ev.Model, effort)
	if ev.Model == "" && effort == "" {
		return
	}
	if err := launcher.RecordActual(r.opts.Store, r.opts.SessionID, "claude", ev.Model, effort); err != nil {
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

// tuiArgs are the arguments, after the session flags, that bring the
// conversation up as a TUI. A conversation Claude has taken a turn in resumes by
// ID. One it never started (a jump before the first turn, which is when init
// first appears) does not exist on disk, so --resume would fail: a new one is
// created under the ID chosen at launch, and an earlier conversation resumes. A
// first prompt, when the TUI has one to run, follows (see tuiPrompt).
func (r *run) tuiArgs() []string {
	r.mu.Lock()
	id, started := r.sessionID, r.started
	r.mu.Unlock()
	var args []string
	switch {
	case started:
		args = append(args, "--resume", id)
	case r.opts.ResumeID != "":
		args = append(args, "--resume", r.opts.ResumeID)
	default:
		args = append(args, "--session-id", id)
	}
	if prompt := r.tuiPrompt(id); prompt != "" {
		args = append(args, "--", prompt)
	}
	return args
}

// tuiPrompt is the TUI's first prompt. The conversation it resumes must not be
// left with nothing to do, in two cases:
//
//   - The launch prompt is not in the conversation. init and the interrupt can
//     both land before Claude writes the first user turn (a jump about a second
//     after a spawn), so "init was seen" does not say the transcript has the
//     assignment. The prompt is given again, and it runs.
//   - The jump cut a turn short (an error result the stop caused). The TUI is
//     told so, and to carry on and answer what was queued behind it: those
//     messages are in the conversation as interrupted turns, which a resumed
//     Claude does not act on by itself.
//
// A worker that was idle at the jump has neither, and the TUI waits.
func (r *run) tuiPrompt(id string) string {
	if r.opts.Prompt != "" && !promptRecorded(r.opts.Env, id, r.opts.Prompt, r.mark) {
		return r.opts.Prompt
	}
	if r.interrupted.Load() {
		return carryOnPrompt
	}
	return ""
}

// handle runs one control command from Questmaster.
func (r *run) handle(_ context.Context, req launcher.Request) (launcher.Response, func(), error) {
	switch req.Op {
	case launcher.OpTUI:
		return r.switchToTUI()
	case launcher.OpInterrupt:
		return r.pause(), nil, nil
	}
	return launcher.Response{}, nil, fmt.Errorf("unknown command %q", req.Op)
}

// switchToTUI stops the headless Claude and replaces this process with a TUI on
// the same conversation in the same pane (see tuiArgs). The caller holds the
// session's delivery lock, so no message is delivered meanwhile; the order of the
// steps still keeps a sender that does not take it from reaching a Claude being
// stopped: forget the child, stop it, and only then record the mode, so the
// manifest says headless for as long as a headless Claude might be running. The
// row is then seeded "starting", since Claude's exit marked it stopped and the
// TUI's own SessionStart is a moment away. A failure after the child is touched
// ends the launcher with that error, and the session is left headless for
// Continue to resume.
func (r *run) switchToTUI() (launcher.Response, func(), error) {
	path, err := exec.LookPath(r.opts.Binary)
	if err != nil {
		return launcher.Response{}, nil, fmt.Errorf("find Claude: %w", err)
	}
	r.switching.Store(true)
	r.logf("switching to TUI")
	launcher.RemoveChildPID(r.opts.RuntimeDir, r.cmd.Process.Pid)
	if err := state.MarkTUISwitching(r.opts.Store, r.opts.SessionID, time.Now()); err != nil {
		r.logf("mark the switch: %v", err)
	}
	stopped := r.stopChild()
	if !stopped {
		return r.failSwitch(errors.New("Claude did not stop"))
	}
	if err := launcher.RecordMode(r.opts.Store, r.opts.SessionID, "claude", state.ModeTUI, state.ClearTUISwitching); err != nil {
		return r.failSwitch(fmt.Errorf("record TUI mode: %w", err))
	}
	if err := state.SeedAgentStartingAt(r.opts.Store.Root(), r.opts.SessionID, "claude", time.Now()); err != nil {
		r.logf("seed the starting state: %v", err)
	}

	argv := append(append([]string{r.opts.Binary}, r.opts.Args...), r.tuiArgs()...)
	env := childEnv(r.opts.Env)
	return launcher.Response{OK: true, Mode: state.ModeTUI}, func() {
		// The reply is out. Release the socket and signal handlers, then become Claude.
		r.server.Close()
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

// failSwitch ends a switch that cannot complete: the launcher returns err, which
// the caller of the jump also gets.
func (r *run) failSwitch(err error) (launcher.Response, func(), error) {
	r.logf("switch to TUI failed: %v", err)
	_ = r.opts.Store.Update(r.opts.SessionID, state.ClearTUISwitching)
	select {
	case r.exit <- err:
	default:
	}
	return launcher.Response{}, nil, err
}

// stopChild ends Claude in order: interrupt the turn in flight and
// the turns queued behind it (interruptAndDrain), close stdin (Claude exits when
// it closes, once its turn is over: closing alone leaves a running tool
// running), then SIGTERM and SIGKILL if it lingers. The whole sequence is
// bounded. It reports whether Claude is gone.
func (r *run) stopChild() bool {
	r.interruptAndDrain()
	r.stdin.Close()
	if launcher.WaitDone(r.done, closeGrace) {
		return true
	}
	launcher.SignalGroup(r.cmd, syscall.SIGTERM)
	if launcher.WaitDone(r.done, termGrace) {
		return true
	}
	launcher.SignalGroup(r.cmd, syscall.SIGKILL)
	return launcher.WaitDone(r.done, termGrace)
}

// interruptAndDrain leaves Claude idle. An interrupt ends only the turn it
// finds: a message that was queued meanwhile (every send to a busy worker is)
// starts its own turn the moment the interrupted one ends, and would run until
// closing stdin gives way to SIGTERM, killing a tool halfway. So once the
// interrupt is acknowledged, each turn that starts is interrupted too, until
// Claude reports itself idle or drainGrace passes. A queued message is then
// part of the conversation the TUI resumes, recorded as interrupted, and
// nothing was killed. Without the idle report (a Claude that does not send
// it) only the first interrupt is waited for.
func (r *run) interruptAndDrain() {
	r.stopping.Store(true)
	r.drain()
}

// pause stops the turn in flight and leaves Claude running, idle and ready for
// the next message. It drains as a stop does: a message queued behind the turn
// would otherwise start at once, so the turn would not have stopped. Those turns
// are in the conversation as interrupted ones, which Claude reads with its next
// message.
func (r *run) pause() launcher.Response {
	r.mu.Lock()
	running, reported, turns := r.running, r.stateEvents, r.inits
	r.mu.Unlock()
	// A Claude that has reported nothing yet has a turn only if it was given one.
	if reported && !running || !reported && turns == 0 && r.opts.Prompt == "" {
		return launcher.Response{OK: true, Outcome: launcher.OutcomeIdle}
	}
	r.pausing.Store(true)
	r.paused.Store(true)
	defer r.pausing.Store(false)
	if !r.drain() {
		return launcher.Response{OK: true, Outcome: launcher.OutcomeRequested,
			Reason: "The interrupt was sent, but Claude did not report that it stopped."}
	}
	resp := launcher.Response{OK: true, Outcome: launcher.OutcomeInterrupted}
	r.mu.Lock()
	queued := r.inits > turns && reported
	r.mu.Unlock()
	if queued {
		resp.Reason = launcher.QueuedStoppedReason
	}
	return resp
}

// drain sends the interrupt and waits for Claude to be idle, interrupting each
// turn that starts meanwhile. It reports whether Claude was seen to stop: idle
// by its own report, or, from a Claude that sends none, the interrupt answered.
func (r *run) drain() bool {
	select {
	case <-r.settled: // a finished turn's signal must not end the wait early
	default:
	}
	r.mu.Lock()
	sent := r.inits
	r.mu.Unlock()
	// The write runs apart from this goroutine: a Claude that stopped reading
	// can hold the write lock, and closing stdin below is what frees it.
	r.interrupt()
	answered := false
	select {
	case <-r.settled:
		answered = true
	case <-r.done:
		return true
	case <-time.After(interruptGrace):
	}
	timer := time.NewTimer(drainGrace)
	defer timer.Stop()
	for {
		r.mu.Lock()
		running, reported, inits := r.running, r.stateEvents, r.inits
		r.mu.Unlock()
		if !reported {
			return answered
		}
		if !running {
			return true
		}
		if inits > sent { // a queued turn started: interrupt it too
			sent = inits
			r.interrupt()
		}
		select {
		case <-r.wake:
		case <-r.done:
			return true
		case <-timer.C:
			r.logf("Claude still busy %s after the interrupt", drainGrace)
			return false
		}
	}
}

// interrupt asks Claude to end the turn in flight, without waiting for the write.
func (r *run) interrupt() {
	go func() {
		if err := r.stdin.Send([]byte(interruptRequest)); err != nil {
			r.logf("send interrupt: %v", err)
		}
	}()
}
