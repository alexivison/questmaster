package cmd

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"os"
	"slices"
	"strings"
	"time"
	"unicode"

	"github.com/alexivison/questmaster/internal/conversation"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// ---------------------------------------------------------------------
// Claude
// ---------------------------------------------------------------------

// claudePayload mirrors the fields the Claude hook payload exposes. The
// shape is intentionally tolerant: every field is optional, unknown
// fields are ignored, and missing fields use zero values. Schema drift
// in upstream Claude should degrade snippets rather than break state updates.
type claudePayload struct {
	AgentID              string                 `json:"agent_id"`
	AgentType            string                 `json:"agent_type"`
	SessionID            string                 `json:"session_id"`
	Source               string                 `json:"source"`
	PromptID             string                 `json:"prompt_id"`
	ToolName             string                 `json:"tool_name"`
	ToolUseID            string                 `json:"tool_use_id"`
	ToolInput            map[string]interface{} `json:"tool_input"`
	Prompt               string                 `json:"prompt"`
	Message              string                 `json:"message"`
	Text                 string                 `json:"text"`
	TranscriptPath       string                 `json:"transcript_path"`
	Result               string                 `json:"result"`
	LastAssistantMessage string                 `json:"last_assistant_message"`
	MessageID            string                 `json:"message_id"`
	Index                int                    `json:"index"`
	Final                bool                   `json:"final"`
	Delta                string                 `json:"delta"`
	NotificationType     string                 `json:"notification_type"`
	Error                string                 `json:"error"`
	ErrorDetails         string                 `json:"error_details"`
	ToolResponse         json.RawMessage        `json:"tool_response"`
	// Nil when the payload has no list, empty when nothing is running or scheduled.
	BackgroundTasks []claudeBackgroundItem `json:"background_tasks"`
	SessionCrons    []claudeBackgroundItem `json:"session_crons"`
}

func decodeClaude(data []byte) claudePayload {
	var p claudePayload
	if len(data) == 0 {
		return p
	}
	// Errors are tolerated — a bad payload still produces a useful event
	// log line (action+timestamp) and the renderer falls back to
	// last-known state.
	_ = json.Unmarshal(data, &p)
	return p
}

