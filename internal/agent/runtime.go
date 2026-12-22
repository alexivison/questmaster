package agent

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"time"

	"github.com/alexivison/questmaster/internal/hooks"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

// HookProtocol identifies the event format an adapter sends to the hook command.
type HookProtocol uint8

const (
	HookNone HookProtocol = iota
	HookClaude
	HookCodex
	HookPi
)

// Runtime describes how a harness participates in a managed session. Session
// lifecycle, hook ownership and delivery policy are shared by its callers.
// Optional callbacks supplement the normal command launch and saved resume ID.
type Runtime struct {
	Hook HookProtocol
	// NeedsPrivateRuntime applies when respawning from a legacy manifest.
	NeedsPrivateRuntime bool
	// AccentFile names a runtime file watched by the agent's terminal UI.
	AccentFile string
	// Headless means a worker launches without a terminal UI, under a launcher
	// (internal/launcher) that switches it to the TUI on request. A TUI worker
	// returns to headless by a relaunch, so the harness resumes the same
	// conversation from its saved resume ID (session.SwitchToHeadless).
	Headless bool
	// HoldsQuestions means the headless launcher can hold a question open (a Pi
	// dialog, a Codex request) that a plain message from the master answers.
	// Claude's launcher holds none, since its worker has no ask-user tool.
	HoldsQuestions bool

	newHookInstaller    func(binary func() string) hooks.Installer
	checkInstall        func(stateRoot string) error
	install             func(stateRoot string) error
	validateRuntimeDir  func(dir string) error
	recoverResumeID     func(store *state.Store, sessionID string, manifest state.Manifest) (bool, error)
	conversationRuntime func(stateRoot string, manifest state.Manifest) (model, effort string)
	send                func(context.Context, InboxMessage) error
	inboxReady          func(context.Context, InboxMessage) bool
	marker              string
	validateMarker      func(dir string) error
}

// NewHookManager registers the installers declared by built-in adapters. binary
// resolves the CLI a named agent launches with; an installer asks only when what it
// writes depends on that CLI's version. A nil binary leaves the version unknown.
func NewHookManager(binary func(name string) string) *hooks.Manager {
	if binary == nil {
		binary = func(string) string { return "" }
	}
	manager := hooks.NewManager()
	for _, provider := range providerDefs {
		if newInstaller := provider.spec.Runtime.newHookInstaller; newInstaller != nil {
			name := provider.spec.Name
			manager.Register(newInstaller(func() string { return binary(name) }))
		}
	}
	return manager
}

// CheckInstall runs before creating a tmux session.
func (r Runtime) CheckInstall(stateRoot string) error {
	if r.checkInstall != nil {
		return r.checkInstall(stateRoot)
	}
	return nil
}

// Install prepares launch assets before starting or respawning the agent.
func (r Runtime) Install(stateRoot string) error {
	if r.install != nil {
		return r.install(stateRoot)
	}
	return nil
}

// ValidateRuntimeDir checks path constraints before the directory is made.
func (r Runtime) ValidateRuntimeDir(dir string) error {
	if r.validateRuntimeDir != nil {
		return r.validateRuntimeDir(dir)
	}
	return nil
}

// RecoverResumeID uses the caller's locked session ID to read activity and
// persist a native conversation ID. True means the manifest changed.
func (r Runtime) RecoverResumeID(store *state.Store, sessionID string, manifest state.Manifest) (bool, error) {
	if r.recoverResumeID != nil {
		return r.recoverResumeID(store, sessionID, manifest)
	}
	return false, nil
}

