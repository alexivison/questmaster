package state

import (
	"strings"
	"time"
)

// narrationRunes is how much of a line a plate shows.
const narrationRunes = 180

// CapNarration is the text a plate shows for a line: its words joined by single
// spaces, cut to narrationRunes runes with an ellipsis.
func CapNarration(text string) string {
	line := strings.Join(strings.Fields(text), " ")
	if runes := []rune(line); len(runes) > narrationRunes {
		return string(runes[:narrationRunes-3]) + "..."
	}
	return line
}

// LastMessageRunes bounds the latest assistant text hook state keeps, in full for a
// reader that asks for it (the serve last_message topic).
const LastMessageRunes = 32000

// LastMessagePreviewRunes bounds the latest assistant text a tracker row carries.
const LastMessagePreviewRunes = 1000

// CapLastMessage is the text hook state keeps for the agent's latest assistant
// text: trimmed, line breaks kept (as \n), cut to LastMessageRunes runes with an
// ellipsis.
func CapLastMessage(text string) string {
	text = strings.TrimSpace(strings.ReplaceAll(strings.ReplaceAll(text, "\r\n", "\n"), "\r", "\n"))
	return capRunes(text, LastMessageRunes)
}

// LastMessagePreview is the stored text cut to LastMessagePreviewRunes runes with an
// ellipsis: what a tracker row carries.
func LastMessagePreview(text string) string {
	return capRunes(text, LastMessagePreviewRunes)
}

func capRunes(text string, limit int) string {
	if runes := []rune(text); len(runes) > limit {
		return string(runes[:limit-3]) + "..."
	}
	return text
}

// NoteThinking records a thinking block on the agent pane as a Claude thinking
// block does: the block becomes the latest line unless a line written after it (a
// say, at a later time than at) still holds the plate, and ts moves the chat time
// forward. The writer can record a block after a later entry, so neither moves back.
// The caller redacts text.
func NoteThinking(ss *SessionState, text string, ts, at time.Time) {
	pane, ok := ss.Panes["agent"]
	if !ok {
		pane = PaneState{Role: "agent"}
	}
	if ts.After(pane.LastChatAt) {
		pane.LastChatAt = ts
	}
	if at.After(pane.NarrationAt) {
		pane.Narration, pane.NarrationAt = CapNarration(text), at
	}
	ss.Panes["agent"] = pane
}
