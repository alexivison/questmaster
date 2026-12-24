//go:build linux || darwin

package workerfeed

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"strings"

	"github.com/alexivison/questmaster/internal/state"
)

// ReadSince returns the raw bounded feed for the workers listed by a master's manifest.
func ReadSince(root, masterID string, cursors map[string]Cursor) (Response, error) {
	return readSince(root, masterID, cursors, nil, false, nil)
}

// ReadSinceWithVisibleWorkers opts into the native Worker's Log initial-history filtering and
// separate visible and hidden budgets. A nil worker list means all workers are visible; an empty
// list means all workers are hidden. Incremental entries retain ReadSince's raw behavior.
func ReadSinceWithVisibleWorkers(root, masterID string, cursors map[string]Cursor, visibleWorkerIDs []string) (Response, error) {
	return readSince(root, masterID, cursors, visibleWorkerSet(visibleWorkerIDs), true, nil)
}

// ReadSinceWithThinking is ReadSinceWithVisibleWorkers that also reads each worker's
// thinking.jsonl. Its position is kept apart in thinkingCursors (Response.ThinkingCursors
// comes back to send again), so a caller that never asks for thinking keeps its cursors
// exactly as they were. The thinking entries join the first-load budgets with the rest, and
// each file is read as state.jsonl is: a bounded tail the first time, then at most
// maxIncrementalRead bytes a call. A thinking log that cannot be read adds an error for the
// worker and leaves that cursor where it was, and the worker's other entries are still returned.
func ReadSinceWithThinking(root, masterID string, cursors, thinkingCursors map[string]Cursor, visibleWorkerIDs []string) (Response, error) {
	if thinkingCursors == nil {
		thinkingCursors = map[string]Cursor{}
	}
	return readSince(root, masterID, cursors, visibleWorkerSet(visibleWorkerIDs), true, thinkingCursors)
}

func visibleWorkerSet(visibleWorkerIDs []string) map[string]struct{} {
	if visibleWorkerIDs == nil {
		return nil
	}
	visible := make(map[string]struct{}, len(visibleWorkerIDs))
	for _, workerID := range visibleWorkerIDs {
		visible[workerID] = struct{}{}
	}
	return visible
}

