//go:build linux || darwin

package codexnative

// Headless Codex. A worker's pane runs `qm agent codex --headless`: the launcher
// supervises the session-owned app-server as always, but starts no TUI. It is
// itself a client of the app-server: it starts or resumes the thread, submits the
// first turn, follows the thread's notifications, and answers the server's
// requests. The app-server alone decides how long the worker lives.
//
// Protocol (openai/codex rust-v0.172.0, codex-rs/app-server-protocol): JSON-RPC
// over a websocket on the app-server's Unix socket.
//
//	initialize / initialized            capabilities.experimentalApi, and an
//	                                    opt-out of the delta notifications
//	thread/start | thread/resume        reply: thread.id, model, reasoningEffort
//	turn/start                          input [{type:"text", text}]
//	turn/interrupt                      {threadId, turnId}
//	turn/started, turn/completed        which turn is running
//	item/completed (type "reasoning")   summary[] becomes a thinking entry
//	serverRequest/resolved              a request the server no longer waits on
//
// Server requests (answered on the same connection): approvals are accepted; a
// tool's request_user_input and an MCP elicitation are questions for the master
// (questions.go).
//
// Hooks need nothing here: Codex runs them in its core (codex-rs/core
// hook_runtime.rs), on whichever client drives the thread.

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
)

const (
	// HeadlessLogName is the launcher's diagnostics file in the runtime directory.
	HeadlessLogName = "codex-launcher.log"
	maxLogBytes     = 1 << 20
	agentName       = "codex"
	// maxThinkingBytes bounds one reasoning summary handed to the feed.
	maxThinkingBytes = 64 << 10
)

// Waits the launcher makes; tests shorten them.
var (
	startTimeout    = 60 * time.Second
	interruptBudget = 6 * time.Second
)

// optOutNotifications are the stream notifications this connection never reads:
// deltas and progress, which are the bulk of a turn's traffic.
var optOutNotifications = []string{
	"item/started",
	"item/agentMessage/delta",
	"item/plan/delta",
	"item/commandExecution/outputDelta",
	"item/commandExecution/terminalInteraction",
	"item/fileChange/outputDelta",
	"item/fileChange/patchUpdated",
	"item/reasoning/summaryTextDelta",
	"item/reasoning/summaryPartAdded",
	"item/reasoning/textDelta",
	"item/mcpToolCall/progress",
	"command/exec/outputDelta",
	"process/outputDelta",
	"turn/diff/updated",
	"turn/plan/updated",
	"thread/tokenUsage/updated",
	"account/rateLimits/updated",
	"mcpServer/startupStatus/updated",
	"hook/started",
	"hook/completed",
}

type headless struct {
	opts Options
	log  io.Writer
	conn *conn
	cwd  string

	mu       sync.Mutex
	threadID string
	// active is the turn in progress, from turn/started to turn/completed.
	active string
	// changed closes and is replaced whenever active changes.
	changed chan struct{}
	// hasHistory is true once the thread has a turn on record: a resumed thread,
	// or one that has run a turn. A TUI resumes such a thread; a thread that never
	// ran one has no rollout to resume and is replaced by a fresh TUI thread.
	hasHistory bool
	questions  []*question
	switching  bool

	// switchTUI wakes the supervisor once the reply to a tui request is out.
	switchTUI chan struct{}
}

func (h *headless) logf(format string, args ...any) {
	fmt.Fprintf(h.log, "launcher: "+format+"\n", args...)
}

