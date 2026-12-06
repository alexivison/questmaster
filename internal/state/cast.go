//go:build linux || darwin

package state

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"time"
)

const (
	// shortcut: retain the newest 16 calls; raise this if harnesses allow deeper tool concurrency.
	maxRunningTools = 16
	// shortcut: cap 256 pairs and 256-byte labels/IDs; raise the caps if a harness exceeds them.
	maxToolDurationPairs = 256
	maxToolDurationRuns  = 20
)

type RunningTool struct {
	CallID         string    `json:"call_id,omitempty"`
	Tool           string    `json:"tool"`
	Command        string    `json:"command,omitempty"`
	StartedAt      time.Time `json:"started_at"`
	WaitedForInput bool      `json:"waited_for_input,omitempty"`
}

type ToolDurationKey struct {
	Agent   string
	Tool    string
	Command string
}

type toolDurationFile struct {
	Entries []toolDurationEntry `json:"entries,omitempty"`
}

type toolDurationEntry struct {
	Agent     string    `json:"agent"`
	Tool      string    `json:"tool"`
	Command   string    `json:"command,omitempty"`
	Samples   []int64   `json:"samples"`
	UpdatedAt time.Time `json:"updated_at"`
}

var errToolDurationDecode = errors.New("decode tool durations")

func StartRunningTool(pane *PaneState, tool, callID, command string, startedAt time.Time) {
	if pane == nil || tool == "" || startedAt.IsZero() {
		return
	}
	if len(command) > maxToolCommandKeyBytes {
		command = ""
	}
	if len(callID) > 256 {
		callID = ""
	}
	if callID != "" {
		for i := len(pane.RunningTools) - 1; i >= 0; i-- {
			if pane.RunningTools[i].CallID == callID {
				pane.RunningTools = append(pane.RunningTools[:i], pane.RunningTools[i+1:]...)
			}
		}
	}
	// Keep calls in start order: a hook that a newer one overtook records its
	// older call before the newer, so the pane's tool stays the newest call.
	at := len(pane.RunningTools)
	for at > 0 && pane.RunningTools[at-1].StartedAt.After(startedAt) {
		at--
	}
	pane.RunningTools = slices.Insert(pane.RunningTools, at, RunningTool{CallID: callID, Tool: tool, Command: command, StartedAt: startedAt.UTC()})
	if len(pane.RunningTools) > maxRunningTools {
		pane.RunningTools = append([]RunningTool(nil), pane.RunningTools[len(pane.RunningTools)-maxRunningTools:]...)
	}
	setPaneToolFromRunning(pane)
}

func EndRunningTool(pane *PaneState, tool, callID string, endedAt time.Time) (RunningTool, time.Duration, bool) {
	if pane == nil {
		return RunningTool{}, 0, false
	}
	if len(callID) > 256 {
		callID = ""
	}
	index := -1
	if callID == "" && tool == "" && len(pane.RunningTools) > 0 {
		index = len(pane.RunningTools) - 1
	}
	if index < 0 {
		for i := len(pane.RunningTools) - 1; i >= 0; i-- {
			running := pane.RunningTools[i]
			if (callID != "" && running.CallID == callID) || (callID == "" && tool != "" && running.Tool == tool) {
				index = i
				break
			}
		}
	}
	if index < 0 {
		setPaneToolFromRunning(pane)
		return RunningTool{}, 0, false
	}
	ended := pane.RunningTools[index]
	pane.RunningTools = append(pane.RunningTools[:index], pane.RunningTools[index+1:]...)
	setPaneToolFromRunning(pane)
	duration := endedAt.Sub(ended.StartedAt)
	return ended, duration, true
}

func setPaneToolFromRunning(pane *PaneState) {
	if len(pane.RunningTools) == 0 {
		pane.Tool = ""
		return
	}
	pane.Tool = pane.RunningTools[len(pane.RunningTools)-1].Tool
}

func ClearRunningTools(pane *PaneState) {
	if pane == nil {
		return
	}
	pane.RunningTools = nil
	pane.Tool = ""
}

func MarkRunningToolsWaitedForInput(pane *PaneState) {
	if pane == nil {
		return
	}
	for i := range pane.RunningTools {
		pane.RunningTools[i].WaitedForInput = true
	}
}

// toolDurationsDir holds the tool-duration samples, their lock and temp file.
// Every completed tool call rewrites them, so they stay out of the state root
// itself: the daemon's file watcher watches the root and re-lists it on every
// change, which costs CPU in proportion to the root's entry count. The watcher
// does not watch this directory.
const toolDurationsDir = "tool-stats"

func toolDurationsPath(root string) string {
	return filepath.Join(root, toolDurationsDir, "tool-durations.json")
}

// legacyToolDurationsPath is where older builds kept the samples, directly in
// the state root. It is read when the new file does not exist, never written or
// removed: an older qm may still write it.
func legacyToolDurationsPath(root string) string {
	return filepath.Join(root, "tool-durations.json")
}

func LoadToolTypicalDurationsAt(root string) (map[ToolDurationKey]int64, error) {
	samples, err := loadToolDurationSamplesAt(root)
	if err != nil {
		return nil, err
	}
	typical := make(map[ToolDurationKey]int64, len(samples))
	for key, values := range samples {
		if len(values) < 3 {
			continue
		}
		sorted := append([]int64(nil), values...)
		sort.Slice(sorted, func(i, j int) bool { return sorted[i] < sorted[j] })
		middle := len(sorted) / 2
		median := sorted[middle]
		if len(sorted)%2 == 0 {
			median = sorted[middle-1] + (sorted[middle]-sorted[middle-1])/2
		}
		typical[key] = median
	}
	return typical, nil
}