// readSince reads every worker's state.jsonl from its cursor, and its thinking.jsonl from its
// thinking cursor when thinkingCursors is not nil (which also means nativeInitial).
func readSince(root, masterID string, cursors map[string]Cursor, visibleWorkers map[string]struct{}, nativeInitial bool, thinkingCursors map[string]Cursor) (Response, error) {
	workers, err := workersForMaster(root, masterID, "")
	if err != nil {
		return Response{}, err
	}
	result := Response{Entries: []Entry{}, Cursors: make(map[string]Cursor, len(workers)), HasMore: make(map[string]bool, len(workers))}
	withThinking := thinkingCursors != nil
	if withThinking {
		result.ThinkingCursors = make(map[string]Cursor, len(workers))
	}
	addError := func(workerID, message string) {
		if result.Errors == nil {
			result.Errors = make(map[string]string)
		}
		result.Errors[workerID] = message
	}
	var rawInitialEntries, visibleInitialEntries, hiddenInitialEntries []Entry
	for _, worker := range workers {
		result.HasMore[worker.id] = false
		entries, cursor, hasMore, err := readWorkerSince(state.SessionStateLogPath(root, worker.id), worker, cursors[worker.id])
		if err != nil {
			result.Cursors[worker.id] = cursors[worker.id]
			if withThinking {
				result.ThinkingCursors[worker.id] = thinkingCursors[worker.id]
			}
			addError(worker.id, err.Error())
			continue
		}
		// Before any window or limit counts them, so they cannot crowd out what the app shows.
		entries = withoutThinking(entries)
		// What a stream with no cursor yet reads is a first load and counts against the budget
		// below; the rest is new since the last read and is returned whole.
		var firstLoad []Entry
		initialRead := cursors[worker.id].FileID == ""
		if initialRead {
			firstLoad = entries
		} else {
			result.Entries = append(result.Entries, entries...)
		}
		if withThinking {
			thinkingEntries, thinkingCursor, thinkingMore, err := readWorkerSince(state.SessionThinkingLogPath(root, worker.id), worker, thinkingCursors[worker.id])
			if err != nil {
				thinkingCursor = thinkingCursors[worker.id]
				addError(worker.id, "thinking: "+err.Error())
			} else {
				thinkingEntries = onlyThinking(thinkingEntries)
				if thinkingCursors[worker.id].FileID == "" {
					firstLoad = append(firstLoad, thinkingEntries...)
					initialRead = initialRead || len(thinkingEntries) > 0
				} else {
					result.Entries = append(result.Entries, thinkingEntries...)
				}
				hasMore = hasMore || thinkingMore
			}
			result.ThinkingCursors[worker.id] = thinkingCursor
		}
		if initialRead {
			if nativeInitial {
				firstLoad = storeRecordableEntries(firstLoad)
				limit := InitialEntryLimit
				candidates := &visibleInitialEntries
				if visibleWorkers != nil {
					if _, visible := visibleWorkers[worker.id]; !visible {
						limit = InitialHiddenEntryLimit
						candidates = &hiddenInitialEntries
					}
				}
				*candidates = newestEntries(append(*candidates, newestEntries(firstLoad, limit)...), limit)
			} else {
				if len(firstLoad) > InitialEntryLimit {
					firstLoad = firstLoad[len(firstLoad)-InitialEntryLimit:]
				}
				rawInitialEntries = append(rawInitialEntries, firstLoad...)
			}
		}
		result.Cursors[worker.id] = cursor
		result.HasMore[worker.id] = hasMore
	}
	if nativeInitial {
		result.Entries = append(result.Entries, visibleInitialEntries...)
		result.Entries = append(result.Entries, hiddenInitialEntries...)
	} else {
		sortEntries(rawInitialEntries)
		result.Entries = append(result.Entries, rawInitialEntries...)
	}
	sortEntries(result.Entries)
	return result, nil
}

// withoutThinking drops the thinking entries, reusing entries' storage.
func withoutThinking(entries []Entry) []Entry {
	kept := entries[:0]
	for _, entry := range entries {
		if entry.Kind != KindThinking {
			kept = append(kept, entry)
		}
	}
	return kept
}

// onlyThinking keeps the thinking entries, reusing entries' storage.
func onlyThinking(entries []Entry) []Entry {
	kept := entries[:0]
	for _, entry := range entries {
		if entry.Kind == KindThinking {
			kept = append(kept, entry)
		}
	}
	return kept
}

func storeRecordableEntries(entries []Entry) []Entry {
	kept := entries[:0]
	for _, entry := range entries {
		if strings.TrimSpace(entry.Text) == "" {
			continue
		}
		switch entry.Kind {
		case "action", "say", "message", "report", "instructions", "summon", "dismiss", KindTask, KindMode, KindGuard, KindCompact, KindThinking:
			kept = append(kept, entry)
		case "status":
			switch strings.ToLower(strings.TrimSpace(entry.Text)) {
			case "working", "done", "blocked":
				kept = append(kept, entry)
			}
		}
	}
	return kept
}

func newestEntries(entries []Entry, limit int) []Entry {
	sortEntries(entries)
	if len(entries) > limit {
		entries = entries[len(entries)-limit:]
	}
	return entries
}

