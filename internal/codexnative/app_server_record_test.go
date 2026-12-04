//go:build linux || darwin

package codexnative

import (
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// startFakeAppServer starts the test helper as an app-server in dir, and stops it at
// the end of the test. The mode decides whether it serves the socket.
func startFakeAppServer(t *testing.T, dir, mode string) *child {
	t.Helper()
	server, err := startChild(launcherFixture(dir, mode)("example-codex", "app-server", "--listen", "unix://"+filepath.Join(dir, SocketName)))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { server.stop(false) })
	return server
}

// startListeningAppServer starts a fake app-server that serves the socket in dir, and
// returns once the socket answers, as a launcher's server does before it is recorded.
func startListeningAppServer(t *testing.T, dir string) *child {
	t.Helper()
	server := startFakeAppServer(t, dir, "tui-exits")
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	if err := waitSocket(ctx, dir, server); err != nil {
		t.Fatal(err)
	}
	return server
}

// exitedProcess returns the PID of a process that has exited and been reaped.
func exitedProcess(t *testing.T) int {
	t.Helper()
	cmd := exec.Command(os.Args[0], "-test.run=^$")
	if err := cmd.Run(); err != nil {
		t.Fatal(err)
	}
	return cmd.Process.Pid
}

func waitForPath(t *testing.T, path string) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for {
		if _, err := os.Stat(path); err == nil {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("%s never appeared", path)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func waitForServerExit(t *testing.T, server *child) {
	t.Helper()
	select {
	case <-server.done:
	case <-time.After(10 * time.Second):
		t.Fatal("app-server still running")
	}
}

func writeRawAppServerRecord(t *testing.T, dir string, data []byte) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, appServerRecordName), data, 0o600); err != nil {
		t.Fatal(err)
	}
}

func writeAppServerRecord(t *testing.T, dir string, pid int, identity string) {
	t.Helper()
	data, err := json.Marshal(appServerRecord{PID: pid, Identity: identity})
	if err != nil {
		t.Fatal(err)
	}
	writeRawAppServerRecord(t, dir, data)
}

func assertNoAppServerRecord(t *testing.T, dir string) {
	t.Helper()
	if _, err := os.Lstat(filepath.Join(dir, appServerRecordName)); !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("app-server record still present: %v", err)
	}
}

func TestAppServerIdentityFollowsTheProcess(t *testing.T) {
	t.Parallel()
	dir := runtimeFixture(t)
	server := startFakeAppServer(t, dir, "idle-server")
	waitForPath(t, filepath.Join(dir, "server-up"))
	pid := server.cmd.Process.Pid
	first, alive, err := processIdentity(t.Context(), pid)
	if err != nil || !alive {
		t.Fatalf("identity of a running app-server: %q, alive %v, %v", first, alive, err)
	}
	second, _, err := processIdentity(t.Context(), pid)
	if err != nil || second != first {
		t.Fatalf("identity changed between reads: %q, %q, %v", first, second, err)
	}
	if err := recordAppServer(t.Context(), dir, pid); err != nil {
		t.Fatal(err)
	}
	rec, err := readAppServerRecord(dir)
	if err != nil || rec != (appServerRecord{PID: pid, Identity: first}) {
		t.Fatalf("record = %+v, %v; want pid %d with the identity read above", rec, err, pid)
	}
}

func TestRecordAppServerRefusesAnExitedProcess(t *testing.T) {
	t.Parallel()
	dir := runtimeFixture(t)
	if err := recordAppServer(t.Context(), dir, exitedProcess(t)); err == nil {
		t.Fatal("recorded a process that had exited")
	}
	assertNoAppServerRecord(t, dir)
}

func TestReclaimStopsRecordedAppServer(t *testing.T) {
	t.Parallel()
	dir := runtimeFixture(t)
	server := startFakeAppServer(t, dir, "idle-server")
	waitForPath(t, filepath.Join(dir, "server-up"))
	if err := recordAppServer(t.Context(), dir, server.cmd.Process.Pid); err != nil {
		t.Fatal(err)
	}
	if err := reclaimAppServer(t.Context(), dir); err != nil {
		t.Fatal(err)
	}
	if processExists(server.cmd.Process.Pid) {
		t.Fatal("recorded app-server still running after reclaim")
	}
	waitForServerExit(t, server)
	if _, err := os.Stat(filepath.Join(dir, "server-stopped")); err != nil {
		t.Fatalf("app-server did not handle SIGTERM: %v", err)
	}
	assertNoAppServerRecord(t, dir)
}

func TestReclaimLeavesUnverifiedAppServerRunning(t *testing.T) {
	t.Parallel()
	dir := runtimeFixture(t)
	server := startFakeAppServer(t, dir, "idle-server")
	waitForPath(t, filepath.Join(dir, "server-up"))
	writeAppServerRecord(t, dir, server.cmd.Process.Pid, "identity-of-another-process")
	if err := reclaimAppServer(t.Context(), dir); err != nil {
		t.Fatal(err)
	}
	if !processExists(server.cmd.Process.Pid) {
		t.Fatal("reclaim signalled a process whose identity did not match")
	}
	assertNoAppServerRecord(t, dir)
}

func TestReclaimDropsRecordsItCannotVerify(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name  string
		write func(t *testing.T, dir string)
	}{
		{"exited process", func(t *testing.T, dir string) { writeAppServerRecord(t, dir, exitedProcess(t), "identity") }},
		{"malformed", func(t *testing.T, dir string) { writeRawAppServerRecord(t, dir, []byte("not json")) }},
		{"init", func(t *testing.T, dir string) { writeAppServerRecord(t, dir, 1, "identity") }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			dir := runtimeFixture(t)
			tc.write(t, dir)
			if err := reclaimAppServer(t.Context(), dir); err != nil {
				t.Fatal(err)
			}
			assertNoAppServerRecord(t, dir)
		})
	}
}

func TestRunStopsAppServerLeftByEarlierLauncher(t *testing.T) {
	t.Parallel()
	dir := runtimeFixture(t)
	orphan := startListeningAppServer(t, dir)
	if err := recordAppServer(t.Context(), dir, orphan.cmd.Process.Pid); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 8*time.Second)
	defer cancel()
	err := Run(ctx, Options{Binary: "example-codex", RuntimeDir: dir, Args: []string{"resume", "example-thread"}, command: launcherFixture(dir, "tui-exits")})
	if err != nil {
		t.Fatalf("Run after an earlier launcher died: %v", err)
	}
	waitForServerExit(t, orphan)
	assertNoAppServerRecord(t, dir)
}

func TestRunLeavesUnverifiedAppServerRunning(t *testing.T) {
	t.Parallel()
	dir := runtimeFixture(t)
	orphan := startListeningAppServer(t, dir)
	writeAppServerRecord(t, dir, orphan.cmd.Process.Pid, "identity-of-another-process")
	ctx, cancel := context.WithTimeout(t.Context(), 8*time.Second)
	defer cancel()
	err := Run(ctx, Options{Binary: "example-codex", RuntimeDir: dir, Args: []string{"resume", "example-thread"}, command: func(string, ...string) *exec.Cmd {
		t.Fatal("launcher tried to start a second app-server")
		return nil
	}})
	if err == nil || !strings.Contains(err.Error(), "refusing a second owner") {
		t.Fatalf("Run over an unverified live app-server: %v", err)
	}
	if !processExists(orphan.cmd.Process.Pid) {
		t.Fatal("Run stopped an app-server it could not verify")
	}
	assertNoAppServerRecord(t, dir)
}
