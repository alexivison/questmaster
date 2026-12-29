//go:build linux || darwin

package interrupt

import (
	"context"
	"errors"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/codexnative"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/tuiscreen"
)

// How a Claude TUI is stopped, by Escape in its pane.
var (
	// escapeSettle separates an Escape from the next look. A second one sent at
	// once puts a queued message back into the input box instead of keeping it.
	escapeSettle = 700 * time.Millisecond
	// escapeQuiet is how long the screen must read idle: a queued turn starts a
	// moment after the one before it ends.
	escapeQuiet = 300 * time.Millisecond
	escapePoll  = 150 * time.Millisecond
	// escapeBound bounds the whole drain.
	escapeBound = 6 * time.Second
	// codexBound bounds the app-server interrupt.
	codexBound = 6 * time.Second
)

var errNotRunning = errors.New("the screen shows no running turn")

// claudeTUI presses Escape in the pane while, and only while, the screen shows a
// running turn: once for the turn in flight, then once for each turn a queued
// message starts. A prompt Claude puts back into its input box is taken out again
// and returned as restored, whatever the outcome.
func (s *Service) claudeTUI(ctx context.Context, handle tmuxroute.Handle, m state.Manifest, pane string) (outcome, reason, restored string) {
	id := m.SessionID
	client := handle.Client()
	lockDir := state.SendLockDirForServer(s.store.Root(), handle.SendLockNamespace())
	var seen tuiscreen.Turn
	var why string
	look := func(ctx context.Context, pane string) error {
		screen, err := client.CaptureScreen(ctx, pane)
		if err != nil {
			return err
		}
		seen, why = tuiscreen.ClaudeTurn(screen)
		return nil
	}
	press := func() error {
		return client.PressWithPaneCheck(ctx, lockDir, pane, "Escape", func(ctx context.Context, pane string) error {
			if err := look(ctx, pane); err != nil {
				return err
			}
			if seen != tuiscreen.TurnRunning {
				return errNotRunning
			}
			return nil
		})
	}

	if err := press(); errors.Is(err, errNotRunning) {
		// The screen says nothing runs, or cannot say. The row settles which.
		switch {
		case !s.working(id):
			return launcher.OutcomeIdle, "", ""
		case seen == tuiscreen.TurnDraft:
			return launcher.OutcomeRefused, "There is unsent text in its input box.", ""
		case seen == tuiscreen.TurnIdle:
			return launcher.OutcomeRefused, "Its screen does not show a running turn; press Esc in its terminal.", ""
		}
		return launcher.OutcomeRefused, "Its terminal is not at its input box: " + why + ".", ""
	} else if err != nil {
		return launcher.OutcomeRefused, "Its terminal did not take the key.", ""
	}

	deadline := time.Now().Add(escapeBound)
	presses, pressed := 1, time.Now()
	var idleSince time.Time
	var taken []string
	// done ends the pause with whatever was taken out of the box.
	done := func(outcome, reason string) (string, string, string) {
		return outcome, reason, strings.Join(taken, "\n")
	}
	queued := func() string {
		if len(taken) > 0 {
			return TextTakenReason
		}
		if presses > 1 {
			return launcher.QueuedStoppedReason
		}
		return ""
	}
	const stillRunning = "Claude still showed a running turn after Escape."
	for time.Now().Before(deadline) {
		select {
		case <-ctx.Done():
			return done(launcher.OutcomeRequested, stillRunning)
		case <-time.After(escapePoll):
		}
		if time.Since(pressed) < escapeSettle {
			continue
		}
		if err := look(ctx, pane); err != nil {
			return done(launcher.OutcomeRequested, "Escape was sent, but its screen could not be read.")
		}
		switch seen {
		case tuiscreen.TurnRunning:
			idleSince = time.Time{}
			switch err := press(); {
			case err == nil:
				presses, pressed = presses+1, time.Now()
			case !errors.Is(err, errNotRunning):
				return done(launcher.OutcomeRequested, stillRunning)
			}
		case tuiscreen.TurnIdle:
			if idleSince.IsZero() {
				idleSince = time.Now()
			} else if time.Since(idleSince) >= escapeQuiet {
				return done(launcher.OutcomeInterrupted, queued())
			}
		case tuiscreen.TurnDraft:
			// Claude puts a prompt it had not answered back into the box. Its Interrupt
			// hook may not have ended the row yet.
			if s.working(id) && time.Since(pressed) < escapeSettle+rowWait {
				continue
			}
			switch got, text := s.takeBackDraft(ctx, handle, m, pane); got {
			case takeDone:
				// A queued message may run a turn that the text hid: look again.
				taken = append(taken, text)
				idleSince = time.Time{}
				deadline = time.Now().Add(escapeBound)
			case takeUnconfirmed:
				taken = append(taken, text)
				return done(launcher.OutcomeRequested, textUnconfirmedReason)
			case takeStuck:
				return done(launcher.OutcomeRequested, textStuckReason)
			default:
				if !s.working(id) {
					return done(launcher.OutcomeInterrupted, TextLeftReason)
				}
				return done(launcher.OutcomeRequested, "Escape was sent, and there is now unsent text in its input box.")
			}
		default:
			return done(launcher.OutcomeRequested, "Escape was sent, and its terminal then left the input box.")
		}
	}
	return done(launcher.OutcomeRequested, stillRunning)
}

// codexTUI interrupts over the app-server the TUI is a client of.
func (s *Service) codexTUI(ctx context.Context, m state.Manifest) (string, string) {
	const unavailable = "This Codex session has no app-server connection: press Esc in its terminal."
	dir, err := m.RecordedRuntimeDir()
	if err != nil {
		return launcher.OutcomeRefused, unavailable
	}
	if enabled, err := codexnative.Enabled(dir); err != nil || !enabled {
		return launcher.OutcomeRefused, unavailable
	}
	ctx, cancel := context.WithTimeout(ctx, codexBound)
	defer cancel()
	outcome, reason, err := codexnative.Interrupt(ctx, dir, agent.CodexThreadID(m), s.row(m.SessionID).CodexTurnID)
	if err != nil {
		return launcher.OutcomeRefused, "Codex's app-server did not take the interrupt: press Esc in its terminal."
	}
	return outcome, reason
}

// piTUI asks Questmaster's extension inside Pi to abort.
func (s *Service) piTUI(ctx context.Context, m state.Manifest) (string, string) {
	outcome, reason, err := agent.InterruptPi(ctx, agent.InboxMessage{Manifest: m, DialContext: s.dial})
	switch {
	case errors.Is(err, agent.ErrPiNoInterrupt):
		return launcher.OutcomeRefused, "This Pi session runs an older Questmaster extension: restart it, or press Esc in its terminal."
	case err != nil:
		return launcher.OutcomeRefused, "Pi's extension is not listening: press Esc in its terminal."
	}
	return outcome, reason
}
