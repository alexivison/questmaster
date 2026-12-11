package codexnative

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestRunOwnsServerLifetime(t *testing.T) {
	t.Parallel()
	for _, mode := range []string{"tui-exits", "server-exits", "cancel"} {
		t.Run(mode, func(t *testing.T) {
			t.Parallel()
			dir := runtimeFixture(t)
			ctx, cancel := context.WithTimeout(t.Context(), 8*time.Second)
			defer cancel()
			command := launcherFixture(dir, mode)
			if mode == "cancel" {
				go func() {
					ticker := time.NewTicker(10 * time.Millisecond)
					defer ticker.Stop()
					for {
						select {
						case <-ctx.Done():
							return
						case <-ticker.C:
							if _, err := os.Stat(filepath.Join(dir, "tui.json")); err == nil {
								cancel()
								return
							}
						}
					}
				}()
			}
			err := Run(ctx, Options{Binary: "example-codex", RuntimeDir: dir, Config: []string{`model="example-model"`}, Args: []string{"resume", "example-thread"}, In: strings.NewReader(""), Out: io.Discard, Err: io.Discard, command: command})
			if mode == "tui-exits" && err != nil {
				t.Fatal(err)
			}
			if mode != "tui-exits" && err == nil {
				t.Fatal("unexpected success")
			}
			if _, err := os.Stat(filepath.Join(dir, SocketName)); !os.IsNotExist(err) {
				t.Fatalf("socket retained: %v", err)
			}
			if _, err := os.Stat(filepath.Join(dir, "server-stopped")); err != nil {
				t.Fatalf("server not reaped: %v", err)
			}
			data, err := os.ReadFile(filepath.Join(dir, "tui.json"))
			if err != nil {
				t.Fatal(err)
			}
			if !strings.Contains(string(data), "--remote") || !strings.Contains(string(data), "example-worker") || !strings.Contains(string(data), "example-model") {
				t.Fatalf("TUI context = %s", data)
			}
		})
	}
}

func TestRunCancelsBeforeSocketReadiness(t *testing.T) {
	t.Parallel()
	dir := runtimeFixture(t)
	ctx, cancel := context.WithTimeout(t.Context(), 8*time.Second)
	defer cancel()
	done := make(chan error, 1)
	go func() {
		done <- Run(ctx, Options{Binary: "example-codex", RuntimeDir: dir, command: launcherFixture(dir, "server-never-ready")})
	}()
	ticker := time.NewTicker(10 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case err := <-done:
			t.Fatalf("supervisor exited before cancellation: %v", err)
		case <-ctx.Done():
			t.Fatal("server did not start")
		case <-ticker.C:
			if _, err := os.Stat(filepath.Join(dir, "server-waiting")); err != nil {
				continue
			}
			cancel()
			select {
			case err := <-done:
				if !errors.Is(err, context.Canceled) || !strings.Contains(err.Error(), "Codex app-server startup") {
					t.Fatalf("startup cancellation: %v", err)
				}
			case <-time.After(8 * time.Second):
				t.Fatal("supervisor did not stop after cancellation")
			}
			if _, err := os.Stat(filepath.Join(dir, "tui.json")); !os.IsNotExist(err) {
				t.Fatalf("TUI started before socket readiness: %v", err)
			}
			if _, err := os.Stat(filepath.Join(dir, "server-stopped")); err != nil {
				t.Fatalf("server not reaped: %v", err)
			}
			return
		}
	}
}

