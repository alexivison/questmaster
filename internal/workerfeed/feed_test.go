//go:build linux || darwin

package workerfeed

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func TestCapText(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name string
		in   string
		want string
	}{
		{name: "three paragraphs", in: "one\n\ntwo\n\nthree\n\nfour", want: "one\n\ntwo\n\nthree"},
		{name: "multibyte ceiling", in: strings.Repeat("猫", maxTextChars+20), want: strings.Repeat("猫", maxTextChars)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			got := CapText(tc.in)
			if got != tc.want {
				t.Fatalf("CapText length/end = %d/%q", len([]rune(got)), got[len(got)-3:])
			}
		})
	}
}

func TestDeriveWorkerEventIsStateless(t *testing.T) {
	t.Parallel()
	event := state.StateEvent{Ts: time.Unix(1, 0), Activity: "Bash: safe summary", Fields: map[string]interface{}{
		"chat_entries": []interface{}{
			map[string]interface{}{"chat_kind": "action", "chat_text": "Bash"},
			map[string]interface{}{"chat_kind": "status", "chat_text": "working"},
			map[string]interface{}{"chat_kind": "instructions", "chat_text": "fix the bug"},
			map[string]interface{}{"chat_kind": "summon", "chat_text": "Explore"},
			map[string]interface{}{"chat_kind": "dismiss", "chat_text": "Explore"},
		},
	}}
	got := deriveWorkerEvent(worker{id: "qm-w1", title: "Worker"}, "1:2", 64, event)
	if len(got) != 5 || got[0].Kind != "action" || got[0].Summary != "Bash: safe summary" || got[1].Text != "working" || got[2].Kind != "instructions" || got[3].Kind != "summon" || got[4].Kind != "dismiss" {
		t.Fatalf("derived entries = %#v", got)
	}
	if got := renderEntry(got[2], false); got != "[Instructions] fix the bug" {
		t.Fatalf("rendered instructions = %q", got)
	}
}

func TestReadSinceRotationAndBoundedTail(t *testing.T) {
	t.Parallel()

	t.Run("continues through the retained rotated file", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		createMasterAndWorkers(t, root, "qm-master", "qm-w1")
		appendEvent(t, root, "qm-w1", chatEvent("status", "working", time.Unix(1, 0)))
		first, err := ReadSince(root, "qm-master", nil)
		if err != nil {
			t.Fatal(err)
		}
		cursor := first.Cursors["qm-w1"]
		appendEvent(t, root, "qm-w1", chatEvent("status", "done", time.Unix(2, 0)))
		path := state.SessionStateLogPath(root, "qm-w1")
		if err := os.Rename(path, path+".1"); err != nil {
			t.Fatal(err)
		}
		appendEvent(t, root, "qm-w1", chatEvent("status", "working", time.Unix(3, 0)))

		next, err := ReadSince(root, "qm-master", map[string]Cursor{"qm-w1": cursor})
		if err != nil {
			t.Fatal(err)
		}
		if len(next.Entries) != 2 || next.Entries[0].Text != "done" || next.Entries[1].Text != "working" {
			t.Fatalf("rotated entries = %#v, want done then working", next.Entries)
		}
		if next.Cursors["qm-w1"].FileID == cursor.FileID {
			t.Fatalf("cursor file id did not advance after rotation: %#v", next.Cursors["qm-w1"])
		}
	})

	t.Run("first load reads only the bounded tail", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		createMasterAndWorkers(t, root, "qm-master", "qm-w1")
		path := state.SessionStateLogPath(root, "qm-w1")
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		prefix := strings.Repeat("x", InitialTailBytes+1024)
		body := []byte(prefix + "\n")
		body = append(body, mustMarshalEvent(chatEvent("status", "done", time.Unix(4, 0)))...)
		if err := os.WriteFile(path, body, 0o600); err != nil {
			t.Fatal(err)
		}
		got, err := ReadSince(root, "qm-master", nil)
		if err != nil {
			t.Fatal(err)
		}
		if len(got.Entries) != 1 || got.Entries[0].Text != "done" {
			t.Fatalf("entries = %#v, want only the valid tail event", got.Entries)
		}
		if got.Cursors["qm-w1"].Offset < int64(len(body)-InitialTailBytes-2) {
			t.Fatalf("cursor offset = %d, did not start near bounded tail", got.Cursors["qm-w1"].Offset)
		}
	})

	t.Run("first load keeps only the newest entries", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		createMasterAndWorkers(t, root, "qm-master", "qm-w1")
		path := state.SessionStateLogPath(root, "qm-w1")
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		var body []byte
		for i := 0; i <= InitialEntryLimit; i++ {
			body = append(body, mustMarshalEvent(chatEvent("message", fmt.Sprintf("line %d", i), time.Unix(int64(i), 0)))...)
		}
		if err := os.WriteFile(path, body, 0o600); err != nil {
			t.Fatal(err)
		}
		got, err := ReadSince(root, "qm-master", nil)
		if err != nil {
			t.Fatal(err)
		}
		if len(got.Entries) != InitialEntryLimit || got.Entries[0].Text != "line 1" {
			t.Fatalf("got %d entries starting %q, want the newest %d from line 1", len(got.Entries), got.Entries[0].Text, InitialEntryLimit)
		}
		if got.Cursors["qm-w1"].Offset != int64(len(body)) {
			t.Fatalf("cursor offset = %d, want the end of the log %d", got.Cursors["qm-w1"].Offset, len(body))
		}
	})

	t.Run("first load includes the retained file when the current file is small", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		createMasterAndWorkers(t, root, "qm-master", "qm-w1")
		path := state.SessionStateLogPath(root, "qm-w1")
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path+".1", mustMarshalEvent(chatEvent("status", "working", time.Unix(1, 0))), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, mustMarshalEvent(chatEvent("status", "done", time.Unix(2, 0))), 0o600); err != nil {
			t.Fatal(err)
		}
		got, err := ReadSince(root, "qm-master", nil)
		if err != nil {
			t.Fatal(err)
		}
		if len(got.Entries) != 2 || got.Entries[0].Text != "working" || got.Entries[1].Text != "done" {
			t.Fatalf("first load entries = %#v, want rotated working then current done", got.Entries)
		}
		if got.Cursors["qm-w1"].FileID == "" {
			t.Fatalf("current cursor missing after first load: %#v", got.Cursors["qm-w1"])
		}
	})
	t.Run("stale cursor falls back to the bounded retained and current tails", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		createMasterAndWorkers(t, root, "qm-master", "qm-w1")
		appendEvent(t, root, "qm-w1", chatEvent("message", "retained", time.Unix(1, 0)))
		path := state.SessionStateLogPath(root, "qm-w1")
		if err := os.Rename(path, path+".1"); err != nil {
			t.Fatal(err)
		}
		appendEvent(t, root, "qm-w1", chatEvent("message", "current", time.Unix(2, 0)))

		got, err := ReadSince(root, "qm-master", map[string]Cursor{"qm-w1": {Offset: 0, FileID: "stale-inode"}})
		if err != nil {
			t.Fatal(err)
		}
		if len(got.Entries) != 2 || got.Entries[0].Text != "retained" || got.Entries[1].Text != "current" {
			t.Fatalf("stale-cursor entries = %#v, want retained then current", got.Entries)
		}
	})
}

