package cmd

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"os"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/workerfeed"
	"github.com/spf13/cobra"
)

func TestHookPiBeforeAgentStartLeavesActivityUnchanged(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "pi", State: "starting", Activity: "started"},
		},
	}
	runHookWithStdin(r, "pi", "session_start", "qm-abc", map[string]interface{}{"prompt": "session prompt"})
	if got := rec.lastState.Panes["agent"].Activity; got != "started" {
		t.Fatalf("session_start activity = %q, want started", got)
	}
	runHookWithStdin(r, "pi", "before_agent_start", "qm-abc", map[string]interface{}{"prompt": "keep this prompt private"})
	pane := rec.lastState.Panes["agent"]
	if pane.Activity != "started" {
		t.Fatalf("before_agent_start activity = %q, want previous value %q", pane.Activity, "started")
	}
	runHookWithStdin(r, "pi", "agent_start", "qm-abc", nil)
	pane = rec.lastState.Panes["agent"]
	if pane.State != "working" || pane.Activity != "started" {
		t.Fatalf("agent_start pane = %+v, want working with previous activity", pane)
	}
}

func TestHookPiStyleSessionShutdownClearsAdoptedAgent(t *testing.T) {
	for _, agentName := range []string{"pi"} {
		t.Run(agentName, func(t *testing.T) {
			r, _ := newTestRunner(t)
			t.Setenv("TMUX_PANE", "%7")
			store := newManifestStoreStub("qm-abc", map[string]string{"adopted_pane": "%7"})
			store.manifest.Title = "Old title"
			store.manifest.WindowName = "party (Old title)"
			store.manifest.Agents = []state.AgentManifest{{
				Name: agentName, Role: "agent", CLI: agentName, ResumeID: agentName + "-session-1", Window: tmux.WindowWorkspace,
			}}
			tmuxEnv := &tmuxEnvStub{}
			r.Store = store
			r.TmuxClient = tmuxEnv

			stderr := runHookWithStdin(r, agentName, "session_shutdown", "qm-abc", nil)
			if stderr != "" {
				t.Fatalf("stderr: %q", stderr)
			}
			if len(store.manifest.Agents) != 0 {
				t.Fatalf("agents = %+v, want cleared", store.manifest.Agents)
			}
			if manifestHasExtra(store.manifest, "adopted_pane") {
				t.Fatalf("adopted_pane should be cleared, extras=%+v", store.manifest.Extra)
			}
			if store.manifest.Title != "Shell" || store.manifest.WindowName != "" {
				t.Fatalf("title/window = %q/%q, want Shell/blank", store.manifest.Title, store.manifest.WindowName)
			}
			if got := store.manifest.ExtraString("title_provisional"); got != "1" {
				t.Fatalf("title_provisional: got %q, want 1", got)
			}
			if len(tmuxEnv.paneOptionCalls) != 1 || tmuxEnv.paneOptionCalls[0] != (tmuxPaneOptionCall{target: "%7", key: tmux.PaneRoleOption, value: tmux.RoleShell}) {
				t.Fatalf("pane option calls: %+v", tmuxEnv.paneOptionCalls)
			}
		})
	}
}

func TestPiToolActivityUsesClaudeVocabulary(t *testing.T) {
	tests := []struct {
		name    string
		payload piPayload
		want    string
	}{
		{
			name:    "edit",
			payload: piPayload{ToolName: "write", Args: map[string]interface{}{"path": "/tmp/foo.go"}},
			want:    "Edit: foo.go",
		},
		{
			name:    "apply patch",
			payload: piPayload{ToolName: "apply_patch", Args: map[string]interface{}{"file_path": "/tmp/patch.go"}},
			want:    "Edit: patch.go",
		},
		{
			name:    "read from summary",
			payload: piPayload{Tool: piToolPayload{Name: "read", Summary: "read: /tmp/bar.md"}},
			want:    "Read: bar.md",
		},
		{
			name:    "bash",
			payload: piPayload{ToolName: "shell", Args: map[string]interface{}{"cmd": "OPENAI_API_KEY=sk-test echo hi"}},
			want:    "Bash: echo hi",
		},
		{
			name:    "agent",
			payload: piPayload{ToolName: "Task", Args: map[string]interface{}{"description": "check this\nignore"}},
			want:    "Agent: check this",
		},
		{
			name:    "search",
			payload: piPayload{Tool: piToolPayload{Name: "grep"}, Args: map[string]interface{}{"pattern": "needle\nignore"}},
			want:    "Search: needle",
		},
		{
			name:    "unknown raw name",
			payload: piPayload{ToolName: "custom_tool", Args: map[string]interface{}{"query": "ignored"}},
			want:    "custom_tool",
		},
		{
			name:    "summary fallback",
			payload: piPayload{Tool: piToolPayload{Summary: "tool summary"}},
			want:    "tool summary",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := piToolCall(tt.payload).activity(); got != tt.want {
				t.Fatalf("piToolCall().activity() = %q, want %q", got, tt.want)
			}
		})
	}
}

func TestHookPiPromptOnlyFallbackDoesNotUpdateActivityOrSay(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{
		SessionID: "qm-abc",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "pi", State: "working", Activity: "previous activity"},
		},
	}
	runHookWithStdin(r, "pi", "say", "qm-abc", map[string]interface{}{
		"prompt": "private prompt", "snippet": "You: private prompt",
		"recent": []string{"private prompt"},
	})
	pane := rec.lastState.Panes["agent"]
	if pane.Activity != "previous activity" {
		t.Fatalf("activity = %q, want previous value %q", pane.Activity, "previous activity")
	}
	if got := chatTextFor(rec.events[len(rec.events)-1], "say"); got != "" {
		t.Fatalf("prompt-only event emitted say entry %q", got)
	}
}

