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
