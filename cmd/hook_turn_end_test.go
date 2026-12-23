package cmd

import (
	"encoding/json"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

type hookPayload = map[string]interface{}

// tickingRunner is newTestRunner with a clock that moves a second an event.
func tickingRunner(t *testing.T) (*HookRunner, *recordedHookCalls, func(agent, action string, payload hookPayload) state.PaneState) {
	t.Helper()
	r, rec := newTestRunner(t)
	now := time.Date(2026, 12, 23, 9, 0, 0, 0, time.UTC)
	r.Now = func() time.Time { return now }
	return r, rec, func(agent, action string, payload hookPayload) state.PaneState {
		t.Helper()
		now = now.Add(time.Second)
		if stderr := runHookWithStdin(r, agent, action, "qm-turn", payload); stderr != "" {
			t.Fatalf("%s %s: %s", agent, action, stderr)
		}
		return rec.lastState.Panes["agent"]
	}
}

// turnKey is the payload field that names the turn.
var turnKey = map[string]string{"claude": "prompt_id", "codex": "turn_id"}

func TestHookInterruptEndsTheTurn(t *testing.T) {
	for agentName, turn := range turnKey {
		for _, during := range []string{"thinking", "tool"} {
			t.Run(agentName+" "+during, func(t *testing.T) {
				_, rec, hook := tickingRunner(t)
				hook(agentName, "working", hookPayload{turn: "turn-1", "prompt": "first"})
				before := hook(agentName, "done", hookPayload{turn: "turn-1", "last_assistant_message": "The first answer."})
				hook(agentName, "working", hookPayload{turn: "turn-2", "prompt": "second"})
				if during == "tool" {
					pane := hook(agentName, "tool_start", hookPayload{turn: "turn-2", "tool_name": "Bash", "tool_use_id": "tool-1", "tool_input": hookPayload{"command": "sleep 45"}})
					if pane.Tool != "Bash" || len(pane.RunningTools) != 1 {
						t.Fatalf("pane during the tool = %+v", pane)
					}
				}
				rec.transcriptTail = []byte(`{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"The first answer."}]}}`)

				pane := hook(agentName, "interrupted", hookPayload{turn: "turn-2", "source": "user", "reason": "stop"})
				if pane.State != "idle" || pane.Tool != "" || len(pane.RunningTools) != 0 || !pane.WorkingSince.IsZero() {
					t.Errorf("pane after the interrupt = %q tool %q running %v since %v, want idle with no tool", pane.State, pane.Tool, pane.RunningTools, pane.WorkingSince)
				}
				if pane.Activity != interruptedActivity || pane.LastKind != "Interrupt" {
					t.Errorf("activity/kind = %q/%q", pane.Activity, pane.LastKind)
				}
				if got := chatEntries(rec.events[len(rec.events)-1]); len(got) != 0 {
					t.Errorf("the interrupt recorded %v, want no reply", got)
				}
				if pane.LastMessage != before.LastMessage || !pane.LastMessageAt.Equal(before.LastMessageAt) {
					t.Errorf("last message moved to %q at %v", pane.LastMessage, pane.LastMessageAt)
				}

				pane = hook(agentName, "working", hookPayload{turn: "turn-3", "prompt": "third"})
				if pane.State != "working" || chatTextFor(rec.events[len(rec.events)-1], "status") != "working" {
					t.Errorf("the next turn = %q, entries %v, want a working status", pane.State, chatEntries(rec.events[len(rec.events)-1]))
				}
			})
		}
	}
}

func TestHookLateTurnEndLeavesTheNewerTurn(t *testing.T) {
	for _, tc := range []struct{ agent, action string }{
		{"claude", "interrupted"}, {"claude", "failed"}, {"codex", "interrupted"},
	} {
		t.Run(tc.agent+" "+tc.action, func(t *testing.T) {
			_, rec, hook := tickingRunner(t)
			turn := turnKey[tc.agent]
			hook(tc.agent, "working", hookPayload{turn: "turn-1", "prompt": "first"})
			hook(tc.agent, "working", hookPayload{turn: "turn-2", "prompt": "second"})
			hook(tc.agent, "tool_start", hookPayload{turn: "turn-2", "tool_name": "Bash", "tool_use_id": "tool-1"})

			pane := hook(tc.agent, tc.action, hookPayload{turn: "turn-1"})
			if pane.State != "working" || len(pane.RunningTools) != 1 {
				t.Fatalf("a late event for turn-1 moved the pane to %q with tools %v", pane.State, pane.RunningTools)
			}
			if ev := rec.events[len(rec.events)-1]; ev.Fields["overtaken"] != true {
				t.Errorf("event fields = %v, want it marked overtaken", ev.Fields)
			}
			if pane = hook(tc.agent, tc.action, hookPayload{turn: "turn-2"}); pane.State == "working" {
				t.Error("the current turn's own event did not end it")
			}
		})
	}
}

// A hook that reads its clock before a newer turn's and reaches the lock after it.
func TestHookInterruptOvertakenByANewerPromptIsDropped(t *testing.T) {
	r, rec, hook := tickingRunner(t)
	hook("claude", "working", hookPayload{"prompt": "first"})
	pane := hook("claude", "working", hookPayload{"prompt": "second"})
	r.Now = func() time.Time { return pane.LastEvent.Add(-100 * time.Millisecond) }
	runHookWithStdin(r, "claude", "interrupted", "qm-turn", hookPayload{})
	if got := rec.lastState.Panes["agent"].State; got != "working" {
		t.Fatalf("state = %q, want the newer turn's working", got)
	}
}

// A message queued behind the interrupted turn starts one with no prompt hook of its
// own, so its ID is new to the pane when the user stops that one too.
func TestHookInterruptOfATurnWithNoPromptHook(t *testing.T) {
	_, _, hook := tickingRunner(t)
	hook("claude", "working", hookPayload{"prompt_id": "turn-1"})
	hook("claude", "working", hookPayload{"prompt_id": "turn-1", "prompt": "sent while it worked"})
	hook("claude", "interrupted", hookPayload{"prompt_id": "turn-1"})
	if pane := hook("claude", "tool_start", hookPayload{"prompt_id": "turn-2", "tool_name": "Bash", "tool_use_id": "t"}); pane.State != "working" {
		t.Fatalf("state = %q, want working", pane.State)
	}
	if pane := hook("claude", "interrupted", hookPayload{"prompt_id": "turn-2"}); pane.State != "idle" {
		t.Fatalf("state = %q, want idle", pane.State)
	}
}

func TestHookInterruptAnswersABlockedRow(t *testing.T) {
	_, _, hook := tickingRunner(t)
	hook("claude", "working", hookPayload{"prompt_id": "turn-1"})
	pane := hook("claude", "blocked", hookPayload{"message": "Claude needs your permission", "notification_type": "permission_prompt"})
	if pane.State != "blocked" || pane.BlockedSince.IsZero() {
		t.Fatalf("pane = %+v, want blocked", pane)
	}
	pane = hook("claude", "interrupted", hookPayload{"prompt_id": "turn-1", "reason": "permission_denied"})
	if pane.State != "idle" || pane.HasBlockedEpisode() || !pane.BlockedSince.IsZero() {
		t.Fatalf("pane = %q blocked since %v, want idle", pane.State, pane.BlockedSince)
	}
}

func TestHookInterruptKeepsOnlySubagentsThatRunOn(t *testing.T) {
	_, rec, hook := tickingRunner(t)
	start := func(id string) {
		hook("claude", "tool_start", hookPayload{"prompt_id": "turn-1", "tool_name": "Agent", "tool_use_id": "call-" + id})
		hook("claude", "subagent_start", hookPayload{"prompt_id": "turn-1", "agent_id": id, "agent_type": "Explore"})
	}
	hook("claude", "working", hookPayload{"prompt_id": "turn-1"})
	start("background")
	hook("claude", "tool_end", hookPayload{"prompt_id": "turn-1", "tool_name": "Agent", "tool_use_id": "call-background",
		"tool_response": hookPayload{"isAsync": true, "status": "async_launched", "agentId": "background"}})
	start("foreground") // its call is still open when the user presses Esc

	pane := hook("claude", "interrupted", hookPayload{"prompt_id": "turn-1"})
	if _, kept := pane.ActiveSubagents["background"]; !kept || len(pane.ActiveSubagents) != 1 {
		t.Errorf("sub-agents = %v, want only the background one", pane.ActiveSubagents)
	}
	if got := chatTextFor(rec.events[len(rec.events)-1], "dismiss"); got != "Explore" {
		t.Errorf("dismiss entry = %q", got)
	}
	if !pane.WorkRunning() {
		t.Error("the background sub-agent is not reported as running")
	}
	pane = hook("claude", "subagent_stop", hookPayload{"agent_id": "background", "agent_type": "Explore",
		"background_tasks": []hookPayload{{"id": "background", "type": "subagent"}}})
	if pane.State != "idle" || pane.WorkRunning() {
		t.Errorf("after it stopped: %q, sub-agents %v, tasks %v", pane.State, pane.ActiveSubagents, pane.BackgroundTasks)
	}
}

// With no agent call open there is nothing to tell apart: an older Claude may not say
// which sub-agent went to the background.
func TestHookInterruptWithNoOpenAgentCallKeepsSubagents(t *testing.T) {
	_, _, hook := tickingRunner(t)
	hook("claude", "working", hookPayload{"prompt_id": "turn-1"})
	hook("claude", "subagent_start", hookPayload{"agent_id": "a", "agent_type": "Explore"})
	hook("claude", "tool_start", hookPayload{"tool_name": "Bash", "tool_use_id": "t"})
	if pane := hook("claude", "interrupted", hookPayload{"prompt_id": "turn-1"}); len(pane.ActiveSubagents) != 1 {
		t.Fatalf("sub-agents = %v, want the running one", pane.ActiveSubagents)
	}
}

func TestHookStopFailureBlocksTheRowWithTheError(t *testing.T) {
	for _, tc := range []struct {
		name    string
		payload hookPayload
		want    string
	}{
		{"shown text", hookPayload{"error": "rate_limit", "error_details": "429", "last_assistant_message": "API Error: Rate limit reached"}, "API Error: Rate limit reached"},
		{"details", hookPayload{"error": "rate_limit", "error_details": "429 Too Many Requests"}, "429 Too Many Requests"},
		{"type only", hookPayload{"error": "server_error"}, "server_error"},
		{"nothing", hookPayload{}, "Claude reported an error"},
		{"credentials", hookPayload{"last_assistant_message": `Invalid "api_key": "sk-example-secret"`}, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			_, rec, hook := tickingRunner(t)
			hook("claude", "working", hookPayload{"prompt_id": "turn-1"})
			before := hook("claude", "done", hookPayload{"prompt_id": "turn-1", "last_assistant_message": "An answer."})
			hook("claude", "working", hookPayload{"prompt_id": "turn-2"})
			hook("claude", "tool_start", hookPayload{"prompt_id": "turn-2", "tool_name": "Bash", "tool_use_id": "t"})
			tc.payload["prompt_id"] = "turn-2"

			pane := hook("claude", "failed", tc.payload)
			entry := chatTextFor(rec.events[len(rec.events)-1], "message")
			if tc.want != "" && (pane.Activity != "Error: "+tc.want || entry != "Error: "+tc.want) {
				t.Errorf("activity %q, entry %q, want Error: %s", pane.Activity, entry, tc.want)
			}
			if strings.Contains(pane.Activity+entry, "sk-example-secret") {
				t.Errorf("a credential was recorded: %q, %q", pane.Activity, entry)
			}
			if pane.State != "blocked" || !pane.HasBlockedEpisode() || pane.BlockedSince.IsZero() || pane.BlockedAlerted {
				t.Errorf("pane = %q since %v, want a blocked episode to alert", pane.State, pane.BlockedSince)
			}
			if pane.Tool != "" || len(pane.RunningTools) != 0 {
				t.Errorf("tool = %q, running %v", pane.Tool, pane.RunningTools)
			}
			if pane.LastMessage != before.LastMessage {
				t.Errorf("last message = %q, want the agent's own", pane.LastMessage)
			}
			// The idle notice a minute later says nothing about the error.
			if pane = hook("claude", "blocked", hookPayload{"message": "Claude is waiting for your input", "notification_type": "idle_prompt"}); pane.State != "blocked" {
				t.Errorf("state after the idle notice = %q", pane.State)
			}
		})
	}
}