func TestReadSinceWithVisibleWorkersBoundsAggregateInitialEntriesAcrossWorkers(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	workerIDs := []string{"qm-w1", "qm-w2", "qm-w3", "qm-w4", "qm-w5", "qm-w6", "qm-w7", "qm-w8"}
	createMasterAndWorkers(t, root, "qm-master", workerIDs...)
	const total = 3_200
	bodies := make([][]byte, len(workerIDs))
	for index := 0; index < total; index++ {
		workerIndex := index % len(workerIDs)
		event := chatEvent("message", fmt.Sprintf("line %d", index), time.Unix(int64(index), 0))
		bodies[workerIndex] = append(bodies[workerIndex], mustMarshalEvent(event)...)
	}
	for index, workerID := range workerIDs {
		path := state.SessionStateLogPath(root, workerID)
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, bodies[index], 0o600); err != nil {
			t.Fatal(err)
		}
	}

	first, err := ReadSinceWithVisibleWorkers(root, "qm-master", nil, workerIDs)
	if err != nil {
		t.Fatal(err)
	}
	if len(first.Entries) != InitialEntryLimit {
		t.Fatalf("initial entries = %d, want visible aggregate cap %d", len(first.Entries), InitialEntryLimit)
	}
	for index, entry := range first.Entries {
		wantIndex := total - InitialEntryLimit + index
		if entry.Text != fmt.Sprintf("line %d", wantIndex) || !entry.Timestamp.Equal(time.Unix(int64(wantIndex), 0)) {
			t.Fatalf("entry %d = (%q, %s), want newest selection in chronological order: line %d", index, entry.Text, entry.Timestamp, wantIndex)
		}
	}
	for _, workerID := range workerIDs {
		info, err := os.Stat(state.SessionStateLogPath(root, workerID))
		if err != nil {
			t.Fatal(err)
		}
		cursor := first.Cursors[workerID]
		if cursor.FileID == "" || cursor.Offset != info.Size() || first.HasMore[workerID] {
			t.Fatalf("initial cursor for %s = %#v, has_more=%v; want EOF cursor and no extra initial page", workerID, cursor, first.HasMore[workerID])
		}
	}

	workerID := workerIDs[0]
	appendEvent(t, root, workerID, chatEvent("message", "later arrival", time.Unix(total, 0)))
	next, err := ReadSinceWithVisibleWorkers(root, "qm-master", first.Cursors, workerIDs)
	if err != nil {
		t.Fatal(err)
	}
	if len(next.Entries) != 1 || next.Entries[0].Text != "later arrival" || !next.Entries[0].Timestamp.Equal(time.Unix(total, 0)) {
		t.Fatalf("incremental entries = %#v, want the later arrival only", next.Entries)
	}
	if next.Cursors[workerID].Offset <= first.Cursors[workerID].Offset {
		t.Fatalf("cursor for %s did not advance: before=%#v after=%#v", workerID, first.Cursors[workerID], next.Cursors[workerID])
	}
	for _, otherID := range workerIDs[1:] {
		if next.Cursors[otherID] != first.Cursors[otherID] {
			t.Fatalf("unchanged cursor for %s changed: before=%#v after=%#v", otherID, first.Cursors[otherID], next.Cursors[otherID])
		}
	}
}

func TestReadSinceWithVisibleWorkersInitialCapKeepsEligibleHistory(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	workerIDs := []string{"qm-report", "qm-noise1", "qm-noise2"}
	createMasterAndWorkers(t, root, "qm-master", workerIDs...)
	bodies := map[string][]byte{
		workerIDs[0]: mustMarshalEvent(chatEvent("report", "quiet worker report", time.Unix(1, 0))),
	}
	for index := 0; index < InitialEntryLimit; index++ {
		workerID := workerIDs[1+index%2]
		event := chatEvent("status", "queued", time.Unix(int64(index+2), 0))
		bodies[workerID] = append(bodies[workerID], mustMarshalEvent(event)...)
	}
	writeWorkerLogBodies(t, root, workerIDs, bodies)

	first, err := ReadSinceWithVisibleWorkers(root, "qm-master", nil, []string{})
	if err != nil {
		t.Fatal(err)
	}
	if len(first.Entries) != 1 || first.Entries[0].WorkerID != workerIDs[0] || first.Entries[0].Kind != "report" || first.Entries[0].Text != "quiet worker report" {
		var got []string
		for _, entry := range first.Entries {
			got = append(got, entry.WorkerID+":"+entry.Kind+":"+entry.Text)
		}
		t.Fatalf("initial entries = %v, want only the report the store retains after dropping queued statuses", got)
	}
	for _, workerID := range workerIDs {
		info, err := os.Stat(state.SessionStateLogPath(root, workerID))
		if err != nil {
			t.Fatal(err)
		}
		if cursor := first.Cursors[workerID]; cursor.Offset != info.Size() || cursor.FileID == "" {
			t.Fatalf("initial cursor for %s = %#v, want EOF", workerID, cursor)
		}
	}

	appendEvent(t, root, workerIDs[0], chatEvent("status", "queued", time.Unix(499, 0)))
	appendEvent(t, root, workerIDs[0], chatEvent("report", "later report", time.Unix(500, 0)))
	next, err := ReadSinceWithVisibleWorkers(root, "qm-master", first.Cursors, []string{})
	if err != nil {
		t.Fatal(err)
	}
	if len(next.Entries) != 2 || next.Entries[0].Text != "queued" || next.Entries[1].Text != "later report" {
		t.Fatalf("incremental entries = %#v, want raw queued status then later report", next.Entries)
	}
}