// agent_settled is the idle report.
// A dialog that closes resumes the run only when the run is still open.
func TestHookPiAgentSettledIsIdleAndDialogEndResumes(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "agent_start", "qm-abc", map[string]interface{}{})
	runHookWithStdin(r, "pi", "agent_settled", "qm-abc", map[string]interface{}{
		"message": map[string]interface{}{"role": "assistant", "content": "Done."},
		"busy":    false,
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "done" || pane.Activity != "Done." {
		t.Fatalf("settled pane = state %q activity %q, want done with the final text", pane.State, pane.Activity)
	}

	runHookWithStdin(r, "pi", "waiting_for_user", "qm-abc", map[string]interface{}{"prompt": "Pick a target"})
	runHookWithStdin(r, "pi", "ui_prompt_end", "qm-abc", map[string]interface{}{"busy": false})
	if pane = rec.lastState.Panes["agent"]; pane.State != "done" || pane.Activity != "" {
		t.Fatalf("closed dialog while idle = state %q activity %q, want done with the question cleared", pane.State, pane.Activity)
	}

	runHookWithStdin(r, "pi", "agent_start", "qm-abc", map[string]interface{}{})
	runHookWithStdin(r, "pi", "waiting_for_user", "qm-abc", map[string]interface{}{"prompt": "Pick a target"})
	runHookWithStdin(r, "pi", "ui_prompt_end", "qm-abc", map[string]interface{}{"busy": true})
	if pane = rec.lastState.Panes["agent"]; pane.State != "working" {
		t.Fatalf("closed dialog during a run = state %q, want working", pane.State)
	}
}

func TestHookPiWaitingForUserBlocksWithQuestion(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "waiting_for_user", "qm-abc", map[string]interface{}{
		"prompt": "Pick a deployment target\nignored",
		"tool":   map[string]interface{}{"name": "ask_user", "summary": "Fallback question"},
	})
	pane := rec.lastState.Panes["agent"]
	if pane.State != "blocked" {
		t.Fatalf("state: want %q, got %+v", "blocked", pane)
	}
	if !strings.HasPrefix(pane.Activity, "Question: ") {
		t.Fatalf("activity should start with Question: got %q", pane.Activity)
	}
	if pane.Activity != "Question: Pick a deployment target" {
		t.Fatalf("activity: want %q, got %q", "Question: Pick a deployment target", pane.Activity)
	}
	if pane.Tool != "ask_user" {
		t.Fatalf("tool: want %q, got %q", "ask_user", pane.Tool)
	}
	if pane.LastKind != "waiting_for_user" {
		t.Fatalf("last_kind: want %q, got %q", "waiting_for_user", pane.LastKind)
	}

	runHookWithStdin(r, "pi", "tool_execution_start", "qm-abc", map[string]interface{}{"tool_name": "ask_user"})
	pane = rec.lastState.Panes["agent"]
	if pane.State != "blocked" || pane.Activity != "Question: Pick a deployment target" || pane.LastKind != "waiting_for_user" {
		t.Fatalf("tool heartbeat should preserve blocked question, got %+v", pane)
	}
	if got := chatKinds(rec.events[len(rec.events)-1]); !slices.Equal(got, []string{"action"}) {
		t.Fatalf("blocked tool action chat kinds = %v, want [action]", got)
	}

	runHookWithStdin(r, "pi", "tool_execution_end", "qm-abc", map[string]interface{}{"tool_name": "ask_user"})
	pane = rec.lastState.Panes["agent"]
	if pane.State != "working" || pane.Activity != "" || pane.Tool != "" || pane.LastKind != "tool_execution_end" {
		t.Fatalf("tool end should clear blocked question, got %+v", pane)
	}
}

func TestHookPiEventsEndToEnd(t *testing.T) {
	r, rec := newTestRunner(t)
	command := "OPENAI_API_KEY=sk-xxx echo hello from pi"
	steps := []struct {
		action       string
		payload      map[string]interface{}
		wantState    string
		wantActivity string
		wantTool     string
	}{
		{
			action: "session_start",
			payload: map[string]interface{}{
				"session_file":  "2026-05-20T12-00-00-000Z_123e4567-e89b-12d3-a456-426614174000.jsonl",
				"pi_session_id": "123e4567-e89b-12d3-a456-426614174000",
				"recent":        []string{"previous line"},
			},
			wantState:    "starting",
			wantActivity: "started",
		},
		{action: "before_agent_start", wantState: "starting", wantActivity: "started"},
		{action: "agent_start", wantState: "working", wantActivity: "started"},
		{
			action: "say",
			payload: map[string]interface{}{
				"message": map[string]interface{}{"role": "assistant", "content": "Hello\nfrom Pi"},
			},
			wantState:    "working",
			wantActivity: "Hello",
		},
		{
			action: "tool_execution_start",
			payload: map[string]interface{}{
				"tool_name": "bash",
				"args":      map[string]interface{}{"command": command},
			},
			wantState:    "working",
			wantActivity: "Bash: echo hello from pi",
			wantTool:     "bash",
		},
		{action: "tool_execution_end", payload: map[string]interface{}{"tool_name": "bash"}, wantState: "working", wantActivity: "Bash: echo hello from pi"},
		{
			action: "agent_settled",
			payload: map[string]interface{}{
				"message": map[string]interface{}{"role": "assistant", "content": "Final answer\nsecond line ignored"},
			},
			wantState:    "done",
			wantActivity: "Final answer",
		},
		{action: "session_shutdown", wantState: "stopped", wantActivity: "Final answer"},
	}

	for _, step := range steps {
		stderr := runHookWithStdin(r, "pi", step.action, "qm-abc", step.payload)
		if stderr != "" {
			t.Fatalf("%s stderr: %q", step.action, stderr)
		}
		pane := rec.lastState.Panes["agent"]
		if pane.State != step.wantState {
			t.Fatalf("%s state: want %q, got %+v", step.action, step.wantState, pane)
		}
		if pane.Activity != step.wantActivity {
			t.Fatalf("%s activity: want %q, got %q", step.action, step.wantActivity, pane.Activity)
		}
		if pane.Tool != step.wantTool {
			t.Fatalf("%s tool: want %q, got %q", step.action, step.wantTool, pane.Tool)
		}
		if pane.Agent != "pi" || pane.Role != "agent" {
			t.Fatalf("%s pane identity: %+v", step.action, pane)
		}
		if pane.LastKind != step.action {
			t.Fatalf("%s last_kind: %q", step.action, pane.LastKind)
		}
	}

	pane := rec.lastState.Panes["agent"]
	if pane.SessionFile != "2026-05-20T12-00-00-000Z_123e4567-e89b-12d3-a456-426614174000.jsonl" {
		t.Errorf("session_file not carried through: %q", pane.SessionFile)
	}
	if pane.PiSessionID != "123e4567-e89b-12d3-a456-426614174000" {
		t.Errorf("pi_session_id not carried through: %q", pane.PiSessionID)
	}
	if len(pane.Recent) == 0 || pane.Recent[len(pane.Recent)-1] != "second line ignored" {
		t.Errorf("recent not carried through/derived: %+v", pane.Recent)
	}
	if len(rec.events) != len(steps) {
		t.Errorf("event count: want %d, got %d", len(steps), len(rec.events))
	}
	if rec.updateCalls != len(steps) || rec.writeCalls != len(steps) {
		t.Errorf("updates/writes: want %d/%d, got %d/%d", len(steps), len(steps), rec.updateCalls, rec.writeCalls)
	}
}