// A headless worker's failure reaches both the hook and the launcher: only the
// launcher's record stays.
func TestHookStopFailureIsLeftToTheHeadlessLauncher(t *testing.T) {
	const id = "qm-1700000031"
	store := newFailureStore(t, id)
	if err := state.InitStartingState(id, map[string]string{"agent": "claude"}); err != nil {
		t.Fatal(err)
	}
	stop := func() {
		r := newHookRunner(store, nil)
		if stderr := runHookWithStdin(r, "claude", "failed", id, hookPayload{"error": "rate_limit", "last_assistant_message": "Usage limit reached"}); stderr != "" {
			t.Fatal(stderr)
		}
	}
	stop()
	if pane := loadAgentPane(t, store, id); pane.State != "starting" {
		t.Fatalf("the hook moved a headless row to %q", pane.State)
	}
	if err := recordWorkerFailure(store, id, "claude", "Usage limit reached", false, time.Now()); err != nil {
		t.Fatal(err)
	}
	stop()
	if got := feedTexts(t, store, id); !slices.Equal(got, []string{"message: Error: Usage limit reached"}) {
		t.Fatalf("feed = %q, want the error once", got)
	}

	// The same worker as a TUI has no launcher to say so.
	if err := store.Update(id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
		t.Fatal(err)
	}
	stop()
	if got := feedTexts(t, store, id); len(got) < 2 {
		t.Fatalf("feed = %q, want the TUI's error too", got)
	}
}

