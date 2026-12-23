package session

import (
	"context"
	"errors"
	"fmt"
	"os"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

// SessionClosed cleans a named-server session after tmux has closed it. Worker
// membership survives closing so Continue can revive it and its log stays visible.
// The lifecycle lock fences a delayed hook from a later Continue incarnation.
func (s *Service) SessionClosed(ctx context.Context, server, sessionID string) error {
	// The Battle Report's own session has no manifest and nothing to clean.
	if tmux.IsDashboardShell(sessionID) {
		return nil
	}
	if err := validateSessionID(sessionID); err != nil {
		return err
	}
	if server == "default" || server == "" {
		return fmt.Errorf("session-closed requires a named tmux server")
	}
	handle, err := s.router().Route(state.Manifest{TmuxServer: state.TmuxServer(server)})
	if err != nil {
		return err
	}
	lockCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	manifestGone := false
	err = s.Store.WithLifecycleLockContext(lockCtx, sessionID, func() error {
		m, err := s.Store.Read(sessionID)
		if errors.Is(err, state.ErrManifestNotFound) || errors.Is(err, os.ErrNotExist) {
			manifestGone = true
			return nil
		}
		if err != nil {
			return err
		}
		if string(m.TmuxServer) != server {
			return nil
		}
		alive, err := handle.Client().HasSession(lockCtx, sessionID)
		if err != nil {
			return err
		}
		if alive {
			return nil
		}
		if _, err := s.recoverResumeID(sessionID, m); err != nil {
			return err
		}
		// A launcher that is still stopping its harness holds the directory's
		// lock; removing it now would let a Continue recreate it, and the old
		// launcher's cleanup by path would then hit the new launcher's sockets.
		// The directory stays for that Continue, or for delete or prune.
		s.removeRuntimeDirIfFree(sessionID)
		// Manifest writes invalidate the daemon's liveness view; closing no
		// longer rewrites the parent, so signal through this session instead.
		return s.Store.Update(sessionID, func(*state.Manifest) {})
	})
	if manifestGone {
		// Delete killed this session and removed its manifest; the wait on the
		// lifecycle lock above made the lock helper recreate the lock files it
		// had just unlinked. Remove them again, outside the lock they need.
		s.removeLockFiles(ctx, []string{sessionID})
	}
	return err
}
