package cmd

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

func TestHookCodexSpawnToolVariantsDoNotCreateActionChat(t *testing.T) {
	t.Parallel()
	for _, tool := range []string{"spawn_agent", "collaborationspawn_agent"} {
		t.Run(tool, func(t *testing.T) {
			t.Parallel()
			r, rec := newParallelHookRunner()
			runHookWithStdin(r, "codex", "tool_start", "qm-codex-spawn-variant", map[string]interface{}{"tool_name": tool})
			if got := chatKinds(latestHookEvent(t, rec)); slices.Contains(got, "action") {
				t.Fatalf("Codex %q emitted an action entry: %v", tool, got)
			}
		})
	}
}

func TestHookCodexLargeChatEventsStayWithinReaderWindow(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	root := t.TempDir()
	var rollout strings.Builder
	for i := 0; i < 300; i++ {
		rollout.WriteString(codexCommentaryLine(strings.Repeat("x", 1_000)))
		rollout.WriteByte('\n')
	}
	if err := os.WriteFile(path, []byte(rollout.String()), 0o600); err != nil {
		t.Fatal(err)
	}
	r, _ := newTestRunner(t)
	writeToStore(r, root)
	runHookWithStdin(r, "codex", "tool_start", "qm-chat", map[string]interface{}{"transcript_path": path})
	data, err := os.ReadFile(state.SessionStateLogPath(root, "qm-chat"))
	if err != nil {
		t.Fatal(err)
	}
	entries, maxLineBytes := 0, 0
	lines := bytes.Split(bytes.TrimSpace(data), []byte("\n"))
	if len(lines) < 2 {
		t.Fatalf("large chat event stayed in %d state log line(s)", len(lines))
	}
	for _, line := range lines {
		var event state.StateEvent
		if err := json.Unmarshal(line, &event); err != nil {
			t.Fatal(err)
		}
		if len(line)+1 > 64*1024 {
			t.Fatalf("state log line is %d bytes, exceeds 64 KiB", len(line)+1)
		}
		if len(line)+1 > maxLineBytes {
			maxLineBytes = len(line) + 1
		}
		entries += len(chatEntries(event))
	}
	if entries != 300 {
		t.Fatalf("chat entries = %d, want 300", entries)
	}
	ss, err := state.LoadSessionStateAt(root, "qm-chat")
	if err != nil || ss == nil || ss.Panes["agent"].LastChatAt.IsZero() {
		t.Fatalf("LastChatAt not committed with split lines: state=%#v err=%v", ss, err)
	}
	t.Logf("split 300 chat entries across %d lines; max line %d bytes", len(lines), maxLineBytes)
}

func TestReadCodexCommentaryFiltersAndAdvancesOffset(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	appendCodexRollout(t, path, codexRolloutLine("commentary", "Checking layout"))
	appendCodexRollout(t, path, codexRolloutLine("final_answer", "Done"))
	commentary, offset, _, err := readCodexCommentary(path, 0, false)
	if err != nil {
		t.Fatalf("read rollout: %v", err)
	}
	if !slices.Equal(codexCommentaryTexts(commentary), []string{"Checking layout"}) {
		t.Fatalf("commentary = %#v", commentary)
	}
	appendCodexRollout(t, path, codexCommentaryLine("Reading code"))
	commentary, next, _, err := readCodexCommentary(path, offset, false)
	if err != nil {
		t.Fatalf("read next rollout chunk: %v", err)
	}
	if !slices.Equal(codexCommentaryTexts(commentary), []string{"Reading code"}) || next <= offset {
		t.Fatalf("incremental read = %#v offset %d, previous %d", commentary, next, offset)
	}
	commentary, repeated, _, err := readCodexCommentary(path, next, false)
	if err != nil || len(commentary) != 0 || repeated != next {
		t.Fatalf("repeat read = %#v offset %d err %v", commentary, repeated, err)
	}
}

func TestReadCodexCommentaryKeepsFinalAnswerWhenInputIsSteeredIntoTurn(t *testing.T) {
	const (
		steered      = `{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage"}}}`
		taskComplete = `{"type":"event_msg","payload":{"type":"task_complete"}}`
	)
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	appendCodexRollout(t, path, codexRolloutLine("final_answer", "Reviewer confirms the fix."))
	appendCodexRollout(t, path, steered)
	appendCodexRollout(t, path, codexRolloutLine("final_answer", "All done."))
	appendCodexRollout(t, path, taskComplete)
	appendCodexRollout(t, path, steered)
	commentary, _, _, err := readCodexCommentary(path, 0, false)
	if err != nil {
		t.Fatalf("read rollout: %v", err)
	}
	if got := codexCommentaryTexts(commentary); !slices.Equal(got, []string{"Reviewer confirms the fix."}) {
		t.Fatalf("commentary = %#v", got)
	}
}

