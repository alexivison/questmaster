// Package sessionsize measures a conversation's size from its agent's own
// transcript file: Claude Code's project transcript and Codex's rollout.
//
// A transcript is append-only JSONL. Update remembers the offset it reached in
// the conversation's TranscriptCursor and parses only the lines added since, so
// a hook never rescans a file. A missing, unreadable or unrecognised
// transcript changes nothing: the measurements stay as they were.
package sessionsize

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

const (
	// chunkSize is the most one read holds in memory. A single line longer
	// than this is skipped.
	chunkSize = 2 << 20
	// maxChunks bounds one update, so a first look at a very large file
	// catches up over a few hooks and not inside one.
	maxChunks = 8
)

// CompactBoundary is a Claude Code compaction as its transcript records it.
type CompactBoundary struct {
	// ID identifies the entry, so one compaction is counted once.
	ID string
	// PreTokens is the context size the compaction summarised.
	PreTokens int64
}

// LastCompactBoundary returns the latest compact_boundary entry in the last
// chunkSize bytes of a Claude Code transcript. It reads the tail only, never
// the whole file.
func LastCompactBoundary(path string) (CompactBoundary, bool) {
	if !filepath.IsAbs(path) || filepath.Ext(path) != ".jsonl" {
		return CompactBoundary{}, false
	}
	f, err := os.Open(path)
	if err != nil {
		return CompactBoundary{}, false
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() == 0 {
		return CompactBoundary{}, false
	}
	start := max(info.Size()-chunkSize, 0)
	buf := make([]byte, info.Size()-start)
	n, _ := f.ReadAt(buf, start)
	buf = buf[:n]
	if start > 0 {
		// The first line is probably cut off.
		newline := bytes.IndexByte(buf, '\n')
		if newline < 0 {
			return CompactBoundary{}, false
		}
		buf = buf[newline+1:]
	}
	for len(buf) > 0 {
		line := bytes.TrimRight(buf, "\n")
		if newline := bytes.LastIndexByte(line, '\n'); newline >= 0 {
			buf, line = line[:newline+1], line[newline+1:]
		} else {
			buf = nil
		}
		if boundary, ok := parseCompactBoundary(line); ok {
			return boundary, true
		}
	}
	return CompactBoundary{}, false
}

func parseCompactBoundary(line []byte) (CompactBoundary, bool) {
	if !bytes.Contains(line, []byte(`"compact_boundary"`)) {
		return CompactBoundary{}, false
	}
	var entry struct {
		Type            string `json:"type"`
		Subtype         string `json:"subtype"`
		UUID            string `json:"uuid"`
		Timestamp       string `json:"timestamp"`
		CompactMetadata struct {
			PreTokens int64 `json:"preTokens"`
		} `json:"compactMetadata"`
	}
	if json.Unmarshal(line, &entry) != nil || entry.Type != "system" || entry.Subtype != "compact_boundary" {
		return CompactBoundary{}, false
	}
	id := entry.UUID
	if id == "" {
		id = entry.Timestamp
	}
	return CompactBoundary{ID: id, PreTokens: max(entry.CompactMetadata.PreTokens, 0)}, id != ""
}

// Update folds the transcript lines written since the last call into
// conv.Size and moves conv.Transcript on. It reports whether conv changed.
func Update(agent, path string, conv *state.ConversationState) bool {
	var parse func([]byte, *state.ConversationState)
	switch agent {
	case "claude":
		parse = parseClaudeLine
	case "codex":
		parse = parseCodexLine
	default:
		return false
	}
	if !filepath.IsAbs(path) || filepath.Ext(path) != ".jsonl" {
		return false
	}
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return false
	}

	before := *conv
	cursor := &conv.Transcript
	if cursor.Path != path || info.Size() < cursor.Offset {
		// Another file, or the same one rewritten shorter: measure it afresh.
		conv.Size = state.SessionSize{}
		*cursor = state.TranscriptCursor{Path: path}
	}
	var buf []byte
	for range maxChunks {
		remaining := info.Size() - cursor.Offset
		if remaining <= 0 {
			break
		}
		if buf == nil {
			buf = make([]byte, min(chunkSize, remaining))
		}
		n, _ := f.ReadAt(buf[:min(int64(len(buf)), remaining)], cursor.Offset)
		if n <= 0 || !consume(buf[:n], n == chunkSize, conv, parse) {
			break
		}
	}
	return *conv != before
}

// consume parses the complete lines of one chunk and advances the cursor past
// them. A partial last line is left for the next read. It reports whether the
// cursor moved.
func consume(data []byte, full bool, conv *state.ConversationState, parse func([]byte, *state.ConversationState)) bool {
	cursor := &conv.Transcript
	start := cursor.Offset
	if cursor.Skipping {
		newline := bytes.IndexByte(data, '\n')
		if newline < 0 {
			cursor.Offset += int64(len(data))
			return true
		}
		cursor.Offset += int64(newline + 1)
		cursor.Skipping = false
		data = data[newline+1:]
	}
	end := bytes.LastIndexByte(data, '\n')
	if end < 0 {
		if full {
			// A line fills the whole chunk: it is too long to parse.
			cursor.Offset += int64(len(data))
			cursor.Skipping = true
		}
		return cursor.Offset != start
	}
	for lines := data[:end]; len(lines) > 0; {
		line := lines
		if newline := bytes.IndexByte(lines, '\n'); newline >= 0 {
			line, lines = lines[:newline], lines[newline+1:]
		} else {
			lines = nil
		}
		parse(line, conv)
	}
	cursor.Offset += int64(end + 1)
	return true
}

func parseTime(value string) time.Time {
	at, err := time.Parse(time.RFC3339Nano, value)
	if err != nil {
		return time.Time{}
	}
	return at.UTC()
}

