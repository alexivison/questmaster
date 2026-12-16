//go:build linux || darwin

package agent

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

// headlessPiMessage is a send to a headless Pi worker whose messaging socket does
// not exist, so its inbox is never ready. identity answers PaneIdentity and counts
// its calls.
func headlessPiMessage(t *testing.T, identity func(context.Context) (int, string, error)) (InboxMessage, *atomic.Int32, string) {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "qm-wait-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	if err := os.Chmod(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	var calls atomic.Int32
	return InboxMessage{
		Manifest: state.Manifest{
			SessionID: filepath.Base(dir), RuntimeDir: dir, // a runtime dir is named for its session
			Agents: []state.AgentManifest{{Name: "pi", Role: "agent", Mode: state.ModeHeadless}},
		},
		PaneIdentity: func(ctx context.Context) (int, string, error) {
			calls.Add(1)
			return identity(ctx)
		},
		Text:      "hello",
		InboxWait: 3 * time.Second,
	}, &calls, dir
}

// exitedPID is the pid of a process that has run and been reaped.
func exitedPID(t *testing.T) int {
	t.Helper()
	cmd := exec.Command("true")
	if err := cmd.Run(); err != nil {
		t.Fatal(err)
	}
	return cmd.Process.Pid
}

func requireNotRunning(t *testing.T, err error, within time.Duration, started time.Time) {
	t.Helper()
	if !errors.Is(err, ErrWorkerNotRunning) {
		t.Fatalf("err = %v, want ErrWorkerNotRunning", err)
	}
	if errors.Is(err, ErrInboxUnavailable) {
		t.Errorf("err = %v; a headless worker has no keystroke fallback, so it must not read as an unavailable inbox", err)
	}
	if elapsed := time.Since(started); elapsed > within {
		t.Errorf("failed after %s, want at once (under %s), not after the inbox wait", elapsed, within)
	}
}

// A send to a headless worker whose launcher has exited fails at once. It used to
// poll the inbox for the whole wait (five seconds by default) and only then fail,
// and a send to every worker of a master paid that for each dead one.
func TestHeadlessSendToAnExitedLauncherFailsAtOnce(t *testing.T) {
	t.Run("a pid no process has", func(t *testing.T) {
		dead := exitedPID(t)
		msg, calls, _ := headlessPiMessage(t, func(context.Context) (int, string, error) { return dead, "qm-wait-worker:@1.%1", nil })
		started := time.Now()
		err := piSpec.Runtime.Send(t.Context(), msg)
		requireNotRunning(t, err, time.Second, started)
		if n := calls.Load(); n != 1 {
			t.Errorf("the pane was resolved %d times, want once", n)
		}
	})

	t.Run("a pane tmux reports with no process", func(t *testing.T) {
		msg, _, _ := headlessPiMessage(t, func(context.Context) (int, string, error) {
			return 0, "", fmt.Errorf("pane identity: %w", tmux.ErrPaneExited)
		})
		started := time.Now()
		err := piSpec.Runtime.Send(t.Context(), msg)
		requireNotRunning(t, err, time.Second, started)
	})

	t.Run("claude, whose readiness needs the pane too", func(t *testing.T) {
		cfg, err := os.MkdirTemp("/tmp", "qm-wait-cfg-")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { os.RemoveAll(cfg) })
		if err := os.Mkdir(filepath.Join(cfg, "sessions"), 0o700); err != nil {
			t.Fatal(err)
		}
		t.Setenv("CLAUDE_CONFIG_DIR", cfg)
		msg, _, _ := headlessPiMessage(t, func(context.Context) (int, string, error) {
			return 0, "", fmt.Errorf("pane identity: %w", tmux.ErrPaneExited)
		})
		msg.Manifest.Agents[0].Name = "claude"
		started := time.Now()
		err = claudeSpec.Runtime.Send(t.Context(), msg)
		requireNotRunning(t, err, time.Second, started)
	})

	t.Run("the error says how to restart the worker", func(t *testing.T) {
		dead := exitedPID(t)
		msg, _, _ := headlessPiMessage(t, func(context.Context) (int, string, error) { return dead, "qm-wait-worker:@1.%1", nil })
		err := piSpec.Runtime.Send(t.Context(), msg)
		if err == nil || !containsAll(err.Error(), "not running", "questmaster session continue "+msg.Manifest.SessionID) {
			t.Fatalf("err = %v", err)
		}
	})
}

// bindPrivate binds a Unix socket with owner-only permissions at a temporary name
// and returns publish, which moves it to path in one step. net.Listen leaves the
// socket at the umask's permissions until a Chmod, and a sender that sees it in
// that window refuses it; the Pi extension avoids the window by binding under a
// 0077 umask, which a test cannot set for the whole process.
func bindPrivate(path string) (listener net.Listener, publish func() error, err error) {
	tmp := path + ".bind"
	if listener, err = net.Listen("unix", tmp); err != nil {
		return nil, nil, err
	}
	if err = os.Chmod(tmp, 0o600); err != nil {
		listener.Close()
		return nil, nil, err
	}
	return listener, func() error { return os.Rename(tmp, path) }, nil
}