func TestReadSinceRawInitialHistoryKeepsPerWorkerLimitOnly(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	workerIDs := []string{"qm-report", "qm-noise1", "qm-noise2"}
	createMasterAndWorkers(t, root, "qm-master", workerIDs...)
	bodies := map[string][]byte{
		workerIDs[0]: mustMarshalEvent(chatEvent("report", "quiet worker report", time.Unix(1, 0))),
	}
	for index := 0; index < InitialEntryLimit; index++ {
		workerID := workerIDs[1+index%2]
		event := chatEvent("status", "queued", time.Unix(int64(index+2), 0))
		bodies[workerID] = append(bodies[workerID], mustMarshalEvent(event)...)
	}
	writeWorkerLogBodies(t, root, workerIDs, bodies)

	first, err := ReadSince(root, "qm-master", nil)
	if err != nil {
		t.Fatal(err)
	}
	wantCount := InitialEntryLimit + 1
	if len(first.Entries) != wantCount {
		t.Fatalf("raw initial entries = %d, want the report plus all %d statuses", len(first.Entries), InitialEntryLimit)
	}
	if first.Entries[0].WorkerID != workerIDs[0] || first.Entries[0].Kind != "report" || first.Entries[0].Text != "quiet worker report" {
		t.Fatalf("first raw entry = %#v, want the older report before the newer statuses", first.Entries[0])
	}
	for index, entry := range first.Entries[1:] {
		if entry.Kind != "status" || entry.Text != "queued" || !entry.Timestamp.Equal(time.Unix(int64(index+2), 0)) {
			t.Fatalf("raw status %d = %#v, want queued status at %d", index, entry, index+2)
		}
	}
}

func TestReadSinceWithVisibleWorkersUsesSeparateHistoryBudgets(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	workerIDs := []string{"qm-visible", "qm-hidden"}
	createMasterAndWorkers(t, root, "qm-master", workerIDs...)
	bodies := map[string][]byte{}
	for index := 0; index < InitialEntryLimit+100; index++ {
		body := mustMarshalEvent(chatEvent("message", fmt.Sprintf("visible %d", index), time.Unix(int64(index+1), 0)))
		bodies[workerIDs[0]] = append(bodies[workerIDs[0]], body...)
	}
	for index := 0; index < InitialHiddenEntryLimit+50; index++ {
		body := mustMarshalEvent(chatEvent("message", fmt.Sprintf("hidden %d", index), time.Unix(int64(InitialEntryLimit+100+index+1), 0)))
		bodies[workerIDs[1]] = append(bodies[workerIDs[1]], body...)
	}
	writeWorkerLogBodies(t, root, workerIDs, bodies)

	first, err := ReadSinceWithVisibleWorkers(root, "qm-master", nil, []string{workerIDs[0]})
	if err != nil {
		t.Fatal(err)
	}
	wantCount := InitialEntryLimit + InitialHiddenEntryLimit
	if len(first.Entries) != wantCount {
		t.Fatalf("initial entries = %d, want visible and hidden budgets totaling %d", len(first.Entries), wantCount)
	}
	if first.Entries[0].Text != "visible 100" || first.Entries[InitialEntryLimit-1].Text != "visible 499" {
		t.Fatalf("visible history starts/ends at %q/%q, want newest %d visible entries", first.Entries[0].Text, first.Entries[InitialEntryLimit-1].Text, InitialEntryLimit)
	}
	if first.Entries[InitialEntryLimit].Text != "hidden 50" || first.Entries[len(first.Entries)-1].Text != "hidden 199" {
		t.Fatalf("hidden history starts/ends at %q/%q, want newest %d hidden entries", first.Entries[InitialEntryLimit].Text, first.Entries[len(first.Entries)-1].Text, InitialHiddenEntryLimit)
	}
}

func writeWorkerLogBodies(t *testing.T, root string, workerIDs []string, bodies map[string][]byte) {
	t.Helper()
	for _, workerID := range workerIDs {
		path := state.SessionStateLogPath(root, workerID)
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, bodies[workerID], 0o600); err != nil {
			t.Fatal(err)
		}
	}
}