func TestReadCodexCommentaryRealRolloutFixture(t *testing.T) {
	path := filepath.Join(t.TempDir(), "real-rollout.jsonl")
	data, err := os.ReadFile("testdata/codex_real_rollout_trimmed.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
	commentary, _, _, err := readCodexCommentary(path, 0, false)
	if err != nil {
		t.Fatalf("read real rollout: %v", err)
	}
	want := []string{
		"I’ll read `README.md` to identify the project’s purpose.",
		"I’ll list the immediate package directories under `internal/` and count them.",
		"I’ll read `cmd/root.go` to see what the root command configures.",
		"I’ll send the requested two-sentence findings to the master.",
	}
	if !slices.Equal(codexCommentaryTexts(commentary), want) {
		t.Fatalf("commentary = %#v, want %#v", codexCommentaryTexts(commentary), want)
	}
	if got, want := commentary[0].timestamp, time.UnixMilli(1791378229960).UTC(); !got.Equal(want) {
		t.Fatalf("first commentary timestamp = %s, want completed_at_ms %s", got, want)
	}
}

func TestHookCodexRealRolloutUsesRecordTimestamps(t *testing.T) {
	path := filepath.Join("testdata", "codex_real_rollout_trimmed.jsonl")
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "codex", "tool_start", "qm-codex", map[string]interface{}{"transcript_path": path})

	var sayEntries []map[string]interface{}
	for _, entry := range chatEntries(rec.events[len(rec.events)-1]) {
		if entry["chat_kind"] == "say" {
			sayEntries = append(sayEntries, entry)
		}
	}
	if len(sayEntries) != 4 {
		t.Fatalf("say entries = %d, want four commentary records", len(sayEntries))
	}
	got, ok := sayEntries[0]["chat_timestamp"].(time.Time)
	if !ok || !got.Equal(time.UnixMilli(1791378229960).UTC()) {
		t.Fatalf("first say timestamp = %#v, want completed_at_ms 1791378229960", sayEntries[0]["chat_timestamp"])
	}
}

func TestReadCodexCommentaryJoinsTextParts(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	appendCodexRollout(t, path, codexRolloutLineParts("commentary", "Read ", "README.md"))
	commentary, _, _, err := readCodexCommentary(path, 0, false)
	if err != nil || !slices.Equal(codexCommentaryTexts(commentary), []string{"Read README.md"}) {
		t.Fatalf("joined commentary = %#v, err %v", codexCommentaryTexts(commentary), err)
	}
}

func TestReadCodexCommentaryLongLine(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	line := []byte(codexCommentaryLine(strings.Repeat("x", 100_000)))
	if err := os.WriteFile(path, append(line, '\n'), 0o600); err != nil {
		t.Fatal(err)
	}
	commentary, offset, _, err := readCodexCommentary(path, 0, false)
	gotTextLen := 0
	if len(commentary) == 1 {
		gotTextLen = len(commentary[0].text)
	}
	if err != nil || len(commentary) != 1 || gotTextLen != 100_000 || offset != int64(len(line)+1) {
		t.Fatalf("long line read = %d entries/%d chars offset=%d err=%v", len(commentary), gotTextLen, offset, err)
	}
}

func TestReadCodexCommentarySkipsOversizedLine(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	valid := codexCommentaryLine("after oversized line")
	contents := append([]byte(strings.Repeat("x", codexRolloutReadLimit+100)+"\n"), []byte(valid+"\n")...)
	if err := os.WriteFile(path, contents, 0o600); err != nil {
		t.Fatal(err)
	}
	commentary, offset, skipping, err := readCodexCommentary(path, 0, false)
	if err != nil || len(commentary) != 0 || !skipping || offset != codexRolloutReadLimit {
		t.Fatalf("first oversized read = %#v offset=%d skipping=%t err=%v", commentary, offset, skipping, err)
	}
	commentary, offset, skipping, err = readCodexCommentary(path, offset, skipping)
	if err != nil || !slices.Equal(codexCommentaryTexts(commentary), []string{"after oversized line"}) || skipping || offset != int64(len(contents)) {
		t.Fatalf("oversized continuation = %#v offset=%d skipping=%t err=%v", commentary, offset, skipping, err)
	}
}

func TestHookCodexRolloutPathChangeAndSubagentExclusion(t *testing.T) {
	first := filepath.Join(t.TempDir(), "first.jsonl")
	second := filepath.Join(t.TempDir(), "second.jsonl")
	child := filepath.Join(t.TempDir(), "child.jsonl")
	appendCodexRollout(t, first, codexCommentaryLine("old"))
	appendCodexRollout(t, second, codexCommentaryLine("new parent rollout"))
	appendCodexRollout(t, second, codexCommentaryLine("another narration"))
	appendCodexRollout(t, child, codexCommentaryLine("child text"))
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{SessionID: "qm-codex", Version: state.SchemaVersion, Panes: map[string]state.PaneState{
		"agent": {Role: "agent", Agent: "codex", CodexTranscriptPath: first, CodexTranscriptOffset: 10_000},
	}}
	runHookWithStdin(r, "codex", "tool_end", "qm-codex", map[string]interface{}{"transcript_path": second})
	var narration []string
	for _, entry := range chatEntries(rec.events[len(rec.events)-1]) {
		if entry["chat_kind"] == "say" {
			narration = append(narration, entry["chat_text"].(string))
		}
	}
	if !slices.Equal(narration, []string{"new parent rollout", "another narration"}) {
		t.Fatalf("path-change narration = %q", narration)
	}
	pane := rec.lastState.Panes["agent"]
	if pane.CodexTranscriptPath != second {
		t.Fatalf("stored path = %q, want %q", pane.CodexTranscriptPath, second)
	}
	runHookWithStdin(r, "codex", "tool_end", "qm-codex", map[string]interface{}{"agent_id": "task-1", "transcript_path": child})
	last := rec.events[len(rec.events)-1]
	if len(chatEntries(last)) != 0 || rec.lastState.Panes["agent"].CodexTranscriptPath != second {
		t.Fatalf("subagent rollout changed feed or offset: event=%+v pane=%+v", last, rec.lastState.Panes["agent"])
	}
}

