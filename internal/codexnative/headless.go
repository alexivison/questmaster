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
//	                                    opt-out of the delta notifications it does
//	                                    not read
//	item/reasoning/summaryTextDelta     a reasoning item's summary as it streams, which
//	                                    stands in when the completed item has none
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
	"cmp"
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
	// maxThinkingBytes bounds one reasoning summary handed to the feed, before the
	// credential scan: the feed keeps at most 1500 characters (workerfeed.CapText),
	// 6000 bytes at the widest, so the scan need not read more.
	maxThinkingBytes = 8 << 10
)

// Waits the launcher makes; tests shorten them.
var (
	startTimeout    = 60 * time.Second
	interruptBudget = 6 * time.Second
	// A connection the app-server drops is replaced at these intervals, one attempt
	// each. Only a server that stays unreachable ends the worker.
	defaultReconnectDelays = []time.Duration{250 * time.Millisecond, time.Second, 3 * time.Second}
	reconnectTimeout       = 15 * time.Second
)

const (
	// More than maxDrops lost connections within dropWindow end the worker: a
	// connection that cannot stay up is not one to keep replacing.
	maxDrops   = 5
	dropWindow = time.Minute
	// maxFailureBytes bounds a turn's failure message handed to the feed.
	maxFailureBytes = 2000
)

// optOutNotifications are the stream notifications this connection never reads:
// deltas and progress, which are the bulk of a turn's traffic. Summary deltas are
// read (noteSummaryDelta): a completed item may carry its summary only in them.
var optOutNotifications = []string{
	"item/started",
	"item/agentMessage/delta",
	"item/plan/delta",
	"item/commandExecution/outputDelta",
	"item/commandExecution/terminalInteraction",
	"item/fileChange/outputDelta",
	"item/fileChange/patchUpdated",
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
	// active is the turn in progress, from turn/started to turn/completed, and
	// lastTurn the newest one that started.
	active   string
	lastTurn string
	// changed closes and is replaced whenever active changes.
	changed chan struct{}
	// stored is true once the thread has a turn on record: a resumed thread, one
	// whose first prompt Codex accepted, or one that has started a turn. A TUI can
	// resume such a thread. Codex reads the stored thread to resume it even when it
	// is loaded, so a thread that never ran a turn cannot be resumed (a fresh TUI
	// thread replaces it).
	stored bool
	// promptSent is true once Codex accepted the first prompt as a turn; turnSeen
	// once it has said a turn started.
	promptSent bool
	turnSeen   bool
	questions  []*question
	switching  bool

	// starting is true until startup returns. A jump during it asks startup to stop
	// (abort) and waits for it (startDone), so the TUI is told what was and was not
	// done.
	starting  bool
	abort     chan struct{}
	abortOnce sync.Once
	startDone chan struct{}
	// startErr is why startup failed, nil if it did not or a jump stopped it.
	startErr error
	// held is the marker that tells worker-attention a reported question is held.
	held *launcher.Held
	// tuiArgv is what the TUI is started with, decided when the jump is accepted.
	tuiArgv []string

	// switchTUI wakes the supervisor once the reply to a tui request is out.
	switchTUI chan struct{}

	// thinking records the reasoning summaries noteItem queues, on a writer of its own.
	thinking *thinkingLog
	// streamed holds, per reasoning item, the summary its deltas have streamed so far
	// (guarded by mu). A turn that ends forgets them.
	streamed map[string]*streamedSummary
}

