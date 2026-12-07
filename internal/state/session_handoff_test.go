package state

import (
	"errors"
	"os"
	"testing"
	"time"
)

func handoffFixture(masterID string, workersOnly bool, members ...string) Handoff {
	h := Handoff{ID: "handoff-1", MasterID: masterID, Status: HandoffQueued, QueuedAt: time.Now().UTC(), WorkersOnly: workersOnly}
	for _, id := range members {
		h.Members = append(h.Members, HandoffMember{SessionID: id, Agent: "claude", Status: HandoffDeferred, Note: "note"})
	}
	return h
}

func TestRequireNoHandoffFor(t *testing.T) {
	t.Parallel()
	const master, w1, w2 = "qm-master", "qm-worker-1", "qm-worker-2"
	tests := []struct {
		name      string
		pending   *Handoff
		sessionID string
		held      bool
	}{
		{name: "nothing pending", sessionID: master},
		{name: "full handoff holds the master", pending: ptr(handoffFixture(master, false, master, w1)), sessionID: master, held: true},
		{name: "full handoff holds a worker", pending: ptr(handoffFixture(master, false, master, w1)), sessionID: w1, held: true},
		{name: "full handoff holds a worker it names no note for", pending: ptr(handoffFixture(master, false, master, w1)), sessionID: w2, held: true},
		{name: "worker-only handoff holds its member", pending: ptr(handoffFixture(master, true, w1)), sessionID: w1, held: true},
		{name: "worker-only handoff frees the master", pending: ptr(handoffFixture(master, true, w1)), sessionID: master},
		{name: "worker-only handoff frees other workers", pending: ptr(handoffFixture(master, true, w1)), sessionID: w2},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			store, err := NewStore(t.TempDir())
			if err != nil {
				t.Fatal(err)
			}
			if tt.pending != nil {
				if err := store.SaveHandoff(*tt.pending); err != nil {
					t.Fatal(err)
				}
			}
			err = store.RequireNoHandoffFor(master, tt.sessionID)
			if tt.held != errors.Is(err, ErrHandoffInProgress) || !tt.held && err != nil {
				t.Fatalf("RequireNoHandoffFor(%s) = %v, held want %v", tt.sessionID, err, tt.held)
			}
			// The group-wide check still sees any pending handoff.
			if tt.pending != nil && !errors.Is(store.RequireNoHandoff(master), ErrHandoffInProgress) {
				t.Fatal("RequireNoHandoff ignored a pending handoff")
			}
		})
	}
}

func TestHandoffRecordShape(t *testing.T) {
	t.Parallel()
	const master, worker = "qm-master", "qm-worker-1"
	tests := []struct {
		name    string
		handoff Handoff
		valid   bool
	}{
		{name: "full handoff leads with the master", handoff: handoffFixture(master, false, master, worker), valid: true},
		{name: "full handoff without the master", handoff: handoffFixture(master, false, worker)},
		{name: "worker-only handoff of workers", handoff: handoffFixture(master, true, worker), valid: true},
		{name: "worker-only handoff naming the master first", handoff: handoffFixture(master, true, master, worker)},
		{name: "worker-only handoff naming the master later", handoff: handoffFixture(master, true, worker, master)},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			store, err := NewStore(t.TempDir())
			if err != nil {
				t.Fatal(err)
			}
			if err := store.SaveHandoff(tt.handoff); err != nil {
				t.Fatal(err)
			}
			got, err := store.PendingHandoff(master)
			if tt.valid != (err == nil) {
				t.Fatalf("PendingHandoff = %+v, %v; valid want %v", got, err, tt.valid)
			}
			if err == nil && got.WorkersOnly != tt.handoff.WorkersOnly {
				t.Fatalf("workers_only = %v, want %v", got.WorkersOnly, tt.handoff.WorkersOnly)
			}
		})
	}
}

func TestFinishedWorkerHandoffIsTheLatest(t *testing.T) {
	t.Parallel()
	store, err := NewStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	h := handoffFixture("qm-master", true, "qm-worker-1")
	h.Status = HandoffComplete
	if err := store.SaveHandoff(h); err != nil {
		t.Fatal(err)
	}
	if err := store.FinishHandoff(h); err != nil {
		t.Fatal(err)
	}
	if _, err := store.PendingHandoff("qm-master"); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("pending after finish = %v", err)
	}
	last, err := store.LastHandoff("qm-master")
	if err != nil || !last.WorkersOnly || len(last.Members) != 1 {
		t.Fatalf("last = %+v, %v", last, err)
	}
}
