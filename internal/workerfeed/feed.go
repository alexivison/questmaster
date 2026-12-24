//go:build linux || darwin

// Package workerfeed reads and renders the shared worker chat feed.
package workerfeed

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// KindThinking is a completed thinking or reasoning block: a Claude thinking
// block, a Pi thinking block or a Codex reasoning summary. It is recorded in the
// session's own thinking.jsonl with its own byte cap (state.ThinkingLogMaxSize),
// never in state.jsonl, so a worker that thinks a lot cannot take bytes from the
// first-load tail or the on-disk history of the entries around it. ReadSince and
// ReadSinceWithVisibleWorkers do not read that file; ReadSinceWithThinking, which
// the app opts into, and ReadHistory (so qm worker log and qm session read) do, and merge by
// time. A thinking block also makes the pane's latest line and moves its chat
// timestamp, as a Claude thinking block does, in the same state write, so the app
// pulls the feed when it lands. The caller redacts credentials first: the block is
// stored as given.
const KindThinking = state.ChatKindThinking

// KindMode is the chat_kind of a worker's switch between headless and TUI mode.
// Its text is the new mode (state.ModeTUI or state.ModeHeadless) and its reason,
// when there is one, is one of the Reason constants.
const KindMode = "mode"

// KindGuard is the chat_kind of a tool call the worker guard blocked (see
// RecordGuardBlockAt). Its text is the command, its reason the rule that blocked it and
// its grant the ID that approves it.
const KindGuard = "guard"

// KindCompact is the chat_kind of a context compaction. Each compaction writes two
// entries: one when it starts (text "compacting") and one when it ends ("compacted"
// when the harness said it finished, "failed" when Pi said it failed or was
// cancelled, "ended" when a later event showed it was over and nothing said how it
// went: Claude and Codex have no failure hook). Reason is the trigger, "manual" or
// "auto"; DurationMS, on "compacted" and "failed", is how long it ran.
const KindCompact = "compact"

// KindTask is the chat_kind of a sub-agent's task learned apart from its summon
// (see cmd/hook_subagent_task.go). Its text is the task and its subagent_id the
// summon it belongs to. It draws no line of its own.
const KindTask = "task"

// Why a worker changed mode.
const (
	// ReasonJump is a switch to the TUI: qm worker tui, the tui mutation or the app.
	ReasonJump = "jump"
	// ReasonManual is a switch back to headless that somebody asked for.
	ReasonManual = "manual"
	// ReasonIdle is a switch back to headless the daemon made after the TUI was
	// left idle.
	ReasonIdle = "idle"
)

const (
	maxTextChars            = 1500
	InitialTailBytes        = 256 * 1024
	maxIncrementalRead      = 256 * 1024
	historyChunkBytes       = 64 * 1024
	maxIncrementalLineBytes = 64 * 1024
	maxHistoryLineSize      = 2 * 1024 * 1024
	// InitialEntryLimit caps a worker's raw first read and the visible Worker Log budget.
	InitialEntryLimit = 400
	// Hidden workers use the store's smaller history budget in the native Worker Log feed.
	InitialHiddenEntryLimit = 150
	DefaultLimit            = 50
	MaxLimit                = 200
)

type Entry struct {
	Timestamp   time.Time `json:"timestamp"`
	WorkerID    string    `json:"worker_id"`
	WorkerTitle string    `json:"worker_title,omitempty"`
	Kind        string    `json:"kind"`
	Text        string    `json:"text"`
	// Summary is what an action entry's call was doing, "Word: detail": the entry's
	// own detail, else the activity of the event that recorded it. On a summon entry
	// it is the sub-agent's task, when the start event said it. Other kinds leave it
	// empty.
	Summary string `json:"summary,omitempty"`
	// SubagentID ties a summon, its dismiss and its task entry together.
	SubagentID string `json:"subagent_id,omitempty"`
	// Reason says what a blocked status entry waits on, why a mode entry's switch
	// happened (ReasonJump, ReasonManual or ReasonIdle), which rule blocked a guard
	// entry or what started a compaction. Other kinds leave it empty.
	Reason string `json:"reason,omitempty"`
	// DurationMS is how long a compact entry's compaction ran, in milliseconds. Only a
	// "compacted" or "failed" entry has it.
	DurationMS int64 `json:"duration_ms,omitempty"`
	// Grant is the ID that approves a guard entry's blocked call. It is empty when the
	// grant file could not be written.
	Grant    string `json:"grant,omitempty"`
	position entryPosition
}

type Cursor struct {
	Offset int64  `json:"offset"`
	FileID string `json:"file_id"`
}

type Response struct {
	Entries []Entry           `json:"entries"`
	Cursors map[string]Cursor `json:"cursors"`
	// ThinkingCursors is the position in each worker's thinking.jsonl. It is set
	// only by ReadSinceWithThinking, and the caller sends it back with the next read.
	ThinkingCursors map[string]Cursor `json:"thinking_cursors,omitempty"`
	// HasMore says a worker has more to read: in state.jsonl or, when thinking is
	// read, in thinking.jsonl.
	HasMore map[string]bool   `json:"has_more"`
	Errors  map[string]string `json:"errors,omitempty"`
}

type HistoryPage struct {
	MasterID   string            `json:"master_id"`
	WorkerID   string            `json:"worker_id,omitempty"`
	Entries    []Entry           `json:"entries"`
	NextBefore string            `json:"next_before,omitempty"`
	Errors     map[string]string `json:"errors,omitempty"`
}

type worker struct {
	id    string
	title string
}

type entryPosition struct {
	timestamp time.Time
	workerID  string
	fileID    string
	offset    int64
	index     int
}

// CapText keeps the first three paragraphs and at most 1500 Unicode characters.
func CapText(text string) string {
	text = strings.ReplaceAll(text, "\r\n", "\n")
	text = strings.ReplaceAll(text, "\r", "\n")
	paragraphs := make([]string, 0, 3)
	var lines []string
	flush := func() {
		if len(lines) > 0 {
			paragraphs = append(paragraphs, strings.Join(lines, "\n"))
			lines = nil
		}
	}
	for _, line := range strings.Split(strings.TrimSpace(text), "\n") {
		if strings.TrimSpace(line) == "" {
			flush()
			if len(paragraphs) == 3 {
				break
			}
			continue
		}
		lines = append(lines, line)
	}
	if len(paragraphs) < 3 {
		flush()
	}
	text = strings.Join(paragraphs, "\n\n")
	runes := []rune(text)
	if len(runes) > maxTextChars {
		return string(runes[:maxTextChars])
	}
	return text
}

