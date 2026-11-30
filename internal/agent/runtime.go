package agent

import (
	"context"
	"errors"
	"net"
	"os"
	"path/filepath"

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
	// CheckInstall runs before creating a tmux session. Install runs before
	// starting or respawning the agent process.
	CheckInstall func(stateRoot string) error
	Install      func(stateRoot string) error
	// ValidateRuntimeDir checks path constraints before the directory is made.
	ValidateRuntimeDir func(dir string) error
	// RecoverResumeID returns true when it persisted a new resume ID, so
	// callers can reread the manifest before launching.
	RecoverResumeID func(*state.Store, state.Manifest) (bool, error)
	// NeedsPrivateRuntime applies when respawning from a legacy manifest.
	NeedsPrivateRuntime bool
	// AccentFile names a runtime file watched by the agent's terminal UI.
	AccentFile string

	send           func(context.Context, Message) error
	marker         string
	validateMarker func(dir string) error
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

// Message addresses the manifest and pane already resolved by the caller.
// The adapter calls BeforeSend just before submission when it is supplied.
type Message struct {
	Manifest     state.Manifest
	PaneIdentity func(context.Context, string) (int, string, error)
	Target       string
	Text         string
	BeforeSend   func() error
	DialContext  func(context.Context, string, string) (net.Conn, error)
}

// Send delivers a message to the live native inbox. A successful send means
// the adapter took the frame, with no guarantee it has been processed.
func (r Runtime) Send(ctx context.Context, msg Message) error {
	if r.send == nil {
		return ErrInboxUnavailable
	}
	if msg.DialContext == nil {
		var dialer net.Dialer
		msg.DialContext = dialer.DialContext
	}
	return r.send(ctx, msg)
}
