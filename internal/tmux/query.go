package tmux

import (
	"context"
	"errors"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"
)

var (
	// ErrRoleNotFound is returned when no pane matches the requested role.
	ErrRoleNotFound = errors.New("role not found")
	// ErrRoleAmbiguous is returned when multiple panes match the requested role.
	ErrRoleAmbiguous = errors.New("ambiguous role: multiple panes match")
)

// ListSessions returns the names of all live tmux sessions.
// Returns an empty slice when tmux exits non-zero because no server or session
// exists. Propagates transport failures, missing binaries, and cancellation.
func (c *Client) ListSessions(ctx context.Context) ([]string, error) {
	if sessions, err, ok := c.cachedListSessions(); ok {
		return sessions, err
	}
	out, err := c.runner.Run(ctx, "list-sessions", "-F", "#{session_name}")
	if err != nil {
		var exitErr *ExitError
		if errors.As(err, &exitErr) {
			if !exitErr.IsConnectionError() {
				c.storeListSessionsCache(nil, nil)
				return nil, nil //nolint:nilnil
			}
		}
		err = fmt.Errorf("list sessions: %w", err)
		c.storeListSessionsCache(nil, err)
		return nil, err
	}
	if out == "" {
		c.storeListSessionsCache(nil, nil)
		return nil, nil //nolint:nilnil
	}
	sessions := strings.Split(out, "\n")
	c.storeListSessionsCache(sessions, nil)
	return sessions, nil
}

// ListSessionsStatus preserves whether the server exists. Inventory must not
// interpret a failed connection as an empty server.
func (c *Client) ListSessionsStatus(ctx context.Context) ([]string, bool, error) {
	out, err := c.runner.Run(ctx, "list-sessions", "-F", "#{session_name}")
	if err != nil {
		var exitErr *ExitError
		if errors.As(err, &exitErr) {
			stderr := exitErr.Stderr
			if strings.Contains(stderr, "no server running") ||
				(strings.Contains(stderr, "No such file or directory") && strings.Contains(stderr, "error connecting")) {
				return nil, false, nil
			}
		}
		return nil, false, fmt.Errorf("list sessions: %w", err)
	}
	if out == "" {
		return nil, true, nil
	}
	sessions := strings.Split(out, "\n")
	for _, name := range sessions {
		if name == "" || strings.ContainsAny(name, "\r\t") {
			return nil, false, fmt.Errorf("malformed list-sessions output")
		}
	}
	return sessions, true, nil
}

func (c *Client) cachedListSessions() ([]string, error, bool) {
	if c == nil {
		return nil, nil, false
	}
	c.cacheMu.Lock()
	defer c.cacheMu.Unlock()
	if c.listSessionsTTL <= 0 || c.listSessionsCachedAt.IsZero() {
		return nil, nil, false
	}
	if time.Since(c.listSessionsCachedAt) > c.listSessionsTTL {
		return nil, nil, false
	}
	return append([]string(nil), c.listSessionsCached...), c.listSessionsErr, true
}

func (c *Client) storeListSessionsCache(sessions []string, err error) {
	if c == nil {
		return
	}
	c.cacheMu.Lock()
	defer c.cacheMu.Unlock()
	if c.listSessionsTTL <= 0 {
		return
	}
	c.listSessionsCachedAt = time.Now()
	c.listSessionsCached = append([]string(nil), sessions...)
	c.listSessionsErr = err
}

// SessionInfo holds basic metadata about a live tmux session.
type SessionInfo struct {
	Name string
	Cwd  string
}

// ListSessionDetails returns name and active-pane CWD for all live sessions.
func (c *Client) ListSessionDetails(ctx context.Context) ([]SessionInfo, error) {
	out, err := c.runner.Run(ctx, "list-sessions", "-F", "#{session_name}\t#{pane_current_path}")
	if err != nil {
		var exitErr *ExitError
		if errors.As(err, &exitErr) {
			return nil, nil //nolint:nilnil
		}
		return nil, fmt.Errorf("list session details: %w", err)
	}
	if out == "" {
		return nil, nil //nolint:nilnil
	}
	lines := strings.Split(out, "\n")
	infos := make([]SessionInfo, 0, len(lines))
	for _, line := range lines {
		name, cwd, _ := strings.Cut(line, "\t")
		if name == "" {
			continue
		}
		infos = append(infos, SessionInfo{Name: name, Cwd: cwd})
	}
	return infos, nil
}