// runHeadless drives the thread until the app-server exits, the launcher is
// signalled, or a jump to the TUI hands the pane to it.
func runHeadless(ctx context.Context, opts Options, server *child, startTUI func(args []string) (*child, error)) error {
	if opts.SessionID == "" || opts.Store == nil {
		return errors.New("headless Codex requires a session")
	}
	logFile, err := launcher.OpenLog(opts.RuntimeDir, HeadlessLogName, maxLogBytes)
	if err != nil {
		return fmt.Errorf("open launcher log: %w", err)
	}
	defer logFile.Close()
	control, err := launcher.Listen(opts.RuntimeDir)
	if err != nil {
		return err
	}
	defer control.Close()

	h := &headless{opts: opts, log: logFile, changed: make(chan struct{}), switchTUI: make(chan struct{}, 1)}
	if h.cwd, err = os.Getwd(); err != nil {
		return fmt.Errorf("find the working directory: %w", err)
	}
	if err := h.start(ctx); err != nil {
		if h.conn != nil {
			h.conn.Close()
		}
		// The server may have died first; say so rather than a broken connection.
		select {
		case <-server.done:
			return fmt.Errorf("Codex app-server exited: %v; see codex-server.log in the session runtime", server.err)
		default:
		}
		return err
	}
	defer h.conn.Close()
	serveCtx, stopServe := context.WithCancel(ctx)
	defer stopServe()
	go control.Serve(serveCtx, h.handle)

	connDone := h.conn.done
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-server.done:
			return fmt.Errorf("Codex app-server exited: %v; see codex-server.log in the session runtime", server.err)
		case <-connDone:
			if !h.isSwitching() {
				return fmt.Errorf("lost the Codex app-server: %w", h.conn.failure())
			}
			connDone = nil // the switch closed it; its follow-up starts the TUI
		case <-h.switchTUI:
			control.Close()
			stopServe()
			tui, err := startTUI(h.tuiArgs())
			if err != nil {
				return fmt.Errorf("start Codex TUI: %w", err)
			}
			defer tui.stop(false)
			return superviseTUI(ctx, server, tui)
		}
	}
}

// superviseTUI ends the worker when the TUI or the server exits.
func superviseTUI(ctx context.Context, server, tui *child) error {
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-tui.done:
		return tui.err
	case <-server.done:
		return fmt.Errorf("Codex app-server exited while the TUI was running: %v; see codex-server.log", server.err)
	}
}

func (h *headless) isSwitching() bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.switching
}

// start connects, brings up the thread and submits the first turn. Everything
// here finishes before control requests are served, so a jump to the TUI never
// finds a half-started worker.
func (h *headless) start(ctx context.Context) error {
	socket, err := resolveSocket(h.opts.RuntimeDir)
	if err != nil {
		return err
	}
	dialCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	if h.conn, err = dialConn(dialCtx, socket); err != nil {
		return err
	}
	h.conn.start(ctx, h.onNotify, h.onRequest)

	callCtx, callCancel := context.WithTimeout(ctx, startTimeout)
	defer callCancel()
	if err := h.conn.call(callCtx, "initialize", map[string]any{
		"clientInfo": map[string]string{"name": "questmaster_launcher", "version": "1"},
		// No requiredHumanApproval: a managed checkpoint that needs a person is
		// then refused by Codex instead of being sent to a launcher nobody reads.
		"capabilities": map[string]any{"experimentalApi": true, "optOutNotificationMethods": optOutNotifications},
	}, nil); err != nil {
		return err
	}
	if err := h.conn.notify(callCtx, "initialized"); err != nil {
		return err
	}
	if err := h.openThread(callCtx); err != nil {
		return err
	}
	if h.opts.Prompt != "" {
		if err := h.conn.call(callCtx, "turn/start", h.turnParams(h.opts.Prompt), nil); err != nil {
			return fmt.Errorf("send the first turn: %w", err)
		}
		h.mu.Lock()
		h.hasHistory = true
		h.mu.Unlock()
	}
	return nil
}

func (h *headless) turnParams(text string) map[string]any {
	h.mu.Lock()
	defer h.mu.Unlock()
	return map[string]any{"threadId": h.threadID, "input": []map[string]string{{"type": "text", "text": text}}}
}

// threadReply is what thread/start and thread/resume report.
type threadReply struct {
	Thread struct {
		ID string `json:"id"`
	} `json:"thread"`
	Model           string `json:"model"`
	ReasoningEffort string `json:"reasoningEffort"`
}

