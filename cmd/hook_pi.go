package cmd

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"slices"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// ---------------------------------------------------------------------
// Pi
// ---------------------------------------------------------------------

type piPayload struct {
	ID               string        `json:"id"`
	SessionID        string        `json:"session_id"`
	PiSessionID      string        `json:"pi_session_id"`
	StartReason      string        `json:"start_reason"`
	CompactionReason string        `json:"compaction_reason"`
	TokensBefore     int64         `json:"tokens_before"`
	SessionFile      string        `json:"session_file"`
	Recent           []string      `json:"recent"`
	Snippet          string        `json:"snippet"`
	Progress         *string       `json:"progress"`
	Busy             bool          `json:"busy"`
	Prompt           string        `json:"prompt"`
	PromptText       string        `json:"prompt_text"`
	CardWaiting      bool          `json:"card_waiting"`
	StopReason       string        `json:"stopReason"`
	ErrorMessage     string        `json:"errorMessage"`
	OccurredAtMS     int64         `json:"occurred_at_ms"`
	Model            interface{}   `json:"model"`
	Thinking         interface{}   `json:"thinking"`
	Context          interface{}   `json:"context"`
	Turn             interface{}   `json:"turn"`
	Usage            interface{}   `json:"usage"`
	SubagentID       string        `json:"subagent_id"`
	AgentType        string        `json:"agent_type"`
	Description      string        `json:"description"` // a sub-agent's task, on its start
	ToolName         string        `json:"tool_name"`
	ToolCallID       string        `json:"tool_call_id"`
	Args             interface{}   `json:"args"`
	Tool             piToolPayload `json:"tool"`
	Message          interface{}   `json:"message"`
}

type piToolPayload struct {
	Name    string `json:"name"`
	Summary string `json:"summary"`
}

func decodePi(data []byte) (piPayload, error) {
	var p piPayload
	if len(data) == 0 {
		return p, nil
	}
	if err := json.Unmarshal(data, &p); err != nil {
		return piPayload{}, err
	}
	return p, nil
}

func handlePi(r *HookRunner, sessionID string, opts hookOptions, stderr io.Writer) {
	if opts.action == "batch" {
		var batch struct {
			Events []struct {
				Action  string          `json:"action"`
				Payload json.RawMessage `json:"payload"`
			} `json:"events"`
		}
		if err := json.Unmarshal(opts.stdin, &batch); err != nil {
			fmt.Fprintf(stderr, "questmaster hook %s: decode batch: %v\n", opts.agent, err)
			return
		}
		if len(batch.Events) > 32 {
			fmt.Fprintf(stderr, "questmaster hook %s: batch has %d events, maximum is 32\n", opts.agent, len(batch.Events))
			return
		}
		prepared := make([]preparedPiEvent, 0, len(batch.Events))
		for _, event := range batch.Events {
			batchOpts := opts
			batchOpts.action = event.Action
			batchOpts.stdin = event.Payload
			item, ok := preparePiLike(r, sessionID, batchOpts, stderr, opts.agent)
			if !ok {
				return
			}
			prepared = append(prepared, item)
		}
		applyPiBatch(opts.ctx, r, sessionID, prepared, stderr, opts.agent)
		return
	}
	handlePiLike(r, sessionID, opts, stderr, opts.agent)
}

type preparedPiEvent struct {
	event           *state.StateEvent
	mutate          func(*state.SessionState) bool
	after           func()
	recordCompleted func()
}

func applyPiBatch(ctx context.Context, r *HookRunner, sessionID string, prepared []preparedPiEvent, stderr io.Writer, agentName string) {
	events := make([]*state.StateEvent, len(prepared))
	for i := range prepared {
		events[i] = prepared[i].event
	}
	err := r.updateAndLogEvents(ctx, sessionID, events, func(ss *state.SessionState) bool {
		changed := false
		for i := range prepared {
			if trackCompaction(prepared[i].event, trackWorkerAttention(prepared[i].event, prepared[i].mutate))(ss) {
				changed = true
			}
		}
		return changed
	})
	if err != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: update batch: %v\n", agentName, err)
		return
	}
	for i := range prepared {
		if prepared[i].after != nil {
			prepared[i].after()
		}
		if prepared[i].recordCompleted != nil {
			prepared[i].recordCompleted()
		}
	}
}

