package cmd

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// ---------------------------------------------------------------------
// Codex
// ---------------------------------------------------------------------

// codexPayload mirrors the current Codex hook command input fields. The
// parser is tolerant for the same reason as Claude: Codex hook schemas are
// still moving, so missing fields should degrade the Activity snippet
// rather than break the state transition.
type codexPayload struct {
	AgentID              string                 `json:"agent_id"`
	AgentType            string                 `json:"agent_type"`
	ToolName             string                 `json:"tool_name"`
	ToolUseID            string                 `json:"tool_use_id"`
	ToolInput            map[string]interface{} `json:"tool_input"`
	ToolResponse         json.RawMessage        `json:"tool_response"`
	Prompt               string                 `json:"prompt"`
	Message              string                 `json:"message"`
	Permission           string                 `json:"permission"`
	Command              string                 `json:"command"`
	SessionID            string                 `json:"session_id"`
	TurnID               string                 `json:"turn_id"`
	Source               string                 `json:"source"`
	ThreadID             string                 `json:"thread_id"`
	ConversationID       string                 `json:"conversation_id"`
	TranscriptPath       string                 `json:"transcript_path"`
	AgentTranscriptPath  string                 `json:"agent_transcript_path"`
	LastAssistantMessage string                 `json:"last_assistant_message"`
}

var codexUUIDish = regexp.MustCompile(`[A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12}`)

func decodeCodex(data []byte) codexPayload {
	var p codexPayload
	if len(data) == 0 {
		return p
	}
	_ = json.Unmarshal(data, &p)
	return p
}

// ponytail: 1 MiB per hook; oversized rollout lines are skipped across hooks.
const codexRolloutReadLimit = 1 << 20
const maxCodexRolloutRetries = 3

type codexRolloutRead struct {
	previousPath     string
	previousOffset   int64
	previousSkipping bool
	path             string
	nextOffset       int64
	nextSkipping     bool
	commentary       []codexCommentaryEntry
}

type codexCommentaryEntry struct {
	text      string
	timestamp time.Time
}

func loadCodexRollout(r *HookRunner, sessionID, transcriptPath string) (codexRolloutRead, error) {
	rollout := codexRolloutRead{path: transcriptPath}
	if r.LoadState == nil {
		return rollout, nil
	}
	ss, err := r.LoadState(sessionID)
	if err != nil {
		return rollout, err
	}
	if ss != nil {
		pane := ss.Panes["agent"]
		rollout.previousPath = pane.CodexTranscriptPath
		rollout.previousOffset = pane.CodexTranscriptOffset
		rollout.previousSkipping = pane.CodexTranscriptSkippingLine
	}
	start := rollout.previousOffset
	skipping := rollout.previousSkipping
	if rollout.previousPath != transcriptPath {
		start = 0
		skipping = false
	}
	rollout.commentary, rollout.nextOffset, rollout.nextSkipping, err = readCodexCommentary(transcriptPath, start, skipping)
	return rollout, err
}