func handleClaude(r *HookRunner, sessionID string, opts hookOptions, stderr io.Writer) {
	if opts.action == "compacting" {
		handlePreCompact(r, sessionID, opts, stderr)
		return
	}
	if opts.action == "compacted" {
		handlePostCompact(r, sessionID, opts, stderr)
		return
	}
	payload := decodeClaude(opts.stdin)
	now := r.Now().UTC()
	if (opts.action == "stopped" || opts.action == "interrupted") && r.switchingToTUI(sessionID, now) {
		return
	}
	if opts.action == "failed" && r.headless(sessionID) {
		return // the launcher records it (recordWorkerFailure)
	}
	isSubagent := payload.AgentID != ""
	if isSubagent && (opts.action == "interrupted" || opts.action == "failed") {
		return // only the main agent's turn moves the row
	}
	if !isSubagent {
		defer r.endClaudePrompts(opts.ctx, sessionID, opts.action, payload, stderr)()
	}

	ev := state.StateEvent{
		Ts:        now,
		Agent:     "claude",
		AgentID:   payload.AgentID,
		AgentType: payload.AgentType,
		Role:      "agent",
		Action:    opts.action,
	}
	if opts.action == "starting" && sessionStartIsCompaction(payload.Source) {
		// The SessionStart a compaction re-fires: it ends an open compaction as done.
		ev.Fields = map[string]interface{}{"source": "compact"}
	}

	// Compute the desired pane mutation. Subagent suppression is
	// Claude-specific because only Claude carries an agent_id discriminator.
	var (
		setState     string // empty → do not change State
		setActivity  string
		setTool      string
		clearTool    bool
		lastKind     string
		finalMessage string
		failure      string   // the error a failed turn ended with
		call         toolCall // the tool call of a tool_start
		reason       string   // what a blocked agent waits on
		// suppressStateForSubagent controls whether the subagent rule
		// applies to this action. tool_start / tool_end on a subagent
		// still update Activity (so the renderer can show what the
		// subagent is doing) but never flip the parent State.
		suppressStateForSubagent bool
		// clearStaleNotificationActivity flips on for PostToolUse so
		// the mutation closure can drop a stale "Notification: …"
		// snippet left over from a permission/approval prompt that
		// has now been resolved.
		clearStaleNotificationActivity bool
	)

	switch opts.action {
	case "starting":
		lastKind = "SessionStart"
		// A compaction keeps the pane's state and snippet.
		if !sessionStartIsCompaction(payload.Source) {
			setState = "starting"
			setActivity = "started"
		}
	case "working":
		// UserPromptSubmit marks the agent pane as working at turn start.
		setState = "working"
		if isTaskNotification(payload.Prompt) {
			setActivity = "Background agent resumed"
		}
		lastKind = "UserPromptSubmit"
		suppressStateForSubagent = true
	case "tool_start":
		setState = "working"
		call = claudeToolCall(payload)
		setActivity = call.activity()
		setTool = payload.ToolName
		lastKind = "PreToolUse"
		suppressStateForSubagent = true
		// AskUserQuestion is Claude's permission-gated prompt-the-user
		// tool. Mirror Pi's waiting_for_user rendering: flip to blocked
		// and surface the actual question text instead of the generic
		// "Agent: …" snippet. Falls back to setActivity from
		// claudeToolCall (i.e. "AskUserQuestion") if the payload shape
		// doesn't expose a question string.
		if payload.ToolName == "AskUserQuestion" {
			setState = "blocked"
			if q := askUserQuestionText(payload.ToolInput); q != "" {
				call = toolCall{word: "Question", arg: q}
				setActivity, reason = call.activity(), call.line("")
			}
		}
	case "tool_end":
		setState = "working"
		clearTool = true
		lastKind = "PostToolUse"
		suppressStateForSubagent = true
		// Activity stays as the most recent PreToolUse snippet, except
		// when a Notification overwrote it with "Notification: …".
		// Once the user resolves the permission prompt PostToolUse
		// fires; flag the closure to drop the stale notification line
		// so the pane doesn't keep advertising a prompt that is no
		// longer active.
		clearStaleNotificationActivity = true
	case "done":
		if !isSubagent {
			setState = "done"
		}
		// Prefer the payload-provided last assistant message — Claude's
		// Stop fires before the transcript file is fully flushed, so
		// reading the file races and frequently returns no assistant
		// record. Fall back to the transcript tail when the payload
		// field is absent.
		finalMessage = payload.LastAssistantMessage
		if finalMessage == "" {
			if tail, err := r.LoadTranscriptTail(payload.TranscriptPath); err == nil && len(tail) > 0 {
				finalMessage = saidText(tail)
			}
		}
		if finalMessage != "" {
			setActivity = truncatePromptLine(finalMessage)
		}
		lastKind = "Stop"
	case "interrupted":
		// The turn ended with no reply: what the agent said last is not one.
		setState = "idle"
		setActivity = interruptedActivity
		lastKind = "Interrupt"
	case "failed":
		failure = redactCredentials(claudeFailureText(payload))
		setState = "blocked"
		setActivity = truncatePromptLine("Error: " + failure)
		reason = toolCall{word: "Error", arg: failure}.line("")
		lastKind = "StopFailure"
	case "subagent_start":
		lastKind = "SubagentStart"
	case "subagent_stop":
		result := strings.TrimSpace(payload.LastAssistantMessage)
		if result == "" {
			result = strings.TrimSpace(payload.Result)
		}
		if result == "" {
			result = strings.TrimSpace(payload.Text)
		}
		if result != "" {
			ev.Fields = map[string]interface{}{"subagent_result": workerfeed.CapText(result)}
		}
		lastKind = "SubagentStop"
	case "blocked":
		msg := payload.Message
		if msg == "" {
			msg = payload.Text
		}
		lastKind = "Notification"
		// Claude fires Notification for permission and question dialogs AND
		// for plain news such as idle-waiting, which arrives after Stop and
		// would otherwise paint a finished pane red. News only updates
		// LastKind and leaves State and Activity alone.
		if notificationNeedsUser(payload.NotificationType, msg) {
			setState = "blocked"
			wait := toolCall{word: "Notification", arg: msg}
			setActivity, reason = wait.activity(), wait.line("")
		}
	case "stopped":
		setState = "stopped"
		lastKind = "SessionEnd"
	case "say":
	default:
		fmt.Fprintf(stderr, "questmaster hook claude: unknown action %q\n", opts.action)
		return
	}

	if isSubagent && opts.action == "done" {
		// Suppress both State and Activity for a subagent Stop — the
		// parent pane shouldn't show the subagent message as if the
		// parent just spoke. The SubagentStop event carries the actual
		// subagent snippet.
		setState = ""
		setActivity = ""
	}
	setActivity = redactCredentials(setActivity)
	ev.State = setState
	ev.Activity = setActivity
	ev.Tool = setTool
	ev.Kind = lastKind

	commandKey := ""
	if !isSubagent && opts.action == "tool_start" {
		commandKey = toolCommandKey("claude", payload.ToolName, payload.ToolInput)
	}
	firstPrompt := false
	health := nativeConversationObservation(opts, payload.Source, payload.SessionID, payload.AgentID, payload.TranscriptPath, now)
	suppressFinalMessage := false
	var completed *completedTool
	// The user's prompt is read before the state write, which marks a handoff launch's first turn as seen.
	var convoEntry state.ConversationEntry
	var convoOK bool
	if !isSubagent {
		switch opts.action {
		case "working":
			convoEntry, convoOK = userPromptEntry(r, sessionID, payload.Prompt, now, agentWorking(r, sessionID))
		case "done":
			convoEntry, convoOK = agentReplyEntry(r, sessionID, finalMessage, now)
		}
	}
	mutateErr := r.updateAndLog(opts.ctx, sessionID, &ev, health.with(func(ss *state.SessionState) bool {
		role := "agent"
		pane, exists := ss.Panes[role]
		isOvertaken := overtaken(now, pane.LastEvent)
		if isOvertaken {
			markOvertaken(&ev)
			switch opts.action {
			case "starting", "working", "done", "interrupted", "failed", "stopped":
				return false
			}
			setState, setActivity, setTool, lastKind = "", "", "", ""
			clearTool, clearStaleNotificationActivity = false, false
		}
		if (opts.action == "interrupted" || opts.action == "failed") &&
			endsPastTurn(payload.PromptID, pane.ClaudePromptID, pane.ClaudePastPromptID) {
			markOvertaken(&ev)
			return false
		}
		ss.SeenAt = now
		if !exists {
			pane = state.PaneState{Role: role, Agent: "claude"}
		}
		pane.SubagentWake = cloneSubagentWake(pane.SubagentWake)
		// Snapshot the renderer-visible fields before mutation so we can
		// skip writes when the dot/snippet output would be identical.
		prev := struct {
			State, Activity, Tool, LastKind string
			LastEvent, WorkingSince         time.Time
			LastChatStatus                  string
			LastChatAt                      time.Time
		}{pane.State, pane.Activity, pane.Tool, pane.LastKind, pane.LastEvent, pane.WorkingSince, pane.LastChatStatus, pane.LastChatAt}
		prevClaude := pane
		prevActiveSubagents := maps.Clone(pane.ActiveSubagents)
		prevRunningTools := slices.Clone(pane.RunningTools)
		prevNarration := pane.Narration
		prevSubagentWake := cloneSubagentWake(pane.SubagentWake)
		prevClaude.ClaudeDisplayChunks = maps.Clone(pane.ClaudeDisplayChunks)
		prevClaude.ClaudeOpenChatActions = slices.Clone(pane.ClaudeOpenChatActions)
		if !isSubagent && !isOvertaken {
			if hasSubagentWake(pane) && setActivity == "" {
				pane.Activity = pane.SubagentWake.Activity
			}
			clearSubagentWake(&pane)
		}
		if !isSubagent {
			if opts.action == "interrupted" {
				dismissForegroundSubagents(&pane, &ev)
			}
			switch opts.action {
			case "working", "done", "interrupted", "failed", "stopped":
				state.ClearRunningTools(&pane)
			}
			if opts.action == "tool_start" {
				state.StartRunningTool(&pane, payload.ToolName, payload.ToolUseID, commandKey, now)
			}
			if opts.action == "tool_end" {
				if ended, duration, matched := state.EndRunningTool(&pane, payload.ToolName, payload.ToolUseID, now); matched {
					completed = &completedTool{tool: ended.Tool, command: ended.Command, duration: duration, waitedForInput: ended.WaitedForInput}
				}
			}
			pruneClaudeOpenChatActions(&pane, now)
			if opts.action == "starting" || opts.action == "stopped" {
				clearActiveSubagents(&pane)
			}
			switch opts.action {
			case "working", "done", "interrupted", "failed", "stopped":
				pane.ClaudeOpenChatActions = nil
			case "tool_end":
				closeClaudeOpenChatAction(&pane, payload.ToolUseID)
			}
		}

		if !isOvertaken {
			trackClaudeBackground(&pane, opts.action, payload)
		}

		if opts.action == "say" {
			stoppedTurn := sameClaudeTurn(pane.ClaudeLastStopPromptID, payload.PromptID, pane.ClaudeLastStopTranscript, payload.TranscriptPath)
			if !isSubagent && !stoppedTurn &&
				(pane.ClaudePromptID == "" || pane.ClaudePromptID == payload.PromptID) {
				if pane.ClaudeDisplayMessageID != payload.MessageID || pane.ClaudeDisplayPromptID != payload.PromptID {
					clearClaudeDisplay(&pane)
					pane.ClaudeDisplayMessageID = payload.MessageID
					pane.ClaudeDisplayPromptID = payload.PromptID
					pane.ClaudeDisplayChunks = make(map[int]string)
				}
				if payload.MessageID != "" && payload.Index >= 0 && payload.Index < maxClaudeDisplayBatches {
					if !pane.ClaudeDisplayAbandoned {
						if pane.ClaudeDisplayChunks == nil {
							pane.ClaudeDisplayChunks = make(map[int]string)
						}
						if _, seen := pane.ClaudeDisplayChunks[payload.Index]; !seen {
							if pane.ClaudeDisplayEarliestBatchAt.IsZero() || now.Before(pane.ClaudeDisplayEarliestBatchAt) {
								pane.ClaudeDisplayEarliestBatchAt = now
							}
							if payload.Index == 0 {
								firstBatchAt := now
								pane.ClaudeDisplayFirstBatchAt = &firstBatchAt
							}
							delta := capClaudeDisplayDelta(pane.ClaudeDisplayChunks, payload.Index, payload.Delta)
							if len(pane.ClaudeDisplayChunks) >= maxClaudeDisplayChunks || claudeDisplayChunksRawSize(pane.ClaudeDisplayChunks)+len(delta) > maxClaudeDisplayBytes {
								abandonClaudeDisplay(&pane)
							} else {
								pane.ClaudeDisplayChunks[payload.Index] = delta
								if claudeDisplayChunksSize(pane.ClaudeDisplayChunks) > maxClaudeDisplayBytes {
									abandonClaudeDisplay(&pane)
								} else {
									capClaudeDisplayChunks(pane.ClaudeDisplayChunks)
								}
							}
						}
						if !pane.ClaudeDisplayAbandoned && payload.Final {
							pane.ClaudeDisplayFinal = true
							pane.ClaudeDisplayFinalIndex = payload.Index
						}
						if text, complete := claudeDisplayText(pane); complete {
							capped := workerfeed.CapText(text)
							if capped != "" {
								firstBatchAt := time.Time{}
								if pane.ClaudeDisplayFirstBatchAt != nil {
									firstBatchAt = *pane.ClaudeDisplayFirstBatchAt
								}
								chatAt := claudeSayChatTimestamp(&pane, payload.PromptID, firstBatchAt, pane.ClaudeDisplayEarliestBatchAt, now)
								addChatEntryAt(&ev, &pane, "say", text, chatAt)
								pane.ClaudeLastSayMessage = capped
								pane.ClaudeLastSayPromptID = payload.PromptID
								pane.ClaudeLastSayTranscript = payload.TranscriptPath
								clearClaudeDisplay(&pane)
							} else {
								clearClaudeDisplay(&pane)
							}
						}
					}
				}
			}
			ss.Panes[role] = pane
			return claudeDisplayStateChanged(prevClaude, pane) ||
				!sameSubagentWake(prevSubagentWake, pane.SubagentWake)
		}

		if !isSubagent {
			if opts.action == "done" {
				cappedFinal := workerfeed.CapText(finalMessage)
				suppressFinalMessage = cappedFinal != "" && pane.ClaudeLastSayMessage == cappedFinal &&
					sameClaudeTurn(pane.ClaudeLastSayPromptID, payload.PromptID, pane.ClaudeLastSayTranscript, payload.TranscriptPath)
				clearClaudeDisplay(&pane)
				pane.ClaudeLastSayMessage = ""
				pane.ClaudeLastSayPromptID = ""
				pane.ClaudeLastSayTranscript = ""
				pane.ClaudeLastStopPromptID = payload.PromptID
				pane.ClaudeLastStopTranscript = payload.TranscriptPath
			} else if opts.action == "interrupted" || opts.action == "failed" {
				// Text the turn was still showing arrives late, and is not a reply.
				clearClaudeDisplay(&pane)
				pane.ClaudeLastStopPromptID = payload.PromptID
				pane.ClaudeLastStopTranscript = payload.TranscriptPath
				// The next turn's own status entry must not be skipped as a repeat.
				pane.LastChatStatus = ""
			} else if opts.action == "tool_start" {
				// A background task can wake a stopped turn without a
				// UserPromptSubmit; its narration keeps the stopped prompt id.
				pane.ClaudeLastStopPromptID = ""
				pane.ClaudeLastStopTranscript = ""
			} else if opts.action == "working" {
				clearClaudeDisplay(&pane)
				pane.ClaudePromptID, pane.ClaudePastPromptID = startTurn(payload.PromptID, pane.ClaudePromptID, pane.ClaudePastPromptID)
				seedClaudeNarration(&pane, payload.TranscriptPath)
				pane.ClaudeLastSayMessage = ""
				pane.ClaudeLastSayPromptID = ""
				pane.ClaudeLastSayTranscript = ""
				pane.ClaudeLastStopPromptID = ""
				pane.ClaudeLastStopTranscript = ""
			}
		}

		// Subagent suppression: drop the State mutation while preserving
		// Activity/Tool/LastKind updates so the renderer still gets useful
		// snippets out of subagent tool calls. This only needs to happen
		// while the parent is already working — that's the redundant
		// "working" flicker this suppression exists to avoid. It must live
		// here rather than before the read-modify-write starts because it
		// needs prev.State, the pane's state immediately before this hook
		// event. Once the parent has gone idle/done, a sub-agent's real
		// activity must still be able to flip the border back to working.
		restoreState, restoreActivity, restoreWake := "", "", false
		if isSubagent && opts.action == "subagent_stop" && !isOvertaken {
			restoreState, restoreActivity, restoreWake = finishSubagentWake(&pane, payload.AgentID)
		} else if isSubagent && setState == "working" &&
			(prev.State != "working" || hasSubagentWake(pane)) {
			rememberSubagentWake(&pane, payload.AgentID, prev.State, prev.Activity)
		}

		if isSubagent && suppressStateForSubagent && prev.State == "working" {
			setState = ""
		}

		// The first UserPromptSubmit arrives while the pane is still in its
		// post-SessionStart "starting" state. That is the only turn worth a
		// manifest title check, so steady-state prompts never touch it.
		firstPrompt = opts.action == "working" && prev.State == "starting" && !isTaskNotification(payload.Prompt)

		// Notification fires after the AskUserQuestion PreToolUse with a
		// generic "Claude needs your permission to use AskUserQuestion"
		// message. The PreToolUse already painted "Question: …" — keep
		// it instead of clobbering with the less useful notification
		// snippet. State is already blocked, so suppressing the State
		// write is a no-op but kept for symmetry with the Activity
		// preservation.
		preserveAskUserQuestion := opts.action == "blocked" &&
			pane.Tool == "AskUserQuestion" &&
			strings.HasPrefix(pane.Activity, "Question: ")
		if preserveAskUserQuestion {
			setState = ""
			setActivity = ""
		}
		setState = suppressSpuriousStartingRegression(setState, prev.State, prev.LastKind)

		if restoreWake {
			pane.State = restoreState
		} else if setState != "" {
			pane.State = setState
		}
		if pane.State == "blocked" {
			state.MarkRunningToolsWaitedForInput(&pane)
		}
		normalizeHookWorkingSince(&pane, prev.State, now)
		if restoreWake {
			pane.Activity = restoreActivity
		} else if setActivity != "" {
			pane.Activity = setActivity
		}
		if setTool != "" {
			pane.Tool = setTool
		} else if clearTool && !(opts.action == "tool_end" && !isSubagent) {
			pane.Tool = ""
		}
		if clearStaleNotificationActivity && strings.HasPrefix(pane.Activity, "Notification: ") {
			pane.Activity = ""
		}
		if lastKind != "" {
			pane.LastKind = lastKind
		}
		if !isOvertaken {
			pane.LastEvent = now
			pane.Seq = now.UnixNano()
		}
		pane.Agent = "claude"
		pane.Role = role
		addClaudeSubagentTask(&ev, &pane, opts.action, payload)
		if opts.action == "subagent_start" || opts.action == "subagent_stop" {
			updateSubagentChat(&pane, &ev, opts.action, payload.AgentID, payload.AgentType, "")
		}
		if !isSubagent {
			if opts.action == "tool_start" || opts.action == "done" {
				addClaudeNarration(&ev, &pane, payload.TranscriptPath, stderr)
			}
			if opts.action == "done" && finalMessage != "" && pane.State == "done" {
				if suppressFinalMessage {
					// The turn's last say is its final reply, already the latest message.
					pane.LastMessageFinal = true
				} else {
					addChatEntry(&ev, &pane, "message", finalMessage)
				}
			}
			if opts.action == "failed" {
				addErrorEntry(&ev, &pane, failure, time.Time{})
			}
			if opts.action == "tool_start" && payload.ToolName != "" {
				if pane.State != prev.State {
					addVisibleStatus(&ev, &pane, pane.State, reason)
				}
				promptID := payload.PromptID
				if promptID == "" {
					promptID = pane.ClaudePromptID
				}
				addClaudeOpenChatAction(&pane, payload.ToolUseID, promptID, now)
				if !isSubagentSpawnTool("claude", payload.ToolName) {
					addActionEntry(&ev, &pane, payload.ToolName, call.detail(opts.cwd), time.Time{})
				}
			}
			if opts.action != "tool_start" && pane.State != prev.State {
				addVisibleStatus(&ev, &pane, pane.State, reason)
			}
		}
		if restoreWake {
			ev.State = pane.State
			// A restored block still waits on what the pane said before the sub-agent.
			addVisibleStatus(&ev, &pane, pane.State, restoreActivity)
		}
		ss.Panes[role] = pane

		// Compare the renderer fields here. The outer hook wrapper also
		// persists work activity for inactivity alerts.
		if pane.State == prev.State &&
			pane.Activity == prev.Activity &&
			pane.Tool == prev.Tool &&
			pane.LastKind == prev.LastKind &&
			pane.WorkingSince.Equal(prev.WorkingSince) &&
			pane.LastChatStatus == prev.LastChatStatus &&
			sameSubagentWake(prevSubagentWake, pane.SubagentWake) &&
			pane.LastChatAt.Equal(prev.LastChatAt) &&
			pane.Narration == prevNarration &&
			maps.Equal(pane.ActiveSubagents, prevActiveSubagents) &&
			slices.Equal(pane.RunningTools, prevRunningTools) &&
			slices.Equal(pane.BackgroundTasks, prevClaude.BackgroundTasks) &&
			slices.Equal(pane.SessionCrons, prevClaude.SessionCrons) &&
			!claudeDisplayStateChanged(prevClaude, pane) {
			return false
		}
		return true
	}))
	if mutateErr != nil {
		fmt.Fprintf(stderr, "questmaster hook claude: update state: %v\n", mutateErr)
	}
	r.recordToolDuration(opts.ctx, "claude", completed, stderr)
	recordConversationEntry(opts.ctx, r, sessionID, convoEntry, convoOK, stderr)
	if !isSubagent {
		if endsConversation(opts.action, payload.Source) {
			clearQueuedConversation(opts.ctx, r, sessionID, stderr)
		}
		resolveClaudeQueued(opts.ctx, r, sessionID, payload.TranscriptPath, stderr)
	}

	if firstPrompt {
		maybeDeriveTitle(opts.ctx, r, sessionID, payload.Prompt, stderr)
	}
	if opts.action == "stopped" {
		clearAdoptedAgentOnExit(opts.ctx, r, stderr, sessionID, "claude")
	} else if payload.SessionID != "" && opts.action != "subagent_start" && opts.action != "subagent_stop" {
		captureResumeID(opts.ctx, r, stderr, sessionID, "claude_session_id", "CLAUDE_SESSION_ID", payload.SessionID, "claude")
	}
}

