package session

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/tracker"
)

func TestIntegrationDashboardShellStaysOutOfTheTracker(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	t.Setenv("HOME", t.TempDir())
	t.Setenv("SHELL", "/bin/sh")
	store, runner := privateCleanupServer(t)
	client := tmux.NewClient(runner)
	// The default stub keeps the audit off the user's own default server.
	noDefault := tmux.NewClient(runnerFuncForDefault(func(context.Context, ...string) (string, error) { return "", nil }))
	router := tmuxroute.New(store, map[string]*tmux.Client{"default": noDefault, "test_named": client}, func() string { return "test_named" }, nil)
	svc := NewService(store, client, "")
	svc.Router = router
	const name = "battle-report-test_named"

	first, err := svc.EnsureDashboardShell(t.Context(), t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	second, err := svc.EnsureDashboardShell(t.Context(), t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if !first.Created || second.Created || first.SessionID != name || second.SessionID != name || first.CreatedUnix == 0 || second.CreatedUnix != first.CreatedUnix {
		t.Fatalf("first = %#v, second = %#v; want one session, created once", first, second)
	}
	if live, err := client.HasSession(t.Context(), name); err != nil || !live {
		t.Fatalf("session live = %v, %v", live, err)
	}

	router.Invalidate()
	audit, err := router.Audit(t.Context())
	if err != nil || audit.Gate != "ready" || len(audit.Orphans) != 0 {
		t.Fatalf("audit = %+v, %v", audit, err)
	}
	snapshot, err := tracker.NewLiveSessionFetcher(client, store, state.NewProjectResolver(), router)(tracker.SessionInfo{})
	if err != nil || len(snapshot.Sessions) != 0 {
		t.Fatalf("tracker rows = %+v, %v", snapshot.Sessions, err)
	}

	// The server's real closed hook runs too; its helper writes helper-error on failure.
	killSessionAndWaitForCleanup(t, t.Context(), runner, store.Root(), name)
	if data, err := os.ReadFile(filepath.Join(store.Root(), "helper-error")); !os.IsNotExist(err) {
		t.Fatalf("closed hook failed: %s, %v", data, err)
	}
	if err := svc.SessionClosed(t.Context(), "test_named", name); err != nil {
		t.Fatal(err)
	}
}