// RecordChatEntryAt appends a feed entry and advances the agent pane's chat timestamp.
// A master-to-worker instruction or a worker report also advances the pane's exchange.
func RecordChatEntryAt(root, sessionID, kind, text string, at time.Time) error {
	isExchange := kind == "instructions" || kind == "report"
	return recordChatEntryAt(root, sessionID, kind, text, at, isExchange)
}

// RecordSpawnPromptAt appends a spawn prompt as an instructions entry without
// advancing the exchange: the prompt is the worker's first turn, not a master message.
func RecordSpawnPromptAt(root, sessionID, text string, at time.Time) error {
	return recordChatEntryAt(root, sessionID, "instructions", text, at, false)
}

// RecordBlockedAt appends a blocked status entry for a block no hook reports, with
// what the session waits on.
func RecordBlockedAt(root, sessionID, reason string, at time.Time) error {
	return recordEntryAt(root, sessionID, "status", "blocked", CapText(RedactCredentials(reason)), at, false)
}

// RecordModeEntryAt appends a mode entry: the worker switched to mode (state.ModeTUI
// or state.ModeHeadless) for reason (ReasonJump, ReasonManual or ReasonIdle, or
// empty). It advances the pane's chat timestamp as every entry does.
func RecordModeEntryAt(root, sessionID, mode, reason string, at time.Time) error {
	if mode != state.ModeTUI && mode != state.ModeHeadless {
		return fmt.Errorf("invalid worker mode %q", mode)
	}
	switch reason {
	case "", ReasonJump, ReasonManual, ReasonIdle:
	default:
		return fmt.Errorf("invalid mode switch reason %q", reason)
	}
	return recordEntryAt(root, sessionID, KindMode, mode, reason, at, false)
}

// RecordGuardBlockAt records a tool call the worker guard blocked as one state write:
// the event (the guard_block audit fields, in event) and the Worker Log entry that
// shows it. The entry's text is the command as guardCommandText cuts it, its reason the
// rule and its grant the grant ID. Like every entry it advances the pane's chat time, so
// the app pulls it. A grant of "" is a block whose grant file could not be written.
func RecordGuardBlockAt(root, sessionID string, event state.StateEvent, command, rule, grant string) error {
	entry := map[string]interface{}{"chat_kind": KindGuard, "chat_text": guardCommandText(command), "chat_reason": rule}
	if grant != "" {
		entry["chat_grant"] = grant
	}
	if event.Fields == nil {
		event.Fields = make(map[string]interface{}, 1)
	}
	event.Fields["chat_entries"] = []interface{}{entry}
	return state.UpdateAndLogAt(root, sessionID, &event, func(ss *state.SessionState) bool {
		noteChat(ss, KindGuard, event.Ts, false)
		return true
	})
}

// guardCommandChars caps the command a guard entry shows.
const guardCommandChars = 200

// guardCommandText is the blocked command as the feed shows it: credentials redacted,
// then its first line cut to guardCommandChars characters. An ellipsis marks a cut or a
// line that goes on.
func guardCommandText(command string) string {
	text := RedactCredentials(strings.TrimSpace(command))
	line, _, more := strings.Cut(text, "\n")
	runes := []rune(strings.TrimRight(line, "\r"))
	if len(runes) > guardCommandChars {
		return string(runes[:guardCommandChars]) + "…"
	}
	if more {
		return string(runes) + "…"
	}
	return string(runes)
}

func recordChatEntryAt(root, sessionID, kind, text string, at time.Time, isExchange bool) error {
	return recordEntryAt(root, sessionID, kind, text, "", at, isExchange)
}

func recordEntryAt(root, sessionID, kind, text, reason string, at time.Time, isExchange bool) error {
	if !validChatKind(kind) {
		return fmt.Errorf("invalid chat kind %q", kind)
	}
	chatText := CapText(text)
	entry := map[string]interface{}{"chat_kind": kind, "chat_text": chatText}
	if reason != "" {
		entry["chat_reason"] = reason
	}
	event := &state.StateEvent{
		Ts:     at,
		Action: kind,
		Fields: map[string]interface{}{
			"chat_entries": []interface{}{entry},
		},
	}
	return state.UpdateAndLogAt(root, sessionID, event, func(ss *state.SessionState) bool {
		if chatText == "" {
			return false
		}
		if kind == KindThinking {
			// A thinking block is no exchange, but it is the pane's latest line and moves
			// its chat time, as a Claude thinking block does: one state write per block.
			state.NoteThinking(ss, text, event.Ts, event.Ts)
			return true
		}
		noteChat(ss, kind, event.Ts, isExchange)
		return true
	})
}

// noteChat moves the agent pane's chat time to at, and its exchange when the entry is one.
func noteChat(ss *state.SessionState, kind string, at time.Time, isExchange bool) {
	pane, ok := ss.Panes["agent"]
	if !ok {
		pane = state.PaneState{Role: "agent"}
	}
	pane.LastChatAt = at
	if isExchange {
		pane.LastExchangeKind = kind
		pane.LastExchangeAt = at
	}
	ss.Panes["agent"] = pane
	ss.SeenAt = at
}

// ReadSince returns the raw bounded feed for the workers listed by a master's manifest.
func ReadSince(root, masterID string, cursors map[string]Cursor) (Response, error) {
	return readSince(root, masterID, cursors, nil, false, nil)
}

// ReadSinceWithVisibleWorkers opts into the native Worker's Log initial-history filtering and
// separate visible and hidden budgets. A nil worker list means all workers are visible; an empty
// list means all workers are hidden. Incremental entries retain ReadSince's raw behavior.
func ReadSinceWithVisibleWorkers(root, masterID string, cursors map[string]Cursor, visibleWorkerIDs []string) (Response, error) {
	return readSince(root, masterID, cursors, visibleWorkerSet(visibleWorkerIDs), true, nil)
}

