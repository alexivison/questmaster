//go:build linux || darwin

package workerfeed

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func thinkingEvent(text string, at time.Time) state.StateEvent {
	return state.StateEvent{Ts: at, Action: "thinking", Fields: map[string]interface{}{
		"chat_entries": []interface{}{map[string]interface{}{"chat_kind": KindThinking, "chat_text": text}},
	}}
}

func entriesOfKind(entries []Entry, kind string) []Entry {
	var out []Entry
	for _, entry := range entries {
		if entry.Kind == kind {
			out = append(out, entry)
		}
	}
	return out
}

func entryTexts(entries []Entry) []string {
	texts := make([]string, 0, len(entries))
	for _, entry := range entries {
		texts = append(texts, entry.Text)
	}
	return texts
}

// Claude, Pi and Codex each record thinking their own way, and all three end up in
// thinking.jsonl, so one read carries all three to the app, each worker with its own
// thinking cursor, while a read that does not ask for thinking is what it always was.
func TestReadSinceWithThinkingCarriesClaudePiAndCodex(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-claude", "qm-pi", "qm-codex")
	at := time.Unix(100, 0)

	// Claude: the hook puts a thinking block and a text block on one event.
	appendEvent(t, root, "qm-claude", state.StateEvent{Ts: at, Action: "tool_start", Fields: map[string]interface{}{
		"chat_entries": []interface{}{
			map[string]interface{}{"chat_kind": KindThinking, "chat_text": "claude thinks"},
			map[string]interface{}{"chat_kind": "say", "chat_text": "claude says"},
		},
	}})
	// Pi: the extension forwards a completed thinking block as an event of its own.
	appendEvent(t, root, "qm-pi", thinkingEvent("pi thinks", at.Add(time.Second)))
	appendEvent(t, root, "qm-pi", chatEvent("say", "pi says", at.Add(2*time.Second)))
	// Codex: the launcher records a reasoning summary through the feed.
	if err := RecordChatEntryAt(root, "qm-codex", KindThinking, "codex thinks", at.Add(3*time.Second)); err != nil {
		t.Fatal(err)
	}
	if err := RecordChatEntryAt(root, "qm-codex", "message", "codex says", at.Add(4*time.Second)); err != nil {
		t.Fatal(err)
	}

	visible := []string{"qm-claude", "qm-pi", "qm-codex"}
	got, err := ReadSinceWithThinking(root, "qm-master", nil, nil, visible)
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"claude thinks", "pi thinks", "codex thinks"}; !slices.Equal(entryTexts(entriesOfKind(got.Entries, KindThinking)), want) {
		t.Fatalf("thinking entries = %v, want one from each harness %v", entryTexts(entriesOfKind(got.Entries, KindThinking)), want)
	}
	if want := []string{"claude says", "pi says"}; !slices.Equal(entryTexts(entriesOfKind(got.Entries, "say")), want) {
		t.Fatalf("say entries = %v, want %v", entryTexts(entriesOfKind(got.Entries, "say")), want)
	}
	for i := 1; i < len(got.Entries); i++ {
		if got.Entries[i].Timestamp.Before(got.Entries[i-1].Timestamp) {
			t.Fatalf("entries out of order at %d: %#v", i, got.Entries)
		}
	}
	for _, id := range visible {
		if got.ThinkingCursors[id].FileID == "" || got.ThinkingCursors[id].Offset == 0 {
			t.Fatalf("thinking cursor for %s = %#v, want a position in its thinking log", id, got.ThinkingCursors[id])
		}
		if got.Cursors[id].FileID == got.ThinkingCursors[id].FileID {
			t.Fatalf("%s: the state and thinking cursors name one file %q", id, got.ThinkingCursors[id].FileID)
		}
	}

	// A read that does not ask is unchanged: no thinking, no thinking cursors, the same state cursors.
	plain, err := ReadSinceWithVisibleWorkers(root, "qm-master", nil, visible)
	if err != nil {
		t.Fatal(err)
	}
	if plain.ThinkingCursors != nil || len(entriesOfKind(plain.Entries, KindThinking)) != 0 {
		t.Fatalf("a read without thinking returned %#v", plain)
	}
	for _, id := range visible {
		if plain.Cursors[id] != got.Cursors[id] {
			t.Fatalf("%s: state cursor %#v differs from the thinking read's %#v", id, plain.Cursors[id], got.Cursors[id])
		}
	}

	// Sending the cursors back reads nothing again, and what comes next is only new.
	appendEvent(t, root, "qm-claude", thinkingEvent("claude thinks again", at.Add(5*time.Second)))
	next, err := ReadSinceWithThinking(root, "qm-master", got.Cursors, got.ThinkingCursors, visible)
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"claude thinks again"}; !slices.Equal(entryTexts(next.Entries), want) {
		t.Fatalf("incremental entries = %v, want only %v", entryTexts(next.Entries), want)
	}
	if next.Cursors["qm-claude"] != got.Cursors["qm-claude"] {
		t.Fatalf("a thinking-only change moved the state cursor: %#v -> %#v", got.Cursors["qm-claude"], next.Cursors["qm-claude"])
	}
}