func TestHookInterruptDuringAJumpLeavesTheRow(t *testing.T) {
	const id = "qm-1700000032"
	store := newFailureStore(t, id)
	if err := state.InitStartingState(id, map[string]string{"agent": "claude"}); err != nil {
		t.Fatal(err)
	}
	if err := state.MarkTUISwitching(store, id, time.Now()); err != nil {
		t.Fatal(err)
	}
	runHookWithStdin(newHookRunner(store, nil), "claude", "interrupted", id, hookPayload{})
	if pane := loadAgentPane(t, store, id); pane.State != "starting" {
		t.Fatalf("state = %q, want the launcher's own", pane.State)
	}
}

func TestHookStopRecordsBackgroundWorkBesideDone(t *testing.T) {
	_, _, hook := tickingRunner(t)
	shell := []hookPayload{{"id": "shell-1", "type": "shell", "status": "running", "command": "sleep 40"}}
	cron := []hookPayload{{"id": "cron-1", "schedule": "0 9 * * 1-5", "recurring": true}}
	none := []hookPayload{}
	stop := func(fields hookPayload) state.PaneState {
		fields["prompt_id"], fields["last_assistant_message"] = "turn-1", "ok"
		return hook("claude", "done", fields)
	}

	hook("claude", "working", hookPayload{"prompt_id": "turn-1"})
	pane := stop(hookPayload{"background_tasks": shell, "session_crons": none})
	if pane.State != "done" || !pane.WorkRunning() || !slices.Equal(pane.BackgroundTasks, []string{"shell-1"}) {
		t.Fatalf("pane = %q tasks %v, want done with the shell", pane.State, pane.BackgroundTasks)
	}
	// A payload with no list says nothing.
	if pane = stop(hookPayload{}); !pane.WorkRunning() {
		t.Error("a Stop with no list cleared the shell")
	}
	// A cron is recorded apart: a recurring one never ends.
	pane = stop(hookPayload{"background_tasks": none, "session_crons": cron})
	if pane.WorkRunning() || !slices.Equal(pane.SessionCrons, []string{"cron-1"}) {
		t.Errorf("tasks %v crons %v, want only the cron", pane.BackgroundTasks, pane.SessionCrons)
	}
	pane = stop(hookPayload{"background_tasks": none, "session_crons": none})
	if pane.WorkRunning() || len(pane.SessionCrons) != 0 {
		t.Errorf("tasks %v crons %v, want none", pane.BackgroundTasks, pane.SessionCrons)
	}
}

