package tmux

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"sync"
	"testing"
	"time"
)

const (
	// WindowWorkspace is the window index recorded for a session's agent and
	// searched first by role lookups. It is a preference, never a target: a
	// server with base-index 1 numbers that window 1, role lookups then search
	// every window, and launch targets the pane ID new-session reports.
	WindowWorkspace = 0

	// DefaultSendTimeout bounds one whole Send, lock wait to the look after Enter.
	DefaultSendTimeout = 3 * time.Second
	// commandPipeWait bounds waits for output pipes inherited by a detached
	// tmux server or pane process after the tmux client has exited.
	commandPipeWait = 500 * time.Millisecond

	// PaneRoleOption is the tmux user-option key storing a pane's questmaster role.
	PaneRoleOption = "@party_role"
	// PaneRemainOnExit is the tmux pane option that keeps panes alive after exit.
	PaneRemainOnExit = "remain-on-exit"
	// PaneBorderStatusOption is the tmux window option controlling pane border status.
	PaneBorderStatusOption = "pane-border-status"
	// PaneBorderStatusTop positions the pane border status at the top.
	PaneBorderStatusTop = "top"

	// Pane role values stored under PaneRoleOption.
	RoleAgent = "agent"
	RoleShell = "shell"
)

// SessionTarget returns the exact tmux target for a session, "=session:". A
// bare name matches by prefix (has-session -t qm-1 finds qm-12 once qm-1 is
// gone), and "=session" without the colon fails in commands whose -t names a
// pane, such as set-option, set-hook and respawn-pane.
func SessionTarget(sessionID string) string {
	return "=" + sessionID + ":"
}

// PaneTarget returns the exact tmux target "=session:window.pane".
func PaneTarget(sessionID string, windowIdx, paneIdx int) string {
	return fmt.Sprintf("=%s:%d.%d", sessionID, windowIdx, paneIdx)
}

// Pane represents a tmux pane with its role metadata.
type Pane struct {
	SessionName string
	WindowIndex int
	PaneIndex   int
	Role        string // PaneRoleOption value
}

// Target returns the tmux target string for this pane.
func (p Pane) Target() string {
	return PaneTarget(p.SessionName, p.WindowIndex, p.PaneIndex)
}

// SendResult represents the outcome of a send-keys attempt. Submitted is true once
// the text and Enter were typed into the pane. Unconfirmed is then why the look at the
// input box could not show that the text went, or "" when it did (or no look was asked for).
type SendResult struct {
	Submitted   bool
	Unconfirmed string
	Target      string
	Err         error
}

// Runner runs tmux commands on one server and returns stdout. Server is the
// production Runner; tests pass fakes.
type Runner interface {
	Run(ctx context.Context, args ...string) (string, error)
}

// InputRunner is a Runner that can also hand a command its stdin. Paste needs it:
// load-buffer reads a large text from stdin, which a command-line argument cannot carry
// (tmux limits a command to about 16 KB).
type InputRunner interface {
	Runner
	RunInput(ctx context.Context, stdin string, args ...string) (string, error)
}

// Server selects one tmux server. Every command it runs names that server
// with -L or -S, and the command's environment drops TMUX, TMUX_PANE and
// TMUX_TMPDIR: they describe the caller's own server, which need not be this
// one. Build one with DefaultServer or SocketServer.
type Server struct {
	flag         string // "-L" names a label in tmux's socket directory; "-S" a socket path
	name         string
	configFiles  []string
	selectionErr error
}

// Label returns the selected -L name, or the private socket path for -S tests.
func (s Server) Label() string { return s.name }

var _ InputRunner = Server{}

// DefaultServer is the server new Questmaster sessions run on. Callers must
// supply both startup config paths so any direct client can safely start it.
func DefaultServer(config, enforced string) Server {
	label, err := EffectiveLabel()
	if err != nil {
		return Server{flag: "-L", name: "invalid", selectionErr: err}
	}
	server, err := NamedServerLabel(label, config, enforced)
	if err != nil {
		return Server{flag: "-L", name: label, selectionErr: err}
	}
	return server
}

// EffectiveLabel resolves the dedicated server label. The override is for
// isolated development and tests; an invalid value is always an error.
func EffectiveLabel() (string, error) {
	label, set := os.LookupEnv("QUESTMASTER_TMUX_LABEL")
	if !set {
		return "questmaster", nil
	}
	if err := ValidateNamedLabel(label); err != nil {
		return "", fmt.Errorf("invalid QUESTMASTER_TMUX_LABEL %q: %w", label, err)
	}
	return label, nil
}

