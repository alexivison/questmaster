package cmd

import (
	"errors"
	"fmt"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func TestHookRecordsTheWorkersTurnEnds(t *testing.T) {
	for _, tc := range []struct {
		agent, start, end string
		payload           hookPayload
		interrupted       bool
	}{
		{agent: "claude", start: "working", end: "done"},
		{agent: "claude", start: "working", end: "interrupted", interrupted: true},
		{agent: "codex", start: "working", end: "done"},
		{agent: "codex", start: "working", end: "interrupted", interrupted: true},
		{agent: "pi", start: "agent_start", end: "agent_settled"},
		{agent: "pi", start: "agent_start", end: "agent_settled", payload: hookPayload{"stopReason": "aborted"}, interrupted: true},
	} {
		t.Run(tc.agent+" "+tc.end+" "+map[bool]string{true: "interrupted"}[tc.interrupted], func(t *testing.T) {
			_, _, hook := tickingRunner(t)
			if pane := hook(tc.agent, tc.start, hookPayload{}); !pane.TurnEndedAt.IsZero() {
				t.Fatalf("a starting turn ended: %v", pane.TurnEndedAt)
			}
			pane := hook(tc.agent, tc.end, tc.payload)
			if !pane.TurnEndedAt.Equal(pane.LastEvent) || pane.TurnInterrupted != tc.interrupted {
				t.Fatalf("turn end = %v interrupted %v, want %v interrupted %v", pane.TurnEndedAt, pane.TurnInterrupted, pane.LastEvent, tc.interrupted)
			}
			ended := pane.TurnEndedAt
			pane = hook(tc.agent, tc.start, hookPayload{})
			if !pane.TurnEndedAt.Equal(ended) {
				t.Fatalf("the next turn moved the last turn end to %v", pane.TurnEndedAt)
			}
		})
	}
}

func TestHookSubagentStopIsNoTurnEndAndMarksTheWorkEnded(t *testing.T) {
	for _, agentName := range []string{"claude", "codex", "pi"} {
		t.Run(agentName, func(t *testing.T) {
			_, _, hook := tickingRunner(t)
			start, end := "working", "done"
			if agentName == "pi" {
				start, end = "agent_start", "agent_settled"
			}
			sub := hookPayload{"agent_id": "sub-1", "agent_type": "Explore", "subagent_id": "sub-1"}
			hook(agentName, start, hookPayload{})
			hook(agentName, "subagent_start", sub)
			ended := hook(agentName, end, hookPayload{})
			if !ended.WorkRunning() {
				t.Fatalf("the sub-agent is not running: %+v", ended.ActiveSubagents)
			}
			pane := hook(agentName, "subagent_stop", sub)
			if !pane.TurnEndedAt.Equal(ended.TurnEndedAt) {
				t.Fatalf("a sub-agent's stop ended the turn: %v", pane.TurnEndedAt)
			}
			if pane.WorkRunning() || !pane.WorkEndedAt.Equal(pane.LastEvent) {
				t.Fatalf("work ended = %v running %v, want %v", pane.WorkEndedAt, pane.WorkRunning(), pane.LastEvent)
			}
		})
	}
}

// A launcher that ended is a death; the worker running again, or its harness's exit
// hook, is not.
func TestLauncherFailureIsRecordedAsADeath(t *testing.T) {
	for i, tc := range []struct{ agent, exit string }{
		{"claude", "stopped"}, {"codex", "working"}, {"pi", "session_shutdown"},
	} {
		t.Run(tc.agent, func(t *testing.T) {
			id := fmt.Sprintf("qm-170000009%d", i)
			store := newFailureStore(t, id)
			if err := store.Update(id, func(m *state.Manifest) { m.Agents[0].Name = tc.agent }); err != nil {
				t.Fatal(err)
			}
			at := time.Now().Add(-time.Hour)
			if err := recordWorkerFailure(store, id, tc.agent, "usage limit", false, at); err != nil {
				t.Fatal(err)
			}
			if pane := loadAgentPane(t, store, id); !pane.DiedAt.IsZero() {
				t.Fatalf("a failed turn is not a death: %v", pane.DiedAt)
			}
			recordLauncherExit(store, id, tc.agent, errors.New("exit status 1"))
			if pane := loadAgentPane(t, store, id); pane.State != "stopped" || pane.DiedAt.IsZero() {
				t.Fatalf("pane after the launcher ended = %q died %v", pane.State, pane.DiedAt)
			}
			r := newHookRunner(store, nil)
			if stderr := runHookWithStdin(r, tc.agent, tc.exit, id, hookPayload{}); stderr != "" {
				t.Fatal(stderr)
			}
			if pane := loadAgentPane(t, store, id); !pane.DiedAt.IsZero() {
				t.Fatalf("%s left the death %v", tc.exit, pane.DiedAt)
			}
		})
	}
}