// ReadSinceWithThinking is ReadSinceWithVisibleWorkers that also reads each worker's
// thinking.jsonl. Its position is kept apart in thinkingCursors (Response.ThinkingCursors
// comes back to send again), so a caller that never asks for thinking keeps its cursors
// exactly as they were. The thinking entries join the first-load budgets with the rest, and
// each file is read as state.jsonl is: a bounded tail the first time, then at most
// maxIncrementalRead bytes a call. A thinking log that cannot be read adds an error for the
// worker and leaves that cursor where it was, and the worker's other entries are still returned.
func ReadSinceWithThinking(root, masterID string, cursors, thinkingCursors map[string]Cursor, visibleWorkerIDs []string) (Response, error) {
	if thinkingCursors == nil {
		thinkingCursors = map[string]Cursor{}
	}
	return readSince(root, masterID, cursors, visibleWorkerSet(visibleWorkerIDs), true, thinkingCursors)
}

func visibleWorkerSet(visibleWorkerIDs []string) map[string]struct{} {
	if visibleWorkerIDs == nil {
		return nil
	}
	visible := make(map[string]struct{}, len(visibleWorkerIDs))
	for _, workerID := range visibleWorkerIDs {
		visible[workerID] = struct{}{}
	}
	return visible
}

// readSince reads every worker's state.jsonl from its cursor, and its thinking.jsonl from its
// thinking cursor when thinkingCursors is not nil (which also means nativeInitial).
func readSince(root, masterID string, cursors map[string]Cursor, visibleWorkers map[string]struct{}, nativeInitial bool, thinkingCursors map[string]Cursor) (Response, error) {
	workers, err := workersForMaster(root, masterID, "")
	if err != nil {
		return Response{}, err
	}
	result := Response{Entries: []Entry{}, Cursors: make(map[string]Cursor, len(workers)), HasMore: make(map[string]bool, len(workers))}
	withThinking := thinkingCursors != nil
	if withThinking {
		result.ThinkingCursors = make(map[string]Cursor, len(workers))
	}
	addError := func(workerID, message string) {
		if result.Errors == nil {
			result.Errors = make(map[string]string)
		}
		result.Errors[workerID] = message
	}
	var rawInitialEntries, visibleInitialEntries, hiddenInitialEntries []Entry
	for _, worker := range workers {
		result.HasMore[worker.id] = false
		entries, cursor, hasMore, err := readWorkerSince(state.SessionStateLogPath(root, worker.id), worker, cursors[worker.id])
		if err != nil {
			result.Cursors[worker.id] = cursors[worker.id]
			if withThinking {
				result.ThinkingCursors[worker.id] = thinkingCursors[worker.id]
			}
			addError(worker.id, err.Error())
			continue
		}
		// Before any window or limit counts them, so they cannot crowd out what the app shows.
		entries = withoutThinking(entries)
		// What a stream with no cursor yet reads is a first load and counts against the budget
		// below; the rest is new since the last read and is returned whole.
		var firstLoad []Entry
		initialRead := cursors[worker.id].FileID == ""
		if initialRead {
			firstLoad = entries
		} else {
			result.Entries = append(result.Entries, entries...)
		}
		if withThinking {
			thinkingEntries, thinkingCursor, thinkingMore, err := readWorkerSince(state.SessionThinkingLogPath(root, worker.id), worker, thinkingCursors[worker.id])
			if err != nil {
				thinkingCursor = thinkingCursors[worker.id]
				addError(worker.id, "thinking: "+err.Error())
			} else {
				thinkingEntries = onlyThinking(thinkingEntries)
				if thinkingCursors[worker.id].FileID == "" {
					firstLoad = append(firstLoad, thinkingEntries...)
					initialRead = initialRead || len(thinkingEntries) > 0
				} else {
					result.Entries = append(result.Entries, thinkingEntries...)
				}
				hasMore = hasMore || thinkingMore
			}
			result.ThinkingCursors[worker.id] = thinkingCursor
		}
		if initialRead {
			if nativeInitial {
				firstLoad = storeRecordableEntries(firstLoad)
				limit := InitialEntryLimit
				candidates := &visibleInitialEntries
				if visibleWorkers != nil {
					if _, visible := visibleWorkers[worker.id]; !visible {
						limit = InitialHiddenEntryLimit
						candidates = &hiddenInitialEntries
					}
				}
				*candidates = newestEntries(append(*candidates, newestEntries(firstLoad, limit)...), limit)
			} else {
				if len(firstLoad) > InitialEntryLimit {
					firstLoad = firstLoad[len(firstLoad)-InitialEntryLimit:]
				}
				rawInitialEntries = append(rawInitialEntries, firstLoad...)
			}
		}
		result.Cursors[worker.id] = cursor
		result.HasMore[worker.id] = hasMore
	}
	if nativeInitial {
		result.Entries = append(result.Entries, visibleInitialEntries...)
		result.Entries = append(result.Entries, hiddenInitialEntries...)
	} else {
		sortEntries(rawInitialEntries)
		result.Entries = append(result.Entries, rawInitialEntries...)
	}
	sortEntries(result.Entries)
	return result, nil
}

// withoutThinking drops the thinking entries, reusing entries' storage.
func withoutThinking(entries []Entry) []Entry {
	kept := entries[:0]
	for _, entry := range entries {
		if entry.Kind != KindThinking {
			kept = append(kept, entry)
		}
	}
	return kept
}

// onlyThinking keeps the thinking entries, reusing entries' storage.
func onlyThinking(entries []Entry) []Entry {
	kept := entries[:0]
	for _, entry := range entries {
		if entry.Kind == KindThinking {
			kept = append(kept, entry)
		}
	}
	return kept
}

func storeRecordableEntries(entries []Entry) []Entry {
	kept := entries[:0]
	for _, entry := range entries {
		if strings.TrimSpace(entry.Text) == "" {
			continue
		}
		switch entry.Kind {
		case "action", "say", "message", "report", "instructions", "summon", "dismiss", KindTask, KindMode, KindGuard, KindCompact, KindThinking:
			kept = append(kept, entry)
		case "status":
			switch strings.ToLower(strings.TrimSpace(entry.Text)) {
			case "working", "done", "blocked":
				kept = append(kept, entry)
			}
		}
	}
	return kept
}

func newestEntries(entries []Entry, limit int) []Entry {
	sortEntries(entries)
	if len(entries) > limit {
		entries = entries[len(entries)-limit:]
	}
	return entries
}

// ReadHistory returns the newest bounded page, optionally for one worker and before a timestamp or entry token.
// Thinking entries are included, merged with the rest by time, and count toward the limit.
// Memory is bounded by the page size, and a log line is decoded only when it can reach the page.
func ReadHistory(root, masterID, workerID, before string, limit int) (HistoryPage, error) {
	return readHistory(root, masterID, workerID, before, limit, true)
}

