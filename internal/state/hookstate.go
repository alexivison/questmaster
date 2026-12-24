//go:build linux || darwin

package state

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

// SchemaVersion is the current PaneState/SessionState schema version. Hook
// payloads that load a SessionState with a different Version overwrite it;
// readers (the tracker) treat foreign-version state as `unknown`.
const SchemaVersion = 1

var processDefaultStateRoot = defaultStateRoot(os.Getenv("HOME"))

// DoneToIdleGrace is how long a completed agent turn stays visibly "done"
// before an observing tracker can fold it back to idle.
const DoneToIdleGrace = 10 * time.Second

// StartingToIdleGrace allows a resumed agent to reach its prompt before a
// SessionStart with no following turn is treated as idle.
const StartingToIdleGrace = 15 * time.Second

var ensuredSessionStateDirs sync.Map

// SessionState is the authoritative per-session state snapshot written by
// hooks and read by the tracker. One file per session at
// <state_root>/<session_id>/state.json.
type SessionState struct {
	SessionID   string               `json:"session_id"`
	Version     int                  `json:"version"`
	Panes       map[string]PaneState `json:"panes"`
	SeenAt      time.Time            `json:"seen_at"`
	HandoffTurn string               `json:"handoff_turn,omitempty"`
	Health      ConversationState    `json:"health,omitzero"`
}

type ClaudeOpenChatAction struct {
	ToolUseID string    `json:"tool_use_id,omitempty"`
	PromptID  string    `json:"prompt_id,omitempty"`
	StartedAt time.Time `json:"started_at"`
}