// errJumpedDuringStart is what startup returns when a jump asked it to stop.
var errJumpedDuringStart = errors.New("a jump to the TUI interrupted startup")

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

	h := &headless{
		opts: opts, log: logFile, changed: make(chan struct{}), switchTUI: make(chan struct{}, 1),
		starting: true, abort: make(chan struct{}), startDone: make(chan struct{}),
	}
	h.held = launcher.NewHeld(opts.RuntimeDir, h.logf)
	defer h.held.Clear() // on any exit, before the app-server is stopped
	h.thinking = newThinkingLog(opts.RecordThinking, h.logf)
	defer h.thinking.stop() // after the connection closes, so it records what is queued
	if h.cwd, err = os.Getwd(); err != nil {
		return fmt.Errorf("find the working directory: %w", err)
	}
	// Control is served from the start: a jump during startup stops it at its next
	// step and hands the pane to a TUI that is told what was and was not done.
	serveCtx, stopServe := context.WithCancel(ctx)
	defer stopServe()
	go control.Serve(serveCtx, h.handle)

	startErr := h.start(ctx)
	if errors.Is(startErr, errJumpedDuringStart) {
		startErr = nil
	}
	h.finishStart(startErr)
	if startErr != nil {
		h.closeConn()
		// A stop signal is not a failure, wherever in startup it lands.
		if ctx.Err() != nil {
			return ctx.Err()
		}
		// The server may have died first; say so rather than a broken connection.
		select {
		case <-server.done:
			return serverExited(server)
		default:
		}
		return startErr
	}
	defer h.closeConn()

	// A jump that stopped startup before it connected leaves no connection to watch.
	var connDone <-chan struct{}
	conn := h.connection()
	if conn != nil {
		connDone = conn.done
	}
	var drops []time.Time
	// A stop signal also ends the connection (its read loop runs on ctx), so
	// select can see the closed connection and the stop together and pick either:
	// every other case checks for the stop first.
	stopped := func() error {
		if opts.ClosedMidTurn != nil && h.turnActive() {
			opts.ClosedMidTurn()
		}
		return ctx.Err()
	}
	for {
		select {
		case <-ctx.Done():
			return stopped()
		case <-server.done:
			return serverExited(server)
		case <-connDone:
			if ctx.Err() != nil {
				return stopped()
			}
			if h.isSwitching() {
				connDone = nil // the switch closed it; its follow-up starts the TUI
				continue
			}
			// The app-server alone decides how long the worker lives, so a dropped
			// connection is replaced rather than taking the server and its turn down.
			cause := conn.failure()
			h.logf("lost the Codex app-server connection: %v", cause)
			conn.Close()
			if drops = recentDrops(drops, time.Now()); len(drops) > maxDrops {
				return fmt.Errorf("lost the Codex app-server: the connection dropped %d times within %s: %w", len(drops), dropWindow, cause)
			}
			next, err := h.reconnect(ctx, server)
			if err != nil {
				if ctx.Err() != nil {
					return stopped()
				}
				return fmt.Errorf("lost the Codex app-server: %w", err)
			}
			if next == nil { // a jump took over while reconnecting
				connDone = nil
				continue
			}
			conn, connDone = next, next.done
		case <-h.switchTUI:
			control.Close()
			stopServe()
			tui, err := startTUI(h.tuiArgv)
			if err != nil {
				return fmt.Errorf("start Codex TUI: %w", err)
			}
			defer tui.stop(false)
			return superviseTUI(ctx, server, tui)
		}
	}
}

func serverExited(server *child) error {
	return fmt.Errorf("Codex app-server exited: %v; see codex-server.log in the session runtime", server.err)
}

// recentDrops is drops plus now, without the ones older than dropWindow.
func recentDrops(drops []time.Time, now time.Time) []time.Time {
	kept := drops[:0]
	for _, at := range drops {
		if now.Sub(at) < dropWindow {
			kept = append(kept, at)
		}
	}
	return append(kept, now)
}

// reconnect replaces a lost connection: it dials again, initializes, and joins the
// thread by resuming it, with a bounded number of attempts. It returns nil, nil
// when a jump to the TUI took over meanwhile.
func (h *headless) reconnect(ctx context.Context, server *child) (*conn, error) {
	var last error
	delays := h.opts.reconnectDelays
	if delays == nil {
		delays = defaultReconnectDelays
	}
	for attempt, delay := range delays {
		select {
		case <-time.After(delay):
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-server.done:
			return nil, serverExited(server)
		}
		if h.isSwitching() {
			return nil, nil
		}
		c, err := h.rejoin(ctx)
		if err == nil {
			h.logf("reconnected to the Codex app-server (attempt %d)", attempt+1)
			return c, nil
		}
		if h.isSwitching() {
			return nil, nil
		}
		last = err
		h.logf("reconnect attempt %d: %v", attempt+1, err)
	}
	return nil, last
}