func TestHookPiDiscreteChatEventsAndMetadata(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "session_start", "qm-chat", nil)
	runHookWithStdin(r, "pi", "agent_start", "qm-chat", nil)
	if got := rec.lastState.Panes["agent"].State; got != "working" {
		t.Fatalf("agent_start state = %q, want working", got)
	}

	pane := rec.lastState.Panes["agent"]
	pane.LastChatAt = time.Time{}
	rec.lastState.Panes["agent"] = pane
	runHookWithStdin(r, "pi", "say", "qm-chat", map[string]interface{}{
		"message": map[string]interface{}{"role": "assistant", "content": "Checking the config\nbefore editing"},
		"recent":  []string{"Checking the config", "before editing"},
		"turn":    map[string]interface{}{"index": float64(1), "status": "running"},
		"usage":   map[string]interface{}{"last": map[string]interface{}{"input": float64(12)}},
	})
	say := rec.events[len(rec.events)-1]
	if got := chatKinds(say); !slices.Equal(got, []string{"say"}) {
		t.Fatalf("say chat kinds = %v, want [say]", got)
	}
	if got := chatTextFor(say, "say"); got != "Checking the config\nbefore editing" {
		t.Fatalf("say text = %q", got)
	}
	if say.Fields["turn"] == nil || say.Fields["usage"] == nil {
		t.Fatalf("turn/usage metadata missing from event fields: %#v", say.Fields)
	}
	if got := rec.lastState.Panes["agent"].LastChatAt; !got.Equal(r.Now()) {
		t.Fatalf("say LastChatAt = %s, want %s", got, r.Now())
	}

	pane = rec.lastState.Panes["agent"]
	pane.LastChatAt = time.Time{}
	rec.lastState.Panes["agent"] = pane
	runHookWithStdin(r, "pi", "tool_execution_start", "qm-chat", map[string]interface{}{
		"tool": map[string]interface{}{"name": "bash", "summary": "bash: go test ./..."},
	})
	tool := rec.events[len(rec.events)-1]
	if !slices.Contains(chatKinds(tool), "action") || chatTextFor(tool, "action") != "bash" {
		t.Fatalf("tool chat entries = %#v", chatEntries(tool))
	}
	if got := rec.lastState.Panes["agent"].LastChatAt; !got.Equal(r.Now()) {
		t.Fatalf("action LastChatAt = %s, want %s", got, r.Now())
	}
	runHookWithStdin(r, "pi", "tool_execution_end", "qm-chat", nil)
	if rec.lastState.Panes["agent"].Tool != "" || len(chatEntries(rec.events[len(rec.events)-1])) != 0 {
		t.Fatalf("tool end did not clear tool without a chat entry: pane=%+v event=%+v", rec.lastState.Panes["agent"], rec.events[len(rec.events)-1])
	}

	runHookWithStdin(r, "pi", "agent_settled", "qm-chat", map[string]interface{}{
		"message": map[string]interface{}{"role": "assistant", "content": "All tests passed.\nReady to merge."},
		"snippet": "Ready to merge.",
		"recent":  []string{"All tests passed.", "Ready to merge."},
	})
	final := rec.events[len(rec.events)-1]
	if got := chatTextFor(final, "message"); got != "All tests passed.\nReady to merge." {
		t.Fatalf("final message = %q", got)
	}
	if got := rec.lastState.Panes["agent"].Activity; got != "Ready to merge." {
		t.Fatalf("final activity snippet = %q", got)
	}
	if got := rec.lastState.Panes["agent"].LastChatAt; !got.Equal(r.Now()) {
		t.Fatalf("message LastChatAt = %s, want %s", got, r.Now())
	}
	if !slices.Contains(chatKinds(final), "status") || rec.lastState.Panes["agent"].State != "done" {
		t.Fatalf("final event/state = %#v/%q", chatEntries(final), rec.lastState.Panes["agent"].State)
	}

	runHookWithStdin(r, "pi", "waiting_for_user", "qm-chat", map[string]interface{}{"prompt": "Choose a target"})
	blocked := rec.events[len(rec.events)-1]
	if rec.lastState.Panes["agent"].State != "blocked" || chatTextFor(blocked, "status") != "blocked" {
		t.Fatalf("blocked event/state = %#v/%q", chatEntries(blocked), rec.lastState.Panes["agent"].State)
	}
	runHookWithStdin(r, "pi", "session_shutdown", "qm-chat", nil)
	if rec.lastState.Panes["agent"].State != "stopped" {
		t.Fatalf("shutdown state = %q, want stopped", rec.lastState.Panes["agent"].State)
	}
}

