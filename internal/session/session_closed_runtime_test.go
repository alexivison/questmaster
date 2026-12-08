//go:build linux || darwin

package session

import (
	"os"
	"path/filepath"
	"syscall"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

// closedSessionWithRuntime registers a stopped session on the test server with
// a runtime directory holding one file.
func closedSessionWithRuntime(t *testing.T, svc *Service, id string) string {
	t.Helper()
	createTestManifest(t, svc.Store, id, "work", t.TempDir(), "")
	dir := state.NewRuntimeDir(svc.Store.Root(), id)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "session-name"), []byte(id), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := svc.Store.Update(id, func(m *state.Manifest) {
		m.TmuxServer = "test_named"
		m.RuntimeDir = dir
	}); err != nil {
		t.Fatal(err)
	}
	return dir
}

func TestSessionClosedKeepsRuntimeDirALauncherHolds(t *testing.T) {
	svc, _, _ := routedService(t)
	id := "qm-launcher-stopping"
	dir := closedSessionWithRuntime(t, svc, id)
	// What a stopping launcher holds: an exclusive flock on the directory.
	held, err := os.OpenFile(dir, os.O_RDONLY|syscall.O_DIRECTORY, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer held.Close()
	if err := syscall.Flock(int(held.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		t.Fatal(err)
	}
	if err := svc.SessionClosed(t.Context(), "test_named", id); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(dir); err != nil {
		t.Fatalf("SessionClosed removed a runtime directory whose launcher is still stopping: %v", err)
	}
	if _, err := svc.Store.Read(id); err != nil {
		t.Fatalf("manifest after close: %v", err)
	}
	// Once the launcher has let go, a later close (or delete or prune) removes it.
	held.Close()
	if err := svc.SessionClosed(t.Context(), "test_named", id); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		t.Fatalf("runtime directory not removed once free: %v", err)
	}
}

func TestSessionClosedLeavesNoLockForDeletedSession(t *testing.T) {
	svc, _, _ := routedService(t)
	id := "qm-already-deleted"
	if err := svc.SessionClosed(t.Context(), "test_named", id); err != nil {
		t.Fatal(err)
	}
	matches, _ := filepath.Glob(filepath.Join(svc.Store.Root(), id+".*"))
	if len(matches) != 0 {
		t.Fatalf("SessionClosed left %v for a session with no manifest", matches)
	}
}
