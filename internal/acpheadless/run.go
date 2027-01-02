//go:build linux || darwin

// Package acpheadless is the launcher for any Agent Client Protocol agent: it
// runs a worker's agent without a terminal UI, as a child of the pane's
// process, and is its only client (see internal/acp). The pane stays empty and
// the agent's stderr goes to a capped log in the runtime directory. What differs
// between agents is their acp.Profile.
//
// The launcher is also the worker's inbox: messages arrive on the control
// socket, and each is sent at once as a session/prompt. A prompt sent while a
// turn runs is folded into that turn, and the agent may answer the earlier one
// early, so a turn ends only when no prompt is left unanswered (turn.go).
//
// Everything Questmaster tracks about the worker comes from the protocol's
// events, handed to Emit in the Pi actions the hooks already read, so no part of
// Questmaster learns a new event. Permission requests are allowed once: refusals
// are the guard's, and a rejection would end the whole turn. The agent's
// questions are held for the master (questions.go).
package acpheadless

import (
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
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/acp"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
)

const (
	// LogName is the launcher's diagnostics file in the runtime directory.
	LogName     = "acp-headless.log"
	maxLogBytes = 1 << 20
	// maxQueuedMessages and maxQueuedBytes bound the messages that wait to be
	// sent, which they do only while the agent starts or stops reading.
	maxQueuedMessages = 64
	maxQueuedBytes    = 4 << 20
	// maxBufferedEvents bounds the events that wait to be recorded.
	maxBufferedEvents = 256
)

// The waits of the launcher; tests shorten them.
var (
	// startGrace bounds each request that sets the session up.
	startGrace = 2 * time.Minute
	// cancelGrace bounds the wait for a cancelled turn to end.
	cancelGrace = 3 * time.Second
	// closeGrace is how long the agent gets to exit after its stdin closes. It
	// ends the commands it is running; a killed agent would orphan them.
	closeGrace = 5 * time.Second
	// termGrace is how long it gets after SIGTERM before SIGKILL.
	termGrace = 3 * time.Second
	// writeGrace bounds the write of a reply: the agent may have stopped reading.
	writeGrace = 5 * time.Second
	// flushGrace bounds the wait for the last events to be recorded.
	flushGrace = 5 * time.Second
	// lockWait is how long a launch waits for a previous launcher to let go of
	// the runtime directory. It covers a whole stop.
	lockWait = 20 * time.Second
)

// Options configures one launcher process.
type Options struct {
	// Agent is the harness name the manifest records, and ResumeKey where a
	// session's conversation ID is also kept.
	Agent, ResumeKey string
	// DisplayName names the agent in messages.
	DisplayName string
	Profile     *acp.Profile
	// Binary is the resolved agent executable.
	Binary string
	// RuntimeDir holds the control socket and the diagnostics log.
	RuntimeDir string
	// Home is the session's private directory for the agent's configuration and
	// conversations. It outlives the runtime directory, so a Continue resumes.
	Home      string
	SessionID string
	Store     *state.Store
	// Questmaster is the binary the agent's hooks call.
	Questmaster string
	// ResumeID is the conversation to resume, empty for a new one.
	ResumeID string
	// Prompt is the first user turn.
	Prompt string
	// SystemPrompt is appended to the agent's own.
	SystemPrompt string
	// Model and ReasoningEffort are the launch's choices, empty for the agent's.
	Model, ReasoningEffort string
	// Env is the child environment; nil means the launcher's own.
	Env []string
	// Report sends text to the worker's master as a report.
	Report func(ctx context.Context, text string) error
	// Emit records one activity event: a Pi hook action and its payload. Calls
	// are made one at a time, in order.
	Emit func(action string, payload []byte)
	// ClosedMidTurn is called once, when a stop signal ends the launcher while a
	// turn is running.
	ClosedMidTurn func()
}

