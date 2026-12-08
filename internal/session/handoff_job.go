package session

import (
	"context"
	"errors"
	"fmt"
	"os"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

const (
	handoffPassInterval = 500 * time.Millisecond
	// handoffErrorLogEvery bounds how often a pass error that keeps repeating is logged.
	handoffErrorLogEvery = time.Minute
)

type HandoffJob struct {
	service *Service
	// interval overrides handoffPassInterval in tests.
	interval time.Duration
}

func NewHandoffJob(store *state.Store, client *tmux.Client, router *tmuxroute.Router) *HandoffJob {
	service := NewService(store, client, "")
	service.Router = router
	return &HandoffJob{service: service}
}

func (j *HandoffJob) Name() string { return "session-handoff" }

func (j *HandoffJob) HasWork() bool {
	found := false
	err := j.service.Store.PendingHandoffIDs(func(string) bool {
		found = true
		return false
	})
	return found || err != nil
}

// Run advances pending handoffs until ctx ends. A pass error is logged and the
// next pass still runs: returning would make the daemon sleep a backoff that only
// grows, which a record's wall-clock deadlines do not wait for.
func (j *HandoffJob) Run(ctx context.Context) error {
	interval := j.interval
	if interval <= 0 {
		interval = handoffPassInterval
	}
	tick := time.NewTicker(interval)
	defer tick.Stop()
	var lastLogged string
	var lastLoggedAt time.Time
	for ctx.Err() == nil {
		if err := j.runPass(ctx); err != nil && ctx.Err() == nil {
			// An error that repeats every pass is logged when it changes or once a minute.
			if text := err.Error(); text != lastLogged || time.Since(lastLoggedAt) >= handoffErrorLogEvery {
				fmt.Fprintf(os.Stderr, "daemon job %s: %v\n", j.Name(), err)
				lastLogged, lastLoggedAt = text, time.Now()
			}
		}
		select {
		case <-ctx.Done():
		case <-tick.C:
		}
	}
	return nil
}

func (j *HandoffJob) runPass(ctx context.Context) error {
	var errs error
	err := j.service.Store.PendingHandoffIDs(func(masterID string) bool {
		if ctx.Err() != nil {
			return false
		}
		callCtx, cancel := context.WithTimeout(ctx, defaultLifecycleTimeout)
		err := j.advance(callCtx, masterID)
		cancel()
		errs = errors.Join(errs, err)
		return true
	})
	return errors.Join(errs, err)
}

func (j *HandoffJob) advance(ctx context.Context, masterID string) error {
	s := j.service
	return s.Store.WithLifecycleLockContext(ctx, masterID, func() error {
		h, err := s.Store.PendingHandoff(masterID)
		if errors.Is(err, os.ErrNotExist) {
			return nil
		}
		if err != nil {
			return err
		}
		step := func() error {
			return s.Store.WithHandoffLock(ctx, masterID, true, func() error {
				return s.advanceHandoff(ctx, h)
			})
		}
		if h.Status == state.HandoffRunning && (!h.MasterLed() || h.Members[0].Status == state.HandoffReady) {
			workers := h.Members
			if h.MasterLed() {
				workers = workers[1:]
			}
			for _, member := range workers {
				switch member.Status {
				case state.HandoffWaiting, state.HandoffStopping, state.HandoffStarting:
					return s.Store.WithLifecycleLockContext(ctx, member.SessionID, step)
				}
			}
		}
		return step()
	})
}

// Signal zero observes the old pane process. No signal is delivered.
func handoffProcessExited(pid int) (bool, error) {
	err := syscall.Kill(pid, 0)
	if errors.Is(err, syscall.ESRCH) {
		return true, nil
	}
	return false, err
}