func TestHookCodexRetriesWhenRolloutOffsetChangesDuringRead(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	first := codexCommentaryLine("already consumed")
	second := codexCommentaryLine("appended during overlap")
	appendCodexRollout(t, path, first)
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{SessionID: "qm-codex", Version: state.SchemaVersion, Panes: map[string]state.PaneState{
		"agent": {Role: "agent", Agent: "codex", CodexTranscriptPath: path},
	}}
	firstCommit := true
	r.UpdateAndLog = func(ctx context.Context, sessionID string, ev *state.StateEvent, mutate func(*state.SessionState) bool, extraEvents func(*state.StateEvent) []*state.StateEvent) error {
		if firstCommit {
			firstCommit = false
			pane := rec.lastState.Panes["agent"]
			pane.CodexTranscriptOffset = int64(len(first) + 1)
			rec.lastState.Panes["agent"] = pane
			appendCodexRollout(t, path, second)
		}
		return rec.updateAndLog(ctx, sessionID, ev, mutate, extraEvents)
	}

	runHookWithStdin(r, "codex", "tool_end", "qm-codex", map[string]interface{}{"transcript_path": path})
	var narration []string
	for _, event := range rec.events {
		for _, entry := range chatEntries(event) {
			if entry["chat_kind"] == "say" {
				narration = append(narration, entry["chat_text"].(string))
			}
		}
	}
	if !slices.Equal(narration, []string{"appended during overlap"}) {
		t.Fatalf("overlapping hook narration = %q", narration)
	}
	if got := rec.lastState.Panes["agent"].CodexTranscriptOffset; got != int64(len(first+"\n"+second+"\n")) {
		t.Fatalf("stored offset = %d, want %d", got, len(first+"\n"+second+"\n"))
	}
}

func TestHookCodexStopCatchesUpAfterRepeatedRolloutConflicts(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	rolloutLine := codexCommentaryLine
	appendCodexRollout(t, path, rolloutLine("seed"))
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{SessionID: "qm-codex", Version: state.SchemaVersion, Panes: map[string]state.PaneState{
		"agent": {Role: "agent", Agent: "codex", CodexTranscriptPath: path},
	}}
	conflicts := []string{"after stop", "after retry 1", "after retry 2", "after retry 3"}
	updateCalls := 0
	r.UpdateAndLog = func(ctx context.Context, sessionID string, ev *state.StateEvent, mutate func(*state.SessionState) bool, extraEvents func(*state.StateEvent) []*state.StateEvent) error {
		updateCalls++
		if updateCalls <= len(conflicts) {
			info, err := os.Stat(path)
			if err != nil {
				t.Fatal(err)
			}
			pane := rec.lastState.Panes["agent"]
			pane.CodexTranscriptOffset = info.Size()
			rec.lastState.Panes["agent"] = pane
			appendCodexRollout(t, path, rolloutLine(conflicts[updateCalls-1]))
		}
		return rec.updateAndLog(ctx, sessionID, ev, mutate, extraEvents)
	}

	runHookWithStdin(r, "codex", "done", "qm-codex", map[string]interface{}{
		"transcript_path":        path,
		"last_assistant_message": "Stop final",
	})
	var narration []string
	for _, event := range rec.events {
		for _, entry := range chatEntries(event) {
			if entry["chat_kind"] == "say" {
				narration = append(narration, entry["chat_text"].(string))
			}
		}
	}
	if !slices.Equal(narration, []string{"after retry 3"}) {
		t.Fatalf("Stop catch-up narration = %q", narration)
	}
	if updateCalls != maxCodexRolloutRetries+2 {
		t.Fatalf("state updates = %d, want Stop + %d retries + final catch-up", updateCalls, maxCodexRolloutRetries)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if got := rec.lastState.Panes["agent"].CodexTranscriptOffset; got != info.Size() {
		t.Fatalf("stored offset = %d, want end of rollout %d", got, info.Size())
	}
}

func TestHookCodexMissingAndRotatedRollout(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout.jsonl")
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "codex", "tool_end", "qm-codex", map[string]interface{}{"transcript_path": path})
	if rec.lastState.Panes["agent"].CodexTranscriptPath != path {
		t.Fatalf("missing rollout path = %q", rec.lastState.Panes["agent"].CodexTranscriptPath)
	}
	appendCodexRollout(t, path, codexCommentaryLine("first"))
	runHookWithStdin(r, "codex", "tool_end", "qm-codex", map[string]interface{}{"transcript_path": path})
	if got := chatTextFor(rec.events[len(rec.events)-1], "say"); got != "first" {
		t.Fatalf("first rollout narration = %q", got)
	}
	oldOffset := rec.lastState.Panes["agent"].CodexTranscriptOffset
	short := codexCommentaryLine("new") + "\n"
	if err := os.WriteFile(path, []byte(short), 0o600); err != nil {
		t.Fatal(err)
	}
	if int64(len(short)) >= oldOffset {
		t.Fatalf("test setup failed: replacement size %d >= old offset %d", len(short), oldOffset)
	}
	runHookWithStdin(r, "codex", "tool_end", "qm-codex", map[string]interface{}{"transcript_path": path})
	if got := chatTextFor(rec.events[len(rec.events)-1], "say"); got != "new" {
		t.Fatalf("rotated rollout narration = %q", got)
	}
}

