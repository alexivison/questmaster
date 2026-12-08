//go:build linux || darwin

package workerfeed

import (
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func TestCompactEntriesAreReadBackWithTriggerAndDuration(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	start := time.Date(2026, 12, 8, 9, 0, 0, 0, time.UTC)
	record := func(at time.Time, text, trigger string, durationMS int64) {
		t.Helper()
		entry := map[string]interface{}{"chat_kind": KindCompact, "chat_text": text, "chat_reason": trigger}
		if durationMS > 0 {
			entry["chat_duration_ms"] = durationMS
		}
		event := &state.StateEvent{Ts: at, Agent: "claude", Role: "agent", Action: "compacting", Fields: map[string]interface{}{"chat_entries": []interface{}{entry}}}
		if err := state.UpdateAndLogAt(root, "qm-w1", event, func(*state.SessionState) bool { return false }); err != nil {
			t.Fatal(err)
		}
	}
	record(start, "compacting", "manual", 0)
	record(start.Add(12300*time.Millisecond), "compacted", "manual", 12300)
	record(start.Add(time.Minute), "compacting", "auto", 0)
	record(start.Add(2*time.Minute), "failed", "auto", 45000)
	record(start.Add(3*time.Minute), "compacting", "auto", 0)
	record(start.Add(4*time.Minute), "ended", "auto", 0)

	type got struct {
		kind, text, reason string
		durationMS         int64
	}
	want := []got{
		{KindCompact, "compacting", "manual", 0},
		{KindCompact, "compacted", "manual", 12300},
		{KindCompact, "compacting", "auto", 0},
		{KindCompact, "failed", "auto", 45000},
		{KindCompact, "compacting", "auto", 0},
		{KindCompact, "ended", "auto", 0},
	}
	check := func(name string, entries []Entry) {
		t.Helper()
		var have []got
		for _, e := range entriesOfKind(entries, KindCompact) {
			have = append(have, got{e.Kind, e.Text, e.Reason, e.DurationMS})
		}
		if len(have) != len(want) {
			t.Fatalf("%s: entries = %+v, want %+v", name, have, want)
		}
		for i := range want {
			if have[i] != want[i] {
				t.Fatalf("%s: entry %d = %+v, want %+v", name, i, have[i], want[i])
			}
		}
	}
	page, err := ReadHistory(root, "qm-master", "qm-w1", "", MaxLimit)
	if err != nil {
		t.Fatal(err)
	}
	check("history", page.Entries)
	// The app's first load and its incremental reads keep them too.
	initial, err := ReadSinceWithVisibleWorkers(root, "qm-master", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	check("first load", initial.Entries)

	text := RenderText(page.Entries, false)
	for _, line := range []string{
		"[Compact] Compacting (manual)",
		"[Compact] Compacted (manual, 12.3s)",
		"[Compact] Compaction failed (auto, 45s)",
		"[Compact] Compaction ended (auto)",
	} {
		if !strings.Contains(text, line) {
			t.Errorf("rendered text lacks %q:\n%s", line, text)
		}
	}
}
