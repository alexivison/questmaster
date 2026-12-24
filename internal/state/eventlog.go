//go:build linux || darwin

package state

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// StateJSONLMaxSize is the rotation threshold for state.jsonl. When the
// file exceeds this size, the writer rotates it to state.jsonl.1 and
// starts a fresh log. One historical file is kept.
const StateJSONLMaxSize = 1 << 20 // 1 MiB

// StateEvent is one line of state.jsonl. Free-form fields beyond the
// fixed columns belong in Fields so consumers parsing the log don't have
// to keep up with a moving schema.
type StateEvent struct {
	Ts        time.Time              `json:"ts"`
	Agent     string                 `json:"agent"`
	AgentID   string                 `json:"agent_id,omitempty"`
	AgentType string                 `json:"agent_type,omitempty"`
	Role      string                 `json:"role,omitempty"`
	Action    string                 `json:"action"`
	State     string                 `json:"state,omitempty"`
	Activity  string                 `json:"activity,omitempty"`
	Tool      string                 `json:"tool,omitempty"`
	Kind      string                 `json:"kind,omitempty"`
	Fields    map[string]interface{} `json:"fields,omitempty"`
}

// AppendStateEventAt appends to state.jsonl under the given state root and
// rotates the file when it crosses StateJSONLMaxSize. The state root must
// already exist (the session-state directory is created lazily). Rotation drops
// the previous .1 file, so only one rolled file is retained on disk.
func AppendStateEventAt(root, id string, ev StateEvent) error {
	if !IsValidSessionID(id) {
		return fmt.Errorf("invalid session id: %q", id)
	}
	if root == "" {
		return errors.New("no state root resolved")
	}
	return appendStateEventAt(root, id, ev)
}

func appendStateEventAt(root, id string, ev StateEvent) error {
	if err := ensureSessionStateDir(root, id); err != nil {
		return err
	}
	if ev.Ts.IsZero() {
		ev.Ts = time.Now().UTC()
	}
	return withFileLock(SessionStateLockPath(root, id), func() error {
		return appendSessionEvent(root, id, ev)
	})
}

func appendRotatingJSONL(path string, ev StateEvent) error {
	return appendRotatingJSONLMax(path, ev, StateJSONLMaxSize)
}

func appendRotatingJSONLMax(path string, ev StateEvent, max int64) error {
	data, err := json.Marshal(ev)
	if err != nil {
		return fmt.Errorf("encode state event: %w", err)
	}
	return appendRotatingLineMax(path, append(data, '\n'), max)
}

// ChatKindThinking is the chat_kind of a completed thinking or reasoning block.
const ChatKindThinking = "thinking"

// ThinkingLogMaxSize is the rotation threshold for thinking.jsonl, which holds
// the thinking blocks apart from state.jsonl so they never take its bytes. One
// rolled file is kept, like state.jsonl.
const ThinkingLogMaxSize = 256 << 10

// SessionThinkingLogPath returns the thinking.jsonl path for the session.
func SessionThinkingLogPath(root, id string) string {
	return filepath.Join(SessionStateDir(root, id), "thinking.jsonl")
}

// splitThinking separates the thinking entries of an event from the rest. visible
// is what state.jsonl records: nil when the event held nothing but thinking.
// thinking is what thinking.jsonl records: nil when there was none.
func splitThinking(ev StateEvent) (visible, thinking *StateEvent) {
	raw, _ := ev.Fields["chat_entries"].([]interface{})
	var keep, hidden []interface{}
	for _, item := range raw {
		if entry, ok := item.(map[string]interface{}); ok && entry["chat_kind"] == ChatKindThinking {
			hidden = append(hidden, item)
		} else {
			keep = append(keep, item)
		}
	}
	if len(hidden) == 0 {
		return &ev, nil
	}
	apart := ev
	apart.State, apart.Activity, apart.Tool, apart.Kind = "", "", "", ""
	apart.Fields = map[string]interface{}{"chat_entries": hidden}
	fields := make(map[string]interface{}, len(ev.Fields))
	for k, v := range ev.Fields {
		fields[k] = v
	}
	if len(keep) > 0 {
		fields["chat_entries"] = keep
	} else {
		delete(fields, "chat_entries")
	}
	ev.Fields = fields
	if len(fields) == 0 && ev.State == "" && ev.Activity == "" && ev.Tool == "" && ev.Kind == "" {
		return nil, &apart
	}
	return &ev, &apart
}

// appendSessionEvent appends an event to the session's logs: state.jsonl for
// what the Worker Log shows, thinking.jsonl for its thinking entries. The caller
// holds the state lock.
func appendSessionEvent(root, id string, ev StateEvent) error {
	visible, thinking := splitThinking(ev)
	var err error
	if visible != nil {
		err = appendRotatingJSONL(SessionStateLogPath(root, id), *visible)
	}
	if thinking != nil {
		err = errors.Join(err, appendRotatingJSONLMax(SessionThinkingLogPath(root, id), *thinking, ThinkingLogMaxSize))
	}
	return err
}

// AppendHookError appends one timestamped line to the session's
// hook-errors.log. Agents discard a hook's stderr, so this file is where a
// failed hook leaves its trace when the session state directory exists. It
// does not create that directory, which may have been deleted with the session.
// It takes no state lock, so a hook that timed out waiting for that lock can
// still log, and it rotates like state.jsonl.
func AppendHookError(id, text string) error {
	return AppendHookErrorAt(StateRoot(), id, text)
}

// AppendHookErrorAt is AppendHookError with the state root supplied by the
// caller.
func AppendHookErrorAt(root, id, text string) error {
	if !IsValidSessionID(id) {
		return fmt.Errorf("invalid session id: %q", id)
	}
	if root == "" {
		return errors.New("no state root resolved")
	}
	line := time.Now().UTC().Format(time.RFC3339Nano) + " " + strings.TrimRight(text, "\n") + "\n"
	return appendRotatingLine(SessionHookErrorLogPath(root, id), []byte(line))
}

// appendRotatingLine appends data to path and rotates the file to path.1 once
// it reaches StateJSONLMaxSize, keeping one rolled file.
func appendRotatingLine(path string, data []byte) error {
	return appendRotatingLineMax(path, data, StateJSONLMaxSize)
}

// appendRotatingLineMax is appendRotatingLine with the rotation threshold given.
func appendRotatingLineMax(path string, data []byte, max int64) error {
	f, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	if err != nil {
		return fmt.Errorf("open state log: %w", err)
	}
	defer f.Close()
	// Check the rotation threshold from the open fd (fstat) rather than a
	// separate os.Stat of the same path. When over the threshold, close this
	// handle, rotate, and reopen the fresh file so the append lands in it.
	if info, err := f.Stat(); err == nil && info.Size() >= max {
		f.Close()
		_ = os.Remove(path + ".1")
		_ = os.Rename(path, path+".1")
		f, err = os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
		if err != nil {
			return fmt.Errorf("open state log: %w", err)
		}
		defer f.Close()
	}
	if _, err := f.Write(data); err != nil {
		return fmt.Errorf("write state event: %w", err)
	}
	return nil
}
