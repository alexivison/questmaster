package state

import (
	"encoding/json"
	"os"
	"reflect"
	"strings"
	"testing"
	"time"
)

func conversationAt(i int) time.Time {
	return time.Date(2026, 12, 9, 10, 0, 0, 0, time.UTC).Add(time.Duration(i) * time.Second)
}

func TestRecordConversationKeepsStateAndMovesSignal(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	id := "qm-conv"
	seed := PaneState{Role: "agent", Agent: "claude", State: "working", Activity: "Edit foo.go", Narration: "reading", LastMessage: "hi", LastChatAt: conversationAt(0)}
	if err := UpdateAndLogAt(root, id, &StateEvent{Ts: conversationAt(0), Action: "seed"}, func(ss *SessionState) bool { ss.Panes["agent"] = seed; return true }); err != nil {
		t.Fatal(err)
	}
	logBefore, err := os.ReadFile(SessionStateLogPath(root, id))
	if err != nil {
		t.Fatal(err)
	}

	if err := RecordConversationAt(t.Context(), root, id, ConversationEntry{Role: ConversationRoleUser, Text: "do it", At: conversationAt(5)}); err != nil {
		t.Fatal(err)
	}
	ss, err := LoadSessionStateAt(root, id)
	if err != nil {
		t.Fatal(err)
	}
	pane := ss.Panes["agent"]
	if !pane.ConversationAt.Equal(conversationAt(5)) {
		t.Fatalf("ConversationAt = %v", pane.ConversationAt)
	}
	pane.ConversationAt = time.Time{}
	if !reflect.DeepEqual(pane, seed) {
		t.Fatalf("pane changed beyond ConversationAt: %+v", pane)
	}
	if logAfter, _ := os.ReadFile(SessionStateLogPath(root, id)); string(logAfter) != string(logBefore) {
		t.Fatal("a conversation entry reached state.jsonl")
	}

	// An older entry still moves the signal forward.
	if err := RecordConversationAt(t.Context(), root, id, ConversationEntry{Role: ConversationRoleAgent, Text: "done", At: conversationAt(1)}); err != nil {
		t.Fatal(err)
	}
	ss, _ = LoadSessionStateAt(root, id)
	if got := ss.Panes["agent"].ConversationAt; !got.After(conversationAt(5)) {
		t.Fatalf("ConversationAt = %v, want after the previous one", got)
	}
}

func TestRecordConversationRefusals(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	for _, tc := range []struct {
		name  string
		id    string
		entry ConversationEntry
	}{
		{"bad id", "../x", ConversationEntry{Role: "user", Text: "x"}},
		{"bad role", "qm-conv", ConversationEntry{Role: "system", Text: "x"}},
		{"empty text", "qm-conv", ConversationEntry{Role: "user", Text: " \n"}},
	} {
		if err := RecordConversationAt(t.Context(), root, tc.id, tc.entry); err == nil {
			t.Errorf("%s: recorded", tc.name)
		}
	}
}

func TestReadConversationBounds(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	id := "qm-conv"
	if entries, truncated, err := ReadConversationAt(root, id, 0); err != nil || len(entries) != 0 || truncated {
		t.Fatalf("no conversation = %v, %v, %v", entries, truncated, err)
	}
	for i := 0; i < 60; i++ {
		role := ConversationRoleUser
		if i%2 == 1 {
			role = ConversationRoleAgent
		}
		if err := RecordConversationAt(t.Context(), root, id, ConversationEntry{Role: role, Text: "m" + string(rune('A'+i%26)) + strings.Repeat("x", i), At: conversationAt(i)}); err != nil {
			t.Fatal(err)
		}
	}
	tests := []struct {
		limit, want int
	}{{0, ConversationDefaultEntries}, {5, 5}, {50, 50}, {500, ConversationMaxEntries}, {-3, ConversationDefaultEntries}}
	for _, tc := range tests {
		entries, truncated, err := ReadConversationAt(root, id, tc.limit)
		if err != nil || len(entries) != tc.want || !truncated {
			t.Fatalf("limit %d: %d entries, truncated %v, %v; want %d", tc.limit, len(entries), truncated, err, tc.want)
		}
		if !entries[len(entries)-1].At.Equal(conversationAt(59)) || !entries[0].At.Before(entries[1].At) {
			t.Fatalf("limit %d: not the newest entries, oldest first: %v .. %v", tc.limit, entries[0].At, entries[len(entries)-1].At)
		}
	}
	entries, truncated, err := ReadConversationAt(root, id, 100)
	if err != nil || len(entries) != ConversationMaxEntries || !truncated {
		t.Fatalf("over the cap: %d, %v, %v", len(entries), truncated, err)
	}
}