// handlePiLike processes a Pi-style activity event for the named agent. The
// tolerant payload parser is shared so other Pi-style harnesses can reuse it.
func handlePiLike(r *HookRunner, sessionID string, opts hookOptions, stderr io.Writer, agentName string) {
	prepared, ok := preparePiLike(r, sessionID, opts, stderr, agentName)
	if !ok {
		return
	}
	updateErr := r.updateAndLog(opts.ctx, sessionID, prepared.event, prepared.mutate)
	if updateErr != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: update state: %v\n", agentName, updateErr)
	}
	if prepared.after != nil {
		prepared.after()
	}
	if prepared.recordCompleted != nil {
		prepared.recordCompleted()
	}
}

const piOccurredAtWindow = 5 * time.Minute

// piRunEnded reports whether a Pi action closes an agent run. agent_settled is the
// idle signal, sent once Pi will not run again on its own.
func piRunEnded(action string) bool {
	return action == "agent_settled"
}

func preparePiLike(r *HookRunner, sessionID string, opts hookOptions, stderr io.Writer, agentName string) (preparedPiEvent, bool) {
	payload, err := decodePi(opts.stdin)
	if err != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: decode payload: %v\n", agentName, err)
		return preparedPiEvent{}, false
	}
	now := r.Now().UTC()
	if opts.action == "session_shutdown" && r.switchingToTUI(sessionID, now) {
		return preparedPiEvent{
			event:  &state.StateEvent{Ts: now, Agent: agentName, Role: "agent", Action: opts.action},
			mutate: func(*state.SessionState) bool { return false },
		}, true
	}
	if opts.action == "progress" {
		return preparedPiEvent{
			event: &state.StateEvent{Ts: now, Agent: agentName, Role: "agent", Action: opts.action},
			mutate: func(ss *state.SessionState) bool {
				pane := ss.Panes["agent"]
				if payload.Progress == nil || pane.Agent != agentName || pane.State != "working" || overtaken(now, pane.LastEvent) {
					return false
				}
				label := state.CapNarration(redactCredentials(*payload.Progress))
				if label == pane.PiProgress {
					return false
				}
				pane.PiProgress = label
				ss.Panes["agent"] = pane
				return true
			},
		}, true
	}
	occurredAt := now
	if payload.OccurredAtMS > 0 {
		candidate := time.UnixMilli(payload.OccurredAtMS).UTC()
		if delta := candidate.Sub(now); delta >= -piOccurredAtWindow && delta <= piOccurredAtWindow {
			occurredAt = candidate
		}
	}
	if opts.action == "thinking" {
		// One completed thinking block: its feed entry, and the plate and chat time a
		// Claude thinking block sets. Pi sends thinking in batches, so a batch is one
		// state write.
		text := piAssistantMessageText(payload)
		event := &state.StateEvent{Ts: now, Agent: agentName, Role: "agent", Action: opts.action}
		appendThinkingEntry(event, text, occurredAt)
		return preparedPiEvent{event: event, mutate: func(ss *state.SessionState) bool {
			if strings.TrimSpace(text) == "" {
				return false
			}
			state.NoteThinking(ss, redactCredentials(text), now, occurredAt)
			return true
		}}, true
	}
	if opts.action == piMessageQueuedAction || opts.action == piMessageTakenAction || opts.action == piMessageDroppedAction {
		return preparePiMessageReceipt(r, sessionID, opts, payload, now, occurredAt, stderr, agentName), true
	}
	piSessionID := strings.TrimSpace(payload.PiSessionID)
	if opts.action == "compacting" {
		event := &state.StateEvent{Ts: now, Agent: agentName, Role: "agent", Action: opts.action, Kind: "session_before_compact"}
		return preparedPiEvent{event: event, mutate: compactingMutate(event, agentName, payload.CompactionReason)}, true
	}
	if opts.action == compactFailedAction {
		// The compaction failed or was cancelled; trackCompaction closes the overlay.
		return preparedPiEvent{
			event:  &state.StateEvent{Ts: now, Agent: agentName, Role: "agent", Action: opts.action, Kind: "session_compact_failed"},
			mutate: func(*state.SessionState) bool { return false },
		}, true
	}
	if opts.action == "compacted" {
		health := healthObservation{
			agent: agentName, conversation: piSessionID, launchID: opts.launchID, at: occurredAt, compacted: true,
			automatic:    payload.CompactionReason == "threshold" || payload.CompactionReason == "overflow",
			tokensBefore: max(payload.TokensBefore, 0),
		}
		return preparedPiEvent{
			event:  &state.StateEvent{Ts: now, Agent: agentName, Role: "agent", Action: opts.action, Kind: "session_compact"},
			mutate: health.apply,
		}, true
	}
	lastKind := opts.action

	var (
		setState    string
		setActivity string
		setTool     string
		clearTool   bool
		call        toolCall // the tool call of a tool_execution_start
		reason      string   // what a blocked agent waits on
	)

	switch opts.action {
	case "session_start":
		setState = "starting"
		setActivity = "started"
	case "before_agent_start":
		setState = "starting"
		if strings.TrimSpace(payload.Prompt) == "" {
			setActivity = "started"
		}
	case "agent_start":
		setState = "working"
		lastKind = "agent_start"
	case "say":
		setState = "working"
		setActivity = truncatePromptLine(piAssistantMessageText(payload))
		lastKind = "say"
	case "tool_execution_start":
		setState = "working"
		setTool = piToolName(payload)
		call = piToolCall(payload)
		setActivity = call.activity()
	case "subagent_start":
		lastKind = "SubagentStart"
	case "subagent_stop":
		lastKind = "SubagentStop"
	case "tool_execution_end":
		setState = "working"
		clearTool = true
	case "turn_end":
		clearTool = true
	case "waiting_for_user":
		setState = "blocked"
		setTool = piToolName(payload)
		wait := toolCall{word: "Question", arg: piQuestionText(payload)}
		setActivity, reason = wait.activity(), wait.line("")
		lastKind = "waiting_for_user"
	case "agent_settled":
		setState = "done"
		clearTool = true
		if piAgentEndAborted(payload) {
			// Stopped, not replied to: the row an interrupt leaves (turn-end.md).
			setState, setActivity = "idle", interruptedActivity
		} else {
			if errorMessage := piAgentEndError(payload); errorMessage != "" {
				setState = "blocked"
				setActivity = truncatePromptLine("Error: " + errorMessage)
				reason = toolCall{word: "Error", arg: errorMessage}.line("")
			} else if text := piAssistantMessageText(payload); text != "" {
				activity := strings.TrimSpace(payload.Snippet)
				if activity == "" || !strings.Contains(text, activity) {
					activity = text
				}
				setActivity = truncatePromptLine(activity)
			}
		}
	case "ui_prompt_end":
		// A dialog ends the wait for the user. Whether the agent is working again
		// depends on whether a run is still open when the dialog closes.
		setState = "done"
		if payload.Busy {
			setState = "working"
		}
	case "session_shutdown":
		setState = "stopped"
		clearTool = true
	default:
		fmt.Fprintf(stderr, "questmaster hook %s: unknown action %q\n", agentName, opts.action)
		return preparedPiEvent{}, false
	}
	setActivity = redactCredentials(setActivity)
	var after func()
	if opts.action == "session_start" || opts.action == "before_agent_start" {
		after = func() { maybeDeriveTitle(opts.ctx, r, sessionID, payload.Prompt, stderr) }
	}
	if opts.action == "session_shutdown" {
		after = func() { clearAdoptedAgentOnExit(opts.ctx, r, stderr, sessionID, agentName) }
	}
	if (opts.action == "session_start" && payload.StartReason != "reload") || opts.action == "session_shutdown" {
		// The conversation ended: nothing queued in it is waited for.
		previous := after
		after = func() {
			if previous != nil {
				previous()
			}
			clearQueuedConversation(opts.ctx, r, sessionID, stderr)
		}
	}
	// The conversation: the user's prompt when a run starts, the final reply when it ends. The
	// prompt is read here, before the batch's state write marks a handoff launch's first turn as seen.
	var convoEntry state.ConversationEntry
	var convoOK bool
	switch {
	case opts.action == "before_agent_start":
		prompt := payload.PromptText
		if strings.TrimSpace(prompt) == "" {
			prompt = payload.Prompt // an extension that predates prompt_text
		}
		// A card already reported as queued is in the conversation: this run is its take.
		if !payload.CardWaiting {
			convoEntry, convoOK = userPromptEntry(r, sessionID, prompt, occurredAt, false)
		}
	case piRunEnded(opts.action) && !piAgentEndAborted(payload) && piAgentEndError(payload) == "":
		convoEntry, convoOK = agentReplyEntry(r, sessionID, piAssistantMessageText(payload), occurredAt)
	}
	if convoOK {
		previous := after
		after = func() {
			if previous != nil {
				previous()
			}
			recordConversationEntry(opts.ctx, r, sessionID, convoEntry, true, stderr)
		}
	}
	var completed *completedTool

	recent, hasRecent := piRecentForAction(opts.action, payload)
	sessionFile := strings.TrimSpace(payload.SessionFile)
	commandKey := ""
	if opts.action == "tool_execution_start" {
		commandKey = toolCommandKey(agentName, piToolName(payload), payload.Args)
	}

	ev := &state.StateEvent{
		Ts:       now,
		Agent:    agentName,
		Role:     "agent",
		Action:   opts.action,
		State:    setState,
		Activity: setActivity,
		Tool:     setTool,
		Kind:     lastKind,
	}
	if sessionFile != "" || piSessionID != "" || hasRecent || payload.Model != nil || payload.Thinking != nil || payload.Context != nil || payload.Turn != nil || payload.Usage != nil {
		fields := make(map[string]interface{}, 8)
		if sessionFile != "" {
			fields["session_file"] = sessionFile
		}
		if piSessionID != "" {
			fields["pi_session_id"] = piSessionID
		}
		if hasRecent {
			fields["recent_count"] = len(recent)
		}
		for key, value := range map[string]interface{}{
			"model": payload.Model, "thinking": payload.Thinking, "context": payload.Context,
			"turn": payload.Turn, "usage": payload.Usage,
		} {
			if value != nil {
				fields[key] = value
			}
		}
		ev.Fields = fields
	}
	turnBoundary := opts.action == "session_start" || opts.action == "before_agent_start" || opts.action == "agent_start" ||
		opts.action == "turn_end" || piRunEnded(opts.action) || opts.action == "session_shutdown"
	if piRunEnded(opts.action) && piAgentEndAborted(payload) {
		if ev.Fields == nil {
			ev.Fields = map[string]interface{}{}
		}
		ev.Fields["aborted"] = true
	}
	mutate := func(ss *state.SessionState) bool {
		role := "agent"
		pane, exists := ss.Panes[role]
		isOvertaken := overtaken(now, pane.LastEvent)
		if isOvertaken {
			markOvertaken(ev)
			if turnBoundary {
				return false
			}
			setState, setActivity, setTool = "", "", ""
			clearTool = false
		}
		ss.SeenAt = now
		if !exists {
			pane = state.PaneState{Role: role, Agent: agentName}
		}
		prev := struct {
			State, Activity, Tool, LastKind string
			LastEvent, WorkingSince         time.Time
			Recent                          []string
			SessionFile, PiSessionID        string
			LastChatStatus                  string
			LastChatAt                      time.Time
		}{pane.State, pane.Activity, pane.Tool, pane.LastKind, pane.LastEvent, pane.WorkingSince, pane.Recent, pane.SessionFile, pane.PiSessionID, pane.LastChatStatus, pane.LastChatAt}
		prevRunningTools := slices.Clone(pane.RunningTools)
		prevActiveSubagents := maps.Clone(pane.ActiveSubagents)
		prevNarration := pane.Narration
		prevProgress := pane.PiProgress
		if turnBoundary {
			state.ClearRunningTools(&pane)
		}
		if opts.action == "tool_execution_start" {
			state.StartRunningTool(&pane, piToolName(payload), payload.ToolCallID, commandKey, occurredAt)
		}
		if opts.action == "tool_execution_end" {
			if ended, duration, matched := state.EndRunningTool(&pane, piToolName(payload), payload.ToolCallID, occurredAt); matched {
				completed = &completedTool{tool: ended.Tool, command: ended.Command, duration: duration, waitedForInput: ended.WaitedForInput}
			}
		}

		preserveBlockedQuestion := opts.action == "tool_execution_start" && pane.State == "blocked" && pane.LastKind == "waiting_for_user"
		clearStaleQuestionActivity := !isOvertaken && (opts.action == "tool_execution_end" || opts.action == "ui_prompt_end") && pane.LastKind == "waiting_for_user" && strings.HasPrefix(pane.Activity, "Question: ")
		if preserveBlockedQuestion {
			setState = ""
			setActivity = ""
			setTool = ""
			clearTool = false
			lastKind = pane.LastKind
		}

		if setState != "" {
			pane.State = setState
		}
		if !isOvertaken && (turnBoundary || pane.State != "working" || (setActivity != "" && opts.action != "tool_execution_start")) {
			pane.PiProgress = ""
		}
		if pane.State == "blocked" {
			state.MarkRunningToolsWaitedForInput(&pane)
		}
		normalizeHookWorkingSince(&pane, prev.State, now)
		if setActivity != "" {
			pane.Activity = setActivity
		} else if clearStaleQuestionActivity {
			pane.Activity = ""
		}
		if setTool != "" {
			pane.Tool = setTool
		} else if clearTool && opts.action != "tool_execution_end" {
			pane.Tool = ""
		}
		if hasRecent {
			pane.Recent = recent
		}
		if sessionFile != "" {
			pane.SessionFile = sessionFile
		}
		if piSessionID != "" {
			pane.PiSessionID = piSessionID
		}
		if !isOvertaken {
			pane.LastKind = lastKind
			pane.LastEvent = now
			pane.Seq = now.UnixNano()
		}
		pane.Agent = agentName
		pane.Role = role
		if opts.action == "subagent_start" || opts.action == "subagent_stop" {
			updateSubagentChat(&pane, ev, opts.action, payload.SubagentID, payload.AgentType, payload.Description)
		}
		if opts.action == "tool_execution_start" {
			if !preserveBlockedQuestion && pane.State != prev.State {
				addVisibleStatusAt(ev, &pane, pane.State, reason, occurredAt)
			}
			if !isSubagentSpawnTool(agentName, piToolName(payload)) {
				addActionEntry(ev, &pane, piToolName(payload), call.detail(opts.cwd), occurredAt)
			}
		}
		if opts.action == "say" {
			addChatEntryAt(ev, &pane, "say", piAssistantMessageText(payload), occurredAt)
		}
		if piRunEnded(opts.action) {
			if !piAgentEndAborted(payload) {
				if errorMessage := piAgentEndError(payload); errorMessage != "" {
					addErrorEntry(ev, &pane, errorMessage, occurredAt)
				} else if text := piAssistantMessageText(payload); text != "" && pane.State == "done" {
					addChatEntryAt(ev, &pane, "message", text, occurredAt)
				}
			}
		}
		if !preserveBlockedQuestion && opts.action != "tool_execution_start" && pane.State != prev.State {
			addVisibleStatusAt(ev, &pane, pane.State, reason, occurredAt)
		}
		ss.Panes[role] = pane

		if pane.State == prev.State &&
			pane.Activity == prev.Activity &&
			pane.Tool == prev.Tool &&
			pane.LastKind == prev.LastKind &&
			pane.WorkingSince.Equal(prev.WorkingSince) &&
			slices.Equal(pane.Recent, prev.Recent) &&
			pane.SessionFile == prev.SessionFile &&
			pane.PiSessionID == prev.PiSessionID &&
			pane.LastChatStatus == prev.LastChatStatus &&
			pane.LastChatAt.Equal(prev.LastChatAt) &&
			pane.Narration == prevNarration &&
			pane.PiProgress == prevProgress &&
			maps.Equal(pane.ActiveSubagents, prevActiveSubagents) &&
			slices.Equal(pane.RunningTools, prevRunningTools) {
			return false
		}
		return true
	}
	started := opts.action == "session_start" && payload.StartReason != "reload"
	sampleUsage := opts.action == "session_start" || opts.action == "turn_end" || piRunEnded(opts.action)
	if sampleUsage || opts.action == "agent_start" {
		health := healthObservation{
			agent: agentName, conversation: piSessionID, launchID: opts.launchID, at: occurredAt,
			started: started, sampleUsage: sampleUsage, usage: piContextUsage(payload.Context, occurredAt),
		}
		mutate = health.with(mutate)
	}
	return preparedPiEvent{
		event: ev, mutate: mutate, after: after,
		recordCompleted: func() { r.recordToolDuration(opts.ctx, agentName, completed, stderr) },
	}, true
}

