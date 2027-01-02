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
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// TUIResult is the outcome of SwitchToTUI.
type TUIResult struct {
	SessionID string `json:"session_id"`
	// Mode is always state.ModeTUI.
	Mode string `json:"mode"`
	// Switched is false when the session was already a TUI.
	Switched bool `json:"switched,omitempty"`
	// Continued is true when the session was stopped: it was started again as a
	// TUI, with no launcher to switch.
	Continued bool `json:"continued,omitempty"`
}

// SwitchToTUI jumps a headless session to its terminal UI. The session's
// launcher interrupts the turn in flight, stops the headless harness and resumes
// the same conversation as a TUI in the same pane. A restart resumes it as a TUI,
// until it returns to headless (SwitchToHeadless: by hand, or by the daemon once the
// TUI has been left idle). A session already running as a TUI is left alone.
// Every jump writes a mode entry (workerfeed.KindMode, reason "jump").
// A stopped worker (its tmux session gone, or its agent exited), headless or
// already a TUI, has no launcher to ask: it is continued directly as a TUI,
// resuming the same conversation by the path Continue takes for a TUI worker,
// with no interrupt. That takes Continue's locks, its master's first; a running
// switch takes only its own.
// Either way it holds the session's lifecycle lock, so it cannot interleave with
// a Continue or Delete.
//
// A message sent meanwhile must reach the TUI instead of a harness that is being
// stopped, so a running switch holds the session's delivery lock for the whole
// switch. The delivery lock is innermost (after the lifecycle and handoff locks),
// and the relaunch of a stopped session takes the handoff lock exclusively, so
// that relaunch runs without it: nobody can deliver to a session that does not
// exist yet. The lock is taken once the relaunch returns and kept until the TUI
// has opened its native inbox (see waitForTUIInbox), so a message sent while the
// TUI starts goes over the socket as accepted instead of into a terminal that is
// still starting. A message sent in the instant between the relaunch and that lock
// takes the keystroke fallback.
//
// The whole jump runs under jumpTimeout, which covers the launcher's stop, the
// wait for the inbox and the wait for the delivery lock.
func (s *Service) SwitchToTUI(ctx context.Context, sessionID string) (TUIResult, error) {
	if err := validateSessionID(sessionID); err != nil {
		return TUIResult{}, err
	}
	// The lock set depends on whether the worker is stopped, so look first; the
	// locked step checks again, and asks for a retry if that changed.
	ids, mayContinue := []string{sessionID}, false
	if m, err := s.Store.Read(sessionID); err == nil && continuableAsTUI(m) {
		if _, _, running, err := s.agentRunning(ctx, m); err == nil && !running {
			ids, mayContinue = []string{lockParent(m), sessionID}, true
		}
	}
	timeout := s.lifecycleTimeout
	if timeout == 0 {
		timeout = jumpTimeout
	}
	var result TUIResult
	err := s.lockedFor(ctx, ids, timeout, func(ctx context.Context) error {
		if mayContinue {
			var done bool
			var err error
			if result, done, err = s.continueIfStopped(ctx, sessionID); err != nil || done {
				return err
			}
			// It was started again while this waited for the locks: switch it like
			// any running worker.
		}
		return s.Store.WithDeliveryLock(ctx, sessionID, func() error {
			var err error
			result, err = s.switchToTUILocked(ctx, sessionID)
			return err
		})
	})
	return result, err
}

// continuableAsTUI reports whether a jump can start m again as a TUI when it has
// stopped: a headless worker, or a worker that is already a TUI. A master or a
// plain agent session is left alone.
func continuableAsTUI(m state.Manifest) bool {
	if agent.SpecOf(m.AgentName()).HeadlessOnly {
		return false
	}
	switch m.AgentMode() {
	case state.ModeHeadless:
		return true
	case state.ModeTUI:
		return lockParent(m) != ""
	}
	return false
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

// switchToTUILocked switches a running headless session through its launcher.
// The caller holds the session's delivery lock.
func (s *Service) switchToTUILocked(ctx context.Context, sessionID string) (TUIResult, error) {
	m, err := s.Store.Read(sessionID)
	if err != nil {
		return TUIResult{}, err
	}
	result, done, err := tuiPrecheck(s, m)
	if err != nil || done {
		return result, err
	}
	routed, pane, running, err := s.agentRunning(ctx, m)
	if err != nil {
		return TUIResult{}, err
	}
	if !running {
		return TUIResult{}, fmt.Errorf("session %s stopped while it was switching to its TUI; try again", sessionID)
	}
	s = routed
	dir, err := m.RecordedRuntimeDir()
	if err != nil {
		return TUIResult{}, err
	}
	err = s.askLauncherToSwitch(ctx, sessionID, dir)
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
		s.recordModeEntry(sessionID, state.ModeTUI, workerfeed.ReasonJump)
		s.waitForTUIInbox(ctx, m, pane.ID)
	}
	return result, nil
}