// PaneState is the renderer-visible state for one role within a session.
// WorkingSince timestamps the moment State transitioned to "working" and
// is preserved across PreToolUse/PostToolUse cycles within the same turn,
// so the tracker can render an ever-growing "working 2m14s" suffix.
// Agent-specific carry-through fields are populated only by providers that
// emit structured hook metadata. CompactingSince and CompactingTrigger are an
// overlay on State, not a State: the harness's pre-compaction hook sets them and
// its completion or the next event clears them (cmd/hook_compact.go).
type PaneState struct {
	Role               string          `json:"role"`
	Agent              string          `json:"agent"`
	State              string          `json:"state"`
	Activity           string          `json:"activity"`
	Tool               string          `json:"tool,omitempty"`
	RunningTools       []RunningTool   `json:"running_tools,omitempty"`
	Narration          string          `json:"narration,omitempty"`
	NarrationAt        time.Time       `json:"narration_at,omitempty"`
	LastMessage        string          `json:"last_message,omitempty"`
	LastMessageAt      time.Time       `json:"last_message_at,omitempty"`
	LastMessageFinal   bool            `json:"last_message_final,omitempty"` // a turn-end reply, not a mid-turn say
	LastThinking       string          `json:"last_thinking,omitempty"`      // the running turn's newest thinking; cleared when the turn ends
	LastThinkingAt     time.Time       `json:"last_thinking_at,omitzero"`
	ConversationAt     time.Time       `json:"conversation_at,omitempty"`
	ConversationQueued []QueuedMessage `json:"conversation_queued,omitempty"`
	PiProgress         string          `json:"pi_progress,omitempty"`
	CompactingSince    time.Time       `json:"compacting_since,omitempty"`
	CompactingTrigger  string          `json:"compacting_trigger,omitempty"`
	Seq                int64           `json:"seq"`
	LastEvent          time.Time       `json:"last_event"`
	LastKind           string          `json:"last_kind"`
	WorkingSince       time.Time       `json:"working_since,omitempty"`
	BlockedSince       time.Time       `json:"blocked_since,omitempty"`
	BlockedAlerted     bool            `json:"blocked_alerted,omitempty"`
	LastWorkActivity   time.Time       `json:"last_work_activity,omitzero"`
	InactivityAlerted  bool            `json:"inactivity_alerted,omitempty"`
	// What tells a master that a worker finished without reporting, or died
	// (worker_alert.go). BriefedAt is when the worker was given its spawn prompt,
	// TurnEndedAt when its own turn last ended (TurnInterrupted: cut short, not
	// replied to), WorkEndedAt when the last work left running past a turn ended.
	// SilentAlertedFor holds the instructions the master was already told about.
	// DiedAt is set by whatever records a process that stopped by itself, and
	// DeathAlertedFor holds the one the master was told about.
	BriefedAt               time.Time            `json:"briefed_at,omitzero"`
	TurnEndedAt             time.Time            `json:"turn_ended_at,omitzero"`
	TurnInterrupted         bool                 `json:"turn_interrupted,omitempty"`
	WorkEndedAt             time.Time            `json:"work_ended_at,omitzero"`
	SilentAlertedFor        time.Time            `json:"silent_alerted_for,omitzero"`
	DiedAt                  time.Time            `json:"died_at,omitzero"`
	DeathAlertedFor         time.Time            `json:"death_alerted_for,omitzero"`
	LastChatAt              time.Time            `json:"last_chat_at,omitempty"`
	LastExchangeKind        string               `json:"last_exchange_kind,omitempty"`
	LastExchangeAt          time.Time            `json:"last_exchange_at,omitempty"`
	ActiveSubagents         map[string]string    `json:"active_subagents,omitempty"`
	ActiveSubagentStartedAt map[string]time.Time `json:"active_subagent_started_at,omitempty"`
	// TaskedSubagents are the newest sub-agent IDs whose task is in the feed.
	TaskedSubagents []string `json:"tasked_subagents,omitempty"`
	// BackgroundTasks and SessionCrons are the harness's IDs for the shells, monitors
	// and sub-agents still running in the background, and for its scheduled wakeups
	// (background_work.go).
	BackgroundTasks []string `json:"background_tasks,omitempty"`
	SessionCrons    []string `json:"session_crons,omitempty"`

	Recent         []string `json:"recent,omitempty"`
	SessionFile    string   `json:"session_file,omitempty"`
	PiSessionID    string   `json:"pi_session_id,omitempty"`
	LastChatStatus string   `json:"last_chat_status,omitempty"`

	ClaudePromptID               string                 `json:"claude_prompt_id,omitempty"`
	ClaudePastPromptID           string                 `json:"claude_past_prompt_id,omitempty"` // the turn before ClaudePromptID's
	ClaudeDisplayMessageID       string                 `json:"claude_display_message_id,omitempty"`
	ClaudeDisplayPromptID        string                 `json:"claude_display_prompt_id,omitempty"`
	ClaudeDisplayFirstBatchAt    *time.Time             `json:"claude_display_first_batch_at,omitempty"`
	ClaudeDisplayEarliestBatchAt time.Time              `json:"claude_display_earliest_batch_at,omitempty"`
	ClaudeDisplayChunks          map[int]string         `json:"claude_display_chunks,omitempty"`
	ClaudeDisplayFinalIndex      int                    `json:"claude_display_final_index,omitempty"`
	ClaudeDisplayFinal           bool                   `json:"claude_display_final,omitempty"`
	ClaudeDisplayAbandoned       bool                   `json:"claude_display_abandoned,omitempty"`
	ClaudeOpenChatActions        []ClaudeOpenChatAction `json:"claude_open_chat_actions,omitempty"`
	ClaudeLastSayMessage         string                 `json:"claude_last_say_message,omitempty"`
	ClaudeLastSayPromptID        string                 `json:"claude_last_say_prompt_id,omitempty"`
	ClaudeLastSayTranscript      string                 `json:"claude_last_say_transcript,omitempty"`
	ClaudeLastStopPromptID       string                 `json:"claude_last_stop_prompt_id,omitempty"`
	ClaudeLastStopTranscript     string                 `json:"claude_last_stop_transcript,omitempty"`
	ClaudeNarrationPath          string                 `json:"claude_narration_path,omitempty"`
	ClaudeNarrationOffset        int64                  `json:"claude_narration_offset,omitempty"`
	ClaudeNarrationSkippingLine  bool                   `json:"claude_narration_skipping_line,omitempty"`
	SubagentWake                 *SubagentWake          `json:"subagent_wake,omitempty"`

	CodexTurnID                 string `json:"codex_turn_id,omitempty"`
	CodexPastTurnID             string `json:"codex_past_turn_id,omitempty"` // the turn before CodexTurnID's
	CodexTranscriptPath         string `json:"codex_transcript_path,omitempty"`
	CodexTranscriptOffset       int64  `json:"codex_transcript_offset,omitempty"`
	CodexTranscriptSkippingLine bool   `json:"codex_transcript_skipping_line,omitempty"`
}

