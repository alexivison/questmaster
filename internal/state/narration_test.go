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

// While a turn runs the newest of what the agent said and thought is its latest message;
// once it ends only what it said is.
func TestLatestMessageIsTheNewestOfSaidAndThoughtWhileTheTurnRuns(t *testing.T) {
	t.Parallel()
	said := time.Date(2026, 12, 24, 9, 0, 0, 0, time.UTC)
	before, after := said.Add(-time.Minute), said.Add(time.Minute)
	for _, tc := range []struct {
		name, state string
		message     string
		final       bool
		thoughtAt   time.Time
		wantText    string
		wantFinal   bool
	}{
		{"a thought with nothing said", "working", "", false, after, "a\n\nthought", false},
		{"a newer thought than the last turn's reply", "working", "said", true, after, "a\n\nthought", false},
		{"a newer thought while waiting on the user", "blocked", "said", false, after, "a\n\nthought", false},
		{"an older thought", "working", "said", false, before, "said", false},
		{"a thought once the turn is done", "done", "said", true, after, "said", true},
		{"a thought once the turn was cut short", "idle", "said", false, after, "said", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			pane := PaneState{State: "working"}
			if tc.message != "" {
				pane.LastMessage, pane.LastMessageAt, pane.LastMessageFinal = tc.message, said, tc.final
			}
			pane.NoteLatestThinking("a\n\nthought", tc.thoughtAt)
			pane.State = tc.state
			if text, _, final := pane.LatestMessage(); text != tc.wantText || final != tc.wantFinal {
				t.Fatalf("latest = %q final %t, want %q final %t", text, final, tc.wantText, tc.wantFinal)
			}
			pane.ClearEndedThinking()
			if kept := pane.LastThinking != ""; kept != pane.TurnRunning() {
				t.Fatalf("thinking kept = %t in state %q", kept, pane.State)
			}
		})
	}
	ended := PaneState{State: "done"}
	ended.NoteLatestThinking("late", after)
	if ended.LastThinking != "" {
		t.Fatal("a thought that arrived after the turn ended was kept")
	}
}