// ListPanes returns all panes in a session across all windows with their role metadata.
func (c *Client) ListPanes(ctx context.Context, sessionID string) ([]Pane, error) {
	out, err := c.runner.Run(ctx,
		"list-panes", "-s", "-t", SessionTarget(sessionID),
		"-F", "#{window_index} #{pane_index} #{"+PaneRoleOption+"}",
	)
	if err != nil {
		return nil, fmt.Errorf("list panes for %s: %w", sessionID, err)
	}
	if out == "" {
		return nil, nil //nolint:nilnil
	}
	return parsePanes(sessionID, out)
}

// ListAllPanes returns panes across all live sessions with their role metadata.
func (c *Client) ListAllPanes(ctx context.Context) ([]Pane, error) {
	out, err := c.runner.Run(ctx,
		"list-panes", "-a",
		"-F", "#{session_name}\t#{window_index} #{pane_index} #{"+PaneRoleOption+"}",
	)
	if err != nil {
		var exitErr *ExitError
		if errors.As(err, &exitErr) {
			return nil, nil //nolint:nilnil
		}
		return nil, fmt.Errorf("list all panes: %w", err)
	}
	if out == "" {
		return nil, nil //nolint:nilnil
	}
	return parseAllPanes(out)
}

// ResolveRole finds the pane with the given @party_role using window-aware lookup.
// If preferredWindow >= 0, that window is searched first; duplicate roles across
// different windows are allowed. Ambiguity is only reported when multiple panes
// share the role within the same searched scope.
// Pass preferredWindow < 0 to search all windows without preference.
func (c *Client) ResolveRole(ctx context.Context, sessionID, role string, preferredWindow int) (string, error) {
	panes, err := c.ListPanes(ctx, sessionID)
	if err != nil {
		return "", err
	}

	return resolveRole(panes, role, preferredWindow, sessionID)
}

// PaneStatus is one pane's ID and whether the process in it has exited. A
// pane with remain-on-exit stays, dead, after its process ends.
type PaneStatus struct {
	ID   string
	Dead bool
	// Exit says how a dead pane's process ended: "exit 17" or "signal 9". tmux
	// before 3.7 reports a pane dead once its terminal closes, so for a moment
	// this can be unknown.
	Exit string
}

// RolePane returns the status of the session's one pane tagged role. It
// returns ErrRoleNotFound when no pane has the role and ErrRoleAmbiguous when
// more than one does.
func (c *Client) RolePane(ctx context.Context, sessionID, role string) (PaneStatus, error) {
	out, err := c.runner.Run(ctx, "list-panes", "-s", "-t", SessionTarget(sessionID),
		"-F", "#{pane_id}\t#{pane_dead}\t#{pane_dead_status}\t#{pane_dead_signal}\t#{"+PaneRoleOption+"}")
	if err != nil {
		return PaneStatus{}, fmt.Errorf("list panes for %s: %w", sessionID, err)
	}
	var matches []PaneStatus
	for _, line := range strings.Split(out, "\n") {
		fields := strings.Split(line, "\t")
		if len(fields) != 5 || fields[4] != role {
			continue
		}
		if !paneIDPattern.MatchString(fields[0]) {
			return PaneStatus{}, fmt.Errorf("list panes for %s: invalid pane ID %q", sessionID, fields[0])
		}
		pane := PaneStatus{ID: fields[0], Dead: fields[1] == "1"}
		if pane.Dead {
			pane.Exit = paneExitText(fields[2], fields[3])
		}
		matches = append(matches, pane)
	}
	switch len(matches) {
	case 0:
		return PaneStatus{}, fmt.Errorf("%w: %q in session %s", ErrRoleNotFound, role, sessionID)
	case 1:
		return matches[0], nil
	default:
		return PaneStatus{}, fmt.Errorf("%w: %q found %d times in session %s", ErrRoleAmbiguous, role, len(matches), sessionID)
	}
}

// paneExitText says how a dead pane's process ended, from tmux's pane_dead_status
// and pane_dead_signal.
func paneExitText(status, signal string) string {
	switch {
	case status != "":
		return "exit " + status
	case signal != "":
		return "signal " + signal
	default:
		return "an unknown status"
	}
}