func readCodexCommentary(path string, offset int64, skipping bool) ([]codexCommentaryEntry, int64, bool, error) {
	data, nextOffset, nextSkipping, err := readNewLines(path, offset, skipping, codexRolloutReadLimit, false)
	var commentary []codexCommentaryEntry
	// A final answer usually ends the turn and reaches the feed through Stop.
	// When input is steered into the turn after it, no Stop fires for it, so
	// it is narration instead.
	// ponytail: a read that ends between the answer and the steered input
	// drops the answer; hooks rarely fire in that sub-second gap.
	var pendingFinal *codexCommentaryEntry
	for len(data) > 0 {
		end := bytes.IndexByte(data, '\n')
		var line []byte
		if end < 0 {
			line = data
			data = nil
		} else {
			line = data[:end]
			data = data[end+1:]
		}
		if !bytes.Contains(line, []byte("AgentMessage")) && !bytes.Contains(line, []byte("UserMessage")) &&
			!bytes.Contains(line, []byte("task_complete")) {
			continue
		}
		var event struct {
			Type      string `json:"type"`
			Timestamp string `json:"timestamp"`
			Payload   struct {
				Type          string `json:"type"`
				CompletedAtMS int64  `json:"completed_at_ms"`
				Item          struct {
					Type    string `json:"type"`
					Phase   string `json:"phase"`
					Text    string `json:"text"`
					Content []struct {
						Type string `json:"type"`
						Text string `json:"text"`
					} `json:"content"`
				} `json:"item"`
			} `json:"payload"`
		}
		if json.Unmarshal(line, &event) != nil || event.Type != "event_msg" {
			continue
		}
		if event.Payload.Type == "task_complete" {
			pendingFinal = nil
			continue
		}
		if event.Payload.Type != "item_completed" {
			continue
		}
		if event.Payload.Item.Type == "UserMessage" && pendingFinal != nil {
			commentary = append(commentary, *pendingFinal)
			pendingFinal = nil
			continue
		}
		phase := event.Payload.Item.Phase
		if event.Payload.Item.Type == "AgentMessage" && (phase == "commentary" || phase == "final_answer") {
			var text strings.Builder
			for _, part := range event.Payload.Item.Content {
				if strings.EqualFold(part.Type, "Text") {
					text.WriteString(part.Text)
				}
			}
			if text.Len() == 0 {
				text.WriteString(event.Payload.Item.Text)
			}
			if text.Len() > 0 {
				timestamp := time.Time{}
				if event.Payload.CompletedAtMS > 0 {
					timestamp = time.UnixMilli(event.Payload.CompletedAtMS).UTC()
				} else if parsed, err := time.Parse(time.RFC3339Nano, event.Timestamp); err == nil {
					timestamp = parsed
				}
				entry := codexCommentaryEntry{text: text.String(), timestamp: timestamp}
				if phase == "final_answer" {
					pendingFinal = &entry
				} else {
					commentary = append(commentary, entry)
				}
			}
		}
	}
	return commentary, nextOffset, nextSkipping, err
}

// commitCodexRollout moves the pane's rollout cursor past what was read and says
// its commentary.
func commitCodexRollout(ss *state.SessionState, pane state.PaneState, ev *state.StateEvent, rollout codexRolloutRead, now time.Time) {
	pane.CodexTranscriptPath = rollout.path
	pane.CodexTranscriptOffset = rollout.nextOffset
	pane.CodexTranscriptSkippingLine = rollout.nextSkipping
	for _, item := range rollout.commentary {
		addChatEntryAt(ev, &pane, "say", item.text, item.timestamp)
	}
	ss.SeenAt = now
	ss.Panes["agent"] = pane
}

func retryCodexRollout(ctx context.Context, r *HookRunner, sessionID, transcriptPath string, now time.Time, stderr io.Writer) bool {
	for attempt := 0; attempt < maxCodexRolloutRetries; attempt++ {
		rollout, err := loadCodexRollout(r, sessionID, transcriptPath)
		if err != nil {
			fmt.Fprintf(stderr, "questmaster hook codex: retry rollout read: %v\n", err)
			return false
		}
		if rollout.path == rollout.previousPath && rollout.nextOffset == rollout.previousOffset && rollout.nextSkipping == rollout.previousSkipping {
			return false
		}

		ev := state.StateEvent{Ts: now, Agent: "codex", Role: "agent", Action: "rollout"}
		conflict := false
		committed := false
		err = r.updateAndLog(ctx, sessionID, &ev, func(ss *state.SessionState) bool {
			pane, ok := ss.Panes["agent"]
			if !ok {
				pane = state.PaneState{Role: "agent", Agent: "codex"}
			}
			if pane.CodexTranscriptPath != rollout.previousPath || pane.CodexTranscriptOffset != rollout.previousOffset || pane.CodexTranscriptSkippingLine != rollout.previousSkipping {
				conflict = true
				return false
			}
			commitCodexRollout(ss, pane, &ev, rollout, now)
			committed = true
			return true
		})
		if err != nil {
			fmt.Fprintf(stderr, "questmaster hook codex: retry rollout update: %v\n", err)
			return false
		}
		if committed || !conflict {
			return false
		}
	}
	return true
}