const claudeChatActionBackdateWindow = 250 * time.Millisecond

func addClaudeOpenChatAction(pane *state.PaneState, toolUseID, promptID string, startedAt time.Time) {
	if toolUseID == "" {
		return
	}
	action := state.ClaudeOpenChatAction{ToolUseID: toolUseID, PromptID: promptID, StartedAt: startedAt}
	closeClaudeOpenChatAction(pane, toolUseID)
	pane.ClaudeOpenChatActions = append(pane.ClaudeOpenChatActions, action)
}

func closeClaudeOpenChatAction(pane *state.PaneState, toolUseID string) {
	if toolUseID == "" {
		return
	}
	for i := len(pane.ClaudeOpenChatActions) - 1; i >= 0; i-- {
		if pane.ClaudeOpenChatActions[i].ToolUseID == toolUseID {
			pane.ClaudeOpenChatActions = slices.Delete(pane.ClaudeOpenChatActions, i, i+1)
			return
		}
	}
}

func pruneClaudeOpenChatActions(pane *state.PaneState, now time.Time) {
	kept := pane.ClaudeOpenChatActions[:0]
	for _, action := range pane.ClaudeOpenChatActions {
		if !action.StartedAt.IsZero() && now.Sub(action.StartedAt) <= claudeChatActionBackdateWindow {
			kept = append(kept, action)
		}
	}
	pane.ClaudeOpenChatActions = kept
}

