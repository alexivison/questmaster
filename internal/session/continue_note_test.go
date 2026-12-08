package session

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// stageNote stages a handoff note for a stopped worker the way a finished
// handoff does: a deferred member of a complete handoff.
func stageNote(t *testing.T, svc *Service, id, handoffID, note string) {
	t.Helper()
	m, err := svc.Store.Read(id)
	if err != nil {
		t.Fatal(err)
	}
	h := state.Handoff{
		ID: handoffID, MasterID: m.HandoffMasterID(), Status: state.HandoffComplete, QueuedAt: time.Now().UTC(),
		Members: []state.HandoffMember{{SessionID: id, Agent: "claude", Status: state.HandoffDeferred, Note: note}},
	}
	if err := svc.Store.SaveHandoff(h); err != nil {
		t.Fatal(err)
	}
	if err := svc.Store.FinishHandoff(h); err != nil {
		t.Fatal(err)
	}
}

// noteWorker is a stopped headless worker with a staged note, stopped either as a
// gone tmux session or as a dead agent pane (the two Continue paths).
func noteWorker(t *testing.T, svc *Service, runner *mockRunner, deadPane bool, handoffID string) string {
	t.Helper()
	id := stoppedHeadlessWorker(t, svc, runner)
	if deadPane {
		runner.sessions[id] = true
		runner.deadPanes[runner.sessionPane(id)] = "17"
	}
	stageNote(t, svc, id, handoffID, "carry on with the parser")
	return id
}

func launchedWithNote(runner *mockRunner, from int) bool {
	for _, call := range runner.calls[from:] {
		for _, arg := range call.args {
			if strings.Contains(arg, "carry on with the parser") {
				return true
			}
		}
	}
	return false
}

func noteStaged(t *testing.T, svc *Service, id string) bool {
	t.Helper()
	n, err := svc.Store.HandoffNote(id)
	if err != nil {
		t.Fatal(err)
	}
	return n.Note != ""
}

// A launch that consumed a staged note still records what the relaunch used
// (the mode a jump chose, the agent path, last_resumed_at, the exit), and leaves
// the resume IDs as markHandoffLaunch set them: the conversation is new.
func TestContinueWithANoteRecordsTheRelaunch(t *testing.T) {
	for _, tc := range []struct {
		name     string
		deadPane bool
	}{
		{name: "tmux session gone"},
		{name: "agent process exited", deadPane: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			svc, runner := setupService(t)
			id := noteWorker(t, svc, runner, tc.deadPane, "handoff-A")

			result, err := svc.SwitchToTUI(t.Context(), id)
			if err != nil || !result.Switched || !result.Continued {
				t.Fatalf("SwitchToTUI = %+v, %v", result, err)
			}
			if !launchedWithNote(runner, 0) {
				t.Fatal("the relaunch did not carry the note")
			}
			m, err := svc.Store.Read(id)
			if err != nil {
				t.Fatal(err)
			}
			if got := agentOf(t, svc.Store, id); got.Mode != state.ModeTUI || got.ResumeID != "" {
				t.Errorf("agent after the note launch: mode=%q resume=%q, want tui and no resume ID", got.Mode, got.ResumeID)
			}
			if m.ExtraString("last_resumed_at") == "" {
				t.Error("last_resumed_at not recorded for a note launch")
			}
			if tc.deadPane && m.ExtraString("last_agent_exit") != "exit 17" {
				t.Errorf("last_agent_exit = %q, want exit 17", m.ExtraString("last_agent_exit"))
			}
			if got := m.ExtraString(previousResumeKey); got != "conversation-1" {
				t.Errorf("previous resume ID = %q, want conversation-1 kept for recovery", got)
			}
			if m.ExtraString("claude_session_id") != "" {
				t.Errorf("the old resume ID was written back: %q", m.ExtraString("claude_session_id"))
			}
			if noteStaged(t, svc, id) {
				t.Error("the consumed note is still staged")
			}
		})
	}
}

// A Continue that fails after marking the note's launch ID leaves the note
// staged, and the next Continue submits it: a launch ID on the manifest is not
// proof that the pane was launched with the note.
func TestFailedContinueKeepsTheNoteForTheNextOne(t *testing.T) {
	for _, tc := range []struct {
		name     string
		deadPane bool
	}{
		{name: "tmux session gone"},
		{name: "agent process exited", deadPane: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			svc, runner := setupService(t)
			id := noteWorker(t, svc, runner, tc.deadPane, "handoff-B")

			failing := true
			orig := runner.defaultHandler
			runner.fn = func(ctx context.Context, args ...string) (string, error) {
				if failing && len(args) > 0 && args[0] == "respawn-pane" {
					failing = false
					return "", errors.New("transient tmux failure")
				}
				return orig(ctx, args...)
			}
			if _, err := svc.Continue(t.Context(), id); err == nil {
				t.Fatal("the first Continue succeeded; want the injected failure")
			}
			if !noteStaged(t, svc, id) {
				t.Fatal("the failed Continue dropped the staged note")
			}

			from := len(runner.calls)
			if _, err := svc.Continue(t.Context(), id); err != nil {
				t.Fatalf("second Continue: %v", err)
			}
			if !launchedWithNote(runner, from) {
				t.Fatal("the second Continue did not carry the note")
			}
			m, err := svc.Store.Read(id)
			if err != nil {
				t.Fatal(err)
			}
			if m.AgentLaunchID != "handoff-B" {
				t.Errorf("launch ID = %q, want the note's handoff-B", m.AgentLaunchID)
			}
			if noteStaged(t, svc, id) {
				t.Error("the submitted note is still staged")
			}
		})
	}
}

// A note whose submission was recorded is not submitted again, even if the file
// is still there (a crash between the record and its removal).
func TestContinueDoesNotSubmitARecordedNoteTwice(t *testing.T) {
	for _, tc := range []struct {
		name     string
		deadPane bool
	}{
		{name: "tmux session gone"},
		{name: "agent process exited", deadPane: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			svc, runner := setupService(t)
			id := noteWorker(t, svc, runner, tc.deadPane, "handoff-C")
			if _, err := svc.Continue(t.Context(), id); err != nil {
				t.Fatalf("Continue: %v", err)
			}
			// The new conversation reported its ID, and the process stopped again; the
			// note file survived.
			if err := svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].ResumeID = "conversation-2" }); err != nil {
				t.Fatal(err)
			}
			stageNote(t, svc, id, "handoff-C", "carry on with the parser")
			delete(runner.sessions, id)
			delete(runner.deadPanes, runner.sessionPane(id))

			from := len(runner.calls)
			if _, err := svc.Continue(t.Context(), id); err != nil {
				t.Fatalf("second Continue: %v", err)
			}
			if launchedWithNote(runner, from) {
				t.Error("the note was submitted twice")
			}
			if noteStaged(t, svc, id) {
				t.Error("the recorded note was not removed")
			}
		})
	}
}
