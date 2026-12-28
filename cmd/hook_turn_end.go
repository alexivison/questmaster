package cmd

import (
	"encoding/json"
	"maps"
	"slices"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// How a turn ends other than with a reply (an interrupt, an API error), and what may
// still run after it ended. Claude and Codex share the interrupt rules.

// interruptedActivity is the activity of a row whose turn the user stopped.
const interruptedActivity = state.InterruptedActivity

// startTurn returns the current and past turn IDs once a prompt of turn id arrived. A
// message sent into a running turn carries that turn's ID and changes neither.
func startTurn(id, current, past string) (newCurrent, newPast string) {
	if id != current {
		past = current
	}
	return id, past
}

// endsPastTurn reports whether an event that ends turn id came after a newer turn
// had begun. Only the turn before the current one is known to be past: a turn can
// also start without a prompt hook (a message queued behind the interrupted one), so
// an ID never seen is taken as the running turn.
func endsPastTurn(id, current, past string) bool {
	return id != "" && id == past && id != current
}

// headless reports that a launcher runs the session's agent and records its failed
// turns itself.
func (r *HookRunner) headless(sessionID string) bool {
	if r.Store == nil {
		return false
	}
	m, err := r.Store.Read(sessionID)
	return err == nil && m.AgentMode() == state.ModeHeadless
}

// claudeFailureText is the error a StopFailure reports: the text Claude showed, else
// what the payload has.
func claudeFailureText(p claudePayload) string {
	for _, text := range []string{p.LastAssistantMessage, p.ErrorDetails, p.Error} {
		if text = strings.TrimSpace(text); text != "" {
			return text
		}
	}
	return "Claude reported an error"
}

// addErrorEntry adds a failed turn's error to the feed. It is not something the agent
// said, so the last message stays.
func addErrorEntry(ev *state.StateEvent, pane *state.PaneState, text string, at time.Time) {
	lastMessage, lastMessageAt, lastMessageFinal := pane.LastMessage, pane.LastMessageAt, pane.LastMessageFinal
	addChatEntryAt(ev, pane, "message", "Error: "+text, at)
	pane.LastMessage, pane.LastMessageAt, pane.LastMessageFinal = lastMessage, lastMessageAt, lastMessageFinal
}

// notificationNeedsUser decides by Claude's notification_type whether the agent waits
// on the user. A type it does not know counts as a wait. A payload without one (an
// older Claude) is judged by its text.
func notificationNeedsUser(notificationType, msg string) bool {
	switch notificationType {
	case "":
		return !isIdleWaitingNotification(msg)
	case "idle_prompt", "auth_success", "elicitation_complete", "elicitation_response",
		"agent_completed", "quota_auto_resume_fired":
		return false
	default:
		return true
	}
}

// claudeBackgroundItem is one entry of a payload's background_tasks or session_crons.
type claudeBackgroundItem struct {
	ID string `json:"id"`
}

// trackClaudeBackground keeps the pane's background tasks and scheduled wakeups. The
// lists of a Stop or SubagentStop are the whole truth and replace what was recorded.
// A turn that is interrupted or fails reports no list, so what a tool call puts in the
// background is added as the call returns. A finished task wakes Claude for a turn,
// whose Stop clears it.
func trackClaudeBackground(pane *state.PaneState, action string, p claudePayload) {
	switch action {
	case "starting", "stopped":
		if !sessionStartIsCompaction(p.Source) {
			pane.BackgroundTasks, pane.SessionCrons = nil, nil
		}
	case "done", "subagent_stop":
		if p.BackgroundTasks != nil {
			ids := claudeBackgroundIDs(p.BackgroundTasks)
			if action == "subagent_stop" {
				// The sub-agent that is stopping is still in the list.
				ids = slices.DeleteFunc(ids, func(id string) bool { return id == p.AgentID })
			}
			pane.BackgroundTasks = ids
		}
		if p.SessionCrons != nil {
			pane.SessionCrons = claudeBackgroundIDs(p.SessionCrons)
		}
	case "tool_end":
		var started struct {
			BackgroundTaskID string `json:"backgroundTaskId"` // Bash
			TaskID           string `json:"taskId"`           // Monitor
			AgentID          string `json:"agentId"`          // Agent
			IsAsync          bool   `json:"isAsync"`
			ID               string `json:"id"` // CronCreate
		}
		if json.Unmarshal(p.ToolResponse, &started) != nil {
			return
		}
		switch p.ToolName {
		case "Bash":
			pane.BackgroundTasks = state.AddBackgroundID(pane.BackgroundTasks, started.BackgroundTaskID)
		case "Monitor":
			pane.BackgroundTasks = state.AddBackgroundID(pane.BackgroundTasks, started.TaskID)
		case "CronCreate":
			pane.SessionCrons = state.AddBackgroundID(pane.SessionCrons, started.ID)
		default:
			if started.IsAsync && isSubagentSpawnTool("claude", p.ToolName) {
				pane.BackgroundTasks = state.AddBackgroundID(pane.BackgroundTasks, started.AgentID)
			}
		}
	}
}

func claudeBackgroundIDs(items []claudeBackgroundItem) []string {
	var ids []string
	for _, item := range items {
		ids = state.AddBackgroundID(ids, item.ID)
	}
	return ids
}

// dismissForegroundSubagents forgets the sub-agents an interrupt ended with the turn,
// for which Claude fires no SubagentStop. Only a call that is still open waits on its
// sub-agent; one that went to the background runs on (its ID is a background task).
func dismissForegroundSubagents(pane *state.PaneState, ev *state.StateEvent) {
	waiting := slices.ContainsFunc(pane.RunningTools, func(tool state.RunningTool) bool {
		return isSubagentSpawnTool("claude", tool.Tool)
	})
	if !waiting {
		return
	}
	for _, id := range slices.Sorted(maps.Keys(pane.ActiveSubagents)) {
		if !slices.Contains(pane.BackgroundTasks, id) {
			updateSubagentChat(pane, ev, "subagent_stop", id, "", "")
		}
	}
}