func piRecentForAction(action string, payload piPayload) ([]string, bool) {
	if payload.Recent != nil {
		return cleanPiRecent(payload.Recent), true
	}
	if piRunEnded(action) {
		if text := piAssistantMessageText(payload); text != "" {
			return cleanPiRecent(strings.Split(text, "\n")), true
		}
	}
	return nil, false
}

func piQuestionText(p piPayload) string {
	for _, text := range []string{p.Prompt, p.Tool.Summary, p.Snippet} {
		if strings.TrimSpace(text) != "" {
			return text
		}
	}
	return ""
}

func piToolName(p piPayload) string {
	for _, name := range []string{p.ToolName, p.Tool.Name} {
		if clean := strings.TrimSpace(name); clean != "" {
			return clean
		}
	}
	return ""
}

func piToolCall(p piPayload) toolCall {
	name := piToolName(p)
	args := p.Args
	summary := strings.TrimSpace(p.Tool.Summary)
	fallbackSummary := func() string {
		if summary == "" {
			return ""
		}
		return truncatePromptLine(summary)
	}
	fallbackArg := func(keys ...string) string {
		if value := piToolArgString(args, keys...); value != "" {
			return value
		}
		return piSummaryDetail(summary)
	}

	if name == "" {
		if snippet := piArgsSnippet(args); snippet != "" {
			return toolCall{text: snippet}
		}
		return toolCall{text: fallbackSummary()}
	}

	var call toolCall
	switch piToolKind(name) {
	case "edit":
		call = toolCall{word: "Edit", arg: fallbackArg("file_path", "path", "filePath"), path: true}
	case "read":
		call = toolCall{word: "Read", arg: fallbackArg("file_path", "path", "filePath"), path: true}
	case "bash":
		call = toolCall{word: "Bash", arg: fallbackArg("command", "cmd")}
	case "agent":
		call = toolCall{word: "Agent", arg: fallbackArg("description", "prompt")}
	case "search":
		call = toolCall{word: "Search", arg: fallbackArg("pattern", "query", "path")}
	default:
		return toolCall{text: name}
	}
	if call.arg == "" {
		if summary := fallbackSummary(); summary != "" {
			return toolCall{text: summary}
		}
	}
	return call
}

