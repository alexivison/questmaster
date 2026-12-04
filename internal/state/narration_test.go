package state

import (
	"strings"
	"testing"
	"time"
)

func TestCapNarrationJoinsWordsAndCutsLongLines(t *testing.T) {
	t.Parallel()
	if got := CapNarration("  one\n two\tthree "); got != "one two three" {
		t.Errorf("CapNarration = %q, want the words joined by single spaces", got)
	}
	long := strings.Repeat("word ", 60) // 299 runes once joined
	got := CapNarration(long)
	if n := len([]rune(got)); n != narrationRunes || !strings.HasSuffix(got, "...") {
		t.Errorf("CapNarration kept %d runes (%q), want %d ending in an ellipsis", n, got, narrationRunes)
	}
}

// The writer can record a thought after a later entry, so a late thought neither
// takes the plate from a newer line nor moves the chat time back.
func TestNoteThinkingNeverMovesThePlateOrTheChatTimeBack(t *testing.T) {
	t.Parallel()
	said := time.Date(2026, 12, 2, 9, 2, 0, 0, time.UTC)
	ss := &SessionState{Panes: map[string]PaneState{
		"agent": {Role: "agent", Narration: "Running the tests.", NarrationAt: said, LastChatAt: said},
	}}
	late := said.Add(-time.Minute)
	NoteThinking(ss, "a late thought", late, late)
	if pane := ss.Panes["agent"]; pane.Narration != "Running the tests." || !pane.NarrationAt.Equal(said) || !pane.LastChatAt.Equal(said) {
		t.Fatalf("a late thought moved the plate or the chat time back: %+v", pane)
	}
	newer := said.Add(time.Minute)
	NoteThinking(ss, "a newer thought", newer, newer)
	if pane := ss.Panes["agent"]; pane.Narration != "a newer thought" || !pane.NarrationAt.Equal(newer) || !pane.LastChatAt.Equal(newer) {
		t.Fatalf("a newer thought did not take the plate and the chat time: %+v", pane)
	}
}
