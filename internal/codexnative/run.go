//go:build linux || darwin

package codexnative

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
)

// defaultLockWait is how long a launcher waits for a previous one to let go of the
// runtime directory: its app-server gets a termination grace before it is killed.
const defaultLockWait = 15 * time.Second

// Options carries the session's existing configuration and terminal into the
// app-server owner and the TUI attached to it.
type Options struct {
	Binary, RuntimeDir string
	Config, Args       []string
	In                 io.Reader
	Out, Err           io.Writer

	// Headless runs the worker without a TUI: the launcher drives the thread
	// itself and starts the TUI only when a jump asks for it (headless.go). The
	// fields below apply only then; Args is the TUI's, used for a non-headless run.
	Headless bool
	// SessionID is the Questmaster session whose manifest records the mode, the
	// thread, and the model and effort Codex reports. Store reads and writes it.
	SessionID string
	Store     *state.Store
	// ResumeID is the Codex thread to resume, empty for a new one.
	ResumeID string
	// Prompt is the first user turn.
	Prompt string
	// Report sends text to the worker's master as a report. The launcher uses it
	// to pass on a question; nil only logs the question.
	Report func(ctx context.Context, text string) error
	// RecordThinking appends a reasoning summary to the worker's feed.
	RecordThinking func(text string, at time.Time) error
	// RecordStatus records a turn that failed on the worker's feed and row.
	RecordStatus func(text string, at time.Time) error
	// ClosedMidTurn is called once, when a stop signal (the pane closing) ends the
	// launcher while a turn is running: the work in flight is lost, and the empty
	// pane shows nothing of it. nil does nothing.
	ClosedMidTurn func()

	command         func(string, ...string) *exec.Cmd
	lockWait        time.Duration   // tests shorten these two
	reconnectDelays []time.Duration // the wait before each attempt to replace a lost connection
}

// Run supervises exactly one app-server. It does not start or modify Codex's
// shared daemon. A foreground TUI runs on it, and either child exiting stops the
// other; a headless worker has no TUI until a jump, and the app-server alone
// decides how long it lives.
func Run(ctx context.Context, opts Options) error {
	enabled, err := Enabled(opts.RuntimeDir)
	if err != nil {
		return err
	}
	if !enabled || opts.Binary == "" {
		return errors.New("managed Codex requires a prepared native runtime and binary")
	}
	path, err := SocketPath(opts.RuntimeDir)
	if err != nil {
		return err
	}
	ctx, cancel := signal.NotifyContext(ctx, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer cancel()
	// Keep one supervisor in charge from before socket publication until
	// both children and the socket have been cleaned up.
	release, err := lockRuntimeDir(ctx, opts)
	if err != nil {
		return err
	}
	defer release()
	// A launcher that died without stopping its app-server left it holding the socket.
	if err := reclaimAppServer(ctx, opts.RuntimeDir); err != nil {
		return err
	}
	if err := clearStaleSocket(ctx, opts.RuntimeDir, path); err != nil {
		return err
	}
	logFile, err := os.OpenFile(filepath.Join(opts.RuntimeDir, "codex-server.log"), os.O_CREATE|os.O_TRUNC|os.O_WRONLY|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return err
	}
	defer logFile.Close()
	if err := logFile.Chmod(0o600); err != nil {
		return err
	}
	log := &boundedLog{out: logFile, remaining: 1 << 20}
	if opts.command == nil {
		opts.command = exec.Command
	}
	var configArgs []string
	for _, setting := range opts.Config {
		configArgs = append(configArgs, "-c", setting)
	}
	serverArgs := append([]string{"app-server", "--listen", "unix://" + path}, configArgs...)
	serverCmd := opts.command(opts.Binary, serverArgs...)
	serverCmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	serverCmd.Stdout, serverCmd.Stderr = log, log
	server, err := startChild(serverCmd)
	if err != nil {
		return fmt.Errorf("start Codex app-server: %w", err)
	}
	// Registered before the stop, so the record goes after the process does.
	defer removeAppServerRecord(opts.RuntimeDir, server.cmd.Process.Pid)
	defer func() { _ = clearStaleSocket(context.Background(), opts.RuntimeDir, path) }()
	defer server.stop(true)
	readyCtx, readyCancel := context.WithTimeout(ctx, 10*time.Second)
	defer readyCancel()
	if err := waitSocket(readyCtx, opts.RuntimeDir, server); err != nil {
		return fmt.Errorf("Codex app-server startup: %w; see codex-server.log in the session runtime", err)
	}
	// Best effort: without a record, a later Continue refuses a live socket, as before.
	_ = recordAppServer(ctx, opts.RuntimeDir, server.cmd.Process.Pid)
	startTUI := func(args []string) (*child, error) {
		tuiCmd := opts.command(opts.Binary, tuiArgv(opts.Config, path, args)...)
		tuiCmd.Stdin, tuiCmd.Stdout, tuiCmd.Stderr = opts.In, opts.Out, opts.Err
		return startChild(tuiCmd)
	}
	if opts.Headless {
		return runHeadless(ctx, opts, server, startTUI)
	}
	tui, err := startTUI(opts.Args)
	if err != nil {
		return fmt.Errorf("start Codex TUI: %w", err)
	}
	defer tui.stop(false)
	return superviseTUI(ctx, server, tui)
}

// tuiArgv is the TUI's command line: the session's settings, the connection to
// the app-server, then args (resume, and a first prompt).
func tuiArgv(config []string, socket string, args []string) []string {
	resuming := len(args) > 0 && args[0] == "resume"
	var argv []string
	for _, setting := range config {
		key, _, _ := strings.Cut(setting, "=")
		// Codex rejects CLI permission overrides when resuming a remote task.
		// The app-server retains these settings as the owner of the session.
		if resuming && (strings.TrimSpace(key) == "approval_policy" || strings.TrimSpace(key) == "sandbox_mode") {
			continue
		}
		argv = append(argv, "-c", setting)
	}
	argv = append(argv, "--remote", "unix://"+socket)
	return append(argv, args...)
}

// lockRuntimeDir takes the runtime directory's lock. A headless launcher waits for
// a previous one still stopping its app-server, so a Continue right after a stop
// starts the new launcher instead of dying on the old one's lock. A TUI worker's
// supervisor is refused at once; it does not need the launcher's control socket, so
// its runtime directory may be too long for one.
func lockRuntimeDir(ctx context.Context, opts Options) (release func(), err error) {
	if opts.Headless {
		wait := opts.lockWait
		if wait == 0 {
			wait = defaultLockWait
		}
		release, err := launcher.Lock(ctx, opts.RuntimeDir, wait)
		if err != nil {
			return nil, fmt.Errorf("Codex app-server supervisor: %w", err)
		}
		return release, nil
	}
	dir, err := os.OpenFile(opts.RuntimeDir, os.O_RDONLY|syscall.O_DIRECTORY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return nil, fmt.Errorf("open Codex runtime directory: %w", err)
	}
	if err := syscall.Flock(int(dir.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		dir.Close()
		if errors.Is(err, syscall.EWOULDBLOCK) {
			return nil, errors.New("Codex app-server supervisor is already running for this session")
		}
		return nil, fmt.Errorf("lock Codex runtime directory: %w", err)
	}
	return func() { dir.Close() }, nil
}

// clearStaleSocket removes only the runtime entry after a missing target or a
// refused connection. Codex manages the physical socket behind an alias.
func clearStaleSocket(ctx context.Context, dir, path string) error {
	entry, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("inspect Codex app-server socket: %w", err)
	}
	socket, err := resolveSocket(dir)
	if err == nil {
		probe, cancel := context.WithTimeout(ctx, time.Second)
		conn, err := (&net.Dialer{}).DialContext(probe, "unix", socket)
		cancel()
		if err == nil {
			conn.Close()
			return errors.New("Codex app-server socket already exists; refusing a second owner")
		}
		if !errors.Is(err, syscall.ECONNREFUSED) && !errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("probe Codex app-server socket: %w", err)
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("validate Codex app-server socket: %w", err)
	}
	current, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("recheck Codex app-server socket: %w", err)
	}
	if !os.SameFile(entry, current) {
		return errors.New("Codex app-server socket changed during recovery")
	}
	if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("remove stale Codex app-server socket: %w", err)
	}
	return nil
}