// MarkLaunch refreshes the runtime files that tell senders which transport a
// process is starting with. Reattaching to a live process leaves them alone.
func (r Runtime) MarkLaunch(dir string) error {
	if dir == "" {
		return nil
	}
	for _, provider := range providerDefs {
		marker := provider.spec.Runtime.marker
		if marker == "" || marker == r.marker {
			continue
		}
		if err := os.Remove(filepath.Join(dir, marker)); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	if r.marker == "" {
		return nil
	}
	if r.validateMarker != nil {
		if err := r.validateMarker(dir); err != nil {
			return err
		}
	}
	return state.WriteRuntimeFile(dir, r.marker, []byte("1\n"))
}

// ErrInboxUnavailable indicates that a native send took no effect and tmux
// submission is safe. A failed or ambiguous write must return a different error.
var ErrInboxUnavailable = errors.New("native delivery unavailable")

// InboxMessage addresses a session and pane already resolved by the caller.
// The adapter calls BeforeSend just before submission when it is supplied.
type InboxMessage struct {
	Manifest state.Manifest
	// FromUser says Text is the user's own words, sent as typed with no sender tag
	// (message.Service.SendUser). A headless worker's open question takes it as the
	// user's answer, as it takes a [FROM:external] tag. It is set only in process: an
	// untagged text without it is an ordinary message.
	FromUser     bool
	PaneIdentity func(context.Context) (int, string, error)
	Text         string
	BeforeSend   func() error
	DialContext  func(context.Context, string, string) (net.Conn, error)
	// InboxWait bounds how long a send to a headless worker waits for its harness
	// to open the native inbox; zero is DefaultHeadlessInboxWait, negative is no
	// wait.
	InboxWait time.Duration
}

// PinPane returns msg with its pane identity resolved at most once: the first
// successful answer of PaneIdentity is reused, and a failure is not kept. A wait
// that polls the inbox, and the send after it, would otherwise each spawn a tmux
// query for a pid that cannot change while the caller holds the session's locks.
func (m InboxMessage) PinPane() InboxMessage {
	resolve := m.PaneIdentity
	if resolve == nil {
		return m
	}
	var (
		pid       int
		canonical string
		pinned    bool
	)
	m.PaneIdentity = func(ctx context.Context) (int, string, error) {
		if pinned {
			return pid, canonical, nil
		}
		p, c, err := resolve(ctx)
		if err != nil {
			return 0, "", err
		}
		pid, canonical, pinned = p, c, true
		return pid, canonical, nil
	}
	return m
}

// DefaultHeadlessInboxWait is how long a send to a headless worker waits for its
// harness to open its native inbox, which it does a moment after it starts (a
// spawn or a Continue). A headless worker has no keystroke fallback, so a send in
// that moment would otherwise fail.
const DefaultHeadlessInboxWait = 5 * time.Second

const headlessInboxPoll = 100 * time.Millisecond

// ErrWorkerNotRunning is what a send to a headless worker returns when the process
// in its pane has exited, so there is no inbox to wait for. It does not wrap
// ErrInboxUnavailable: a headless worker has no keystroke fallback.
var ErrWorkerNotRunning = errors.New("headless worker is not running")

// InboxReady reports whether the agent process in the pane has opened its native
// inbox, which a TUI does a moment after it starts. A message sent before then
// would be typed into a terminal that is still starting, and its Enter can be
// dropped. It is true for a harness with no way to tell and for a pane that
// cannot be identified: there is nothing to wait for.
func (r Runtime) InboxReady(ctx context.Context, msg InboxMessage) bool {
	if r.inboxReady == nil {
		return true
	}
	return r.inboxReady(ctx, msg)
}

// Send delivers a message to the live native inbox. A successful send means
// the adapter took the frame, with no guarantee it has been processed.
func (r Runtime) Send(ctx context.Context, msg InboxMessage) error {
	if r.send == nil {
		return ErrInboxUnavailable
	}
	if msg.DialContext == nil {
		var dialer net.Dialer
		msg.DialContext = dialer.DialContext
	}
	msg = msg.PinPane()
	if r.Headless && msg.Manifest.AgentMode() == state.ModeHeadless {
		if err := r.waitForHeadlessInbox(ctx, msg); err != nil {
			return err
		}
	}
	if r.Headless && r.HoldsQuestions {
		// An open question takes the message as its answer instead of a new turn.
		if handled, err := offerToOpenQuestion(ctx, msg); err != nil || handled {
			return err
		}
	}
	return r.send(ctx, msg)
}

// waitForHeadlessInbox returns once the headless harness has opened its native
// inbox, or after msg.InboxWait: the send that follows reports whatever is still
// wrong. A harness with no way to tell is ready at once.
//
// The wait is for a launcher that is still starting, so it needs a live process
// to wait on. A pane whose process has exited, which the launcher's crash or exit
// leaves behind (agent panes remain on exit), has nothing coming, and the wait ends
// at once with ErrWorkerNotRunning: tmux reports such a pane with no pid
// (tmux.ErrPaneExited), and a pid no process has is caught the same way, before
// the wait and on every poll. The pane is resolved once (PinPane) and a poll
// checks its pid with signal 0, so polling spawns nothing.
func (r Runtime) waitForHeadlessInbox(ctx context.Context, msg InboxMessage) error {
	wait := msg.InboxWait
	if wait == 0 {
		wait = DefaultHeadlessInboxWait
	}
	if r.inboxReady == nil || wait < 0 {
		return nil
	}
	pid := 0
	if msg.PaneIdentity != nil {
		p, _, err := msg.PaneIdentity(ctx)
		switch {
		case err == nil:
			pid = p
		case errors.Is(err, tmux.ErrPaneExited):
			return workerNotRunning(msg, "its pane's process has exited")
		}
		// Any other failure leaves the liveness unknown: the wait goes on without it
		// and the send reports what is wrong.
	}
	if r.inboxReady(ctx, msg) {
		return nil
	}
	gone := func() error {
		if pid > 0 && processGone(pid) {
			return workerNotRunning(msg, fmt.Sprintf("its launcher (pid %d) has exited", pid))
		}
		return nil
	}
	if err := gone(); err != nil {
		return err
	}
	deadline := time.NewTimer(wait)
	defer deadline.Stop()
	poll := time.NewTicker(headlessInboxPoll)
	defer poll.Stop()
	for {
		select {
		case <-poll.C:
			if r.inboxReady(ctx, msg) {
				return nil
			}
			if err := gone(); err != nil {
				return err
			}
		case <-deadline.C:
			return nil
		case <-ctx.Done():
			return nil
		}
	}
}

// workerNotRunning is ErrWorkerNotRunning with the reason and the way to restart
// the worker.
func workerNotRunning(msg InboxMessage, reason string) error {
	err := fmt.Errorf("%w: %s", ErrWorkerNotRunning, reason)
	if id := msg.Manifest.SessionID; id != "" {
		err = fmt.Errorf("%w; questmaster session continue %s restarts it", err, id)
	}
	return err
}