func TestReadSinceSkipsUnterminatedRotatedSuffix(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	appendEvent(t, root, "qm-w1", chatEvent("message", "before", time.Unix(1, 0)))
	first, err := ReadSince(root, "qm-master", nil)
	if err != nil {
		t.Fatal(err)
	}
	cursor := first.Cursors["qm-w1"]
	path := state.SessionStateLogPath(root, "qm-w1")
	file, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	partial, err := json.Marshal(chatEvent("message", "partial", time.Unix(2, 0)))
	if err != nil {
		file.Close()
		t.Fatal(err)
	}
	if _, err := file.Write(partial); err != nil {
		file.Close()
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(path, path+".1"); err != nil {
		t.Fatal(err)
	}
	appendEvent(t, root, "qm-w1", chatEvent("message", "current", time.Unix(3, 0)))

	next, err := ReadSince(root, "qm-master", map[string]Cursor{"qm-w1": cursor})
	if err != nil {
		t.Fatal(err)
	}
	if len(next.Entries) != 1 || next.Entries[0].Text != "current" {
		t.Fatalf("entries after unterminated rotated suffix = %#v, want only current", next.Entries)
	}
	if next.Cursors["qm-w1"].FileID == cursor.FileID || next.HasMore["qm-w1"] {
		t.Fatalf("cursor did not advance into current log: before=%#v after=%#v has_more=%v", cursor, next.Cursors["qm-w1"], next.HasMore["qm-w1"])
	}

	last, err := ReadSince(root, "qm-master", next.Cursors)
	if err != nil || len(last.Entries) != 0 || last.HasMore["qm-w1"] {
		t.Fatalf("follow-up pull = %#v, err = %v; want no repeated entries or pull", last, err)
	}
}

func TestReadSinceSkipsOversizedLineAndContinues(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	appendEvent(t, root, "qm-w1", chatEvent("message", "before", time.Unix(1, 0)))
	first, err := ReadSince(root, "qm-master", nil)
	if err != nil {
		t.Fatal(err)
	}
	appendEvent(t, root, "qm-w1", state.StateEvent{Ts: time.Unix(2, 0), Fields: map[string]interface{}{
		"chat_entries": []interface{}{map[string]interface{}{"chat_kind": "message", "chat_text": strings.Repeat("x", maxIncrementalRead+64*1024)}},
	}})
	appendEvent(t, root, "qm-w1", chatEvent("message", "after", time.Unix(3, 0)))

	second, err := ReadSince(root, "qm-master", first.Cursors)
	if err != nil {
		t.Fatal(err)
	}
	if second.Cursors["qm-w1"].Offset <= first.Cursors["qm-w1"].Offset || !second.HasMore["qm-w1"] {
		t.Fatalf("oversized line stalled cursor: before=%#v after=%#v has_more=%v", first.Cursors["qm-w1"], second.Cursors["qm-w1"], second.HasMore["qm-w1"])
	}
	third, err := ReadSince(root, "qm-master", second.Cursors)
	if err != nil {
		t.Fatal(err)
	}
	if len(third.Entries) != 1 || third.Entries[0].Text != "after" {
		t.Fatalf("entries after oversized line = %#v", third.Entries)
	}
}

func TestReadSinceSkipsMultiMegabyteLineInBoundedPulls(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	appendEvent(t, root, "qm-w1", chatEvent("message", "before", time.Unix(1, 0)))
	first, err := ReadSince(root, "qm-master", nil)
	if err != nil {
		t.Fatal(err)
	}
	appendEvent(t, root, "qm-w1", state.StateEvent{Ts: time.Unix(2, 0), Fields: map[string]interface{}{
		"chat_entries": []interface{}{map[string]interface{}{"chat_kind": "message", "chat_text": strings.Repeat("x", 3*1024*1024)}},
	}})
	appendEvent(t, root, "qm-w1", chatEvent("message", "after", time.Unix(3, 0)))

	cursors := first.Cursors
	var entries []Entry
	for pull := 0; pull < 20; pull++ {
		page, err := ReadSince(root, "qm-master", cursors)
		if err != nil {
			t.Fatal(err)
		}
		previous := cursors["qm-w1"].Offset
		next := page.Cursors["qm-w1"]
		if advanced := next.Offset - previous; advanced > maxIncrementalRead {
			t.Fatalf("pull %d advanced %d bytes, want at most %d", pull, advanced, maxIncrementalRead)
		}
		entries = append(entries, page.Entries...)
		if !page.HasMore["qm-w1"] {
			break
		}
		cursors = page.Cursors
	}
	if len(entries) != 1 || entries[0].Text != "after" {
		t.Fatalf("entries after oversized line = %#v, want only the valid trailing entry", entries)
	}
}

func TestReadSinceTailLineBoundaryAndOffsetBeyondEOF(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	path := state.SessionStateLogPath(root, "qm-w1")
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	first := mustMarshalEvent(chatEvent("message", "first", time.Unix(1, 0)))
	second := mustMarshalEvent(chatEvent("message", "second", time.Unix(2, 0)))
	if err := os.WriteFile(path, append(first, second...), 0o600); err != nil {
		t.Fatal(err)
	}
	file, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	info, _ := file.Stat()
	tail, _, _, err := readTail(file, worker{id: "qm-w1", title: "Worker"}, fileIdentity(info), int64(len(second)), Cursor{})
	file.Close()
	if err != nil || len(tail) != 1 || tail[0].Text != "second" {
		t.Fatalf("line-start tail = %#v, err %v", tail, err)
	}

	initial, err := ReadSince(root, "qm-master", nil)
	if err != nil || len(initial.Entries) != 2 {
		t.Fatalf("initial feed = %#v, err %v", initial, err)
	}
	cursor := initial.Cursors["qm-w1"]
	cursor.Offset += 100
	next, err := ReadSince(root, "qm-master", map[string]Cursor{"qm-w1": cursor})
	if err != nil || len(next.Entries) != 0 || next.Cursors["qm-w1"].Offset != int64(len(first)+len(second)) {
		t.Fatalf("past-EOF read = %#v, err %v", next, err)
	}
}

func TestReadSinceHasMoreAndUnreadableWorker(t *testing.T) {
	t.Parallel()
	t.Run("has more after bounded incremental read", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		createMasterAndWorkers(t, root, "qm-master", "qm-w1")
		path := state.SessionStateLogPath(root, "qm-w1")
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		initialEvent := mustMarshalEvent(chatEvent("message", "initial", time.Unix(1, 0)))
		if err := os.WriteFile(path, initialEvent, 0o600); err != nil {
			t.Fatal(err)
		}
		initial, err := ReadSince(root, "qm-master", nil)
		if err != nil {
			t.Fatal(err)
		}
		var backlog []byte
		for i := 0; i < 4000; i++ {
			backlog = append(backlog, mustMarshalEvent(chatEvent("action", "Bash", time.Unix(int64(i+2), 0)))...)
		}
		f, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0o600)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := f.Write(backlog); err != nil {
			t.Fatal(err)
		}
		f.Close()
		next, err := ReadSince(root, "qm-master", initial.Cursors)
		if err != nil {
			t.Fatal(err)
		}
		if !next.HasMore["qm-w1"] {
			t.Fatalf("has_more = %#v, want true", next.HasMore)
		}
	})
	t.Run("unreadable log preserves cursor", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		createMasterAndWorkers(t, root, "qm-master", "qm-w1")
		if err := os.MkdirAll(state.SessionStateLogPath(root, "qm-w1"), 0o700); err != nil {
			t.Fatal(err)
		}
		old := Cursor{Offset: 12, FileID: "unchanged"}
		got, err := ReadSince(root, "qm-master", map[string]Cursor{"qm-w1": old})
		if err != nil {
			t.Fatal(err)
		}
		if got.Cursors["qm-w1"] != old {
			t.Fatalf("cursor = %#v, want preserved %#v", got.Cursors["qm-w1"], old)
		}
		if got.Errors["qm-w1"] == "" {
			t.Fatalf("worker error = %#v, want unreadable-log indication", got.Errors)
		}
	})
}

