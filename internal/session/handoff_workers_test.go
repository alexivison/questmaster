//go:build linux || darwin

package session

import (
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// workerHandoffFixture is a master with two stopped workers, one that a handoff
// can name and one it leaves alone, and a third worker under another master.
type workerHandoffFixture struct {
	svc                    *Service
	master, named, other   string
	foreignMaster, foreign string
}

func newWorkerHandoffFixture(t *testing.T) workerHandoffFixture {
	t.Helper()
	// Each worker's launcher socket lives under the state root and must fit a
	// Unix socket path, which a long macOS TMPDIR can overflow.
	t.Setenv("TMPDIR", "/tmp")
	svc, runner := setupService(t)
	setTestStateRoot(t, svc.Store.Root())
	svc.Now = uniqueSessionClock()
	f := workerHandoffFixture{svc: svc, master: "qm-master", foreignMaster: "qm-foreign-master"}
	createTestManifest(t, svc.Store, f.master, "master", t.TempDir(), "master")
	createTestManifest(t, svc.Store, f.foreignMaster, "foreign master", t.TempDir(), "master")
	spawn := func(master, title string) string {
		t.Helper()
		result, err := svc.Start(t.Context(), StartOpts{Cwd: t.TempDir(), MasterID: master, Title: title, Prompt: "do the thing"})
		if err != nil {
			t.Fatalf("start worker %s: %v", title, err)
		}
		// A stopped worker has no tmux session, so its member is deferred and
		// needs no pane to stage a note.
		delete(runner.sessions, result.SessionID)
		return result.SessionID
	}
	f.named, f.other, f.foreign = spawn(f.master, "named worker"), spawn(f.master, "other worker"), spawn(f.foreignMaster, "foreign worker")
	return f
}

func TestQueueWorkerOnlyHandoff(t *testing.T) {
	tests := []struct {
		name        string
		workersOnly bool
		notes       func(f workerHandoffFixture) map[string]string
		wantMembers func(f workerHandoffFixture) []string
		wantError   func(f workerHandoffFixture) string
	}{
		{
			name: "one worker", workersOnly: true,
			notes:       func(f workerHandoffFixture) map[string]string { return map[string]string{f.named: "note"} },
			wantMembers: func(f workerHandoffFixture) []string { return []string{f.named} },
		},
		{
			name: "several workers keep registry order", workersOnly: true,
			notes: func(f workerHandoffFixture) map[string]string {
				return map[string]string{f.other: "note", f.named: "note"}
			},
			wantMembers: func(f workerHandoffFixture) []string { return []string{f.named, f.other} },
		},
		{
			name: "master note refused", workersOnly: true,
			notes: func(f workerHandoffFixture) map[string]string {
				return map[string]string{f.master: "note", f.named: "note"}
			},
			wantError: func(f workerHandoffFixture) string { return "takes no note for master " + f.master },
		},
		{
			name: "master note alone refused", workersOnly: true,
			notes:     func(f workerHandoffFixture) map[string]string { return map[string]string{f.master: "note"} },
			wantError: func(f workerHandoffFixture) string { return "takes no note for master " + f.master },
		},
		{
			name: "unknown session refused", workersOnly: true,
			notes:     func(f workerHandoffFixture) map[string]string { return map[string]string{"qm-nobody": "note"} },
			wantError: func(f workerHandoffFixture) string { return "qm-nobody is not a worker of master " + f.master },
		},
		{
			name: "another master's worker refused", workersOnly: true,
			notes: func(f workerHandoffFixture) map[string]string {
				return map[string]string{f.named: "note", f.foreign: "note"}
			},
			wantError: func(f workerHandoffFixture) string { return f.foreign + " is not a worker of master " + f.master },
		},
		{
			name: "blank note refused", workersOnly: true,
			notes:     func(f workerHandoffFixture) map[string]string { return map[string]string{f.named: "  "} },
			wantError: func(f workerHandoffFixture) string { return "invalid handoff note" },
		},
		{
			// The full group still needs the master's live pane and note.
			name:      "full mode still requires the master",
			notes:     func(f workerHandoffFixture) map[string]string { return map[string]string{f.named: "note"} },
			wantError: func(f workerHandoffFixture) string { return "master " + f.master + " has no live agent pane" },
		},
		{
			name: "full mode still refuses a foreign worker",
			notes: func(f workerHandoffFixture) map[string]string {
				return map[string]string{f.master: "note", f.foreign: "note"}
			},
			wantError: func(f workerHandoffFixture) string { return "master " + f.master + " has no live agent pane" },
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			f := newWorkerHandoffFixture(t)
			h, err := f.svc.QueueHandoff(t.Context(), f.master, tt.notes(f), tt.workersOnly)
			if tt.wantError != nil {
				if want := tt.wantError(f); err == nil || !strings.Contains(err.Error(), want) {
					t.Fatalf("QueueHandoff = %+v, %v; want error containing %q", h, err, want)
				}
				if _, err := f.svc.Store.PendingHandoff(f.master); err == nil {
					t.Fatal("a refused request left a pending handoff")
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			var got []string
			for _, member := range h.Members {
				if member.Note != "" || member.Status != state.HandoffDeferred {
					t.Fatalf("member = %+v; want a deferred member without its note in the CLI view", member)
				}
				got = append(got, member.SessionID)
			}
			if want := tt.wantMembers(f); strings.Join(got, ",") != strings.Join(want, ",") || h.WorkersOnly != tt.workersOnly || h.Status != state.HandoffQueued {
				t.Fatalf("handoff = %+v; want members %v", h, want)
			}
			pending, err := f.svc.Store.PendingHandoff(f.master)
			if err != nil || !pending.WorkersOnly || pending.Members[0].Note == "" {
				t.Fatalf("pending = %+v, %v; want the worker-only record with its note", pending, err)
			}
		})
	}
}

func TestQueueRefusesSecondHandoff(t *testing.T) {
	f := newWorkerHandoffFixture(t)
	if _, err := f.svc.QueueHandoff(t.Context(), f.master, map[string]string{f.named: "note"}, true); err != nil {
		t.Fatal(err)
	}
	// One pending handoff per master, even for a different worker.
	_, err := f.svc.QueueHandoff(t.Context(), f.master, map[string]string{f.other: "note"}, true)
	if !errors.Is(err, state.ErrHandoffInProgress) {
		t.Fatalf("second worker-only handoff = %v, want %v", err, state.ErrHandoffInProgress)
	}
	_, err = f.svc.QueueHandoff(t.Context(), f.master, map[string]string{f.master: "note"}, false)
	if !errors.Is(err, state.ErrHandoffInProgress) {
		t.Fatalf("full handoff over a worker-only one = %v, want %v", err, state.ErrHandoffInProgress)
	}
}

// A worker-only handoff has no master to wait for, so its workers are not
// failed for a master that never starts.
func TestAdvanceWorkerHandoffDoesNotWaitForMaster(t *testing.T) {
	f := newWorkerHandoffFixture(t)
	member := func(id, status string) state.HandoffMember {
		return state.HandoffMember{SessionID: id, Agent: "claude", Status: status, Pane: "%99", PID: 4242, Note: "note"}
	}
	t.Run("master-led handoff fails workers behind a failed master", func(t *testing.T) {
		h := state.Handoff{
			ID: "handoff-1", MasterID: f.master, Status: state.HandoffRunning, QueuedAt: time.Now().UTC(),
			Members: []state.HandoffMember{member(f.master, state.HandoffFailed), member(f.named, state.HandoffWaiting)},
		}
		if err := f.svc.advanceHandoff(t.Context(), h); err != nil {
			t.Fatal(err)
		}
		// Nothing is left to run, so the handoff is already finished.
		got, err := f.svc.Store.LastHandoff(f.master)
		if err != nil || got.Status != state.HandoffFailed {
			t.Fatalf("handoff = %+v, %v; want it failed", got, err)
		}
		if worker := got.Members[1]; worker.Status != state.HandoffFailed || !strings.Contains(worker.Error, "master did not start") {
			t.Fatalf("worker = %+v; want it failed for the master", worker)
		}
	})
	t.Run("worker-only handoff works its member", func(t *testing.T) {
		h := state.Handoff{
			ID: "handoff-2", MasterID: f.master, Status: state.HandoffRunning, QueuedAt: time.Now().UTC(), WorkersOnly: true,
			Members: []state.HandoffMember{member(f.named, state.HandoffWaiting)},
		}
		if err := f.svc.advanceHandoff(t.Context(), h); err != nil {
			t.Fatal(err)
		}
		got, err := f.svc.Store.PendingHandoff(f.master)
		if err != nil {
			t.Fatal(err)
		}
		// The stand-in worker has no pane, so its own step fails, but for its
		// own reason and not for the master.
		if worker := got.Members[0]; worker.Status != state.HandoffFailed || strings.Contains(worker.Error, "master did not start") {
			t.Fatalf("worker = %+v; want it failed on its own step", worker)
		}
	})
}

func TestFinishHandoffStatus(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name        string
		workersOnly bool
		statuses    []string
		want        string
	}{
		{name: "full, all ready", statuses: []string{"ready", "ready"}, want: state.HandoffComplete},
		{name: "full, a worker failed", statuses: []string{"ready", "failed"}, want: state.HandoffPartial},
		{name: "full, master failed", statuses: []string{"failed", "failed"}, want: state.HandoffFailed},
		{name: "workers, all ready", workersOnly: true, statuses: []string{"ready", "ready"}, want: state.HandoffComplete},
		{name: "workers, one deferred", workersOnly: true, statuses: []string{"ready", "deferred"}, want: state.HandoffComplete},
		{name: "workers, one failed", workersOnly: true, statuses: []string{"ready", "failed"}, want: state.HandoffPartial},
		{name: "workers, first failed", workersOnly: true, statuses: []string{"failed", "ready"}, want: state.HandoffPartial},
		{name: "workers, all failed", workersOnly: true, statuses: []string{"failed", "failed"}, want: state.HandoffFailed},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			svc, _ := setupService(t)
			h := state.Handoff{ID: "handoff-1", MasterID: "qm-master", Status: state.HandoffRunning, QueuedAt: time.Now().UTC(), WorkersOnly: tt.workersOnly}
			ids := []string{"qm-master", "qm-worker-1", "qm-worker-2"}
			if tt.workersOnly {
				ids = ids[1:]
			}
			for i, status := range tt.statuses {
				h.Members = append(h.Members, state.HandoffMember{SessionID: ids[i], Agent: "claude", Status: status})
			}
			if err := svc.finishHandoff(h); err != nil {
				t.Fatal(err)
			}
			got, err := svc.Store.LastHandoff("qm-master")
			if err != nil || got.Status != tt.want {
				t.Fatalf("status = %q, %v; want %q", got.Status, err, tt.want)
			}
		})
	}
}