// Run supervises one headless agent until it exits or the launcher is signalled.
func Run(ctx context.Context, opts Options) error {
	if opts.Profile == nil || opts.Agent == "" || opts.Binary == "" || opts.RuntimeDir == "" || opts.Home == "" || opts.SessionID == "" || opts.Store == nil {
		return errors.New("a headless ACP agent requires a profile, a binary, a runtime directory, a home and a session")
	}
	// One launcher at a time owns the runtime directory.
	release, err := launcher.Lock(ctx, opts.RuntimeDir, lockWait)
	if err != nil {
		return err
	}
	defer release()
	logFile, err := launcher.OpenLog(opts.RuntimeDir, LogName, maxLogBytes)
	if err != nil {
		return fmt.Errorf("open launcher log: %w", err)
	}
	defer logFile.Close()

	if err := os.MkdirAll(opts.Home, 0o700); err != nil {
		return fmt.Errorf("create the agent's private directory: %w", err)
	}
	if opts.Profile.Prepare != nil {
		if err := opts.Profile.Prepare(acp.Launch{
			Home: opts.Home, SessionID: opts.SessionID, StateRoot: opts.Store.Root(), Questmaster: opts.Questmaster,
		}); err != nil {
			return err
		}
	}
	server, err := launcher.Listen(opts.RuntimeDir)
	if err != nil {
		return err
	}
	defer server.Close()

	ctx, stop := signal.NotifyContext(ctx, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()

	r := newRun(opts, logFile)
	defer r.held.Clear()
	if err := r.start(); err != nil {
		return err
	}
	if opts.Prompt != "" {
		r.enqueue(opts.Prompt) // first, before any message the socket takes
	}
	serveCtx, stopServing := context.WithCancel(ctx)
	var background sync.WaitGroup
	defer background.Wait()
	defer stopServing()
	go server.Serve(serveCtx, r.handle)
	background.Add(2)
	go func() {
		defer background.Done()
		if err := r.begin(); err != nil {
			r.failed <- err
		}
	}()
	go func() {
		defer background.Done()
		r.sendLoop()
	}()

	select {
	case <-ctx.Done():
		if opts.ClosedMidTurn != nil && r.busy() {
			opts.ClosedMidTurn()
		}
		r.stopChild()
		r.emit("session_shutdown", nil)
		r.flush()
		return nil
	case err := <-r.failed:
		// A child that exited explains more than the request it failed.
		if !launcher.WaitDone(r.done, 100*time.Millisecond) {
			r.stopChild()
			r.flush()
			return err
		}
		r.flush()
		return r.exitError(err)
	case <-r.done:
		r.flush()
		return r.exitError(nil)
	}
}

type run struct {
	opts Options
	log  *launcher.Log

	cmd  *exec.Cmd
	conn *acp.Conn
	done chan struct{}
	// waitErr is the child's exit status, set before done closes.
	waitErr error

	// ready is closed once the session is set up and prompts can be sent.
	ready  chan struct{}
	failed chan error
	outbox chan string

	emitMu     sync.Mutex
	emitClosed bool
	events     chan event
	recorded   chan struct{}

	mu       sync.Mutex
	session  string
	queued   int // bytes waiting in outbox
	stopping bool
	// calls are the set-up requests waiting for their response.
	calls map[int64]chan acp.Message
	turn  turn
	// context is the last context size the agent reported.
	context struct{ used, window int64 }

	questions []*question
	reports   chan report
	held      *launcher.Held
}

type event struct {
	action  string
	payload []byte
}

func newRun(opts Options, log *launcher.Log) *run {
	r := &run{
		opts: opts, log: log, done: make(chan struct{}), ready: make(chan struct{}),
		failed: make(chan error, 1), outbox: make(chan string, maxQueuedMessages),
		events: make(chan event, maxBufferedEvents), recorded: make(chan struct{}),
		calls: map[int64]chan acp.Message{}, reports: make(chan report, maxOpenQuestions+1),
	}
	r.held = launcher.NewHeld(opts.RuntimeDir, r.logf)
	return r
}

func (r *run) logf(format string, args ...any) {
	fmt.Fprintf(r.log, "launcher: "+format+"\n", args...)
}

func (r *run) start() error {
	cmd := exec.Command(r.opts.Binary, r.opts.Profile.Args(r.opts.Home)...)
	cmd.Env = r.opts.Env
	if cmd.Env == nil {
		cmd.Env = os.Environ()
	}
	// The agent gets its own process group so a stray terminal signal reaches
	// the launcher, which stops it in order.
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
		return fmt.Errorf("start %s: %w", r.opts.DisplayName, err)
	}
	r.cmd, r.conn = cmd, acp.NewConn(stdin)
	r.logf("started %s pid %d", r.opts.Agent, cmd.Process.Pid)
	go r.recordLoop()
	go r.reportLoop()
	read := make(chan struct{})
	go func() {
		defer close(read)
		defer stdout.Close()
		acp.Read(stdout, r.dispatch, func(reason string) { r.logf("skipped %s", reason) })
	}()
	go func() {
		r.waitErr = cmd.Wait()
		// Let the reader drain what the agent wrote last; a descendant that kept
		// the pipe open must not hold the launcher.
		select {
		case <-read:
		case <-time.After(time.Second):
			stdout.Close()
		}
		close(r.done)
	}()
	return nil
}

