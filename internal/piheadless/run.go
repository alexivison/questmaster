//go:build linux || darwin

// Package piheadless is the Pi launcher: it runs a worker's Pi without a
// terminal UI (pi --mode rpc, JSON lines on stdin and stdout) as a child of the
// pane's process, and switches the conversation to an interactive TUI in the same
// pane when a jump asks for it.
//
// The pane stays empty while headless. Pi's stderr goes to a capped log in the
// runtime directory. Everything Questmaster tracks about the worker (state,
// Worker Log, thinking entries, health, resume IDs) still comes from the
// Questmaster Pi extension, which Pi loads with -e in RPC mode as it does in the
// TUI, so the hooks and the messaging socket (pi.sock) work unchanged.
//
// The launcher itself reads only what it needs from Pi's stdout: the responses to
// its own commands (the model and thinking level at start, the first prompt, the
// abort that stops a jump) and the extension's dialog requests, which it holds
// open as questions for the master (see questions.go). Every other record is
// drained without being held.
//
// The Pi conversation id is chosen up front (--session-id) and recorded in the
// manifest before Pi starts, so a jump at any moment resumes the right session.
package piheadless

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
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
	LogName     = "pi-headless.log"
	maxLogBytes = 1 << 20
	readBuffer  = 64 << 10
	// maxHeldBytes bounds a response or dialog request held in memory; a longer
	// one is dropped (a dialog is cancelled so Pi does not wait on it).
	maxHeldBytes = 256 << 10
	// headBytes is how much of a record is inspected to classify it.
	headBytes = 256
	// maxSessionScanBytes bounds the read that looks for the first prompt in the
	// session file when a jump decides whether the assignment survived.
	maxSessionScanBytes = 8 << 20
	maxSessionLineBytes = 1 << 20
	// maxCarriedBytes bounds the queued messages a jump hands to the TUI as its
	// first prompt.
	maxCarriedBytes = 64 << 10
)

// The waits of the launcher; tests shorten them.
var (
	// callGrace bounds the answer to clear_queue and abort during a stop. abort
	// answers once Pi is idle, which a long tool call can delay.
	callGrace = 2 * time.Second
	// refuseGrace bounds the wait, before stdin closes, for dialog cancels still
	// being written. A write that is stuck is ended by closing stdin.
	refuseGrace = time.Second
	// closeGrace is how long Pi gets to exit after its stdin closes.
	closeGrace = 5 * time.Second
	// termGrace separates the stop signals. Pi treats the first SIGTERM after a
	// shutdown has started as already known, so a second one is what ends it.
	termGrace = time.Second
	// promptGrace bounds the wait for the first prompt's response.
	promptGrace = 2 * time.Minute
	// stateGrace bounds the wait for get_state at start.
	stateGrace = 2 * time.Minute
	// busyGrace bounds the wait for get_state when the launcher is signalled, to
	// learn whether Pi is mid-turn.
	busyGrace = time.Second
	// answerGrace bounds the write of an answer to a question: Pi may have
	// stopped reading its stdin.
	answerGrace = 5 * time.Second
	// lockWait is how long a launch waits for a previous launcher to let go of
	// the runtime directory. A stopping launcher takes at most 2*callGrace + 1s +
	// refuseGrace + closeGrace + 3*termGrace, which this covers.
	lockWait = 15 * time.Second
)

// Options configures one launcher process.
type Options struct {
	// Binary is the resolved Pi executable.
	Binary string
	// RuntimeDir is the session's runtime directory; it holds the control
	// socket and the diagnostics log.
	RuntimeDir string
	// SessionID is the Questmaster session whose manifest records the mode, the
	// Pi conversation id, and the model and effort Pi reports.
	SessionID string
	// Store is the manifest store for SessionID.
	Store *state.Store
	// ResumeID is the Pi conversation to resume, empty for a new one.
	ResumeID string
	// Prompt is the first user turn, sent once Pi is up.
	Prompt string
	// Args are the session flags shared by the headless and TUI launches
	// (extension, name, system prompt, model, thinking level).
	Args []string
	// Env is the child environment; nil means the launcher's own.
	Env []string
	// Report sends text to the worker's master as a report. The launcher uses it
	// to pass on a question; nil only logs it.
	Report func(ctx context.Context, text string) error
	// ClosedMidTurn is called once, when a stop signal (the pane closing) ends the
	// launcher while a turn is running: the work in flight is lost, and the empty
	// pane shows nothing of it. nil does nothing.
	ClosedMidTurn func()

	// execTUI replaces the launcher process with the TUI. Tests inject it.
	execTUI func(path string, argv, env []string) error
}

