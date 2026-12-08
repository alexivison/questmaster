//go:build linux || darwin

package session

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// passFixture is a live master on the mocked tmux server with a one-member
// handoff record that tests move around.
type passFixture struct {
	svc    *Service
	runner *mockRunner
	master string
	pane   string
	job    *HandoffJob
}

func newPassFixture(t *testing.T) passFixture {
	t.Helper()
	t.Setenv("TMPDIR", "/tmp")
	svc, runner := setupService(t)
	setTestStateRoot(t, svc.Store.Root())
	svc.Now = uniqueSessionClock()
	res, err := svc.Start(t.Context(), StartOpts{Cwd: t.TempDir(), ResumeIDs: map[string]string{"claude": "old-master"}})
	if err != nil {
		t.Fatal(err)
	}
	f := passFixture{svc: svc, runner: runner, master: res.SessionID, pane: runner.sessionPane(res.SessionID), job: &HandoffJob{service: svc}}
	runner.paneIdentity = fmt.Sprintf("4242\t%s", f.pane)
	return f
}

// setActivity records the agent pane's hook state for id.
func setActivity(t *testing.T, id, activity, kind string, at time.Time) {
	t.Helper()
	if err := state.UpdateSessionState(id, func(ss *state.SessionState) bool {
		ss.Panes["agent"] = state.PaneState{Role: "agent", Agent: "claude", State: activity, LastKind: kind, LastEvent: at.UTC()}
		return true
	}); err != nil {
		t.Fatal(err)
	}
}

// saveRunning stores a running one-member handoff for the master.
func (f passFixture) saveRunning(t *testing.T, member state.HandoffMember) state.Handoff {
	t.Helper()
	member.SessionID, member.Agent, member.Pane, member.PID = f.master, "claude", f.pane, 4242
	m, err := f.svc.Store.Read(f.master)
	if err != nil {
		t.Fatal(err)
	}
	member.Cwd, member.Server, member.Note = m.Cwd, m.TmuxServer, "note"
	h := state.Handoff{ID: "handoff-pass", MasterID: f.master, Status: state.HandoffRunning, QueuedAt: time.Now().UTC(), Members: []state.HandoffMember{member}}
	if err := f.svc.Store.SaveHandoff(h); err != nil {
		t.Fatal(err)
	}
	return h
}

func (f passFixture) pending(t *testing.T) state.Handoff {
	t.Helper()
	h, err := f.svc.Store.PendingHandoff(f.master)
	if err != nil {
		t.Fatalf("pending handoff: %v", err)
	}
	return h
}

// failOn makes the named tmux command fail with err the first time it runs.
func (f passFixture) failOn(command string, fail func() error) {
	inner := f.runner.fn
	f.runner.fn = func(ctx context.Context, args ...string) (string, error) {
		if len(args) > 0 && args[0] == command {
			f.runner.fn = inner
			return "", fmt.Errorf("run tmux: %w", fail())
		}
		return inner(ctx, args...)
	}
}

// A pass that is cancelled or runs out of time says nothing about the handoff:
// it records no outcome, so the next pass or the next daemon carries on.
func TestHandoffPassCutShortRecordsNothing(t *testing.T) {
	tests := []struct {
		name    string
		status  string // member status; "queued" queues the whole handoff
		command string // the tmux command that sees the cut
	}{
		{name: "queued, during list-sessions", status: "queued", command: "list-sessions"},
		{name: "waiting, during list-panes", status: state.HandoffWaiting, command: "list-panes"},
		{name: "stopping, during list-panes", status: state.HandoffStopping, command: "list-panes"},
		{name: "starting, during list-panes", status: state.HandoffStarting, command: "list-panes"},
	}
	for _, tt := range tests {
		for _, cut := range []string{"cancel", "deadline"} {
			t.Run(tt.name+" "+cut, func(t *testing.T) {
				f := newPassFixture(t)
				setActivity(t, f.master, "done", "Stop", time.Now().Add(-time.Hour))
				var before state.Handoff
				if tt.status == "queued" {
					q, err := f.svc.QueueHandoff(t.Context(), f.master, map[string]string{f.master: "note"}, false)
					if err != nil {
						t.Fatal(err)
					}
					before = q
				} else {
					before = f.saveRunning(t, state.HandoffMember{Status: tt.status, Deadline: time.Now().Add(time.Minute)})
				}
				ctx, cancel := context.WithCancel(t.Context())
				defer cancel()
				f.failOn(tt.command, func() error {
					if cut == "cancel" {
						cancel()
						return ctx.Err()
					}
					return context.DeadlineExceeded
				})
				err := f.job.advance(ctx, f.master)
				if err == nil || !errors.Is(err, context.Canceled) && !errors.Is(err, context.DeadlineExceeded) {
					t.Fatalf("advance = %v; want the cut-short error returned", err)
				}
				got := f.pending(t)
				if got.Status != before.Status || got.Error != "" {
					t.Fatalf("handoff = %+v; want it unchanged", got.WithoutNotes())
				}
				for i, member := range got.Members {
					if member.Status != before.Members[i].Status || member.Error != "" {
						t.Fatalf("member = %+v; want it unchanged", member)
					}
				}
			})
		}
	}
}

// Only a cut-short pass is deferred: a real tmux failure still fails its member
// or rejects the request.
func TestHandoffPassRealErrorStillFails(t *testing.T) {
	t.Run("member", func(t *testing.T) {
		f := newPassFixture(t)
		f.saveRunning(t, state.HandoffMember{Status: state.HandoffStarting, Deadline: time.Now().Add(time.Minute)})
		f.failOn("list-panes", func() error { return errors.New("boom") })
		if err := f.job.advance(t.Context(), f.master); err != nil {
			t.Fatal(err)
		}
		if member := f.pending(t).Members[0]; member.Status != state.HandoffFailed || !strings.Contains(member.Error, "boom") {
			t.Fatalf("member = %+v; want it failed with the tmux error", member)
		}
	})
	t.Run("queued request", func(t *testing.T) {
		f := newPassFixture(t)
		setActivity(t, f.master, "done", "Stop", time.Now().Add(-time.Hour))
		if _, err := f.svc.QueueHandoff(t.Context(), f.master, map[string]string{f.master: "note"}, false); err != nil {
			t.Fatal(err)
		}
		f.failOn("list-sessions", func() error { return errors.New("boom") })
		if err := f.job.advance(t.Context(), f.master); err != nil {
			t.Fatal(err)
		}
		last, err := f.svc.Store.LastHandoff(f.master)
		if err != nil || last.Status != state.HandoffFailed || !strings.Contains(last.Error, "boom") {
			t.Fatalf("handoff = %+v, %v; want it rejected with the tmux error", last.WithoutNotes(), err)
		}
	})
}
