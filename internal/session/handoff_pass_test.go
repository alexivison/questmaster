//go:build linux || darwin

package session

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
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

// exitedPID is the PID of a process that has run and been reaped.
func exitedPID(t *testing.T) int {
	t.Helper()
	cmd := exec.Command("true")
	if err := cmd.Run(); err != nil {
		t.Fatal(err)
	}
	return cmd.Process.Pid
}

// A deadline that has passed does not hide a success: a pass that comes late
// (daemon down, machine asleep, a long lock wait) still sees the member through.
func TestHandoffDeadlineIsCheckedAfterSuccess(t *testing.T) {
	past := func() time.Time { return time.Now().Add(-time.Second) }
	t.Run("stopping, pane dead and process gone", func(t *testing.T) {
		f := newPassFixture(t)
		setActivity(t, f.master, "done", "Stop", time.Now().Add(-time.Hour))
		f.saveRunning(t, state.HandoffMember{Status: state.HandoffStopping, Deadline: past(), PID: 0})
		h := f.pending(t)
		h.Members[0].PID = exitedPID(t)
		if err := f.svc.Store.SaveHandoff(h); err != nil {
			t.Fatal(err)
		}
		f.runner.deadPanes[f.pane] = "0"
		if err := f.job.advance(t.Context(), f.master); err != nil {
			t.Fatal(err)
		}
		member := f.pending(t).Members[0]
		if member.Status != state.HandoffStarting || !member.Deadline.After(time.Now()) {
			t.Fatalf("member = %+v; want it moved on to starting with a fresh deadline", member)
		}
	})
	t.Run("starting, replacement confirmed", func(t *testing.T) {
		f := newPassFixture(t)
		h := f.saveRunning(t, state.HandoffMember{Status: state.HandoffStarting, Deadline: past(), PreviousID: "old-master"})
		if err := f.svc.Store.Update(f.master, func(m *state.Manifest) {
			m.AgentLaunchID = h.ID
			m.Agents[0].ResumeID = "new-master"
		}); err != nil {
			t.Fatal(err)
		}
		if err := state.UpdateSessionState(f.master, func(ss *state.SessionState) bool {
			ss.HandoffTurn = h.ID
			return true
		}); err != nil {
			t.Fatal(err)
		}
		if err := f.job.advance(t.Context(), f.master); err != nil {
			t.Fatal(err)
		}
		if member := f.pending(t).Members[0]; member.Status != state.HandoffReady || member.ConversationID != "new-master" {
			t.Fatalf("member = %+v; want it ready on the new conversation", member)
		}
	})
}

// A member that truly does not get there still fails once its deadline has passed.
func TestHandoffDeadlineStillFails(t *testing.T) {
	past := time.Now().Add(-time.Second)
	tests := []struct {
		name   string
		member state.HandoffMember
		dead   bool
		want   string
	}{
		{name: "stopping, process still running", member: state.HandoffMember{Status: state.HandoffStopping, Deadline: past, PID: os.Getpid()}, dead: true, want: "did not release"},
		{name: "stopping, pane alive", member: state.HandoffMember{Status: state.HandoffStopping, Deadline: past}, want: "did not release"},
		{name: "starting, never confirmed", member: state.HandoffMember{Status: state.HandoffStarting, Deadline: past, PreviousID: "old-master"}, want: "did not confirm"},
		{name: "starting, pane dead", member: state.HandoffMember{Status: state.HandoffStarting, Deadline: past, PreviousID: "old-master"}, dead: true, want: "replacement stopped"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			f := newPassFixture(t)
			setActivity(t, f.master, "done", "Stop", time.Now().Add(-time.Hour))
			f.saveRunning(t, tt.member)
			if tt.member.PID != 0 {
				h := f.pending(t)
				h.Members[0].PID = tt.member.PID
				if err := f.svc.Store.SaveHandoff(h); err != nil {
					t.Fatal(err)
				}
			}
			if tt.dead {
				f.runner.deadPanes[f.pane] = "0"
			}
			if err := f.job.advance(t.Context(), f.master); err != nil {
				t.Fatal(err)
			}
			if member := f.pending(t).Members[0]; member.Status != state.HandoffFailed || !strings.Contains(member.Error, tt.want) {
				t.Fatalf("member = %+v; want it failed with %q", member, tt.want)
			}
		})
	}
}

