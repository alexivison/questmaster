//go:build linux || darwin

package workerfeed

import (
	"slices"
	"strings"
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

func TestSubagentEntriesAndTheirText(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	at := time.Date(2026, 12, 24, 9, 0, 0, 0, time.UTC)
	entry := func(kind, text, id string) map[string]interface{} {
		return map[string]interface{}{"chat_kind": kind, "chat_text": text, "chat_subagent": id}
	}
	said := entry("summon", "Plan", "p1")
	said["chat_summary"] = "Draft the steps"
	event := state.StateEvent{Ts: at, Action: "subagent_start", Fields: map[string]interface{}{
		"chat_entries": []interface{}{
			// A task can land before its summon.
			entry(KindTask, "Find the callers of sortKey", "a1"),
			entry("summon", "Explore", "a1"),
			said,
			// An entry written before sub-agents had IDs.
			map[string]interface{}{"chat_kind": "summon", "chat_text": "Explore"},
			entry(KindTask, "Nobody summoned", "a9"),
			entry("dismiss", "Explore", "a1"),
		},
	}}
	if err := state.UpdateAndLogAt(root, "qm-w1", &event, func(*state.SessionState) bool { return false }); err != nil {
		t.Fatal(err)
	}
	page, err := ReadHistory(root, "qm-master", "qm-w1", "", MaxLimit)
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, e := range page.Entries {
		got = append(got, e.Kind+" "+e.SubagentID+" "+e.Text+" "+e.Summary)
	}
	want := []string{
		"task a1 Find the callers of sortKey ", "summon a1 Explore ", "summon p1 Plan Draft the steps",
		"summon  Explore ", "task a9 Nobody summoned ", "dismiss a1 Explore ",
	}
	if !slices.Equal(got, want) {
		t.Errorf("entries = %q, want %q", got, want)
	}

	var lines []string
	for _, line := range strings.Split(RenderText(page.Entries, false), "\n")[1:] {
		_, text, _ := strings.Cut(line, ": ")
		lines = append(lines, text)
	}
	wantLines := []string{"Explore — Find the callers of sortKey", "Plan — Draft the steps", "Explore", "Explore"}
	if !slices.Equal(lines, wantLines) {
		t.Errorf("text = %q, want %q", lines, wantLines)
	}
}