// ValidateNamedLabel accepts an explicit dedicated-server label. Routing a
// recorded session must never consult QUESTMASTER_TMUX_LABEL.
func ValidateNamedLabel(label string) error {
	if label == "default" || len(label) == 0 || len(label) > 32 {
		return fmt.Errorf("invalid named tmux label %q", label)
	}
	for i := 0; i < len(label); i++ {
		c := label[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '-') {
			return fmt.Errorf("invalid named tmux label %q", label)
		}
	}
	return nil
}

// NamedServer selects Questmaster's dedicated server with the user config
// followed by the enforced settings.
func NamedServer(config, enforced string) (Server, error) {
	label, err := EffectiveLabel()
	if err != nil {
		return Server{}, err
	}
	return NamedServerLabel(label, config, enforced)
}

// NamedServerLabel addresses a recorded label, independently of the current
// development override. It is used only by the routing provider.
func NamedServerLabel(label, config, enforced string) (Server, error) {
	if err := ValidateNamedLabel(label); err != nil {
		return Server{}, err
	}
	if config == "" || enforced == "" {
		return Server{}, fmt.Errorf("named tmux server requires both config files")
	}
	return Server{flag: "-L", name: label, configFiles: []string{config, enforced}}, nil
}

// SocketServer selects the server listening on socket. Tests use it with a
// private socket.
func SocketServer(socket string) Server {
	return Server{flag: "-S", name: socket}
}

// SocketServerWithConfig selects a private socket with startup config files.
// It is useful when validating a configuration without selecting a named server.
func SocketServerWithConfig(socket string, files ...string) Server {
	return Server{flag: "-S", name: socket, configFiles: append([]string(nil), files...)}
}

func (s Server) validationError() error {
	if s.selectionErr != nil {
		return s.selectionErr
	}
	if s.flag != "-L" {
		return nil
	}
	if err := ValidateNamedLabel(s.name); err != nil {
		return err
	}
	if len(s.configFiles) != 2 || s.configFiles[0] == "" || s.configFiles[1] == "" {
		return fmt.Errorf("named tmux server %q requires both config files", s.name)
	}
	return nil
}

// Command returns a tmux command on this server. Attach runs one directly so
// tmux gets the terminal, so it does not force UTF-8: that would change what
// the user's terminal receives. Run builds on command with -u.
func (s Server) Command(ctx context.Context, args ...string) *exec.Cmd {
	return s.command(ctx, false, args)
}

// command builds the tmux command. utf8 adds -u, which makes tmux a UTF-8
// client whatever the locale. Without it a client in the C locale rewrites
// control characters in its output to "_", tabs included, and every reader that
// splits on a tab misparses.
func (s Server) command(ctx context.Context, utf8 bool, args []string) *exec.Cmd {
	argv := []string{}
	if utf8 {
		argv = append(argv, "-u")
	}
	argv = append(argv, s.flag, s.name)
	for _, file := range s.configFiles {
		argv = append(argv, "-f", file)
	}
	cmd := exec.CommandContext(ctx, "tmux", append(argv, args...)...)
	if err := s.validationError(); err != nil {
		cmd.Err = err
		cmd.Path = "/questmaster-invalid-tmux-server-selection"
	} else if testing.Testing() && s.flag == "-L" {
		cmd.Path = "/questmaster-test-binary-refuses-named-tmux-server"
	}
	cmd.Dir = "/"
	cmd.Env = serverEnv(os.Environ())
	cmd.WaitDelay = commandPipeWait
	return cmd
}

// Run executes a tmux command on this server and returns its trimmed stdout.
// Wraps non-zero exits as *ExitError (with stderr) so callers can distinguish
// "session not found" from transport errors.
func (s Server) Run(ctx context.Context, args ...string) (string, error) {
	return s.RunInput(ctx, "", args...)
}

