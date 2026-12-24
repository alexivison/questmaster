//go:build linux || darwin

package workerfeed

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"sort"
	"strconv"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// ReadHistory returns the newest bounded page, optionally for one worker and before a timestamp or entry token.
// Thinking entries are included, merged with the rest by time, and count toward the limit.
// Memory is bounded by the page size, and a log line is decoded only when it can reach the page.
func ReadHistory(root, masterID, workerID, before string, limit int) (HistoryPage, error) {
	return readHistory(root, masterID, workerID, before, limit, true)
}

// ReadHistoryWithoutThinking is ReadHistory with the thinking entries left out before the limit counts.
func ReadHistoryWithoutThinking(root, masterID, workerID, before string, limit int) (HistoryPage, error) {
	return readHistory(root, masterID, workerID, before, limit, false)
}

func readHistory(root, masterID, workerID, before string, limit int, includeThinking bool) (HistoryPage, error) {
	workers, err := workersForMaster(root, masterID, workerID)
	if err != nil {
		return HistoryPage{}, err
	}
	limit = normalizeLimit(limit)
	constraint, err := parseBefore(before)
	if err != nil {
		return HistoryPage{}, err
	}
	page := HistoryPage{MasterID: masterID, WorkerID: workerID, Entries: []Entry{}}
	// One entry past the page says whether an older one exists.
	keep := limit + 1
	var pageCandidates []Entry
	for _, worker := range workers {
		entries, err := readWorkerHistory(root, worker, constraint, includeThinking, keep)
		if err != nil {
			if workerID != "" {
				return HistoryPage{}, fmt.Errorf("read worker %s history: %w", worker.id, err)
			}
			if page.Errors == nil {
				page.Errors = make(map[string]string)
			}
			page.Errors[worker.id] = err.Error()
			continue
		}
		pageCandidates = append(pageCandidates, entries...)
	}
	sortEntries(pageCandidates)
	hasOlder := len(pageCandidates) > limit
	if hasOlder {
		pageCandidates = pageCandidates[len(pageCandidates)-limit:]
	}
	page.Entries = pageCandidates
	if hasOlder && len(page.Entries) > 0 {
		page.NextBefore = encodePosition(page.Entries[0].position)
	}
	return page, nil
}

func normalizeLimit(limit int) int {
	if limit <= 0 {
		return DefaultLimit
	}
	if limit > MaxLimit {
		return MaxLimit
	}
	return limit
}

// readWorkerHistory returns the newest keep entries of a worker's history that pass
// before, oldest first, read from its state log and, when includeThinking is set,
// its thinking log, each with its rolled .1 file.
func readWorkerHistory(root string, worker worker, before beforeConstraint, includeThinking bool, keep int) ([]Entry, error) {
	paths := []string{state.SessionStateLogPath(root, worker.id), state.SessionStateLogPath(root, worker.id) + ".1"}
	if includeThinking {
		thinking := state.SessionThinkingLogPath(root, worker.id)
		paths = append(paths, thinking, thinking+".1")
	}
	window := historyWindow{limit: keep}
	var scratch []byte
	for _, path := range paths {
		file, err := os.Open(path)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, err
		}
		info, statErr := file.Stat()
		if statErr != nil {
			file.Close()
			return nil, statErr
		}
		readErr := readHistoryFile(file, worker, fileIdentity(info), before, includeThinking, &window, &scratch)
		file.Close()
		if readErr != nil {
			return nil, readErr
		}
	}
	return window.entries, nil
}

// readHistoryFile adds the entries of one log that pass before to window. It reads
// the file backwards, and does not decode a line that lineBounds shows cannot reach
// the window or pass before.
func readHistoryFile(file *os.File, worker worker, fileID string, before beforeConstraint, includeThinking bool, window *historyWindow, scratch *[]byte) error {
	info, err := file.Stat()
	if err != nil {
		return err
	}
	end := info.Size()
	reverse := reverseHistoryReader{file: file, size: end}
	for end > 0 {
		start, lineEnd, line, err := reverse.previousLine(end)
		if err != nil {
			return err
		}
		end = start
		if lineEnd-start > maxHistoryLineSize {
			continue
		}
		if line == nil {
			size := int(lineEnd - start)
			if cap(*scratch) < size {
				*scratch = make([]byte, size)
			}
			line = (*scratch)[:size]
			if _, err := file.ReadAt(line, start); err != nil && !errors.Is(err, io.EOF) {
				return err
			}
		}
		if lo, hi, ok := lineBounds(line); ok && (before.excludesFrom(lo) || window.cannotReach(hi)) {
			continue
		}
		var event state.StateEvent
		if json.Unmarshal(line, &event) != nil {
			continue
		}
		for _, entry := range deriveWorkerEvent(worker, fileID, start, event) {
			if before.includes(entry.position) && (includeThinking || entry.Kind != KindThinking) {
				window.add(entry)
			}
		}
	}
	return nil
}

