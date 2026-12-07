package sessionsize

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// claudeEntry is one assistant transcript entry with invented content.
func claudeEntry(id, request string, input, output, read, write int64, extra string) string {
	return fmt.Sprintf(`{"type":"assistant","requestId":%q,"timestamp":"2026-01-02T03:04:05.123Z"%s,"message":{"id":%q,"model":"claude-example","content":[{"type":"text","text":"hello"}],"usage":{"input_tokens":%d,"output_tokens":%d,"cache_read_input_tokens":%d,"cache_creation_input_tokens":%d}}}`,
		request, extra, id, input, output, read, write)
}

func codexEvent(totalInput, totalCached, totalOutput, totalAll, lastInput, window int64) string {
	return fmt.Sprintf(`{"timestamp":"2026-01-02T03:04:06.500Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":%d,"cached_input_tokens":%d,"cache_write_input_tokens":0,"output_tokens":%d,"reasoning_output_tokens":0,"total_tokens":%d},"last_token_usage":{"input_tokens":%d,"cached_input_tokens":0,"cache_write_input_tokens":0,"output_tokens":5,"reasoning_output_tokens":0,"total_tokens":0},"model_context_window":%d}}}`,
		totalInput, totalCached, totalOutput, totalAll, lastInput, window)
}

func writeLines(t *testing.T, path string, lines ...string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
}

func appendText(t *testing.T, path, text string) {
	t.Helper()
	f, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if _, err := f.WriteString(text); err != nil {
		t.Fatal(err)
	}
}

func TestUpdateClaudeDeduplicatesRequestEntries(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "conv.jsonl")
	writeLines(t, path,
		`{"type":"user","message":{"content":"hi"}}`,
		claudeEntry("msg_1", "req_1", 3, 100, 1000, 200, ""),
		claudeEntry("msg_1", "req_1", 3, 100, 1000, 200, ""),
		claudeEntry("msg_1", "req_1", 3, 100, 1000, 200, ""),
		claudeEntry("msg_2", "req_2", 4, 50, 1300, 20, ""),
		`not json at all`,
	)
	var conv state.ConversationState
	if !Update("claude", path, &conv) {
		t.Fatal("Update reported no change")
	}
	want := state.SessionSize{
		Requests:      2,
		ContextTokens: 4 + 1300 + 20,
		Totals:        state.TokenUsage{InputTokens: 7, OutputTokens: 150, CacheReadTokens: 2300, CacheWriteTokens: 220},
		ObservedAt:    time.Date(2026, 1, 2, 3, 4, 5, 123_000_000, time.UTC),
	}
	if conv.Size != want {
		t.Fatalf("size = %+v, want %+v", conv.Size, want)
	}
}

func TestUpdateClaudeRepeatedEntryReplacesUsage(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "conv.jsonl")
	// A streamed entry may be rewritten with its final output count.
	writeLines(t, path,
		claudeEntry("msg_1", "req_1", 3, 10, 500, 0, ""),
		claudeEntry("msg_1", "req_1", 3, 90, 500, 0, ""),
	)
	var conv state.ConversationState
	Update("claude", path, &conv)
	if conv.Size.Requests != 1 || conv.Size.Totals.OutputTokens != 90 || conv.Size.Totals.InputTokens != 3 {
		t.Fatalf("size = %+v", conv.Size)
	}
}

func TestUpdateClaudeSkipsSidechainAndSynthetic(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "conv.jsonl")
	synthetic := strings.Replace(claudeEntry("msg_s", "req_s", 0, 0, 0, 0, ""), "claude-example", "<synthetic>", 1)
	writeLines(t, path,
		claudeEntry("msg_1", "req_1", 3, 10, 500, 0, ""),
		claudeEntry("msg_side", "req_side", 9, 9, 90000, 9, `,"isSidechain":true`),
		synthetic,
		claudeEntry("msg_2", "req_2", 5, 20, 600, 0, `,"isSidechain":false`),
	)
	var conv state.ConversationState
	Update("claude", path, &conv)
	if conv.Size.Requests != 2 || conv.Size.ContextTokens != 605 || conv.Size.Totals.CacheReadTokens != 1100 {
		t.Fatalf("size = %+v", conv.Size)
	}
}

