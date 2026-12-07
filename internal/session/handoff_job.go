package session

import (
	"context"
	"errors"
	"os"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

type HandoffJob struct {
	service *Service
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

func (j *HandoffJob) Run(ctx context.Context) error {
	tick := time.NewTicker(500 * time.Millisecond)
	defer tick.Stop()
	for ctx.Err() == nil {
		if err := j.runPass(ctx); err != nil {
			return err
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
