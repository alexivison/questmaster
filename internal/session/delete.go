package session

import (
	"context"
	"errors"
	"fmt"
	"os"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// Delete removes a session and its workers, returning the watches actually
// dropped. A master's cascade over its workers runs under the master's
// lifecycle lock, and each worker under its own as well.
func (s *Service) Delete(ctx context.Context, sessionID string) (int, error) {
	if err := validateSessionID(sessionID); err != nil {
		return 0, err
	}
	parent := ""
	if m, err := s.Store.Read(sessionID); err == nil {
		if owner := m.HandoffMasterID(); owner != sessionID {
			parent = owner
		}
	}
	dropped := 0
	deleted := []string{sessionID}
	err := s.locked(ctx, []string{parent, sessionID}, func(ctx context.Context) error {
		// Deleting a master cascades over its workers, so any pending handoff
		// of its group refuses it; a worker is refused only while held.
		requireFree := s.Store.RequireNoHandoff
		if parent != "" {
			requireFree = func(masterID string) error { return s.Store.RequireNoHandoffFor(masterID, sessionID) }
		}
		if err := requireFree(handoffMasterForSession(parent, sessionID)); err != nil {
			return err
		}
		m, readErr := s.Store.Read(sessionID)
		if readErr == nil {
			if _, err := s.router().Route(m); err != nil {
				return err
			}
		}
		if readErr == nil && m.AgentSessionType() == "master" {
			deleted = append(deleted, m.Workers...)
			for _, workerID := range m.Workers {
				if err := s.locked(ctx, []string{workerID}, func(ctx context.Context) error {
					if err := s.killRecordedOrOrphan(ctx, workerID); err != nil {
						return fmt.Errorf("kill worker %s: %w", workerID, err)
					}
					count, err := s.cleanupStartedSession(workerID)
					dropped += count
					if err != nil {
						return fmt.Errorf("cleanup worker %s: %w", workerID, err)
					}
					return nil
				}); err != nil {
					return err
				}
			}
		}
		if err := s.killRecordedOrOrphan(ctx, sessionID); err != nil {
			return err
		}
		count, err := s.cleanupStartedSession(sessionID)
		dropped += count
		return err
	})
	s.removeLockFiles(ctx, deleted)
	return dropped, err
}

// lockRemovalTimeout bounds how long Delete waits on one lock file it removes.
const lockRemovalTimeout = 2 * time.Second

// removeLockFiles removes the lock files of deleted sessions that no longer
// have a manifest. It runs after the lifecycle locks Delete held are released,
// since it waits on them. A session that is still there keeps its locks, and a
// lock that cannot be removed is left: it is only a stray file.
func (s *Service) removeLockFiles(ctx context.Context, ids []string) {
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), lockRemovalTimeout)
	defer cancel()
	for _, id := range ids {
		if !state.IsValidSessionID(id) {
			continue
		}
		_, _ = s.Store.RemoveSessionLocks(ctx, id, time.Time{})
	}
}

// killRecordedOrOrphan uses a manifest's route when present. Without one,
// inventory must be complete before Delete may kill any matching session.
func (s *Service) killRecordedOrOrphan(ctx context.Context, sessionID string) error {
	m, err := s.Store.Read(sessionID)
	if err == nil {
		handle, err := s.router().Route(m)
		if err != nil {
			return err
		}
		return handle.Client().KillSession(ctx, sessionID)
	}
	if !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("read manifest: %w", err)
	}
	router := s.router()
	router.Invalidate() // a cached absence cannot justify deleting an orphan
	inventory, err := router.AuditInventory(ctx)
	if err != nil {
		return err
	}
	for _, row := range inventory.Rows {
		if row.ID == sessionID && row.Label == "default" {
			return fmt.Errorf("session %s is live on default; migrate it before deleting its metadata", sessionID)
		}
	}
	for _, row := range inventory.Rows {
		if row.ID != sessionID {
			continue
		}
		handle, err := router.Route(state.Manifest{TmuxServer: state.TmuxServer(row.Label)})
		if err != nil {
			return err
		}
		if err := handle.Client().KillSession(ctx, sessionID); err != nil {
			return err
		}
	}
	return nil
}

func (s *Service) cleanupStartedSession(sessionID string) (int, error) {
	s.deregisterFromParent(sessionID)
	s.removeRuntimeDir(sessionID)
	removeSessionStateDir(sessionID)
	if err := s.Store.Delete(sessionID); err != nil && !isManifestNotFound(err) {
		return 0, fmt.Errorf("delete manifest: %w", err)
	}
	dropped, err := state.DropPullRequestWatches(s.Store.Root(), func(id string) bool { return id == sessionID }, false)
	if err != nil {
		return 0, fmt.Errorf("drop PR watches: %w", err)
	}
	return dropped, nil
}

func removeSessionStateDir(sessionID string) {
	root := state.StateRoot()
	if root == "" {
		return
	}
	_ = os.RemoveAll(state.SessionStateDir(root, sessionID))
}

// deregisterFromParent removes a session from its parent master's worker list.
func (s *Service) deregisterFromParent(sessionID string) {
	m, err := s.Store.Read(sessionID)
	if err != nil {
		return
	}
	parent := m.ExtraString("parent_session")
	if parent != "" {
		_ = s.Store.RemoveWorker(parent, sessionID)
	}
}