// rejoin opens a new connection and resumes the thread on it. What was open on the
// old connection is gone: the turn in flight is not known until the thread says
// so, and the server asks its open questions again to the new subscriber.
func (h *headless) rejoin(ctx context.Context) (*conn, error) {
	callCtx, cancel := context.WithTimeout(ctx, reconnectTimeout)
	defer cancel()
	c, err := h.connect(ctx, callCtx)
	if err != nil {
		return nil, err
	}
	// What the old connection held is gone. This comes before the thread is joined:
	// the server asks its open questions again as soon as the new connection
	// subscribes, and those must not be dropped with the old ones.
	h.dropQuestions("the connection was replaced")
	h.setActive("")
	h.mu.Lock()
	id, stored := h.threadID, h.stored
	h.mu.Unlock()
	if stored {
		var reply threadReply
		if err := c.call(callCtx, "thread/resume", map[string]any{"threadId": id, "cwd": h.cwd, "excludeTurns": true}, &reply); err != nil {
			c.Close()
			return nil, fmt.Errorf("resume the Codex thread: %w", err)
		}
	} else if err := h.openThread(callCtx, ""); err != nil {
		// A thread that never ran a turn cannot be resumed; a new one replaces it.
		c.Close()
		return nil, err
	}
	return c, nil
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

// turnActive reports whether a turn is in progress, from turn/started to
// turn/completed.
func (h *headless) turnActive() bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.active != ""
}

func (h *headless) isSwitching() bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.switching
}

// start connects, brings up the thread and submits the first turn. A jump to the
// TUI stops it between steps (errJumpedDuringStart); a call already sent finishes,
// so what Codex accepted is known when the TUI's arguments are chosen.
func (h *headless) start(ctx context.Context) error {
	if h.aborted() {
		return errJumpedDuringStart
	}
	callCtx, callCancel := context.WithTimeout(ctx, startTimeout)
	defer callCancel()
	conn, err := h.connect(ctx, callCtx)
	if err != nil {
		return err
	}
	if h.aborted() {
		return errJumpedDuringStart
	}
	if err := h.openThread(callCtx, h.opts.ResumeID); err != nil {
		return err
	}
	if h.opts.Prompt != "" {
		if h.aborted() {
			return errJumpedDuringStart
		}
		if err := conn.call(callCtx, "turn/start", h.turnParams(h.opts.Prompt), nil); err != nil {
			return fmt.Errorf("send the first turn: %w", err)
		}
		h.mu.Lock()
		h.promptSent, h.stored = true, true
		h.mu.Unlock()
	}
	return nil
}

// connect dials the app-server, starts reading and initializes the connection.
// loopCtx bounds the connection's life, callCtx the calls made here.
func (h *headless) connect(loopCtx, callCtx context.Context) (*conn, error) {
	socket, err := resolveSocket(h.opts.RuntimeDir)
	if err != nil {
		return nil, err
	}
	dialCtx, cancel := context.WithTimeout(callCtx, 5*time.Second)
	defer cancel()
	c, err := dialConn(dialCtx, socket)
	if err != nil {
		return nil, err
	}
	h.mu.Lock()
	if h.switching {
		// The TUI is about to be the thread's only client.
		h.mu.Unlock()
		c.Close()
		return nil, errors.New("a jump to the TUI is under way")
	}
	h.conn = c
	h.mu.Unlock()
	c.start(loopCtx, h.onNotify, h.onRequest)
	if err := c.call(callCtx, "initialize", map[string]any{
		// The app-server makes the first client's name its originator for the whole
		// process, so after a jump the TUI's requests carry it too. Codex exempts only
		// its own daemon names from that, so this one stays honest about who connected.
		"clientInfo": map[string]string{"name": "questmaster_launcher", "version": "1"},
		// No requiredHumanApproval: a managed checkpoint that needs a person is
		// then refused by Codex instead of being sent to a launcher nobody reads.
		"capabilities": map[string]any{"experimentalApi": true, "optOutNotificationMethods": optOutNotifications},
	}, nil); err != nil {
		c.Close()
		return nil, err
	}
	if err := c.notify(callCtx, "initialized"); err != nil {
		c.Close()
		return nil, err
	}
	return c, nil
}