// AgentPane is one agent-role pane of a server-wide listing: the session it
// belongs to, its ID, and, for a dead pane, how its process ended and when.
type AgentPane struct {
	Session string
	PaneStatus
	// DeadAt is when the process exited, when tmux reports it (pane_dead_time);
	// zero when it does not.
	DeadAt time.Time
}

// ListAgentPanes lists, in one list-panes -a call, every pane on the server
// tagged with the agent role. A server that does not answer is an error, never
// an empty list.
func (c *Client) ListAgentPanes(ctx context.Context) ([]AgentPane, error) {
	out, err := c.runner.Run(ctx, "list-panes", "-a", "-F",
		"#{session_name}\t#{pane_id}\t#{pane_dead}\t#{pane_dead_status}\t#{pane_dead_signal}\t#{pane_dead_time}\t#{"+PaneRoleOption+"}")
	if err != nil {
		return nil, fmt.Errorf("list all panes: %w", err)
	}
	var panes []AgentPane
	for _, line := range strings.Split(out, "\n") {
		if line == "" {
			continue
		}
		fields := strings.Split(line, "\t")
		if len(fields) != 7 {
			return nil, fmt.Errorf("list all panes: malformed line %q", line)
		}
		if fields[6] != RoleAgent {
			continue
		}
		if !paneIDPattern.MatchString(fields[1]) {
			return nil, fmt.Errorf("list all panes: invalid pane ID %q", fields[1])
		}
		pane := AgentPane{Session: fields[0], PaneStatus: PaneStatus{ID: fields[1], Dead: fields[2] == "1"}}
		if pane.Dead {
			pane.Exit = paneExitText(fields[3], fields[4])
			if secs, err := strconv.ParseInt(fields[5], 10, 64); err == nil && secs > 0 {
				pane.DeadAt = time.Unix(secs, 0)
			}
		}
		panes = append(panes, pane)
	}
	return panes, nil
}

// ErrPaneExited is PaneIdentity's answer for a pane whose process has exited and
// which remains on exit: tmux reports no pid for it.
var ErrPaneExited = errors.New("the pane's process has exited")

func (c *Client) PaneIdentity(ctx context.Context, target string) (int, string, error) {
	out, err := c.runner.Run(ctx, "display-message", "-t", target, "-p", "#{pane_pid}\t#{session_name}:#{window_id}.#{pane_id}")
	if err != nil {
		return 0, "", fmt.Errorf("pane identity: %w", err)
	}
	pidText, canonical, ok := strings.Cut(out, "\t")
	if !ok || canonical == "" {
		return 0, "", fmt.Errorf("pane identity: invalid output %q", out)
	}
	if pidText == "" {
		return 0, "", fmt.Errorf("pane identity: %w", ErrPaneExited)
	}
	pid, err := strconv.Atoi(pidText)
	if err != nil || pid <= 0 {
		return 0, "", fmt.Errorf("pane identity: invalid pid %q", pidText)
	}
	return pid, canonical, nil
}

// RecentClientActivity conservatively treats any attached client's recent input as typing.
func (c *Client) RecentClientActivity(ctx context.Context, sessionID string, now time.Time, quiet time.Duration) (bool, error) {
	out, err := c.runner.Run(ctx, "list-clients", "-F", "#{client_session}\t#{client_activity}")
	if err != nil {
		var exitErr *ExitError
		if errors.As(err, &exitErr) && !exitErr.IsConnectionError() {
			return false, nil // no attached clients
		}
		return false, fmt.Errorf("list clients: %w", err)
	}
	for _, line := range strings.Split(out, "\n") {
		name, raw, ok := strings.Cut(line, "\t")
		if !ok || name != sessionID {
			continue
		}
		seconds, err := strconv.ParseInt(raw, 10, 64)
		if err != nil {
			return false, fmt.Errorf("invalid client activity %q: %w", raw, err)
		}
		if now.Sub(time.Unix(seconds, 0)) < quiet {
			return true, nil
		}
	}
	return false, nil
}

