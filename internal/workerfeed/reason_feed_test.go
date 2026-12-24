//go:build linux || darwin

package workerfeed

import (
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func TestEntrySummaryAndBlockedReason(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	at := time.Date(2026, 12, 24, 9, 0, 0, 0, time.UTC)
	event := state.StateEvent{Ts: at, Action: "tool_start", Activity: "Read: feed.go", Fields: map[string]interface{}{
		"chat_entries": []interface{}{
			// An entry written before actions carried their own detail.
			map[string]interface{}{"chat_kind": "action", "chat_text": "Read"},
			map[string]interface{}{"chat_kind": "action", "chat_text": "Read", "chat_summary": "Read: internal/workerfeed/feed.go"},
		},
	}}
	if err := state.UpdateAndLogAt(root, "qm-w1", &event, func(*state.SessionState) bool { return false }); err != nil {
		t.Fatal(err)
	}
	if err := RecordBlockedAt(root, "qm-w1", "Waiting with GITHUB_TOKEN=abc", at.Add(time.Second)); err != nil {
		t.Fatal(err)
	}

	page, err := ReadHistory(root, "qm-master", "qm-w1", "", MaxLimit)
	if err != nil {
		t.Fatal(err)
	}
	type got struct{ kind, summary, reason string }
	want := []got{
		{"action", "Read: feed.go", ""},
		{"action", "Read: internal/workerfeed/feed.go", ""},
		{"status", "", "Waiting with GITHUB_TOKEN=[redacted]"},
	}
	if len(page.Entries) != len(want) {
		t.Fatalf("entries = %+v, want %d", page.Entries, len(want))
	}
	for i, e := range page.Entries {
		if g := (got{e.Kind, e.Summary, e.Reason}); g != want[i] {
			t.Errorf("entry %d = %+v, want %+v", i, g, want[i])
		}
	}
}