func TestSidecarHookPreservesAgentIdentity(t *testing.T) {
	for _, tc := range []struct {
		action       string
		payload      string
		wantEvents   []string
		wantProgress string
	}{
		{action: "agent_start", payload: `{}`, wantEvents: []string{"agent_start"}},
		{
			action: "batch",
			payload: `{"events":[
				{"action":"agent_start","payload":{}},
				{"action":"progress","payload":{"progress":"Reading files"}}
			]}`,
			wantEvents:   []string{"agent_start", "progress"},
			wantProgress: "Reading files",
		},
	} {
		t.Run(tc.action, func(t *testing.T) {
			runner, recorded := newTestRunner(t)
			const agentName = "example-agent"
			handlePi(runner, "qm-sidecar", hookOptions{
				ctx: t.Context(), agent: agentName, action: tc.action, stdin: []byte(tc.payload),
			}, io.Discard)
			var actions []string
			for _, event := range recorded.events {
				if event.Agent != agentName {
					t.Fatalf("event %q owned by %q, want %q", event.Action, event.Agent, agentName)
				}
				actions = append(actions, event.Action)
			}
			if !slices.Equal(actions, tc.wantEvents) {
				t.Fatalf("sidecar actions = %v, want %v", actions, tc.wantEvents)
			}
			if recorded.lastState == nil || recorded.lastState.Panes["agent"].Agent != agentName {
				t.Fatalf("sidecar state = %+v, want pane owned by %q", recorded.lastState, agentName)
			}
			if progress := recorded.lastState.Panes["agent"].PiProgress; progress != tc.wantProgress {
				t.Fatalf("sidecar progress = %q, want %q", progress, tc.wantProgress)
			}
		})
	}
}

func TestHookPiBatchPreservesEventOrderAndChatEntries(t *testing.T) {
	r, rec := newTestRunner(t)
	stderr := runHookWithStdin(r, "pi", "batch", "qm-chat", map[string]interface{}{
		"events": []interface{}{
			map[string]interface{}{"action": "session_start", "payload": map[string]interface{}{}},
			map[string]interface{}{"action": "agent_start", "payload": map[string]interface{}{}},
			map[string]interface{}{"action": "say", "payload": map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": "Checking the config"}}},
			map[string]interface{}{"action": "tool_execution_start", "payload": map[string]interface{}{"tool": map[string]interface{}{"name": "bash"}}},
			map[string]interface{}{"action": "waiting_for_user", "payload": map[string]interface{}{"prompt": "Continue?"}},
			map[string]interface{}{"action": "tool_execution_end", "payload": map[string]interface{}{}},
			map[string]interface{}{"action": "agent_settled", "payload": map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": "Finished."}}},
		},
	})
	if stderr != "" {
		t.Fatalf("batch stderr: %q", stderr)
	}
	if len(rec.events) != 7 || rec.updateCalls != 1 {
		t.Fatalf("batch events/updates = %d/%d, want 7/1", len(rec.events), rec.updateCalls)
	}
	if got := chatTextFor(rec.events[2], "say"); got != "Checking the config" {
		t.Fatalf("say entry = %q", got)
	}
	if got := chatTextFor(rec.events[3], "action"); got != "bash" {
		t.Fatalf("action entry = %q", got)
	}
	if got := chatTextFor(rec.events[4], "status"); got != "blocked" {
		t.Fatalf("blocked status entry = %q", got)
	}
	if got := chatTextFor(rec.events[6], "message"); got != "Finished." {
		t.Fatalf("message entry = %q", got)
	}
	if got := rec.lastState.Panes["agent"].State; got != "done" {
		t.Fatalf("final pane state = %q", got)
	}
	if got := rec.lastState.Panes["agent"].LastChatAt; !got.Equal(r.Now()) {
		t.Fatalf("batch LastChatAt = %s, want %s", got, r.Now())
	}
}

func TestHookPiBatchProductionPathFeedsWorkerChat(t *testing.T) {
	t.Setenv("QUESTMASTER_TMUX_SERVER", "dev_previous")
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	t.Setenv("QUESTMASTER_SESSION", "qm-pi-worker")
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new state store: %v", err)
	}
	if err := store.Create(state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-pi-master", Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}, Workers: []string{"qm-pi-worker"}}); err != nil {
		t.Fatalf("create master manifest: %v", err)
	}
	workerManifest := state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-pi-worker", Title: "Pi worker"}
	workerManifest.SetExtra("parent_session", "qm-pi-master")
	if err := store.Create(workerManifest); err != nil {
		t.Fatalf("create worker manifest: %v", err)
	}
	input := `{"events":[
		{"action":"agent_start","payload":{}},
		{"action":"tool_execution_start","payload":{"tool_name":"bash","args":{"command":"go test ./..."}}},
		{"action":"say","payload":{"message":{"role":"assistant","content":"Running the checks."}}},
		{"action":"agent_settled","payload":{"message":{"role":"assistant","content":"All checks passed."}}}
	]}`
	var stderr bytes.Buffer
	if err := executeWithArgs([]string{"hook", "pi", "batch"}, strings.NewReader(input), &bytes.Buffer{}, &stderr, func() *cobra.Command { return NewRootCmd() }); err != nil {
		t.Fatalf("execute real hook fast path: %v", err)
	}
	if stderr.Len() != 0 {
		t.Fatalf("hook stderr: %q", stderr.String())
	}

	logData, err := os.ReadFile(state.SessionStateLogPath(root, "qm-pi-worker"))
	if err != nil {
		t.Fatalf("read event log: %v", err)
	}
	var events []state.StateEvent
	for _, line := range bytes.Split(bytes.TrimSpace(logData), []byte("\n")) {
		var event state.StateEvent
		if err := json.Unmarshal(line, &event); err != nil {
			t.Fatalf("decode event: %v", err)
		}
		events = append(events, event)
	}
	if len(events) != 4 {
		t.Fatalf("event count = %d, want 4", len(events))
	}
	if got := []string{events[0].Action, events[1].Action, events[2].Action, events[3].Action}; !slices.Equal(got, []string{"agent_start", "tool_execution_start", "say", "agent_settled"}) {
		t.Fatalf("event order = %v", got)
	}
	ss, err := state.LoadSessionStateAt(root, "qm-pi-worker")
	if err != nil {
		t.Fatalf("load worker state: %v", err)
	}
	if pane := ss.Panes["agent"]; pane.State != "done" || pane.LastChatAt.IsZero() {
		t.Fatalf("saved worker pane = %+v", pane)
	}

	history, err := workerfeed.ReadHistory(root, "qm-pi-master", "qm-pi-worker", "", 50)
	if err != nil {
		t.Fatalf("read worker chat: %v", err)
	}
	kinds := make(map[string]bool)
	for _, entry := range history.Entries {
		kinds[entry.Kind] = true
	}
	for _, kind := range []string{"status", "action", "say", "message"} {
		if !kinds[kind] {
			t.Errorf("chat history missing %q: %#v", kind, history.Entries)
		}
	}
	if rendered := workerfeed.RenderText(history.Entries, true); !strings.Contains(rendered, "Bash: go test ./...") || !strings.Contains(rendered, "Running the checks.") || !strings.Contains(rendered, "All checks passed.") {
		t.Fatalf("rendered worker chat = %q", rendered)
	}
}

func TestHookPiBatchedEntriesKeepOccurrenceOrderBeforeReport(t *testing.T) {
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new state store: %v", err)
	}
	createFeedManifests(t, store, "qm-pi-worker")
	base := time.Date(2026, 10, 8, 1, 0, 0, 0, time.UTC)
	sayAt, actionAt, reportAt, processedAt := base, base.Add(100*time.Millisecond), base.Add(200*time.Millisecond), base.Add(time.Second)
	if err := state.UpdateAndLogAt(root, "qm-pi-worker", &state.StateEvent{Ts: base.Add(-time.Second), Action: "seed"}, func(ss *state.SessionState) bool {
		ss.Panes["agent"] = state.PaneState{Role: "agent", Agent: "pi", State: "working", LastChatStatus: "working"}
		return true
	}); err != nil {
		t.Fatalf("seed worker state: %v", err)
	}
	if err := state.AppendStateEventAt(root, "qm-pi-worker", state.StateEvent{
		Ts: reportAt, Action: "report", Fields: map[string]interface{}{
			"chat_entries": []interface{}{map[string]interface{}{"chat_kind": "report", "chat_text": "Finished the smoke test."}},
		},
	}); err != nil {
		t.Fatalf("append report event: %v", err)
	}
	r, _ := newTestRunner(t)
	r.Now = func() time.Time { return processedAt }
	r.UpdateAndLog = func(ctx context.Context, sessionID string, event *state.StateEvent, mutate func(*state.SessionState) bool, extraEvents func(*state.StateEvent) []*state.StateEvent) error {
		return state.UpdateAndLogAt(root, sessionID, event, mutate)
	}
	r.UpdateAndLogEvents = state.UpdateAndLogBatch
	stderr := runHookWithStdin(r, "pi", "batch", "qm-pi-worker", map[string]interface{}{
		"events": []interface{}{
			map[string]interface{}{"action": "say", "payload": map[string]interface{}{
				"message": map[string]interface{}{"role": "assistant", "content": "Running the final smoke test."}, "occurred_at_ms": sayAt.UnixMilli(),
			}},
			map[string]interface{}{"action": "tool_execution_start", "payload": map[string]interface{}{
				"occurred_at_ms": actionAt.UnixMilli(), "tool": map[string]interface{}{"name": "bash", "summary": "bash: questmaster send master"},
			}},
		},
	})
	if stderr != "" {
		t.Fatalf("Pi hook stderr: %q", stderr)
	}
	history, err := workerfeed.ReadHistory(root, "qm-master", "qm-pi-worker", "", 50)
	if err != nil {
		t.Fatalf("read worker chat: %v", err)
	}
	rendered := workerfeed.RenderText(history.Entries, true)
	sayIndex := strings.Index(rendered, "Running the final smoke test.")
	actionIndex := strings.Index(rendered, "Cast [bash]")
	reportIndex := strings.Index(rendered, "[Report] Finished the smoke test.")
	if sayIndex < 0 || actionIndex < 0 || reportIndex < 0 || !(sayIndex < actionIndex && actionIndex < reportIndex) {
		t.Fatalf("rendered worker chat = %q, want say, Cast, then Report", rendered)
	}
	if !history.Entries[0].Timestamp.Equal(sayAt) || !history.Entries[1].Timestamp.Equal(actionAt) || !history.Entries[2].Timestamp.Equal(reportAt) {
		t.Fatalf("entry timestamps = %v, want say %s, action %s, report %s", []time.Time{history.Entries[0].Timestamp, history.Entries[1].Timestamp, history.Entries[2].Timestamp}, sayAt, actionAt, reportAt)
	}
}