func TestUpdateReadsOnlyNewLinesAndKeepsPartialLine(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "conv.jsonl")
	writeLines(t, path, claudeEntry("msg_1", "req_1", 3, 10, 500, 0, ""))
	var conv state.ConversationState
	Update("claude", path, &conv)
	firstOffset := conv.Transcript.Offset
	if conv.Size.Requests != 1 || firstOffset == 0 {
		t.Fatalf("after first read: %+v offset %d", conv.Size, firstOffset)
	}
	if Update("claude", path, &conv) {
		t.Fatal("an unchanged file reported a change")
	}

	// The next entry is cut off mid-line: nothing counts and the offset holds.
	next := claudeEntry("msg_2", "req_2", 5, 20, 600, 0, "")
	appendText(t, path, next[:len(next)/2])
	if Update("claude", path, &conv) || conv.Transcript.Offset != firstOffset || conv.Size.Requests != 1 {
		t.Fatalf("partial line counted: %+v offset %d", conv.Size, conv.Transcript.Offset)
	}
	appendText(t, path, next[len(next)/2:]+"\n")
	if !Update("claude", path, &conv) || conv.Size.Requests != 2 || conv.Size.ContextTokens != 605 {
		t.Fatalf("completed line not counted: %+v", conv.Size)
	}
	// The earlier lines were not parsed again.
	if conv.Size.Totals.InputTokens != 8 {
		t.Fatalf("totals = %+v", conv.Size.Totals)
	}
}

func TestUpdateDeduplicatesAcrossReads(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "conv.jsonl")
	writeLines(t, path, claudeEntry("msg_1", "req_1", 3, 10, 500, 0, ""))
	var conv state.ConversationState
	Update("claude", path, &conv)
	appendText(t, path, claudeEntry("msg_1", "req_1", 3, 10, 500, 0, "")+"\n")
	Update("claude", path, &conv)
	if conv.Size.Requests != 1 || conv.Size.Totals.InputTokens != 3 {
		t.Fatalf("size = %+v", conv.Size)
	}
}

func TestUpdateRestartsWhenFileChangesOrShrinks(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	path := filepath.Join(dir, "a.jsonl")
	writeLines(t, path,
		claudeEntry("msg_1", "req_1", 3, 10, 500, 0, ""),
		claudeEntry("msg_2", "req_2", 3, 10, 600, 0, ""),
	)
	var conv state.ConversationState
	Update("claude", path, &conv)
	if conv.Size.Requests != 2 {
		t.Fatalf("size = %+v", conv.Size)
	}
	writeLines(t, path, claudeEntry("msg_9", "req_9", 1, 1, 100, 0, ""))
	Update("claude", path, &conv)
	if conv.Size.Requests != 1 || conv.Size.ContextTokens != 101 {
		t.Fatalf("after rewrite: %+v", conv.Size)
	}
	other := filepath.Join(dir, "b.jsonl")
	writeLines(t, other,
		claudeEntry("msg_a", "req_a", 1, 1, 100, 0, ""),
		claudeEntry("msg_b", "req_b", 1, 1, 200, 0, ""),
		claudeEntry("msg_c", "req_c", 1, 1, 300, 0, ""),
	)
	Update("claude", other, &conv)
	if conv.Size.Requests != 3 || conv.Size.ContextTokens != 301 || conv.Transcript.Path != other {
		t.Fatalf("after switching files: %+v", conv.Size)
	}
}

func TestUpdateMissingOrUnusableFileChangesNothing(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	valid := filepath.Join(dir, "conv.jsonl")
	writeLines(t, valid, claudeEntry("msg_1", "req_1", 3, 10, 500, 0, ""))
	var measured state.ConversationState
	Update("claude", valid, &measured)

	for name, path := range map[string]string{
		"missing":   filepath.Join(dir, "missing.jsonl"),
		"directory": dir,
		"relative":  "conv.jsonl",
		"extension": filepath.Join(dir, "conv.txt"),
		"empty":     "",
	} {
		conv := measured
		if Update("claude", path, &conv) || conv != measured {
			t.Errorf("%s: conv changed to %+v", name, conv)
		}
	}
	conv := measured
	if Update("pi", valid, &conv) || conv != measured {
		t.Error("an agent without a transcript source changed the measurements")
	}

	unknown := filepath.Join(dir, "unknown.jsonl")
	writeLines(t, unknown, `{"hello":"world"}`, `[1,2,3]`, `{"type":"assistant","message":{"usage":"many"}}`)
	var conv2 state.ConversationState
	Update("claude", unknown, &conv2)
	if conv2.Size != (state.SessionSize{}) {
		t.Fatalf("unknown format produced %+v", conv2.Size)
	}

	unreadable := filepath.Join(dir, "private.jsonl")
	writeLines(t, unreadable, claudeEntry("msg_1", "req_1", 3, 10, 500, 0, ""))
	if err := os.Chmod(unreadable, 0); err != nil {
		t.Fatal(err)
	}
	if f, err := os.Open(unreadable); err == nil {
		f.Close() // running as a user that can read it anyway
	} else {
		var conv3 state.ConversationState
		if Update("claude", unreadable, &conv3) || conv3.Size != (state.SessionSize{}) {
			t.Fatalf("unreadable file produced %+v", conv3.Size)
		}
	}
}

