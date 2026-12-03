package state

import (
	"errors"
	"fmt"
	"os"
	"strings"
)

// WorkerTitleTakenError reports that a master already has a worker with the
// requested title. WorkerID names that worker.
type WorkerTitleTakenError struct {
	MasterID string
	WorkerID string
	Title    string
}

func (e *WorkerTitleTakenError) Error() string {
	return fmt.Sprintf("worker title %q is already used by worker %s of master %s; choose a different title", e.Title, e.WorkerID, e.MasterID)
}

// CheckWorkerTitle returns a *WorkerTitleTakenError when title, trimmed and
// compared case-insensitively, matches the title of another worker registered
// under masterID. It looks at every registered worker, running or stopped; a
// worker whose manifest is gone was deleted and does not count. exceptID names
// a worker to skip, so a rename does not clash with the worker being renamed.
//
// The check and the write that follows must run under the master's lifecycle
// lock (WithLifecycleLockContext), which orders spawns and renames.
func (s *Store) CheckWorkerTitle(masterID, title, exceptID string) error {
	title = strings.TrimSpace(title)
	master, err := s.Read(masterID)
	if errors.Is(err, os.ErrNotExist) {
		return nil // no master manifest, no siblings
	}
	if err != nil {
		return fmt.Errorf("read master manifest: %w", err)
	}
	for _, workerID := range master.Workers {
		if workerID == exceptID {
			continue
		}
		worker, err := s.Read(workerID)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return fmt.Errorf("read worker %s to check titles: %w", workerID, err)
		}
		if strings.EqualFold(strings.TrimSpace(worker.Title), title) {
			return &WorkerTitleTakenError{MasterID: masterID, WorkerID: workerID, Title: title}
		}
	}
	return nil
}