// ReadHistoryWithoutThinking is ReadHistory with the thinking entries left out before the limit counts.
func ReadHistoryWithoutThinking(root, masterID, workerID, before string, limit int) (HistoryPage, error) {
	return readHistory(root, masterID, workerID, before, limit, false)
}

func readHistory(root, masterID, workerID, before string, limit int, includeThinking bool) (HistoryPage, error) {
	workers, err := workersForMaster(root, masterID, workerID)
	if err != nil {
		return HistoryPage{}, err
	}
	limit = normalizeLimit(limit)
	constraint, err := parseBefore(before)
	if err != nil {
		return HistoryPage{}, err
	}
	page := HistoryPage{MasterID: masterID, WorkerID: workerID, Entries: []Entry{}}
	// One entry past the page says whether an older one exists.
	keep := limit + 1
	var pageCandidates []Entry
	for _, worker := range workers {
		entries, err := readWorkerHistory(root, worker, constraint, includeThinking, keep)
		if err != nil {
			if workerID != "" {
				return HistoryPage{}, fmt.Errorf("read worker %s history: %w", worker.id, err)
			}
			if page.Errors == nil {
				page.Errors = make(map[string]string)
			}
			page.Errors[worker.id] = err.Error()
			continue
		}
		pageCandidates = append(pageCandidates, entries...)
	}
	sortEntries(pageCandidates)
	hasOlder := len(pageCandidates) > limit
	if hasOlder {
		pageCandidates = pageCandidates[len(pageCandidates)-limit:]
	}
	page.Entries = pageCandidates
	if hasOlder && len(page.Entries) > 0 {
		page.NextBefore = encodePosition(page.Entries[0].position)
	}
	return page, nil
}

func normalizeLimit(limit int) int {
	if limit <= 0 {
		return DefaultLimit
	}
	if limit > MaxLimit {
		return MaxLimit
	}
	return limit
}

func workersForMaster(root, masterID, filter string) ([]worker, error) {
	if !state.IsValidSessionID(masterID) {
		return nil, fmt.Errorf("invalid master id %q", masterID)
	}
	store := state.OpenStore(root)
	manifest, err := store.Read(masterID)
	if err != nil {
		return nil, fmt.Errorf("read master manifest: %w", err)
	}
	if manifest.AgentSessionType() != "master" {
		return nil, fmt.Errorf("session %q is not a master", masterID)
	}
	if filter != "" && !state.IsValidSessionID(filter) {
		return nil, fmt.Errorf("invalid worker id %q", filter)
	}
	seen := make(map[string]bool, len(manifest.Workers))
	workers := make([]worker, 0, len(manifest.Workers))
	for _, id := range manifest.Workers {
		if seen[id] || !state.IsValidSessionID(id) || (filter != "" && id != filter) {
			continue
		}
		seen[id] = true
		row := worker{id: id, title: id}
		if child, err := store.Read(id); err == nil && strings.TrimSpace(child.Title) != "" {
			row.title = child.Title
		}
		workers = append(workers, row)
	}
	if filter != "" && !seen[filter] {
		return nil, fmt.Errorf("worker %q is not listed by master %q", filter, masterID)
	}
	return workers, nil
}

// readWorkerSince reads the entries a worker's log at path (and its rolled path+".1")
// holds after cursor: a bounded tail with no cursor, else at most maxIncrementalRead bytes.
func readWorkerSince(path string, worker worker, cursor Cursor) ([]Entry, Cursor, bool, error) {
	current, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		rotated, rotatedErr := os.Open(path + ".1")
		if rotatedErr == nil {
			defer rotated.Close()
			info, statErr := rotated.Stat()
			if statErr != nil {
				return nil, Cursor{}, false, statErr
			}
			if cursor.FileID != "" && cursor.FileID == fileIdentity(info) {
				entries, next, _, skipping, readErr := readForward(rotated, worker, cursor.FileID, cursor.Offset, maxIncrementalRead, cursor, false)
				return entries, next, skipping || hasCompleteLineAfter(rotated, next.Offset, info.Size()), readErr
			}
			entries, next, _, readErr := readTail(rotated, worker, fileIdentity(info), InitialTailBytes, Cursor{})
			return entries, next, hasCompleteLineAfter(rotated, next.Offset, info.Size()), readErr
		}
		if !errors.Is(rotatedErr, os.ErrNotExist) {
			return nil, Cursor{}, false, rotatedErr
		}
		return nil, cursor, false, nil
	}
	if err != nil {
		return nil, cursor, false, err
	}
	defer current.Close()
	info, err := current.Stat()
	if err != nil {
		return nil, cursor, false, err
	}
	currentID := fileIdentity(info)
	if cursor.FileID == "" {
		return readInitialTail(path, current, worker, info)
	}
	if cursor.FileID == currentID {
		entries, next, _, skipping, err := readForward(current, worker, currentID, cursor.Offset, maxIncrementalRead, cursor, false)
		return entries, next, skipping || hasCompleteLineAfter(current, next.Offset, info.Size()), err
	}

	rotated, openErr := os.Open(path + ".1")
	if openErr == nil {
		defer rotated.Close()
		rolledInfo, statErr := rotated.Stat()
		if statErr != nil {
			return nil, cursor, false, statErr
		}
		if fileIdentity(rolledInfo) == cursor.FileID {
			entries, next, used, skipping, readErr := readForward(rotated, worker, cursor.FileID, cursor.Offset, maxIncrementalRead, cursor, false)
			if readErr != nil {
				return nil, cursor, false, readErr
			}
			if next.Offset < rolledInfo.Size() && cursor.Offset+int64(used) == rolledInfo.Size() {
				next.Offset = rolledInfo.Size()
			}
			if next.Offset < rolledInfo.Size() || used >= maxIncrementalRead {
				return entries, next, skipping || hasCompleteLineAfter(rotated, next.Offset, rolledInfo.Size()) || hasCompleteLineAfter(current, 0, info.Size()), nil
			}
			more, currentCursor, _, skippingCurrent, readErr := readForward(current, worker, currentID, 0, maxIncrementalRead-used, next, false)
			return append(entries, more...), currentCursor, skippingCurrent || hasCompleteLineAfter(current, currentCursor.Offset, info.Size()), readErr
		}
	}
	if openErr != nil && !errors.Is(openErr, os.ErrNotExist) {
		return nil, cursor, false, openErr
	}
	return readInitialTail(path, current, worker, info)
}

