package state

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"reflect"
	"sort"
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/alexivison/questmaster/internal/conversation"
)

// readConversationWhole is the reader as it was before the tail read: every line of both
// files, folded, filtered, ordered and cut to the window. The tail read must serve the same.
func readConversationWhole(t *testing.T, root, id string, limit int) ([]ConversationEntry, bool) {
	t.Helper()
	if limit <= 0 {
		limit = ConversationDefaultEntries
	}
	limit = min(limit, ConversationMaxEntries)
	path := SessionConversationLogPath(root, id)
	var all []ConversationEntry
	receipts := map[int64]conversationReceiptLine{}
	for _, p := range []string{path, path + ".1"} {
		data, err := os.ReadFile(p)
		if os.IsNotExist(err) {
			continue
		}
		if err != nil {
			t.Fatal(err)
		}
		scanner := bufio.NewScanner(bytes.NewReader(data))
		scanner.Buffer(nil, conversationLineMax)
		for scanner.Scan() {
			var line conversationFileLine
			if json.Unmarshal(scanner.Bytes(), &line) != nil {
				continue
			}
			if line.Receipt != "" {
				if !line.For.IsZero() {
					receipts[line.For.UnixNano()] = conversationReceiptLine{Role: line.Role, Receipt: line.Receipt, For: line.For, At: line.At}
				}
				continue
			}
			if e := line.ConversationEntry; e.Text != "" && (e.Role == ConversationRoleUser || e.Role == ConversationRoleAgent) {
				all = append(all, e)
			}
		}
	}
	folded := all[:0]
	for _, e := range all {
		if e.Role == ConversationRoleUser {
			if r, ok := receipts[e.At.UnixNano()]; ok {
				if r.Receipt == ConversationReceiptWithdrawn {
					continue
				}
				if e.TakenAt.IsZero() {
					e.TakenAt = r.At.UTC()
				}
			}
			if conversation.Classify(e.Text).Kind == conversation.Automated {
				continue
			}
			e.Text = strings.TrimSpace(conversation.UnwrapPaste(e.Text))
		}
		folded = append(folded, e)
	}
	sort.SliceStable(folded, func(i, j int) bool { return folded[i].At.Before(folded[j].At) })
	type key struct {
		role, text string
		at         int64
	}
	seen := map[key]bool{}
	unique := folded[:0]
	for _, e := range folded {
		k := key{e.Role, e.Text, e.At.UnixNano()}
		if !seen[k] {
			seen[k] = true
			unique = append(unique, e)
		}
	}
	runes, start := 0, len(unique)
	for start > 0 && len(unique)-start < limit {
		n := utf8.RuneCountInString(unique[start-1].Text)
		if len(unique)-start > 0 && runes+n > ConversationMaxRunes {
			break
		}
		runes += n
		start--
	}
	return unique[start:], start > 0
}

func requireSameAsWhole(t *testing.T, root, id string, limit int) []ConversationEntry {
	t.Helper()
	got, gotTruncated, err := ReadConversationAt(root, id, limit)
	if err != nil {
		t.Fatal(err)
	}
	want, wantTruncated := readConversationWhole(t, root, id, limit)
	if gotTruncated != wantTruncated || !reflect.DeepEqual(got, want) {
		t.Fatalf("limit %d: tail read = %d entries, truncated %v; whole read = %d entries, truncated %v\ntail:  %+v\nwhole: %+v", limit, len(got), gotTruncated, len(want), wantTruncated, got, want)
	}
	return got
}

func recordTurns(t *testing.T, root, id string, from, to int) {
	t.Helper()
	for i := from; i < to; i++ {
		role := ConversationRoleUser
		if i%2 == 1 {
			role = ConversationRoleAgent
		}
		if err := RecordConversationAt(t.Context(), root, id, ConversationEntry{Role: role, Text: fmt.Sprintf("turn %d", i), At: conversationAt(i)}); err != nil {
			t.Fatal(err)
		}
	}
}