func TestHookPiBatchStateWriteFailureKeepsFeedRecords(t *testing.T) {
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	const sessionID = "qm-pi-atomic"
	const masterID = "qm-pi-atomic-master"
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new state store: %v", err)
	}
	if err := store.Create(state.Manifest{TmuxServer: "dev_previous", SessionID: masterID, Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}, Workers: []string{sessionID}}); err != nil {
		t.Fatalf("create master manifest: %v", err)
	}
	workerManifest := state.Manifest{TmuxServer: "dev_previous", SessionID: sessionID, Title: "Pi worker"}
	workerManifest.SetExtra("parent_session", masterID)
	if err := store.Create(workerManifest); err != nil {
		t.Fatalf("create worker manifest: %v", err)
	}
	initial := &state.SessionState{
		SessionID: sessionID,
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {Role: "agent", Agent: "pi", State: "idle", LastKind: "agent_settled"},
		},
	}
	if err := state.SaveSessionState(sessionID, initial); err != nil {
		t.Fatalf("save initial state: %v", err)
	}
	if err := state.AppendStateEventAt(root, sessionID, state.StateEvent{Action: "before"}); err != nil {
		t.Fatalf("seed event log: %v", err)
	}
	statePath := state.SessionStatePath(root, sessionID)
	logPath := state.SessionStateLogPath(root, sessionID)
	stateBefore, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatalf("read initial state: %v", err)
	}
	logBefore, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatalf("read initial event log: %v", err)
	}
	initialFeed, err := workerfeed.ReadSince(root, masterID, nil)
	if err != nil {
		t.Fatalf("read initial worker feed: %v", err)
	}
	if err := os.Mkdir(statePath+".tmp", 0o700); err != nil {
		t.Fatalf("make state write fail: %v", err)
	}
	r := newHookRunner(state.OpenStore(root), &tmuxEnvStub{})
	stderr := runHookWithStdin(r, "pi", "batch", sessionID, map[string]interface{}{
		"events": []interface{}{
			map[string]interface{}{"action": "agent_start", "payload": map[string]interface{}{}},
			map[string]interface{}{"action": "tool_execution_start", "payload": map[string]interface{}{"tool_name": "bash"}},
		},
	})
	if !strings.Contains(stderr, "write tmp state") {
		t.Fatalf("batch failure stderr = %q", stderr)
	}
	stateAfter, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatalf("read state after failed batch: %v", err)
	}
	logAfter, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatalf("read event log after failed batch: %v", err)
	}
	if !bytes.Equal(stateAfter, stateBefore) {
		t.Fatalf("state changed after failed batch:\nbefore %s\nafter  %s", stateBefore, stateAfter)
	}
	if bytes.Equal(logAfter, logBefore) {
		t.Fatal("complete batch records were removed after state write failure")
	}
	var actions []string
	for _, line := range bytes.Split(bytes.TrimSpace(logAfter), []byte("\n")) {
		var event state.StateEvent
		if err := json.Unmarshal(line, &event); err != nil {
			t.Fatalf("decode retained event: %v", err)
		}
		actions = append(actions, event.Action)
	}
	if !slices.Equal(actions, []string{"before", "agent_start", "tool_execution_start"}) {
		t.Fatalf("retained event order = %v", actions)
	}
	failedFeed, err := workerfeed.ReadSince(root, masterID, initialFeed.Cursors)
	if err != nil {
		t.Fatalf("read feed after state write failure: %v", err)
	}
	if len(failedFeed.Entries) != 2 || failedFeed.Entries[0].Kind != "status" || failedFeed.Entries[1].Kind != "action" {
		t.Fatalf("feed after failed state write = %#v, want status and action once", failedFeed.Entries)
	}
	duplicateFeed, err := workerfeed.ReadSince(root, masterID, failedFeed.Cursors)
	if err != nil {
		t.Fatalf("read feed again after failed state write: %v", err)
	}
	if len(duplicateFeed.Entries) != 0 {
		t.Fatalf("batch records repeated after cursor advance: %#v", duplicateFeed.Entries)
	}
	if err := os.Remove(statePath + ".tmp"); err != nil {
		t.Fatalf("remove state write blocker: %v", err)
	}
	if stderr := runHookWithStdin(r, "pi", "agent_settled", sessionID, map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": "Finished."}}); stderr != "" {
		t.Fatalf("follow-up hook stderr: %q", stderr)
	}
	laterFeed, err := workerfeed.ReadSince(root, masterID, failedFeed.Cursors)
	if err != nil {
		t.Fatalf("read feed after later append: %v", err)
	}
	if len(laterFeed.Entries) != 2 || laterFeed.Entries[0].Kind != "message" || laterFeed.Entries[1].Kind != "status" {
		t.Fatalf("later feed = %#v, want only final message and done status", laterFeed.Entries)
	}
}