func readInitialTail(path string, current *os.File, worker worker, currentInfo os.FileInfo) ([]Entry, Cursor, bool, error) {
	currentID := fileIdentity(currentInfo)
	budget := int64(InitialTailBytes)
	if currentInfo.Size() < budget {
		rotated, err := os.Open(path + ".1")
		if err == nil {
			defer rotated.Close()
			rotatedInfo, err := rotated.Stat()
			if err != nil {
				return nil, Cursor{}, false, err
			}
			rotatedBudget := budget - currentInfo.Size()
			rotatedEntries, cursor, used, err := readTail(rotated, worker, fileIdentity(rotatedInfo), rotatedBudget, Cursor{})
			if err != nil {
				return nil, Cursor{}, false, err
			}
			budget -= int64(used)
			currentEntries, next, _, _, err := readForward(current, worker, currentID, 0, int(budget), cursor, false)
			return append(rotatedEntries, currentEntries...), next, hasCompleteLineAfter(current, next.Offset, currentInfo.Size()), err
		}
		if !errors.Is(err, os.ErrNotExist) {
			return nil, Cursor{}, false, err
		}
	}
	entries, next, _, err := readTail(current, worker, currentID, budget, Cursor{})
	return entries, next, hasCompleteLineAfter(current, next.Offset, currentInfo.Size()), err
}

func readTail(file *os.File, worker worker, fileID string, limit int64, cursor Cursor) ([]Entry, Cursor, int, error) {
	if limit <= 0 {
		return nil, cursor, 0, nil
	}
	info, err := file.Stat()
	if err != nil {
		return nil, cursor, 0, err
	}
	start := info.Size() - limit
	if start < 0 {
		start = 0
	}
	entries, next, used, _, err := readForward(file, worker, fileID, start, int(limit), cursor, start > 0)
	return entries, next, used, err
}

func readForward(file *os.File, worker worker, fileID string, offset int64, maxBytes int, cursor Cursor, skipPartial bool) ([]Entry, Cursor, int, bool, error) {
	info, err := file.Stat()
	if err != nil {
		return nil, cursor, 0, false, err
	}
	if offset < 0 || offset > info.Size() {
		if offset < 0 {
			offset = 0
		} else {
			offset = info.Size()
		}
	}
	if cursor.FileID == fileID && cursor.Offset > info.Size() {
		cursor.Offset = info.Size()
	}
	available := info.Size() - offset
	if available > int64(maxBytes) {
		available = int64(maxBytes)
	}
	data := make([]byte, available)
	n, readErr := file.ReadAt(data, offset)
	if readErr != nil && !errors.Is(readErr, io.EOF) {
		return nil, cursor, n, false, readErr
	}
	data = data[:n]
	used := n
	skipping := false
	if skipPartial || offset > 0 {
		atLineStart := offset == 0
		if offset > 0 {
			var prev [1]byte
			if _, err := file.ReadAt(prev[:], offset-1); err == nil && prev[0] == '\n' {
				atLineStart = true
			}
		}
		if !atLineStart {
			if newline := bytes.IndexByte(data, '\n'); newline >= 0 {
				offset += int64(newline + 1)
				data = data[newline+1:]
				cursor.Offset = offset
				cursor.FileID = fileID
			} else {
				if info.Size()-offset > maxIncrementalLineBytes {
					cursor.Offset = offset + int64(len(data))
					skipping = true
				} else {
					cursor.Offset = offset
				}
				cursor.FileID = fileID
				return nil, cursor, used, skipping, nil
			}
		}
	}
	if cursor.FileID != fileID {
		cursor.Offset = offset
		cursor.FileID = fileID
	}
	lineStart := offset
	var allEntries []Entry
	for len(data) > 0 {
		i := bytes.IndexByte(data, '\n')
		if i < 0 {
			break
		}
		line := data[:i]
		var event state.StateEvent
		if len(line) <= maxIncrementalLineBytes && len(line) > 0 && json.Unmarshal(line, &event) == nil {
			entries := deriveWorkerEvent(worker, fileID, lineStart, event)
			cursor.Offset = lineStart + int64(i+1)
			allEntries = append(allEntries, entries...)
		} else {
			cursor.Offset = lineStart + int64(i+1)
		}
		lineStart += int64(i + 1)
		data = data[i+1:]
	}
	// What is left is a line this read cut short. It is skipped only when it is itself too long
	// to be an entry; a short one is read whole from its start by the next read. (This compared
	// the rest of the file with the limit, so a read that ended mid-line with a backlog behind
	// it dropped that line.)
	if len(data) > maxIncrementalLineBytes {
		cursor.Offset = lineStart + int64(len(data))
		cursor.FileID = fileID
		skipping = true
	}
	return allEntries, cursor, used, skipping, nil
}

// readWorkerHistory returns the newest keep entries of a worker's history that pass
// before, oldest first, read from its state log and, when includeThinking is set,
// its thinking log, each with its rolled .1 file.
func readWorkerHistory(root string, worker worker, before beforeConstraint, includeThinking bool, keep int) ([]Entry, error) {
	paths := []string{state.SessionStateLogPath(root, worker.id), state.SessionStateLogPath(root, worker.id) + ".1"}
	if includeThinking {
		thinking := state.SessionThinkingLogPath(root, worker.id)
		paths = append(paths, thinking, thinking+".1")
	}
	window := historyWindow{limit: keep}
	var scratch []byte
	for _, path := range paths {
		file, err := os.Open(path)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, err
		}
		info, statErr := file.Stat()
		if statErr != nil {
			file.Close()
			return nil, statErr
		}
		readErr := readHistoryFile(file, worker, fileIdentity(info), before, includeThinking, &window, &scratch)
		file.Close()
		if readErr != nil {
			return nil, readErr
		}
	}
	return window.entries, nil
}

