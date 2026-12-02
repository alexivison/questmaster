package workerfeed

import (
	"fmt"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func fileSize(t *testing.T, path string) int64 {
	t.Helper()
	info, err := os.Stat(path)
	if os.IsNotExist(err) {
		return 0
	}
	if err != nil {
		t.Fatal(err)
	}
	return info.Size()
}

// Thinking is recorded in its own log, so a worker that thinks a lot leaves
// state.jsonl, the app's first-load tail and the on-disk history of visible
// entries exactly as they would be without it.
func TestThinkingTakesNoBytesFromTheVisibleLog(t *testing.T) {
	t.Parallel()
	with, without := t.TempDir(), t.TempDir()
	createMasterAndWorkers(t, with, "qm-master", "qm-w1")
	createMasterAndWorkers(t, without, "qm-master", "qm-w1")

	const visible = 30
	block := CapText(strings.Repeat("thinking about the next step. ", 60)) // the capped size, 1,500 characters
	for i := 0; i < visible; i++ {
		at := time.Unix(int64(100*i+1), 0)
		appendEvent(t, with, "qm-w1", chatEvent("say", fmt.Sprintf("visible %d", i), at))
		appendEvent(t, without, "qm-w1", chatEvent("say", fmt.Sprintf("visible %d", i), at))
		// Enough thinking to rotate its own log several times, as the hook records it:
		// one event per completed block with nothing else on it.
		for j := 0; j < 15; j++ {
			appendEvent(t, with, "qm-w1", state.StateEvent{
				Ts: at.Add(time.Duration(j+1) * time.Second), Action: "thinking",
				Fields: map[string]interface{}{"chat_entries": []interface{}{
					map[string]interface{}{"chat_kind": KindThinking, "chat_text": block},
				}},
			})
		}
	}

	if got, want := fileSize(t, state.SessionStateLogPath(with, "qm-w1")), fileSize(t, state.SessionStateLogPath(without, "qm-w1")); got != want {
		t.Fatalf("state.jsonl is %d bytes with thinking and %d without: thinking took bytes from it", got, want)
	}
	if _, err := os.Stat(state.SessionStateLogPath(with, "qm-w1") + ".1"); !os.IsNotExist(err) {
		t.Fatalf("thinking rotated state.jsonl: %v", err)
	}

	// The thinking log keeps to its own cap: two files of at most the cap plus a line.
	const line = 4 << 10
	for _, path := range []string{state.SessionThinkingLogPath(with, "qm-w1"), state.SessionThinkingLogPath(with, "qm-w1") + ".1"} {
		if size := fileSize(t, path); size > state.ThinkingLogMaxSize+line {
			t.Fatalf("%s is %d bytes, over its %d cap", path, size, state.ThinkingLogMaxSize)
		}
	}
	if fileSize(t, state.SessionThinkingLogPath(with, "qm-w1")) == 0 {
		t.Fatal("no thinking was recorded")
	}
	if _, err := os.Stat(state.SessionThinkingLogPath(with, "qm-w1") + ".1"); err != nil {
		t.Fatalf("the thinking log never rotated, so its cap was not exercised: %v", err)
	}

	// The app's first load and the default history are the same as without thinking.
	gotFeed, err := ReadSinceWithVisibleWorkers(with, "qm-master", nil, []string{"qm-w1"})
	if err != nil {
		t.Fatal(err)
	}
	wantFeed, err := ReadSinceWithVisibleWorkers(without, "qm-master", nil, []string{"qm-w1"})
	if err != nil {
		t.Fatal(err)
	}
	if len(gotFeed.Entries) != visible || len(gotFeed.Entries) != len(wantFeed.Entries) {
		t.Fatalf("first load = %d entries, want the %d visible ones (%d without thinking)", len(gotFeed.Entries), visible, len(wantFeed.Entries))
	}
	gotHistory, err := ReadHistory(with, "qm-master", "qm-w1", "", MaxLimit)
	if err != nil {
		t.Fatal(err)
	}
	if len(gotHistory.Entries) != visible || gotHistory.NextBefore != "" {
		t.Fatalf("history = %d entries, next %q; want the %d visible ones", len(gotHistory.Entries), gotHistory.NextBefore, visible)
	}

	// Opting in merges the thinking that is still kept, in time order.
	opted, err := ReadHistoryWithThinking(with, "qm-master", "qm-w1", "", MaxLimit)
	if err != nil {
		t.Fatal(err)
	}
	thinking := 0
	for i, entry := range opted.Entries {
		if entry.Kind == KindThinking {
			thinking++
		}
		if i > 0 && entry.Timestamp.Before(opted.Entries[i-1].Timestamp) {
			t.Fatalf("opt-in history is out of order at %d", i)
		}
	}
	if thinking == 0 {
		t.Fatal("opt-in history has no thinking")
	}
}

// A thinking entry that rides on an event with other content is split from it:
// the rest stays in state.jsonl, the thinking goes to thinking.jsonl.
func TestAnEventWithThinkingAndOtherEntriesIsSplit(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	at := time.Unix(10, 0)
	event := state.StateEvent{Ts: at, Activity: "Reading", Fields: map[string]interface{}{
		"chat_entries": []interface{}{
			map[string]interface{}{"chat_kind": "say", "chat_text": "shown"},
			map[string]interface{}{"chat_kind": KindThinking, "chat_text": "kept apart"},
		},
	}}
	appendEvent(t, root, "qm-w1", event)
	events, err := os.ReadFile(state.SessionStateLogPath(root, "qm-w1"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(events), "shown") || strings.Contains(string(events), "kept apart") {
		t.Fatalf("state.jsonl = %s", events)
	}
	apart, err := os.ReadFile(state.SessionThinkingLogPath(root, "qm-w1"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(apart), "kept apart") || strings.Contains(string(apart), "shown") {
		t.Fatalf("thinking.jsonl = %s", apart)
	}
}