// SubagentWake stores the parent pane state to restore after subagents that
// woke an idle parent have all stopped.
type SubagentWake struct {
	State    string   `json:"state,omitempty"`
	Activity string   `json:"activity,omitempty"`
	IDs      []string `json:"ids,omitempty"`
}

// StateRoot resolves the directory that holds per-session state. Honors
// $QUESTMASTER_STATE_ROOT, then falls back to ~/.questmaster-state.
// Returns the empty string when neither an override nor $HOME is set
// (caller treats that as a no-op condition).
// Test binaries must use an isolated root, including when the live root is inherited.
func StateRoot() string {
	if root := os.Getenv(StateRootEnv); root != "" {
		if testing.Testing() && filepath.Clean(root) == processDefaultStateRoot {
			panic("QUESTMASTER_STATE_ROOT must not use the live state root in tests")
		}
		return root
	}
	if testing.Testing() {
		panic("QUESTMASTER_STATE_ROOT must be set in tests")
	}
	return defaultStateRoot(os.Getenv("HOME"))
}

func defaultStateRoot(home string) string {
	if home != "" {
		return filepath.Join(home, ".questmaster-state")
	}
	return ""
}

// PiExtensionFileName is the Questmaster-owned Pi extension file in PiExtensionDir.
const PiExtensionFileName = "questmaster-pi-messaging.ts"

// PiExtensionDir returns Questmaster's private Pi extension dir under root.
func PiExtensionDir(root string) string {
	if root == "" {
		return ""
	}
	return filepath.Join(root, "pi")
}

// PiExtensionPath returns the Questmaster-owned Pi extension file under root.
// The launch command loads it with -e, and the launch-time installer writes it.
func PiExtensionPath(root string) string {
	dir := PiExtensionDir(root)
	if dir == "" {
		return ""
	}
	return filepath.Join(dir, PiExtensionFileName)
}

// SessionStateDir returns <root>/<id>. Caller must ensure id is valid.
func SessionStateDir(root, id string) string {
	return filepath.Join(root, id)
}

// SessionStatePath returns the state.json path for the session.
func SessionStatePath(root, id string) string {
	return filepath.Join(SessionStateDir(root, id), "state.json")
}

// SessionStateLogPath returns the state.jsonl path for the session.
func SessionStateLogPath(root, id string) string {
	return filepath.Join(SessionStateDir(root, id), "state.jsonl")
}

// SessionHookErrorLogPath returns the hook-errors.log path for the session.
func SessionHookErrorLogPath(root, id string) string {
	return filepath.Join(SessionStateDir(root, id), "hook-errors.log")
}

// SessionStateLockPath returns the flock path. We lock a sibling file
// rather than state.json itself so the atomic rename of state.json never
// races a still-held lock fd.
func SessionStateLockPath(root, id string) string {
	return filepath.Join(SessionStateDir(root, id), "state.json.lock")
}

// LoadSessionState reads the state.json for a session. Returns (nil, nil)
// if the file does not exist (the renderer should treat this as
// "unknown"). The state root is resolved from $QUESTMASTER_STATE_ROOT
// or $HOME.
func LoadSessionState(id string) (*SessionState, error) {
	return LoadSessionStateAt(StateRoot(), id)
}

// LoadSessionStateAt is LoadSessionState with the state root supplied by the
// caller. A refresh loop that already knows the root (e.g. the tracker's
// fetcher, iterating every session each tick) uses this to skip the per-call
// StateRoot() — two os.Getenv plus a join — on every session.
func LoadSessionStateAt(root, id string) (*SessionState, error) {
	if !IsValidSessionID(id) {
		return nil, fmt.Errorf("invalid session id: %q", id)
	}
	if root == "" {
		return nil, nil
	}
	return loadSessionStateAt(root, id)
}