// exitError says why the agent is gone, which nobody asked for.
func (r *run) exitError(cause error) error {
	status := "exit status 0"
	if r.waitErr != nil {
		status = r.waitErr.Error()
	}
	text := fmt.Sprintf("%s exited: %s", r.opts.DisplayName, status)
	if cause != nil {
		text += ": " + cause.Error()
	}
	if tail := strings.TrimSpace(r.log.Tail()); tail != "" {
		text += "\n" + tail
	}
	return errors.New(text)
}

// call makes one set-up request and decodes its result.
func (r *run) call(method string, params, result any) error {
	id := r.conn.NextID()
	ch := make(chan acp.Message, 1)
	r.mu.Lock()
	r.calls[id] = ch
	r.mu.Unlock()
	sent := make(chan error, 1)
	go func() { sent <- r.conn.Request(id, method, params) }()
	timer := time.NewTimer(startGrace)
	defer timer.Stop()
	for {
		select {
		case err := <-sent:
			if err != nil {
				return fmt.Errorf("%s: %w", method, err)
			}
			sent = nil
		case msg := <-ch:
			if msg.Error != nil {
				return fmt.Errorf("%s: %w", method, msg.Error)
			}
			if result == nil {
				return nil
			}
			if err := json.Unmarshal(msg.Result, result); err != nil {
				return fmt.Errorf("%s: decode the result: %w", method, err)
			}
			return nil
		case <-r.done:
			return fmt.Errorf("%s: the agent exited", method)
		case <-timer.C:
			return fmt.Errorf("%s: no answer within %s", method, startGrace)
		}
	}
}