func TestHookBackgroundWorkIsClearedOnlyByANewProcess(t *testing.T) {
	for _, tc := range []struct {
		action, source string
		want           bool
	}{
		{"starting", "startup", false}, {"starting", "compact", true}, {"stopped", "", false}, {"working", "", true},
	} {
		t.Run(tc.action+" "+tc.source, func(t *testing.T) {
			_, _, hook := tickingRunner(t)
			hook("claude", "done", hookPayload{"background_tasks": []hookPayload{{"id": "s"}}, "session_crons": []hookPayload{{"id": "c"}}})
			pane := hook("claude", tc.action, hookPayload{"source": tc.source})
			if pane.WorkRunning() != tc.want || (len(pane.SessionCrons) > 0) != tc.want {
				t.Errorf("tasks %v crons %v, want kept = %v", pane.BackgroundTasks, pane.SessionCrons, tc.want)
			}
		})
	}
}

// An interrupted turn has no Stop to list what it left running, so the calls that put
// work in the background are recorded as they return.
func TestHookInterruptedTurnKeepsWhatItPutInTheBackground(t *testing.T) {
	for _, tc := range []struct {
		tool     string
		response interface{}
		running  bool
		crons    int
	}{
		{"Bash", hookPayload{"stdout": "", "backgroundTaskId": "shell-1"}, true, 0},
		{"Bash", hookPayload{"stdout": "hi"}, false, 0},
		{"Bash", "plain text", false, 0},
		{"Monitor", hookPayload{"taskId": "monitor-1", "persistent": false}, true, 0},
		{"CronCreate", hookPayload{"id": "cron-1", "recurring": false}, false, 1},
		{"TaskCreate", hookPayload{"id": "todo-1", "taskId": "todo-1"}, false, 0},
	} {
		response, _ := json.Marshal(tc.response)
		t.Run(tc.tool+" "+string(response), func(t *testing.T) {
			_, _, hook := tickingRunner(t)
			hook("claude", "working", hookPayload{"prompt_id": "turn-1"})
			hook("claude", "tool_start", hookPayload{"prompt_id": "turn-1", "tool_name": tc.tool, "tool_use_id": "t"})
			hook("claude", "tool_end", hookPayload{"prompt_id": "turn-1", "tool_name": tc.tool, "tool_use_id": "t", "tool_response": tc.response})
			pane := hook("claude", "interrupted", hookPayload{"prompt_id": "turn-1"})
			if pane.State != "idle" || pane.WorkRunning() != tc.running || len(pane.SessionCrons) != tc.crons {
				t.Errorf("pane = %q tasks %v crons %v", pane.State, pane.BackgroundTasks, pane.SessionCrons)
			}
		})
	}
}