// readHistoryFile adds the entries of one log that pass before to window. It reads
// the file backwards, and does not decode a line that lineBounds shows cannot reach
// the window or pass before.
func readHistoryFile(file *os.File, worker worker, fileID string, before beforeConstraint, includeThinking bool, window *historyWindow, scratch *[]byte) error {
	info, err := file.Stat()
	if err != nil {
		return err
	}
	end := info.Size()
	reverse := reverseHistoryReader{file: file, size: end}
	for end > 0 {
		start, lineEnd, line, err := reverse.previousLine(end)
		if err != nil {
			return err
		}
		end = start
		if lineEnd-start > maxHistoryLineSize {
			continue
		}
		if line == nil {
			size := int(lineEnd - start)
			if cap(*scratch) < size {
				*scratch = make([]byte, size)
			}
			line = (*scratch)[:size]
			if _, err := file.ReadAt(line, start); err != nil && !errors.Is(err, io.EOF) {
				return err
			}
		}
		if lo, hi, ok := lineBounds(line); ok && (before.excludesFrom(lo) || window.cannotReach(hi)) {
			continue
		}
		var event state.StateEvent
		if json.Unmarshal(line, &event) != nil {
			continue
		}
		for _, entry := range deriveWorkerEvent(worker, fileID, start, event) {
			if before.includes(entry.position) && (includeThinking || entry.Kind != KindThinking) {
				window.add(entry)
			}
		}
	}
	return nil
}

// historyWindow keeps the newest limit entries added to it, oldest first. The
// entries it keeps do not depend on the order they are added in.
type historyWindow struct {
	limit   int
	entries []Entry
}

func (w *historyWindow) add(entry Entry) {
	if len(w.entries) == w.limit && comparePositions(entry.position, w.entries[0].position) <= 0 {
		return
	}
	at := sort.Search(len(w.entries), func(i int) bool {
		return comparePositions(w.entries[i].position, entry.position) > 0
	})
	w.entries = append(w.entries, Entry{})
	copy(w.entries[at+1:], w.entries[at:])
	w.entries[at] = entry
	if len(w.entries) > w.limit {
		copy(w.entries, w.entries[1:])
		w.entries = w.entries[:w.limit]
	}
}

// cannotReach reports whether no entry stamped hi or earlier can enter a full
// window, because each would sort before the oldest entry the window keeps.
func (w *historyWindow) cannotReach(hi time.Time) bool {
	return len(w.entries) == w.limit && hi.Before(w.entries[0].position.timestamp)
}

// The recorder writes each state event as its JSON encoding, so the line starts
// with ts, its first key, and chat_timestamp keys appear quoted and unescaped.
var (
	stateLinePrefix  = []byte(`{"ts":"`)
	chatTimestampKey = []byte(`"chat_timestamp":"`)
	// tsKeySpellings are the keys encoding/json matches to the ts field: it ignores
	// case, and folds the long s (ſ) to s.
	tsKeySpellings = [][]byte{
		[]byte(`"ts"`), []byte(`"Ts"`), []byte(`"tS"`), []byte(`"TS"`),
		[]byte("\"tſ\""), []byte("\"Tſ\""),
	}
)

// lineBounds returns bounds on the timestamps of the entries a state line can
// produce: none is stamped before lo or after hi. It reads a line only in the form
// the recorder writes. Any other line reports ok false, and the caller decodes it:
// a key spelled with an escape or a folded case, a second ts key, or a
// chat_timestamp that is not an unescaped RFC 3339 string.
func lineBounds(line []byte) (lo, hi time.Time, ok bool) {
	if !bytes.HasPrefix(line, stateLinePrefix) || hasKeyEscape(line) {
		return time.Time{}, time.Time{}, false
	}
	keys := 0
	for _, spelling := range tsKeySpellings {
		keys += bytes.Count(line, spelling)
	}
	if keys != 1 {
		return time.Time{}, time.Time{}, false
	}
	lo, ok = quotedTime(line[len(stateLinePrefix):])
	if !ok {
		return time.Time{}, time.Time{}, false
	}
	hi = lo
	stamps := bytes.Count(line, chatTimestampKey)
	if bytes.Count(line, []byte("chat_timestamp")) != stamps {
		return time.Time{}, time.Time{}, false
	}
	rest := line
	for range stamps {
		rest = rest[bytes.Index(rest, chatTimestampKey)+len(chatTimestampKey):]
		value, valid := quotedTime(rest)
		if !valid {
			return time.Time{}, time.Time{}, false
		}
		if value.Before(lo) {
			lo = value
		}
		if value.After(hi) {
			hi = value
		}
	}
	return lo, hi, true
}

// hasKeyEscape reports whether line holds a \u escape that stands for an ASCII
// letter, an underscore or a rune outside ASCII, or one cut short. Such an escape
// can spell a key the byte patterns in lineBounds do not see.
func hasKeyEscape(line []byte) bool {
	for rest := line; ; {
		at := bytes.Index(rest, []byte(`\u`))
		if at < 0 {
			return false
		}
		rest = rest[at+2:]
		if len(rest) < 4 {
			return true
		}
		code, err := strconv.ParseUint(string(rest[:4]), 16, 32)
		if err != nil || code >= 0x80 || code == '_' || ('a' <= code && code <= 'z') || ('A' <= code && code <= 'Z') {
			return true
		}
	}
}

// quotedTime parses the RFC 3339 string that starts b and ends at its first quote.
// It reports false when the string holds an escape or does not parse.
func quotedTime(b []byte) (time.Time, bool) {
	end := bytes.IndexByte(b, '"')
	if end < 0 || bytes.IndexByte(b[:end], '\\') >= 0 {
		return time.Time{}, false
	}
	at, err := time.Parse(time.RFC3339Nano, string(b[:end]))
	return at, err == nil
}

type reverseHistoryReader struct {
	file       *os.File
	size       int64
	chunk      []byte
	chunkStart int64
	loaded     bool
}

func (r *reverseHistoryReader) previousLine(end int64) (start, lineEnd int64, line []byte, err error) {
	lineEnd = end
	if end > 0 {
		last, err := r.byteAt(end - 1)
		if err != nil {
			return 0, 0, nil, err
		}
		if last == '\n' {
			lineEnd--
		}
	}
	pos := lineEnd
	for pos > 0 {
		if err := r.load(pos - 1); err != nil {
			return 0, 0, nil, err
		}
		chunkEnd := r.chunkStart + int64(len(r.chunk))
		if pos > chunkEnd {
			pos = chunkEnd
		}
		chunk := r.chunk[:pos-r.chunkStart]
		if index := bytes.LastIndexByte(chunk, '\n'); index >= 0 {
			start = r.chunkStart + int64(index+1)
			if lineEnd <= chunkEnd {
				line = r.chunk[index+1 : lineEnd-r.chunkStart]
			}
			return start, lineEnd, line, nil
		}
		pos = r.chunkStart
	}
	return 0, lineEnd, nil, nil
}