// The wait is for a launcher that is still starting: while its process lives, the
// send waits for the inbox, resolving the pane once and not once a poll.
func TestHeadlessSendStillWaitsForALiveLauncher(t *testing.T) {
	live := os.Getpid()
	msg, calls, dir := headlessPiMessage(t, func(context.Context) (int, string, error) { return live, "qm-wait-worker:@1.%1", nil })
	sock := filepath.Join(dir, "pi.sock")
	opened := make(chan struct{})
	go func() {
		time.Sleep(450 * time.Millisecond)
		listener, publish, err := bindPrivate(sock)
		if err != nil {
			return
		}
		t.Cleanup(func() { listener.Close() })
		// The inbox opens when the socket is published, so the test is told first.
		close(opened)
		if err := publish(); err != nil {
			return
		}
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			conn.Close()
		}
	}()
	started := time.Now()
	if err := piSpec.Runtime.waitForHeadlessInbox(t.Context(), msg); err != nil {
		t.Fatalf("waitForHeadlessInbox = %v, want it to wait for the inbox", err)
	}
	select {
	case <-opened:
	default:
		t.Fatal("returned before the inbox opened")
	}
	if elapsed := time.Since(started); elapsed < 400*time.Millisecond || elapsed > 2*time.Second {
		t.Errorf("returned after %s, want soon after the inbox opened at about 450ms, and not at the %s bound", elapsed, msg.InboxWait)
	}
	if n := calls.Load(); n != 1 {
		t.Errorf("the pane was resolved %d times over several polls, want once", n)
	}
}

// A launcher that is alive but never opens its inbox still gets the bounded wait,
// and the send then reports why it is not taking messages.
func TestHeadlessSendToALiveLauncherThatNeverOpensItsInboxWaitsThenFails(t *testing.T) {
	live := os.Getpid()
	msg, _, _ := headlessPiMessage(t, func(context.Context) (int, string, error) { return live, "qm-wait-worker:@1.%1", nil })
	msg.InboxWait = 300 * time.Millisecond
	started := time.Now()
	err := piSpec.Runtime.Send(t.Context(), msg)
	if err == nil || errors.Is(err, ErrWorkerNotRunning) {
		t.Fatalf("err = %v, want the inbox refusal of a live launcher", err)
	}
	if elapsed := time.Since(started); elapsed < 250*time.Millisecond {
		t.Errorf("failed after %s, want the %s wait for a launcher that is still starting", elapsed, msg.InboxWait)
	}
}

// A launcher that exits while a send waits for it ends the wait at the next poll.
func TestHeadlessSendEndsTheWaitWhenTheLauncherExits(t *testing.T) {
	child := exec.Command("sleep", "30")
	if err := child.Start(); err != nil {
		t.Fatal(err)
	}
	pid := child.Process.Pid
	reaped := make(chan struct{})
	go func() {
		defer close(reaped)
		time.Sleep(300 * time.Millisecond)
		_ = child.Process.Kill()
		_ = child.Wait() // reaped: a zombie still answers signal 0
	}()
	t.Cleanup(func() { <-reaped })
	msg, _, _ := headlessPiMessage(t, func(context.Context) (int, string, error) { return pid, "qm-wait-worker:@1.%1", nil })
	msg.InboxWait = 10 * time.Second
	started := time.Now()
	err := piSpec.Runtime.Send(t.Context(), msg)
	requireNotRunning(t, err, 3*time.Second, started)
	if elapsed := time.Since(started); elapsed < 250*time.Millisecond {
		t.Errorf("failed after %s, before the launcher exited", elapsed)
	}
}

// PinPane asks once, and a failure is not kept: a later call asks again.
func TestPinPane(t *testing.T) {
	var calls int
	var fail bool
	msg := InboxMessage{PaneIdentity: func(context.Context) (int, string, error) {
		calls++
		if fail {
			return 0, "", errors.New("tmux hiccup")
		}
		return 42, "qm-1:@1.%1", nil
	}}.PinPane()

	fail = true
	if _, _, err := msg.PaneIdentity(t.Context()); err == nil {
		t.Fatal("a failure was swallowed")
	}
	fail = false
	for range 3 {
		pid, canonical, err := msg.PaneIdentity(t.Context())
		if err != nil || pid != 42 || canonical != "qm-1:@1.%1" {
			t.Fatalf("PaneIdentity = %d, %q, %v", pid, canonical, err)
		}
	}
	if calls != 2 {
		t.Errorf("PaneIdentity ran %d times, want the failure and one success", calls)
	}
	if got := (InboxMessage{}).PinPane(); got.PaneIdentity != nil {
		t.Error("pinning a message with no identity invented one")
	}
}

func containsAll(s string, parts ...string) bool {
	for _, part := range parts {
		if !strings.Contains(s, part) {
			return false
		}
	}
	return true
}
