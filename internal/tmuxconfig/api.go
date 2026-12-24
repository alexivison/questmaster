package tmuxconfig

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"os"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/tmux"
)

// StatusResult describes the dedicated server and the config it reads at start.
type StatusResult struct {
	Config                 string `json:"config"`
	Enforced               string `json:"enforced"`
	EffectiveLabel         string `json:"effective_label"`
	Running                bool   `json:"running"`
	StartedUnix            int64  `json:"started_unix"`
	Sessions               int    `json:"sessions"`
	EditedSinceStart       bool   `json:"edited_since_start"`
	EnforcedPending        bool   `json:"enforced_pending"`
	TemplateVersion        int    `json:"template_version"`
	BuiltinTemplateVersion int    `json:"builtin_template_version"`
}

type ReloadResult struct {
	Running bool     `json:"running"`
	Errors  []string `json:"errors"`
}

type CheckResult struct {
	OK             bool     `json:"ok"`
	Errors         []string `json:"errors"`
	EffectiveLabel string   `json:"effective_label"`
}

type RestartResult struct {
	Restarted bool `json:"restarted"`
	Refused   bool `json:"refused"`
	Sessions  int  `json:"sessions"`
}

var templateHeader = regexp.MustCompile(`template v([0-9]+)`)
var enforcedMarker = regexp.MustCompile(`(?m)^set -g @questmaster_enforced ([0-9]+)$`)

// Status reads files and a running server without creating either one.
func Status(ctx context.Context, client *tmux.Client, root string) (StatusResult, error) {
	label, err := tmux.EffectiveLabel()
	if err != nil {
		return StatusResult{}, err
	}
	paths := PathsForLabel(root, label)
	result := StatusResult{Config: paths.Config, Enforced: paths.Enforced, EffectiveLabel: label}
	result.BuiltinTemplateVersion = headerVersion(string(template))
	result.TemplateVersion, err = fileHeaderVersion(paths.Config)
	if err != nil {
		return StatusResult{}, err
	}
	started, sessions, running, err := serverState(ctx, client)
	if err != nil {
		return StatusResult{}, err
	}
	if !running {
		return result, nil
	}
	shells, err := dashboardShells(ctx, client, label)
	if err != nil {
		return StatusResult{}, err
	}
	result.Running, result.StartedUnix, result.Sessions = true, started, max(sessions-shells, 0)
	info, err := os.Stat(paths.Config)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return StatusResult{}, err
	}
	if err == nil {
		result.EditedSinceStart = info.ModTime().After(time.Unix(started, 0))
	}
	marker, err := client.RunBatch(ctx, []string{"show-options", "-gqv", "@questmaster_enforced"})
	if err != nil {
		return StatusResult{}, fmt.Errorf("read enforced marker: %w", err)
	}
	want := enforcedMarker.FindStringSubmatch(enforcedBlock)
	if len(want) != 2 {
		return StatusResult{}, fmt.Errorf("built-in enforced marker is missing")
	}
	result.EnforcedPending = strings.TrimSpace(marker) != want[1]
	return result, nil
}

func headerVersion(header string) int {
	first, _, _ := strings.Cut(header, "\n")
	match := templateHeader.FindStringSubmatch(first)
	if len(match) != 2 {
		return 0
	}
	version, _ := strconv.Atoi(match[1])
	return version
}

func fileHeaderVersion(path string) (int, error) {
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	defer f.Close()
	scanner := bufio.NewScanner(f)
	if !scanner.Scan() {
		return 0, scanner.Err()
	}
	return headerVersion(scanner.Text()), nil
}

func serverState(ctx context.Context, client *tmux.Client) (int64, int, bool, error) {
	out, err := client.RunBatch(ctx, []string{"display-message", "-p", "-F", "#{start_time}|#{server_sessions}"})
	if isNoServer(err) {
		return 0, 0, false, nil
	}
	if err != nil {
		return 0, 0, false, fmt.Errorf("read tmux server state: %w", err)
	}
	startText, sessionsText, ok := strings.Cut(strings.TrimSpace(out), "|")
	if !ok {
		return 0, 0, false, fmt.Errorf("invalid tmux server state %q", out)
	}
	started, err := strconv.ParseInt(startText, 10, 64)
	if err != nil {
		return 0, 0, false, fmt.Errorf("invalid tmux start time %q: %w", startText, err)
	}
	sessions, err := strconv.Atoi(sessionsText)
	if err != nil {
		return 0, 0, false, fmt.Errorf("invalid tmux session count %q: %w", sessionsText, err)
	}
	return started, sessions, true, nil
}

func isNoServer(err error) bool {
	var exit *tmux.ExitError
	if !errors.As(err, &exit) {
		return false
	}
	return strings.Contains(exit.Stderr, "no server running") ||
		(strings.Contains(exit.Stderr, "error connecting") && strings.Contains(exit.Stderr, "No such file or directory"))
}