// Run supervises one headless Pi until it exits, the launcher is signalled, or a
// jump replaces the launcher with a TUI (Run does not return then).
func Run(ctx context.Context, opts Options) error {
	if opts.Binary == "" || opts.RuntimeDir == "" || opts.SessionID == "" || opts.Store == nil {
		return errors.New("headless Pi requires a binary, a runtime directory and a session")
	}
	if opts.execTUI == nil {
		opts.execTUI = syscall.Exec
	}
	// One launcher at a time owns the runtime directory. A previous launcher that
	// is still stopping its Pi (a Continue right after a close) holds the lock
	// until its cleanup is done, so it cannot delete this one's socket.
	release, err := launcher.Lock(ctx, opts.RuntimeDir, lockWait)
	if err != nil {
		return err
	}
	defer release()
	// A list left by a Pi that is gone says nothing about this one.
	_ = os.Remove(queuedCardsPath(opts.RuntimeDir))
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

	r := &run{opts: opts, log: logFile, server: server, exit: make(chan error, 1), pending: map[string]chan response{}}
	r.held = launcher.NewHeld(opts.RuntimeDir, r.logf)
	defer r.held.Clear()
	// The conversation id exists before Pi does, so nothing a jump or a restart
	// does can lose the session.
	id := state.SanitizeResumeID(opts.ResumeID)
	if id == "" {
		if id, err = newConversationID(); err != nil {
			return err
		}
	}
	r.conversation = id
	if err := recordResume(opts.Store, opts.SessionID, id); err != nil {
		return fmt.Errorf("record the Pi conversation id: %w", err)
	}
	if err := r.start(); err != nil {
		return err
	}

	go server.Serve(ctx, r.handle)
	// The startup goroutines write the manifest and the log, so Run waits for them
	// before it returns: the child is stopped by then, which ends their waits.
	defer r.background.Wait()
	r.background.Add(1)
	go func() {
		defer r.background.Done()
		r.begin()
	}()

	select {
	case err := <-r.exit:
		return err
	case <-ctx.Done():
		if opts.ClosedMidTurn != nil && r.turnInFlight() {
			opts.ClosedMidTurn()
		}
		r.stopChild(true)
		return nil
	case <-r.done:
		if r.switching.Load() {
			// The control handler owns the shutdown; only a failed exec returns.
			return <-r.exit
		}
		return r.exitError()
	}
}

// response is Pi's reply to one command.
type response struct {
	ID      string          `json:"id"`
	Command string          `json:"command"`
	Success bool            `json:"success"`
	Error   string          `json:"error"`
	Data    json.RawMessage `json:"data"`
}

type run struct {
	opts Options
	log  *launcher.Log
	// server is the control socket this launcher bound; a jump closes it
	// before the exec so only its own socket file is unlinked.
	server *launcher.Server

	cmd   *exec.Cmd
	stdin io.WriteCloser
	done  chan struct{}
	// waitErr is the child's exit status, set before done closes.
	waitErr error

	writeMu   sync.Mutex
	closeOnce sync.Once

	mu           sync.Mutex
	conversation string
	sessionFile  string
	nextID       int
	pending      map[string]chan response
	// questions are the open extension dialogs, oldest first; the head has been
	// reported to the master and takes the next answer.
	questions []*question
	reports   chan report
	// held is the marker that tells the worker-attention job a reported question
	// is open, so it does not alert about the block too.
	held *launcher.Held
	// stopping is set once the run is being stopped: a dialog that arrives after
	// that, such as the next one an extension raises when its last was cancelled,
	// is cancelled too, not reported.
	stopping bool
	// refusing counts the dialog cancels still being written (see refuse).
	// refusalsIdle is closed when it falls to zero while stopChild waits.
	refusing     int
	refusalsIdle chan struct{}
	// queued is the text of the steering and follow-up messages that were waiting
	// when stopChild cleared Pi's queue, steering first.
	queued []string

	switching atomic.Bool
	exit      chan error
	// background counts the goroutines begin starts, which Run waits for.
	background sync.WaitGroup
}