func TestReadHistoryFilteringLimitAndPagination(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1", "qm-w2")

	for i, item := range []struct {
		worker string
		kind   string
		text   string
	}{
		{"qm-w1", "message", "one"},
		{"qm-w2", "message", "two"},
		{"qm-w1", "message", "three"},
		{"qm-w1", "message", "four"},
	} {
		appendEvent(t, root, item.worker, chatEvent(item.kind, item.text, time.Unix(int64(i+1), 0)))
	}

	first, err := ReadHistory(root, "qm-master", "qm-w1", "", 2)
	if err != nil {
		t.Fatal(err)
	}
	if len(first.Entries) != 2 || first.Entries[0].Text != "three" || first.Entries[1].Text != "four" {
		t.Fatalf("filtered limited page = %#v", first.Entries)
	}
	if first.NextBefore == "" {
		t.Fatal("next_before is empty for a full page")
	}

	second, err := ReadHistory(root, "qm-master", "qm-w1", first.NextBefore, 2)
	if err != nil {
		t.Fatal(err)
	}
	if len(second.Entries) != 1 || second.Entries[0].Text != "one" {
		t.Fatalf("older page = %#v, want only one", second.Entries)
	}
}

func TestReadHistoryReportsUnreadableWorker(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1", "qm-w2")
	appendEvent(t, root, "qm-w1", chatEvent("message", "available", time.Unix(2, 0)))
	if err := os.MkdirAll(state.SessionStateLogPath(root, "qm-w2"), 0o700); err != nil {
		t.Fatal(err)
	}

	if _, err := ReadHistory(root, "qm-master", "qm-w2", "", 10); err == nil {
		t.Fatal("single-worker read succeeded despite unreadable log")
	}
	page, err := ReadHistory(root, "qm-master", "", "", 10)
	if err != nil {
		t.Fatal(err)
	}
	if len(page.Entries) != 1 || page.Entries[0].Text != "available" || page.Errors["qm-w2"] == "" {
		t.Fatalf("partial history = %#v, want available entry and worker error", page)
	}
}

func TestHasCompleteLineAfterBoundsLookahead(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "state.jsonl")
	data := append([]byte(strings.Repeat("x", maxIncrementalRead)), '\n')
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
	file, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	if hasCompleteLineAfter(file, 0, int64(len(data))) {
		t.Fatal("lookahead found a newline beyond the incremental read budget")
	}
}

func TestReadHistorySameTimestampBoundaryAndLongLine(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	at := time.Unix(42, 0)
	appendEvent(t, root, "qm-w1", state.StateEvent{Ts: at, Fields: map[string]interface{}{
		"chat_entries": []interface{}{
			map[string]interface{}{"chat_kind": "message", "chat_text": "same timestamp message"},
			map[string]interface{}{"chat_kind": "status", "chat_text": "done"},
		},
	}})
	appendEvent(t, root, "qm-w1", chatEvent("message", strings.Repeat("x", 70*1024), time.Unix(41, 0)))

	first, err := ReadHistory(root, "qm-master", "qm-w1", "", 1)
	if err != nil || len(first.Entries) != 1 || first.Entries[0].Text != "done" || first.NextBefore == "" {
		t.Fatalf("first page = %#v, err %v", first, err)
	}
	second, err := ReadHistory(root, "qm-master", "qm-w1", first.NextBefore, 1)
	if err != nil || len(second.Entries) != 1 || second.Entries[0].Text != "same timestamp message" {
		t.Fatalf("same-timestamp older page = %#v, err %v", second, err)
	}
	third, err := ReadHistory(root, "qm-master", "qm-w1", second.NextBefore, 1)
	if err != nil || len(third.Entries) != 1 || len(third.Entries[0].Text) != 70*1024 {
		t.Fatalf("long-line older page = len %d, err %v", len(third.Entries[0].Text), err)
	}
}

func TestReadHistoryOrdersAndPagesLateTimestampEntry(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	base := time.Date(2026, 10, 7, 12, 0, 0, 0, time.UTC)
	appendEvent(t, root, "qm-w1", chatEvent("action", "Read", base.Add(time.Second)))
	lateSay := chatEvent("say", "Reading the README.", base.Add(2*time.Second))
	lateSay.Fields["chat_entries"].([]interface{})[0].(map[string]interface{})["chat_timestamp"] = base.Format(time.RFC3339Nano)
	appendEvent(t, root, "qm-w1", lateSay)
	feed, err := ReadSince(root, "qm-master", nil)
	if err != nil || len(feed.Entries) != 2 || feed.Entries[0].Kind != "say" || feed.Entries[1].Kind != "action" {
		t.Fatalf("incremental feed = %#v, err %v; want late say before action", feed.Entries, err)
	}

	page, err := ReadHistory(root, "qm-master", "qm-w1", "", 1)
	if err != nil || len(page.Entries) != 1 || page.Entries[0].Kind != "action" || page.Entries[0].Text != "Read" || page.NextBefore == "" {
		t.Fatalf("latest page = %#v, err %v", page, err)
	}
	older, err := ReadHistory(root, "qm-master", "qm-w1", page.NextBefore, 1)
	if err != nil || len(older.Entries) != 1 || older.Entries[0].Kind != "say" || older.Entries[0].Text != "Reading the README." {
		t.Fatalf("older page = %#v, err %v", older, err)
	}
	all, err := ReadHistory(root, "qm-master", "qm-w1", "", 10)
	if err != nil {
		t.Fatal(err)
	}
	got := RenderText(all.Entries, false)
	if sayAt, actionAt := strings.Index(got, "Worker w1: Reading the README."), strings.Index(got, "Worker w1: Cast [Read]"); sayAt < 0 || actionAt < 0 || sayAt >= actionAt {
		t.Fatalf("rendered history = %q, want say before Cast", got)
	}
}