func appendCodexRollout(t *testing.T, path, line string) {
	t.Helper()
	f, err := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteString(line + "\n"); err != nil {
		f.Close()
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
}

func codexCommentaryLine(text string) string {
	return codexRolloutLine("commentary", text)
}

func codexRolloutLine(phase, text string) string {
	return codexRolloutLineParts(phase, text)
}

func codexRolloutLineParts(phase string, parts ...string) string {
	content := make([]map[string]string, len(parts))
	for i, text := range parts {
		content[i] = map[string]string{"type": "Text", "text": text}
	}
	line, err := json.Marshal(map[string]interface{}{
		"timestamp": "2026-10-07T13:03:49.961Z",
		"ordinal":   11,
		"type":      "event_msg",
		"payload": map[string]interface{}{
			"type":            "item_completed",
			"thread_id":       "thread_123",
			"turn_id":         "turn_123",
			"item":            map[string]interface{}{"type": "AgentMessage", "id": "msg_123", "content": content, "phase": phase},
			"started_at_ms":   int64(1791378229501),
			"completed_at_ms": int64(1791378229960),
		},
	})
	if err != nil {
		panic(err)
	}
	return string(line)
}

func codexCommentaryTexts(entries []codexCommentaryEntry) []string {
	texts := make([]string, len(entries))
	for i, entry := range entries {
		texts[i] = entry.text
	}
	return texts
}

func TestHookCodexUserPromptSubmitLeavesActivityUnchanged(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "codex", State: "idle", Activity: "previous activity"},
		},
	}
	runHookWithStdin(r, "codex", "working", "qm-abc", map[string]interface{}{"prompt": "keep this prompt private"})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "working" {
		t.Fatalf("state = %q, want working", pane.State)
	}
	if pane.Activity != "previous activity" {
		t.Fatalf("activity = %q, want previous activity", pane.Activity)
	}
	if pane.LastKind != "UserPromptSubmit" {
		t.Fatalf("last_kind = %q, want UserPromptSubmit", pane.LastKind)
	}
}

func TestHookCodexSubagentWakeLifecycle(t *testing.T) {
	type hookEvent struct {
		action  string
		payload map[string]interface{}
	}
	tests := []struct {
		name         string
		initial      state.PaneState
		events       []hookEvent
		wantAfter    []string
		wantState    string
		wantActivity string
	}{
		{
			name:         "stopped parent returns to done after subagent stops",
			initial:      state.PaneState{Role: "agent", Agent: "codex", State: "working", Activity: "Parent thinking"},
			wantAfter:    []string{"done", "working", "done"},
			wantState:    "done",
			wantActivity: "Parent reply",
			events: []hookEvent{
				{action: "done", payload: map[string]interface{}{"last_assistant_message": "Parent reply"}},
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "child-1", "tool_name": "Read"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "child-1"}},
			},
		},
		{
			name:         "two waking subagents restore after both stop",
			initial:      state.PaneState{Role: "agent", Agent: "codex", State: "idle", Activity: "Parent reply"},
			wantAfter:    []string{"working", "working", "working", "idle"},
			wantState:    "idle",
			wantActivity: "Parent reply",
			events: []hookEvent{
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "task-1", "tool_name": "Read"}},
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "task-2", "tool_name": "Read"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "task-1"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "task-2"}},
			},
		},
		{
			name:         "parent prompt cancels the wake restore",
			initial:      state.PaneState{Role: "agent", Agent: "codex", State: "done", Activity: "Previous reply"},
			wantAfter:    []string{"working", "working", "working"},
			wantState:    "working",
			wantActivity: "Previous reply",
			events: []hookEvent{
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "task-1", "tool_name": "Read"}},
				{action: "working", payload: map[string]interface{}{"prompt": "continue"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "task-1"}},
			},
		},
		{
			name:         "subagent while parent is working stays suppressed",
			initial:      state.PaneState{Role: "agent", Agent: "codex", State: "working", Activity: "Parent tool"},
			wantAfter:    []string{"working", "working"},
			wantState:    "working",
			wantActivity: "Read: ",
			events: []hookEvent{
				{action: "tool_start", payload: map[string]interface{}{"agent_id": "task-1", "tool_name": "Read"}},
				{action: "subagent_stop", payload: map[string]interface{}{"agent_id": "task-1"}},
			},
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes:     map[string]state.PaneState{"agent": tc.initial},
			}

			for i, event := range tc.events {
				runHookWithStdin(r, "codex", event.action, "qm-abc", event.payload)
				if got := rec.lastState.Panes["agent"].State; got != tc.wantAfter[i] {
					t.Fatalf("after %s state = %q, want %q", event.action, got, tc.wantAfter[i])
				}
			}

			pane := rec.lastState.Panes["agent"]
			if pane.State != tc.wantState || pane.Activity != tc.wantActivity {
				t.Errorf("final pane state/activity = %q / %q, want %q / %q", pane.State, pane.Activity, tc.wantState, tc.wantActivity)
			}
			if pane.SubagentWake != nil {
				t.Errorf("wake state was not cleared: %+v", pane.SubagentWake)
			}
		})
	}
}