func TestWaitSocketHonorsDeadlineAndValidation(t *testing.T) {
	t.Parallel()
	t.Run("deadline", func(t *testing.T) {
		t.Parallel()
		ctx, cancel := context.WithTimeout(t.Context(), 30*time.Millisecond)
		defer cancel()
		if err := waitSocket(ctx, runtimeFixture(t), &child{done: make(chan struct{})}); !errors.Is(err, context.DeadlineExceeded) {
			t.Fatalf("waiting without a socket: %v", err)
		}
	})
	t.Run("invalid socket", func(t *testing.T) {
		t.Parallel()
		dir := runtimeFixture(t)
		if err := os.WriteFile(filepath.Join(dir, SocketName), []byte("example"), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := waitSocket(t.Context(), dir, &child{done: make(chan struct{})}); err == nil || !strings.Contains(err.Error(), "Codex app-server socket must be owner-only") {
			t.Fatalf("waiting with an invalid socket: %v", err)
		}
	})
}

func TestRunRecoversStaleSocket(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name          string
		alias, exists bool
	}{
		{name: "missing-target", alias: true},
		{name: "stale-target", alias: true, exists: true},
		{name: "stale-direct-socket", exists: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			dir := runtimeFixture(t)
			path := filepath.Join(dir, SocketName)
			target := path
			if tc.alias {
				targetDir := runtimeFixture(t)
				target = filepath.Join(targetDir, SocketName)
				if !tc.exists {
					// After reboot, even the temporary socket directory may be gone.
					if err := os.RemoveAll(targetDir); err != nil {
						t.Fatal(err)
					}
				}
				if err := os.Symlink(target, path); err != nil {
					t.Fatal(err)
				}
			}
			if tc.exists {
				staleSocket(t, target)
			}
			ctx, cancel := context.WithTimeout(t.Context(), 8*time.Second)
			defer cancel()
			if err := Run(ctx, Options{Binary: "example-codex", RuntimeDir: dir, Args: []string{"resume", "example-thread"}, command: launcherFixture(dir, "tui-exits")}); err != nil {
				t.Fatal(err)
			}
			if tc.alias && tc.exists {
				if _, err := os.Lstat(target); err != nil {
					t.Fatalf("launcher changed the socket behind the alias: %v", err)
				}
			}
		})
	}
}

func TestRunPreservesSocketWithLiveOwner(t *testing.T) {
	t.Parallel()
	dir := runtimeFixture(t)
	path := filepath.Join(dir, SocketName)
	target := filepath.Join(runtimeFixture(t), SocketName)
	privateListener(t, target)
	if err := os.Symlink(target, path); err != nil {
		t.Fatal(err)
	}
	opts := Options{Binary: "example-codex", RuntimeDir: dir, command: func(string, ...string) *exec.Cmd {
		t.Fatal("launcher tried to start a second app-server")
		return nil
	}}
	if err := Run(t.Context(), opts); err == nil || !strings.Contains(err.Error(), "refusing a second owner") {
		t.Fatalf("Run with a live socket: %v", err)
	}
	if got, err := os.Readlink(path); err != nil || got != target {
		t.Fatalf("live socket alias changed: %q, %v", got, err)
	}
}

func TestRunPreservesUnexpectedSocketEntry(t *testing.T) {
	t.Parallel()
	dir := runtimeFixture(t)
	path := filepath.Join(dir, SocketName)
	if err := os.WriteFile(path, []byte("example"), 0o600); err != nil {
		t.Fatal(err)
	}
	opts := Options{Binary: "example-codex", RuntimeDir: dir, command: func(string, ...string) *exec.Cmd {
		t.Fatal("launcher reached Codex with an invalid socket entry")
		return nil
	}}
	if err := Run(t.Context(), opts); err == nil || !strings.Contains(err.Error(), "validate Codex app-server socket") {
		t.Fatalf("Run with a regular file at the socket path: %v", err)
	}
	if data, err := os.ReadFile(path); err != nil || string(data) != "example" {
		t.Fatalf("unexpected socket entry changed: %q, %v", data, err)
	}
}