func (r *run) logf(format string, args ...any) {
	fmt.Fprintf(r.log, "launcher: "+format+"\n", args...)
}

// newConversationID makes a random version-4 UUID, the form Pi gives its own
// sessions.
func newConversationID() (string, error) {
	var raw [16]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", fmt.Errorf("generate the Pi conversation id: %w", err)
	}
	raw[6] = raw[6]&0x0f | 0x40
	raw[8] = raw[8]&0x3f | 0x80
	h := hex.EncodeToString(raw[:])
	return h[:8] + "-" + h[8:12] + "-" + h[12:16] + "-" + h[16:20] + "-" + h[20:], nil
}

// sessionFlags returns the flags that open the conversation: Pi resumes the
// session with this id in the working directory, or starts one with it.
func (r *run) sessionFlags() []string { return []string{"--session-id", r.conversation} }

func (r *run) start() error {
	args := append([]string{"--mode", "rpc"}, r.opts.Args...)
	args = append(args, r.sessionFlags()...)
	cmd := exec.Command(r.opts.Binary, args...)
	cmd.Env = childEnv(r.opts.Env)
	// Pi gets its own process group so a stray terminal signal reaches the
	// launcher, which stops Pi in order, instead of both at once.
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
		return fmt.Errorf("start Pi: %w", err)
	}
	r.cmd, r.stdin, r.done = cmd, stdin, make(chan struct{})
	r.reports = make(chan report, maxOpenQuestions+1)
	go r.reportLoop()
	r.logf("started pi pid %d, conversation %s", cmd.Process.Pid, r.conversation)
	events := make(chan struct{})
	go func() {
		defer close(events)
		defer stdout.Close()
		r.readEvents(stdout)
	}()
	go func() {
		r.waitErr = cmd.Wait()
		// Let the reader drain what Pi wrote last; a descendant that kept the
		// pipe open must not hold the launcher.
		select {
		case <-events:
		case <-time.After(time.Second):
			stdout.Close()
		}
		close(r.done)
	}()
	return nil
}

// childEnv is the environment Pi runs in. The pane's own carries the session
// identity the extension reads.
func childEnv(env []string) []string {
	if env == nil {
		return os.Environ()
	}
	return env
}

func (r *run) exitError() error {
	if r.waitErr == nil {
		return nil
	}
	tail := strings.TrimSpace(r.log.Tail())
	if tail != "" {
		return fmt.Errorf("Pi exited: %v\n%s", r.waitErr, tail)
	}
	return fmt.Errorf("Pi exited: %w", r.waitErr)
}

// begin learns what Pi started with and hands it the first turn. Pi reads its
// stdin once it is up, so neither waits for it.
func (r *run) begin() {
	if ch, err := r.request("get_state", nil); err != nil {
		r.logf("get_state: %v", err)
	} else {
		r.background.Add(1)
		go func() {
			defer r.background.Done()
			r.recordState(ch)
		}()
	}
	if r.opts.Prompt == "" {
		return
	}
	ch, err := r.request("prompt", map[string]any{"message": r.opts.Prompt})
	if err != nil {
		r.logf("send first prompt: %v", err)
		return
	}
	r.background.Add(1)
	go func() {
		defer r.background.Done()
		r.watchPrompt(ch)
	}()
}

// turnInFlight asks Pi whether it is running a turn, compacting, or holding
// queued messages. A Pi that does not answer in time is not known to be busy.
// The question is a write to Pi's stdin, which blocks while Pi is not reading
// and its pipe is full, so it runs apart: the caller waits at most busyGrace and
// the stop that follows closes stdin, which frees the writer.
func (r *run) turnInFlight() bool {
	grace := busyGrace
	result := make(chan bool, 1)
	go func() { result <- r.queryTurnInFlight(grace) }()
	timer := time.NewTimer(grace)
	defer timer.Stop()
	select {
	case busy := <-result:
		return busy
	case <-timer.C:
		return false
	}
}