func TestReadConversationTotalRunesKeepsNewestWhole(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	id := "qm-conv"
	big := strings.Repeat("猫", ConversationEntryRunes)
	for i := 0; i < 4; i++ {
		if err := RecordConversationAt(t.Context(), root, id, ConversationEntry{Role: ConversationRoleAgent, Text: big, At: conversationAt(i)}); err != nil {
			t.Fatal(err)
		}
	}
	entries, truncated, err := ReadConversationAt(root, id, 50)
	if err != nil || !truncated || len(entries) != 2 {
		t.Fatalf("2 x %d runes fit in %d: got %d entries, truncated %v, %v", ConversationEntryRunes, ConversationMaxRunes, len(entries), truncated, err)
	}
	if !entries[1].At.Equal(conversationAt(3)) || entries[1].Text != big {
		t.Fatal("the newest entry is not whole")
	}

	// A newest entry bigger than the total (cannot happen with the entry cap, but the read must still keep it).
	if err := RecordConversationAt(t.Context(), root, id, ConversationEntry{Role: ConversationRoleUser, Text: "after", At: conversationAt(9)}); err != nil {
		t.Fatal(err)
	}
	entries, _, _ = ReadConversationAt(root, id, 50)
	if entries[len(entries)-1].Text != "after" || len(entries) < 2 {
		t.Fatalf("entries = %d, newest %q", len(entries), entries[len(entries)-1].Text)
	}
}

func TestConversationRotationKeepsARollingWindowAndSkipsBadLines(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	id := "qm-conv"
	chunk := strings.Repeat("a", ConversationEntryRunes/2)
	// Enough to rotate twice over: each entry is ~16 KB.
	total := int(ConversationLogMaxSize/len(chunk))*2 + 10
	for i := 0; i < total; i++ {
		if err := RecordConversationAt(t.Context(), root, id, ConversationEntry{Role: ConversationRoleAgent, Text: chunk, At: conversationAt(i)}); err != nil {
			t.Fatal(err)
		}
	}
	path := SessionConversationLogPath(root, id)
	for _, p := range []string{path, path + ".1"} {
		info, err := os.Stat(p)
		if err != nil || info.Size() > ConversationLogMaxSize+int64(len(chunk))+1024 {
			t.Fatalf("%s: %v, %v", p, info, err)
		}
	}
	if _, err := os.Stat(path + ".2"); err == nil {
		t.Fatal("more than one rolled file")
	}
	f, _ := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0o600)
	_, _ = f.WriteString("not json\n{\"role\":\"system\",\"text\":\"x\"}\n{\"role\":\"user\",\"text\":\"\"}\n")
	f.Close()
	entries, _, err := ReadConversationAt(root, id, 50)
	if err != nil || len(entries) == 0 || !entries[len(entries)-1].At.Equal(conversationAt(total-1)) {
		t.Fatalf("read after bad lines: %d entries, %v", len(entries), err)
	}
	// One live and one rolled file always hold a max request.
	if len(entries) < 4 {
		t.Fatalf("only %d entries survive rotation", len(entries))
	}
}

func TestReadConversationDropsLinesShownTwiceByARotation(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	id := "qm-conv"
	if err := RecordConversationAt(t.Context(), root, id, ConversationEntry{Role: ConversationRoleUser, Text: "once", At: conversationAt(1)}); err != nil {
		t.Fatal(err)
	}
	path := SessionConversationLogPath(root, id)
	data, _ := os.ReadFile(path)
	if err := os.WriteFile(path+".1", data, 0o600); err != nil {
		t.Fatal(err)
	}
	entries, truncated, err := ReadConversationAt(root, id, 10)
	if err != nil || len(entries) != 1 || truncated {
		t.Fatalf("entries = %v, truncated %v, %v", entries, truncated, err)
	}
}

func TestCapConversationText(t *testing.T) {
	t.Parallel()
	if got := CapConversationText("  a\r\nb\rc \n"); got != "a\nb\nc" {
		t.Fatalf("got %q", got)
	}
	long := strings.Repeat("é", ConversationEntryRunes+10)
	got := CapConversationText(long)
	if r := []rune(got); len(r) != ConversationEntryRunes || !strings.HasSuffix(got, "...") {
		t.Fatalf("cut to %d runes, ends %q", len(r), got[len(got)-5:])
	}
}