// ponytail: result narration before PostToolUse can still be backdated while its action remains open.
func claudeSayChatTimestamp(pane *state.PaneState, promptID string, firstBatchAt, earliestBatchAt, now time.Time) time.Time {
	var earliestOpenAction time.Time
	for _, action := range pane.ClaudeOpenChatActions {
		if action.PromptID != promptID || action.StartedAt.After(now) ||
			now.Sub(action.StartedAt) > claudeChatActionBackdateWindow || !earliestBatchAt.After(action.StartedAt) {
			continue
		}
		if earliestOpenAction.IsZero() || action.StartedAt.Before(earliestOpenAction) {
			earliestOpenAction = action.StartedAt
		}
	}
	if !earliestOpenAction.IsZero() {
		return earliestOpenAction.Add(-time.Millisecond)
	}
	return firstBatchAt
}

const (
	maxClaudeDisplayBatches = 4096
	// ponytail: cap display tracking at 1,501 batches; Stop still writes the final say.
	maxClaudeDisplayChunks = 1501
	maxClaudeDisplayBytes  = 24 * 1024
)

func claudeDisplayChunksSize(chunks map[int]string) int {
	encoded, _ := json.Marshal(chunks)
	return len(encoded)
}

func claudeDisplayChunksRawSize(chunks map[int]string) int {
	size := 0
	for _, chunk := range chunks {
		size += len(chunk)
	}
	return size
}