func piToolKind(name string) string {
	switch strings.ToLower(strings.TrimSpace(name)) {
	case "edit", "write", "multiedit", "multi_edit", "notebookedit", "notebook_edit", "apply_patch":
		return "edit"
	case "read", "read_file":
		return "read"
	case "bash", "shell", "sh":
		return "bash"
	case "task", "agent":
		return "agent"
	case "grep", "glob", "search", "rg", "ripgrep", "find":
		return "search"
	default:
		return ""
	}
}

func piToolArgString(value interface{}, keys ...string) string {
	switch v := value.(type) {
	case nil:
		return ""
	case string:
		clean := strings.TrimSpace(v)
		if clean == "" {
			return ""
		}
		var parsed map[string]interface{}
		if err := json.Unmarshal([]byte(clean), &parsed); err == nil {
			return piToolArgString(parsed, keys...)
		}
		return clean
	case map[string]interface{}:
		for _, key := range keys {
			if s, ok := v[key].(string); ok && strings.TrimSpace(s) != "" {
				return strings.TrimSpace(s)
			}
		}
	case map[string]string:
		for _, key := range keys {
			if s := strings.TrimSpace(v[key]); s != "" {
				return s
			}
		}
	}
	return ""
}

func piSummaryDetail(summary string) string {
	summary = strings.TrimSpace(summary)
	if summary == "" {
		return ""
	}
	if i := strings.Index(summary, ":"); i >= 0 {
		return strings.TrimSpace(summary[i+1:])
	}
	return ""
}