func loadSessionStateAt(root, id string) (*SessionState, error) {
	path := SessionStatePath(root, id)
	data, err := os.ReadFile(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		return nil, err
	}
	return decodeSessionState(data)
}

func decodeSessionState(data []byte) (*SessionState, error) {
	var s SessionState
	if err := json.Unmarshal(data, &s); err != nil {
		return nil, fmt.Errorf("decode session state: %w", err)
	}
	normalizeSessionState(&s)
	return &s, nil
}

func normalizeSessionState(ss *SessionState) {
	if ss.Panes == nil {
		ss.Panes = map[string]PaneState{}
	}
}

// SaveSessionState writes the state.json for a session atomically. The
// write is serialized via flock on a sibling lockfile.
func SaveSessionState(id string, ss *SessionState) error {
	if !IsValidSessionID(id) {
		return fmt.Errorf("invalid session id: %q", id)
	}
	if ss == nil {
		return errors.New("nil session state")
	}
	root := StateRoot()
	if root == "" {
		return errors.New("no state root resolved (set QUESTMASTER_STATE_ROOT or HOME)")
	}
	return withStateLock(root, id, func() error {
		return writeSessionStateLocked(root, id, ss)
	})
}

// UpdateSessionState performs a locked read-modify-write. mutate runs
// against the freshly-loaded state inside the critical section. Returning
// false from mutate aborts the write (used when the freshly-read state no
// longer satisfies the precondition the caller checked optimistically).
//
// This is the only safe way to apply tracker-side mutations like
// done → idle: a naive Load → mutate → Save races against hooks because
// the load happens outside the lock.
func UpdateSessionState(id string, mutate func(*SessionState) bool) error {
	if !IsValidSessionID(id) {
		return fmt.Errorf("invalid session id: %q", id)
	}
	if mutate == nil {
		return errors.New("nil mutate function")
	}
	root := StateRoot()
	if root == "" {
		return errors.New("no state root resolved")
	}
	return withStateLock(root, id, func() error {
		ss, err := loadOrResetSessionStateLocked(root, id)
		if err != nil {
			return err
		}
		if !mutate(ss) {
			return nil
		}
		return writeSessionStateLocked(root, id, ss)
	})
}

// loadOrResetSessionStateLocked loads state.json for a writer that holds the
// state lock, or returns empty state when there is none. state.json is
// ephemeral: hooks rebuild it from the next event. So a file that no longer
// decodes is renamed to state.json.corrupt-<unix> and the writer starts from
// empty state, instead of every later hook failing on it. The rename is noted
// in hook-errors.log.
func loadOrResetSessionStateLocked(root, id string) (*SessionState, error) {
	path := SessionStatePath(root, id)
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return &SessionState{SessionID: id, Version: SchemaVersion, Panes: map[string]PaneState{}}, nil
	}
	if err != nil {
		return nil, err
	}
	ss, decodeErr := decodeSessionState(data)
	if decodeErr == nil {
		return ss, nil
	}
	aside := fmt.Sprintf("%s.corrupt-%d", path, time.Now().Unix())
	if err := os.Rename(path, aside); err != nil {
		return nil, errors.Join(decodeErr, fmt.Errorf("move corrupt state aside: %w", err))
	}
	_ = AppendHookErrorAt(root, id, fmt.Sprintf("state.json did not decode (%v); moved it to %s and started from empty state", decodeErr, filepath.Base(aside)))
	return &SessionState{SessionID: id, Version: SchemaVersion, Panes: map[string]PaneState{}}, nil
}