// Each pull of the thinking log is bounded like one of the state log, however much
// thinking a worker has written: a page of thinking, has_more while more is left, and
// every entry exactly once and in order across the pages.
func TestReadSinceWithThinkingPagesABacklogWithBoundedReads(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	visible := []string{"qm-w1"}
	appendEvent(t, root, "qm-w1", thinkingEvent("first", time.Unix(1, 0)))
	first, err := ReadSinceWithThinking(root, "qm-master", nil, nil, visible)
	if err != nil {
		t.Fatal(err)
	}
	if len(first.Entries) != 1 || first.HasMore["qm-w1"] {
		t.Fatalf("first read = %#v, want the one entry and nothing more", first)
	}

	// Written straight to the file: the append path rotates at its own cap, and this is
	// the backlog of a poll that fell far behind, several times maxIncrementalRead.
	const backlog = 800
	block := CapText(strings.Repeat("a thought about the next step. ", 60)) // the capped size, 1,500 characters
	var data []byte
	for i := 0; i < backlog; i++ {
		data = append(data, mustMarshalEvent(thinkingEvent(fmt.Sprintf("%04d %s", i, block), time.Unix(int64(i+2), 0)))...)
	}
	f, err := os.OpenFile(state.SessionThinkingLogPath(root, "qm-w1"), os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.Write(data); err != nil {
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}

	cursors, thinkingCursors := first.Cursors, first.ThinkingCursors
	var seen []string
	pages := 0
	for {
		page, err := ReadSinceWithThinking(root, "qm-master", cursors, thinkingCursors, visible)
		if err != nil {
			t.Fatal(err)
		}
		pages++
		bytesInPage := 0
		for _, entry := range page.Entries {
			bytesInPage += len(entry.Text)
			seen = append(seen, entry.Text[:4])
		}
		// A page reads at most maxIncrementalRead bytes of the log, and an entry is its text plus some JSON.
		if bytesInPage > maxIncrementalRead {
			t.Fatalf("page %d carries %d bytes of text, over the %d read bound", pages, bytesInPage, maxIncrementalRead)
		}
		cursors, thinkingCursors = page.Cursors, page.ThinkingCursors
		if !page.HasMore["qm-w1"] {
			break
		}
		if pages > 20 {
			t.Fatal("a backlog never ended")
		}
	}
	if pages < 3 {
		t.Fatalf("read the %d-entry backlog in %d pages, want it split into bounded pages", backlog, pages)
	}
	if len(seen) != backlog {
		t.Fatalf("got %d entries across the pages, want %d", len(seen), backlog)
	}
	for i, id := range seen {
		if id != fmt.Sprintf("%04d", i) {
			t.Fatalf("entry %d is %q: lost, repeated or out of order", i, id)
		}
	}
}

// A first load counts thinking against the same budget as the other entries, so a worker with a
// great deal of thinking cannot send more than the Worker Log keeps, hidden workers the smaller one.
func TestReadSinceWithThinkingFirstLoadKeepsTheNewestWithinTheBudget(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	for i := 0; i < 300; i++ {
		appendEvent(t, root, "qm-w1", chatEvent("say", fmt.Sprintf("say %d", i), time.Unix(int64(i+1), 0)))
	}
	for i := 0; i < 300; i++ {
		appendEvent(t, root, "qm-w1", thinkingEvent(fmt.Sprintf("thought %d", i), time.Unix(int64(301+i), 0)))
	}

	visible, err := ReadSinceWithThinking(root, "qm-master", nil, nil, []string{"qm-w1"})
	if err != nil {
		t.Fatal(err)
	}
	if len(visible.Entries) != InitialEntryLimit {
		t.Fatalf("visible first load = %d entries, want the %d budget", len(visible.Entries), InitialEntryLimit)
	}
	if got := len(entriesOfKind(visible.Entries, KindThinking)); got != 300 {
		t.Fatalf("thinking in the first load = %d, want all 300 of the newest", got)
	}
	if first := visible.Entries[0]; first.Kind != "say" || first.Text != "say 200" {
		t.Fatalf("oldest kept entry = %#v, want say 200: the budget keeps the newest", first)
	}

	hidden, err := ReadSinceWithThinking(root, "qm-master", nil, nil, []string{})
	if err != nil {
		t.Fatal(err)
	}
	if len(hidden.Entries) != InitialHiddenEntryLimit || len(entriesOfKind(hidden.Entries, KindThinking)) != InitialHiddenEntryLimit {
		t.Fatalf("hidden first load = %d entries (%d thinking), want the %d hidden budget, all thinking", len(hidden.Entries), len(entriesOfKind(hidden.Entries, KindThinking)), InitialHiddenEntryLimit)
	}
}

// The thinking log rotates on its own cap. A thinking cursor on the log that has become
// thinking.jsonl.1 carries on there and then in the new file, losing nothing.
func TestReadSinceWithThinkingFollowsRotation(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	visible := []string{"qm-w1"}
	appendEvent(t, root, "qm-w1", thinkingEvent("0000 start", time.Unix(1, 0)))
	first, err := ReadSinceWithThinking(root, "qm-master", nil, nil, visible)
	if err != nil {
		t.Fatal(err)
	}

	// Enough, as the hooks record it, to roll the log once.
	block := CapText(strings.Repeat("a thought about the next step. ", 60))
	const written = 200
	for i := 1; i <= written; i++ {
		appendEvent(t, root, "qm-w1", thinkingEvent(fmt.Sprintf("%04d %s", i, block), time.Unix(int64(i+1), 0)))
	}
	if _, err := os.Stat(state.SessionThinkingLogPath(root, "qm-w1") + ".1"); err != nil {
		t.Fatalf("the thinking log never rotated: %v", err)
	}

	cursors, thinkingCursors := first.Cursors, first.ThinkingCursors
	var seen []string
	for pages := 0; pages < 20; pages++ {
		page, err := ReadSinceWithThinking(root, "qm-master", cursors, thinkingCursors, visible)
		if err != nil {
			t.Fatal(err)
		}
		for _, entry := range page.Entries {
			seen = append(seen, entry.Text[:4])
		}
		cursors, thinkingCursors = page.Cursors, page.ThinkingCursors
		if !page.HasMore["qm-w1"] {
			break
		}
	}
	if len(seen) != written {
		t.Fatalf("read %d entries across the rotation, want %d", len(seen), written)
	}
	for i, id := range seen {
		if id != fmt.Sprintf("%04d", i+1) {
			t.Fatalf("entry %d is %q: lost, repeated or out of order", i, id)
		}
	}
}

// A thinking log that cannot be read is an error for that worker and leaves its cursor where it
// was. It does not take the worker's other entries, or another worker's thinking, with it.
func TestReadSinceWithThinkingUnreadableLogKeepsTheRest(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1", "qm-w2")
	appendEvent(t, root, "qm-w1", chatEvent("say", "w1 says", time.Unix(1, 0)))
	appendEvent(t, root, "qm-w2", thinkingEvent("w2 thinks", time.Unix(2, 0)))
	// A directory where w1's thinking log should be.
	if err := os.MkdirAll(filepath.Join(state.SessionThinkingLogPath(root, "qm-w1")), 0o700); err != nil {
		t.Fatal(err)
	}
	old := Cursor{Offset: 12, FileID: "unchanged"}

	got, err := ReadSinceWithThinking(root, "qm-master", nil, map[string]Cursor{"qm-w1": old}, []string{"qm-w1", "qm-w2"})
	if err != nil {
		t.Fatal(err)
	}
	if got.ThinkingCursors["qm-w1"] != old {
		t.Fatalf("thinking cursor = %#v, want it left at %#v", got.ThinkingCursors["qm-w1"], old)
	}
	if !strings.HasPrefix(got.Errors["qm-w1"], "thinking: ") || got.Errors["qm-w2"] != "" {
		t.Fatalf("errors = %#v, want a thinking error for w1 only", got.Errors)
	}
	if want := []string{"w1 says", "w2 thinks"}; !slices.Equal(entryTexts(got.Entries), want) {
		t.Fatalf("entries = %v, want w1's say and w2's thinking despite the error: %v", entryTexts(got.Entries), want)
	}
	if got.Cursors["qm-w1"].FileID == "" {
		t.Fatalf("state cursor = %#v, want it advanced past the say", got.Cursors["qm-w1"])
	}
}

// A thinking log that appears after the first read is read from its start, as a first load.
func TestReadSinceWithThinkingLogCreatedAfterTheFirstRead(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	visible := []string{"qm-w1"}
	appendEvent(t, root, "qm-w1", chatEvent("say", "before", time.Unix(1, 0)))
	first, err := ReadSinceWithThinking(root, "qm-master", nil, nil, visible)
	if err != nil {
		t.Fatal(err)
	}
	if first.ThinkingCursors["qm-w1"].FileID != "" {
		t.Fatalf("thinking cursor = %#v with no thinking log, want it empty", first.ThinkingCursors["qm-w1"])
	}

	appendEvent(t, root, "qm-w1", thinkingEvent("late thought", time.Unix(2, 0)))
	next, err := ReadSinceWithThinking(root, "qm-master", first.Cursors, first.ThinkingCursors, visible)
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"late thought"}; !slices.Equal(entryTexts(next.Entries), want) || next.ThinkingCursors["qm-w1"].FileID == "" {
		t.Fatalf("entries = %v, thinking cursor %#v, want the thought and a cursor in its log", entryTexts(next.Entries), next.ThinkingCursors["qm-w1"])
	}
}