// A pending worker-only handoff holds its members' lifecycle and leaves the
// master and the other workers free; a full handoff holds the whole group.
func TestWorkerHandoffGatesLifecycle(t *testing.T) {
	for _, workersOnly := range []bool{true, false} {
		name := "full"
		if workersOnly {
			name = "worker-only"
		}
		t.Run(name, func(t *testing.T) {
			f := newWorkerHandoffFixture(t)
			members := []state.HandoffMember{{SessionID: f.named, Agent: "claude", Status: state.HandoffDeferred, Note: "note"}}
			if !workersOnly {
				members = append([]state.HandoffMember{{SessionID: f.master, Agent: "claude", Status: state.HandoffWaiting, Note: "note"}}, members...)
			}
			if err := f.svc.Store.SaveHandoff(state.Handoff{
				ID: "handoff-1", MasterID: f.master, Status: state.HandoffQueued, QueuedAt: time.Now().UTC(),
				WorkersOnly: workersOnly, Members: members,
			}); err != nil {
				t.Fatal(err)
			}
			held := func(err error) bool { return errors.Is(err, state.ErrHandoffInProgress) }

			if _, err := f.svc.Continue(t.Context(), f.named); !held(err) {
				t.Fatalf("Continue(member) = %v, want held", err)
			}
			if _, err := f.svc.Delete(t.Context(), f.master); !held(err) {
				t.Fatalf("Delete(master) = %v, want held: it cascades over the members", err)
			}
			if _, err := f.svc.Delete(t.Context(), f.named); !held(err) {
				t.Fatalf("Delete(member) = %v, want held", err)
			}

			_, spawnErr := f.svc.Start(t.Context(), StartOpts{Cwd: t.TempDir(), MasterID: f.master, Title: "late worker", Prompt: "do the thing"})
			if held(spawnErr) != !workersOnly || spawnErr != nil && workersOnly {
				t.Fatalf("spawn under the master = %v; free want %v", spawnErr, workersOnly)
			}
			_, continueErr := f.svc.Continue(t.Context(), f.other)
			if held(continueErr) != !workersOnly {
				t.Fatalf("Continue(other worker) = %v; held want %v", continueErr, !workersOnly)
			}
			_, deleteErr := f.svc.Delete(t.Context(), f.other)
			if held(deleteErr) != !workersOnly || deleteErr != nil && workersOnly {
				t.Fatalf("Delete(other worker) = %v; free want %v", deleteErr, workersOnly)
			}
		})
	}
}