// openThread resumes the recorded thread or starts a new one, and records what
// Codex reports: the thread id, and the model and effort it runs with. A thread
// that never ran a turn has no rollout, so resuming it is refused; that thread
// holds nothing, and a new one replaces it.
func (h *headless) openThread(ctx context.Context) error {
	var reply threadReply
	resumed := false
	if id := h.opts.ResumeID; id != "" {
		err := h.conn.call(ctx, "thread/resume", map[string]any{"threadId": id, "cwd": h.cwd, "excludeTurns": true}, &reply)
		var rejection *rpcRejection
		switch {
		case err == nil:
			resumed = true
		case errors.As(err, &rejection) && strings.HasPrefix(rejection.message, "no rollout found"):
			h.logf("thread %s has no rollout; starting a new thread", id)
			reply = threadReply{}
		default:
			return fmt.Errorf("resume the Codex thread: %w", err)
		}
	}
	if !resumed {
		if err := h.conn.call(ctx, "thread/start", map[string]any{"cwd": h.cwd}, &reply); err != nil {
			return fmt.Errorf("start the Codex thread: %w", err)
		}
	}
	id := state.SanitizeResumeID(reply.Thread.ID)
	if id == "" {
		return errors.New("Codex returned no usable thread id")
	}
	h.mu.Lock()
	h.threadID, h.hasHistory = id, resumed
	h.mu.Unlock()
	h.logf("thread %s (resumed %v) model %q effort %q", id, resumed, reply.Model, reply.ReasoningEffort)
	if err := recordThread(h.opts.Store, h.opts.SessionID, id); err != nil {
		h.logf("record thread: %v", err)
	}
	if err := recordActual(h.opts.Store, h.opts.SessionID, reply.Model, reply.ReasoningEffort); err != nil {
		h.logf("record model and effort: %v", err)
	}
	return nil
}

// onNotify follows the thread: which turn runs, and what it thought.
func (h *headless) onNotify(method string, params json.RawMessage) {
	switch method {
	case "turn/started":
		var n turnNotification
		if json.Unmarshal(params, &n) != nil || !h.ours(n.ThreadID) {
			return
		}
		h.mu.Lock()
		h.hasHistory = true
		h.mu.Unlock()
		h.setActive(n.Turn.ID)
	case "turn/completed":
		var n turnNotification
		if json.Unmarshal(params, &n) != nil || !h.ours(n.ThreadID) {
			return
		}
		h.dropQuestions("the turn ended")
		h.setActive("")
	case "item/completed":
		h.noteItem(params)
	case "serverRequest/resolved":
		h.noteResolved(params)
	case "error":
		var n struct {
			WillRetry bool `json:"willRetry"`
			Error     struct {
				Message string `json:"message"`
			} `json:"error"`
		}
		if json.Unmarshal(params, &n) == nil {
			h.logf("turn error (will retry %v): %s", n.WillRetry, n.Error.Message)
		}
	}
}

type turnNotification struct {
	ThreadID string `json:"threadId"`
	Turn     struct {
		ID string `json:"id"`
	} `json:"turn"`
}

func (h *headless) ours(threadID string) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	return threadID != "" && threadID == h.threadID
}

func (h *headless) setActive(turn string) {
	h.mu.Lock()
	h.active = turn
	close(h.changed)
	h.changed = make(chan struct{})
	h.mu.Unlock()
}

// noteItem records a completed reasoning item as a thinking entry: the summary
// Codex wrote, one entry per item. Raw reasoning content is never recorded.
func (h *headless) noteItem(params json.RawMessage) {
	var n struct {
		ThreadID      string `json:"threadId"`
		CompletedAtMS int64  `json:"completedAtMs"`
		Item          struct {
			Type    string   `json:"type"`
			Summary []string `json:"summary"`
		} `json:"item"`
	}
	if json.Unmarshal(params, &n) != nil || n.Item.Type != "reasoning" || !h.ours(n.ThreadID) {
		return
	}
	var parts []string
	for _, s := range n.Item.Summary {
		if s = strings.TrimSpace(s); s != "" {
			parts = append(parts, s)
		}
	}
	text := strings.Join(parts, "\n\n")
	if text == "" || h.opts.RecordThinking == nil {
		return
	}
	if len(text) > maxThinkingBytes {
		text = text[:maxThinkingBytes]
	}
	at := time.Now().UTC()
	if n.CompletedAtMS > 0 {
		at = time.UnixMilli(n.CompletedAtMS).UTC()
	}
	if err := h.opts.RecordThinking(text, at); err != nil {
		h.logf("record thinking: %v", err)
	}
}