func TestHookCodexCapturesThreadIDInManifest(t *testing.T) {
	t.Setenv("CODEX_THREAD_ID", "codex-thread-1")
	root := setTestStateRoot(t)
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	if err := store.Create(state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-abc"}); err != nil {
		t.Fatalf("create manifest: %v", err)
	}

	r := defaultHookRunner()
	r.Now = func() time.Time { return time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC) }
	r.LoadTranscriptTail = func(string) ([]byte, error) { return nil, nil }
	r.TmuxClient = &tmuxEnvStub{}
	stderr := runHookWithStdin(r, "codex", "starting", "qm-abc", nil)
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}

	m, err := store.Read("qm-abc")
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	if got := m.ExtraString("codex_thread_id"); got != "codex-thread-1" {
		t.Fatalf("codex_thread_id: got %q, want %q", got, "codex-thread-1")
	}
}

func TestHookCodexAdoptsAgentlessManifestFromThreadID(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CODEX_THREAD_ID", "")
	t.Setenv("TMUX_PANE", "%8")
	store := newManifestStoreStub("qm-abc", nil)
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	resumeID := "019e7173-dce6-7951-a780-ec5331cd9ca9"
	stderr := runHookWithStdin(r, "codex", "starting", "qm-abc", map[string]interface{}{
		"thread_id": resumeID,
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if len(store.manifest.Agents) != 1 {
		t.Fatalf("agents = %+v, want one adopted agent", store.manifest.Agents)
	}
	agent := store.manifest.Agents[0]
	if agent.Name != "codex" || agent.Role != "agent" || agent.CLI != "codex" ||
		agent.ResumeID != resumeID || agent.Window != tmux.WindowWorkspace {
		t.Fatalf("adopted agent = %+v", agent)
	}
	if got := store.manifest.ExtraString("codex_thread_id"); got != resumeID {
		t.Fatalf("codex_thread_id: got %q, want %q", got, resumeID)
	}
	if len(tmuxEnv.paneOptionCalls) != 1 || tmuxEnv.paneOptionCalls[0] != (tmuxPaneOptionCall{target: "%8", key: tmux.PaneRoleOption, value: tmux.RoleAgent}) {
		t.Fatalf("pane option calls: %+v", tmuxEnv.paneOptionCalls)
	}
}

func TestHookCodexCapturesThreadIDFromPayloadSessionID(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CODEX_THREAD_ID", "")
	store := newManifestStoreStub("qm-abc", nil)
	store.manifest.Agents = []state.AgentManifest{{Name: "codex", Role: "agent"}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	resumeID := "019e7173-dce6-7951-a780-ec5331cd9ca9"
	stderr := runHookWithStdin(r, "codex", "starting", "qm-abc", map[string]interface{}{
		"session_id": resumeID,
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if got := store.manifest.ExtraString("codex_thread_id"); got != resumeID {
		t.Fatalf("codex_thread_id: got %q, want %q", got, resumeID)
	}
	if got := manifestResumeID(store.manifest.Agents, "agent"); got != resumeID {
		t.Fatalf("agent resume_id: got %q, want %q", got, resumeID)
	}
	if len(tmuxEnv.calls) != 1 || tmuxEnv.calls[0] != (tmuxEnvCall{session: "qm-abc", key: "CODEX_THREAD_ID", value: resumeID}) {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestHookCodexCapturesThreadIDFromTranscriptPathWhenEnvUnset(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CODEX_THREAD_ID", "")
	store := newManifestStoreStub("qm-abc", nil)
	store.manifest.Agents = []state.AgentManifest{{Name: "codex", Role: "agent"}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	resumeID := "019e7173-dce6-7951-a780-ec5331cd9ca9"
	stderr := runHookWithStdin(r, "codex", "working", "qm-abc", map[string]interface{}{
		"prompt":          "continue",
		"transcript_path": "/Users/aleksi.tuominen/.codex/sessions/2026/05/29/rollout-2026-05-29T10-57-59-" + resumeID + ".jsonl",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if got := store.manifest.ExtraString("codex_thread_id"); got != resumeID {
		t.Fatalf("codex_thread_id: got %q, want %q", got, resumeID)
	}
	if got := manifestResumeID(store.manifest.Agents, "agent"); got != resumeID {
		t.Fatalf("agent resume_id: got %q, want %q", got, resumeID)
	}
	if len(tmuxEnv.calls) != 1 || tmuxEnv.calls[0] != (tmuxEnvCall{session: "qm-abc", key: "CODEX_THREAD_ID", value: resumeID}) {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestHookCodexThreadIDMatchesExistingSkipsManifestWrite(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CODEX_THREAD_ID", "codex-thread-1")
	store := newManifestStoreStub("qm-abc", map[string]string{"codex_thread_id": "codex-thread-1"})
	store.manifest.Agents = []state.AgentManifest{{
		Name: "codex", Role: "agent", CLI: "codex", ResumeID: "codex-thread-1", Window: tmux.WindowWorkspace,
	}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	stderr := runHookWithStdin(r, "codex", "working", "qm-abc", map[string]interface{}{"prompt": "continue"})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if store.readCalls != 2 {
		t.Fatalf("manifest reads: got %d, want 2", store.readCalls)
	}
	if store.updateCalls != 0 {
		t.Fatalf("manifest update should be skipped when unchanged, got %d updates", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 0 {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestHookCodexThreadIDDifferentUpdatesManifest(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CODEX_THREAD_ID", "new-thread")
	store := newManifestStoreStub("qm-abc", map[string]string{"codex_thread_id": "old-thread"})
	r.Store = store
	r.TmuxClient = &tmuxEnvStub{}

	stderr := runHookWithStdin(r, "codex", "tool_start", "qm-abc", map[string]interface{}{
		"tool_name":  "Read",
		"tool_input": map[string]interface{}{"file_path": "/tmp/file.go"},
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want 1", store.updateCalls)
	}
	if got := store.manifest.ExtraString("codex_thread_id"); got != "new-thread" {
		t.Fatalf("codex_thread_id: got %q, want %q", got, "new-thread")
	}
}

func TestHookCodexThreadIDUnsetLeavesManifestUntouched(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CODEX_THREAD_ID", "")
	store := newManifestStoreStub("qm-abc", nil)
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	stderr := runHookWithStdin(r, "codex", "starting", "qm-abc", nil)
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if store.readCalls != 1 || store.updateCalls != 0 {
		t.Fatalf("manifest should only be read for the session check, reads=%d updates=%d", store.readCalls, store.updateCalls)
	}
	if len(tmuxEnv.calls) != 0 {
		t.Fatalf("tmux env should be untouched, got %+v", tmuxEnv.calls)
	}
}

func TestHookCodexEndToEnd(t *testing.T) {
	r, rec := newTestRunner(t)
	for _, step := range []struct {
		name         string
		action       string
		payload      map[string]interface{}
		wantState    string
		wantActivity string
		wantTool     string
		wantKind     string
	}{
		{
			name:         "session start",
			action:       "starting",
			payload:      map[string]interface{}{"hook_event_name": "SessionStart"},
			wantState:    "starting",
			wantActivity: "started",
			wantKind:     "SessionStart",
		},
		{
			name:         "user prompt",
			action:       "working",
			payload:      map[string]interface{}{"hook_event_name": "UserPromptSubmit", "prompt": "What changed?\nignore"},
			wantState:    "working",
			wantActivity: "started",
			wantKind:     "UserPromptSubmit",
		},
		{
			name:         "pre tool",
			action:       "tool_start",
			payload:      map[string]interface{}{"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": map[string]interface{}{"command": "OPENAI_API_KEY=sk-test echo hi"}},
			wantState:    "working",
			wantActivity: "Bash: echo hi",
			wantTool:     "Bash",
			wantKind:     "PreToolUse",
		},
		{
			name:         "post tool",
			action:       "tool_end",
			payload:      map[string]interface{}{"hook_event_name": "PostToolUse", "tool_name": "Bash"},
			wantState:    "working",
			wantActivity: "Bash: echo hi",
			wantKind:     "PostToolUse",
		},
		{
			name:         "stop",
			action:       "done",
			payload:      map[string]interface{}{"hook_event_name": "Stop", "agent_id": "ignored-by-codex", "last_assistant_message": "All set.\nignore"},
			wantState:    "done",
			wantActivity: "All set.",
			wantKind:     "Stop",
		},
	} {
		stderr := runHookWithStdin(r, "codex", step.action, "qm-abc", step.payload)
		if stderr != "" {
			t.Fatalf("%s stderr: %q", step.name, stderr)
		}
		pane := rec.lastState.Panes["agent"]
		if pane.State != step.wantState {
			t.Errorf("%s state: want %q got %q", step.name, step.wantState, pane.State)
		}
		if pane.Activity != step.wantActivity {
			t.Errorf("%s activity: want %q got %q", step.name, step.wantActivity, pane.Activity)
		}
		if pane.Tool != step.wantTool {
			t.Errorf("%s tool: want %q got %q", step.name, step.wantTool, pane.Tool)
		}
		if pane.LastKind != step.wantKind {
			t.Errorf("%s last_kind: want %q got %q", step.name, step.wantKind, pane.LastKind)
		}
	}
	if len(rec.events) != 5 {
		t.Fatalf("events: want 5 got %d", len(rec.events))
	}
	for _, ev := range rec.events {
		if ev.Agent != "codex" {
			t.Errorf("event agent: %+v", ev)
		}
	}
}

func TestHookCodexStrayStartingDoesNotRegressWorkingPane(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "codex", "starting", "qm-abc", nil)
	runHookWithStdin(r, "codex", "working", "qm-abc", map[string]interface{}{"prompt": "do the thing"})
	if got := rec.lastState.Panes["agent"].State; got != "working" {
		t.Fatalf("setup: pane state = %q, want working", got)
	}

	// Codex re-fires SessionStart mid-task (e.g. around compaction/reconnect);
	// it must not flap an active pane back to "starting".
	stderr := runHookWithStdin(r, "codex", "starting", "qm-abc", nil)
	if stderr != "" {
		t.Errorf("stderr: %q", stderr)
	}
	if got := rec.lastState.Panes["agent"].State; got != "working" {
		t.Errorf("stray SessionStart regressed pane state to %q, want working", got)
	}
}

func TestHookCodexStartingAllowedAfterDone(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "codex", State: "done", LastKind: "Stop"},
		},
	}

	// A genuine resume of a finished session must still be able to move the
	// pane off "done" — continue.go doesn't reset PaneState.State on resume.
	stderr := runHookWithStdin(r, "codex", "starting", "qm-abc", nil)
	if stderr != "" {
		t.Errorf("stderr: %q", stderr)
	}
	if got := rec.lastState.Panes["agent"].State; got != "starting" {
		t.Errorf("genuine resume: pane state = %q, want starting", got)
	}
}

func TestHookCodexPermissionRequestBlocked(t *testing.T) {
	tests := []struct {
		name    string
		payload map[string]interface{}
		want    string
	}{
		{
			name: "message",
			payload: map[string]interface{}{
				"message":    "Allow Codex to run this command?\nsecond line",
				"permission": "ignored because message wins",
			},
			want: "Permission: Allow Codex to run this command?",
		},
		{
			name: "tool input command",
			payload: map[string]interface{}{
				"tool_input": map[string]interface{}{"command": "OPENAI_API_KEY=sk-test git status --short"},
			},
			want: "Permission: git status --short",
		},
		{
			name:    "permission fallback",
			payload: map[string]interface{}{"permission": "approval required"},
			want:    "Permission: approval required",
		},
		{
			name:    "generic fallback",
			payload: map[string]interface{}{},
			want:    "Permission: Permission required",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			stderr := runHookWithStdin(r, "codex", "permission", "qm-abc", tt.payload)
			if stderr != "" {
				t.Fatalf("stderr: %q", stderr)
			}
			pane := rec.lastState.Panes["agent"]
			if pane.State != "blocked" {
				t.Errorf("state: %q", pane.State)
			}
			if pane.Activity != tt.want {
				t.Errorf("activity: want %q got %q", tt.want, pane.Activity)
			}
			if !strings.HasPrefix(pane.Activity, "Permission: ") {
				t.Errorf("activity should start with Permission: got %q", pane.Activity)
			}
			if pane.LastKind != "PermissionRequest" {
				t.Errorf("last_kind: %q", pane.LastKind)
			}
		})
	}
}

func TestHookCodexRequestUserInputBlocksWithQuestion(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "codex", "tool_start", "qm-abc", map[string]interface{}{
		"tool_name": "functions.request_user_input",
		"tool_input": map[string]interface{}{
			"questions": []interface{}{
				map[string]interface{}{
					"question": "Pick a deployment target\nignored",
					"header":   "Deploy",
				},
			},
		},
	})

	pane := rec.lastState.Panes["agent"]
	if pane.State != "blocked" {
		t.Fatalf("state: want %q, got %+v", "blocked", pane)
	}
	if pane.Activity != "Question: Pick a deployment target" {
		t.Fatalf("activity: want %q, got %q", "Question: Pick a deployment target", pane.Activity)
	}
	if pane.Tool != "functions.request_user_input" {
		t.Fatalf("tool: want %q, got %q", "functions.request_user_input", pane.Tool)
	}
	if pane.LastKind != "PreToolUse" {
		t.Fatalf("last_kind: want %q, got %q", "PreToolUse", pane.LastKind)
	}

	ev := rec.events[len(rec.events)-1]
	if ev.State != "blocked" || ev.Activity != "Question: Pick a deployment target" {
		t.Fatalf("event should carry blocked question, got %+v", ev)
	}
}

func TestHookCodexRequestUserInputToolEndClearsQuestion(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {
				Role:     "agent",
				Agent:    "codex",
				State:    "blocked",
				Activity: "Question: Pick a deployment target",
				Tool:     "functions.request_user_input",
				LastKind: "PreToolUse",
			},
		},
	}

	runHookWithStdin(r, "codex", "tool_end", "qm-abc", map[string]interface{}{"tool_name": "functions.request_user_input"})

	pane := rec.lastState.Panes["agent"]
	if pane.State != "working" {
		t.Fatalf("state: want %q, got %+v", "working", pane)
	}
	if pane.Activity != "" {
		t.Fatalf("activity should clear stale question, got %q", pane.Activity)
	}
	if pane.Tool != "" {
		t.Fatalf("tool should clear after tool_end, got %q", pane.Tool)
	}
	if pane.LastKind != "PostToolUse" {
		t.Fatalf("last_kind: want %q, got %q", "PostToolUse", pane.LastKind)
	}
}

func TestHookCodexAsyncQuestionStaysBlockedUntilTheNextPrompt(t *testing.T) {
	r, rec := newTestRunner(t)
	asked := map[string]interface{}{
		"tool_name": "request_user_input_async",
		"tool_input": map[string]interface{}{
			"questions": []interface{}{
				map[string]interface{}{"title": "Did you see every pose?", "options": []interface{}{"Yes", "No"}},
			},
		},
	}
	steps := []struct {
		action    string
		payload   map[string]interface{}
		wantState string
		wantAct   string
	}{
		{"working", map[string]interface{}{"prompt": "demo"}, "working", ""},
		{"tool_start", asked, "blocked", "Question: Did you see every pose?"},
		{"tool_end", map[string]interface{}{"tool_name": "request_user_input_async"}, "blocked", "Question: Did you see every pose?"},
		{"done", map[string]interface{}{"last_assistant_message": "Summary of the run."}, "blocked", "Question: Did you see every pose?"},
		{"working", map[string]interface{}{"prompt": "Yes"}, "working", "Question: Did you see every pose?"},
	}
	for _, step := range steps {
		runHookWithStdin(r, "codex", step.action, "qm-abc", step.payload)
		pane := rec.lastState.Panes["agent"]
		if pane.State != step.wantState {
			t.Fatalf("after %s: state = %q, want %q", step.action, pane.State, step.wantState)
		}
		if step.wantAct != "" && pane.Activity != step.wantAct {
			t.Fatalf("after %s: activity = %q, want %q", step.action, pane.Activity, step.wantAct)
		}
		if ev := rec.events[len(rec.events)-1]; ev.State != step.wantState {
			t.Fatalf("after %s: logged state = %q, want %q", step.action, ev.State, step.wantState)
		}
	}
	var messages []string
	for _, ev := range rec.events {
		for _, entry := range chatEntries(ev) {
			if entry["chat_kind"] == "message" {
				messages = append(messages, entry["chat_text"].(string))
			}
		}
	}
	if len(messages) != 1 || messages[0] != "Summary of the run." {
		t.Fatalf("the turn's final message should still reach the chat, got %q", messages)
	}
}

func TestHookCodexQuestionEndsWhenTheTurnMovesOn(t *testing.T) {
	asked := map[string]interface{}{
		"tool_name":  "request_user_input_async",
		"tool_input": map[string]interface{}{"questions": []interface{}{map[string]interface{}{"title": "Continue?"}}},
	}
	tests := []struct {
		name  string
		steps []struct {
			action  string
			payload map[string]interface{}
		}
		want string
	}{
		{
			// A blocking question that the user answers ends with its tool.
			name: "blocking question answered",
			steps: []struct {
				action  string
				payload map[string]interface{}
			}{
				{"tool_start", map[string]interface{}{"tool_name": "request_user_input", "tool_input": map[string]interface{}{"questions": []interface{}{map[string]interface{}{"question": "Continue?"}}}}},
				{"tool_end", map[string]interface{}{"tool_name": "request_user_input"}},
			},
			want: "working",
		},
		{
			name: "work after an async question",
			steps: []struct {
				action  string
				payload map[string]interface{}
			}{
				{"tool_start", asked},
				{"tool_end", map[string]interface{}{"tool_name": "request_user_input_async"}},
				{"tool_start", map[string]interface{}{"tool_name": "Bash", "tool_input": map[string]interface{}{"command": "ls"}}},
				{"tool_end", map[string]interface{}{"tool_name": "Bash"}},
				{"done", map[string]interface{}{}},
			},
			want: "done",
		},
		{
			// A call that never returned (a malformed one) leaves nothing open.
			name: "async question that never returned",
			steps: []struct {
				action  string
				payload map[string]interface{}
			}{
				{"tool_start", asked},
				{"done", map[string]interface{}{}},
			},
			want: "done",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			runHookWithStdin(r, "codex", "working", "qm-abc", map[string]interface{}{"prompt": "go"})
			for _, step := range tt.steps {
				runHookWithStdin(r, "codex", step.action, "qm-abc", step.payload)
			}
			if got := rec.lastState.Panes["agent"].State; got != tt.want {
				t.Fatalf("state = %q, want %q", got, tt.want)
			}
		})
	}
}