// aborted reports whether a jump to the TUI asked startup to stop.
func (h *headless) aborted() bool {
	select {
	case <-h.abort:
		return true
	default:
		return false
	}
}

// finishStart marks startup over; err is why it failed, nil if it did not.
func (h *headless) finishStart(err error) {
	h.mu.Lock()
	h.starting, h.startErr = false, err
	h.mu.Unlock()
	close(h.startDone)
}

// startFailure is why startup failed, nil if it did not.
func (h *headless) startFailure() error {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.startErr
}

// stopStartup asks a startup still running to stop at its next step and waits for
// it to return.
func (h *headless) stopStartup(ctx context.Context) error {
	h.mu.Lock()
	starting := h.starting
	h.mu.Unlock()
	if !starting {
		return nil
	}
	h.abortOnce.Do(func() { close(h.abort) })
	select {
	case <-h.startDone:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

// connection is the app-server connection, nil until startup has dialled it.
func (h *headless) connection() *conn {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.conn
}

func (h *headless) closeConn() {
	if c := h.connection(); c != nil {
		c.Close()
	}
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
func (h *headless) openThread(ctx context.Context, resumeID string) error {
	var reply threadReply
	resumed := false
	conn := h.connection()
	if id := resumeID; id != "" {
		err := conn.call(ctx, "thread/resume", map[string]any{"threadId": id, "cwd": h.cwd, "excludeTurns": true}, &reply)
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
		if err := conn.call(ctx, "thread/start", map[string]any{"cwd": h.cwd}, &reply); err != nil {
			return fmt.Errorf("start the Codex thread: %w", err)
		}
	}
	id := state.SanitizeResumeID(reply.Thread.ID)
	if id == "" {
		return errors.New("Codex returned no usable thread id")
	}
	h.mu.Lock()
	h.threadID, h.stored = id, resumed
	h.mu.Unlock()
	h.logf("thread %s (resumed %v) model %q effort %q", id, resumed, reply.Model, reply.ReasoningEffort)
	if err := recordThread(h.opts.Store, h.opts.SessionID, id); err != nil {
		h.logf("record thread: %v", err)
	}
	if err := launcher.RecordActual(h.opts.Store, h.opts.SessionID, agentName, reply.Model, reply.ReasoningEffort); err != nil {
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
		h.stored, h.turnSeen = true, true
		h.mu.Unlock()
		h.setActive(n.Turn.ID)
		h.logf("turn %s started", n.Turn.ID)
	case "turn/completed":
		var n turnNotification
		if json.Unmarshal(params, &n) != nil || !h.ours(n.ThreadID) {
			return
		}
		h.forgetStreamed()
		h.dropQuestions("the turn ended")
		h.setActive("")
		h.logf("turn %s completed (%s)", n.Turn.ID, n.Turn.Status)
		if n.Turn.Status == "failed" {
			h.noteFailure(n.Turn.Error)
		}
	case "item/reasoning/summaryTextDelta":
		h.noteSummaryDelta(params)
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
		ID     string `json:"id"`
		Status string `json:"status"`
		Error  *struct {
			Message string `json:"message"`
		} `json:"error"`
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
	if turn != "" {
		h.lastTurn = turn
	}
	close(h.changed)
	h.changed = make(chan struct{})
	h.mu.Unlock()
}

// noteFailure puts a failed turn in the worker feed. The pane is empty and the
// feed is what a person reads, so a worker that went quiet because of a usage
// limit, an expired login or a model error says so there.
func (h *headless) noteFailure(failure *struct {
	Message string `json:"message"`
}) {
	text := "The turn failed"
	if failure != nil {
		if msg := strings.TrimSpace(failure.Message); msg != "" {
			if len(msg) > maxFailureBytes {
				msg = strings.ToValidUTF8(msg[:maxFailureBytes], "") + "…"
			}
			text += ": " + msg
		}
	}
	h.logf("%s", text)
	if h.opts.RecordStatus == nil {
		return
	}
	if err := h.opts.RecordStatus(text, time.Now().UTC()); err != nil {
		h.logf("record the failure: %v", err)
	}
}

// noteItem queues a completed reasoning item as a thinking entry: the summary Codex
// wrote, one entry per item, or the summary its deltas streamed when the item carries
// none. Raw reasoning content is never recorded. The store write is the writer's
// (thinking.go), so the read loop does not wait for it.
func (h *headless) noteItem(params json.RawMessage) {
	var n struct {
		ThreadID      string `json:"threadId"`
		CompletedAtMS int64  `json:"completedAtMs"`
		Item          struct {
			ID      string   `json:"id"`
			Type    string   `json:"type"`
			Summary []string `json:"summary"`
		} `json:"item"`
	}
	if json.Unmarshal(params, &n) != nil || n.Item.Type != "reasoning" || !h.ours(n.ThreadID) {
		return
	}
	streamed := h.takeStreamed(n.Item.ID)
	text := joinSummary(n.Item.Summary)
	if text == "" {
		text = streamed
	}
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
	h.thinking.add(text, at)
}

// noteSummaryDelta keeps a piece of a reasoning item's summary as it streams.
func (h *headless) noteSummaryDelta(params json.RawMessage) {
	var n struct {
		ThreadID     string `json:"threadId"`
		ItemID       string `json:"itemId"`
		SummaryIndex int    `json:"summaryIndex"`
		Delta        string `json:"delta"`
	}
	if json.Unmarshal(params, &n) != nil || n.ItemID == "" || !h.ours(n.ThreadID) {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.streamed == nil {
		h.streamed = make(map[string]*streamedSummary)
	}
	s := h.streamed[n.ItemID]
	if s == nil {
		s = &streamedSummary{}
		h.streamed[n.ItemID] = s
	}
	s.add(n.SummaryIndex, n.Delta)
}

// takeStreamed returns the summary an item streamed, and forgets it.
func (h *headless) takeStreamed(itemID string) string {
	h.mu.Lock()
	defer h.mu.Unlock()
	s := h.streamed[itemID]
	delete(h.streamed, itemID)
	if s == nil {
		return ""
	}
	return s.text()
}

// forgetStreamed drops what a turn streamed and never completed.
func (h *headless) forgetStreamed() {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.streamed = nil
}

// handle runs one control command from Questmaster.
func (h *headless) handle(ctx context.Context, req launcher.Request) (launcher.Response, func(), error) {
	switch req.Op {
	case launcher.OpTUI:
		return h.switchToTUI(ctx)
	case launcher.OpAnswer:
		return h.answer(ctx, req.Text)
	case launcher.OpInterrupt:
		return h.pause(ctx), nil, nil
	}
	return launcher.Response{}, nil, fmt.Errorf("unknown command %q", req.Op)
}

// pause stops the turn in flight and leaves the thread open for the next one.
func (h *headless) pause(ctx context.Context) launcher.Response {
	h.mu.Lock()
	turn, asking, starting := h.active, len(h.questions) > 0, h.starting
	// Codex took the first prompt and has not said its turn began.
	awaited := turn == "" && h.promptSent && !h.turnSeen
	h.mu.Unlock()
	switch {
	case asking:
		return launcher.Response{OK: true, Outcome: launcher.OutcomeRefused, Reason: "Codex is waiting on an answer to a question."}
	case starting:
		return launcher.Response{OK: true, Outcome: launcher.OutcomeRefused, Reason: "Codex is still starting."}
	case turn == "" && !awaited:
		return launcher.Response{OK: true, Outcome: launcher.OutcomeIdle}
	}
	h.interrupt(ctx)
	h.mu.Lock()
	turn, active := cmp.Or(turn, h.lastTurn), h.active
	h.mu.Unlock()
	if active != "" {
		return launcher.Response{OK: true, Outcome: launcher.OutcomeRequested, Reason: "The interrupt was sent, but Codex did not report that it stopped."}
	}
	return launcher.Response{OK: true, Outcome: launcher.OutcomeInterrupted, Reason: SteeredReason(h.opts.RuntimeDir, turn)}
}

// switchToTUI stops startup if it is still running, ends the turn in flight,
// records that the worker is a TUI, lets go of the thread, and, once the reply is
// out, hands the pane to a Codex TUI on the same app-server. Nothing before the
// manifest write can leave the worker half switched. Messages that arrive
// meanwhile go to the app-server's socket, which stays up: they start or steer a
// turn on the thread, which the TUI then joins.
func (h *headless) switchToTUI(ctx context.Context) (launcher.Response, func(), error) {
	if err := h.stopStartup(ctx); err != nil {
		return launcher.Response{}, nil, fmt.Errorf("stop startup: %w", err)
	}
	if err := h.startFailure(); err != nil {
		// The launcher is exiting, so no TUI would follow the reply.
		return launcher.Response{}, nil, fmt.Errorf("the worker failed to start: %w", err)
	}
	h.interrupt(ctx)
	args, resume := h.tuiPlan()
	if err := launcher.RecordMode(h.opts.Store, h.opts.SessionID, agentName, state.ModeTUI, nil); err != nil {
		return launcher.Response{}, nil, fmt.Errorf("record TUI mode: %w", err)
	}
	h.mu.Lock()
	abandoned := h.threadID
	h.switching = true
	h.questions = nil
	h.held.Clear() // the TUI asks its own questions
	h.tuiArgv = args
	h.mu.Unlock()
	if abandoned != "" && !resume {
		// The thread never ran a turn and the TUI starts its own: the recorded id
		// would send Continue to a thread with nothing to resume.
		if err := forgetThread(h.opts.Store, h.opts.SessionID, abandoned); err != nil {
			h.logf("forget the unused thread: %v", err)
		}
	}
	h.logf("switching to TUI (resume %v, first prompt %v)", resume, h.opts.Prompt != "" && !h.promptDelivered())
	// The TUI must be the thread's only client: a second one would answer, or
	// report, what the person in the TUI is meant to see.
	h.closeConn()
	return launcher.Response{OK: true, Mode: state.ModeTUI}, func() { h.switchTUI <- struct{}{} }, nil
}

// interrupt stops the turn in flight, if any, within a bounded time. An open
// question is cancelled with it.
func (h *headless) interrupt(ctx context.Context) {
	ctx, cancel := context.WithTimeout(ctx, interruptBudget)
	defer cancel()
	for range 3 {
		h.mu.Lock()
		turn, thread, changed := h.active, h.threadID, h.changed
		// Codex took the first prompt but has not said its turn started: wait for it,
		// so there is a turn to stop and the thread has one on record.
		awaiting := turn == "" && h.promptSent && !h.turnSeen
		h.mu.Unlock()
		if awaiting {
			select {
			case <-changed:
				continue
			case <-ctx.Done():
				return
			}
		}
		if turn == "" {
			return
		}
		if err := h.connection().call(ctx, "turn/interrupt", map[string]any{"threadId": thread, "turnId": turn}, nil); err != nil {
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

// tuiPlan is how the TUI starts, from what Codex has accepted. It resumes the
// thread when that has a turn on record (Codex cannot resume one that never ran a
// turn), and it carries the first prompt whenever Codex was not given it, so a jump
// never loses the assignment. resume is whether the TUI resumes a thread.
func (h *headless) tuiPlan() (args []string, resume bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	id, stored := h.threadID, h.stored
	if id == "" && h.opts.ResumeID != "" {
		// Stopped before the thread was opened: the recorded one is still the one.
		id, stored = h.opts.ResumeID, true
	}
	if stored && id != "" {
		args, resume = []string{"resume", id}, true
	}
	if h.opts.Prompt != "" && !h.promptSent {
		args = append(args, "--", h.opts.Prompt)
	}
	return args, resume
}

func (h *headless) promptDelivered() bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.promptSent
}

// forgetThread clears a thread id recorded for a thread that never ran a turn,
// unless something has since recorded a different one.
func forgetThread(store *state.Store, sessionID, threadID string) error {
	return store.Update(sessionID, func(m *state.Manifest) {
		for i := range m.Agents {
			if m.Agents[i].Role == "agent" && m.Agents[i].Name == agentName && m.Agents[i].ResumeID == threadID {
				m.Agents[i].ResumeID = ""
			}
		}
		if m.ExtraString("codex_thread_id") == threadID {
			m.SetExtra("codex_thread_id", "")
		}
	})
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
