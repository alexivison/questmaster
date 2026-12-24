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
	pane.NoteLatestThinking(text, at)
	ss.Panes["agent"] = pane
}

// TurnRunning reports whether the agent is in the middle of a turn: working, or
// waiting on the user.
func (p PaneState) TurnRunning() bool {
	return p.State == "working" || p.State == "blocked"
}

// NoteLatestThinking keeps the running turn's newest thinking, for LatestMessage. A
// block that arrives after the turn ended is not kept. The caller redacts text.
func (p *PaneState) NoteLatestThinking(text string, at time.Time) {
	if p.TurnRunning() && at.After(p.LastThinkingAt) {
		p.LastThinking, p.LastThinkingAt = CapLastMessage(text), at
	}
}

// ClearEndedThinking drops the thinking once no turn runs, so the turn's reply, or the
// last thing it said, is the latest message again.
func (p *PaneState) ClearEndedThinking() {
	if !p.TurnRunning() {
		p.LastThinking, p.LastThinkingAt = "", time.Time{}
	}
}

// LatestMessage is what a reader shows as the agent's latest message: the newest of
// what it said and, while its turn runs, what it thought. final says the text is the
// turn's reply; thinking never is.
func (p PaneState) LatestMessage() (text string, at time.Time, final bool) {
	if p.TurnRunning() && p.LastThinking != "" && p.LastThinkingAt.After(p.LastMessageAt) {
		return p.LastThinking, p.LastThinkingAt, false
	}
	return p.LastMessage, p.LastMessageAt, p.LastMessageFinal
}