func TestHookPiProgressFollowsTurnBoundaries(t *testing.T) {
	r, rec := newTestRunner(t)
	const sessionID = "qm-progress"
	hook := func(action string, payload map[string]interface{}) {
		t.Helper()
		if stderr := runHookWithStdin(r, "pi", action, sessionID, payload); stderr != "" {
			t.Fatalf("%s: %s", action, stderr)
		}
	}
	hook("agent_start", nil)
	hook("say", map[string]interface{}{
		"message": map[string]interface{}{"role": "assistant", "content": "I will review the change."},
		"recent":  []string{"visible text"},
	})
	before := rec.lastState.Panes["agent"]
	const label = "Reviewing the index changes"
	hook("progress", map[string]interface{}{"progress": label})
	after := rec.lastState.Panes["agent"]
	if after.PiProgress != label || after.Narration != before.Narration || !slices.Equal(after.Recent, before.Recent) ||
		after.LastKind != before.LastKind || after.LastChatAt != before.LastChatAt || after.Activity != before.Activity {
		t.Fatalf("progress altered the ordinary activity or feed: before %+v, after %+v", before, after)
	}
	event := rec.events[len(rec.events)-1]
	if event.Activity != "" || len(event.Fields) != 0 {
		t.Fatalf("progress was written into the event history: %+v", event)
	}

	steps := []struct {
		action  string
		payload map[string]interface{}
		want    string
	}{
		{"thinking", map[string]interface{}{
			"message": map[string]interface{}{"role": "assistant", "content": "**Private label**"},
		}, label},
		{"tool_execution_start", map[string]interface{}{"tool_name": "bash", "tool_call_id": "sample"}, label},
		{"tool_execution_end", map[string]interface{}{"tool_name": "bash", "tool_call_id": "sample"}, label},
		{"turn_end", nil, ""},
		{"progress", map[string]interface{}{"progress": "Checking the test run"}, "Checking the test run"},
		{"progress", map[string]interface{}{"progress": ""}, ""},
		{"progress", map[string]interface{}{"progress": label}, label},
		{"waiting_for_user", map[string]interface{}{"prompt": "Choose a target"}, ""},
		{"progress", map[string]interface{}{"progress": label}, ""},
		{"ui_prompt_end", map[string]interface{}{"busy": true}, ""},
		{"progress", map[string]interface{}{"progress": label}, label},
		{"agent_settled", nil, ""},
		{"progress", map[string]interface{}{"progress": label}, ""},
	}
	for _, step := range steps {
		hook(step.action, step.payload)
		pane := rec.lastState.Panes["agent"]
		if pane.PiProgress != step.want || pane.Narration != before.Narration || pane.Activity == "**Private label**" {
			t.Fatalf("after %s, want progress %q and original narration, got %+v", step.action, step.want, pane)
		}
	}
}

func TestHookPiProgressBatchKeepsSourceOrder(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "batch", "qm-progress", map[string]interface{}{
		"events": []map[string]interface{}{
			{"action": "agent_start"},
			{"action": "progress", "payload": map[string]interface{}{"progress": "First heading"}},
			{"action": "turn_end"},
			{"action": "progress", "payload": map[string]interface{}{"progress": "Second heading"}},
			{"action": "tool_execution_start", "payload": map[string]interface{}{"tool_name": "read"}},
		},
	})
	pane := rec.lastState.Panes["agent"]
	if pane.PiProgress != "Second heading" || pane.LastKind != "tool_execution_start" {
		t.Fatalf("batch did not preserve progress and tool order: %+v", pane)
	}
}

