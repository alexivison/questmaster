//go:build linux || darwin

// Package workerfeed reads and renders the shared worker chat feed.
package workerfeed

import (
	"fmt"
	"os"
	"sort"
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