func capClaudeDisplayDelta(chunks map[int]string, index int, delta string) string {
	remaining := 1500
	leading := true
	for previous := 0; previous < index; previous++ {
		text, ok := chunks[previous]
		if !ok {
			leading = false
			break
		}
		if leading {
			text = strings.TrimLeftFunc(text, unicode.IsSpace)
			leading = text == ""
		}
		remaining -= len([]rune(text))
		if remaining <= 0 {
			return ""
		}
	}
	if leading {
		delta = strings.TrimLeftFunc(delta, unicode.IsSpace)
	}
	runes := []rune(delta)
	if len(runes) > remaining {
		return string(runes[:remaining])
	}
	return delta
}

func abandonClaudeDisplay(pane *state.PaneState) {
	pane.ClaudeDisplayChunks = nil
	pane.ClaudeDisplayFirstBatchAt = nil
	pane.ClaudeDisplayFinalIndex = 0
	pane.ClaudeDisplayFinal = false
	pane.ClaudeDisplayAbandoned = true
}

func capClaudeDisplayChunks(chunks map[int]string) {
	indexes := sortedClaudeDisplayIndexes(chunks)
	remaining := 1500
	leading := true
	for expected, index := range indexes {
		if index != expected {
			return
		}
		text := chunks[index]
		if leading {
			text = strings.TrimLeftFunc(text, unicode.IsSpace)
			chunks[index] = text
			leading = text == ""
		}
		runes := []rune(text)
		if len(runes) > remaining {
			chunks[index] = string(runes[:remaining])
			remaining = 0
			continue
		}
		remaining -= len(runes)
	}
}