func TestHookPiAgentEndDoesNotUseActivityFallbackForChat(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "tool_execution_start", "qm-chat", map[string]interface{}{
		"tool": map[string]interface{}{"name": "bash", "summary": "bash: echo done"},
	})
	previousActivity := rec.lastState.Panes["agent"].Activity
	runHookWithStdin(r, "pi", "agent_settled", "qm-chat", map[string]interface{}{
		"prompt":  "You are a smoke-test worker",
		"snippet": "You: You are a smoke-test worker",
		"recent":  []string{"You are a smoke-test worker"},
	})
	final := rec.events[len(rec.events)-1]
	if got := chatTextFor(final, "message"); got != "" {
		t.Fatalf("empty turn message = %q, want no message", got)
	}
	if !slices.Contains(chatKinds(final), "status") || chatTextFor(final, "status") != "done" {
		t.Fatalf("empty turn entries = %#v, want only done status", chatEntries(final))
	}
	if got := rec.lastState.Panes["agent"].State; got != "done" {
		t.Fatalf("empty turn state = %q, want done", got)
	}
	if got := rec.lastState.Panes["agent"].Activity; got != previousActivity {
		t.Fatalf("empty turn activity = %q, want previous %q", got, previousActivity)
	}
}

func TestHookPiAgentEndReplaysAuthErrorTurnWithoutPromptEcho(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "agent_start", "qm-chat", nil)
	working := rec.events[len(rec.events)-1]
	if got := chatTextFor(working, "status"); got != "working" {
		t.Fatalf("agent start status = %q, want working", got)
	}
	prompt := "You are a smoke-test worker"
	errorMessage := "Your authentication token has expired. Please try refreshing it."
	runHookWithStdin(r, "pi", "agent_settled", "qm-chat", map[string]interface{}{
		"prompt":       prompt,
		"snippet":      "You: " + prompt,
		"recent":       []string{prompt},
		"stopReason":   "error",
		"errorMessage": errorMessage,
	})
	final := rec.events[len(rec.events)-1]
	if got := rec.lastState.Panes["agent"].State; got != "blocked" {
		t.Fatalf("error turn state = %q, want blocked", got)
	}
	if got := chatTextFor(final, "status"); got != "blocked" {
		t.Fatalf("error turn status = %q, want blocked", got)
	}
	want := "Error: " + errorMessage
	if got := chatTextFor(final, "message"); got != want {
		t.Fatalf("error turn message = %q, want %q", got, want)
	}
	if strings.Contains(chatTextFor(final, "message"), prompt) {
		t.Fatalf("error turn echoed prompt in chat entry: %#v", chatEntries(final))
	}
	if got := rec.lastState.Panes["agent"].Activity; !strings.HasPrefix(got, "Error: Your authentication token has expired.") || len([]rune(got)) > 180 {
		t.Fatalf("error turn activity = %q, want a capped Error line", got)
	}
}

func TestHookPiAgentEndErrorKeepsLastMessage(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "say", "qm-chat", map[string]interface{}{
		"message": map[string]interface{}{"role": "assistant", "content": "Running the suite."},
	})
	before := rec.lastState.Panes["agent"]
	runHookWithStdin(r, "pi", "agent_settled", "qm-chat", map[string]interface{}{"stopReason": "error", "errorMessage": "Token expired."})
	after := rec.lastState.Panes["agent"]
	if before.LastMessage != "Running the suite." || after.LastMessage != before.LastMessage || !after.LastMessageAt.Equal(before.LastMessageAt) {
		t.Fatalf("last message before %q at %v, after %q at %v: an error is not the agent's text", before.LastMessage, before.LastMessageAt, after.LastMessage, after.LastMessageAt)
	}
}

func TestHookPiLastMessageIsFinalOnlyAtTurnEnd(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "say", "qm-chat", map[string]interface{}{
		"message": map[string]interface{}{"role": "assistant", "content": "Running the suite."},
	})
	if pane := rec.lastState.Panes["agent"]; pane.LastMessage != "Running the suite." || pane.LastMessageFinal {
		t.Fatalf("mid-turn message %q final = %v, want a message that is not final", pane.LastMessage, pane.LastMessageFinal)
	}
	runHookWithStdin(r, "pi", "agent_settled", "qm-chat", map[string]interface{}{"stopReason": "error", "errorMessage": "Token expired."})
	if pane := rec.lastState.Panes["agent"]; pane.LastMessageFinal {
		t.Fatal("an error turn end marked the mid-turn message final")
	}
	runHookWithStdin(r, "pi", "agent_settled", "qm-chat", map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": "All done."}})
	if pane := rec.lastState.Panes["agent"]; pane.LastMessage != "All done." || !pane.LastMessageFinal {
		t.Fatalf("turn-end reply %q final = %v, want final", pane.LastMessage, pane.LastMessageFinal)
	}
}

func TestHookPiAgentEndAbortDoesNotReportError(t *testing.T) {
	r, rec := newTestRunner(t)
	runHookWithStdin(r, "pi", "tool_execution_start", "qm-chat", map[string]interface{}{
		"tool": map[string]interface{}{"name": "bash", "summary": "bash: echo done"},
	})
	previousActivity := rec.lastState.Panes["agent"].Activity
	runHookWithStdin(r, "pi", "agent_start", "qm-chat", nil)
	runHookWithStdin(r, "pi", "agent_settled", "qm-chat", map[string]interface{}{
		"prompt":       "You are a smoke-test worker",
		"message":      map[string]interface{}{"role": "assistant", "content": "Partial output before cancellation"},
		"snippet":      "You: You are a smoke-test worker",
		"recent":       []string{"You are a smoke-test worker"},
		"stopReason":   "aborted",
		"errorMessage": "Request aborted",
	})

	final := rec.events[len(rec.events)-1]
	if got := rec.lastState.Panes["agent"].State; got != "done" || chatTextFor(final, "status") != "done" {
		t.Fatalf("aborted turn state/status = %q/%q, want done/done", got, chatTextFor(final, "status"))
	}
	if got := chatTextFor(final, "message"); got != "" {
		t.Fatalf("aborted turn message = %q, want no message", got)
	}
	if got := rec.lastState.Panes["agent"].Activity; got != previousActivity {
		t.Fatalf("aborted turn activity = %q, want previous %q", got, previousActivity)
	}
}

