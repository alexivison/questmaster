//go:build linux || darwin

package session

import (
	"context"
	"errors"
	"fmt"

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
}

// SwitchToTUI jumps a headless session to its terminal UI. The session's
// launcher interrupts the turn in flight, stops the headless harness and resumes
// the same conversation as a TUI in the same pane, which then stays a TUI: a
// restart resumes it as one. A session already running as a TUI is left alone.
// It holds the session's lifecycle lock, so it cannot interleave with a
// Continue or Delete, and its delivery lock for the whole switch: a message sent
// meanwhile waits, then reaches the TUI instead of a harness that is being
// stopped.
func (s *Service) SwitchToTUI(ctx context.Context, sessionID string) (TUIResult, error) {
	if err := validateSessionID(sessionID); err != nil {
		return TUIResult{}, err
	}
	var result TUIResult
	err := s.locked(ctx, []string{sessionID}, func(ctx context.Context) error {
		return s.Store.WithDeliveryLock(ctx, sessionID, func() error {
			var err error
			result, err = s.switchToTUILocked(ctx, sessionID)
			return err
		})
	})
	return result, err
}

func (s *Service) switchToTUILocked(ctx context.Context, sessionID string) (TUIResult, error) {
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
	handle, err := s.router().Route(m)
	if err != nil {
		return TUIResult{}, err
	}
	s = s.onHandle(handle)
	alive, err := s.Client.HasSession(ctx, sessionID)
	if err != nil {
		return TUIResult{}, fmt.Errorf("check session: %w", err)
	}
	if !alive {
		return TUIResult{}, fmt.Errorf("session %s is not running; resume it first (questmaster continue %s)", sessionID, sessionID)
	}
	pane, err := s.Client.RolePane(ctx, sessionID, tmux.RoleAgent)
	if err != nil {
		return TUIResult{}, err
	}
	if pane.Dead {
		return TUIResult{}, fmt.Errorf("the agent in session %s exited (%s); resume it first (questmaster continue %s)", sessionID, pane.Exit, sessionID)
	}
	dir, err := m.RuntimeDirOrLegacy()
	if err != nil {
		return TUIResult{}, err
	}
	_, err = launcher.Send(ctx, dir, launcher.OpTUI)
	if err == nil {
		result.Switched = true
		return result, nil
	}
	// A launcher that replaced itself with the TUI closes the connection
	// before it answers; the mode it recorded first says whether it did.
	if current, readErr := s.Store.Read(sessionID); readErr == nil && current.AgentMode() == state.ModeTUI {
		result.Switched = !errors.Is(err, launcher.ErrNoLauncher)
		return result, nil
	}
	return TUIResult{}, fmt.Errorf("switch %s to its TUI: %w", sessionID, err)
}