// UpdateAndLogAt folds the JSONL event append and the state.json
// read-modify-write into a single critical section so the per-event hook
// path takes one flock instead of two. It runs mutate against the freshly-loaded
// SessionState, then appends the possibly enriched event and rewrites state.json
// only when mutate returns true (matching UpdateSessionState).
//
// The event append uses appendSessionEvent rather than AppendStateEventAt:
// the shared per-session lockfile is already held here, and re-locking the
// same file from this process would self-block.
//
// A failed state write does not undo the appended event line.
func UpdateAndLogAt(root, id string, ev *StateEvent, mutate func(*SessionState) bool) error {
	return UpdateAndLogWithEventsAt(context.Background(), root, id, ev, mutate, nil)
}

// UpdateAndLogWithEvents appends events produced from the agent event and
// applies their state mutation under one lock. A deadline on ctx bounds the
// wait for the lock; past it nothing is written and the lock error returns.
func UpdateAndLogWithEvents(ctx context.Context, id string, ev *StateEvent, mutate func(*SessionState) bool, extraEvents func(*StateEvent) []*StateEvent) error {
	return UpdateAndLogWithEventsAt(ctx, StateRoot(), id, ev, mutate, extraEvents)
}

// UpdateAndLogWithEventsAt is UpdateAndLogWithEvents with the state root
// supplied by the caller.
func UpdateAndLogWithEventsAt(ctx context.Context, root, id string, ev *StateEvent, mutate func(*SessionState) bool, extraEvents func(*StateEvent) []*StateEvent) error {
	if !IsValidSessionID(id) {
		return fmt.Errorf("invalid session id: %q", id)
	}
	if mutate == nil {
		return errors.New("nil mutate function")
	}
	if root == "" {
		return errors.New("no state root resolved")
	}
	if ev == nil {
		return errors.New("nil state event")
	}
	if ev.Ts.IsZero() {
		ev.Ts = time.Now().UTC()
	}
	return withStateLockContext(ctx, root, id, func() error {
		ss, err := loadOrResetSessionStateLocked(root, id)
		if err != nil {
			return errors.Join(appendSessionEvent(root, id, *ev), err)
		}
		changed := mutate(ss)
		var extras []*StateEvent
		if extraEvents != nil {
			extras = extraEvents(ev)
		}
		appendErr := appendSessionEvent(root, id, *ev)
		for _, extra := range extras {
			if extra == nil {
				appendErr = errors.Join(appendErr, errors.New("nil state event"))
				continue
			}
			appendErr = errors.Join(appendErr, appendSessionEvent(root, id, *extra))
		}
		if !changed {
			return appendErr
		}
		return errors.Join(appendErr, writeSessionStateLocked(root, id, ss))
	})
}

// UpdateAndLogBatch applies a related group of hook events under one state
// lock. Complete log lines remain visible if writing state.json fails. A
// deadline on ctx bounds the wait for the lock, as in UpdateAndLogWithEvents.
func UpdateAndLogBatch(ctx context.Context, id string, events []*StateEvent, mutate func(*SessionState) bool) error {
	return updateAndLogBatchAt(ctx, StateRoot(), id, events, mutate, func(w io.Writer, data []byte) (int, error) {
		return w.Write(data)
	})
}