func claudeDisplayText(pane state.PaneState) (string, bool) {
	if !pane.ClaudeDisplayFinal || pane.ClaudeDisplayFinalIndex < 0 || pane.ClaudeDisplayFinalIndex >= maxClaudeDisplayBatches {
		return "", false
	}
	indexes := sortedClaudeDisplayIndexes(pane.ClaudeDisplayChunks)
	if len(indexes) != pane.ClaudeDisplayFinalIndex+1 {
		return "", false
	}
	var text strings.Builder
	for expected, index := range indexes {
		if index != expected {
			return "", false
		}
		text.WriteString(pane.ClaudeDisplayChunks[index])
	}
	return text.String(), true
}

func sortedClaudeDisplayIndexes(chunks map[int]string) []int {
	indexes := make([]int, 0, len(chunks))
	for index := range chunks {
		indexes = append(indexes, index)
	}
	slices.Sort(indexes)
	return indexes
}

func sameClaudeTurn(aPromptID, bPromptID, aTranscript, bTranscript string) bool {
	if aPromptID != "" && bPromptID != "" {
		return aPromptID == bPromptID
	}
	return aTranscript != "" && aTranscript == bTranscript
}

func clearClaudeDisplay(pane *state.PaneState) {
	pane.ClaudeDisplayMessageID = ""
	pane.ClaudeDisplayPromptID = ""
	pane.ClaudeDisplayFirstBatchAt = nil
	pane.ClaudeDisplayEarliestBatchAt = time.Time{}
	pane.ClaudeDisplayChunks = nil
	pane.ClaudeDisplayFinalIndex = 0
	pane.ClaudeDisplayFinal = false
	pane.ClaudeDisplayAbandoned = false
}