func (r *run) queryTurnInFlight(grace time.Duration) bool {
	ch, err := r.request("get_state", nil)
	if err != nil {
		return false
	}
	resp, ok := r.await(ch, grace)
	if !ok || !resp.Success {
		return false
	}
	var data struct {
		IsStreaming         bool `json:"isStreaming"`
		IsCompacting        bool `json:"isCompacting"`
		PendingMessageCount int  `json:"pendingMessageCount"`
	}
	if err := json.Unmarshal(resp.Data, &data); err != nil {
		return false
	}
	return data.IsStreaming || data.IsCompacting || data.PendingMessageCount > 0
}

// recordState stores the model and thinking level Pi reports it started with.
func (r *run) recordState(ch <-chan response) {
	resp, ok := r.await(ch, stateGrace)
	if !ok || !resp.Success {
		r.logf("get_state failed: %s", resp.Error)
		return
	}
	var data struct {
		Model *struct {
			ID       string `json:"id"`
			Provider string `json:"provider"`
			Name     string `json:"name"`
		} `json:"model"`
		ThinkingLevel string `json:"thinkingLevel"`
		SessionFile   string `json:"sessionFile"`
	}
	if err := json.Unmarshal(resp.Data, &data); err != nil {
		r.logf("decode get_state: %v", err)
		return
	}
	model, name := "", ""
	// With no model available Pi reports provider and id "unknown"; that is no model.
	if data.Model != nil && data.Model.ID != "" && data.Model.ID != "unknown" {
		model, name = data.Model.ID, data.Model.Name
		if data.Model.Provider != "" {
			model = data.Model.Provider + "/" + model
		}
	}
	r.mu.Lock()
	r.sessionFile = data.SessionFile
	r.mu.Unlock()
	r.logf("state: model %q thinking %q session file %q", model, data.ThinkingLevel, data.SessionFile)
	if model == "" && data.ThinkingLevel == "" {
		return
	}
	if err := recordActual(r.opts.Store, r.opts.SessionID, model, name, data.ThinkingLevel); err != nil {
		r.logf("record model and effort: %v", err)
	}
}

// watchPrompt reports a first turn Pi refused: nothing else tells the master a
// worker that never started has nothing to do, since no hook fires for it.
func (r *run) watchPrompt(ch <-chan response) {
	resp, ok := r.await(ch, promptGrace)
	if !ok || resp.Success {
		return
	}
	r.logf("Pi refused the first prompt: %s", resp.Error)
	r.report("", fmt.Sprintf("Pi did not take my assignment and is idle: %s", resp.Error))
}

// request writes one command and returns the channel its response arrives on.
func (r *run) request(typ string, fields map[string]any) (<-chan response, error) {
	r.mu.Lock()
	r.nextID++
	id := fmt.Sprintf("qm-%d", r.nextID)
	ch := make(chan response, 1)
	r.pending[id] = ch
	r.mu.Unlock()
	msg := map[string]any{"id": id, "type": typ}
	for k, v := range fields {
		msg[k] = v
	}
	line, err := json.Marshal(msg)
	if err == nil {
		err = r.send(append(line, '\n'))
	}
	if err != nil {
		r.mu.Lock()
		delete(r.pending, id)
		r.mu.Unlock()
		return nil, err
	}
	return ch, nil
}

// await waits for a response, up to d, or until Pi is gone.
func (r *run) await(ch <-chan response, d time.Duration) (response, bool) {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case resp := <-ch:
		return resp, true
	case <-r.done:
		// The reader may have delivered it just before Pi exited.
		select {
		case resp := <-ch:
			return resp, true
		default:
		}
		return response{}, false
	case <-timer.C:
		return response{}, false
	}
}

func (r *run) send(line []byte) error {
	r.writeMu.Lock()
	defer r.writeMu.Unlock()
	_, err := r.stdin.Write(line)
	return err
}

// closeStdin does not wait for writeMu: closing the pipe is what ends a write
// stuck on a Pi that has stopped reading.
func (r *run) closeStdin() {
	r.closeOnce.Do(func() { _ = r.stdin.Close() })
}