func TestRunRefusesSecondSupervisorBeforeSocketPublication(t *testing.T) {
	t.Parallel()
	dir := runtimeFixture(t)
	ctx, cancel := context.WithTimeout(t.Context(), 8*time.Second)
	defer cancel()
	opts := Options{Binary: "example-codex", RuntimeDir: dir, Args: []string{"resume", "example-thread"}}
	duplicate := opts
	duplicate.command = func(string, ...string) *exec.Cmd {
		t.Fatal("second supervisor reached Codex during the first launch")
		return nil
	}
	launch := launcherFixture(dir, "tui-exits")
	opts.command = func(binary string, args ...string) *exec.Cmd {
		if args[0] == "app-server" {
			if err := Run(ctx, duplicate); err == nil || !strings.Contains(err.Error(), "supervisor is already running") {
				t.Fatalf("Run while the first supervisor is starting: %v", err)
			}
		}
		return launch(binary, args...)
	}
	if err := Run(ctx, opts); err != nil {
		t.Fatal(err)
	}
}

// staleSocket leaves an owner-only socket file that nothing listens on, as a
// crashed app-server does. A listener closed in this process is not the same:
// a child that a parallel test forks while the listener is open keeps the
// socket connectable until it execs, so the probe sees a live owner and Run
// refuses. A socket that was never listening refuses connections whoever
// holds its descriptor.
func staleSocket(t *testing.T, path string) {
	t.Helper()
	fd, err := syscall.Socket(syscall.AF_UNIX, syscall.SOCK_STREAM, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(fd)
	if err := syscall.Bind(fd, &syscall.SockaddrUnix{Name: path}); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, 0o600); err != nil {
		t.Fatal(err)
	}
}

func privateListener(t *testing.T, path string) *net.UnixListener {
	t.Helper()
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	if err := os.Chmod(path, 0o600); err != nil {
		t.Fatal(err)
	}
	return listener
}

func launcherFixture(dir, mode string) func(string, ...string) *exec.Cmd {
	return func(_ string, args ...string) *exec.Cmd {
		cmd := exec.Command(os.Args[0], append([]string{"-test.run=^TestCodexLauncherHelper$", "--"}, args...)...)
		cmd.Env = append(os.Environ(), "QM_CODEX_HELPER=1", "QM_CODEX_HELPER_DIR="+dir, "QM_CODEX_HELPER_MODE="+mode, "QUESTMASTER_SESSION=example-worker")
		return cmd
	}
}

func TestRunKeepsRemoteResumePermissionsOnServer(t *testing.T) {
	t.Parallel()
	for _, resuming := range []bool{false, true} {
		name := "new"
		if resuming {
			name = "resume"
		}
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			dir := runtimeFixture(t)
			settings := []string{`approval_policy="never"`, `sandbox_mode="danger-full-access"`, `model="example-model"`, `model_reasoning_effort="high"`, `developer_instructions="example role"`}
			var args []string
			if resuming {
				args = []string{"resume", "example-thread"}
			}
			command := launcherFixture(dir, "tui-exits")
			ctx, cancel := context.WithTimeout(t.Context(), 8*time.Second)
			defer cancel()
			if err := Run(ctx, Options{Binary: "example-codex", RuntimeDir: dir, Config: settings, Args: args, In: strings.NewReader(""), Out: io.Discard, Err: io.Discard, command: command}); err != nil {
				t.Fatal(err)
			}
			serverData, err := os.ReadFile(filepath.Join(dir, "server.json"))
			if err != nil {
				t.Fatal(err)
			}
			var serverArgs []string
			if err := json.Unmarshal(serverData, &serverArgs); err != nil {
				t.Fatal(err)
			}
			tuiData, err := os.ReadFile(filepath.Join(dir, "tui.json"))
			if err != nil {
				t.Fatal(err)
			}
			var tui struct{ Args []string }
			if err := json.Unmarshal(tuiData, &tui); err != nil {
				t.Fatal(err)
			}
			for i, setting := range settings {
				if !strings.Contains(strings.Join(serverArgs, " "), setting) {
					t.Errorf("server lost setting %q", setting)
				}
				wantTUI := !resuming || i >= 2
				if got := strings.Contains(strings.Join(tui.Args, " "), setting); got != wantTUI {
					t.Errorf("TUI setting %q present=%v, want %v", setting, got, wantTUI)
				}
			}
		})
	}
}