func TestRecordChatEntryAtTracksLastExchange(t *testing.T) {
	t.Parallel()
	const sessionID = "qm-exchange-feed"
	exchangeAt := time.Date(2026, 10, 29, 9, 0, 0, 0, time.UTC)
	laterAt := exchangeAt.Add(time.Minute)
	tests := []struct {
		name     string
		kind     string
		wantKind string
		wantAt   time.Time
	}{
		{name: "instructions advance the exchange", kind: "instructions", wantKind: "instructions", wantAt: laterAt},
		{name: "report advances the exchange", kind: "report", wantKind: "report", wantAt: laterAt},
		{name: "status leaves the exchange", kind: "status", wantKind: "instructions", wantAt: exchangeAt},
		{name: "action leaves the exchange", kind: "action", wantKind: "instructions", wantAt: exchangeAt},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			if err := RecordChatEntryAt(root, sessionID, "instructions", "earlier", exchangeAt); err != nil {
				t.Fatalf("record earlier instructions: %v", err)
			}
			if err := RecordChatEntryAt(root, sessionID, tc.kind, "latest", laterAt); err != nil {
				t.Fatalf("record %s: %v", tc.kind, err)
			}
			ss, err := state.LoadSessionStateAt(root, sessionID)
			if err != nil || ss == nil {
				t.Fatalf("load state = %v, %v", ss, err)
			}
			pane := ss.Panes["agent"]
			if !pane.LastChatAt.Equal(laterAt) {
				t.Fatalf("LastChatAt = %s, want %s", pane.LastChatAt, laterAt)
			}
			if pane.LastExchangeKind != tc.wantKind || !pane.LastExchangeAt.Equal(tc.wantAt) {
				t.Fatalf("exchange = %q at %s, want %q at %s", pane.LastExchangeKind, pane.LastExchangeAt, tc.wantKind, tc.wantAt)
			}
		})
	}
}

func TestReadSinceDeliversBackdatedSayOnLaterPull(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	base := time.Date(2026, 10, 7, 12, 0, 0, 0, time.UTC)
	appendEvent(t, root, "qm-w1", chatEvent("action", "Read", base.Add(4*time.Second)))
	afterAction, err := ReadSince(root, "qm-master", nil)
	if err != nil || len(afterAction.Entries) != 1 || afterAction.Entries[0].Kind != "action" {
		t.Fatalf("first incremental pull = %#v, err %v", afterAction.Entries, err)
	}
	lateSay := chatEvent("say", "Reading the README.", base.Add(5*time.Second))
	lateSay.Fields["chat_entries"].([]interface{})[0].(map[string]interface{})["chat_timestamp"] = base.Format(time.RFC3339Nano)
	appendEvent(t, root, "qm-w1", lateSay)

	second, err := ReadSince(root, "qm-master", afterAction.Cursors)
	if err != nil || len(second.Entries) != 1 || second.Entries[0].Kind != "say" || second.Entries[0].Text != "Reading the README." || !second.Entries[0].Timestamp.Equal(base) {
		t.Fatalf("second incremental pull = %#v, err %v; want the late say", second.Entries, err)
	}
}

func TestRenderTextCollapsesAndExpandsActions(t *testing.T) {
	t.Parallel()
	at := time.Date(2026, 10, 7, 12, 0, 0, 0, time.UTC)
	entries := []Entry{
		{Timestamp: at, WorkerID: "qm-w1", WorkerTitle: "Worker One", Kind: "action", Text: "Bash", Summary: "Bash: go test ./..."},
		{Timestamp: at.Add(time.Second), WorkerID: "qm-w1", WorkerTitle: "Worker One", Kind: "action", Text: "Bash", Summary: "Bash: go test ./..."},
		{Timestamp: at.Add(2 * time.Second), WorkerID: "qm-w1", WorkerTitle: "Worker One", Kind: "action", Text: "Edit", Summary: "Edit: feed.go"},
		{Timestamp: at.Add(3 * time.Second), WorkerID: "qm-w1", WorkerTitle: "Worker One", Kind: "action", Text: "Edit", Summary: "Edit: feed.go"},
		{Timestamp: at.Add(4 * time.Second), WorkerID: "qm-w1", WorkerTitle: "Worker One", Kind: "action", Text: "Edit", Summary: "Edit: feed.go"},
		{Timestamp: at.Add(5 * time.Second), WorkerID: "qm-w1", WorkerTitle: "Worker One", Kind: "action", Text: "Edit", Summary: "Edit: feed.go"},
		{Timestamp: at.Add(6 * time.Second), WorkerID: "qm-w1", WorkerTitle: "Worker One", Kind: "action", Text: "Read", Summary: "Read: feed.go"},
		{Timestamp: at.Add(7 * time.Second), WorkerID: "qm-w1", WorkerTitle: "Worker One", Kind: "status", Text: "done"},
		{Timestamp: at.Add(8 * time.Second), WorkerID: "qm-w1", WorkerTitle: "Worker One", Kind: "report", Text: "Finished implementation"},
		{Timestamp: at.Add(9 * time.Second), WorkerID: "qm-w1", WorkerTitle: "Worker One", Kind: "message", Text: "Final message"},
		{Timestamp: at.Add(10 * time.Second), WorkerID: "qm-w1", WorkerTitle: "Worker One", Kind: "say", Text: "Progress update"},
	}

	collapsed := RenderText(entries, false)
	for _, want := range []string{
		"Worker One: Cast [Bash](x2) [Edit](x4) [Read]",
		"Worker One: Received status [Done]",
		"Worker One: [Report] Finished implementation",
		"Worker One: Final message",
		"Worker One: Progress update",
	} {
		if !strings.Contains(collapsed, want) {
			t.Errorf("collapsed output missing %q: %q", want, collapsed)
		}
	}
	if strings.Contains(collapsed, "go test") || strings.Contains(collapsed, "Received status:") {
		t.Fatalf("collapsed output = %q", collapsed)
	}
	expanded := RenderText(entries, true)
	if strings.Contains(expanded, "x2") || !strings.Contains(expanded, "Bash: go test ./...") || !strings.Contains(expanded, "Edit: feed.go") {
		t.Fatalf("expanded output = %q", expanded)
	}
}

func createMasterAndWorkers(t *testing.T, root, masterID string, workers ...string) {
	t.Helper()
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	if err := store.Create(state.Manifest{SessionID: masterID, Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}, Workers: workers}); err != nil {
		t.Fatal(err)
	}
	for _, workerID := range workers {
		manifest := state.Manifest{SessionID: workerID, Title: "Worker " + workerID[len("qm-"):]}
		manifest.SetExtra("parent_session", masterID)
		if err := store.Create(manifest); err != nil {
			t.Fatal(err)
		}
	}
}

func appendEvent(t *testing.T, root, workerID string, event state.StateEvent) {
	t.Helper()
	if err := state.AppendStateEventAt(root, workerID, event); err != nil {
		t.Fatal(err)
	}
}

