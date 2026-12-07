//go:build linux || darwin

package session

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
)

func TestIntegrationHandoffRefreshesMasterAndWorkers(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	t.Run("all replacements start", func(t *testing.T) {
		testHandoffGroup(t, false, false)
	})
	t.Run("one worker fails to start", func(t *testing.T) {
		testHandoffGroup(t, true, false)
	})
	t.Run("workers only leaves the master running", func(t *testing.T) {
		testHandoffGroup(t, false, true)
	})
	t.Run("workers only, one worker fails to start", func(t *testing.T) {
		testHandoffGroup(t, true, true)
	})
}

// testHandoffGroup hands off a master with a live and a stopped worker, or with
// workersOnly just the two workers while the master keeps working.
func testHandoffGroup(t *testing.T, workerFails, workersOnly bool) {
	t.Helper()
	runner := baseIndexOneRunner(t)
	// A worker starts headless, so its first pane runs the launcher. A stub
	// keeps that pane from running this test binary; the test converts the
	// worker to a TUI one right after.
	stub := filepath.Join(t.TempDir(), "qm")
	if err := os.WriteFile(stub, []byte("#!/bin/sh\nexec sleep 600\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("QUESTMASTER_BIN", stub)
	// The agent stub writes the prompt to a temporary file and renames it into place, so the marker appears only once the prompt is whole.
	svc := fakeAgentService(t, runner, `
for arg do
	case "$arg" in
		*"worker cannot start") exit 23 ;;
		"Handoff from the previous conversation."*) printf '%s' "$arg" > handoff-received.partial && mv handoff-received.partial handoff-received ;;
	esac
done
exec sleep 600
`)
	next := int64(1700001000)
	svc.Now = func() int64 {
		next++
		return next
	}
	root := svc.Store.Root()
	t.Setenv(state.StateRootEnv, root)
	ctx := t.Context()
	master, err := svc.Start(ctx, StartOpts{
		Cwd: t.TempDir(), ResumeIDs: map[string]string{"claude": "old-master"},
	})
	if err != nil {
		t.Fatal(err)
	}
	spawn := func(title, resumeID string) StartResult {
		t.Helper()
		worker, err := svc.Spawn(ctx, master.SessionID, SpawnOpts{
			Title: title, Cwd: t.TempDir(), Registry: svc.Registry, ResumeIDs: map[string]string{"claude": resumeID},
		})
		if err != nil {
			t.Fatal(err)
		}
		// The stand-in agent is a shell script, not a stream-json Claude, so these
		// workers run as TUI workers: the manifest changes mode and the session
		// restarts under the stand-in. Handoff keeps a worker's mode.
		if err := svc.Store.Update(worker.SessionID, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
			t.Fatal(err)
		}
		if err := svc.Client.KillSession(ctx, worker.SessionID); err != nil {
			t.Fatal(err)
		}
		if _, err := svc.Continue(ctx, worker.SessionID); err != nil {
			t.Fatal(err)
		}
		return worker
	}
	worker := spawn("example worker", "old-worker")
	stopped := spawn("stopped worker", "old-stopped")
	if err := svc.Client.KillSession(ctx, stopped.SessionID); err != nil {
		t.Fatal(err)
	}
	if !workersOnly {
		if _, err := svc.QueueHandoff(ctx, master.SessionID, map[string]string{master.SessionID: "master note"}, false); err == nil ||
			!strings.Contains(err.Error(), worker.SessionID) {
			t.Fatalf("queue without the worker note returned %v", err)
		}
	}

	mark := func(id, activity, launchID string) {
		t.Helper()
		if err := state.UpdateSessionState(id, func(ss *state.SessionState) bool {
			ss.Panes["agent"] = state.PaneState{Role: "agent", Agent: "claude", State: activity, LastEvent: time.Now().UTC()}
			ss.HandoffTurn = launchID
			return true
		}); err != nil {
			t.Fatal(err)
		}
	}
	mark(master.SessionID, "working", "")
	mark(worker.SessionID, "done", "")
	ref, err := state.ParsePullRequestRef("example/example-app#1")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := state.WatchPullRequest(root, worker.SessionID, ref, time.Now()); err != nil {
		t.Fatal(err)
	}
	const noteLine = "A handoff note with 'single' and \"double\" quotes.\n"
	longNote := strings.Repeat(noteLine, state.MaxHandoffNoteBytes/len(noteLine))
	noteText := map[string]string{master.SessionID: longNote, worker.SessionID: "worker note", stopped.SessionID: longNote}
	if workerFails {
		noteText[worker.SessionID] = "worker cannot start"
	}
	wantMembers := 3
	if workersOnly {
		delete(noteText, master.SessionID)
		wantMembers = 2
	}
	queued, err := svc.QueueHandoff(ctx, master.SessionID, noteText, workersOnly)
	if err != nil {
		t.Fatal(err)
	}
	if queued.Status != state.HandoffQueued || len(queued.Members) != wantMembers || queued.Members[0].Note != "" || queued.WorkersOnly != workersOnly {
		t.Fatalf("queued = %+v", queued)
	}
	if err := svc.Store.RequireNoHandoffFor(master.SessionID, master.SessionID); errors.Is(err, state.ErrHandoffInProgress) != !workersOnly {
		t.Fatalf("master hold = %v, want held only for a full handoff", err)
	}
	masterBefore, err := svc.Store.Read(master.SessionID)
	if err != nil {
		t.Fatal(err)
	}
	masterPaneBefore, err := svc.Client.RolePane(ctx, master.SessionID, tmux.RoleAgent)
	if err != nil {
		t.Fatal(err)
	}
	job := &HandoffJob{service: svc}
	if err := job.advance(ctx, master.SessionID); err != nil {
		t.Fatal(err)
	}
	pending, err := svc.Store.PendingHandoff(master.SessionID)
	if !workersOnly && (err != nil || pending.Status != state.HandoffQueued) {
		t.Fatalf("handoff advanced while master was working: %+v, %v", pending, err)
	}
	msg := message.NewServiceWithRouter(svc.Store, svc.router())
	if delivered, err := msg.Notify(ctx, worker.SessionID, "example alert"); delivered != "" || err != nil {
		t.Fatalf("notification during handoff = %q, %v", delivered, err)
	}

	if !workersOnly {
		mark(master.SessionID, "done", "")
	}
	cwds := map[string]string{master.SessionID: master.Cwd, worker.SessionID: worker.Cwd}
	for deadline := time.Now().Add(sessionIntegrationWaitTimeout); ; {
		if time.Now().After(deadline) {
			pending, _ := svc.Store.PendingHandoff(master.SessionID)
			t.Fatalf("handoff timed out: %+v", pending.WithoutNotes())
		}
		if err := job.advance(ctx, master.SessionID); err != nil {
			t.Fatal(err)
		}
		pending, err := svc.Store.PendingHandoff(master.SessionID)
		if errors.Is(err, os.ErrNotExist) {
			break
		}
		if err != nil {
			t.Fatal(err)
		}
		for _, member := range pending.Members {
			if member.Status != state.HandoffStarting {
				continue
			}
			marker := filepath.Join(cwds[member.SessionID], "handoff-received")
			if data, err := os.ReadFile(marker); err == nil && strings.HasSuffix(string(data), noteText[member.SessionID]) {
				// The stub has the same two readiness signals as a real harness.
				mark(member.SessionID, "working", pending.ID)
				if err := svc.Store.Update(member.SessionID, func(m *state.Manifest) {
					m.Agents[0].ResumeID = "new-" + member.SessionID
				}); err != nil {
					t.Fatal(err)
				}
			}
		}
		time.Sleep(20 * time.Millisecond)
	}

	wantStatus := state.HandoffComplete
	if workerFails {
		wantStatus = state.HandoffPartial
	}
	result, err := svc.Store.LastHandoff(master.SessionID)
	if err != nil || result.Status != wantStatus {
		t.Fatalf("completed = %+v, %v", result.WithoutNotes(), err)
	}
	replaced := result.Members[:2]
	if workersOnly {
		replaced = result.Members[:1]
	}
	for i, member := range replaced {
		pane, err := svc.Client.RolePane(ctx, member.SessionID, tmux.RoleAgent)
		if workerFails && member.SessionID == worker.SessionID {
			if err != nil || !pane.Dead || pane.ID != queued.Members[i].Pane || member.Status != state.HandoffFailed {
				t.Fatalf("failed worker = %+v, %+v, %v", pane, member, err)
			}
			if _, err := svc.Continue(ctx, worker.SessionID); err != nil {
				t.Fatal(err)
			}
			m, err := svc.Store.Read(worker.SessionID)
			if err != nil || activeResumeID(m) != "old-worker" {
				t.Fatalf("recovered worker conversation = %q, %v", activeResumeID(m), err)
			}
			continue
		}
		if err != nil || pane.Dead || pane.ID != queued.Members[i].Pane || member.ConversationID != "new-"+member.SessionID {
			t.Fatalf("replacement for %s = %+v, %+v, %v", member.SessionID, pane, member, err)
		}
	}
	if workersOnly {
		masterAfter, err := svc.Store.Read(master.SessionID)
		masterPane, paneErr := svc.Client.RolePane(ctx, master.SessionID, tmux.RoleAgent)
		if err != nil || paneErr != nil || masterAfter.AgentLaunchID != masterBefore.AgentLaunchID || activeResumeID(masterAfter) != "old-master" ||
			masterPane.ID != masterPaneBefore.ID || masterPane.Dead {
			t.Fatalf("master was disturbed: %+v, %+v, %v, %v", masterAfter.Agents, masterPane, err, paneErr)
		}
	}
	workers, err := svc.Store.GetWorkers(master.SessionID)
	if err != nil || len(workers) != 2 || workers[0] != worker.SessionID || workers[1] != stopped.SessionID {
		t.Fatalf("registered workers = %v, %v", workers, err)
	}
	watches, err := state.LoadPullRequests(root)
	if err != nil || len(watches) != 1 || len(watches[0].Watchers) != 1 || watches[0].Watchers[0].SessionID != worker.SessionID {
		t.Fatalf("watches = %+v, %v", watches, err)
	}
	if alive, err := svc.Client.HasSession(ctx, stopped.SessionID); err != nil || alive {
		t.Fatalf("stopped worker liveness = %v, %v", alive, err)
	}
	if _, err := svc.Continue(ctx, stopped.SessionID); err != nil {
		t.Fatal(err)
	}
	marker := filepath.Join(stopped.Cwd, "handoff-received")
	waitForPromptEnding(t, marker, noteText[stopped.SessionID])
	if n, err := svc.Store.HandoffNote(stopped.SessionID); err != nil || n.Note != "" {
		t.Fatalf("continued note = %+v, %v", n, err)
	}
}

// waitForPromptEnding waits until path holds a prompt that ends with note. The marker
// existing does not show that the prompt under test has been written, so the wait is on its content.
func waitForPromptEnding(t *testing.T, path, note string) {
	t.Helper()
	deadline := time.Now().Add(sessionIntegrationWaitTimeout)
	for {
		data, err := os.ReadFile(path)
		if err == nil && strings.HasSuffix(string(data), note) {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("continued worker's initial prompt = %q, %v", data, err)
		}
		time.Sleep(20 * time.Millisecond)
	}
}
