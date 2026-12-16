package cmd

import (
	"bytes"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

func TestHandoffNotesFromStdin(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name, input string
		wantError   string
	}{
		{name: "valid", input: `{"qm-master":"handoff note"}`},
		{name: "empty", input: `{}`, wantError: "requires a JSON object"},
		{name: "malformed", input: `{"qm-master":42}`, wantError: "decode handoff notes"},
		{name: "too large", input: strings.Repeat(" ", state.MaxHandoffNotesBytes+1), wantError: "exceeds"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			notes, err := readHandoffNotes(strings.NewReader(tt.input), "-")
			if tt.wantError != "" {
				if err == nil || !strings.Contains(err.Error(), tt.wantError) {
					t.Fatalf("error = %v, want %q", err, tt.wantError)
				}
				return
			}
			if err != nil || notes["qm-master"] != "handoff note" {
				t.Fatalf("notes = %v, %v", notes, err)
			}
		})
	}
}

func TestHandoffLaunchRejectsOldHooksAndRecordsFirstTurn(t *testing.T) {
	const id = "qm-handoff-master"
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	store := state.OpenStore(root)
	if err := store.Create(state.Manifest{
		SessionID: id, AgentLaunchID: "new-launch",
		Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}},
	}); err != nil {
		t.Fatal(err)
	}

	runner := newHookRunner(store, nil)
	var stderr bytes.Buffer
	t.Setenv(state.AgentLaunchEnv, "old-launch")
	runHook(runner, hookOptions{
		session: id, agent: "claude", action: "stopped",
		stdin: []byte(`{"session_id":"old-conversation","hook_event_name":"SessionEnd"}`),
	}, &stderr)
	if ss, err := state.LoadSessionStateAt(root, id); ss != nil || err != nil {
		t.Fatalf("old launch wrote state: %+v, %v", ss, err)
	}

	t.Setenv(state.AgentLaunchEnv, "new-launch")
	runHook(runner, hookOptions{
		session: id, agent: "claude", action: "working",
		stdin: []byte(`{"session_id":"new-conversation","hook_event_name":"UserPromptSubmit","prompt":"handoff note"}`),
	}, &stderr)
	ss, err := state.LoadSessionStateAt(root, id)
	if err != nil || ss == nil || ss.HandoffTurn != "new-launch" || ss.Panes["agent"].State != "working" {
		t.Fatalf("new launch state: %+v, %v, stderr %q", ss, err, stderr.String())
	}
	m, err := store.Read(id)
	if err != nil || m.Agents[0].ResumeID != "new-conversation" || m.AgentLaunchID != "new-launch" {
		t.Fatalf("captured resume ID: %v, %v", m.Agents, err)
	}
}

func TestHandoffStatusRefusesQueueingFlags(t *testing.T) {
	t.Parallel()
	for _, flags := range [][]string{{"--status", "--workers"}, {"--status", "--notes-file", "-"}} {
		t.Run(strings.Join(flags, " "), func(t *testing.T) {
			t.Parallel()
			store, err := state.NewStore(t.TempDir())
			if err != nil {
				t.Fatal(err)
			}
			cmd := newHandoffCmd(store, nil, "", nil)
			cmd.SetArgs(append([]string{"--master", "qm-master"}, flags...))
			cmd.SetOut(&bytes.Buffer{})
			cmd.SetErr(&bytes.Buffer{})
			if err := cmd.ExecuteContext(t.Context()); err == nil || !strings.Contains(err.Error(), "--status cannot be used with") {
				t.Fatalf("error = %v", err)
			}
		})
	}
}
