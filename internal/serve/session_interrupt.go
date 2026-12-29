//go:build linux || darwin

package serve

import (
	"context"
	"errors"
	"fmt"
	"io/fs"

	"github.com/alexivison/questmaster/internal/interrupt"
)

// SessionInterrupter stops the running turn of a session, and of a master's
// workers. *interrupt.Service is the production one; tests inject their own.
type SessionInterrupter interface {
	Interrupt(ctx context.Context, id string, includeWorkers bool) ([]interrupt.Result, error)
}

// SessionInterruptResult is the reply to session.interrupt: one result for each
// session it covered, the named one first. Outcome is "interrupted" (the turn was
// seen to end, or the harness acknowledged it), "requested" (sent, not confirmed),
// "idle" (no turn was running; nothing sent) or "refused" (nothing sent). A
// result's restored_text is the user's stopped message, taken out of the input box.
type SessionInterruptResult struct {
	SessionID string             `json:"session_id"`
	Results   []interrupt.Result `json:"results"`
}

// mutateSessionInterrupt pauses the managed agent session payload.SessionID and,
// with include_workers on a master, its workers. One that cannot be paused is a
// refused result, not an error.
func (s *Server) mutateSessionInterrupt(ctx context.Context, payload mutationPayload) (any, error) {
	id, err := requiredValue("session_id", payload.SessionID)
	if err != nil {
		return nil, err
	}
	interrupter := s.SessionInterrupter
	if interrupter == nil {
		store := s.mutationStore()
		router, err := s.mutationRouter(store)
		if err != nil {
			return nil, err
		}
		interrupter = interrupt.New(store, router)
	}
	results, err := interrupter.Interrupt(ctx, id, payload.IncludeWorkers)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, fmt.Errorf("%w: %s", errSessionNotFound, id)
	}
	if err != nil {
		return nil, err
	}
	return SessionInterruptResult{SessionID: id, Results: results}, nil
}