func updateAndLogBatchAt(ctx context.Context, root, id string, events []*StateEvent, mutate func(*SessionState) bool, writeEvents func(io.Writer, []byte) (int, error)) error {
	if !IsValidSessionID(id) {
		return fmt.Errorf("invalid session id: %q", id)
	}
	if mutate == nil {
		return errors.New("nil mutate function")
	}
	if root == "" {
		return errors.New("no state root resolved")
	}
	for _, ev := range events {
		if ev == nil {
			return errors.New("nil state event")
		}
		if ev.Ts.IsZero() {
			ev.Ts = time.Now().UTC()
		}
	}
	return withStateLockContext(ctx, root, id, func() error {
		ss, err := loadOrResetSessionStateLocked(root, id)
		if err != nil {
			return err
		}
		changed := mutate(ss)
		var eventData bytes.Buffer
		encoder := json.NewEncoder(&eventData)
		var apart []*StateEvent // thinking entries, recorded in thinking.jsonl
		for _, ev := range events {
			visible, thinking := splitThinking(*ev)
			if thinking != nil {
				apart = append(apart, thinking)
			}
			if visible == nil {
				continue
			}
			if err := encoder.Encode(visible); err != nil {
				return fmt.Errorf("encode state event: %w", err)
			}
		}
		defer func() {
			// Best effort, still under the state lock: a thinking block that cannot
			// be written does not fail the hook that carried it.
			for _, ev := range apart {
				_ = appendRotatingJSONLMax(SessionThinkingLogPath(root, id), *ev, ThinkingLogMaxSize)
			}
		}()
		logPath := SessionStateLogPath(root, id)
		var log *os.File
		var oldSize int64
		if eventData.Len() > 0 {
			log, err = os.OpenFile(logPath, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
			if err != nil {
				return fmt.Errorf("open state log: %w", err)
			}
			info, statErr := log.Stat()
			if statErr != nil {
				closeErr := log.Close()
				return errors.Join(fmt.Errorf("stat state log: %w", statErr), closeErr)
			}
			oldSize = info.Size()
		}
		if log != nil {
			data := eventData.Bytes()
			written, writeErr := writeEvents(log, data)
			if writeErr == nil && written != len(data) {
				writeErr = io.ErrShortWrite
			}
			closeErr := log.Close()
			if writeErr != nil {
				writtenBytes := written
				if writtenBytes < 0 {
					writtenBytes = 0
				}
				if writtenBytes > len(data) {
					writtenBytes = len(data)
				}
				completeBytes := 0
				if newline := bytes.LastIndexByte(data[:writtenBytes], '\n'); newline >= 0 {
					completeBytes = newline + 1
				}
				truncateErr := os.Truncate(logPath, oldSize+int64(completeBytes))
				if truncateErr != nil {
					truncateErr = fmt.Errorf("truncate incomplete state event: %w", truncateErr)
				}
				return errors.Join(fmt.Errorf("write state events: %w", writeErr), closeErr, truncateErr)
			}
			if closeErr != nil {
				return fmt.Errorf("close state log: %w", closeErr)
			}
		}
		if changed {
			if err := writeSessionStateLocked(root, id, ss); err != nil {
				return err
			}
		}
		if eventData.Len() > 0 {
			if info, err := os.Stat(logPath); err == nil && info.Size() >= StateJSONLMaxSize {
				if err := os.Rename(logPath, logPath+".1"); err != nil {
					return fmt.Errorf("rotate state log: %w", err)
				}
			} else if err != nil && !errors.Is(err, os.ErrNotExist) {
				return fmt.Errorf("stat state log for rotation: %w", err)
			}
		}
		return nil
	})
}

// MarkSessionObservedAt folds completed turns and stale SessionStart states to
// idle in an existing state.json under root. It never creates state for
// hookless sessions. Callers pass the store root they read from.
func MarkSessionObservedAt(root, id string, now time.Time) (bool, error) {
	if now.IsZero() {
		now = time.Now()
	}
	now = now.UTC()

	changed := false
	err := updateExistingSessionStateAt(root, id, func(ss *SessionState) bool {
		pane, ok := ss.Panes["agent"]
		if !ok {
			return false
		}
		grace := DoneToIdleGrace
		if pane.State == "starting" && pane.LastKind == "SessionStart" {
			grace = StartingToIdleGrace
		} else if pane.State != "done" {
			return false
		}
		if pane.State == "starting" && pane.LastEvent.IsZero() ||
			!pane.LastEvent.IsZero() && now.Sub(pane.LastEvent) < grace {
			return false
		}

		ss.SeenAt = now
		pane.State = "idle"
		pane.WorkingSince = time.Time{}
		ss.Panes["agent"] = pane
		changed = true
		return true
	})
	return changed, err
}

func updateExistingSessionState(id string, mutate func(*SessionState) bool) error {
	return updateExistingSessionStateAt(StateRoot(), id, mutate)
}

func updateExistingSessionStateAt(root, id string, mutate func(*SessionState) bool) error {
	if !IsValidSessionID(id) {
		return fmt.Errorf("invalid session id: %q", id)
	}
	if mutate == nil {
		return errors.New("nil mutate function")
	}
	if root == "" {
		return errors.New("no state root resolved")
	}
	return withStateLock(root, id, func() error {
		ss, err := loadSessionStateAt(root, id)
		if err != nil || ss == nil {
			return err
		}
		if !mutate(ss) {
			return nil
		}
		return writeSessionStateLocked(root, id, ss)
	})
}

func writeSessionStateLocked(root, id string, ss *SessionState) error {
	if ss.SessionID == "" {
		ss.SessionID = id
	}
	if ss.Version == 0 {
		ss.Version = SchemaVersion
	}
	normalizeSessionState(ss)
	if err := ensureSessionStateDir(root, id); err != nil {
		return err
	}
	data, err := json.Marshal(ss)
	if err != nil {
		return fmt.Errorf("marshal session state: %w", err)
	}
	data = append(data, '\n')
	return replaceFile(SessionStatePath(root, id), data, 0o600, "write tmp state", "rename state.json")
}

// InitStartingState seeds state.json with State="starting" / Activity="started"
// for each provided pane (roleName → agentName, e.g. {"agent": "codex"}).
// Skips any pane that already has a non-empty State so the agent's first
// hook (which fires moments later) is never overwritten. This eliminates
// the brief "unknown" the tracker would otherwise render between spawn and
// the SessionStart hook.
func InitStartingState(id string, agentsByRole map[string]string) error {
	if len(agentsByRole) == 0 {
		return nil
	}
	now := time.Now().UTC()
	return UpdateSessionState(id, func(ss *SessionState) bool {
		changed := false
		ss.SeenAt = now
		for role, agentName := range agentsByRole {
			if role == "" || agentName == "" {
				continue
			}
			if pane, ok := ss.Panes[role]; ok && pane.State != "" {
				continue
			}
			ss.Panes[role] = PaneState{
				Role:      role,
				Agent:     agentName,
				State:     "starting",
				Activity:  "started",
				LastKind:  "SessionStart",
				LastEvent: now,
				Seq:       now.UnixNano(),
			}
			changed = true
		}
		return changed
	})
}

// ResetBlockedAgent moves a blocked agent pane back to the state a fresh launch
// seeds ("starting", which folds to idle once nothing follows), as the agent's
// SessionStart hook does, and reports whether it did. Continue uses it on a
// headless worker whose launcher is still running: that launcher records a failed
// turn as blocked and never restarts, so the row would otherwise stay blocked
// after the cause (an expired login) is fixed. Any other state is left alone.
func ResetBlockedAgent(id string, now time.Time) (bool, error) {
	if now.IsZero() {
		now = time.Now()
	}
	now = now.UTC()
	reset := false
	err := updateExistingSessionState(id, func(ss *SessionState) bool {
		pane, ok := ss.Panes["agent"]
		if !ok || pane.State != "blocked" {
			return false
		}
		ClearRunningTools(&pane)
		pane.State, pane.Activity, pane.LastKind = "starting", "started", "SessionStart"
		pane.BlockedSince, pane.BlockedAlerted = time.Time{}, false
		pane.CompactingSince, pane.CompactingTrigger = time.Time{}, ""
		pane.LastEvent, pane.Seq = now, now.UnixNano()
		// The next turn's own status entry must not be skipped as a repeat.
		pane.LastChatStatus = ""
		ss.Panes["agent"] = pane
		ss.SeenAt = now
		reset = true
		return true
	})
	return reset, err
}

func ensureSessionStateDir(root, id string) error {
	dir := SessionStateDir(root, id)
	if _, ok := ensuredSessionStateDirs.Load(dir); ok {
		if info, err := os.Stat(dir); err == nil && info.IsDir() {
			return nil
		}
	}
	if err := EnsurePrivateStateRoot(root); err != nil {
		return fmt.Errorf("create state root: %w", err)
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create session state dir: %w", err)
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return fmt.Errorf("restrict session state dir: %w", err)
	}
	ensuredSessionStateDirs.Store(dir, struct{}{})
	return nil
}