// writeFileAtomic publishes data under path in one step. A test that waits for a
// helper's file to exist then never reads it between its creation and its write.
func writeFileAtomic(path string, data []byte) error {
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func TestCodexLauncherHelper(t *testing.T) {
	if os.Getenv("QM_CODEX_HELPER") != "1" {
		return
	}
	dir, mode := os.Getenv("QM_CODEX_HELPER_DIR"), os.Getenv("QM_CODEX_HELPER_MODE")
	args := os.Args
	if strings.Contains(strings.Join(args, " "), "app-server --listen") {
		data, _ := json.Marshal(args)
		if err := writeFileAtomic(filepath.Join(dir, "server.json"), data); err != nil {
			os.Exit(7)
		}
		// Publish readiness only after termination handling and the private
		// socket umask are in place, as Codex's guarded rendezvous does.
		signals := make(chan os.Signal, 1)
		signal.Notify(signals, syscall.SIGTERM)
		if mode == "server-never-ready" {
			if err := os.WriteFile(filepath.Join(dir, "server-waiting"), []byte("yes"), 0o600); err != nil {
				os.Exit(9)
			}
			<-signals
			_ = os.WriteFile(filepath.Join(dir, "server-stopped"), []byte("yes"), 0o600)
			return
		}
		if strings.HasPrefix(mode, "idle-server") {
			// A headless test serves the socket itself, in process; this child is only
			// the process the launcher supervises. It exits when asked, or on SIGTERM.
			// The test can stop the launcher before this process runs, so it says when
			// termination handling is in place.
			if err := os.WriteFile(filepath.Join(dir, "server-up"), []byte("yes"), 0o600); err != nil {
				os.Exit(10)
			}
			ticker := time.NewTicker(10 * time.Millisecond)
			defer ticker.Stop()
			for {
				select {
				case <-signals:
					_ = os.WriteFile(filepath.Join(dir, "server-stopped"), []byte("yes"), 0o600)
					return
				case <-ticker.C:
					if _, err := os.Stat(filepath.Join(dir, "server-exit")); err == nil {
						return
					}
				}
			}
		}
		syscall.Umask(0o077)
		listener, err := net.Listen("unix", filepath.Join(dir, SocketName))
		if err != nil {
			os.Exit(2)
		}
		if err := os.Chmod(filepath.Join(dir, SocketName), 0o600); err != nil {
			os.Exit(6)
		}
		defer listener.Close()
		conn, err := listener.Accept()
		if err != nil {
			os.Exit(3)
		}
		conn.Close()
		if mode == "server-exits" {
			// Let the TUI start before ending its owner.
			deadline := time.NewTimer(3 * time.Second)
			defer deadline.Stop()
			ticker := time.NewTicker(10 * time.Millisecond)
			defer ticker.Stop()
			for {
				if _, err := os.Stat(filepath.Join(dir, "tui.json")); err == nil {
					break
				}
				select {
				case <-ticker.C:
				case <-deadline.C:
					os.Exit(4)
				}
			}
		} else {
			<-signals
		}
		_ = os.WriteFile(filepath.Join(dir, "server-stopped"), []byte("yes"), 0o600)
		return
	}
	data, _ := json.Marshal(map[string]any{"args": args, "worker": os.Getenv("QUESTMASTER_SESSION")})
	if err := writeFileAtomic(filepath.Join(dir, "tui.json"), data); err != nil {
		os.Exit(5)
	}
	if strings.Contains(strings.Join(args, " "), " resume ") && (strings.Contains(strings.Join(args, " "), "approval_policy=") || strings.Contains(strings.Join(args, " "), "sandbox_mode=")) {
		_, _ = os.Stderr.WriteString("Permission overrides are not supported when resuming a remote task.\n")
		os.Exit(8)
	}
	if mode != "tui-exits" && mode != "idle-server-tui-exits" {
		signals := make(chan os.Signal, 1)
		signal.Notify(signals, syscall.SIGTERM)
		<-signals
	}
}