func catchUpCodexRolloutUnderLock(ctx context.Context, r *HookRunner, sessionID, transcriptPath string, now time.Time, stderr io.Writer) {
	ev := state.StateEvent{Ts: now, Agent: "codex", Role: "agent", Action: "rollout"}
	var readErr error
	updateErr := r.updateAndLog(ctx, sessionID, &ev, func(ss *state.SessionState) bool {
		pane, ok := ss.Panes["agent"]
		if !ok {
			pane = state.PaneState{Role: "agent", Agent: "codex"}
		}
		offset := pane.CodexTranscriptOffset
		skipping := pane.CodexTranscriptSkippingLine
		if pane.CodexTranscriptPath != transcriptPath {
			offset = 0
			skipping = false
		}
		commentary, nextOffset, nextSkipping, err := readCodexCommentary(transcriptPath, offset, skipping)
		if err != nil {
			readErr = err
			return false
		}
		if pane.CodexTranscriptPath == transcriptPath && nextOffset == pane.CodexTranscriptOffset && nextSkipping == pane.CodexTranscriptSkippingLine {
			return false
		}
		commitCodexRollout(ss, pane, &ev, codexRolloutRead{path: transcriptPath, nextOffset: nextOffset, nextSkipping: nextSkipping, commentary: commentary}, now)
		return true
	})
	if readErr != nil {
		fmt.Fprintf(stderr, "questmaster hook codex: final rollout read: %v\n", readErr)
	}
	if updateErr != nil {
		fmt.Fprintf(stderr, "questmaster hook codex: final rollout update: %v\n", updateErr)
	}
}