func TestScanLinesBackwardSeesEveryLineLastFirst(t *testing.T) {
	t.Parallel()
	long := strings.Repeat("b", 100<<10) // several blocks
	over := strings.Repeat("o", conversationLineMax+1)
	tests := []struct {
		name string
		body string
		want []string
	}{
		{"empty", "", nil},
		{"one line", "a\n", []string{"a"}},
		{"no final newline", "a\nb", []string{"b", "a"}},
		{"blank lines skipped", "a\n\n\nb\n", []string{"b", "a"}},
		{"lines across blocks", long + "\nx\n" + long + "\n" + long, []string{long, long, "x", long}},
		{"a line over the cap is skipped", "a\n" + over + "\nb\n", []string{"b", "a"}},
		{"an over-long first line is skipped", over + "\nb\n", []string{"b"}},
		{"an over-long last line is skipped", "a\n" + over, []string{"a"}},
	}
	for _, tc := range tests {
		path := t.TempDir() + "/log"
		if err := os.WriteFile(path, []byte(tc.body), 0o600); err != nil {
			t.Fatal(err)
		}
		f, err := os.Open(path)
		if err != nil {
			t.Fatal(err)
		}
		var got []string
		if err := scanLinesBackward(f, func(line []byte) bool { got = append(got, string(line)); return true }); err != nil {
			t.Fatalf("%s: %v", tc.name, err)
		}
		f.Close()
		if !reflect.DeepEqual(got, tc.want) {
			t.Fatalf("%s: lines = %d, want %d", tc.name, len(got), len(tc.want))
		}
	}

	path := t.TempDir() + "/log"
	if err := os.WriteFile(path, []byte("a\nb\nc\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	f, _ := os.Open(path)
	defer f.Close()
	var got []string
	_ = scanLinesBackward(f, func(line []byte) bool { got = append(got, string(line)); return len(got) < 2 })
	if !reflect.DeepEqual(got, []string{"c", "b"}) {
		t.Fatalf("stopped scan = %v", got)
	}
}

func TestTailReadServesTheNewestWindowOfALongLog(t *testing.T) {
	t.Parallel()
	root, id := t.TempDir(), "qm-tail"
	recordTurns(t, root, id, 0, 400)
	for _, tc := range []struct{ limit, want int }{{0, ConversationDefaultEntries}, {1, 1}, {7, 7}, {20, 20}, {50, 50}, {500, ConversationMaxEntries}} {
		got := requireSameAsWhole(t, root, id, tc.limit)
		if len(got) != tc.want || got[len(got)-1].Text != "turn 399" {
			t.Fatalf("limit %d: %d entries, newest %q", tc.limit, len(got), got[len(got)-1].Text)
		}
	}
}

func TestTailReadStopsAfterTheWindow(t *testing.T) {
	t.Parallel()
	root, id := t.TempDir(), "qm-tail"
	recordTurns(t, root, id, 0, 200)
	// A line far back that sorts into the window if it were read: the read has stopped by then.
	path := SessionConversationLogPath(root, id)
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	stray, _ := json.Marshal(ConversationEntry{Role: ConversationRoleAgent, Text: "stray", At: conversationAt(10000)})
	if err := os.WriteFile(path, append(append(stray, '\n'), data...), 0o600); err != nil {
		t.Fatal(err)
	}
	got, truncated, err := ReadConversationAt(root, id, 20)
	if err != nil || !truncated || len(got) != 20 || got[19].Text != "turn 199" {
		t.Fatalf("got %d entries, truncated %v, %v", len(got), truncated, err)
	}
}

func TestTailReadFoldsReceiptsOfTheWindow(t *testing.T) {
	t.Parallel()
	root, id := t.TempDir(), "qm-tail"
	ctx := t.Context()
	queue := func(i int) {
		t.Helper()
		if err := RecordConversationAt(ctx, root, id, ConversationEntry{Role: ConversationRoleUser, Text: fmt.Sprintf("queued %d", i), At: conversationAt(i), Queued: true}); err != nil {
			t.Fatal(err)
		}
	}
	resolve := func(i int, receipt string, at int) {
		t.Helper()
		if err := ResolveConversationQueued(ctx, root, id, []ConversationResolution{{For: conversationAt(i), Receipt: receipt, At: conversationAt(at)}}); err != nil {
			t.Fatal(err)
		}
	}
	// Queued long before the window, taken at once: its receipt is in the window, its entry is not.
	queue(1)
	recordTurns(t, root, id, 2, 100)
	resolve(1, ConversationReceiptTaken, 99)
	// Queued inside the window, its receipts after more lines.
	queue(120)
	queue(121)
	queue(122)
	recordTurns(t, root, id, 123, 130)
	resolve(120, ConversationReceiptTaken, 128)
	resolve(122, ConversationReceiptWithdrawn, 129)
	recordTurns(t, root, id, 130, 140)
	// A queued entry nothing resolves stays queued.
	got := requireSameAsWhole(t, root, id, 20)
	byText := map[string]ConversationEntry{}
	for _, e := range got {
		byText[e.Text] = e
	}
	if e := byText["queued 120"]; !e.TakenAt.Equal(conversationAt(128)) {
		t.Fatalf("taken entry = %+v", e)
	}
	if e, ok := byText["queued 121"]; !ok || !e.Queued || !e.TakenAt.IsZero() {
		t.Fatalf("unresolved entry = %+v, %v", e, ok)
	}
	if _, ok := byText["queued 122"]; ok {
		t.Fatal("a withdrawn entry was served")
	}
	// A withdrawn entry does not count against the window: it still holds 20 others.
	if len(got) != 20 {
		t.Fatalf("%d entries", len(got))
	}
	// A wider window reaches the entry whose receipt came 98 lines later.
	got = requireSameAsWhole(t, root, id, 50)
	if len(got) != 50 {
		t.Fatalf("%d entries", len(got))
	}
}

func TestTailReadFoldsAReceiptForAnEntryFarBack(t *testing.T) {
	t.Parallel()
	root, id := t.TempDir(), "qm-tail"
	ctx := t.Context()
	// The entry is the oldest of a window whose newest line is its receipt.
	recordTurns(t, root, id, 0, 30)
	if err := RecordConversationAt(ctx, root, id, ConversationEntry{Role: ConversationRoleUser, Text: "waiting", At: conversationAt(40), Queued: true}); err != nil {
		t.Fatal(err)
	}
	recordTurns(t, root, id, 41, 60)
	if err := ResolveConversationQueued(ctx, root, id, []ConversationResolution{{For: conversationAt(40), Receipt: ConversationReceiptTaken, At: conversationAt(61)}}); err != nil {
		t.Fatal(err)
	}
	got := requireSameAsWhole(t, root, id, 20)
	if got[0].Text != "waiting" || !got[0].TakenAt.Equal(conversationAt(61)) {
		t.Fatalf("oldest entry = %+v", got[0])
	}
}

func TestTailReadCrossesTheRotatedFile(t *testing.T) {
	t.Parallel()
	root, id := t.TempDir(), "qm-tail"
	ctx := t.Context()
	chunk := strings.Repeat("a", ConversationEntryRunes/2)
	per := int(ConversationLogMaxSize / len(chunk))
	// The oldest entry is queued; its file rolls; its receipt lands in the live file.
	if err := RecordConversationAt(ctx, root, id, ConversationEntry{Role: ConversationRoleUser, Text: "queued", At: conversationAt(0), Queued: true}); err != nil {
		t.Fatal(err)
	}
	for i := 1; i < per+8; i++ {
		if err := RecordConversationAt(ctx, root, id, ConversationEntry{Role: ConversationRoleAgent, Text: chunk, At: conversationAt(i)}); err != nil {
			t.Fatal(err)
		}
	}
	live := SessionConversationLogPath(root, id)
	if _, err := os.Stat(live + ".1"); err != nil {
		t.Fatalf("no rolled file: %v", err)
	}
	if err := ResolveConversationQueued(ctx, root, id, []ConversationResolution{{For: conversationAt(0), Receipt: ConversationReceiptTaken, At: conversationAt(5000)}}); err != nil {
		t.Fatal(err)
	}
	for _, limit := range []int{3, 20, 50} {
		requireSameAsWhole(t, root, id, limit)
	}
	// The newest entries, 32,000 runes each, fill the rune total from the live file alone.
	if got, truncated, _ := ReadConversationAt(root, id, 50); !truncated || len(got) != 4 {
		t.Fatalf("rune-bound window = %d entries, truncated %v", len(got), truncated)
	}

	// A window that reaches into the rolled file for the entry its live receipt names.
	root, id = t.TempDir(), "qm-tail2"
	if err := RecordConversationAt(ctx, root, id, ConversationEntry{Role: ConversationRoleUser, Text: "queued", At: conversationAt(0), Queued: true}); err != nil {
		t.Fatal(err)
	}
	recordTurns(t, root, id, 1, 5)
	live = SessionConversationLogPath(root, id)
	if err := os.Rename(live, live+".1"); err != nil {
		t.Fatal(err)
	}
	if err := ResolveConversationQueued(ctx, root, id, []ConversationResolution{{For: conversationAt(0), Receipt: ConversationReceiptTaken, At: conversationAt(7)}}); err != nil {
		t.Fatal(err)
	}
	recordTurns(t, root, id, 8, 10)
	got := requireSameAsWhole(t, root, id, 20)
	if len(got) != 7 || got[0].Text != "queued" || !got[0].TakenAt.Equal(conversationAt(7)) {
		t.Fatalf("entries = %+v", got)
	}
}

func TestTailReadOfAShortLog(t *testing.T) {
	t.Parallel()
	root, id := t.TempDir(), "qm-tail"
	if got, truncated, err := ReadConversationAt(root, id, 20); err != nil || len(got) != 0 || truncated {
		t.Fatalf("no log = %v, %v, %v", got, truncated, err)
	}
	recordTurns(t, root, id, 0, 3)
	got := requireSameAsWhole(t, root, id, 20)
	if len(got) != 3 || got[0].Text != "turn 0" {
		t.Fatalf("short log = %+v", got)
	}
	if _, truncated, _ := ReadConversationAt(root, id, 3); truncated {
		t.Fatal("a log that fits was truncated")
	}
	if _, truncated, _ := ReadConversationAt(root, id, 2); !truncated {
		t.Fatal("a log that does not fit was not truncated")
	}
}
