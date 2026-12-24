package tmuxroute

import (
	"context"
	"testing"

	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"

	"github.com/alexivison/questmaster/internal/state"
)

func TestMissingServerFieldErrors(t *testing.T) {
	t.Parallel()
	r := testRouter(t, func(context.Context, ...string) (string, error) { return "", nil }, func(context.Context, ...string) (string, error) { return "", nil })
	for _, label := range []state.TmuxServer{"", "default"} {
		if _, err := r.Route(state.Manifest{SessionID: "qm-example", TmuxServer: label}); err == nil {
			t.Errorf("accepted ownership %q", label)
		}
	}
}

func TestAuditGateRejects(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, label, ids string
		unavailable      bool
	}{
		{name: "live default", label: "questmaster", ids: "qm-example"},
		{name: "orphan", ids: "qm-orphan"},
		{name: "unknown", label: ""},
		{name: "unavailable server", label: "questmaster", unavailable: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			r := New(state.OpenStore(t.TempDir()), map[string]*tmux.Client{"default": tmux.NewClient(tmuxtest.RunnerFunc(func(context.Context, ...string) (string, error) { return tc.ids, nil })), "questmaster": tmux.NewClient(tmuxtest.RunnerFunc(func(context.Context, ...string) (string, error) {
				if tc.unavailable {
					return "", context.DeadlineExceeded
				}
				return "", nil
			}))}, func() string { return "questmaster" }, nil)
			if tc.name != "orphan" {
				if err := r.store.Create(state.Manifest{SessionID: "qm-example", TmuxServer: state.TmuxServer(tc.label)}); err != nil {
					t.Fatal(err)
				}
			}
			audit, err := r.Audit(t.Context())
			if err != nil {
				t.Fatal(err)
			}
			switch tc.name {
			case "live default":
				if audit.Gate != "blocked" || len(audit.LiveLegacyManaged) != 1 || audit.LiveLegacyManaged[0] != "qm-example" {
					t.Fatalf("live default gate=%+v", audit)
				}
			case "unknown":
				if audit.Gate != "unknown" || len(audit.UnknownOwnership) != 1 || audit.UnknownOwnership[0] != "qm-example" {
					t.Fatalf("unknown gate=%+v", audit)
				}
			case "orphan":
				if audit.Gate != "blocked" || len(audit.Orphans) != 1 {
					t.Fatalf("orphan gate=%+v", audit)
				}
			case "unavailable server":
				if audit.Gate != "unknown" || audit.InventoryError == "" {
					t.Fatalf("unavailable gate=%+v", audit)
				}
			}

		})
	}
}

func TestDefaultProbeExcludedFromInventoryAndHandles(t *testing.T) {
	t.Parallel()
	calls := 0
	r := New(state.OpenStore(t.TempDir()), map[string]*tmux.Client{
		"default":     tmux.NewClient(tmuxtest.RunnerFunc(func(context.Context, ...string) (string, error) { calls++; return "qm-sentinel", nil })),
		"questmaster": tmux.NewClient(tmuxtest.RunnerFunc(func(context.Context, ...string) (string, error) { return "", nil })),
	}, func() string { return "questmaster" }, nil)
	handles, err := r.KnownHandles()
	if err != nil {
		t.Fatal(err)
	}
	inv := r.Inventory(t.Context())
	if calls != 0 || len(handles) != 1 || handles[0].Label() != "questmaster" || len(inv.Servers) != 1 || inv.Servers[0].Label != "questmaster" {
		t.Fatalf("calls=%d handles=%v inventory=%+v", calls, handles, inv)
	}
}
