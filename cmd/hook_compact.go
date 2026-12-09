package cmd

import (
	"encoding/json"
	"fmt"
	"io"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// How a compaction's feed entry reads. Every compaction writes one "compacting"
// entry and then one closing entry:
//   - compactingText opens it;
//   - compactedText closes it when the harness said it finished (PostCompact,
//     Pi's session_compact, or the compact-source SessionStart both Claude and Codex
//     send only after a compaction);
//   - failedText closes it when the harness said it failed or was cancelled (Pi's
//     session_compact_failed);
//   - endedText closes it when a later event of the session shows the compaction is
//     over and nothing says how it went. Claude and Codex have no failure hook, so a
//     failed or Esc-cancelled compaction can only end this way. It claims no success
//     and carries no duration: the later event may come long after the compaction.
const (
	compactingText = "compacting"
	compactedText  = "compacted"
	failedText     = "failed"
	endedText      = "ended"
)

// compactFailedAction is the Pi extension's hook for session_compact_failed.
const compactFailedAction = "compact_failed"

// compactionOutcome is the closing entry text an event gives an open compaction,
// or "" when the event leaves it open.
//
// The completion events close it with their own outcome. The compaction start
// handles itself. A sub-agent's event is the sub-agent's. say, thinking and progress
// can arrive during a compaction (the agent's last words or a late asynchronous
// display hook), and sub-agent start and stop belong to background agents that run
// through it, so none of them says the compaction is over. Every other event is the
// agent doing something other than compacting, so the compaction is over: a tool
// start or end, a prompt, a stop, a notification, a session end, a session start that
// is not a compaction's, and Pi's turn and run events.
func compactionOutcome(ev *state.StateEvent) string {
	if ev.AgentID != "" {
		return ""
	}
	switch ev.Action {
	case "compacting", "say", "thinking", "progress", "subagent_start", "subagent_stop", "rollout",
		piMessageQueuedAction, piMessageTakenAction, piMessageDroppedAction:
		return ""
	case "compacted":
		return compactedText
	case compactFailedAction:
		return failedText
	case "starting":
		if ev.Fields["source"] == "compact" {
			return compactedText
		}
	}
	return endedText
}

// trackCompaction closes the agent pane's open compaction when the event calls for it.
// The closing entry is written before the event's own, so the feed reads in order.
func trackCompaction(ev *state.StateEvent, mutate func(*state.SessionState) bool) func(*state.SessionState) bool {
	outcome := compactionOutcome(ev)
	if outcome == "" {
		return mutate
	}
	return func(ss *state.SessionState) bool {
		closed := false
		if pane, ok := ss.Panes["agent"]; ok && endCompaction(ev, &pane, outcome) {
			ss.Panes["agent"] = pane
			ss.SeenAt = ev.Ts
			closed = true
		}
		return mutate(ss) || closed
	}
}

// compactingMutate opens a compaction on the agent pane at the event's time. It
// leaves the pane's State, activity and last event alone. A compaction event for a
// pane that does not exist, belongs to another harness or has stopped is dropped.
func compactingMutate(ev *state.StateEvent, agentName, reason string) func(*state.SessionState) bool {
	return func(ss *state.SessionState) bool {
		pane, ok := ss.Panes["agent"]
		if !ok || pane.State == "stopped" || (pane.Agent != "" && pane.Agent != agentName) {
			return false
		}
		// A start while one is open means the first never reported its end.
		endCompaction(ev, &pane, endedText)
		trigger := state.CompactTrigger(reason)
		pane.CompactingSince, pane.CompactingTrigger = ev.Ts, trigger
		addCompactEntry(ev, &pane, compactingText, trigger, 0)
		ss.Panes["agent"] = pane
		ss.SeenAt = ev.Ts
		return true
	}
}

// endCompaction clears the pane's overlay and writes the closing entry. It reports
// whether there was one to close. An event from before the compaction started (a
// hook that reached the lock late) leaves it open.
func endCompaction(ev *state.StateEvent, pane *state.PaneState, text string) bool {
	if pane.CompactingSince.IsZero() || ev.Ts.Before(pane.CompactingSince) {
		return false
	}
	var duration time.Duration
	if text == compactedText || text == failedText {
		duration = ev.Ts.Sub(pane.CompactingSince)
	}
	addCompactEntry(ev, pane, text, pane.CompactingTrigger, duration)
	pane.CompactingSince, pane.CompactingTrigger = time.Time{}, ""
	return true
}

// addCompactEntry appends a compact feed entry to the event: its text, the trigger
// as its reason and, when known, the compaction's duration in milliseconds.
func addCompactEntry(ev *state.StateEvent, pane *state.PaneState, text, trigger string, duration time.Duration) {
	appendChatEntry(ev, workerfeed.KindCompact, text, time.Time{})
	entries, _ := ev.Fields["chat_entries"].([]interface{})
	entry, _ := entries[len(entries)-1].(map[string]interface{})
	entry["chat_reason"] = trigger
	if duration > 0 {
		entry["chat_duration_ms"] = duration.Milliseconds()
	}
	pane.LastChatAt = ev.Ts
}

// handlePreCompact records the start of a Claude or Codex compaction. Both send the
// same payload (session_id, trigger "manual" or "auto"); a sub-agent's is ignored.
func handlePreCompact(r *HookRunner, sessionID string, opts hookOptions, stderr io.Writer) {
	var payload struct {
		AgentID string `json:"agent_id"`
		Trigger string `json:"trigger"`
	}
	if err := json.Unmarshal(opts.stdin, &payload); err != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: decode PreCompact: %v\n", opts.agent, err)
		return
	}
	if payload.AgentID != "" {
		return
	}
	ev := &state.StateEvent{Ts: r.Now().UTC(), Agent: opts.agent, Role: "agent", Action: opts.action, Kind: "PreCompact"}
	appendErr, updateErr := r.updateAndLog(opts.ctx, sessionID, ev, compactingMutate(ev, opts.agent, payload.Trigger))
	if appendErr != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: append PreCompact: %v\n", opts.agent, appendErr)
	}
	if updateErr != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: record PreCompact: %v\n", opts.agent, updateErr)
	}
}