func piArgsSnippet(value interface{}) string {
	switch v := value.(type) {
	case nil:
		return ""
	case string:
		return truncatePromptLine(v)
	case map[string]interface{}:
		for _, key := range []string{"command", "cmd", "path", "file_path", "pattern", "query", "description", "prompt", "text"} {
			if s, ok := v[key].(string); ok && strings.TrimSpace(s) != "" {
				return truncatePromptLine(s)
			}
		}
		data, err := json.Marshal(v)
		if err != nil {
			return ""
		}
		return truncatePromptLine(string(data))
	default:
		data, err := json.Marshal(v)
		if err != nil {
			return fmt.Sprint(v)
		}
		return truncatePromptLine(string(data))
	}
}

func piAssistantMessageText(p piPayload) string {
	message, _ := p.Message.(map[string]interface{})
	if role, _ := message["role"].(string); role != "assistant" {
		return ""
	}
	text, _ := message["content"].(string)
	return text
}

func piAgentEndError(p piPayload) string {
	if piAgentEndAborted(p) {
		return ""
	}
	if errorMessage := strings.TrimSpace(p.ErrorMessage); errorMessage != "" {
		return errorMessage
	}
	if strings.EqualFold(strings.TrimSpace(p.StopReason), "error") {
		return "Pi reported an error"
	}
	return ""
}

func piAgentEndAborted(p piPayload) bool {
	return strings.EqualFold(strings.TrimSpace(p.StopReason), "aborted")
}

func cleanPiRecent(lines []string) []string {
	const limit = 40
	clean := make([]string, 0, len(lines))
	for _, line := range lines {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		clean = append(clean, redactCredentials(line))
	}
	if len(clean) > limit {
		clean = clean[len(clean)-limit:]
	}
	return clean
}