func TestUpdateSkipsLinesLongerThanTheChunk(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "conv.jsonl")
	huge := strings.Repeat("x", chunkSize+10)
	writeLines(t, path,
		claudeEntry("msg_1", "req_1", 3, 10, 500, 0, ""),
		`{"type":"user","message":{"content":"`+huge+`"}}`,
		claudeEntry("msg_2", "req_2", 5, 20, 600, 0, ""),
	)
	var conv state.ConversationState
	Update("claude", path, &conv)
	if conv.Size.Requests != 2 || conv.Size.ContextTokens != 605 {
		t.Fatalf("size = %+v", conv.Size)
	}
	info, _ := os.Stat(path)
	if conv.Transcript.Offset != info.Size() || conv.Transcript.Skipping {
		t.Fatalf("offset = %d of %d, skipping %v", conv.Transcript.Offset, info.Size(), conv.Transcript.Skipping)
	}
}

func TestUpdateCatchesUpOverSeveralUpdates(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "conv.jsonl")
	filler := `{"type":"user","message":{"content":"` + strings.Repeat("y", 1<<20) + `"}}`
	var lines []string
	for i := range maxChunks*chunkSize/len(filler) + 3 {
		lines = append(lines, filler, claudeEntry(fmt.Sprintf("msg_%d", i), fmt.Sprintf("req_%d", i), 1, 1, int64(i), 0, ""))
	}
	writeLines(t, path, lines...)
	var conv state.ConversationState
	Update("claude", path, &conv)
	first := conv.Size.Requests
	if first == 0 || first >= int64(len(lines)/2) {
		t.Fatalf("one update read %d of %d requests, want a bounded part", first, len(lines)/2)
	}
	for range 10 {
		Update("claude", path, &conv)
	}
	if conv.Size.Requests != int64(len(lines)/2) {
		t.Fatalf("requests = %d, want %d", conv.Size.Requests, len(lines)/2)
	}
}

func TestUpdateCodexTokenCounts(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	writeLines(t, path,
		`{"type":"session_meta","payload":{"id":"thread"}}`,
		`{"type":"event_msg","payload":{"type":"token_count","info":null}}`,
		codexEvent(1000, 0, 50, 1050, 1000, 100000),
		codexEvent(1000, 0, 50, 1050, 1000, 100000), // repeated event
		codexEvent(3000, 1200, 130, 3130, 2000, 100000),
	)
	var conv state.ConversationState
	if !Update("codex", path, &conv) {
		t.Fatal("Update reported no change")
	}
	want := state.SessionSize{
		Requests:      2,
		ContextTokens: 2000,
		ContextWindow: 100000,
		Totals:        state.TokenUsage{InputTokens: 1800, OutputTokens: 130, CacheReadTokens: 1200},
		ObservedAt:    time.Date(2026, 1, 2, 3, 4, 6, 500_000_000, time.UTC),
	}
	if conv.Size != want {
		t.Fatalf("size = %+v, want %+v", conv.Size, want)
	}

	// An event for the same totals later on is not a new request.
	appendText(t, path, codexEvent(3000, 1200, 130, 3130, 2000, 100000)+"\n"+codexEvent(4000, 2200, 200, 4200, 2500, 100000)+"\n")
	Update("codex", path, &conv)
	if conv.Size.Requests != 3 || conv.Size.ContextTokens != 2500 || conv.Size.Totals.OutputTokens != 200 {
		t.Fatalf("size = %+v", conv.Size)
	}
}

