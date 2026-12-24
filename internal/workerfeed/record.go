//go:build linux || darwin

package workerfeed

import (
	"fmt"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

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