type child struct {
	cmd  *exec.Cmd
	done chan struct{}
	err  error
}

func startChild(cmd *exec.Cmd) (*child, error) {
	cmd.WaitDelay = 2 * time.Second
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	c := &child{cmd: cmd, done: make(chan struct{})}
	go func() { c.err = cmd.Wait(); close(c.done) }()
	return c, nil
}

func (c *child) stop(group bool) {
	select {
	case <-c.done:
		return
	default:
	}
	stop := func(sig syscall.Signal) {
		if group {
			_ = syscall.Kill(-c.cmd.Process.Pid, sig)
		} else {
			_ = c.cmd.Process.Signal(sig)
		}
	}
	stop(syscall.SIGTERM)
	timer := time.NewTimer(2 * time.Second)
	defer timer.Stop()
	select {
	case <-c.done:
	case <-timer.C:
		stop(syscall.SIGKILL)
		<-c.done
	}
}

func waitSocket(ctx context.Context, dir string, server *child) error {
	// Pace checks during the bounded startup window without leaving the TUI
	// waiting long after the socket becomes ready.
	ticker := time.NewTicker(5 * time.Millisecond)
	defer ticker.Stop()
	for {
		path, err := resolveSocket(dir)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		if err == nil {
			conn, err := (&net.Dialer{}).DialContext(ctx, "unix", path)
			if err == nil {
				conn.Close()
				return nil
			}
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-server.done:
			return fmt.Errorf("server exited: %v", server.err)
		case <-ticker.C:
		}
	}
}

type boundedLog struct {
	sync.Mutex
	out       io.Writer
	remaining int
}

func (w *boundedLog) Write(p []byte) (int, error) {
	w.Lock()
	defer w.Unlock()
	n := len(p)
	if len(p) > w.remaining {
		p = p[:w.remaining]
	}
	written, err := w.out.Write(p)
	w.remaining -= written
	return n, err
}