// historyWindow keeps the newest limit entries added to it, oldest first. The
// entries it keeps do not depend on the order they are added in.
type historyWindow struct {
	limit   int
	entries []Entry
}

func (w *historyWindow) add(entry Entry) {
	if len(w.entries) == w.limit && comparePositions(entry.position, w.entries[0].position) <= 0 {
		return
	}
	at := sort.Search(len(w.entries), func(i int) bool {
		return comparePositions(w.entries[i].position, entry.position) > 0
	})
	w.entries = append(w.entries, Entry{})
	copy(w.entries[at+1:], w.entries[at:])
	w.entries[at] = entry
	if len(w.entries) > w.limit {
		copy(w.entries, w.entries[1:])
		w.entries = w.entries[:w.limit]
	}
}

// cannotReach reports whether no entry stamped hi or earlier can enter a full
// window, because each would sort before the oldest entry the window keeps.
func (w *historyWindow) cannotReach(hi time.Time) bool {
	return len(w.entries) == w.limit && hi.Before(w.entries[0].position.timestamp)
}

// The recorder writes each state event as its JSON encoding, so the line starts
// with ts, its first key, and chat_timestamp keys appear quoted and unescaped.
var (
	stateLinePrefix  = []byte(`{"ts":"`)
	chatTimestampKey = []byte(`"chat_timestamp":"`)
	// tsKeySpellings are the keys encoding/json matches to the ts field: it ignores
	// case, and folds the long s (ſ) to s.
	tsKeySpellings = [][]byte{
		[]byte(`"ts"`), []byte(`"Ts"`), []byte(`"tS"`), []byte(`"TS"`),
		[]byte("\"tſ\""), []byte("\"Tſ\""),
	}
)

// lineBounds returns bounds on the timestamps of the entries a state line can
// produce: none is stamped before lo or after hi. It reads a line only in the form
// the recorder writes. Any other line reports ok false, and the caller decodes it:
// a key spelled with an escape or a folded case, a second ts key, or a
// chat_timestamp that is not an unescaped RFC 3339 string.
func lineBounds(line []byte) (lo, hi time.Time, ok bool) {
	if !bytes.HasPrefix(line, stateLinePrefix) || hasKeyEscape(line) {
		return time.Time{}, time.Time{}, false
	}
	keys := 0
	for _, spelling := range tsKeySpellings {
		keys += bytes.Count(line, spelling)
	}
	if keys != 1 {
		return time.Time{}, time.Time{}, false
	}
	lo, ok = quotedTime(line[len(stateLinePrefix):])
	if !ok {
		return time.Time{}, time.Time{}, false
	}
	hi = lo
	stamps := bytes.Count(line, chatTimestampKey)
	if bytes.Count(line, []byte("chat_timestamp")) != stamps {
		return time.Time{}, time.Time{}, false
	}
	rest := line
	for range stamps {
		rest = rest[bytes.Index(rest, chatTimestampKey)+len(chatTimestampKey):]
		value, valid := quotedTime(rest)
		if !valid {
			return time.Time{}, time.Time{}, false
		}
		if value.Before(lo) {
			lo = value
		}
		if value.After(hi) {
			hi = value
		}
	}
	return lo, hi, true
}

// hasKeyEscape reports whether line holds a \u escape that stands for an ASCII
// letter, an underscore or a rune outside ASCII, or one cut short. Such an escape
// can spell a key the byte patterns in lineBounds do not see.
func hasKeyEscape(line []byte) bool {
	for rest := line; ; {
		at := bytes.Index(rest, []byte(`\u`))
		if at < 0 {
			return false
		}
		rest = rest[at+2:]
		if len(rest) < 4 {
			return true
		}
		code, err := strconv.ParseUint(string(rest[:4]), 16, 32)
		if err != nil || code >= 0x80 || code == '_' || ('a' <= code && code <= 'z') || ('A' <= code && code <= 'Z') {
			return true
		}
	}
}

// quotedTime parses the RFC 3339 string that starts b and ends at its first quote.
// It reports false when the string holds an escape or does not parse.
func quotedTime(b []byte) (time.Time, bool) {
	end := bytes.IndexByte(b, '"')
	if end < 0 || bytes.IndexByte(b[:end], '\\') >= 0 {
		return time.Time{}, false
	}
	at, err := time.Parse(time.RFC3339Nano, string(b[:end]))
	return at, err == nil
}

