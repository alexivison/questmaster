//go:build linux || darwin

package state

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

// A caller blocked on a lock file while it is removed must not end up holding
// a lock on the deleted file, beside a newcomer that locks a fresh one.
func TestRemoveLockFileWhileAnotherWaits(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "qm-a.lifecycle.lock")
	if err := os.WriteFile(path, nil, 0o644); err != nil {
		t.Fatal(err)
	}

	holding := make(chan struct{})
	var removerInside atomic.Bool
	removed := make(chan error, 1)
	go func() {
		_, err := removeLockFile(context.Background(), path, func() bool {
			removerInside.Store(true)
			close(holding)
			time.Sleep(20 * time.Millisecond) // the waiter queues on the file meanwhile
			removerInside.Store(false)
			return true
		})
		removed <- err
	}()

	<-holding
	unlock, err := lockFile(context.Background(), path)
	if err != nil {
		t.Fatal(err)
	}
	defer unlock()
	if removerInside.Load() {
		t.Fatal("waiter was granted the lock while the remover still held it")
	}
	if err := <-removed; err != nil {
		t.Fatal(err)
	}

	// The waiter holds the file at the path, so a third caller cannot lock it.
	if _, err := os.Stat(path); err != nil {
		t.Fatalf("waiter must hold a file at the path: %v", err)
	}
	other, err := os.OpenFile(path, os.O_RDWR, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer other.Close()
	if err := syscall.Flock(int(other.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); !errors.Is(err, syscall.EWOULDBLOCK) {
		t.Fatalf("a third caller locked the path while the waiter held it: %v", err)
	}
}

func TestRemoveLockFileKeepsFileWhenNotRemovable(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "x.lock")
	if err := os.WriteFile(path, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	removed, err := removeLockFile(context.Background(), path, func() bool { return false })
	if err != nil || removed {
		t.Fatalf("removed = %v, err = %v", removed, err)
	}
	if _, err := os.Stat(path); err != nil {
		t.Fatalf("file must stay: %v", err)
	}
}

func TestRemoveLockFileMissingCreatesNothing(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "x.lock")
	removed, err := removeLockFile(context.Background(), path, func() bool { return true })
	if err != nil || removed {
		t.Fatalf("removed = %v, err = %v", removed, err)
	}
	if _, err := os.Lstat(path); !os.IsNotExist(err) {
		t.Fatalf("remove created the file: %v", err)
	}
}

func TestRemoveLockFileGivesUpAtDeadline(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "x.lock")
	unlock, err := lockFile(context.Background(), path)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()
	removed, err := removeLockFile(ctx, path, func() bool { return true })
	if removed || !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("removed = %v, err = %v", removed, err)
	}
	unlock()
	time.Sleep(20 * time.Millisecond) // the abandoned wait is granted and released
	if _, err := os.Stat(path); err != nil {
		t.Fatalf("held lock must stay: %v", err)
	}
}

func TestRemoveSessionLocks(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	store, err := NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	const gone, kept = "qm-gone", "qm-kept"
	for _, id := range []string{gone, kept} {
		for _, path := range store.SessionLockPaths(id) {
			if err := os.WriteFile(path, nil, 0o644); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := os.WriteFile(filepath.Join(root, kept+".json"), []byte(`{"session_id":"qm-kept"}`), 0o644); err != nil {
		t.Fatal(err)
	}

	removed, err := store.RemoveSessionLocks(t.Context(), gone, time.Time{})
	if err != nil || len(removed) != 4 {
		t.Fatalf("removed = %v, err = %v", removed, err)
	}
	if left := store.ExistingSessionLocks(gone, time.Time{}); len(left) != 0 {
		t.Fatalf("left: %v", left)
	}
	removed, err = store.RemoveSessionLocks(t.Context(), kept, time.Time{})
	if err != nil || len(removed) != 0 {
		t.Fatalf("a session with a manifest lost locks: %v, %v", removed, err)
	}
	if left := store.ExistingSessionLocks(kept, time.Time{}); len(left) != 4 {
		t.Fatalf("left: %v", left)
	}
	if removed, err := store.RemoveSessionLocks(t.Context(), "qm-never", time.Time{}); err != nil || len(removed) != 0 {
		t.Fatalf("removed = %v, err = %v", removed, err)
	}
	if left := store.ExistingSessionLocks("qm-never", time.Time{}); len(left) != 0 {
		t.Fatalf("removal created locks: %v", left)
	}
}

func TestRemoveSessionLocksKeepsYoungFiles(t *testing.T) {
	t.Parallel()
	store, err := NewStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	paths := store.SessionLockPaths("qm-a")
	old := time.Now().Add(-48 * time.Hour)
	for i, p := range paths {
		if err := os.WriteFile(p, nil, 0o644); err != nil {
			t.Fatal(err)
		}
		if i < 2 {
			if err := os.Chtimes(p, old, old); err != nil {
				t.Fatal(err)
			}
		}
	}
	cutoff := time.Now().Add(-24 * time.Hour)
	if got := store.ExistingSessionLocks("qm-a", cutoff); len(got) != 2 {
		t.Fatalf("dry listing = %v, want the two old files", got)
	}
	removed, err := store.RemoveSessionLocks(t.Context(), "qm-a", cutoff)
	if err != nil || len(removed) != 2 {
		t.Fatalf("removed = %v, err = %v", removed, err)
	}
	if left := store.ExistingSessionLocks("qm-a", time.Time{}); len(left) != 2 {
		t.Fatalf("young files must stay: %v", left)
	}
}
