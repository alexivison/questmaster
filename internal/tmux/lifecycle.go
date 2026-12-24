package tmux

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strconv"
	"strings"

	"github.com/alexivison/questmaster/internal/config"
)

// HasSession returns true if the named tmux session exists.
// Returns (false, nil) for genuine "session not found" and (false, error) for
// transport failures (connection refused, no server running, etc.).
func (c *Client) HasSession(ctx context.Context, sessionID string) (bool, error) {
	_, err := c.runner.Run(ctx, "has-session", "-t", SessionTarget(sessionID))
	if err != nil {
		var exitErr *ExitError
		if errors.As(err, &exitErr) && !exitErr.IsConnectionError() {
			return false, nil
		}
		return false, fmt.Errorf("has-session %s: %w", sessionID, err)
	}
	return true, nil
}

// EnsureSessionRunning checks that a tmux session exists and returns a
// descriptive error if it does not. The label (e.g. "worker", "master") is
// included in the error message for context.
func (c *Client) EnsureSessionRunning(ctx context.Context, sessionID, label string) error {
	alive, err := c.HasSession(ctx, sessionID)
	if err != nil {
		return fmt.Errorf("check %s session: %w", label, err)
	}
	if !alive {
		return fmt.Errorf("%s session %q is not running", label, sessionID)
	}
	return nil
}

// KillSession destroys a tmux session. Returns nil if the session does not exist.
// Propagates transport errors (permission denied, lost server) so callers don't
// delete manifests for sessions that are still alive but temporarily inaccessible.
func (c *Client) KillSession(ctx context.Context, sessionID string) error {
	_, err := c.runner.Run(ctx, "kill-session", "-t", SessionTarget(sessionID))
	if err != nil {
		var exitErr *ExitError
		if errors.As(err, &exitErr) && !exitErr.IsConnectionError() {
			return nil
		}
		return fmt.Errorf("kill-session %s: %w", sessionID, err)
	}
	return nil
}

// NewSession creates a detached tmux session, sized like the caller's own
// client when the caller runs in a pane on this server, and returns the ID of
// its one pane. Callers target that ID: the window and pane indexes depend on
// the server's base-index and pane-base-index.
func (c *Client) NewSession(ctx context.Context, name, windowName, cwd string) (string, error) {
	args := []string{"new-session", "-d", "-P", "-F", "#{pane_id}", "-s", name}
	if windowName != "" {
		args = append(args, "-n", windowName)
	}
	if client, ok, err := c.callerClient(ctx); err == nil && ok && client.width > 0 && client.height > 0 {
		args = append(args, "-x", strconv.Itoa(client.width), "-y", strconv.Itoa(client.height))
	}
	args = append(args, "-c", cwd)
	out, err := c.runner.Run(ctx, args...)
	if err != nil {
		return "", fmt.Errorf("new-session %s: %w", name, err)
	}
	pane := strings.TrimSpace(out)
	if !paneIDPattern.MatchString(pane) {
		return "", fmt.Errorf("new-session %s: reported pane %q, not a pane ID", name, pane)
	}
	return pane, nil
}

// tmuxClient is one attached tmux client.
type tmuxClient struct {
	width, height int
}

// callerSession returns the session of the pane this process runs in, when
// that pane is on the client's server. TMUX and TMUX_PANE describe the server
// the caller runs in, which need not be this one: pane %3 there is a different
// pane here. ok is false outside tmux and inside another server.
func (c *Client) callerSession(ctx context.Context) (string, bool, error) {
	pane := os.Getenv("TMUX_PANE")
	socket, _, _ := strings.Cut(os.Getenv("TMUX"), ",")
	if pane == "" || socket == "" {
		return "", false, nil
	}
	out, err := c.runner.Run(ctx, "display-message", "-t", pane, "-p", "#{socket_path}\t#{pane_id}\t#{session_name}")
	if err != nil {
		var exitErr *ExitError
		if errors.As(err, &exitErr) && !exitErr.IsConnectionError() {
			return "", false, nil
		}
		return "", false, fmt.Errorf("find caller pane %s: %w", pane, err)
	}
	// display-message prints empty pane fields for a pane it cannot find.
	fields := strings.Split(out, "\t")
	if len(fields) != 3 || canonicalTmuxSocket(fields[0]) != canonicalTmuxSocket(socket) || fields[1] != pane || fields[2] == "" {
		return "", false, nil
	}
	return fields[2], true, nil
}

func canonicalTmuxSocket(path string) string {
	if path == "/private/tmp" {
		return "/tmp"
	}
	if strings.HasPrefix(path, "/private/tmp/") {
		return "/tmp/" + strings.TrimPrefix(path, "/private/tmp/")
	}
	return path
}

// callerClient returns the client tmux treats as the caller's: the most
// recently active client showing the caller's session. Commands run with
// TMUX_PANE stripped, so tmux cannot find it on its own.
func (c *Client) callerClient(ctx context.Context) (tmuxClient, bool, error) {
	session, ok, err := c.callerSession(ctx)
	if err != nil || !ok {
		return tmuxClient{}, false, err
	}
	out, err := c.runner.Run(ctx, "list-clients", "-t", SessionTarget(session),
		"-F", "#{client_activity}\t#{client_name}\t#{client_width}\t#{client_height}")
	if err != nil {
		return tmuxClient{}, false, fmt.Errorf("list clients of %s: %w", session, err)
	}
	var best tmuxClient
	bestActivity := int64(-1)
	for _, line := range strings.Split(out, "\n") {
		fields := strings.Split(line, "\t")
		if len(fields) != 4 || fields[1] == "" {
			continue
		}
		activity, err := strconv.ParseInt(fields[0], 10, 64)
		if err != nil || activity <= bestActivity {
			continue
		}
		width, _ := strconv.Atoi(fields[2])
		height, _ := strconv.Atoi(fields[3])
		best, bestActivity = tmuxClient{width: width, height: height}, activity
	}
	return best, bestActivity >= 0, nil
}