// RecordToolDurationAt adds one completed tool call to the typical-duration
// samples. A deadline on ctx bounds the wait for the shared samples lock.
func RecordToolDurationAt(ctx context.Context, root, agent, tool, command string, duration time.Duration) error {
	if root == "" {
		return errors.New("no state root resolved")
	}
	if strings.TrimSpace(agent) == "" || strings.TrimSpace(tool) == "" || len(agent) > 80 || len(tool) > 256 || duration < time.Millisecond {
		return nil
	}
	if len(command) > maxToolCommandKeyBytes {
		command = ""
	}
	ms := duration.Milliseconds()
	return withToolDurationLock(ctx, root, func() error {
		file, err := readToolDurationFile(root)
		if errors.Is(err, errToolDurationDecode) {
			file = toolDurationFile{}
		} else if err != nil {
			return err
		}
		keys := []ToolDurationKey{{Agent: agent, Tool: tool}}
		if command != "" {
			keys = append(keys, ToolDurationKey{Agent: agent, Tool: tool, Command: command})
		}
		missing := 0
		for _, key := range keys {
			if findToolDurationEntry(file.Entries, key) < 0 {
				missing++
			}
		}
		for len(file.Entries)+missing > maxToolDurationPairs {
			file.Entries = removeToolDurationEntry(file.Entries, oldestToolDurationEntry(file.Entries, keys...))
		}
		updatedAt := time.Now().UTC()
		for _, key := range keys {
			index := findToolDurationEntry(file.Entries, key)
			if index < 0 {
				file.Entries = append(file.Entries, toolDurationEntry{Agent: key.Agent, Tool: key.Tool, Command: key.Command})
				index = len(file.Entries) - 1
			}
			entry := file.Entries[index]
			entry.Samples = append(entry.Samples, ms)
			if len(entry.Samples) > maxToolDurationRuns {
				entry.Samples = append([]int64(nil), entry.Samples[len(entry.Samples)-maxToolDurationRuns:]...)
			}
			entry.UpdatedAt = updatedAt
			file.Entries[index] = entry
		}
		return writeToolDurationFileLocked(root, file)
	})
}

func loadToolDurationSamplesAt(root string) (map[ToolDurationKey][]int64, error) {
	if root == "" {
		return nil, nil
	}
	file, err := readToolDurationFile(root)
	if err != nil {
		return nil, err
	}
	samples := make(map[ToolDurationKey][]int64, len(file.Entries))
	for _, entry := range file.Entries {
		key := ToolDurationKey{Agent: entry.Agent, Tool: entry.Tool, Command: entry.Command}
		samples[key] = append([]int64(nil), entry.Samples...)
	}
	return samples, nil
}

func readToolDurationFile(root string) (toolDurationFile, error) {
	data, err := os.ReadFile(toolDurationsPath(root))
	if errors.Is(err, os.ErrNotExist) {
		data, err = os.ReadFile(legacyToolDurationsPath(root))
	}
	if errors.Is(err, os.ErrNotExist) {
		return toolDurationFile{}, nil
	}
	if err != nil {
		return toolDurationFile{}, err
	}
	var file toolDurationFile
	if err := json.Unmarshal(data, &file); err != nil {
		return toolDurationFile{}, fmt.Errorf("%w: %v", errToolDurationDecode, err)
	}
	return file, nil
}

func withToolDurationLock(ctx context.Context, root string, fn func() error) error {
	if err := EnsurePrivateStateRoot(root); err != nil {
		return fmt.Errorf("create state root: %w", err)
	}
	if err := os.MkdirAll(filepath.Dir(toolDurationsPath(root)), 0o700); err != nil {
		return fmt.Errorf("create tool durations dir: %w", err)
	}
	return withFileLockContext(ctx, toolDurationsPath(root)+".lock", fn)
}

func writeToolDurationFileLocked(root string, file toolDurationFile) error {
	data, err := json.Marshal(file)
	if err != nil {
		return fmt.Errorf("marshal tool durations: %w", err)
	}
	data = append(data, '\n')
	path := toolDurationsPath(root)
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return fmt.Errorf("write tool durations temp file: %w", err)
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return fmt.Errorf("rename tool durations: %w", err)
	}
	return nil
}

func findToolDurationEntry(entries []toolDurationEntry, key ToolDurationKey) int {
	for i, entry := range entries {
		if entry.Agent == key.Agent && entry.Tool == key.Tool && entry.Command == key.Command {
			return i
		}
	}
	return -1
}

func oldestToolDurationEntry(entries []toolDurationEntry, protected ...ToolDurationKey) int {
	oldest := -1
	for i, entry := range entries {
		key := ToolDurationKey{Agent: entry.Agent, Tool: entry.Tool, Command: entry.Command}
		isProtected := false
		for _, candidate := range protected {
			if key == candidate {
				isProtected = true
				break
			}
		}
		if isProtected {
			continue
		}
		if oldest < 0 || entry.UpdatedAt.Before(entries[oldest].UpdatedAt) ||
			(entry.UpdatedAt.Equal(entries[oldest].UpdatedAt) && toolDurationEntryLess(entry, entries[oldest])) {
			oldest = i
		}
	}
	return oldest
}

func removeToolDurationEntry(entries []toolDurationEntry, index int) []toolDurationEntry {
	return append(entries[:index], entries[index+1:]...)
}

func toolDurationEntryLess(a, b toolDurationEntry) bool {
	if a.Agent != b.Agent {
		return a.Agent < b.Agent
	}
	if a.Tool != b.Tool {
		return a.Tool < b.Tool
	}
	return a.Command < b.Command
}