// readWorkerSince reads the entries a worker's log at path (and its rolled path+".1")
// holds after cursor: a bounded tail with no cursor, else at most maxIncrementalRead bytes.
func readWorkerSince(path string, worker worker, cursor Cursor) ([]Entry, Cursor, bool, error) {
	current, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		rotated, rotatedErr := os.Open(path + ".1")
		if rotatedErr == nil {
			defer rotated.Close()
			info, statErr := rotated.Stat()
			if statErr != nil {
				return nil, Cursor{}, false, statErr
			}
			if cursor.FileID != "" && cursor.FileID == fileIdentity(info) {
				entries, next, _, skipping, readErr := readForward(rotated, worker, cursor.FileID, cursor.Offset, maxIncrementalRead, cursor, false)
				return entries, next, skipping || hasCompleteLineAfter(rotated, next.Offset, info.Size()), readErr
			}
			entries, next, _, readErr := readTail(rotated, worker, fileIdentity(info), InitialTailBytes)
			return entries, next, hasCompleteLineAfter(rotated, next.Offset, info.Size()), readErr
		}
		if !errors.Is(rotatedErr, os.ErrNotExist) {
			return nil, Cursor{}, false, rotatedErr
		}
		return nil, cursor, false, nil
	}
	if err != nil {
		return nil, cursor, false, err
	}
	defer current.Close()
	info, err := current.Stat()
	if err != nil {
		return nil, cursor, false, err
	}
	currentID := fileIdentity(info)
	if cursor.FileID == "" {
		return readInitialTail(path, current, worker, info)
	}
	if cursor.FileID == currentID {
		entries, next, _, skipping, err := readForward(current, worker, currentID, cursor.Offset, maxIncrementalRead, cursor, false)
		return entries, next, skipping || hasCompleteLineAfter(current, next.Offset, info.Size()), err
	}

	rotated, openErr := os.Open(path + ".1")
	if openErr == nil {
		defer rotated.Close()
		rolledInfo, statErr := rotated.Stat()
		if statErr != nil {
			return nil, cursor, false, statErr
		}
		if fileIdentity(rolledInfo) == cursor.FileID {
			entries, next, used, skipping, readErr := readForward(rotated, worker, cursor.FileID, cursor.Offset, maxIncrementalRead, cursor, false)
			if readErr != nil {
				return nil, cursor, false, readErr
			}
			if next.Offset < rolledInfo.Size() && cursor.Offset+int64(used) == rolledInfo.Size() {
				next.Offset = rolledInfo.Size()
			}
			if next.Offset < rolledInfo.Size() || used >= maxIncrementalRead {
				return entries, next, skipping || hasCompleteLineAfter(rotated, next.Offset, rolledInfo.Size()) || hasCompleteLineAfter(current, 0, info.Size()), nil
			}
			more, currentCursor, _, skippingCurrent, readErr := readForward(current, worker, currentID, 0, maxIncrementalRead-used, next, false)
			return append(entries, more...), currentCursor, skippingCurrent || hasCompleteLineAfter(current, currentCursor.Offset, info.Size()), readErr
		}
	}
	if openErr != nil && !errors.Is(openErr, os.ErrNotExist) {
		return nil, cursor, false, openErr
	}
	return readInitialTail(path, current, worker, info)
}

func readInitialTail(path string, current *os.File, worker worker, currentInfo os.FileInfo) ([]Entry, Cursor, bool, error) {
	currentID := fileIdentity(currentInfo)
	budget := int64(InitialTailBytes)
	if currentInfo.Size() < budget {
		rotated, err := os.Open(path + ".1")
		if err == nil {
			defer rotated.Close()
			rotatedInfo, err := rotated.Stat()
			if err != nil {
				return nil, Cursor{}, false, err
			}
			rotatedBudget := budget - currentInfo.Size()
			rotatedEntries, cursor, used, err := readTail(rotated, worker, fileIdentity(rotatedInfo), rotatedBudget)
			if err != nil {
				return nil, Cursor{}, false, err
			}
			budget -= int64(used)
			currentEntries, next, _, _, err := readForward(current, worker, currentID, 0, int(budget), cursor, false)
			return append(rotatedEntries, currentEntries...), next, hasCompleteLineAfter(current, next.Offset, currentInfo.Size()), err
		}
		if !errors.Is(err, os.ErrNotExist) {
			return nil, Cursor{}, false, err
		}
	}
	entries, next, _, err := readTail(current, worker, currentID, budget)
	return entries, next, hasCompleteLineAfter(current, next.Offset, currentInfo.Size()), err
}

