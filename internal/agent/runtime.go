package agent

import (
	"context"
	"errors"
	"net"
	"os"
	"path/filepath"
	"time"

	"github.com/alexivison/questmaster/internal/hooks"
	"github.com/alexivison/questmaster/internal/state"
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

	newHookInstaller    func() hooks.Installer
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

// NewHookManager registers the installers declared by built-in adapters.
func NewHookManager() *hooks.Manager {
	manager := hooks.NewManager()
	for _, provider := range providerDefs {
		if newInstaller := provider.spec.Runtime.newHookInstaller; newInstaller != nil {
			manager.Register(newInstaller())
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
	Manifest     state.Manifest
	PaneIdentity func(context.Context) (int, string, error)
	Text         string
	BeforeSend   func() error
	DialContext  func(context.Context, string, string) (net.Conn, error)
	// InboxWait bounds how long a send to a headless worker waits for its harness
	// to open the native inbox; zero is DefaultHeadlessInboxWait, negative is no
	// wait.
	InboxWait time.Duration
}

// DefaultHeadlessInboxWait is how long a send to a headless worker waits for its
// harness to open its native inbox, which it does a moment after it starts (a
// spawn or a Continue). A headless worker has no keystroke fallback, so a send in
// that moment would otherwise fail.
const DefaultHeadlessInboxWait = 5 * time.Second

const headlessInboxPoll = 100 * time.Millisecond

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
	if r.Headless && msg.Manifest.AgentMode() == state.ModeHeadless {
		r.waitForHeadlessInbox(ctx, msg)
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
func (r Runtime) waitForHeadlessInbox(ctx context.Context, msg InboxMessage) {
	wait := msg.InboxWait
	if wait == 0 {
		wait = DefaultHeadlessInboxWait
	}
	if r.inboxReady == nil || wait < 0 || r.inboxReady(ctx, msg) {
		return
	}
	deadline := time.NewTimer(wait)
	defer deadline.Stop()
	poll := time.NewTicker(headlessInboxPoll)
	defer poll.Stop()
	for {
		select {
		case <-poll.C:
			if r.inboxReady(ctx, msg) {
				return
			}
		case <-deadline.C:
			return
		case <-ctx.Done():
			return
		}
	}
}
