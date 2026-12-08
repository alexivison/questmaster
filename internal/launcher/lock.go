//go:build linux || darwin

package launcher

import (
	"context"
	"errors"
	"fmt"
	"os"
	"syscall"
	"time"
)

// lockPoll is how often a launcher retries a lock another launcher holds.
const lockPoll = 100 * time.Millisecond

// Lock takes the exclusive lock on a session's runtime directory for the life
// of one launcher, waiting up to wait for a previous launcher that is still
// stopping its harness. It guards the control socket and the child PID file: a
// launcher that is shutting down cannot delete the next one's. The lock is
// released by the returned function, or when the process execs or exits (the
// descriptor is close-on-exec, so a harness child never holds it).
func Lock(ctx context.Context, dir string, wait time.Duration) (release func(), err error) {
	if _, err := SocketPath(dir); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(dir, os.O_RDONLY|syscall.O_DIRECTORY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return nil, fmt.Errorf("open launcher runtime directory: %w", err)
	}
	deadline := time.Now().Add(wait)
	for {
		err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return func() { _ = f.Close() }, nil
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) {
			f.Close()
			return nil, fmt.Errorf("lock launcher runtime directory: %w", err)
		}
		if time.Now().After(deadline) {
			f.Close()
			return nil, errors.New("another launcher is still running for this session")
		}
		select {
		case <-ctx.Done():
			f.Close()
			return nil, ctx.Err()
		case <-time.After(lockPoll):
		}
	}
}

// RemoveDirIfFree removes a runtime directory and its contents unless a
// launcher still holds its Lock, and reports whether it was removed. A launcher
// that is stopping its harness keeps the lock until its own cleanup is done, and
// a Continue that recreated the directory meanwhile would otherwise get a new
// inode, so the old launcher's cleanup by path would hit the new one's files.
// The directory is removed while this call holds the lock, so no launcher can
// start between the check and the removal. A missing directory counts as
// removed. A path that cannot be opened as a directory (a symlink, a plain file)
// cannot be a launcher's, and is removed as it is.
func RemoveDirIfFree(dir string) (bool, error) {
	f, err := os.OpenFile(dir, os.O_RDONLY|syscall.O_DIRECTORY|syscall.O_NOFOLLOW, 0)
	if errors.Is(err, os.ErrNotExist) {
		return true, nil
	}
	if err != nil {
		return true, os.RemoveAll(dir)
	}
	defer f.Close()
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		if errors.Is(err, syscall.EWOULDBLOCK) {
			return false, nil
		}
		return false, fmt.Errorf("lock launcher runtime directory: %w", err)
	}
	return true, os.RemoveAll(dir)
}
