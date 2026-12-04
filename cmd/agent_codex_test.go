package cmd

import (
	"os"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// A headless Codex worker's reasoning summaries go to its own thinking log, with
// credentials masked, and to its plate; a master's are not recorded.
func TestCodexThinkingRecorderWritesWorkersOnly(t *testing.T) {
	t.Parallel()
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	const master, worker = "qm-1700000010", "qm-1700000011"
	for _, m := range []state.Manifest{
		{SessionID: master, Agents: []state.AgentManifest{{Name: "codex", Role: "agent"}}},
		{SessionID: worker, Agents: []state.AgentManifest{{Name: "codex", Role: "agent", Mode: state.ModeHeadless}}},
	} {
		if err := store.Create(m); err != nil {
			t.Fatal(err)
		}
	}
	if err := store.Update(worker, func(m *state.Manifest) { m.SetExtra("parent_session", master) }); err != nil {
		t.Fatal(err)
	}

	at := time.Date(2026, 12, 2, 4, 0, 0, 0, time.UTC)
	if err := thinkingRecorder(store, master)("A master's reasoning.", at); err != nil {
		t.Fatalf("master: %v", err)
	}
	if err := thinkingRecorder(store, worker)(`Checking the build. The "api_key": "sk-example-secret" is set.`, at); err != nil {
		t.Fatalf("worker: %v", err)
	}

	if _, err := os.Stat(state.SessionThinkingLogPath(store.Root(), master)); !os.IsNotExist(err) {
		t.Errorf("a master's thinking was recorded: %v", err)
	}
	data, err := os.ReadFile(state.SessionThinkingLogPath(store.Root(), worker))
	if err != nil {
		t.Fatalf("the worker's thinking log: %v", err)
	}
	if !strings.Contains(string(data), "Checking the build.") || strings.Contains(string(data), "sk-example-secret") {
		t.Errorf("thinking log = %s", data)
	}
	if visible, err := os.ReadFile(state.SessionStateLogPath(store.Root(), worker)); err == nil && strings.Contains(string(visible), "Checking the build.") {
		t.Errorf("thinking leaked into state.jsonl: %s", visible)
	}

	// The block is the worker's latest line, at its time, and the chat time moves to it.
	ss, err := state.LoadSessionStateAt(store.Root(), worker)
	if err != nil || ss == nil {
		t.Fatalf("load worker state = %v, %v", ss, err)
	}
	pane := ss.Panes["agent"]
	if !strings.Contains(pane.Narration, "Checking the build.") || strings.Contains(pane.Narration, "sk-example-secret") {
		t.Errorf("plate = %q, want the block with the credential redacted", pane.Narration)
	}
	if !pane.LastChatAt.Equal(at) {
		t.Errorf("LastChatAt = %s, want %s", pane.LastChatAt, at)
	}
}