func resolveRole(panes []Pane, role string, preferredWindow int, sessionID string) (string, error) {
	// Search preferred window first when specified.
	if preferredWindow >= 0 {
		target, err := resolveInWindow(panes, role, preferredWindow, sessionID)
		if err == nil {
			return target, nil
		}
		if !errors.Is(err, ErrRoleNotFound) {
			return "", err
		}
		// Not found in preferred window — fall through to remaining windows.
	}

	// Search remaining windows in index order; the first matching window wins
	// unless that window has ambiguous panes for the role.
	windowMatches := groupByWindow(panes, role, preferredWindow)
	if len(windowMatches) == 0 {
		return "", fmt.Errorf("%w: %q in session %s", ErrRoleNotFound, role, sessionID)
	}
	// First window in sorted order decides: unique match returns, ambiguity aborts.
	winIdx := sortedKeys(windowMatches)[0]
	matches := windowMatches[winIdx]
	if len(matches) == 1 {
		return matches[0].Target(), nil
	}
	return "", fmt.Errorf("%w: %q found %d times in window %d of session %s",
		ErrRoleAmbiguous, role, len(matches), winIdx, sessionID)
}

// resolveInWindow searches for a role within a single window.
func resolveInWindow(panes []Pane, role string, window int, sessionID string) (string, error) {
	var matches []Pane
	for _, p := range panes {
		if p.WindowIndex == window && p.Role == role {
			matches = append(matches, p)
		}
	}
	switch len(matches) {
	case 0:
		return "", fmt.Errorf("%w: %q in window %d of session %s", ErrRoleNotFound, role, window, sessionID)
	case 1:
		return matches[0].Target(), nil
	default:
		return "", fmt.Errorf("%w: %q found %d times in window %d of session %s",
			ErrRoleAmbiguous, role, len(matches), window, sessionID)
	}
}

// groupByWindow groups panes matching a role by window index, excluding skipWindow.
func groupByWindow(panes []Pane, role string, skipWindow int) map[int][]Pane {
	result := make(map[int][]Pane)
	for _, p := range panes {
		if p.Role == role && p.WindowIndex != skipWindow {
			result[p.WindowIndex] = append(result[p.WindowIndex], p)
		}
	}
	return result
}

// sortedKeys returns the keys of a map in ascending order.
func sortedKeys(m map[int][]Pane) []int {
	keys := make([]int, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Ints(keys)
	return keys
}

// parsePanes parses tmux list-panes output into Pane structs.
// Expected format per line: "window_index pane_index role"
func parsePanes(sessionID, output string) ([]Pane, error) {
	lines := strings.Split(output, "\n")
	panes := make([]Pane, 0, len(lines))

	for _, line := range lines {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}

		// Format: "window_index pane_index [role]"
		// Role may be empty if @party_role is not set.
		parts := strings.SplitN(line, " ", 3)
		if len(parts) < 2 {
			continue
		}

		winIdx, err := strconv.Atoi(parts[0])
		if err != nil {
			return nil, fmt.Errorf("parse window index %q: %w", parts[0], err)
		}
		paneIdx, err := strconv.Atoi(parts[1])
		if err != nil {
			return nil, fmt.Errorf("parse pane index %q: %w", parts[1], err)
		}

		role := ""
		if len(parts) == 3 {
			role = parts[2]
			if role == "primary" {
				role = RoleAgent
			}
		}

		panes = append(panes, Pane{
			SessionName: sessionID,
			WindowIndex: winIdx,
			PaneIndex:   paneIdx,
			Role:        role,
		})
	}
	return panes, nil
}

func parseAllPanes(output string) ([]Pane, error) {
	lines := strings.Split(output, "\n")
	panes := make([]Pane, 0, len(lines))
	for _, line := range lines {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		sessionID, rest, ok := strings.Cut(line, "\t")
		if !ok || sessionID == "" {
			continue
		}
		parsed, err := parsePanes(sessionID, rest)
		if err != nil {
			return nil, err
		}
		panes = append(panes, parsed...)
	}
	return panes, nil
}

// AttachedClients counts the tmux clients attached to each session, keyed by
// session name. A server with no client, or no server at all, is an empty map;
// a failed connection is an error, so a caller never reads it as "nobody is
// attached".
func (c *Client) AttachedClients(ctx context.Context) (map[string]int, error) {
	out, err := c.runner.Run(ctx, "list-clients", "-F", "#{client_session}")
	if err != nil {
		var exitErr *ExitError
		if errors.As(err, &exitErr) && !exitErr.IsConnectionError() {
			return map[string]int{}, nil // no server, or no clients
		}
		return nil, fmt.Errorf("list clients: %w", err)
	}
	counts := make(map[string]int)
	for _, line := range strings.Split(out, "\n") {
		if name := strings.TrimSpace(line); name != "" {
			counts[name]++
		}
	}
	return counts, nil
}