func chatEvent(kind, text string, at time.Time) state.StateEvent {
	return state.StateEvent{Ts: at, Activity: "Safe action summary", Fields: map[string]interface{}{
		"chat_entries": []interface{}{map[string]interface{}{"chat_kind": kind, "chat_text": text}},
	}}
}

func mustMarshalEvent(event state.StateEvent) []byte {
	data, err := json.Marshal(event)
	if err != nil {
		panic(err)
	}
	return append(data, '\n')
}

func TestThinkingEntriesStayOutOfTheDefaultFeedAndHistory(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	// A thinking block after every visible entry, far more of them than any window holds.
	const visible = 3
	for i := 0; i < visible; i++ {
		appendEvent(t, root, "qm-w1", chatEvent("say", fmt.Sprintf("visible %d", i), time.Unix(int64(10*i+1), 0)))
		for j := 0; j < InitialEntryLimit; j++ {
			appendEvent(t, root, "qm-w1", chatEvent(KindThinking, fmt.Sprintf("thought %d.%d", i, j), time.Unix(int64(10*i+2), int64(j))))
		}
	}

	t.Run("the app feed never carries them and its windows count only visible entries", func(t *testing.T) {
		t.Parallel()
		for name, read := range map[string]func() (Response, error){
			"raw": func() (Response, error) { return ReadSince(root, "qm-master", nil) },
			"native": func() (Response, error) {
				return ReadSinceWithVisibleWorkers(root, "qm-master", nil, []string{"qm-w1"})
			},
			"hidden": func() (Response, error) { return ReadSinceWithVisibleWorkers(root, "qm-master", nil, []string{}) },
		} {
			got, err := read()
			if err != nil {
				t.Fatalf("%s: %v", name, err)
			}
			if len(got.Entries) != visible {
				t.Fatalf("%s: entries = %d, want the %d visible ones: %#v", name, len(got.Entries), visible, got.Entries)
			}
			for _, entry := range got.Entries {
				if entry.Kind == KindThinking {
					t.Fatalf("%s: thinking entry reached the app feed: %#v", name, entry)
				}
			}
		}
	})

	t.Run("an incremental pull skips them but still advances the cursor", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		createMasterAndWorkers(t, root, "qm-master", "qm-w1")
		first, err := ReadSince(root, "qm-master", nil)
		if err != nil {
			t.Fatal(err)
		}
		appendEvent(t, root, "qm-w1", chatEvent(KindThinking, "hidden", time.Unix(1, 0)))
		appendEvent(t, root, "qm-w1", chatEvent("say", "shown", time.Unix(2, 0)))
		next, err := ReadSince(root, "qm-master", first.Cursors)
		if err != nil {
			t.Fatal(err)
		}
		if len(next.Entries) != 1 || next.Entries[0].Text != "shown" {
			t.Fatalf("incremental entries = %#v, want only the visible one", next.Entries)
		}
		if next.Cursors["qm-w1"].Offset <= first.Cursors["qm-w1"].Offset {
			t.Fatalf("cursor did not advance past the thinking entry: %#v -> %#v", first.Cursors, next.Cursors)
		}
	})

	t.Run("history includes them by default and can leave them out before the limit counts", func(t *testing.T) {
		t.Parallel()
		page, err := ReadHistoryWithoutThinking(root, "qm-master", "qm-w1", "", visible)
		if err != nil {
			t.Fatal(err)
		}
		if len(page.Entries) != visible || page.NextBefore != "" {
			t.Fatalf("history = %d entries, next %q; want the %d visible ones and no older page", len(page.Entries), page.NextBefore, visible)
		}
		for _, entry := range page.Entries {
			if entry.Kind == KindThinking {
				t.Fatalf("thinking entry in history without thinking: %#v", entry)
			}
		}
		with, err := ReadHistory(root, "qm-master", "qm-w1", "", MaxLimit)
		if err != nil {
			t.Fatal(err)
		}
		thinking := 0
		for _, entry := range with.Entries {
			if entry.Kind == KindThinking {
				thinking++
			}
		}
		if len(with.Entries) != MaxLimit || thinking == 0 {
			t.Fatalf("default history = %d entries with %d thinking, want a full page that includes some", len(with.Entries), thinking)
		}
	})
}

func TestRecordingThinkingLeavesTheChatTimestamp(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	const sessionID = "qm-thinking-feed"
	at := time.Date(2026, 12, 2, 9, 0, 0, 0, time.UTC)
	if err := RecordChatEntryAt(root, sessionID, "report", "visible", at); err != nil {
		t.Fatal(err)
	}
	if err := RecordChatEntryAt(root, sessionID, KindThinking, "a thought", at.Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	ss, err := state.LoadSessionStateAt(root, sessionID)
	if err != nil || ss == nil {
		t.Fatalf("load state = %v, %v", ss, err)
	}
	if got := ss.Panes["agent"].LastChatAt; !got.Equal(at) {
		t.Fatalf("LastChatAt = %s after a thinking entry, want it left at %s", got, at)
	}
}

// A thinking entry goes to the thinking log and changes nothing in state.json:
// rewriting it wakes every watcher of the state root, and a Codex worker records
// one reasoning item per tool call.
func TestRecordingThinkingDoesNotRewriteTheState(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	const sessionID = "qm-thinking-quiet"
	at := time.Date(2026, 12, 2, 9, 0, 0, 0, time.UTC)
	if err := RecordChatEntryAt(root, sessionID, "report", "visible", at); err != nil {
		t.Fatal(err)
	}
	statePath := state.SessionStatePath(root, sessionID)
	before, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatal(err)
	}
	infoBefore, err := os.Stat(statePath)
	if err != nil {
		t.Fatal(err)
	}
	if err := RecordChatEntryAt(root, sessionID, KindThinking, "a thought", at.Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	after, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatal(err)
	}
	infoAfter, err := os.Stat(statePath)
	if err != nil {
		t.Fatal(err)
	}
	if string(after) != string(before) || !infoAfter.ModTime().Equal(infoBefore.ModTime()) {
		t.Errorf("state.json was rewritten for a thinking entry:\nbefore %s\nafter  %s", before, after)
	}
	logged, err := os.ReadFile(state.SessionThinkingLogPath(root, sessionID))
	if err != nil || !strings.Contains(string(logged), "a thought") {
		t.Errorf("the thought is not in the thinking log: %q, %v", logged, err)
	}
}