func handleCodex(r *HookRunner, sessionID string, opts hookOptions, stderr io.Writer) {
	if opts.action == "compacting" {
		handlePreCompact(r, sessionID, opts, stderr)
		return
	}
	if opts.action == "compacted" {
		handlePostCompact(r, sessionID, opts, stderr)
		return
	}
	payload := decodeCodex(opts.stdin)
	isSubagent := payload.AgentID != ""
	threadID := codexResumeID(payload)
	now := r.Now().UTC()
	var rollout codexRolloutRead
	if payload.AgentID == "" && payload.TranscriptPath != "" &&
		(opts.action == "tool_start" || opts.action == "tool_end" || opts.action == "done") && r.LoadState != nil {
		var err error
		rollout, err = loadCodexRollout(r, sessionID, payload.TranscriptPath)
		if err != nil {
			fmt.Fprintf(stderr, "questmaster hook codex: load state for rollout: %v\n", err)
			rollout.path = ""
		}
	}

	ev := state.StateEvent{
		Ts:        now,
		Agent:     "codex",
		AgentID:   payload.AgentID,
		AgentType: payload.AgentType,
		Role:      "agent",
		Action:    opts.action,
	}
	if opts.action == "starting" && sessionStartIsCompaction(payload.Source) {
		// The SessionStart a compaction re-fires: it ends an open compaction as done.
		ev.Fields = map[string]interface{}{"source": "compact"}
	}

	var (
		setState     string
		setActivity  string
		setTool      string
		clearTool    bool
		lastKind     string
		finalMessage string
		call         toolCall // the tool call of a tool_start
		reason       string   // what a blocked agent waits on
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
		setState = "working"
		lastKind = "UserPromptSubmit"
	case "tool_start":
		setState = "working"
		call = codexToolCall(payload)
		setActivity = call.activity()
		setTool = payload.ToolName
		lastKind = "PreToolUse"
		if isCodexRequestUserInputTool(payload.ToolName) {
			setState = "blocked"
			call, reason = codexRequestUserInput(payload)
			setActivity = call.activity()
		}
	case "tool_end":
		setState = "working"
		clearTool = true
		lastKind = "PostToolUse"
	case "permission":
		setState = "blocked"
		var wait toolCall
		wait, reason = codexPermission(payload)
		setActivity = wait.activity()
		lastKind = "PermissionRequest"
	case "done":
		setState = "done"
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
	case "subagent_start":
		lastKind = "SubagentStart"
	case "subagent_stop":
		lastKind = "SubagentStop"
	default:
		fmt.Fprintf(stderr, "questmaster hook codex: unknown action %q\n", opts.action)
		return
	}
	setActivity = redactCredentials(setActivity)
	ev.State = setState
	ev.Activity = setActivity
	ev.Tool = setTool
	ev.Kind = lastKind

	// Read outside the state lock, like the rollout above.
	subagentName := ""
	if opts.action == "subagent_start" {
		subagentName = codexSubagentName(payload.TranscriptPath, payload.AgentID)
	}

	firstPrompt := false
	rolloutConflict := false
	// The native payload identifies the thread that fired the hook. Older
	// hook versions can report the same ID through the existing fallbacks.
	conversationID := payload.SessionID
	if conversationID == "" {
		conversationID = threadID
	}
	health := nativeConversationObservation(opts, payload.Source, conversationID, payload.AgentID, payload.TranscriptPath, now)
	commandKey := ""
	if payload.AgentID == "" && opts.action == "tool_start" {
		commandKey = toolCommandKey("codex", payload.ToolName, payload.ToolInput)
	}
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
			if opts.action == "starting" || opts.action == "working" || opts.action == "done" || opts.action == "interrupted" {
				return false
			}
			setState, setActivity, setTool, lastKind = "", "", "", ""
			clearTool = false
		}
		if opts.action == "interrupted" && endsPastTurn(payload.TurnID, pane.CodexTurnID, pane.CodexPastTurnID) {
			markOvertaken(&ev)
			return false
		}
		ss.SeenAt = now
		if !exists {
			pane = state.PaneState{Role: role, Agent: "codex"}
		}
		pane.SubagentWake = cloneSubagentWake(pane.SubagentWake)
		prev := struct {
			State, Activity, Tool, LastKind string
			LastEvent, WorkingSince         time.Time
			LastChatStatus, CodexTurnID     string
			CodexTranscriptPath             string
			CodexTranscriptOffset           int64
			CodexTranscriptSkippingLine     bool
			LastChatAt                      time.Time
		}{pane.State, pane.Activity, pane.Tool, pane.LastKind, pane.LastEvent, pane.WorkingSince, pane.LastChatStatus, pane.CodexTurnID, pane.CodexTranscriptPath, pane.CodexTranscriptOffset, pane.CodexTranscriptSkippingLine, pane.LastChatAt}
		prevSubagentWake := cloneSubagentWake(pane.SubagentWake)
		prevRunningTools := slices.Clone(pane.RunningTools)
		prevActiveSubagents := maps.Clone(pane.ActiveSubagents)
		prevNarration := pane.Narration
		if !isSubagent && !isOvertaken {
			if hasSubagentWake(pane) && setActivity == "" {
				pane.Activity = pane.SubagentWake.Activity
			}
			clearSubagentWake(&pane)
		}
		// An async question returns at once and leaves the question open, so the session keeps
		// waiting on the user through the tool's end and the Stop that ends the turn, until the
		// next prompt. A tool started after it shows that work, and its turn ends done.
		keepOpenQuestion := !isSubagent && !isOvertaken && prev.State == "blocked" &&
			strings.HasPrefix(pane.Activity, "Question: ") &&
			(opts.action == "tool_end" && (isCodexAsyncQuestionTool(payload.ToolName) || isCodexAsyncQuestionTool(pane.Tool)) ||
				// Only the async question is still blocked after its tool ended.
				opts.action == "done" && pane.LastKind == "PostToolUse")
		if keepOpenQuestion {
			setState, setActivity = "", ""
			ev.State, ev.Activity = prev.State, ""
		}
		clearStaleQuestionActivity := !isOvertaken && !keepOpenQuestion && opts.action == "tool_end" &&
			isCodexRequestUserInputTool(pane.Tool) && strings.HasPrefix(pane.Activity, "Question: ")
		if payload.AgentID == "" {
			if opts.action == "working" || opts.action == "done" || opts.action == "interrupted" {
				state.ClearRunningTools(&pane)
			}
			if opts.action == "working" {
				pane.CodexTurnID, pane.CodexPastTurnID = startTurn(payload.TurnID, pane.CodexTurnID, pane.CodexPastTurnID)
			}
			if opts.action == "interrupted" {
				// The next turn's own status entry must not be skipped as a repeat.
				pane.LastChatStatus = ""
			}
			if opts.action == "tool_start" {
				state.StartRunningTool(&pane, payload.ToolName, payload.ToolUseID, commandKey, now)
			}
			if opts.action == "tool_end" {
				if ended, duration, matched := state.EndRunningTool(&pane, payload.ToolName, payload.ToolUseID, now); matched {
					completed = &completedTool{tool: ended.Tool, command: ended.Command, duration: duration, waitedForInput: ended.WaitedForInput}
				}
			}
		}
		if rollout.path != "" {
			if pane.CodexTranscriptPath == rollout.previousPath && pane.CodexTranscriptOffset == rollout.previousOffset && pane.CodexTranscriptSkippingLine == rollout.previousSkipping {
				pane.CodexTranscriptPath = rollout.path
				pane.CodexTranscriptOffset = rollout.nextOffset
				pane.CodexTranscriptSkippingLine = rollout.nextSkipping
				for _, item := range rollout.commentary {
					addChatEntryAt(&ev, &pane, "say", item.text, item.timestamp)
				}
			} else {
				rolloutConflict = true
			}
		}

		// Only the first prompt (pane still "starting") is worth a manifest
		// title check; steady-state prompts never touch it.
		firstPrompt = opts.action == "working" && prev.State == "starting"
		setState = suppressSpuriousStartingRegression(setState, prev.State, prev.LastKind)
		restoreState, restoreActivity, restoreWake := "", "", false
		if isSubagent && opts.action == "subagent_stop" && !isOvertaken {
			restoreState, restoreActivity, restoreWake = finishSubagentWake(&pane, payload.AgentID)
		} else if isSubagent && setState == "working" &&
			(prev.State != "working" || hasSubagentWake(pane)) {
			rememberSubagentWake(&pane, payload.AgentID, prev.State, prev.Activity)
		}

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
		} else if clearStaleQuestionActivity {
			pane.Activity = ""
		}
		if setTool != "" {
			pane.Tool = setTool
		} else if clearTool && !(opts.action == "tool_end" && payload.AgentID == "") {
			pane.Tool = ""
		}
		if lastKind != "" {
			pane.LastKind = lastKind
		}
		if !isOvertaken {
			pane.LastEvent = now
			pane.Seq = now.UnixNano()
		}
		pane.Agent = "codex"
		pane.Role = role
		if opts.action == "tool_end" {
			addCodexSubagentTask(&ev, &pane, payload)
		}
		if opts.action == "subagent_start" || opts.action == "subagent_stop" {
			updateSubagentChat(&pane, &ev, opts.action, payload.AgentID, payload.AgentType, subagentName)
		}
		if payload.AgentID == "" {
			if opts.action == "done" && finalMessage != "" && (pane.State == "done" || keepOpenQuestion) {
				addChatEntry(&ev, &pane, "message", finalMessage)
			}
			if opts.action == "tool_start" && payload.ToolName != "" {
				if pane.State != prev.State {
					addVisibleStatus(&ev, &pane, pane.State, reason)
				}
				if !isSubagentSpawnTool("codex", payload.ToolName) {
					addActionEntry(&ev, &pane, payload.ToolName, call.detail(opts.cwd), time.Time{})
				}
			}
			if opts.action != "tool_start" && pane.State != prev.State {
				addVisibleStatus(&ev, &pane, pane.State, reason)
			}
		}
		if restoreWake {
			ev.State = pane.State
			ev.Activity = pane.Activity
			addVisibleStatus(&ev, &pane, pane.State, restoreActivity)
		}
		ss.Panes[role] = pane

		if pane.State == prev.State &&
			pane.Activity == prev.Activity &&
			pane.Tool == prev.Tool &&
			pane.LastKind == prev.LastKind &&
			pane.WorkingSince.Equal(prev.WorkingSince) &&
			pane.LastChatStatus == prev.LastChatStatus &&
			pane.CodexTurnID == prev.CodexTurnID &&
			pane.CodexTranscriptPath == prev.CodexTranscriptPath &&
			pane.CodexTranscriptOffset == prev.CodexTranscriptOffset &&
			pane.CodexTranscriptSkippingLine == prev.CodexTranscriptSkippingLine &&
			sameSubagentWake(prevSubagentWake, pane.SubagentWake) &&
			pane.LastChatAt.Equal(prev.LastChatAt) &&
			pane.Narration == prevNarration &&
			maps.Equal(pane.ActiveSubagents, prevActiveSubagents) &&
			slices.Equal(pane.RunningTools, prevRunningTools) {
			return false
		}
		return true
	}))
	if mutateErr != nil {
		fmt.Fprintf(stderr, "questmaster hook codex: update state: %v\n", mutateErr)
	}
	r.recordToolDuration(opts.ctx, "codex", completed, stderr)
	recordConversationEntry(opts.ctx, r, sessionID, convoEntry, convoOK, stderr)
	if !isSubagent {
		if endsConversation(opts.action, payload.Source) {
			clearQueuedConversation(opts.ctx, r, sessionID, stderr)
		}
		resolveCodexQueued(opts.ctx, r, sessionID, payload.TranscriptPath, stderr)
	}
	if rolloutConflict && mutateErr == nil && retryCodexRollout(opts.ctx, r, sessionID, payload.TranscriptPath, now, stderr) {
		if opts.action == "done" {
			catchUpCodexRolloutUnderLock(opts.ctx, r, sessionID, payload.TranscriptPath, now, stderr)
		} else {
			fmt.Fprintf(stderr, "questmaster hook codex: rollout offset changed during %d retries\n", maxCodexRolloutRetries)
		}
	}
	if firstPrompt {
		maybeDeriveTitle(opts.ctx, r, sessionID, payload.Prompt, stderr)
	}
	if threadID != "" && opts.action != "subagent_start" && opts.action != "subagent_stop" {
		captureResumeID(opts.ctx, r, stderr, sessionID, "codex_thread_id", "CODEX_THREAD_ID", threadID, "codex")
	}
}