func claudeDisplayStateChanged(before, after state.PaneState) bool {
	return before.ClaudePromptID != after.ClaudePromptID ||
		before.ClaudeDisplayMessageID != after.ClaudeDisplayMessageID ||
		before.ClaudeDisplayPromptID != after.ClaudeDisplayPromptID ||
		!sameClaudeDisplayTime(before.ClaudeDisplayFirstBatchAt, after.ClaudeDisplayFirstBatchAt) ||
		!before.ClaudeDisplayEarliestBatchAt.Equal(after.ClaudeDisplayEarliestBatchAt) ||
		!slices.Equal(before.ClaudeOpenChatActions, after.ClaudeOpenChatActions) ||
		!maps.Equal(before.ClaudeDisplayChunks, after.ClaudeDisplayChunks) ||
		before.ClaudeDisplayFinalIndex != after.ClaudeDisplayFinalIndex ||
		before.ClaudeDisplayFinal != after.ClaudeDisplayFinal ||
		before.ClaudeDisplayAbandoned != after.ClaudeDisplayAbandoned ||
		!before.LastChatAt.Equal(after.LastChatAt) ||
		before.Narration != after.Narration ||
		before.ClaudeLastSayMessage != after.ClaudeLastSayMessage ||
		before.ClaudeLastSayPromptID != after.ClaudeLastSayPromptID ||
		before.ClaudeLastSayTranscript != after.ClaudeLastSayTranscript ||
		before.ClaudeLastStopPromptID != after.ClaudeLastStopPromptID ||
		before.ClaudeLastStopTranscript != after.ClaudeLastStopTranscript ||
		before.ClaudeNarrationPath != after.ClaudeNarrationPath ||
		before.ClaudeNarrationOffset != after.ClaudeNarrationOffset ||
		before.ClaudeNarrationSkippingLine != after.ClaudeNarrationSkippingLine
}

func sameClaudeDisplayTime(a, b *time.Time) bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.Equal(*b)
}

func isTaskNotification(prompt string) bool {
	return conversation.IsTaskNotification(prompt)
}

func claudeToolCall(p claudePayload) toolCall {
	name := p.ToolName
	in := p.ToolInput
	get := func(k string) string {
		if v, ok := in[k].(string); ok {
			return v
		}
		return ""
	}
	switch name {
	case "Edit", "Write", "MultiEdit", "NotebookEdit":
		return toolCall{word: "Edit", arg: get("file_path"), path: true}
	case "Read":
		return toolCall{word: "Read", arg: get("file_path"), path: true}
	case "Bash":
		return toolCall{word: "Bash", arg: get("command")}
	case "Task":
		return toolCall{word: "Agent", arg: get("description")}
	case "Grep", "Glob":
		return toolCall{word: "Search", arg: get("pattern")}
	default:
		return toolCall{text: name}
	}
}

// isIdleWaitingNotification reports whether a Notification message is
// the idle-waiting variant ("Claude is waiting for your input") rather
// than a genuine permission/approval prompt. Claude fires both through
// the same hook, but only the latter should flip the pane to blocked.
// The idle-waiting variant typically arrives after Stop and means the
// agent finished its turn — keeping state=done is the correct
// rendering.
func isIdleWaitingNotification(msg string) bool {
	return strings.HasPrefix(strings.ToLower(strings.TrimSpace(msg)), "claude is waiting")
}