// readEvents reads Pi's output a line at a time, keeping only the responses to
// the launcher's commands and the extension's dialog requests, in full up to a
// bound. Every other line is drained without being held; Pi's wire records are
// delta-only, but a tool result can still be large.
func (r *run) readEvents(out io.Reader) {
	br := bufio.NewReaderSize(out, readBuffer)
	var held, head []byte
	for {
		held, head = held[:0], head[:0]
		kind := ""
		oversize := false
		for first := true; ; first = false {
			frag, err := br.ReadSlice('\n')
			if first {
				kind = classify(frag)
				head = append(head, frag[:min(len(frag), headBytes)]...)
			}
			if kind != "" && !oversize {
				if len(held)+len(frag) <= maxHeldBytes {
					held = append(held, frag...)
				} else {
					oversize = true
				}
			}
			if errors.Is(err, bufio.ErrBufferFull) {
				continue
			}
			if err != nil {
				if kind != "" && !oversize {
					r.dispatch(kind, held, head)
				}
				return
			}
			break
		}
		if oversize {
			r.dispatchOversize(kind, head)
			continue
		}
		r.dispatch(kind, held, head)
	}
}

// classify names the record a line's head identifies. Pi writes a record's type
// first, except a response, which leads with the id the command carried.
func classify(head []byte) string {
	if len(head) > headBytes {
		head = head[:headBytes]
	}
	switch {
	case bytes.HasPrefix(head, []byte(`{"type":"extension_ui_request"`)):
		return "ui"
	case bytes.HasPrefix(head, []byte(`{"type":"response"`)):
		return "response"
	case bytes.HasPrefix(head, []byte(`{"id":"`)):
		rest := head[len(`{"id":"`):]
		if end := bytes.IndexByte(rest, '"'); end >= 0 && bytes.HasPrefix(rest[end:], []byte(`","type":"response"`)) {
			return "response"
		}
	}
	return ""
}

func (r *run) dispatch(kind string, line, head []byte) {
	switch kind {
	case "response":
		r.handleResponse(line)
	case "ui":
		r.handleUIRequest(line)
	}
}

func (r *run) dispatchOversize(kind string, head []byte) {
	switch kind {
	case "response":
		// A response this large is not one the launcher asked for; its waiter
		// times out instead.
		r.logf("response over %d bytes dropped", maxHeldBytes)
	case "ui":
		// Pi waits on a dialog until it is answered, so refuse it.
		if id := jsonString(head, `"id":"`); id != "" {
			r.logf("dialog %s over %d bytes cancelled", id, maxHeldBytes)
			r.refuse(id)
		}
	}
}

func (r *run) handleResponse(line []byte) {
	var resp response
	if err := json.Unmarshal(bytes.TrimSpace(line), &resp); err != nil {
		r.logf("decode response: %v", err)
		return
	}
	r.mu.Lock()
	ch := r.pending[resp.ID]
	delete(r.pending, resp.ID)
	r.mu.Unlock()
	if ch == nil {
		if !resp.Success {
			r.logf("%s failed: %s", resp.Command, resp.Error)
		}
		return
	}
	ch <- resp
}