// RunInput is Run with stdin as the command's standard input.
func (s Server) RunInput(ctx context.Context, stdin string, args ...string) (string, error) {
	if err := s.validationError(); err != nil {
		return "", err
	}
	if testing.Testing() && s.flag == "-L" {
		return "", fmt.Errorf("tmux -L %s is forbidden in a test binary; use tmuxtest private -S sockets or an injected runner", s.name)
	}
	cmd := s.command(ctx, true, args)
	if stdin != "" {
		cmd.Stdin = strings.NewReader(stdin)
	}
	out, err := cmd.Output()
	if errors.Is(err, exec.ErrWaitDelay) {
		err = nil // the tmux client exited successfully; a child kept the pipe open
	}
	if err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			return "", &ExitError{
				Code:   exitErr.ExitCode(),
				Stderr: strings.TrimRight(string(exitErr.Stderr), "\n"),
			}
		}
		return "", err
	}
	return strings.TrimRight(string(out), "\n"), nil
}

// serverEnv drops the variables that route a tmux client to a server or socket
// directory other than the one the command names. TMUX would also make
// new-session refuse to nest.
func serverEnv(environ []string) []string {
	env := make([]string, 0, len(environ))
	for _, kv := range environ {
		switch key, _, _ := strings.Cut(kv, "="); key {
		case "TMUX", "TMUX_PANE", "TMUX_TMPDIR", "QUESTMASTER_SESSION", "QUESTMASTER_TMUX_SERVER", "QUESTMASTER_TMUX_LABEL", "QUESTMASTER_RUNTIME_DIR":
			continue
		}
		env = append(env, kv)
	}
	return env
}

// ExitError indicates a tmux command ran but exited with a non-zero status.
// This distinguishes "tmux ran but failed" from "tmux binary not found".
// Stderr is captured so callers can distinguish "session not found" from
// transport errors (connection refused, no server running, etc.).
type ExitError struct {
	Code   int
	Stderr string
}

func (e *ExitError) Error() string {
	if e.Stderr != "" {
		return fmt.Sprintf("tmux exited with status %d: %s", e.Code, e.Stderr)
	}
	return fmt.Sprintf("tmux exited with status %d", e.Code)
}

// IsConnectionError returns true if the error indicates an active tmux
// transport failure (permission denied, server crash) rather than the
// benign "no tmux server exists yet" case. The distinction matters because
// "no server" is functionally equivalent to "session not found", while a
// real transport failure (e.g. socket with wrong permissions) should not be
// silently treated as "session stopped".
func (e *ExitError) IsConnectionError() bool {
	s := e.Stderr
	if strings.Contains(s, "lost server") {
		return true
	}
	if strings.Contains(s, "error connecting") && !strings.Contains(s, "No such file or directory") {
		return true
	}
	return false
}

// Client provides typed tmux operations on one server.
type Client struct {
	runner      Runner
	SendTimeout time.Duration
	after       func(time.Duration) <-chan time.Time

	cacheMu              sync.Mutex
	listSessionsTTL      time.Duration
	listSessionsCachedAt time.Time
	listSessionsCached   []string
	listSessionsErr      error
}

// NewClient creates a Client that runs every command on server. Production
// passes DefaultServer(); tests pass a fake Runner.
func NewClient(server Runner) *Client {
	return &Client{runner: server, SendTimeout: DefaultSendTimeout, after: time.After}
}

// CacheListSessions enables a short-lived cache for the expensive tmux
// list-sessions call. Call ClearListSessionsCache when durable session state
// changes so push-driven refreshes still observe real changes promptly.
func (c *Client) CacheListSessions(ttl time.Duration) {
	if c == nil {
		return
	}
	c.cacheMu.Lock()
	defer c.cacheMu.Unlock()
	c.listSessionsTTL = ttl
	c.listSessionsCachedAt = time.Time{}
	c.listSessionsCached = nil
	c.listSessionsErr = nil
}

func (c *Client) ClearListSessionsCache() {
	if c == nil {
		return
	}
	c.cacheMu.Lock()
	c.listSessionsCachedAt = time.Time{}
	c.listSessionsCached = nil
	c.listSessionsErr = nil
	c.cacheMu.Unlock()
}

// RunBatch executes multiple tmux commands sequentially, stopping on the
// first error. Each element of cmds is a slice of args for one command.
// Returns the output of the last successful command (usually empty for
// set-option/select-pane).
func (c *Client) RunBatch(ctx context.Context, cmds ...[]string) (string, error) {
	var lastOut string
	for _, cmd := range cmds {
		out, err := c.runner.Run(ctx, cmd...)
		if err != nil {
			return "", err
		}
		lastOut = out
	}
	return lastOut, nil
}