func TestHookNotificationType(t *testing.T) {
	const permission, idle = "Claude needs your permission", "Claude is waiting for your input"
	for _, tc := range []struct{ kind, message, want string }{
		{"permission_prompt", permission, "blocked"},
		{"permission_prompt", idle, "blocked"}, // the type decides, not the text
		{"elicitation_dialog", permission, "blocked"},
		{"elicitation_url_dialog", permission, "blocked"},
		{"agent_needs_input", permission, "blocked"},
		{"idle_prompt", "Anything", "done"},
		{"auth_success", "Signed in", "done"},
		{"elicitation_complete", "Complete", "done"},
		{"elicitation_response", "Sent", "done"},
		{"agent_completed", "Agent finished", "done"},
		{"quota_auto_resume_fired", "Resumed", "done"},
		{"", idle, "done"},
		{"", permission, "blocked"},
		{"a_type_of_the_future", idle, "blocked"},
	} {
		t.Run(tc.kind+" "+tc.message, func(t *testing.T) {
			_, _, hook := tickingRunner(t)
			hook("claude", "done", hookPayload{"last_assistant_message": "ok"})
			payload := hookPayload{"message": tc.message}
			if tc.kind != "" {
				payload["notification_type"] = tc.kind
			}
			if pane := hook("claude", "blocked", payload); pane.State != tc.want || tc.want == "done" && pane.Activity != "ok" {
				t.Errorf("state = %q activity %q, want %q", pane.State, pane.Activity, tc.want)
			}
		})
	}
}
