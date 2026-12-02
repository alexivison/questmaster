//go:build linux || darwin

package session

import (
	"context"
	"errors"
	"fmt"
	"os"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

// TUIResult is the outcome of SwitchToTUI.
type TUIResult struct {
	SessionID string `json:"session_id"`
	// Mode is always state.ModeTUI: a session never switches back.
	Mode string `json:"mode"`
	// Switched is false when the session was already a TUI.
	Switched bool `json:"switched,omitempty"`
	// Continued is true when the session was stopped: it was started again as a
	// TUI, with no launcher to switch.
	Continued bool `json:"continued,omitempty"`
}

// SwitchToTUI jumps a headless session to its terminal UI. The session's
// launcher interrupts the turn in flight, stops the headless harness and resumes
// the same conversation as a TUI in the same pane, which then stays a TUI: a
// restart resumes it as one. A session already running as a TUI is left alone.
// A stopped session (its tmux session gone, or its agent exited) has no launcher
// to ask: it is continued directly as a TUI, resuming the same conversation by
// the path Continue takes for a TUI worker, with no interrupt. That takes
// Continue's locks, its master's first; a running switch takes only its own.
// Either way it holds the session's lifecycle lock, so it cannot interleave with
// a Continue or Delete, and its delivery lock for the whole switch: a message sent
// meanwhile waits, then reaches the TUI instead of a harness that is being
// stopped. The delivery lock is kept until the TUI has opened its native inbox
// (see waitForTUIInbox), so that message goes over the socket as accepted
// instead of into a terminal that is still starting.
func (s *Service) SwitchToTUI(ctx context.Context, sessionID string) (TUIResult, error) {
	if err := validateSessionID(sessionID); err != nil {
		return TUIResult{}, err
	}
	// The lock set depends on whether the worker is stopped, so look first; the
	// locked step checks again, and asks for a retry if that changed.
	ids, mayContinue := []string{sessionID}, false
	if m, err := s.Store.Read(sessionID); err == nil && m.AgentMode() == state.ModeHeadless {
		if _, _, running, err := s.agentRunning(ctx, m); err == nil && !running {
			ids, mayContinue = []string{lockParent(m), sessionID}, true
		}
	}
	var result TUIResult
	err := s.locked(ctx, ids, func(ctx context.Context) error {
		return s.Store.WithDeliveryLock(ctx, sessionID, func() error {
			var err error
			result, err = s.switchToTUILocked(ctx, sessionID, mayContinue)
			return err
		})
	})
	return result, err
}

// agentRunning reports whether m's agent process is running: its tmux session
// exists and the agent's pane holds a live process. The returned service talks to
// the session's tmux server, and pane is the agent's pane when the session exists.
func (s *Service) agentRunning(ctx context.Context, m state.Manifest) (*Service, tmux.PaneStatus, bool, error) {
	handle, err := s.router().Route(m)
	if err != nil {
		return nil, tmux.PaneStatus{}, false, err
	}
	routed := s.onHandle(handle)
	alive, err := routed.Client.HasSession(ctx, m.SessionID)
	if err != nil {
		return nil, tmux.PaneStatus{}, false, fmt.Errorf("check session: %w", err)
	}
	if !alive {
		return routed, tmux.PaneStatus{}, false, nil
	}
	pane, err := routed.Client.RolePane(ctx, m.SessionID, tmux.RoleAgent)
	if err != nil {
		return nil, tmux.PaneStatus{}, false, err
	}
	return routed, pane, !pane.Dead, nil
}

func (s *Service) switchToTUILocked(ctx context.Context, sessionID string, mayContinue bool) (TUIResult, error) {
	m, err := s.Store.Read(sessionID)
	if err != nil {
		return TUIResult{}, err
	}
	result := TUIResult{SessionID: sessionID, Mode: state.ModeTUI}
	switch m.AgentMode() {
	case "":
		return TUIResult{}, fmt.Errorf("session %s has no agent (plain terminal session)", sessionID)
	case state.ModeTUI:
		return result, nil
	}
	if err := s.Store.RequireNoHandoff(m.HandoffMasterID()); err != nil {
		return TUIResult{}, err
	}
	routed, pane, running, err := s.agentRunning(ctx, m)
	if err != nil {
		return TUIResult{}, err
	}
	if !running {
		if !mayContinue {
			return TUIResult{}, fmt.Errorf("session %s stopped while it was switching to its TUI; try again", sessionID)
		}
		return s.continueAsTUI(ctx, m)
	}
	s = routed
	dir, err := m.RuntimeDirOrLegacy()
	if err != nil {
		return TUIResult{}, err
	}
	_, err = launcher.Send(ctx, dir, launcher.OpTUI)
	if err == nil {
		result.Switched = true
	} else if current, readErr := s.Store.Read(sessionID); readErr == nil && current.AgentMode() == state.ModeTUI {
		// A launcher that replaced itself with the TUI closes the connection
		// before it answers; the mode it recorded first says whether it did.
		result.Switched = !errors.Is(err, launcher.ErrNoLauncher)
	} else {
		return TUIResult{}, fmt.Errorf("switch %s to its TUI: %w", sessionID, err)
	}
	if result.Switched {
		s.waitForTUIInbox(ctx, m, pane.ID)
	}
	return result, nil
}

// continueAsTUI starts a stopped headless session again as a TUI, resuming its
// conversation. The caller holds Continue's locks. The mode is recorded with the
// relaunch, after the tmux session exists, so a row that reports the TUI has a
// session to attach to. A failed relaunch leaves the session stopped and headless.
func (s *Service) continueAsTUI(ctx context.Context, m state.Manifest) (TUIResult, error) {
	if _, err := s.continueLocked(ctx, m.SessionID, state.ModeTUI); err != nil {
		return TUIResult{}, err
	}
	if current, err := s.Store.Read(m.SessionID); err == nil {
		// Hold the delivery lock until the TUI's inbox is open, as a running switch does.
		if routed, pane, running, err := s.agentRunning(ctx, current); err == nil && running {
			routed.waitForTUIInbox(ctx, current, pane.ID)
		}
	}
	return TUIResult{SessionID: m.SessionID, Mode: state.ModeTUI, Switched: true, Continued: true}, nil
}

// defaultTUIInboxTimeout bounds how long a switch holds the delivery lock for the
// TUI to open its native inbox.
const defaultTUIInboxTimeout = 10 * time.Second

const tuiInboxPoll = 100 * time.Millisecond

// waitForTUIInbox returns once the TUI in pane has opened its native inbox, or
// when the wait times out or ctx ends. The caller holds the session's delivery
// lock, so a message sent meanwhile is delivered only after this returns. A TUI
// that is still starting would take a message typed into its pane, and drop the
// Enter; a timeout releases the lock anyway (that message then takes the
// keystroke fallback) and is logged.
func (s *Service) waitForTUIInbox(ctx context.Context, m state.Manifest, pane string) {
	timeout := s.tuiInboxTimeout
	if timeout <= 0 {
		timeout = defaultTUIInboxTimeout
	}
	msg := agent.InboxMessage{
		Manifest:     m,
		PaneIdentity: func(ctx context.Context) (int, string, error) { return s.Client.PaneIdentity(ctx, pane) },
	}
	runtime := agent.SpecOf(m.AgentName()).Runtime
	deadline := time.NewTimer(timeout)
	defer deadline.Stop()
	poll := time.NewTicker(tuiInboxPoll)
	defer poll.Stop()
	for !runtime.InboxReady(ctx, msg) {
		select {
		case <-poll.C:
		case <-deadline.C:
			fmt.Fprintf(os.Stderr, "questmaster: %s: the TUI had not opened its inbox after %s; releasing the delivery lock\n", m.SessionID, timeout)
			return
		case <-ctx.Done():
			return
		}
	}
}