// A pass that errors does not end the job: later passes still advance records.
func TestHandoffJobSurvivesPassError(t *testing.T) {
	f := newPassFixture(t)
	setActivity(t, f.master, "working", "UserPromptSubmit", time.Now())
	h := f.saveRunning(t, state.HandoffMember{Status: state.HandoffWaiting})
	// A queued request that has waited out the settle timeout is rejected on its next pass.
	h.Status, h.QueuedAt = state.HandoffQueued, time.Now().Add(-2*handoffSettleTimeout)
	if err := f.svc.Store.SaveHandoff(h); err != nil {
		t.Fatal(err)
	}
	// With the handoffs directory unreadable, the first passes fail.
	dir := filepath.Join(f.svc.Store.Root(), "handoffs")
	held := dir + ".held"
	if err := os.Rename(dir, held); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(dir, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	f.job.interval = 5 * time.Millisecond
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	done := make(chan error, 1)
	go func() { done <- f.job.Run(ctx) }()
	select {
	case err := <-done:
		t.Fatalf("job returned %v after a failing pass", err)
	case <-time.After(100 * time.Millisecond):
	}
	if err := os.Remove(dir); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(held, dir); err != nil {
		t.Fatal(err)
	}
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		if last, err := f.svc.Store.LastHandoff(f.master); err == nil {
			if last.Status != state.HandoffFailed {
				t.Fatalf("handoff = %+v", last.WithoutNotes())
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("job did not advance the handoff after its failing passes")
		}
	}
	cancel()
	if err := <-done; err != nil {
		t.Fatalf("job = %v", err)
	}
}

// With no client open nothing folds a starting row to idle, so the handoff does:
// a member that started or was continued and has had no turn since is quiet once
// the fold's grace period has passed.
func TestHandoffQuietFoldsStartingRow(t *testing.T) {
	tests := []struct {
		name string
		age  time.Duration
		want bool
	}{
		{name: "started long ago", age: 10 * time.Minute, want: true},
		{name: "started a moment ago", age: time.Second, want: false},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			f := newPassFixture(t)
			setActivity(t, f.master, "starting", "SessionStart", time.Now().Add(-tt.age))
			member := state.HandoffMember{SessionID: f.master, Agent: "claude"}
			quiet, err := f.svc.handoffQuiet(member)
			if err != nil || quiet != tt.want {
				t.Fatalf("quiet = %v, %v; want %v", quiet, err, tt.want)
			}
		})
	}
	t.Run("queued request starts running", func(t *testing.T) {
		f := newPassFixture(t)
		setActivity(t, f.master, "starting", "SessionStart", time.Now().Add(-10*time.Minute))
		if _, err := f.svc.QueueHandoff(t.Context(), f.master, map[string]string{f.master: "note"}, false); err != nil {
			t.Fatal(err)
		}
		if err := f.job.advance(t.Context(), f.master); err != nil {
			t.Fatal(err)
		}
		if got := f.pending(t); got.Status != state.HandoffRunning || got.Error != "" {
			t.Fatalf("handoff = %+v; want it running", got.WithoutNotes())
		}
	})
}