func codexResumeID(p codexPayload) string {
	for _, candidate := range []string{
		os.Getenv("CODEX_THREAD_ID"),
		p.ThreadID,
		p.SessionID,
		p.ConversationID,
		codexResumeIDFromTranscriptPath(p.TranscriptPath),
		codexResumeIDFromTranscriptPath(p.AgentTranscriptPath),
	} {
		if id := cleanCodexResumeID(candidate); id != "" {
			return id
		}
	}
	return ""
}

func codexResumeIDFromTranscriptPath(transcriptPath string) string {
	transcriptPath = strings.TrimSpace(transcriptPath)
	if transcriptPath == "" {
		return ""
	}
	return codexUUIDish.FindString(filepath.Base(transcriptPath))
}

func cleanCodexResumeID(id string) string {
	return state.SanitizeResumeID(strings.TrimSpace(id))
}

// codexPermission is the wait a permission request starts, and its reason: "" when
// the payload names nothing to permit.
func codexPermission(p codexPayload) (toolCall, string) {
	text := strings.TrimSpace(p.Message)
	if text == "" {
		text = codexToolInputString(p.ToolInput, "command", "cmd")
	}
	if text == "" {
		text = strings.TrimSpace(p.Command)
	}
	if text == "" {
		text = strings.TrimSpace(p.Permission)
	}
	wait := toolCall{word: "Permission", arg: text}
	reason := wait.line("")
	if text == "" {
		wait.arg = "Permission required"
	}
	return wait, reason
}

