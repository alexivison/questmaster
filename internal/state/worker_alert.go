//go:build linux || darwin

package state

import (
	"context"
	"errors"
	"fmt"
	"os"
	"syscall"
	"time"
)

// HasBlockedEpisode includes an unanswered parent dialog temporarily woken by subagents.
func (p PaneState) HasBlockedEpisode() bool {
	return p.State == "blocked" || p.State == "working" && p.SubagentWake != nil &&
		p.SubagentWake.State == "blocked" && len(p.SubagentWake.IDs) > 0
}

// WorkActivityAt returns the last activity of an unblocked working pane.
func (p PaneState) WorkActivityAt() time.Time {
	if p.State != "working" || p.HasBlockedEpisode() {
		return time.Time{}
	}
	if !p.LastWorkActivity.IsZero() {
		return p.LastWorkActivity
	}
	// Older hooks only persisted LastEvent and WorkingSince.
	if p.WorkingSince.After(p.LastEvent) {
		return p.WorkingSince
	}
	return p.LastEvent
}

// Instructed returns when the master's latest instructions reached a worker (the
// spawn prompt counts) and whether it has reported since. at is zero when the
// worker was never given any.
func (p PaneState) Instructed() (at time.Time, reported bool) {
	if p.LastExchangeKind == "report" && !p.LastExchangeAt.Before(p.BriefedAt) {
		return p.BriefedAt, true
	}
	if p.LastExchangeKind == "instructions" && p.LastExchangeAt.After(p.BriefedAt) {
		return p.LastExchangeAt, false
	}
	return p.BriefedAt, false
}

// SilentSince reports a worker whose turn ended with the master's instructions
// unanswered and nothing left running: the instructions, and since when it has been
// quiet. Both are zero otherwise. A "starting" row that no turn followed counts as
// idle, as it does for observers.
func (p PaneState) SilentSince(now time.Time) (instructed, quiet time.Time) {
	settled := p.State == "idle" || p.State == "done" ||
		p.State == "starting" && now.Sub(p.LastEvent) >= StartingToIdleGrace
	at, reported := p.Instructed()
	if !settled || reported || at.IsZero() || !p.TurnEndedAt.After(at) || p.WorkRunning() {
		return time.Time{}, time.Time{}
	}
	if p.WorkEndedAt.After(p.TurnEndedAt) {
		return at, p.WorkEndedAt
	}
	return at, p.TurnEndedAt
}

// MarkSilentAlerted acknowledges the alert about the instructions given at instructed.
func MarkSilentAlerted(ctx context.Context, root, id string, instructed time.Time) error {
	if instructed.IsZero() {
		return fmt.Errorf("invalid silent alert acknowledgement for %q", id)
	}
	return updateWorkerAlertAt(ctx, root, id, func(pane *PaneState) bool {
		if pane.SilentAlertedFor.Equal(instructed) {
			return false
		}
		pane.SilentAlertedFor = instructed
		return true
	})
}

// MarkDeathAlertedAt acknowledges the death at died. It outlives the row being
// written again, so one death is told once.
func MarkDeathAlertedAt(ctx context.Context, root, id string, died time.Time) error {
	if died.IsZero() {
		return fmt.Errorf("invalid death alert acknowledgement for %q", id)
	}
	return updateWorkerAlertAt(ctx, root, id, func(pane *PaneState) bool {
		if pane.DeathAlertedFor.Equal(died) {
			return false
		}
		pane.DeathAlertedFor = died
		return true
	})
}

// SetBriefedAt records when a new worker was given its spawn prompt.
func SetBriefedAt(ctx context.Context, root, id string, at time.Time) error {
	if at.IsZero() {
		return nil
	}
	if !IsValidSessionID(id) || root == "" {
		return fmt.Errorf("invalid worker brief for %q", id)
	}
	return withStateLockContext(ctx, root, id, func() error {
		ss, err := loadOrResetSessionStateLocked(root, id)
		if err != nil {
			return err
		}
		pane := ss.Panes["agent"]
		pane.BriefedAt = at.UTC()
		ss.Panes["agent"] = pane
		return writeSessionStateLocked(root, id, ss)
	})
}

// MarkBlockedAlertedAt acknowledges only the episode that was actually delivered.
// A worker that resumed or blocked again while the alert was in flight is untouched.
func MarkBlockedAlertedAt(ctx context.Context, root, id string, since time.Time) error {
	if since.IsZero() {
		return fmt.Errorf("invalid blocked alert acknowledgement for %q", id)
	}
	return updateWorkerAlertAt(ctx, root, id, func(pane *PaneState) bool {
		if !pane.HasBlockedEpisode() || !pane.BlockedSince.Equal(since) || pane.BlockedAlerted {
			return false
		}
		pane.BlockedAlerted = true
		return true
	})
}

// MarkInactivityAlertedAt acknowledges only the inactivity that was actually reported.
func MarkInactivityAlertedAt(ctx context.Context, root, id string, since time.Time) error {
	if since.IsZero() {
		return fmt.Errorf("invalid inactivity alert acknowledgement for %q", id)
	}
	return updateWorkerAlertAt(ctx, root, id, func(pane *PaneState) bool {
		if !pane.WorkActivityAt().Equal(since) || pane.InactivityAlerted {
			return false
		}
		pane.LastWorkActivity = since
		pane.InactivityAlerted = true
		return true
	})
}

func updateWorkerAlertAt(ctx context.Context, root, id string, mark func(*PaneState) bool) error {
	if !IsValidSessionID(id) || root == "" {
		return fmt.Errorf("invalid worker alert acknowledgement for %q", id)
	}
	if err := ensureSessionStateDir(root, id); err != nil {
		return err
	}
	lock, err := os.OpenFile(SessionStateLockPath(root, id), os.O_CREATE|os.O_RDWR, 0o644)
	if err != nil {
		return err
	}
	defer lock.Close()
	// The daemon retries indefinitely. Unlike short-lived hooks, it must not
	// leave a blocking flock goroutine queued after each cancelled attempt.
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			break
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) && !errors.Is(err, syscall.EINTR) {
			return err
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(20 * time.Millisecond):
		}
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN) //nolint:errcheck
	ss, err := loadSessionStateAt(root, id)
	if err != nil || ss == nil {
		return err
	}
	pane := ss.Panes["agent"]
	if !mark(&pane) {
		return nil
	}
	ss.Panes["agent"] = pane
	return writeSessionStateLocked(root, id, ss)
}