// The limit protects the record, which holds one member per note, so it bounds
// the notes and not the master's registry: stopped workers stay registered for 30
// days and must not stop a long-lived master from handing off.
func TestQueueHandoffLimitBoundsMembersNotRegistry(t *testing.T) {
	f := newPassFixture(t)
	setActivity(t, f.master, "done", "Stop", time.Now().Add(-time.Hour))
	master, err := f.svc.Store.Read(f.master)
	if err != nil {
		t.Fatal(err)
	}
	var workers []string
	for i := range 2 * state.MaxHandoffMembers {
		id := fmt.Sprintf("qm-registered-%02d", i)
		m := state.Manifest{
			SessionID: id, TmuxServer: master.TmuxServer, Title: id, Cwd: t.TempDir(), AgentPath: "/usr/bin",
			Agents: []state.AgentManifest{{Name: "claude", Role: "agent", CLI: "/usr/bin/claude", Window: 1, ResumeID: "resume-" + id}},
			Extra:  map[string]json.RawMessage{"parent_session": json.RawMessage(strconv.Quote(f.master))},
		}
		if err := f.svc.Store.Create(m); err != nil {
			t.Fatal(err)
		}
		if err := f.svc.Store.AddWorker(f.master, id); err != nil {
			t.Fatal(err)
		}
		workers = append(workers, id)
	}
	notes := func(n int) map[string]string {
		got := map[string]string{f.master: "note"}
		for _, id := range workers[:n-1] {
			got[id] = "note"
		}
		return got
	}
	if _, err := f.svc.QueueHandoff(t.Context(), f.master, notes(state.MaxHandoffMembers+1), false); err == nil || !strings.Contains(err.Error(), "at most") {
		t.Fatalf("33 notes: err = %v; want the limit", err)
	}
	for _, n := range []int{1, state.MaxHandoffMembers} {
		t.Run(fmt.Sprintf("%d members of %d registered workers", n, len(workers)), func(t *testing.T) {
			queued, err := f.svc.QueueHandoff(t.Context(), f.master, notes(n), false)
			if err != nil || len(queued.Members) != n {
				t.Fatalf("queued = %+v, %v; want %d members", queued, err, n)
			}
			// Finish it so the next request is not refused as a second handoff.
			h := f.pending(t)
			h.Status = state.HandoffFailed
			if err := f.svc.Store.FinishHandoff(h); err != nil {
				t.Fatal(err)
			}
		})
	}
}

// Work left running or scheduled holds a handoff, and the refusal says what it is.
func TestHandoffRefusesWhileWorkIsLeftRunning(t *testing.T) {
	for name, tc := range map[string]struct {
		set  func(*state.PaneState)
		want string
	}{
		"background task": {func(p *state.PaneState) { p.BackgroundTasks = []string{"shell-1"} }, "background tasks still running"},
		"sub-agent":       {func(p *state.PaneState) { p.ActiveSubagents = map[string]string{"a": "Explore"} }, "sub-agents"},
		"cron":            {func(p *state.PaneState) { p.SessionCrons = []string{"cron-1"} }, "a scheduled wakeup"},
	} {
		t.Run(name, func(t *testing.T) {
			f := newPassFixture(t)
			setActivity(t, f.master, "done", "Stop", time.Now().Add(-time.Hour))
			err := state.UpdateAndLogAt(f.svc.Store.Root(), f.master, &state.StateEvent{Ts: time.Now(), Action: "test"}, func(ss *state.SessionState) bool {
				pane := ss.Panes["agent"]
				tc.set(&pane)
				ss.Panes["agent"] = pane
				return true
			})
			if err != nil {
				t.Fatal(err)
			}
			if _, err := f.svc.QueueHandoff(t.Context(), f.master, map[string]string{f.master: "note"}, false); err != nil {
				t.Fatal(err)
			}
			if err := f.job.advance(t.Context(), f.master); err != nil {
				t.Fatal(err)
			}
			h := f.pending(t)
			if h.Status != state.HandoffQueued {
				t.Fatalf("status = %v, want it to wait", h.Status)
			}
			h.QueuedAt = time.Now().Add(-handoffSettleTimeout)
			if err := f.svc.beginHandoff(t.Context(), h); err != nil {
				t.Fatal(err)
			}
			last, err := f.svc.Store.LastHandoff(f.master)
			if err != nil || last.Status != state.HandoffFailed || !strings.Contains(last.Error, tc.want) || !strings.Contains(last.Error, "cancel it") {
				t.Fatalf("refusal = %v %q (%v), want it to name %q and the way out", last.Status, last.Error, err, tc.want)
			}
		})
	}
}