// recordModeEntry adds the worker's mode switch to its feed. The switch has
// happened, so a failed write is reported and goes no further.
func (s *Service) recordModeEntry(sessionID, mode, reason string) {
	if err := workerfeed.RecordModeEntryAt(s.Store.Root(), sessionID, mode, reason, time.Now().UTC()); err != nil {
		fmt.Fprintf(os.Stderr, "questmaster: %s: could not record the mode switch: %v\n", sessionID, err)
	}
}

// defaultLauncherDialWait bounds how long a jump waits for a launcher that is not
// listening yet.
const defaultLauncherDialWait = 5 * time.Second

// askLauncherToSwitch sends the launcher its tui command. A worker spawned or
// continued a moment ago has no launcher listening until it has taken its
// runtime directory's lock and bound its control socket, so a missing launcher is
// retried briefly instead of failing the jump. A session that is already a TUI
// has no launcher (it replaced itself), and the caller reads the mode to tell.
func (s *Service) askLauncherToSwitch(ctx context.Context, sessionID, dir string) error {
	wait := s.launcherDialWait
	if wait <= 0 {
		wait = defaultLauncherDialWait
	}
	deadline := time.Now().Add(wait)
	for {
		_, err := launcher.Send(ctx, dir, launcher.OpTUI)
		if !errors.Is(err, launcher.ErrNoLauncher) || !time.Now().Before(deadline) {
			return err
		}
		if current, readErr := s.Store.Read(sessionID); readErr == nil && current.AgentMode() == state.ModeTUI {
			return err
		}
		select {
		case <-time.After(tuiInboxPoll):
		case <-ctx.Done():
			return err
		}
	}
}

// tuiPrecheck answers a jump that needs no switch: a session with no agent is an
// error, one that is already a TUI is left alone (done), and a pending handoff
// refuses it.
func tuiPrecheck(s *Service, m state.Manifest) (TUIResult, bool, error) {
	result := TUIResult{SessionID: m.SessionID, Mode: state.ModeTUI}
	switch m.AgentMode() {
	case "":
		return TUIResult{}, false, fmt.Errorf("session %s has no agent (plain terminal session)", m.SessionID)
	case state.ModeTUI:
		return result, true, nil
	}
	if spec := agent.SpecOf(m.AgentName()); spec.HeadlessOnly {
		return TUIResult{}, false, fmt.Errorf("%s runs %s, which has no terminal UI: it stays headless", m.SessionID, spec.DisplayName)
	}
	if err := s.Store.RequireNoHandoffFor(m.HandoffMasterID(), m.SessionID); err != nil {
		return TUIResult{}, false, err
	}
	return result, false, nil
}

