package tmux

import (
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

func TestDashboardShellName(t *testing.T) {
	t.Parallel()
	name := DashboardShellName("questmaster")
	if name != "battle-report-questmaster" {
		t.Fatalf("name = %q", name)
	}
	if strings.HasPrefix(name, state.SessionIDPrefix) {
		t.Fatalf("name %q starts with the session ID prefix", name)
	}
	for _, tc := range []struct {
		name string
		want bool
	}{{name, true}, {"qm-1", false}, {"battle", false}} {
		if got := IsDashboardShell(tc.name); got != tc.want {
			t.Fatalf("IsDashboardShell(%q) = %v, want %v", tc.name, got, tc.want)
		}
	}
}