// jsonString returns the string value following key in raw JSON, up to its
// closing quote; "" when absent or escaped.
func jsonString(data []byte, key string) string {
	i := bytes.Index(data, []byte(key))
	if i < 0 {
		return ""
	}
	rest := data[i+len(key):]
	end := bytes.IndexByte(rest, '"')
	if end < 0 || bytes.IndexByte(rest[:end], '\\') >= 0 {
		return ""
	}
	return string(rest[:end])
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

// switchToTUI stops the headless Pi and replaces this process with the TUI on
// the same conversation in the same pane. The interrupt ends the turn in flight,
// the session is on disk, and the assignment is passed again when Pi never
// recorded it. Nothing before the manifest write can leave the session half
// switched; after it the switch completes or the pane dies and Continue resumes
// as a TUI.
func (r *run) switchToTUI() (launcher.Response, func(), error) {
	path, err := exec.LookPath(r.opts.Binary)
	if err != nil {
		return launcher.Response{}, nil, fmt.Errorf("find Pi: %w", err)
	}
	r.switching.Store(true)
	r.logf("switching to TUI")
	if err := state.MarkTUISwitching(r.opts.Store, r.opts.SessionID, time.Now()); err != nil {
		r.logf("mark the switch: %v", err)
	}
	r.stopChild(true)
	if err := recordMode(r.opts.Store, r.opts.SessionID, state.ModeTUI); err != nil {
		// Pi is already stopped and the manifest still says headless, so the pane
		// ends here and Continue resumes the worker headless. The flag would only
		// hide the real exit of whatever runs there next.
		err = fmt.Errorf("record TUI mode: %w", err)
		_ = r.opts.Store.Update(r.opts.SessionID, state.ClearTUISwitching)
		r.exit <- err
		return launcher.Response{}, nil, err
	}
	// Pi's shutdown hook marked the row stopped and the TUI's session_start is a
	// moment away: seed the fresh-start row so the jump never reads as a death.
	if err := state.SeedAgentStartingAt(r.opts.Store.Root(), r.opts.SessionID, "pi", time.Now()); err != nil {
		r.logf("seed the starting state: %v", err)
	}

	argv := append([]string{r.opts.Binary}, r.opts.Args...)
	argv = append(argv, r.sessionFlags()...)
	var prompt []string
	if r.opts.Prompt != "" && !r.promptRecorded() {
		// Pi never wrote the assignment into the session, so resuming alone
		// would start the worker with nothing to do.
		prompt = append(prompt, r.opts.Prompt)
	}
	// Queued text (so it does not run once the abort ends the turn) is out of the
	// session now, and the TUI starts with it: what Pi's clear_queue reported
	// (its own steer and follow-up calls) and the cards the messaging extension
	// accepted that had not started, which Pi does not report (see queued.go).
	prompt = append(prompt, r.carriedMessages()...)
	if len(prompt) > 0 {
		argv = append(argv, "--", strings.Join(prompt, "\n\n"))
	}
	env := childEnv(r.opts.Env)
	return launcher.Response{OK: true, Mode: state.ModeTUI}, func() {
		// The reply is out. Release the socket and signal handlers, then become Pi.
		r.server.Close()
		signal.Reset(os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
		r.log.Close()
		// syscall.Exec returns only on failure; an injected stand-in returns nil.
		err := r.opts.execTUI(path, argv, env)
		if err != nil {
			err = fmt.Errorf("start Pi TUI: %w", err)
		}
		r.exit <- err
	}, nil
}

// stopChild ends Pi in order: optionally cancel the open dialogs, drop queued
// messages and abort the run in flight, let the dialog cancels still being
// written finish, then close stdin (Pi shuts down on EOF) and signal it if it
// lingers. The whole sequence is bounded.
func (r *run) stopChild(interrupt bool) {
	r.mu.Lock()
	r.stopping = true
	r.mu.Unlock()
	if interrupt {
		// The writes run apart from this goroutine: a Pi that stopped reading can
		// hold the write lock, and closing stdin below is what frees it.
		interrupted := make(chan struct{})
		go func() {
			defer close(interrupted)
			r.cancelQuestions()
			// A queued message would otherwise run once the abort ends the turn.
			// Clearing returns its text, which a jump hands on to the TUI.
			if ch, err := r.request("clear_queue", nil); err == nil {
				if resp, ok := r.await(ch, callGrace); ok && resp.Success {
					r.keepQueued(resp.Data)
				}
			}
			if ch, err := r.request("abort", nil); err == nil {
				r.await(ch, callGrace)
			}
		}()
		select {
		case <-interrupted:
		case <-r.done:
		case <-time.After(2*callGrace + time.Second):
		}
	}
	// A dialog refused while stopping is written apart from the reader; it must
	// reach Pi before the pipe closes, or Pi sees EOF with the dialog open.
	r.waitRefusals(refuseGrace)
	r.closeStdin()
	if r.waitDone(closeGrace) {
		return
	}
	for _, sig := range []syscall.Signal{syscall.SIGTERM, syscall.SIGTERM, syscall.SIGKILL} {
		r.signalChild(sig)
		if r.waitDone(termGrace) {
			return
		}
	}
}

// keepQueued remembers the messages a jump must not lose, once clear_queue has
// succeeded: the text it returned ({"steering":["..."],"followUp":["..."]}) and the
// cards the extension listed that Pi did not report (see queued.go), each message
// once.
func (r *run) keepQueued(data json.RawMessage) {
	var queue struct {
		Steering []string `json:"steering"`
		FollowUp []string `json:"followUp"`
	}
	if len(data) > 0 {
		if err := json.Unmarshal(data, &queue); err != nil {
			r.logf("decode clear_queue: %v", err)
		}
	}
	var reported []string
	for _, text := range append(queue.Steering, queue.FollowUp...) {
		if text = strings.TrimSpace(text); text != "" {
			reported = append(reported, text)
		}
	}
	cards, err := readQueuedCards(r.opts.RuntimeDir)
	if err != nil {
		r.logf("read %s: %v", queuedCardsFile, err)
	}
	r.mu.Lock()
	r.queued = mergeQueued(reported, cards)
	r.mu.Unlock()
}

// carriedMessages returns the queued messages to give the TUI: the oldest whole
// messages that fit maxCarriedBytes, with the rest logged as dropped.
func (r *run) carriedMessages() []string {
	r.mu.Lock()
	queued := r.queued
	r.mu.Unlock()
	var kept []string
	size := 0
	for i, text := range queued {
		if size+len(text) > maxCarriedBytes {
			r.logf("%d queued message(s) not carried to the TUI: over %d bytes", len(queued)-i, maxCarriedBytes)
			break
		}
		kept = append(kept, text)
		size += len(text)
	}
	if len(kept) > 0 {
		r.logf("carrying %d queued message(s) to the TUI", len(kept))
	}
	return kept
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

// promptRecorded reports whether Pi's session file holds a user message, so the
// assignment is part of the conversation the TUI resumes. The file is Pi's: one
// JSON entry a line, the first being the session header. It is read to the first
// user message, within a bound.
func (r *run) promptRecorded() bool {
	r.mu.Lock()
	path := r.sessionFile
	r.mu.Unlock()
	if path == "" {
		return false
	}
	file, err := os.Open(path)
	if err != nil {
		return false
	}
	defer file.Close()
	br := bufio.NewReaderSize(io.LimitReader(file, maxSessionScanBytes), readBuffer)
	for {
		line, err := readBoundedLine(br, maxSessionLineBytes)
		if len(line) > 0 && bytes.HasPrefix(line, []byte(`{"type":"message"`)) {
			var entry struct {
				Message struct {
					Role string `json:"role"`
				} `json:"message"`
			}
			if json.Unmarshal(line, &entry) == nil && entry.Message.Role == "user" {
				return true
			}
		}
		if err != nil {
			return false
		}
	}
}

// readBoundedLine returns the next line, or nil for one longer than limit, which
// is read through without being held.
func readBoundedLine(br *bufio.Reader, limit int) ([]byte, error) {
	var line []byte
	over := false
	for {
		frag, err := br.ReadSlice('\n')
		if !over {
			if len(line)+len(frag) > limit {
				over, line = true, nil
			} else {
				line = append(line, frag...)
			}
		}
		if errors.Is(err, bufio.ErrBufferFull) {
			continue
		}
		if over {
			return nil, err
		}
		return line, err
	}
}

// recordActual stores the model and thinking level Pi reported at start, only
// when they changed.
func recordActual(store *state.Store, sessionID, model, name, effort string) error {
	current, err := store.Read(sessionID)
	if err != nil {
		return err
	}
	if m, e := current.ActualAgentRuntime(); m == model && e == effort && current.ActualModelName() == name {
		return nil
	}
	return store.Update(sessionID, func(m *state.Manifest) {
		state.ClearTUISwitching(m)
		for i := range m.Agents {
			if m.Agents[i].Role == "agent" && m.Agents[i].Name == "pi" {
				m.Agents[i].ActualModel, m.Agents[i].ActualReasoningEffort = model, effort
				m.Agents[i].ActualModelName = name
			}
		}
	})
}

// recordMode stores the worker's mode and ends the switching flag the jump set,
// so the TUI's own exit hook counts. Only the jump calls it with the TUI; the
// switch back to headless is a relaunch (session.SwitchToHeadless).
func recordMode(store *state.Store, sessionID, mode string) error {
	return store.Update(sessionID, func(m *state.Manifest) {
		state.ClearTUISwitching(m)
		for i := range m.Agents {
			if m.Agents[i].Role == "agent" && m.Agents[i].Name == "pi" {
				m.Agents[i].Mode = mode
			}
		}
	})
}

// recordResume stores the Pi conversation id where Continue reads it, in the
// agent entry and the legacy extra field, as the hook-driven recovery does.
func recordResume(store *state.Store, sessionID, id string) error {
	return store.Update(sessionID, func(m *state.Manifest) {
		for i := range m.Agents {
			if m.Agents[i].Role == "agent" && m.Agents[i].Name == "pi" {
				m.Agents[i].ResumeID = id
			}
		}
		m.SetExtra("pi_session_id", id)
	})
}