// continueIfStopped starts a stopped worker again as a TUI, resuming its
// conversation, and reports done. A running worker is not touched: done is false
// for a running headless one, which the caller switches through its launcher, and
// true for a TUI one, which has nothing to switch. A worker that was already a TUI
// is continued without being switched: Switched stays false. The caller holds
// Continue's locks and not the delivery lock: the relaunch takes the handoff lock,
// which comes before it. The mode is recorded
// with the relaunch, after the tmux session exists, so a row that reports the TUI
// has a session to attach to. A failed relaunch leaves the session stopped and
// headless. Once the TUI is up the delivery lock is held until its inbox is open,
// as a running switch holds it.
func (s *Service) continueIfStopped(ctx context.Context, sessionID string) (TUIResult, bool, error) {
	m, err := s.Store.Read(sessionID)
	if err != nil {
		return TUIResult{}, false, err
	}
	if !continuableAsTUI(m) {
		return tuiPrecheck(s, m)
	}
	if _, _, running, err := s.agentRunning(ctx, m); err != nil {
		return TUIResult{}, false, err
	} else if running {
		return TUIResult{SessionID: sessionID, Mode: state.ModeTUI}, m.AgentMode() == state.ModeTUI, nil
	}
	if err := s.Store.RequireNoHandoffFor(m.HandoffMasterID(), m.SessionID); err != nil {
		return TUIResult{}, false, err
	}
	if _, err := s.continueLocked(ctx, sessionID, state.ModeTUI); err != nil {
		return TUIResult{}, false, err
	}
	result := TUIResult{SessionID: sessionID, Mode: state.ModeTUI, Switched: m.AgentMode() == state.ModeHeadless, Continued: true}
	if result.Switched {
		// A stopped headless worker continued straight into a TUI is a jump.
		s.recordModeEntry(sessionID, state.ModeTUI, workerfeed.ReasonJump)
	}
	lockErr := s.Store.WithDeliveryLock(ctx, sessionID, func() error {
		if current, err := s.Store.Read(sessionID); err == nil {
			if routed, pane, running, err := s.agentRunning(ctx, current); err == nil && running {
				routed.waitForTUIInbox(ctx, current, pane.ID)
			}
		}
		return nil
	})
	if lockErr != nil {
		// The relaunch is done; only the wait for the inbox was lost.
		fmt.Fprintf(os.Stderr, "questmaster: %s: could not hold the delivery lock for the TUI's inbox: %v\n", sessionID, lockErr)
	}
	return result, true, nil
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
// keystroke fallback) and is logged. The usual cause of a timeout is a dialog the
// TUI is waiting on in its pane, such as Claude's workspace-trust prompt for a
// folder it has not trusted; the jump does not answer it, but it marks the row
// blocked (tuiDialogActivity) when the TUI has fired no hook meanwhile, so the
// master's attention alert names it. The TUI's first SessionStart hook, which
// only fires once the dialog is answered, clears the mark.
func (s *Service) waitForTUIInbox(ctx context.Context, m state.Manifest, pane string) {
	waitStart := time.Now()
	if s.awaitInbox(ctx, m, pane) {
		return
	}
	timeout := s.inboxTimeout()
	fmt.Fprintln(os.Stderr, inboxTimeoutWarning(m.SessionID, timeout))
	now := time.Now().UTC()
	marked, err := state.MarkTUIWaitingOnDialogAt(s.Store.Root(), m.SessionID, m.AgentName(), tuiDialogActivity, waitStart, now)
	if err != nil {
		fmt.Fprintf(os.Stderr, "questmaster: %s: could not mark the worker blocked: %v\n", m.SessionID, err)
	}
	if !marked {
		return
	}
	// The Worker Log shows a status only as a feed entry, which no hook writes here.
	if err := workerfeed.RecordBlockedAt(s.Store.Root(), m.SessionID, tuiDialogActivity, now); err != nil {
		fmt.Fprintf(os.Stderr, "questmaster: %s: could not record the blocked status: %v\n", m.SessionID, err)
	}
}

// waitForInbox is waitForTUIInbox for a headless launcher, which a switch back to
// headless starts in the pane. A launcher that has not opened its inbox in time has
// no dialog to blame: it is logged, and a send waits for the inbox itself
// (Runtime.Send) before it fails with the reason.
func (s *Service) waitForInbox(ctx context.Context, m state.Manifest, pane string) {
	if !s.awaitInbox(ctx, m, pane) {
		fmt.Fprintf(os.Stderr, "questmaster: %s: the headless launcher had not opened its inbox after %s; releasing the delivery lock\n", m.SessionID, s.inboxTimeout())
	}
}

func (s *Service) inboxTimeout() time.Duration {
	if s.tuiInboxTimeout > 0 {
		return s.tuiInboxTimeout
	}
	return defaultTUIInboxTimeout
}

// awaitInbox polls until the harness in pane has opened its native inbox. It
// reports false only when the wait timed out; a cancelled ctx ends it quietly.
func (s *Service) awaitInbox(ctx context.Context, m state.Manifest, pane string) bool {
	msg := agent.InboxMessage{
		Manifest:     m,
		PaneIdentity: func(ctx context.Context) (int, string, error) { return s.Client.PaneIdentity(ctx, pane) },
	}.PinPane() // the pane's pid does not change while the harness starts: one tmux query, not one a poll
	runtime := agent.SpecOf(m.AgentName()).Runtime
	deadline := time.NewTimer(s.inboxTimeout())
	defer deadline.Stop()
	poll := time.NewTicker(tuiInboxPoll)
	defer poll.Stop()
	for !runtime.InboxReady(ctx, msg) {
		select {
		case <-poll.C:
		case <-deadline.C:
			return false
		case <-ctx.Done():
			return true
		}
	}
	return true
}

// tuiDialogActivity is the blocked row's text, and the master's alert, when a
// jumped TUI has not opened its inbox.
const tuiDialogActivity = "The TUI has not started: it may be waiting on a dialog in its pane (for example, the workspace-trust prompt)"

// inboxTimeoutWarning is what a jump says when the TUI has not opened its inbox.
func inboxTimeoutWarning(sessionID string, timeout time.Duration) string {
	return fmt.Sprintf("questmaster: %s: the TUI had not opened its inbox after %s; it may be waiting on a dialog in its pane (Claude asks to trust a folder it has not seen before); releasing the delivery lock", sessionID, timeout)
}