// begin sets the session up: a new conversation or the resumed one, the launch's
// model and effort, and what the agent says it runs with.
func (r *run) begin() error {
	cwd, err := os.Getwd()
	if err != nil {
		return err
	}
	if err := r.call("initialize", acp.InitializeParams(true), nil); err != nil {
		return err
	}
	params := map[string]any{"cwd": cwd, "mcpServers": []any{}}
	if r.opts.Profile.SessionMeta != nil {
		if meta := r.opts.Profile.SessionMeta(r.opts.SystemPrompt); meta != nil {
			params["_meta"] = meta
		}
	}
	// session/resume restores the conversation without replaying it, which
	// session/load would, into the feed a second time.
	method, reason := "session/new", "startup"
	resume := state.SanitizeResumeID(r.opts.ResumeID)
	if resume != "" {
		method, reason = "session/resume", "resume"
		params["sessionId"] = resume
	}
	var setup acp.SessionSetup
	if err := r.call(method, params, &setup); err != nil {
		return err
	}
	if resume != "" {
		setup.SessionID = resume
	}
	if setup.SessionID == "" || state.SanitizeResumeID(setup.SessionID) != setup.SessionID {
		return fmt.Errorf("%s: the agent named no usable session", method)
	}
	r.mu.Lock()
	r.session = setup.SessionID
	r.mu.Unlock()
	if err := r.recordResume(setup.SessionID); err != nil {
		return fmt.Errorf("record the conversation id: %w", err)
	}
	options := setup.ConfigOptions
	// The model first: the thought levels on offer may depend on it.
	for _, choice := range []struct{ category, value string }{
		{acp.CategoryModel, r.opts.Model},
		{acp.CategoryThoughtLevel, r.opts.ReasoningEffort},
	} {
		if choice.value == "" {
			continue
		}
		option, ok := acp.Setting(options, choice.category)
		if !ok {
			return fmt.Errorf("%s offers no %s setting", r.opts.DisplayName, choice.category)
		}
		if option.Current() == choice.value {
			continue
		}
		var changed acp.SessionSetup
		if err := r.call("session/set_config_option", map[string]any{
			"sessionId": setup.SessionID, "configId": option.ID, "value": choice.value,
		}, &changed); err != nil {
			return fmt.Errorf("set %s to %q: %w", choice.category, choice.value, err)
		}
		if len(changed.ConfigOptions) > 0 {
			options = changed.ConfigOptions
		}
	}
	model, _ := acp.Setting(options, acp.CategoryModel)
	effort, _ := acp.Setting(options, acp.CategoryThoughtLevel)
	r.logf("session %s: model %q effort %q", setup.SessionID, model.Current(), effort.Current())
	if model.Current() != "" || effort.Current() != "" {
		if err := launcher.RecordActual(r.opts.Store, r.opts.SessionID, r.opts.Agent, model.Current(), effort.Current()); err != nil {
			r.logf("record model and effort: %v", err)
		}
	}
	r.emit("session_start", map[string]any{"start_reason": reason})
	close(r.ready)
	return nil
}

// recordResume stores the conversation id where Continue reads it.
func (r *run) recordResume(id string) error {
	return r.opts.Store.Update(r.opts.SessionID, func(m *state.Manifest) {
		for i := range m.Agents {
			if m.Agents[i].Role == "agent" && m.Agents[i].Name == r.opts.Agent {
				m.Agents[i].ResumeID = id
			}
		}
		if r.opts.ResumeKey != "" {
			m.SetExtra(r.opts.ResumeKey, id)
		}
	})
}

// handle runs one control command from Questmaster.
func (r *run) handle(_ context.Context, req launcher.Request) (launcher.Response, func(), error) {
	switch req.Op {
	case launcher.OpMessage:
		if err := r.enqueue(req.Text); err != nil {
			return launcher.Response{}, nil, err
		}
		return launcher.Response{OK: true}, nil, nil
	case launcher.OpAnswer:
		return r.answer(req.Text)
	case launcher.OpInterrupt:
		return r.pause(), nil, nil
	}
	return launcher.Response{}, nil, fmt.Errorf("unknown command %q", req.Op)
}

// enqueue takes a message to be sent as a prompt.
func (r *run) enqueue(text string) error {
	if strings.TrimSpace(text) == "" {
		return errors.New("the message is empty")
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.stopping {
		return fmt.Errorf("%s is being stopped", r.opts.DisplayName)
	}
	if r.queued+len(text) > maxQueuedBytes {
		return fmt.Errorf("too many messages are waiting for %s", r.opts.DisplayName)
	}
	select {
	case r.outbox <- text:
		r.queued += len(text)
		return nil
	default:
		return fmt.Errorf("too many messages are waiting for %s", r.opts.DisplayName)
	}
}

// sendLoop sends the queued messages once the session is set up, one write at a
// time and in order. A message sent mid-turn is not held for the turn's end,
// which a running command can put off for minutes.
func (r *run) sendLoop() {
	select {
	case <-r.ready:
	case <-r.done:
		return
	}
	for {
		select {
		case text := <-r.outbox:
			r.prompt(text)
		case <-r.done:
			return
		}
	}
}

// pause cancels the turn in flight and leaves the agent running.
func (r *run) pause() launcher.Response {
	r.mu.Lock()
	asking, busy, ended, session := len(r.questions) > 0, r.turn.running(), r.turn.ended, r.session
	r.mu.Unlock()
	if asking {
		return launcher.Response{OK: true, Outcome: launcher.OutcomeRefused, Reason: r.opts.DisplayName + " is waiting on an answer to a question."}
	}
	if !busy {
		return launcher.Response{OK: true, Outcome: launcher.OutcomeIdle}
	}
	sent := make(chan error, 1)
	go func() { sent <- r.cancel(session) }()
	timer := time.NewTimer(cancelGrace)
	defer timer.Stop()
	for {
		select {
		case err := <-sent:
			if err != nil {
				return launcher.Response{OK: true, Outcome: launcher.OutcomeRefused, Reason: r.opts.DisplayName + " is not taking commands."}
			}
			sent = nil
		case <-ended:
			return launcher.Response{OK: true, Outcome: launcher.OutcomeInterrupted}
		case <-timer.C:
			return launcher.Response{OK: true, Outcome: launcher.OutcomeRequested, Reason: "The cancel was sent, but " + r.opts.DisplayName + " did not confirm that it stopped."}
		}
	}
}

func (r *run) cancel(session string) error {
	return r.conn.Notify("session/cancel", map[string]any{"sessionId": session})
}

func (r *run) busy() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.turn.running()
}

