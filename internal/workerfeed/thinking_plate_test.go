//go:build linux || darwin

package workerfeed

import (
	"os"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// A thinking block is the agent pane's latest line and moves its chat time, as a Claude
// thinking block does, in one state write: the app pulls the feed on that change.
func TestRecordingThinkingSetsThePlateAndChatTime(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	const sessionID = "qm-thinking-plate"
	at := time.Date(2026, 12, 2, 9, 0, 0, 0, time.UTC)
	if err := RecordChatEntryAt(root, sessionID, "report", "visible", at); err != nil {
		t.Fatal(err)
	}
	thought := at.Add(time.Minute)
	if err := RecordChatEntryAt(root, sessionID, KindThinking, "a thought", thought); err != nil {
		t.Fatal(err)
	}
	ss, err := state.LoadSessionStateAt(root, sessionID)
	if err != nil || ss == nil {
		t.Fatalf("load state = %v, %v", ss, err)
	}
	pane := ss.Panes["agent"]
	if !pane.LastChatAt.Equal(thought) || pane.Narration != "a thought" || !pane.NarrationAt.Equal(thought) {
		t.Fatalf("pane = %+v, want the thought as its latest line at its time", pane)
	}
	logged, err := os.ReadFile(state.SessionThinkingLogPath(root, sessionID))
	if err != nil || !strings.Contains(string(logged), "a thought") {
		t.Errorf("the thought is not in the thinking log: %q, %v", logged, err)
	}
}

// A say written after a thought keeps the plate, as a later say keeps it for Claude; the
// thought still moves the chat time.
func TestRecordingThinkingKeepsANewerSayOnThePlate(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	const sessionID = "qm-thinking-say"
	at := time.Date(2026, 12, 2, 9, 0, 0, 0, time.UTC)
	say := at.Add(2 * time.Minute)
	if err := state.UpdateAndLogAt(root, sessionID, &state.StateEvent{Ts: say, Action: "say"}, func(ss *state.SessionState) bool {
		ss.Panes["agent"] = state.PaneState{Role: "agent", Narration: "Running the tests.", NarrationAt: say, LastChatAt: say}
		return true
	}); err != nil {
		t.Fatal(err)
	}
	if err := RecordChatEntryAt(root, sessionID, KindThinking, "an older thought", at.Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	ss, err := state.LoadSessionStateAt(root, sessionID)
	if err != nil || ss == nil {
		t.Fatalf("load state = %v, %v", ss, err)
	}
	pane := ss.Panes["agent"]
	if pane.Narration != "Running the tests." || !pane.NarrationAt.Equal(say) {
		t.Fatalf("the older thought took the plate: %+v", pane)
	}
}

// The writer can record a thought after a later entry; the thought must not move the
// chat time back behind the report.
func TestRecordingALateThoughtKeepsTheChatTime(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	const sessionID = "qm-thinking-late"
	at := time.Date(2026, 12, 2, 9, 0, 0, 0, time.UTC)
	reported := at.Add(2 * time.Minute)
	if err := RecordChatEntryAt(root, sessionID, "report", "Done.", reported); err != nil {
		t.Fatal(err)
	}
	if err := RecordChatEntryAt(root, sessionID, KindThinking, "an older thought", at.Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	ss, err := state.LoadSessionStateAt(root, sessionID)
	if err != nil || ss == nil {
		t.Fatalf("load state = %v, %v", ss, err)
	}
	if pane := ss.Panes["agent"]; !pane.LastChatAt.Equal(reported) {
		t.Fatalf("the late thought moved the chat time back to %v, want %v", pane.LastChatAt, reported)
	}
}
