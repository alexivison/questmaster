package cmd

import (
	"context"
	"errors"
	"os"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// recordWorkerFailure tells the feed and the tracker row what the pane of a
// headless worker cannot: the pane is empty and qm session read renders the feed, so a
// turn that failed (an expired login, a usage limit) or a launcher that ended would
// otherwise leave a worker that is silently stuck on "working". text is the bare
// message. A failed turn leaves the row blocked with the error as its activity, as
// a Pi error does, so the master is alerted; ended means the worker's process is
// gone and the row is stopped. Both add an "Error: ..." message to the feed
// (credentials redacted).
//
// A launcher whose launch the manifest no longer names (a previous one still
// stopping) writes nothing, as a hook from it would be refused.
func recordWorkerFailure(store *state.Store, sessionID, agentName, text string, ended bool, at time.Time) error {
	text = strings.TrimSpace(redactCredentials(text))
	if text == "" {
		return nil
	}
	manifest, err := store.Read(sessionID)
	if err != nil {
		return err
	}
	if manifest.AgentLaunchID != "" && manifest.AgentLaunchID != os.Getenv(state.AgentLaunchEnv) {
		return nil
	}
	paneState, activity := "blocked", "Error: "+text
	if ended {
		paneState, activity = "stopped", text
	}
	ev := &state.StateEvent{
		Ts: at, Agent: agentName, Role: "agent", Action: "failed",
		State: paneState, Activity: truncatePromptLine(activity), Kind: "LauncherFailure",
	}
	update := trackCompaction(ev, trackWorkerAttention(ev, func(ss *state.SessionState) bool {
		pane, ok := ss.Panes["agent"]
		if !ok {
			pane = state.PaneState{Role: "agent"}
		}
		if overtaken(at, pane.LastEvent) {
			return false // a newer hook already moved the row on
		}
		pane.Agent, pane.Role = agentName, "agent"
		pane.State, pane.Activity, pane.Tool, pane.LastKind = paneState, ev.Activity, "", ev.Kind
		pane.LastEvent, pane.Seq = at, at.UnixNano()
		state.ClearRunningTools(&pane)
		if ended {
			clearActiveSubagents(&pane)
			pane.BackgroundTasks, pane.SessionCrons = nil, nil
			pane.DiedAt = at
		}
		// The next turn's own status entry must not be skipped as a repeat.
		pane.LastChatStatus = ""
		ss.Panes["agent"] = pane
		ss.SeenAt = at
		return true
	}))
	stateErr := state.UpdateAndLogAt(store.Root(), sessionID, ev, update)
	// A message, as a Pi error is: the feed shows a status entry only for a state
	// name, and drops free text.
	feedErr := workerfeed.RecordChatEntryAt(store.Root(), sessionID, "message", "Error: "+text, at)
	return errors.Join(stateErr, feedErr)
}

// recordLauncherExit records the error a headless launcher ends with, when it
// was not asked to stop. Run's own returns: a signal-driven stop is nil, so any
// error is a worker that stopped by itself.
func recordLauncherExit(store *state.Store, sessionID, agentName string, runErr error) {
	if runErr == nil || errors.Is(runErr, context.Canceled) {
		return
	}
	_ = recordWorkerFailure(store, sessionID, agentName, runErr.Error(), true, time.Now().UTC())
}

// paneClosedMidTurn is the feed entry for a headless worker whose pane closed
// while a turn was running. The row goes stopped by itself; the turn's lost work
// is what nothing else shows. An idle worker's close is the ordinary end of a
// session and gets no entry.
const paneClosedMidTurn = "Stopped: the worker's pane closed mid-turn"

// recordClosedMidTurn adds paneClosedMidTurn to the worker's feed, unless the
// manifest no longer names this launcher's launch (a restart replaced it). The
// row is left to the hooks.
func recordClosedMidTurn(store *state.Store, sessionID string, at time.Time) error {
	manifest, err := store.Read(sessionID)
	if err != nil {
		return err
	}
	if manifest.AgentLaunchID != "" && manifest.AgentLaunchID != os.Getenv(state.AgentLaunchEnv) {
		return nil
	}
	return workerfeed.RecordChatEntryAt(store.Root(), sessionID, "message", paneClosedMidTurn, at)
}

// closedMidTurnRecorder is the launchers' ClosedMidTurn callback. A stop signal
// is already tearing the worker down, so the write is given two seconds.
func closedMidTurnRecorder(store *state.Store, sessionID string) func() {
	return func() {
		done := make(chan struct{})
		go func() {
			defer close(done)
			_ = recordClosedMidTurn(store, sessionID, time.Now().UTC())
		}()
		select {
		case <-done:
		case <-time.After(2 * time.Second):
		}
	}
}