// handle runs one control command from Questmaster.
func (h *headless) handle(ctx context.Context, req launcher.Request) (launcher.Response, func(), error) {
	switch req.Op {
	case launcher.OpTUI:
		return h.switchToTUI(ctx)
	case launcher.OpAnswer:
		return h.answer(ctx, req.Text)
	}
	return launcher.Response{}, nil, fmt.Errorf("unknown command %q", req.Op)
}

// switchToTUI ends the turn in flight, records that the worker is a TUI, lets go
// of the thread, and, once the reply is out, hands the pane to a Codex TUI on the
// same app-server. Nothing before the manifest write can leave the worker half
// switched. Messages that arrive meanwhile go to the app-server's socket, which
// stays up: they start or steer a turn on the thread, which the TUI then joins.
func (h *headless) switchToTUI(ctx context.Context) (launcher.Response, func(), error) {
	h.interrupt(ctx)
	if err := recordMode(h.opts.Store, h.opts.SessionID, state.ModeTUI); err != nil {
		return launcher.Response{}, nil, fmt.Errorf("record TUI mode: %w", err)
	}
	h.mu.Lock()
	h.switching = true
	h.questions = nil
	h.mu.Unlock()
	h.logf("switching to TUI")
	// The TUI must be the thread's only client: a second one would answer, or
	// report, what the person in the TUI is meant to see.
	h.conn.Close()
	return launcher.Response{OK: true, Mode: state.ModeTUI}, func() { h.switchTUI <- struct{}{} }, nil
}

// interrupt stops the turn in flight, if any, within a bounded time. An open
// question is cancelled with it.
func (h *headless) interrupt(ctx context.Context) {
	ctx, cancel := context.WithTimeout(ctx, interruptBudget)
	defer cancel()
	for range 3 {
		h.mu.Lock()
		turn, thread := h.active, h.threadID
		h.mu.Unlock()
		if turn == "" {
			return
		}
		if err := h.conn.call(ctx, "turn/interrupt", map[string]any{"threadId": thread, "turnId": turn}, nil); err != nil {
			h.logf("interrupt turn %s: %v", turn, err)
		}
		if !h.waitInactive(ctx) {
			h.logf("turn %s still running after the interrupt", turn)
			return
		}
	}
}

// waitInactive waits until no turn is running or ctx ends.
func (h *headless) waitInactive(ctx context.Context) bool {
	for {
		h.mu.Lock()
		active, changed := h.active, h.changed
		h.mu.Unlock()
		if active == "" {
			return true
		}
		select {
		case <-changed:
		case <-ctx.Done():
			return false
		}
	}
}

// tuiArgs are the TUI's arguments after the connection flags: resume the thread
// if it has a history. The first prompt needs no hand-over: startup sends it
// before any jump is served, and a worker whose first turn is refused never runs.
func (h *headless) tuiArgs() []string {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.threadID != "" && h.hasHistory {
		return []string{"resume", h.threadID}
	}
	return nil
}

// recordThread stores the thread id where hooks and Continue look for it.
func recordThread(store *state.Store, sessionID, threadID string) error {
	return store.Update(sessionID, func(m *state.Manifest) {
		tracked := false
		for i := range m.Agents {
			if m.Agents[i].Role == "agent" && m.Agents[i].Name == agentName {
				m.Agents[i].ResumeID, tracked = threadID, true
			}
		}
		if tracked {
			m.SetExtra("codex_thread_id", threadID)
		}
	})
}

// recordActual stores what Codex reported at start, only when it changed.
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
			if m.Agents[i].Role == "agent" && m.Agents[i].Name == agentName {
				m.Agents[i].ActualModel, m.Agents[i].ActualReasoningEffort = model, effort
			}
		}
	})
}

// recordMode stores the worker's mode; a TUI stays a TUI.
func recordMode(store *state.Store, sessionID, mode string) error {
	return store.Update(sessionID, func(m *state.Manifest) {
		for i := range m.Agents {
			if m.Agents[i].Role == "agent" && m.Agents[i].Name == agentName {
				m.Agents[i].Mode = mode
			}
		}
	})
}