type reverseHistoryReader struct {
	file       *os.File
	size       int64
	chunk      []byte
	chunkStart int64
	loaded     bool
}

func (r *reverseHistoryReader) previousLine(end int64) (start, lineEnd int64, line []byte, err error) {
	lineEnd = end
	if end > 0 {
		last, err := r.byteAt(end - 1)
		if err != nil {
			return 0, 0, nil, err
		}
		if last == '\n' {
			lineEnd--
		}
	}
	pos := lineEnd
	for pos > 0 {
		if err := r.load(pos - 1); err != nil {
			return 0, 0, nil, err
		}
		chunkEnd := r.chunkStart + int64(len(r.chunk))
		if pos > chunkEnd {
			pos = chunkEnd
		}
		chunk := r.chunk[:pos-r.chunkStart]
		if index := bytes.LastIndexByte(chunk, '\n'); index >= 0 {
			start = r.chunkStart + int64(index+1)
			if lineEnd <= chunkEnd {
				line = r.chunk[index+1 : lineEnd-r.chunkStart]
			}
			return start, lineEnd, line, nil
		}
		pos = r.chunkStart
	}
	return 0, lineEnd, nil, nil
}

func (r *reverseHistoryReader) byteAt(offset int64) (byte, error) {
	if err := r.load(offset); err != nil {
		return 0, err
	}
	return r.chunk[offset-r.chunkStart], nil
}

func (r *reverseHistoryReader) load(offset int64) error {
	if r.loaded && offset >= r.chunkStart && offset < r.chunkStart+int64(len(r.chunk)) {
		return nil
	}
	chunkSize := int64(historyChunkBytes)
	r.chunkStart = offset / chunkSize * chunkSize
	length := chunkSize
	if remaining := r.size - r.chunkStart; remaining < length {
		length = remaining
	}
	if length <= 0 {
		r.chunk = nil
		r.loaded = true
		return nil
	}
	if int64(cap(r.chunk)) >= length {
		r.chunk = r.chunk[:length]
	} else {
		r.chunk = make([]byte, length)
	}
	if _, err := r.file.ReadAt(r.chunk, r.chunkStart); err != nil && !errors.Is(err, io.EOF) {
		return err
	}
	r.loaded = true
	return nil
}

type beforeConstraint struct {
	timestamp *time.Time
	position  *entryPosition
}

func parseBefore(value string) (beforeConstraint, error) {
	if value == "" {
		return beforeConstraint{}, nil
	}
	if timestamp, err := time.Parse(time.RFC3339Nano, value); err == nil {
		return beforeConstraint{timestamp: &timestamp}, nil
	}
	data, err := base64.RawURLEncoding.DecodeString(value)
	if err != nil {
		return beforeConstraint{}, fmt.Errorf("parse --before as RFC3339 timestamp or entry token")
	}
	var token struct {
		Timestamp time.Time `json:"timestamp"`
		WorkerID  string    `json:"worker_id"`
		FileID    string    `json:"file_id"`
		Offset    int64     `json:"offset"`
		Index     int       `json:"index"`
	}
	if err := json.Unmarshal(data, &token); err != nil || token.Timestamp.IsZero() || token.WorkerID == "" || token.FileID == "" {
		return beforeConstraint{}, fmt.Errorf("parse --before entry token")
	}
	pos := entryPosition{timestamp: token.Timestamp, workerID: token.WorkerID, fileID: token.FileID, offset: token.Offset, index: token.Index}
	return beforeConstraint{position: &pos}, nil
}

func (b beforeConstraint) includes(pos entryPosition) bool {
	if b.timestamp != nil {
		return pos.timestamp.Before(*b.timestamp)
	}
	return b.position == nil || comparePositions(pos, *b.position) < 0
}

// excludesFrom reports whether every entry stamped lo or later fails the constraint.
func (b beforeConstraint) excludesFrom(lo time.Time) bool {
	if b.timestamp != nil {
		return !lo.Before(*b.timestamp)
	}
	return b.position != nil && lo.After(b.position.timestamp)
}

func encodePosition(pos entryPosition) string {
	token, _ := json.Marshal(struct {
		Timestamp time.Time `json:"timestamp"`
		WorkerID  string    `json:"worker_id"`
		FileID    string    `json:"file_id"`
		Offset    int64     `json:"offset"`
		Index     int       `json:"index"`
	}{pos.timestamp, pos.workerID, pos.fileID, pos.offset, pos.index})
	return base64.RawURLEncoding.EncodeToString(token)
}