// Reload sources one wrapper, so tmux processes the user file and enforcement
// in the same command queue. Source diagnostics are returned as data.
func Reload(ctx context.Context, client *tmux.Client, root string) (ReloadResult, error) {
	running, err := requireOwnedServer(ctx, client, root)
	if err != nil || !running {
		return ReloadResult{Running: running, Errors: []string{}}, err
	}
	result := ReloadResult{Running: true, Errors: []string{}}
	if err := WriteEnforced(root); err != nil {
		return result, err
	}
	paths := Paths(root)
	_, err = client.RunBatch(ctx, []string{"source-file", paths.Reload})
	if err == nil {
		return result, upgradeManagedBorders(ctx, client)
	}
	var exit *tmux.ExitError
	if !errors.As(err, &exit) {
		return result, err
	}
	result.Errors = append(result.Errors, configErrors(exit.Stderr, err)...)
	return result, nil
}

// An unmarked server is treated as foreign. Its owner cannot be established,
// and sourcing our config would overwrite its marker and cleanup hook.
func requireOwnedServer(ctx context.Context, client *tmux.Client, root string) (bool, error) {
	label, err := tmux.EffectiveLabel()
	if err != nil {
		return false, err
	}
	marker, err := client.RunBatch(ctx, []string{"show-options", "-gqv", "@questmaster_root"})
	if isNoServer(err) {
		return false, nil
	}
	if err != nil {
		return false, fmt.Errorf("read named tmux server ownership: %w", err)
	}
	if !OwnsRoot(strings.TrimSpace(marker), root, label) {
		return true, fmt.Errorf("tmux server %q is unmarked or belongs to another state root; use a different QUESTMASTER_TMUX_LABEL", label)
	}
	return true, nil
}

// dashboardShells is 1 while the Battle Report's own session is on the server,
// else 0. It is not counted as one of the user's sessions.
func dashboardShells(ctx context.Context, client *tmux.Client, label string) (int, error) {
	names, _, err := client.ListSessionsStatus(ctx)
	if err != nil {
		return 0, err
	}
	if slices.Contains(names, tmux.DashboardShellName(label)) {
		return 1, nil
	}
	return 0, nil
}

// RestartIfEmpty asks tmux to test for sessions and kill the server in one
// command. The other branch prints what that same test counted. The Battle
// Report's session does not keep the server and ends with it, so tmux itself
// does the counting: a count read before the command could go stale, and the
// kill would take a session that started in between.
//
// The count is the number of sessions, then an x when the Battle Report's is
// one of them. The kill needs positive proof, the count reading "0" or "1x":
// tmux bounds the time and depth of a format expansion, and one that fails or
// is cut short must not read as an empty server.
func RestartIfEmpty(ctx context.Context, client *tmux.Client, root string) (RestartResult, error) {
	running, err := requireOwnedServer(ctx, client, root)
	if err != nil || !running {
		return RestartResult{}, err
	}
	label, err := tmux.EffectiveLabel()
	if err != nil {
		return RestartResult{}, err
	}
	// A valid label holds no character that means anything inside a format.
	count := "#{server_sessions}#{S:#{?#{==:#{session_name}," + tmux.DashboardShellName(label) + "},x,}}"
	empty := "#{||:#{==:" + count + ",0},#{==:" + count + ",1x}}"
	out, err := client.RunBatch(ctx, []string{"if-shell", "-F", empty, "kill-server", `display-message -p -F "` + count + `"`})
	if isNoServer(err) {
		return RestartResult{}, nil
	}
	if err != nil {
		return RestartResult{}, err
	}
	// The kill prints nothing. A refusal that printed nothing lands here too,
	// and the wait then fails because the server is still there.
	if strings.TrimSpace(out) == "" {
		// kill-server returns before the server process is gone, so a status or a
		// new session right after this call could still reach the dying server.
		if err := waitForServerExit(ctx, client); err != nil {
			return RestartResult{}, err
		}
		return RestartResult{Restarted: true}, nil
	}
	sessions, err := refusedSessions(strings.TrimSpace(out))
	if err != nil {
		return RestartResult{}, err
	}
	return RestartResult{Refused: true, Sessions: sessions}, nil
}

// refusedSessions reads the count a refused restart printed: the sessions on
// the server, less the Battle Report's when an x says it is one of them. A
// refusal leaves at least one.
func refusedSessions(count string) (int, error) {
	digits, shell := strings.CutSuffix(count, "x")
	sessions, err := strconv.ParseUint(digits, 10, 31)
	if shell && sessions > 0 {
		sessions--
	}
	if err != nil || sessions == 0 {
		return 0, fmt.Errorf("invalid tmux restart refusal count %q", count)
	}
	return int(sessions), nil
}

// serverExitTimeout bounds how long a restart waits for the killed server to go.
const serverExitTimeout = 2 * time.Second

// serverExitPoll is how often the wait asks whether the server is still there.
const serverExitPoll = 20 * time.Millisecond

// waitForServerExit polls until the server no longer answers. list-sessions
// never starts a server, so polling cannot bring it back.
func waitForServerExit(ctx context.Context, client *tmux.Client) error {
	ctx, cancel := context.WithTimeout(ctx, serverExitTimeout)
	defer cancel()
	for {
		_, err := client.RunBatch(ctx, []string{"list-sessions"})
		if isNoServer(err) {
			return nil
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("tmux server did not exit within %s after kill-server", serverExitTimeout)
		case <-time.After(serverExitPoll):
		}
	}
}
