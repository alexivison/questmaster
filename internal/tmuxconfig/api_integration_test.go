package tmuxconfig_test

import (
	"os"
	"slices"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
	"github.com/alexivison/questmaster/internal/tmuxconfig"
)

func configServer(t *testing.T) (*tmuxtest.Runner, *tmux.Client, string) {
	t.Helper()
	root := t.TempDir()
	t.Setenv("HOME", t.TempDir())
	t.Setenv("QUESTMASTER_STATE_ROOT", root)
	t.Setenv("QUESTMASTER_TMUX_LABEL", "testconfig")
	if err := prepareConfig(t, root); err != nil {
		t.Fatal(err)
	}
	paths := tmuxconfig.Paths(root)
	r := tmuxtest.NewRunnerWithConfig(t, paths.Config, paths.Enforced)
	return r, tmux.NewClient(r), root
}

func TestIntegrationRestartRefusedWithSessions(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	r, client, root := configServer(t)
	mustTmux(t, r, "new-session", "-d", "-s", "test", "sleep 60")
	result, err := tmuxconfig.RestartIfEmpty(t.Context(), client, root)
	if err != nil || result.Restarted || !result.Refused || result.Sessions != 1 {
		t.Fatalf("restart with session: %+v, %v", result, err)
	}
	if got := mustTmux(t, r, "list-sessions", "-F", "#{session_name}"); got != "test" {
		t.Fatalf("live session lost: %q", got)
	}
}

func TestIntegrationRestartWhenEmpty(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	r, client, root := configServer(t)
	mustTmux(t, r, "new-session", "-d", "-s", "test", "sleep 60")
	mustTmux(t, r, "kill-session", "-t", tmux.SessionTarget("test"))
	result, err := tmuxconfig.RestartIfEmpty(t.Context(), client, root)
	if err != nil || !result.Restarted || result.Refused || result.Sessions != 0 {
		t.Fatalf("restart empty: %+v, %v", result, err)
	}
	status, err := tmuxconfig.Status(t.Context(), client, root)
	if err != nil || status.Running {
		t.Fatalf("server still running: %+v, %v", status, err)
	}
}

// The Battle Report's session is neither counted nor protected from a restart. Only its
// exact name is: a longer name, or another label's session, is one of the user's.
func TestIntegrationRestartAndTheBattleReportSession(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	shell := tmux.DashboardShellName("testconfig")
	for _, tc := range []struct {
		name     string
		sessions []string
		// refused is the reported session count; 0 means the server restarts.
		refused int
	}{
		{"only its session", []string{shell}, 0},
		{"its session and one other", []string{shell, "qm-one"}, 1},
		{"two others without it", []string{"qm-one", "qm-two"}, 2},
		{"other names like its own", []string{shell, shell + "-x", tmux.DashboardShellName("other")}, 2},
		{"no sessions", nil, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r, client, root := configServer(t)
			for _, name := range tc.sessions {
				mustTmux(t, r, "new-session", "-d", "-s", name, "sleep 60")
			}
			if len(tc.sessions) == 0 {
				mustTmux(t, r, "new-session", "-d", "-s", "gone", "sleep 60")
				mustTmux(t, r, "kill-session", "-t", tmux.SessionTarget("gone"))
			} else {
				status, err := tmuxconfig.Status(t.Context(), client, root)
				if err != nil || status.Sessions != tc.refused {
					t.Fatalf("status: %+v, %v, want %d sessions", status, err, tc.refused)
				}
			}
			result, err := tmuxconfig.RestartIfEmpty(t.Context(), client, root)
			want := tmuxconfig.RestartResult{Restarted: tc.refused == 0, Refused: tc.refused > 0, Sessions: tc.refused}
			if err != nil || result != want {
				t.Fatalf("restart: %+v, %v, want %+v", result, err, want)
			}
			names, present, err := client.ListSessionsStatus(t.Context())
			if err != nil || present != want.Refused {
				t.Fatalf("server after restart: present=%v, %v", present, err)
			}
			slices.Sort(names)
			survivors := slices.Sorted(slices.Values(tc.sessions))
			if want.Refused && !slices.Equal(names, survivors) {
				t.Fatalf("sessions = %v, want %v", names, survivors)
			}
		})
	}
}

func TestIntegrationReloadReportsErrorsAndRestoresEnforced(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	r, client, root := configServer(t)
	mustTmux(t, r, "new-session", "-d", "-s", "test", "sleep 60")
	path := tmuxconfig.Paths(root).Config
	if err := os.WriteFile(path, []byte("set -g destroy-unattached on\ninvalid-tmux-command\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	result, err := tmuxconfig.Reload(t.Context(), client, root)
	if err != nil || !result.Running || len(result.Errors) == 0 {
		t.Fatalf("reload errors: %+v, %v", result, err)
	}
	if got := mustTmux(t, r, "show-options", "-gv", "destroy-unattached"); got != "off" {
		t.Fatalf("enforced option after failed user source = %q", got)
	}
}

func TestIntegrationReloadAppliesNewValue(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	r, client, root := configServer(t)
	mustTmux(t, r, "new-session", "-d", "-s", "test", "sleep 60")
	path := tmuxconfig.Paths(root).Config
	if err := os.WriteFile(path, []byte("set -g mouse off\nbind-key F12 display-message kept\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	result, err := tmuxconfig.Reload(t.Context(), client, root)
	if err != nil || !result.Running || len(result.Errors) != 0 {
		t.Fatalf("reload: %+v, %v", result, err)
	}
	if got := mustTmux(t, r, "show-options", "-gv", "mouse"); got != "off" {
		t.Fatalf("mouse = %q", got)
	}
	if err := os.WriteFile(path, []byte("set -g mouse on\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	result, err = tmuxconfig.Reload(t.Context(), client, root)
	if err != nil || len(result.Errors) != 0 {
		t.Fatalf("second reload: %+v, %v", result, err)
	}
	// tmux source-file is additive: removing a bind-key line does not unbind it.
	if got := mustTmux(t, r, "list-keys", "-T", "prefix", "F12"); !strings.Contains(got, "kept") {
		t.Fatalf("removed binding unexpectedly disappeared: %q", got)
	}
}
