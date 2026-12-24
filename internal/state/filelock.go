//go:build linux || darwin

package state

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"syscall"
)

// SendLockDir holds the per-pane locks that keep two tmux senders to one pane
// from interleaving (tmux.Client.Send).
func SendLockDir(root string) string {
	return filepath.Join(root, "tmux-send")
}

// SendLockDirForServer isolates pane locks by dedicated server label.
func SendLockDirForServer(root, label string) string {
	return filepath.Join(SendLockDir(root), label)
}

func withFileLock(lockPath string, fn func() error) error {
	return withFileLockContext(context.Background(), lockPath, fn)
}

// withFileLockContext is withFileLock with the wait bounded by ctx's
// deadline, as lockFile describes.
func withFileLockContext(ctx context.Context, lockPath string, fn func() error) error {
	unlock, err := lockFile(ctx, lockPath)
	if err != nil {
		return fmt.Errorf("acquire lock %s: %w", filepath.Base(lockPath), err)
	}
	defer unlock()
	return fn()
}

// lockFile opens lockPath, creating it, and takes an exclusive flock on it.
// unlock releases the lock and closes the file.
//
// The flock is always a blocking LOCK_EX, so waiters queue in the kernel. On
// macOS the kernel can take tens of ms to hand over a dropped flock; a
// LOCK_NB + sleep poll loop showed ~200ms p99 tail outliers. A 2 ms poll
// loop, tried in 2026-11 to give hooks a deadline, also starved waiters:
// with nine hooks on one session, p99 reached ~1 s and some hooks hit the
// deadline and skipped their state write.
//
// With a deadline on ctx, the blocking flock runs in a goroutine and the
// caller stops waiting at the deadline with ctx's error. The flock cannot be
// cancelled, so it stays queued and is released as soon as it is granted;
// the file stays open until then, so its descriptor is not reused under the
// waiting call. A hook exits right after, which drops it anyway.
func lockFile(ctx context.Context, lockPath string) (func(), error) {
	return lockFileMode(ctx, lockPath, syscall.LOCK_EX)
}

// lockFileMode is lockFile with the flock mode chosen. It creates the file.
func lockFileMode(ctx context.Context, lockPath string, mode int) (func(), error) {
	return openLock(ctx, lockPath, mode, true)
}

// openLock takes a flock of mode on lockPath, creating the file only when
// create is set (without it a missing file is an error wrapping
// os.ErrNotExist). The lock is only ever returned on the file that is at
// lockPath: removeLockFile deletes lock files, and a caller that was blocked
// on the old file while it was removed would otherwise hold a lock nobody else
// can see, beside a newcomer that created a fresh file. acquireLock retries
// onto the new file instead.
func openLock(ctx context.Context, lockPath string, mode int, create bool) (func(), error) {
	if _, bounded := ctx.Deadline(); !bounded {
		f, err := acquireLock(context.WithoutCancel(ctx), lockPath, mode, create)
		if err != nil {
			return nil, err
		}
		return func() { unlockFile(f) }, nil
	}
	type result struct {
		f   *os.File
		err error
	}
	granted := make(chan result, 1)
	go func() {
		f, err := acquireLock(ctx, lockPath, mode, create)
		granted <- result{f, err}
	}()
	select {
	case r := <-granted:
		if r.err != nil {
			return nil, r.err
		}
		return func() { unlockFile(r.f) }, nil
	case <-ctx.Done():
		go func() {
			if r := <-granted; r.err == nil {
				unlockFile(r.f)
			}
		}()
		return nil, ctx.Err()
	}
}

// acquireLock opens lockPath and flocks it, starting again whenever the
// locked file is no longer the one at the path (it was removed, or removed and
// recreated, while this call waited). Once ctx is done it opens nothing more:
// a caller that gave up must not have this goroutine create the lock file
// again after its holder removed it (or after the directory was cleaned up).
func acquireLock(ctx context.Context, lockPath string, mode int, create bool) (*os.File, error) {
	flags := os.O_RDWR
	if create {
		flags |= os.O_CREATE
	}
	for {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		f, err := os.OpenFile(lockPath, flags, 0o644)
		if err != nil {
			return nil, fmt.Errorf("open: %w", err)
		}
		if err := syscall.Flock(int(f.Fd()), mode); err != nil {
			f.Close()
			return nil, err
		}
		if lockFileIsAtPath(f, lockPath) {
			return f, nil
		}
		unlockFile(f)
	}
}

func lockFileIsAtPath(f *os.File, lockPath string) bool {
	held, err := f.Stat()
	if err != nil {
		return false
	}
	atPath, err := os.Stat(lockPath)
	return err == nil && os.SameFile(held, atPath)
}

func unlockFile(f *os.File) {
	syscall.Flock(int(f.Fd()), syscall.LOCK_UN) //nolint:errcheck
	f.Close()
}

// removeLockFile removes lockPath while holding an exclusive lock on it, but
// only when removable, called under that lock, says so. A missing file is not
// an error. Anyone waiting on the file finds it gone once granted and reopens
// the path (acquireLock), so two holders never share one lock name. ctx bounds
// the wait for a lock someone else holds.
func removeLockFile(ctx context.Context, lockPath string, removable func() bool) (bool, error) {
	unlock, err := openLock(ctx, lockPath, syscall.LOCK_EX, false)
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	defer unlock()
	if !removable() {
		return false, nil
	}
	if err := os.Remove(lockPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		return false, err
	}
	return true, nil
}

// withStateLock runs fn holding the per-session state lock, however long the
// wait. Hooks use withStateLockContext with their deadline.
func withStateLock(root, id string, fn func() error) error {
	return withStateLockContext(context.Background(), root, id, fn)
}

// withStateLockContext acquires an exclusive flock on the per-session
// lockfile and runs fn while holding it. The lockfile is created on first
// use. A deadline on ctx bounds the wait (lockFile); there is no deadlock to
// guard against otherwise (no recursive locking; defer-unlock on every path).
func withStateLockContext(ctx context.Context, root, id string, fn func() error) error {
	if err := ensureSessionStateDir(root, id); err != nil {
		return err
	}
	unlock, err := lockFile(ctx, SessionStateLockPath(root, id))
	if err != nil {
		return fmt.Errorf("acquire state lock for %s: %w", id, err)
	}
	defer unlock()
	return fn()
}