func TestHookPiOccurredAtOutsideWindowFallsBackToHookTime(t *testing.T) {
	r, rec := newTestRunner(t)
	now := r.Now()
	for _, tc := range []struct {
		name string
		at   time.Time
	}{
		{name: "far past", at: now.Add(-6 * time.Minute)},
		{name: "far future", at: now.Add(6 * time.Minute)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			runHookWithStdin(r, "pi", "say", "qm-chat", map[string]interface{}{
				"message":        map[string]interface{}{"role": "assistant", "content": "Reply"},
				"occurred_at_ms": tc.at.UnixMilli(),
			})
			entries := chatEntries(rec.events[len(rec.events)-1])
			var sayEntry map[string]interface{}
			for _, entry := range entries {
				if entry["chat_kind"] == "say" {
					sayEntry = entry
					break
				}
			}
			if sayEntry == nil {
				t.Fatalf("say entries = %#v, want a say", entries)
			}
			if got, ok := sayEntry["chat_timestamp"].(time.Time); ok && !got.Equal(now) {
				t.Fatalf("chat timestamp = %s, want hook time %s", got, now)
			}
		})
	}
}

func TestHookPiAgentEndErrorCanBeInferredFromEitherField(t *testing.T) {
	for _, payload := range []map[string]interface{}{
		{"errorMessage": "provider failed"},
		{"stopReason": "error"},
	} {
		r, rec := newTestRunner(t)
		runHookWithStdin(r, "pi", "agent_start", "qm-chat", nil)
		runHookWithStdin(r, "pi", "agent_settled", "qm-chat", payload)
		final := rec.events[len(rec.events)-1]
		if got := rec.lastState.Panes["agent"].State; got != "blocked" || chatTextFor(final, "status") != "blocked" {
			t.Fatalf("error payload %#v state/status = %q/%q, want blocked/blocked", payload, got, chatTextFor(final, "status"))
		}
		if got := chatTextFor(final, "message"); !strings.HasPrefix(got, "Error: ") {
			t.Fatalf("error payload %#v message = %q, want Error prefix", payload, got)
		}
	}
}

func TestHookPiThinkingIsRedactedOnThePlateAndFeed(t *testing.T) {
	t.Setenv("QUESTMASTER_TMUX_SERVER", "dev_previous")
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	t.Setenv("QUESTMASTER_SESSION", "qm-pi-thinker")
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new state store: %v", err)
	}
	createFeedManifests(t, store, "qm-pi-thinker")
	chatAt := time.Date(2026, 12, 2, 9, 0, 0, 0, time.UTC)
	if err := state.UpdateAndLogAt(root, "qm-pi-thinker", &state.StateEvent{Ts: chatAt, Action: "seed"}, func(ss *state.SessionState) bool {
		ss.Panes["agent"] = state.PaneState{Role: "agent", Agent: "pi", State: "working", Activity: "bash: go test", LastChatAt: chatAt, Narration: "Running tests."}
		return true
	}); err != nil {
		t.Fatalf("seed worker state: %v", err)
	}
	before, err := state.LoadSessionStateAt(root, "qm-pi-thinker")
	if err != nil {
		t.Fatal(err)
	}

	thought := "I should read the token. API_KEY=sk-secret-value is set.\n\nThen run the tests."
	input, err := json.Marshal(map[string]interface{}{"events": []interface{}{
		map[string]interface{}{"action": "thinking", "payload": map[string]interface{}{
			"session_id": "qm-pi-thinker", "message": map[string]interface{}{"role": "assistant", "content": thought},
		}},
		map[string]interface{}{"action": "thinking", "payload": map[string]interface{}{
			"session_id": "qm-pi-thinker", "message": map[string]interface{}{"role": "assistant", "content": "   "},
		}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	var stderr bytes.Buffer
	if err := executeWithArgs([]string{"hook", "pi", "batch"}, bytes.NewReader(input), &bytes.Buffer{}, &stderr, func() *cobra.Command { return NewRootCmd() }); err != nil {
		t.Fatalf("execute hook: %v", err)
	}
	if stderr.Len() != 0 {
		t.Fatalf("hook stderr: %q", stderr.String())
	}

	after, err := state.LoadSessionStateAt(root, "qm-pi-thinker")
	if err != nil {
		t.Fatal(err)
	}
	pane := after.Panes["agent"]
	if !pane.LastChatAt.After(before.Panes["agent"].LastChatAt) || !strings.Contains(pane.Narration, "Then run the tests.") || strings.Contains(pane.Narration, "sk-secret-value") {
		t.Fatalf("thinking did not reach the plate, redacted:\nbefore %+v\nafter  %+v", before.Panes["agent"], pane)
	}

	app, err := workerfeed.ReadSince(root, "qm-master", nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, entry := range app.Entries {
		if entry.Kind == workerfeed.KindThinking {
			t.Fatalf("thinking reached the app feed: %#v", entry)
		}
	}
	history, err := workerfeed.ReadHistory(root, "qm-master", "qm-pi-thinker", "", 10)
	if err != nil {
		t.Fatal(err)
	}
	var thinking []workerfeed.Entry
	for _, entry := range history.Entries {
		if entry.Kind == workerfeed.KindThinking {
			thinking = append(thinking, entry)
		}
	}
	if len(thinking) != 1 {
		t.Fatalf("thinking entries = %#v, want the one non-empty block", history.Entries)
	}
	if strings.Contains(thinking[0].Text, "sk-secret-value") || !strings.Contains(thinking[0].Text, "Then run the tests.") {
		t.Fatalf("thinking text = %q, want the block with the credential redacted", thinking[0].Text)
	}
}