func TestUpdateCodexKeepsWindowWhenLaterEventsOmitIt(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	writeLines(t, path,
		codexEvent(1000, 0, 50, 1050, 1000, 100000),
		codexEvent(2000, 0, 80, 2080, 1500, 0),
	)
	var conv state.ConversationState
	Update("codex", path, &conv)
	if conv.Size.ContextWindow != 100000 || conv.Size.ContextTokens != 1500 {
		t.Fatalf("size = %+v", conv.Size)
	}
}

// boundaryEntry is a Claude Code compact_boundary entry with invented content.
func boundaryEntry(uuid string, preTokens int64) string {
	return fmt.Sprintf(`{"type":"system","subtype":"compact_boundary","content":"Conversation compacted","uuid":%q,"timestamp":"2026-01-02T03:04:07.000Z","compactMetadata":{"trigger":"auto","preTokens":%d,"preCompactDiscoveredTools":["Example"]}}`, uuid, preTokens)
}

func TestLastCompactBoundaryFindsTheLatestInTheTail(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "conv.jsonl")
	writeLines(t, path,
		claudeEntry("msg_1", "req_1", 3, 10, 500, 0, ""),
		boundaryEntry("boundary-1", 120_000),
		claudeEntry("msg_2", "req_2", 3, 10, 600, 0, ""),
		// A tool result quoting the marker is not a boundary.
		`{"type":"user","message":{"content":"grep said \"compact_boundary\" in a file"}}`,
		boundaryEntry("boundary-2", 250_000),
		claudeEntry("msg_3", "req_3", 3, 10, 700, 0, ""),
	)
	got, ok := LastCompactBoundary(path)
	if !ok || got.ID != "boundary-2" || got.PreTokens != 250_000 {
		t.Fatalf("boundary = %+v, %v, want boundary-2 with 250000", got, ok)
	}
}

func TestLastCompactBoundaryReadsOnlyTheTail(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "conv.jsonl")
	filler := claudeEntry("msg_f", "req_f", 3, 10, 500, 0, `,"pad":"`+strings.Repeat("x", 1000)+`"`)
	lines := []string{boundaryEntry("too-old", 1)}
	for range chunkSize/len(filler) + 10 {
		lines = append(lines, filler)
	}
	writeLines(t, path, lines...)
	if got, ok := LastCompactBoundary(path); ok {
		t.Fatalf("boundary = %+v, want none: it is older than the tail that is read", got)
	}
	appendText(t, path, boundaryEntry("recent", 300_000)+"\n")
	if got, ok := LastCompactBoundary(path); !ok || got.ID != "recent" || got.PreTokens != 300_000 {
		t.Fatalf("boundary = %+v, %v, want the recent one", got, ok)
	}
}

func TestLastCompactBoundaryUnusableInput(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	empty := filepath.Join(dir, "empty.jsonl")
	writeLines(t, empty)
	none := filepath.Join(dir, "none.jsonl")
	writeLines(t, none, claudeEntry("msg_1", "req_1", 3, 10, 500, 0, ""))
	noID := filepath.Join(dir, "noid.jsonl")
	writeLines(t, noID, `{"type":"system","subtype":"compact_boundary","compactMetadata":{"preTokens":5}}`)
	for name, path := range map[string]string{
		"empty file": empty, "no boundary": none, "no id": noID,
		"missing": filepath.Join(dir, "missing.jsonl"), "relative": "conv.jsonl", "not jsonl": filepath.Join(dir, "conv.txt"),
	} {
		if got, ok := LastCompactBoundary(path); ok {
			t.Errorf("%s: boundary = %+v, want none", name, got)
		}
	}
}

func TestUpdateCodexIgnoresTheZeroContextWrittenAfterACompaction(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	writeLines(t, path, codexEvent(5000, 0, 100, 5100, 4000, 200000))
	var conv state.ConversationState
	Update("codex", path, &conv)
	// Codex repeats the cumulative total with a zero last request after a compaction.
	appendText(t, path, codexEvent(5000, 0, 100, 5100, 0, 200000)+"\n")
	Update("codex", path, &conv)
	if conv.Size.ContextTokens != 4000 || conv.Size.Requests != 1 {
		t.Fatalf("size = %+v, want the context before the zero kept and no new request", conv.Size)
	}
	appendText(t, path, codexEvent(6000, 0, 150, 6150, 900, 200000)+"\n")
	Update("codex", path, &conv)
	if conv.Size.ContextTokens != 900 || conv.Size.Requests != 2 {
		t.Fatalf("size = %+v, want the next request's context", conv.Size)
	}
}