func TestRenderTextLabelsThinking(t *testing.T) {
	t.Parallel()
	got := RenderText([]Entry{{Timestamp: time.Unix(1, 0), WorkerID: "qm-w1", WorkerTitle: "Worker", Kind: KindThinking, Text: "weighing options"}}, false)
	if !strings.Contains(got, "Worker: [Thinking] weighing options") {
		t.Fatalf("rendered = %q", got)
	}
}

func TestModeEntries(t *testing.T) {
	t.Parallel()
	at := time.Date(2026, 12, 3, 9, 0, 0, 0, time.UTC)

	t.Run("a recorded entry is read back with its mode and reason", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		createMasterAndWorkers(t, root, "qm-master", "qm-w1")
		for i, entry := range []struct{ mode, reason string }{
			{state.ModeTUI, ReasonJump},
			{state.ModeHeadless, ReasonManual},
			{state.ModeTUI, ReasonJump},
			{state.ModeHeadless, ReasonIdle},
			{state.ModeHeadless, ""},
		} {
			if err := RecordModeEntryAt(root, "qm-w1", entry.mode, entry.reason, at.Add(time.Duration(i)*time.Minute)); err != nil {
				t.Fatalf("record %s/%s: %v", entry.mode, entry.reason, err)
			}
		}
		page, err := ReadHistory(root, "qm-master", "qm-w1", "", MaxLimit)
		if err != nil {
			t.Fatal(err)
		}
		type got struct{ kind, text, reason string }
		var entries []got
		for _, e := range page.Entries {
			entries = append(entries, got{e.Kind, e.Text, e.Reason})
		}
		want := []got{
			{KindMode, "tui", ReasonJump},
			{KindMode, "headless", ReasonManual},
			{KindMode, "tui", ReasonJump},
			{KindMode, "headless", ReasonIdle},
			{KindMode, "headless", ""},
		}
		if fmt.Sprint(entries) != fmt.Sprint(want) {
			t.Fatalf("history = %v, want %v", entries, want)
		}
		raw, err := ReadSince(root, "qm-master", nil)
		if err != nil {
			t.Fatal(err)
		}
		if len(raw.Entries) != len(want) || raw.Entries[3].Reason != ReasonIdle {
			t.Fatalf("incremental feed = %#v, want the same five entries", raw.Entries)
		}
	})

	t.Run("the record keeps the chat timestamp but not the exchange", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		const id = "qm-w1"
		if err := RecordChatEntryAt(root, id, "instructions", "do it", at); err != nil {
			t.Fatal(err)
		}
		if err := RecordModeEntryAt(root, id, state.ModeTUI, ReasonJump, at.Add(time.Minute)); err != nil {
			t.Fatal(err)
		}
		ss, err := state.LoadSessionStateAt(root, id)
		if err != nil || ss == nil {
			t.Fatalf("load state = %v, %v", ss, err)
		}
		pane := ss.Panes["agent"]
		if !pane.LastChatAt.Equal(at.Add(time.Minute)) {
			t.Errorf("LastChatAt = %s, want the mode entry's time", pane.LastChatAt)
		}
		if pane.LastExchangeKind != "instructions" || !pane.LastExchangeAt.Equal(at) {
			t.Errorf("exchange = %q at %s, want the earlier instructions left alone", pane.LastExchangeKind, pane.LastExchangeAt)
		}
	})

	t.Run("an unknown mode or reason is refused", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		for _, tc := range []struct{ mode, reason string }{
			{"", ReasonJump}, {"gui", ReasonJump}, {state.ModeTUI, "because"},
		} {
			if err := RecordModeEntryAt(root, "qm-w1", tc.mode, tc.reason, at); err == nil {
				t.Errorf("RecordModeEntryAt(%q, %q) succeeded", tc.mode, tc.reason)
			}
		}
		if ss, _ := state.LoadSessionStateAt(root, "qm-w1"); ss != nil {
			t.Errorf("a refused entry left state behind: %#v", ss)
		}
	})

	t.Run("it renders as a mode line for qm chat and qm read", func(t *testing.T) {
		t.Parallel()
		entries := []Entry{
			{Timestamp: at, WorkerID: "qm-w1", WorkerTitle: "Worker", Kind: KindMode, Text: state.ModeTUI, Reason: ReasonJump},
			{Timestamp: at, WorkerID: "qm-w1", WorkerTitle: "Worker", Kind: KindMode, Text: state.ModeHeadless, Reason: ReasonIdle},
			{Timestamp: at, WorkerID: "qm-w1", WorkerTitle: "Worker", Kind: KindMode, Text: state.ModeHeadless},
		}
		got := RenderText(entries, false)
		for _, want := range []string{
			"Worker: [Mode] Switched to TUI (jump)",
			"Worker: [Mode] Returned to headless (idle)",
			"Worker: [Mode] Returned to headless\n",
		} {
			if !strings.Contains(got+"\n", want) {
				t.Errorf("rendered text lacks %q:\n%s", want, got)
			}
		}
	})
}

// A read that ends in the middle of a line, with more log behind it, leaves that line for the next
// read. Each page of a backlog bigger than one read starts where the last one stopped.
func TestReadSinceBacklogLosesNoLineAtAPageBoundary(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	appendEvent(t, root, "qm-w1", chatEvent("message", "first", time.Unix(1, 0)))
	first, err := ReadSince(root, "qm-master", nil)
	if err != nil {
		t.Fatal(err)
	}

	const backlog = 800
	block := CapText(strings.Repeat("a long message about the next step. ", 60)) // the capped size, 1,500 characters
	var data []byte
	for i := 0; i < backlog; i++ {
		data = append(data, mustMarshalEvent(chatEvent("message", fmt.Sprintf("%04d %s", i, block), time.Unix(int64(i+2), 0)))...)
	}
	f, err := os.OpenFile(state.SessionStateLogPath(root, "qm-w1"), os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.Write(data); err != nil {
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}

	cursors := first.Cursors
	var seen []string
	for pages := 0; ; pages++ {
		if pages > 20 {
			t.Fatal("a backlog never ended")
		}
		page, err := ReadSince(root, "qm-master", cursors)
		if err != nil {
			t.Fatal(err)
		}
		for _, entry := range page.Entries {
			seen = append(seen, entry.Text[:4])
		}
		cursors = page.Cursors
		if !page.HasMore["qm-w1"] {
			break
		}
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