// parseClaudeLine reads one entry of a Claude Code transcript. Every content
// block of a response is its own assistant entry carrying the same usage, so
// entries repeating the previous request's (message ID, request ID) replace it
// instead of adding a request. Entries marked as sidechain (older sub-agent
// traffic) and synthetic ones (no model call) are ignored; current versions
// keep sub-agent traffic in separate files that are never read.
func parseClaudeLine(line []byte, conv *state.ConversationState) {
	if !bytes.Contains(line, []byte(`"usage"`)) {
		return
	}
	var entry struct {
		Type        string `json:"type"`
		IsSidechain bool   `json:"isSidechain"`
		RequestID   string `json:"requestId"`
		Timestamp   string `json:"timestamp"`
		Message     struct {
			ID    string `json:"id"`
			Model string `json:"model"`
			Usage *struct {
				Input      int64 `json:"input_tokens"`
				Output     int64 `json:"output_tokens"`
				CacheRead  int64 `json:"cache_read_input_tokens"`
				CacheWrite int64 `json:"cache_creation_input_tokens"`
			} `json:"usage"`
		} `json:"message"`
	}
	if json.Unmarshal(line, &entry) != nil || entry.Type != "assistant" || entry.IsSidechain ||
		entry.Message.Usage == nil || entry.Message.Model == "<synthetic>" {
		return
	}
	u := entry.Message.Usage
	usage := state.TokenUsage{InputTokens: u.Input, OutputTokens: u.Output, CacheReadTokens: u.CacheRead, CacheWriteTokens: u.CacheWrite}
	if usage.InputTokens < 0 || usage.OutputTokens < 0 || usage.CacheReadTokens < 0 || usage.CacheWriteTokens < 0 ||
		usage == (state.TokenUsage{}) {
		return
	}
	size, cursor := &conv.Size, &conv.Transcript
	key := ""
	if entry.Message.ID != "" || entry.RequestID != "" {
		key = entry.Message.ID + "\x00" + entry.RequestID
	}
	if key != "" && key == cursor.LastKey {
		size.Totals = subtractUsage(size.Totals, cursor.LastRequest)
	} else {
		size.Requests++
	}
	size.Totals = addUsage(size.Totals, usage)
	size.ContextTokens = usage.InputTokens + usage.CacheReadTokens + usage.CacheWriteTokens
	cursor.LastKey, cursor.LastRequest = key, usage
	if at := parseTime(entry.Timestamp); !at.IsZero() {
		size.ObservedAt = at
	}
}

func addUsage(a, b state.TokenUsage) state.TokenUsage {
	return state.TokenUsage{
		InputTokens: a.InputTokens + b.InputTokens, OutputTokens: a.OutputTokens + b.OutputTokens,
		CacheReadTokens: a.CacheReadTokens + b.CacheReadTokens, CacheWriteTokens: a.CacheWriteTokens + b.CacheWriteTokens,
	}
}

func subtractUsage(a, b state.TokenUsage) state.TokenUsage {
	return state.TokenUsage{
		InputTokens: a.InputTokens - b.InputTokens, OutputTokens: a.OutputTokens - b.OutputTokens,
		CacheReadTokens: a.CacheReadTokens - b.CacheReadTokens, CacheWriteTokens: a.CacheWriteTokens - b.CacheWriteTokens,
	}
}

// parseCodexLine reads one line of a Codex rollout. A token_count event
// carries the thread's cumulative usage, the latest request's usage and the
// model's context window; its info is null on events that only update rate
// limits. Codex counts cached tokens inside input_tokens, so the cached part is
// taken out of the input total. A request is counted when the cumulative total
// changes, because Codex repeats events.
func parseCodexLine(line []byte, conv *state.ConversationState) {
	if !bytes.Contains(line, []byte(`"token_count"`)) {
		return
	}
	type usage struct {
		Input      int64 `json:"input_tokens"`
		Cached     int64 `json:"cached_input_tokens"`
		CacheWrite int64 `json:"cache_write_input_tokens"`
		Output     int64 `json:"output_tokens"`
		Total      int64 `json:"total_tokens"`
	}
	var event struct {
		Type      string `json:"type"`
		Timestamp string `json:"timestamp"`
		Payload   struct {
			Type string `json:"type"`
			Info *struct {
				Total  usage `json:"total_token_usage"`
				Last   usage `json:"last_token_usage"`
				Window int64 `json:"model_context_window"`
			} `json:"info"`
		} `json:"payload"`
	}
	if json.Unmarshal(line, &event) != nil || event.Type != "event_msg" || event.Payload.Type != "token_count" ||
		event.Payload.Info == nil {
		return
	}
	info := event.Payload.Info
	total, last := info.Total, info.Last
	if total.Input < 0 || total.Cached < 0 || total.CacheWrite < 0 || total.Output < 0 || last.Input < 0 ||
		total.Cached > total.Input || (total.Input == 0 && total.Output == 0) {
		return
	}
	size, cursor := &conv.Size, &conv.Transcript
	if total.Total != cursor.LastTotal || size.Requests == 0 {
		size.Requests++
	}
	cursor.LastTotal = total.Total
	size.Totals = state.TokenUsage{
		InputTokens: total.Input - total.Cached, OutputTokens: total.Output,
		CacheReadTokens: total.Cached, CacheWriteTokens: total.CacheWrite,
	}
	if last.Input > 0 {
		// Codex writes a token_count with a zero last request right after a
		// compaction. Ignoring it keeps the size the compaction summarised until
		// PostCompact has recorded it; the next request reports the new size.
		size.ContextTokens = last.Input
	}
	if info.Window > 0 {
		size.ContextWindow = info.Window
	}
	if at := parseTime(event.Timestamp); !at.IsZero() {
		size.ObservedAt = at
	}
}