// codexRequestUserInput is the wait a question starts, and its reason: "" when the
// payload has no question text.
func codexRequestUserInput(p codexPayload) (toolCall, string) {
	text := askUserQuestionText(p.ToolInput)
	if text == "" {
		// request_user_input_async names each question by its title.
		if qs, ok := p.ToolInput["questions"].([]interface{}); ok && len(qs) > 0 {
			if first, ok := qs[0].(map[string]interface{}); ok {
				text, _ = first["title"].(string)
			}
		}
	}
	if text == "" {
		text = strings.TrimSpace(p.Message)
	}
	if text == "" {
		text = strings.TrimSpace(p.Prompt)
	}
	wait := toolCall{word: "Question", arg: text}
	reason := wait.line("")
	if text == "" {
		wait.arg = "User input requested"
	}
	return wait, reason
}

// isCodexRequestUserInputTool reports a Codex tool that asks the user: request_user_input waits
// for the answer, and request_user_input_async returns at once and leaves the question open.
func isCodexRequestUserInputTool(name string) bool {
	name = strings.ToLower(strings.TrimSpace(name))
	return name == "request_user_input" || strings.HasSuffix(name, ".request_user_input") || isCodexAsyncQuestionTool(name)
}

func isCodexAsyncQuestionTool(name string) bool {
	name = strings.ToLower(strings.TrimSpace(name))
	return name == "request_user_input_async" || strings.HasSuffix(name, ".request_user_input_async")
}

func codexToolCall(p codexPayload) toolCall {
	name := p.ToolName
	in := p.ToolInput
	switch name {
	case "Edit", "Write", "MultiEdit", "NotebookEdit", "apply_patch":
		return toolCall{word: "Edit", arg: codexToolInputString(in, "file_path", "path"), path: true}
	case "Read":
		return toolCall{word: "Read", arg: codexToolInputString(in, "file_path", "path"), path: true}
	case "Bash", "Shell", "shell", "exec_command":
		return toolCall{word: "Bash", arg: codexToolInputString(in, "command", "cmd")}
	case "Task":
		return toolCall{word: "Agent", arg: codexToolInputString(in, "description", "prompt")}
	case "Grep", "Glob", "Search", "rg":
		return toolCall{word: "Search", arg: codexToolInputString(in, "pattern", "query")}
	default:
		return toolCall{text: name}
	}
}

func codexToolInputString(in map[string]interface{}, keys ...string) string {
	for _, k := range keys {
		if v, ok := in[k].(string); ok {
			return strings.TrimSpace(v)
		}
	}
	return ""
}
