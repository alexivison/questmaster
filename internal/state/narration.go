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
