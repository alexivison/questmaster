package session

import (
	"context"
	"errors"
	"io/fs"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

const dashboardShellTestName = "battle-report-test_named"

// dashboardShellService is a routed service whose named server answers the
// creation-time query. fn, when set, sees every other call first.
func dashboardShellService(t *testing.T, fn func(args []string) (bool, string, error)) (*Service, *mockRunner) {
	t.Helper()
	svc, _, named := routedService(t)
	named.fn = func(ctx context.Context, args ...string) (string, error) {
		if fn != nil {
			if handled, out, err := fn(args); handled {
				return out, err
			}
		}
		if args[0] == "display-message" && args[len(args)-1] == "#{session_created}" {
			return "1798034700", nil
		}
		return named.defaultHandler(ctx, args...)
	}
	return svc, named
}

func TestEnsureDashboardShellCreatesWhenAbsent(t *testing.T) {
	svc, named := dashboardShellService(t, nil)
	cwd := t.TempDir()

	got, err := svc.EnsureDashboardShell(t.Context(), cwd)
	if err != nil {
		t.Fatal(err)
	}

	want := DashboardShellResult{SessionID: dashboardShellTestName, Server: "test_named", ConfigFiles: []string{}, Live: true, CreatedUnix: 1798034700, Created: true}
	if got.SessionID != want.SessionID || got.Server != want.Server || got.ConfigFiles == nil || len(got.ConfigFiles) != 0 ||
		!got.Live || got.CreatedUnix != want.CreatedUnix || !got.Created {
		t.Fatalf("result = %#v, want %#v", got, want)
	}
	newSessions := callsAfter(named, 0, "new-session")
	if len(newSessions) != 1 || flagVal(newSessions[0], "-s") != dashboardShellTestName || flagVal(newSessions[0], "-c") != cwd {
		t.Fatalf("new-session calls = %v", newSessions)
	}
	if len(callsAfter(named, 0, "respawn-pane")) != 1 {
		t.Fatal("no login shell was started")
	}
	for _, call := range callsAfter(named, 0, "set-environment") {
		if slices.Contains(call, state.SessionEnv) || slices.Contains(call, "QUESTMASTER_RUNTIME_DIR") {
			t.Fatalf("set-environment marks the shell as a managed session: %v", call)
		}
	}
	manifests, err := svc.Store.DiscoverSessions()
	if err != nil || len(manifests) != 0 {
		t.Fatalf("manifests = %v, %v; want none", manifests, err)
	}
	if err := filepath.WalkDir(svc.Store.Root(), func(path string, _ fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if strings.Contains(filepath.Base(path), dashboardShellTestName) {
			t.Errorf("state written under the session's name: %s", path)
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
}

func TestEnsureDashboardShellReusesWhenPresent(t *testing.T) {
	svc, named := dashboardShellService(t, nil)
	named.sessions[dashboardShellTestName] = true

	got, err := svc.EnsureDashboardShell(t.Context(), t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if got.Created || got.SessionID != dashboardShellTestName {
		t.Fatalf("result = %#v, want the existing session", got)
	}
	for _, command := range []string{"new-session", "respawn-pane", "set-environment"} {
		if calls := callsAfter(named, 0, command); len(calls) != 0 {
			t.Fatalf("%s ran on an existing session: %v", command, calls)
		}
	}
}

func TestEnsureDashboardShellSurvivesTheCreationRace(t *testing.T) {
	var named *mockRunner
	svc, named := dashboardShellService(t, func(args []string) (bool, string, error) {
		if args[0] != "new-session" {
			return false, "", nil
		}
		named.sessions[dashboardShellTestName] = true
		return true, "", &tmux.ExitError{Code: 1, Stderr: "duplicate session: " + dashboardShellTestName}
	})

	got, err := svc.EnsureDashboardShell(t.Context(), t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if got.Created || got.SessionID != dashboardShellTestName {
		t.Fatalf("result = %#v, want the other caller's session", got)
	}
	if len(callsAfter(named, 0, "respawn-pane")) != 0 || len(callsAfter(named, 0, "kill-session")) != 0 {
		t.Fatal("the other caller's session was touched")
	}
}

func TestEnsureDashboardShellKillsAHalfMadeSession(t *testing.T) {
	failure := errors.New("respawn failed")
	svc, named := dashboardShellService(t, func(args []string) (bool, string, error) {
		return args[0] == "respawn-pane", "", failure
	})

	if _, err := svc.EnsureDashboardShell(t.Context(), t.TempDir()); !errors.Is(err, failure) {
		t.Fatalf("error = %v, want %v", err, failure)
	}
	if len(callsAfter(named, 0, "kill-session")) != 1 || named.sessions[dashboardShellTestName] {
		t.Fatal("the half-made session was left running")
	}
}

// A service with no store and no tmux client proves the hook reads neither.
func TestSessionClosedIgnoresTheBattleReportSession(t *testing.T) {
	t.Parallel()
	if err := (&Service{}).SessionClosed(t.Context(), "questmaster", "battle-report-questmaster"); err != nil {
		t.Fatal(err)
	}
}