// stopChild ends the agent in order: cancel the open questions and the turn,
// then close stdin, which makes it exit and end its commands, and signal it only
// if it lingers. SIGKILL is last: it would leave a running command behind.
func (r *run) stopChild() {
	r.mu.Lock()
	r.stopping = true
	busy, ended, session := r.turn.running(), r.turn.ended, r.session
	r.mu.Unlock()
	cancelled := make(chan struct{})
	go func() {
		defer close(cancelled)
		r.cancelQuestions()
		if busy {
			if err := r.cancel(session); err != nil {
				r.logf("cancel the turn: %v", err)
				return
			}
			select {
			case <-ended:
			case <-r.done:
			}
		}
	}()
	select {
	case <-cancelled:
	case <-r.done:
	case <-time.After(cancelGrace):
	}
	r.conn.Close()
	if launcher.WaitDone(r.done, closeGrace) {
		return
	}
	launcher.SignalGroup(r.cmd, syscall.SIGTERM)
	if launcher.WaitDone(r.done, termGrace) {
		return
	}
	r.logf("%s did not exit; killing it", r.opts.Agent)
	launcher.SignalGroup(r.cmd, syscall.SIGKILL)
	launcher.WaitDone(r.done, termGrace)
}

// emit queues one activity event. Every payload carries its time and the
// conversation it belongs to.
func (r *run) emit(action string, fields map[string]any) {
	r.emitLocked(action, fields, r.sessionID())
}

func (r *run) sessionID() string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.session
}

// emitLocked is emit for a caller that holds r.mu and passes the conversation.
func (r *run) emitLocked(action string, fields map[string]any, session string) {
	if fields == nil {
		fields = map[string]any{}
	}
	fields["occurred_at_ms"] = time.Now().UnixMilli()
	if session != "" {
		fields["pi_session_id"] = session
	}
	payload, err := json.Marshal(fields)
	if err != nil {
		r.logf("encode %s: %v", action, err)
		return
	}
	r.emitMu.Lock()
	defer r.emitMu.Unlock()
	if !r.emitClosed {
		r.events <- event{action, payload}
	}
}

func (r *run) recordLoop() {
	defer close(r.recorded)
	for next := range r.events {
		if r.opts.Emit != nil {
			r.opts.Emit(next.action, next.payload)
		}
	}
}

// flush stops taking events and waits for those queued to be recorded.
func (r *run) flush() {
	r.emitMu.Lock()
	if !r.emitClosed {
		r.emitClosed = true
		close(r.events)
	}
	r.emitMu.Unlock()
	select {
	case <-r.recorded:
	case <-time.After(flushGrace):
	}
}

// reply answers the agent's request without holding the reader, which must keep
// draining the agent's output while a write waits.
func (r *run) reply(id json.RawMessage, result any) {
	go func() {
		if err := r.conn.Reply(id, result); err != nil && !errors.Is(err, io.ErrClosedPipe) {
			r.logf("reply to %s: %v", id, err)
		}
	}()
}