// A handoff does not answer the master's instructions, so what says whether it was
// told about them carries over.
func TestHandoffResetKeepsTheSilentAlert(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	id := "qm-conv"
	if err := SetBriefedAt(t.Context(), root, id, conversationAt(1)); err != nil {
		t.Fatal(err)
	}
	if err := MarkSilentAlerted(t.Context(), root, id, conversationAt(1)); err != nil {
		t.Fatal(err)
	}
	if err := OpenStore(root).ResetHandoffActivity(t.Context(), id, "claude"); err != nil {
		t.Fatal(err)
	}
	ss, err := LoadSessionStateAt(root, id)
	if err != nil {
		t.Fatal(err)
	}
	if pane := ss.Panes["agent"]; !pane.BriefedAt.Equal(conversationAt(1)) || !pane.SilentAlertedFor.Equal(conversationAt(1)) {
		t.Fatalf("after the reset: briefed %v alerted %v", pane.BriefedAt, pane.SilentAlertedFor)
	}
}

func TestHandoffResetKeepsTheConversationSignal(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	id := "qm-conv"
	if err := RecordConversationAt(t.Context(), root, id, ConversationEntry{Role: ConversationRoleUser, Text: "hi", At: conversationAt(3)}); err != nil {
		t.Fatal(err)
	}
	if err := OpenStore(root).ResetHandoffActivity(t.Context(), id, "claude"); err != nil {
		t.Fatal(err)
	}
	ss, err := LoadSessionStateAt(root, id)
	if err != nil || !ss.Panes["agent"].ConversationAt.Equal(conversationAt(3)) {
		t.Fatalf("after the reset: %+v, %v", ss.Panes["agent"].ConversationAt, err)
	}
}

func TestConversationDropsClaudeWrappers(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	id := "qm-conv"
	paste := func(text string) string {
		return "<pasted_content id=\"c7f2\">\n" + text + "\n</pasted_content id=\"c7f2\">"
	}
	report := "<cross-session-message from-name=\"Questmaster\">\n[WORKER:qm-9] done\n</cross-session-message>"

	// Recording unwraps a user entry's paste and leaves an agent entry alone.
	if err := RecordConversationAt(t.Context(), root, id, ConversationEntry{Role: ConversationRoleUser, Text: paste("first\n\nsecond"), At: conversationAt(1)}); err != nil {
		t.Fatal(err)
	}
	if err := RecordConversationAt(t.Context(), root, id, ConversationEntry{Role: ConversationRoleAgent, Text: "quoting " + paste("x"), At: conversationAt(2)}); err != nil {
		t.Fatal(err)
	}
	if err := RecordConversationAt(t.Context(), root, id, ConversationEntry{Role: ConversationRoleUser, Text: paste(" \n"), At: conversationAt(3)}); err == nil {
		t.Fatal("an empty paste was recorded")
	}
	// Lines written before the unwrap existed are cleaned when served.
	old := []ConversationEntry{
		{Role: ConversationRoleUser, Text: paste("old paste"), At: conversationAt(4)},
		{Role: ConversationRoleUser, Text: report, At: conversationAt(5)},
		{Role: ConversationRoleUser, Text: "typed " + paste("beside"), At: conversationAt(6)},
		{Role: ConversationRoleUser, Text: paste(" \n"), At: conversationAt(7)},
		{Role: ConversationRoleUser, Text: "plain", At: conversationAt(8)},
	}
	var lines strings.Builder
	for _, e := range old {
		data, err := json.Marshal(e)
		if err != nil {
			t.Fatal(err)
		}
		lines.Write(data)
		lines.WriteByte('\n')
	}
	f, err := os.OpenFile(SessionConversationLogPath(root, id), os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteString(lines.String()); err != nil {
		t.Fatal(err)
	}
	f.Close()

	entries, _, err := ReadConversationAt(root, id, 0)
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, e := range entries {
		got = append(got, e.Role+": "+e.Text)
	}
	want := []string{
		"user: first\n\nsecond",
		"agent: quoting " + paste("x"),
		"user: old paste",
		"user: typed beside",
		"user: plain",
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("served entries = %q, want %q", got, want)
	}
}