// RespawnPane kills the current process in a pane and starts a new one in cwd.
//
// The command changes into cwd itself instead of relying on -c alone: a tmux
// server whose own working directory has been deleted (a removed worktree, for
// example) starts every new pane in that deleted directory and ignores -c.
func (c *Client) RespawnPane(ctx context.Context, target, cwd, cmd string) error {
	if cwd != "" {
		cmd = "cd -- " + config.ShellQuote(cwd) + " || exit 1; " + cmd
	}
	_, err := c.runner.Run(ctx, "respawn-pane", "-k", "-t", target, "-c", cwd, cmd)
	if err != nil {
		return fmt.Errorf("respawn-pane %s: %w", target, err)
	}
	return nil
}

// NewWindow opens a window named name in a session, starting in cwd and running
// command, and returns the new window's ID. The window closes when command exits.
func (c *Client) NewWindow(ctx context.Context, session, name, cwd, command string) (string, error) {
	out, err := c.runner.Run(ctx, "new-window", "-P", "-F", "#{window_id}", "-t", SessionTarget(session), "-n", name, "-c", cwd, command)
	if err != nil {
		return "", fmt.Errorf("new-window in %s: %w", session, err)
	}
	return strings.TrimSpace(out), nil
}

// SelectPaneTitle sets a pane's title via select-pane -T.
func (c *Client) SelectPaneTitle(ctx context.Context, target, title string) error {
	_, err := c.runner.Run(ctx, "select-pane", "-t", target, "-T", title)
	if err != nil {
		return fmt.Errorf("select-pane title %s: %w", target, err)
	}
	return nil
}

// SetManagedPaneTitle keeps the Questmaster title in the pane border even when
// the program later changes tmux's native pane_title with an OSC sequence.
// Preserve the effective border format so existing tmux styling and the
// native title of other panes in this window continue to work.
func (c *Client) SetManagedPaneTitle(ctx context.Context, target, title string) error {
	const option = "@questmaster_title"
	const visibleTitle = "#{?#{==:#{@questmaster_title},},#{pane_title},#{@questmaster_title}}"

	format, err := c.runner.Run(ctx, "display-message", "-t", target, "-p", "#{pane-border-format}")
	if err != nil {
		return fmt.Errorf("read pane border format for %s: %w", target, err)
	}
	if err := c.SetPaneOption(ctx, target, option, title); err != nil {
		return err
	}
	if !strings.Contains(format, "#{@questmaster_title}") {
		if strings.Contains(format, "#{pane_title}") {
			format = strings.ReplaceAll(format, "#{pane_title}", visibleTitle)
		} else if format == "" {
			format = "#{?#{==:#{@questmaster_title},},,#{@questmaster_title}}"
		} else {
			format += "#{?#{==:#{@questmaster_title},},, #{@questmaster_title}}"
		}
		if err := c.SetPaneOption(ctx, target, "pane-border-format", format); err != nil {
			// Older tmux versions only accept this option at window scope.
			if fallbackErr := c.SetWindowOption(ctx, target, "pane-border-format", format); fallbackErr != nil {
				return errors.Join(err, fallbackErr)
			}
		}
	}
	return c.SelectPaneTitle(ctx, target, title)
}

// SetPaneOption sets a pane option (-p).
func (c *Client) SetPaneOption(ctx context.Context, target, key, value string) error {
	_, err := c.runner.Run(ctx, "set-option", "-p", "-t", target, key, value)
	if err != nil {
		return fmt.Errorf("set pane option %s on %s: %w", key, target, err)
	}
	return nil
}

// SetWindowOption sets a window option (-w).
func (c *Client) SetWindowOption(ctx context.Context, target, key, value string) error {
	_, err := c.runner.Run(ctx, "set-option", "-w", "-t", target, key, value)
	if err != nil {
		return fmt.Errorf("set window option %s on %s: %w", key, target, err)
	}
	return nil
}

// SetSessionOption sets a session option.
func (c *Client) SetSessionOption(ctx context.Context, session, key, value string) error {
	_, err := c.runner.Run(ctx, "set-option", "-t", SessionTarget(session), key, value)
	if err != nil {
		return fmt.Errorf("set session option %s on %s: %w", key, session, err)
	}
	return nil
}

// SetEnvironment sets a session environment variable.
func (c *Client) SetEnvironment(ctx context.Context, session, key, value string) error {
	_, err := c.runner.Run(ctx, "set-environment", "-t", SessionTarget(session), key, value)
	if err != nil {
		return fmt.Errorf("set-environment %s in %s: %w", key, session, err)
	}
	return nil
}

// UnsetEnvironment removes a variable from one session's environment. There is
// no global form: the global environment belongs to every session on the server.
func (c *Client) UnsetEnvironment(ctx context.Context, session, key string) error {
	_, err := c.runner.Run(ctx, "set-environment", "-t", SessionTarget(session), "-u", key)
	if err != nil {
		var exitErr *ExitError
		if errors.As(err, &exitErr) {
			return nil
		}
		return fmt.Errorf("unset-environment %s: %w", key, err)
	}
	return nil
}

// SessionName returns the session of the pane this process runs in. It fails
// outside tmux and inside a pane on another server.
func (c *Client) SessionName(ctx context.Context) (string, error) {
	session, ok, err := c.callerSession(ctx)
	if err != nil {
		return "", fmt.Errorf("session name: %w", err)
	}
	if !ok {
		return "", errors.New("session name: not running in a pane on Questmaster's tmux server")
	}
	return session, nil
}