// loadTranscriptTail reads up to ~64 KiB from the end of the transcript
// file. Missing or unreadable transcripts must not fail the hook, so any
// error returns (nil, nil).
//
// 64 KiB (16× the original 4 KiB) is chosen empirically: Claude appends
// many post-message metadata records (attachment, queue-operation,
// system, last-prompt, custom-title, agent-name, permission-mode,
// pr-link, bridge-session, agent-color) AFTER the last assistant
// message. In observed transcripts up to ~1 MB, the trailing assistant
// message landed within ~32 KiB of EOF. 4 KiB undersized; 64 KiB covers
// the empirical worst case while staying small enough that the hot path
// remains well under the <20 ms latency budget.
func loadTranscriptTail(path string) ([]byte, error) {
	if path == "" {
		return nil, nil
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, nil
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, nil
	}
	const tailSize = 64 * 1024
	offset := info.Size() - tailSize
	if offset < 0 {
		offset = 0
	}
	if _, err := f.Seek(offset, io.SeekStart); err != nil {
		return nil, nil
	}
	data, err := io.ReadAll(io.LimitReader(f, tailSize))
	if err != nil {
		return nil, nil
	}
	return data, nil
}

// claudeNarration is one visible narration block read from a Claude transcript.
type claudeNarration struct {
	text      string
	timestamp time.Time
}

// claudeTranscriptReadLimit bounds one transcript read. A line longer than it is
// skipped whole, the way Codex rollout reads skip oversized lines.
const claudeTranscriptReadLimit = 1 << 20

// readClaudeNarration returns the visible narration written to a Claude
// transcript after offset, and the offset the next read resumes from. A replaced
// or truncated transcript resumes at its new end rather than replay lines that may
// already have been said.
func readClaudeNarration(path string, offset int64, skipping bool) ([]claudeNarration, int64, bool, error) {
	data, next, skipping, err := readNewLines(path, offset, skipping, claudeTranscriptReadLimit, true)
	var narrations []claudeNarration
	for _, line := range bytes.Split(data, []byte{'\n'}) {
		narrations = append(narrations, claudeNarrationsInLine(line)...)
	}
	return narrations, next, skipping, err
}

// claudeNarrationsInLine returns the visible narration blocks in one transcript
// line. Claude Code shows a thinking block that has text as plain text; a
// redacted one has empty text and stays hidden. Only assistant records count,
// because api-request-blob records repeat the same blocks.
func claudeNarrationsInLine(line []byte) []claudeNarration {
	if !bytes.Contains(line, []byte(`"thinking"`)) {
		return nil
	}
	var rec struct {
		Type      string `json:"type"`
		Timestamp string `json:"timestamp"`
		Message   struct {
			Content []struct {
				Type     string `json:"type"`
				Thinking string `json:"thinking"`
			} `json:"content"`
		} `json:"message"`
	}
	if err := json.Unmarshal(line, &rec); err != nil || rec.Type != "assistant" {
		return nil
	}
	timestamp, _ := time.Parse(time.RFC3339Nano, rec.Timestamp)
	var narrations []claudeNarration
	for _, block := range rec.Message.Content {
		text := strings.TrimSpace(block.Thinking)
		if block.Type == "thinking" && text != "" {
			narrations = append(narrations, claudeNarration{text: text, timestamp: timestamp})
		}
	}
	return narrations
}

// seedClaudeNarration starts the cursor at the transcript's current end, so a
// new prompt never says narration written before it.
func seedClaudeNarration(pane *state.PaneState, path string) {
	if path == "" {
		return
	}
	pane.ClaudeNarrationPath = path
	pane.ClaudeNarrationOffset = claudeTranscriptSize(path)
	pane.ClaudeNarrationSkippingLine = false
}

// claudeTranscriptSize is 0 for a transcript Claude has not written yet, so its
// first lines are read when they arrive.
func claudeTranscriptSize(path string) int64 {
	info, err := os.Stat(path)
	if err != nil {
		return 0
	}
	return info.Size()
}

// addClaudeNarration records the thinking written since the pane's cursor as
// thinking entries and moves the cursor past it. A cursor that belongs to another
// transcript restarts at that transcript's end.
func addClaudeNarration(ev *state.StateEvent, pane *state.PaneState, path string, stderr io.Writer) {
	if path == "" {
		return
	}
	if pane.ClaudeNarrationPath != path {
		seedClaudeNarration(pane, path)
		return
	}
	narrations, next, skipping, err := readClaudeNarration(path, pane.ClaudeNarrationOffset, pane.ClaudeNarrationSkippingLine)
	if err != nil {
		fmt.Fprintf(stderr, "questmaster hook claude: read narration: %v\n", err)
		return
	}
	for _, narration := range narrations {
		at := narration.timestamp
		if at.IsZero() {
			at = ev.Ts
		}
		line, lineAt := pane.Narration, pane.NarrationAt
		addChatEntryAt(ev, pane, workerfeed.KindThinking, narration.text, narration.timestamp)
		pane.NoteLatestThinking(redactCredentials(narration.text), at)
		if at.After(lineAt) {
			pane.NarrationAt = at
			continue
		}
		// A say that arrived after this block was written set the line. Keep
		// the thinking entry for the Worker Log; leave the plate on the newer line.
		pane.Narration, pane.NarrationAt = line, lineAt
	}
	pane.ClaudeNarrationOffset = next
	pane.ClaudeNarrationSkippingLine = skipping
}