func (r *reverseHistoryReader) byteAt(offset int64) (byte, error) {
	if err := r.load(offset); err != nil {
		return 0, err
	}
	return r.chunk[offset-r.chunkStart], nil
}

func (r *reverseHistoryReader) load(offset int64) error {
	if r.loaded && offset >= r.chunkStart && offset < r.chunkStart+int64(len(r.chunk)) {
		return nil
	}
	chunkSize := int64(historyChunkBytes)
	r.chunkStart = offset / chunkSize * chunkSize
	length := chunkSize
	if remaining := r.size - r.chunkStart; remaining < length {
		length = remaining
	}
	if length <= 0 {
		r.chunk = nil
		r.loaded = true
		return nil
	}
	if int64(cap(r.chunk)) >= length {
		r.chunk = r.chunk[:length]
	} else {
		r.chunk = make([]byte, length)
	}
	if _, err := r.file.ReadAt(r.chunk, r.chunkStart); err != nil && !errors.Is(err, io.EOF) {
		return err
	}
	r.loaded = true
	return nil
}

type beforeConstraint struct {
	timestamp *time.Time
	position  *entryPosition
}

func parseBefore(value string) (beforeConstraint, error) {
	if value == "" {
		return beforeConstraint{}, nil
	}
	if timestamp, err := time.Parse(time.RFC3339Nano, value); err == nil {
		return beforeConstraint{timestamp: &timestamp}, nil
	}
	data, err := base64.RawURLEncoding.DecodeString(value)
	if err != nil {
		return beforeConstraint{}, fmt.Errorf("parse --before as RFC3339 timestamp or entry token")
	}
	var token struct {
		Timestamp time.Time `json:"timestamp"`
		WorkerID  string    `json:"worker_id"`
		FileID    string    `json:"file_id"`
		Offset    int64     `json:"offset"`
		Index     int       `json:"index"`
	}
	if err := json.Unmarshal(data, &token); err != nil || token.Timestamp.IsZero() || token.WorkerID == "" || token.FileID == "" {
		return beforeConstraint{}, fmt.Errorf("parse --before entry token")
	}
	pos := entryPosition{timestamp: token.Timestamp, workerID: token.WorkerID, fileID: token.FileID, offset: token.Offset, index: token.Index}
	return beforeConstraint{position: &pos}, nil
}

func (b beforeConstraint) includes(pos entryPosition) bool {
	if b.timestamp != nil {
		return pos.timestamp.Before(*b.timestamp)
	}
	return b.position == nil || comparePositions(pos, *b.position) < 0
}

// excludesFrom reports whether every entry stamped lo or later fails the constraint.
func (b beforeConstraint) excludesFrom(lo time.Time) bool {
	if b.timestamp != nil {
		return !lo.Before(*b.timestamp)
	}
	return b.position != nil && lo.After(b.position.timestamp)
}

func encodePosition(pos entryPosition) string {
	token, _ := json.Marshal(struct {
		Timestamp time.Time `json:"timestamp"`
		WorkerID  string    `json:"worker_id"`
		FileID    string    `json:"file_id"`
		Offset    int64     `json:"offset"`
		Index     int       `json:"index"`
	}{pos.timestamp, pos.workerID, pos.fileID, pos.offset, pos.index})
	return base64.RawURLEncoding.EncodeToString(token)
}

func deriveWorkerEvent(worker worker, fileID string, offset int64, event state.StateEvent) []Entry {
	if event.Fields == nil {
		return nil
	}
	rawEntries, _ := event.Fields["chat_entries"].([]interface{})
	entries := make([]Entry, 0, len(rawEntries))
	for i, raw := range rawEntries {
		fields, ok := raw.(map[string]interface{})
		if !ok {
			continue
		}
		kind, _ := fields["chat_kind"].(string)
		text, _ := fields["chat_text"].(string)
		if strings.TrimSpace(text) == "" || !validChatKind(kind) {
			continue
		}
		timestamp := event.Ts
		if chatTimestamp, ok := fields["chat_timestamp"].(string); ok {
			if parsed, err := time.Parse(time.RFC3339Nano, chatTimestamp); err == nil && !parsed.IsZero() {
				timestamp = parsed
			}
		}
		entry := Entry{
			Timestamp: timestamp, WorkerID: worker.id, WorkerTitle: worker.title,
			Kind: kind, Text: text,
			position: entryPosition{timestamp: timestamp, workerID: worker.id, fileID: fileID, offset: offset, index: i},
		}
		if kind == "action" {
			entry.Summary = event.Activity
			if summary, _ := fields["chat_summary"].(string); summary != "" {
				entry.Summary = summary
			}
		}
		if kind == "summon" {
			entry.Summary, _ = fields["chat_summary"].(string)
		}
		if kind == "summon" || kind == "dismiss" || kind == KindTask {
			entry.SubagentID, _ = fields["chat_subagent"].(string)
		}
		if kind == "status" || kind == KindMode || kind == KindGuard || kind == KindCompact {
			entry.Reason, _ = fields["chat_reason"].(string)
		}
		if kind == KindCompact {
			if ms, ok := fields["chat_duration_ms"].(float64); ok && ms > 0 {
				entry.DurationMS = int64(ms)
			}
		}
		if kind == KindGuard {
			entry.Grant, _ = fields["chat_grant"].(string)
		}
		entries = append(entries, entry)
	}
	return entries
}

func validChatKind(kind string) bool {
	switch kind {
	case "status", "action", "message", "report", "say", "instructions", "summon", "dismiss", KindTask, KindMode, KindGuard, KindCompact, KindThinking:
		return true
	default:
		return false
	}
}

func fileIdentity(info os.FileInfo) string {
	stat, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return ""
	}
	return fmt.Sprintf("%d:%d", stat.Dev, stat.Ino)
}

func sortEntries(entries []Entry) {
	sort.SliceStable(entries, func(i, j int) bool {
		if !entries[i].Timestamp.Equal(entries[j].Timestamp) {
			return entries[i].Timestamp.Before(entries[j].Timestamp)
		}
		return comparePositions(entries[i].position, entries[j].position) < 0
	})
}

