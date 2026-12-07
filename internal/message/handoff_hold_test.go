package message

import (
	"errors"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// A worker-only handoff holds messages to and from its members and nobody else;
// a full handoff holds the whole group.
func TestHandoffHoldsOnlyItsMembers(t *testing.T) {
	t.Parallel()
	const master, held, free = "qm-master", "qm-held", "qm-free"
	type send func(svc *Service) error
	relayFrom := func(sender, target string) send {
		return func(svc *Service) error {
			_, err := svc.RelayFrom(t.Context(), sender, target, "hello")
			return err
		}
	}
	report := func(sender string) send {
		return func(svc *Service) error {
			_, err := svc.Report(t.Context(), sender, "done")
			return err
		}
	}
	broadcast := func(sender string) send {
		return func(svc *Service) error {
			_, err := svc.BroadcastFrom(t.Context(), sender, master, "hello")
			return err
		}
	}
	tests := []struct {
		name        string
		workersOnly bool
		send        send
		held        bool
	}{
		{name: "worker-only: master to held worker", workersOnly: true, send: relayFrom(master, held), held: true},
		{name: "worker-only: master to free worker", workersOnly: true, send: relayFrom(master, free)},
		{name: "worker-only: held worker reports to master", workersOnly: true, send: report(held), held: true},
		{name: "worker-only: free worker reports to master", workersOnly: true, send: report(free)},
		{name: "worker-only: held worker to free peer", workersOnly: true, send: relayFrom(held, free), held: true},
		{name: "worker-only: free worker to held peer", workersOnly: true, send: relayFrom(free, held), held: true},
		{name: "worker-only: master broadcast reaches only the free worker", workersOnly: true, send: broadcast(master)},
		{name: "full: master to worker", send: relayFrom(master, free), held: true},
		{name: "full: worker reports to master", send: report(free), held: true},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			store := setupStore(t)
			createManifest(t, store, master, "master", "master")
			createWorkerManifest(t, store, held, master)
			createWorkerManifest(t, store, free, master)
			members := []state.HandoffMember{{SessionID: held, Agent: "claude", Status: state.HandoffDeferred, Note: "note"}}
			if !tt.workersOnly {
				members = append([]state.HandoffMember{{SessionID: master, Agent: "claude", Status: state.HandoffWaiting}}, members...)
			}
			if err := store.SaveHandoff(state.Handoff{
				ID: "handoff-1", MasterID: master, Status: state.HandoffQueued, QueuedAt: time.Now().UTC(),
				WorkersOnly: tt.workersOnly, Members: members,
			}); err != nil {
				t.Fatal(err)
			}
			var sent []string
			svc := newService(store, idleAndSendRunner(&sent))
			err := tt.send(svc)
			if tt.held {
				if !errors.Is(err, state.ErrHandoffInProgress) || len(sent) != 0 {
					t.Fatalf("send = %v with %v typed; want the handoff to hold it", err, sent)
				}
				return
			}
			// The broadcast reaches the free worker and reports the held one.
			if err != nil && !errors.Is(err, state.ErrHandoffInProgress) || len(sent) == 0 {
				t.Fatalf("send = %v with %v typed; want it delivered", err, sent)
			}
		})
	}
}