func readTail(file *os.File, worker worker, fileID string, limit int64) ([]Entry, Cursor, int, error) {
	if limit <= 0 {
		return nil, Cursor{}, 0, nil
	}
	info, err := file.Stat()
	if err != nil {
		return nil, Cursor{}, 0, err
	}
	start := info.Size() - limit
	if start < 0 {
		start = 0
	}
	entries, next, used, _, err := readForward(file, worker, fileID, start, int(limit), Cursor{}, start > 0)
	return entries, next, used, err
}

func readForward(file *os.File, worker worker, fileID string, offset int64, maxBytes int, cursor Cursor, skipPartial bool) ([]Entry, Cursor, int, bool, error) {
	info, err := file.Stat()
	if err != nil {
		return nil, cursor, 0, false, err
	}
	if offset < 0 || offset > info.Size() {
		if offset < 0 {
			offset = 0
		} else {
			offset = info.Size()
		}
	}
	if cursor.FileID == fileID && cursor.Offset > info.Size() {
		cursor.Offset = info.Size()
	}
	available := info.Size() - offset
	if available > int64(maxBytes) {
		available = int64(maxBytes)
	}
	data := make([]byte, available)
	n, readErr := file.ReadAt(data, offset)
	if readErr != nil && !errors.Is(readErr, io.EOF) {
		return nil, cursor, n, false, readErr
	}
	data = data[:n]
	used := n
	skipping := false
	if skipPartial || offset > 0 {
		atLineStart := offset == 0
		if offset > 0 {
			var prev [1]byte
			if _, err := file.ReadAt(prev[:], offset-1); err == nil && prev[0] == '\n' {
				atLineStart = true
			}
		}
		if !atLineStart {
			if newline := bytes.IndexByte(data, '\n'); newline >= 0 {
				offset += int64(newline + 1)
				data = data[newline+1:]
				cursor.Offset = offset
				cursor.FileID = fileID
			} else {
				if info.Size()-offset > maxIncrementalLineBytes {
					cursor.Offset = offset + int64(len(data))
					skipping = true
				} else {
					cursor.Offset = offset
				}
				cursor.FileID = fileID
				return nil, cursor, used, skipping, nil
			}
		}
	}
	if cursor.FileID != fileID {
		cursor.Offset = offset
		cursor.FileID = fileID
	}
	lineStart := offset
	var allEntries []Entry
	for len(data) > 0 {
		i := bytes.IndexByte(data, '\n')
		if i < 0 {
			break
		}
		line := data[:i]
		var event state.StateEvent
		if len(line) <= maxIncrementalLineBytes && len(line) > 0 && json.Unmarshal(line, &event) == nil {
			entries := deriveWorkerEvent(worker, fileID, lineStart, event)
			cursor.Offset = lineStart + int64(i+1)
			allEntries = append(allEntries, entries...)
		} else {
			cursor.Offset = lineStart + int64(i+1)
		}
		lineStart += int64(i + 1)
		data = data[i+1:]
	}
	// What is left is a line this read cut short. It is skipped only when it is itself too long
	// to be an entry; a short one is read whole from its start by the next read. (This compared
	// the rest of the file with the limit, so a read that ended mid-line with a backlog behind
	// it dropped that line.)
	if len(data) > maxIncrementalLineBytes {
		cursor.Offset = lineStart + int64(len(data))
		cursor.FileID = fileID
		skipping = true
	}
	return allEntries, cursor, used, skipping, nil
}

func hasCompleteLineAfter(file *os.File, offset, size int64) bool {
	if offset < 0 {
		offset = 0
	}
	if offset >= size {
		return false
	}
	lookaheadEnd := size
	if size-offset > int64(maxIncrementalRead) {
		lookaheadEnd = offset + int64(maxIncrementalRead)
	}
	for offset < lookaheadEnd {
		length := int64(historyChunkBytes)
		if lookaheadEnd-offset < length {
			length = lookaheadEnd - offset
		}
		data := make([]byte, length)
		n, err := file.ReadAt(data, offset)
		if err != nil && !errors.Is(err, io.EOF) {
			return false
		}
		if bytes.IndexByte(data[:n], '\n') >= 0 {
			return true
		}
		offset += int64(n)
		if n == 0 {
			return false
		}
	}
	return false
}