func comparePositions(a, b entryPosition) int {
	if !a.timestamp.Equal(b.timestamp) {
		if a.timestamp.Before(b.timestamp) {
			return -1
		}
		return 1
	}
	if a.workerID != b.workerID {
		if a.workerID < b.workerID {
			return -1
		}
		return 1
	}
	if a.fileID != b.fileID {
		if a.fileID < b.fileID {
			return -1
		}
		return 1
	}
	if a.offset != b.offset {
		if a.offset < b.offset {
			return -1
		}
		return 1
	}
	if a.index < b.index {
		return -1
	}
	if a.index > b.index {
		return 1
	}
	return 0
}

func hasCompleteLineAfter(file *os.File, offset, size int64) bool {
	if offset < 0 {
		offset = 0
	}
	if offset >= size {
		return false
	}
	lookaheadEnd := size
	if size-offset > int64(maxIncrementalRead) {
		lookaheadEnd = offset + int64(maxIncrementalRead)
	}
	for offset < lookaheadEnd {
		length := int64(historyChunkBytes)
		if lookaheadEnd-offset < length {
			length = lookaheadEnd - offset
		}
		data := make([]byte, length)
		n, err := file.ReadAt(data, offset)
		if err != nil && !errors.Is(err, io.EOF) {
			return false
		}
		if bytes.IndexByte(data[:n], '\n') >= 0 {
			return true
		}
		offset += int64(n)
		if n == 0 {
			return false
		}
	}
	return false
}

func RenderText(entries []Entry, expandTools bool) string {
	var out strings.Builder
	lastHeader := ""
	write := func(entry Entry, text string) {
		header := entry.Timestamp.Local().Format("15:04")
		if header != lastHeader {
			if out.Len() > 0 {
				out.WriteByte('\n')
			}
			fmt.Fprintf(&out, "[%s]\n", header)
			lastHeader = header
		}
		fmt.Fprintf(&out, "%s: %s\n", displayName(entry), text)
	}
	entries = foldTasks(entries)
	for i := 0; i < len(entries); {
		entry := entries[i]
		if entry.Kind == "action" && !expandTools {
			counts := make(map[string]int)
			order := make([]string, 0, 3)
			j := i
			for j < len(entries) && entries[j].Kind == "action" && entries[j].WorkerID == entry.WorkerID {
				tool := entries[j].Text
				if _, exists := counts[tool]; !exists {
					order = append(order, tool)
				}
				counts[tool]++
				j++
			}
			parts := make([]string, 0, len(order))
			for _, tool := range order {
				label := "[" + tool + "]"
				if counts[tool] > 1 {
					label += fmt.Sprintf("(x%d)", counts[tool])
				}
				parts = append(parts, label)
			}
			write(entry, "Cast "+strings.Join(parts, " "))
			i = j
			continue
		}
		write(entry, renderEntry(entry, expandTools))
		i++
	}
	return strings.TrimRight(out.String(), "\n")
}

func renderEntry(entry Entry, expandTools bool) string {
	switch entry.Kind {
	case "action":
		if expandTools && entry.Summary != "" {
			return "Cast [" + entry.Text + "] — " + entry.Summary
		}
		return "Cast [" + entry.Text + "]"
	case "status":
		label := map[string]string{"working": "Working", "done": "Done", "blocked": "Blocked"}[entry.Text]
		return "Received status [" + label + "]"
	case "summon":
		if entry.Summary != "" {
			return entry.Text + " — " + entry.Summary
		}
		return entry.Text
	case "report":
		return "[Report] " + entry.Text
	case "instructions":
		return "[Instructions] " + entry.Text
	case KindThinking:
		return "[Thinking] " + entry.Text
	case KindGuard:
		return guardText(entry)
	case KindMode:
		return "[Mode] " + modeText(entry)
	case KindCompact:
		return "[Compact] " + compactText(entry)
	case "message", "say":
		return entry.Text
	default:
		return entry.Text
	}
}

// foldTasks puts each task entry on its sub-agent's summon and drops it, so it
// prints no line of its own. It leaves entries as they are.
func foldTasks(entries []Entry) []Entry {
	tasks := make(map[[2]string]string)
	for _, entry := range entries {
		if entry.Kind == KindTask {
			tasks[[2]string{entry.WorkerID, entry.SubagentID}] = entry.Text
		}
	}
	folded := make([]Entry, 0, len(entries))
	for _, entry := range entries {
		switch entry.Kind {
		case KindTask:
			continue
		case "summon":
			if task := tasks[[2]string{entry.WorkerID, entry.SubagentID}]; task != "" && entry.Summary == "" {
				entry.Summary = task
			}
		}
		folded = append(folded, entry)
	}
	return folded
}

// modeText is how a mode entry reads: "Switched to TUI", "Returned to headless
// (idle)". An entry with no reason, or one a newer version wrote, reads without it.
func modeText(entry Entry) string {
	text := "Switched to TUI"
	if entry.Text == state.ModeHeadless {
		text = "Returned to headless"
	} else if entry.Text != state.ModeTUI {
		text = "Switched to " + entry.Text
	}
	if entry.Reason != "" {
		text += " (" + entry.Reason + ")"
	}
	return text
}

// compactText is how a compact entry reads: "Compacting (auto)", "Compacted (manual, 12.3s)",
// "Compaction failed (auto, 3s)", "Compaction ended (manual)". An unknown text, as a newer
// version might write, reads as it is.
func compactText(entry Entry) string {
	text := entry.Text
	switch entry.Text {
	case "compacting":
		text = "Compacting"
	case "compacted":
		text = "Compacted"
	case "failed":
		text = "Compaction failed"
	case "ended":
		text = "Compaction ended"
	}
	var notes []string
	if entry.Reason != "" {
		notes = append(notes, entry.Reason)
	}
	if entry.DurationMS > 0 {
		notes = append(notes, (time.Duration(entry.DurationMS) * time.Millisecond).Round(100*time.Millisecond).String())
	}
	if len(notes) > 0 {
		text += " (" + strings.Join(notes, ", ") + ")"
	}
	return text
}

// guardText is how a blocked call reads: the command, the rule in a parenthesised note,
// then the grant ID that approves it.
func guardText(entry Entry) string {
	text := "Blocked by [Guard]: " + entry.Text
	if entry.Reason != "" {
		text += " (" + entry.Reason + ")"
	}
	if entry.Grant != "" {
		text += " — grant " + entry.Grant
	}
	return text
}

func displayName(entry Entry) string {
	name := strings.TrimSpace(entry.WorkerTitle)
	if name == "" {
		name = entry.WorkerID
	}
	return name
}
