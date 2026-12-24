package cmd

import (
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// compactHarness is how one harness spells the events a compaction test needs.
type compactHarness struct {
	name string
	// begin brings the pane to "working"; each step is an action and its payload.
	begin []compactStep
	// start is the pre-compaction hook for a trigger.
	start func(trigger string) compactStep
	// wantTrigger maps each trigger the harness sends to what the row records.
	triggers map[string]string
	// done and failed are the completion hooks; failed is empty for a harness without one.
	done, failed compactStep
	// activity is a tool start, the "next other event" that ends a compaction nobody reported on.
	activity compactStep
}

type compactStep struct {
	action  string
	payload map[string]interface{}
}

var compactHarnesses = []compactHarness{
	{
		name: "claude",
		begin: []compactStep{
			{"starting", map[string]interface{}{"source": "startup", "session_id": "ctx"}},
			{"working", map[string]interface{}{"session_id": "ctx"}},
		},
		start: func(trigger string) compactStep {
			return compactStep{"compacting", map[string]interface{}{"session_id": "ctx", "trigger": trigger}}
		},
		triggers: map[string]string{"manual": "manual", "auto": "auto"},
		done:     compactStep{"compacted", map[string]interface{}{"session_id": "ctx", "trigger": "auto"}},
		activity: compactStep{"tool_start", map[string]interface{}{"session_id": "ctx", "tool_name": "Bash", "tool_input": map[string]interface{}{"command": "ls"}}},
	},
	{
		name: "codex",
		begin: []compactStep{
			{"starting", map[string]interface{}{"source": "startup", "session_id": "ctx"}},
			{"working", map[string]interface{}{"session_id": "ctx"}},
		},
		start: func(trigger string) compactStep {
			return compactStep{"compacting", map[string]interface{}{"session_id": "ctx", "turn_id": "turn-1", "trigger": trigger}}
		},
		triggers: map[string]string{"manual": "manual", "auto": "auto"},
		done:     compactStep{"compacted", map[string]interface{}{"session_id": "ctx", "turn_id": "turn-1", "trigger": "auto"}},
		activity: compactStep{"tool_start", map[string]interface{}{"session_id": "ctx", "tool_name": "Bash", "tool_input": map[string]interface{}{"command": "ls"}}},
	},
	{
		name: "pi",
		begin: []compactStep{
			{"session_start", map[string]interface{}{"pi_session_id": "ctx"}},
			{"agent_start", map[string]interface{}{"pi_session_id": "ctx"}},
		},
		start: func(trigger string) compactStep {
			return compactStep{"compacting", map[string]interface{}{"pi_session_id": "ctx", "compaction_reason": trigger}}
		},
		triggers: map[string]string{"manual": "manual", "threshold": "auto", "overflow": "auto"},
		done:     compactStep{"compacted", map[string]interface{}{"pi_session_id": "ctx", "compaction_reason": "threshold"}},
		failed:   compactStep{"compact_failed", map[string]interface{}{"pi_session_id": "ctx", "compaction_reason": "threshold"}},
		activity: compactStep{"tool_execution_start", map[string]interface{}{"pi_session_id": "ctx", "tool_name": "bash"}},
	},
}

// compactRun drives one harness's hooks against an in-memory runner with a clock the test moves.
type compactRun struct {
	t      *testing.T
	h      compactHarness
	r      *HookRunner
	rec    *recordedHookCalls
	now    time.Time
	events int // rec.events already inspected
}

func newCompactRun(t *testing.T, h compactHarness) *compactRun {
	t.Helper()
	r, rec := newTestRunner(t)
	run := &compactRun{t: t, h: h, r: r, rec: rec, now: time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC)}
	r.Now = func() time.Time { return run.now }
	for _, step := range h.begin {
		run.fire(step, time.Second)
	}
	return run
}

func (c *compactRun) fire(step compactStep, after time.Duration) {
	c.t.Helper()
	c.now = c.now.Add(after)
	if stderr := runHookWithStdin(c.r, c.h.name, step.action, "qm-compact", step.payload); stderr != "" {
		c.t.Fatalf("%s %s: %s", c.h.name, step.action, stderr)
	}
}

func (c *compactRun) pane() state.PaneState {
	c.t.Helper()
	return c.rec.lastState.Panes["agent"]
}

// compactEntries are the compact feed entries recorded since the last call.
func (c *compactRun) compactEntries() []map[string]interface{} {
	var out []map[string]interface{}
	for _, ev := range c.rec.events[c.events:] {
		for _, entry := range chatEntries(ev) {
			if entry["chat_kind"] == workerfeed.KindCompact {
				out = append(out, entry)
			}
		}
	}
	c.events = len(c.rec.events)
	return out
}

func wantCompactEntry(t *testing.T, entry map[string]interface{}, text, trigger string, durationMS int64) {
	t.Helper()
	got, _ := entry["chat_duration_ms"].(int64)
	if entry["chat_kind"] != workerfeed.KindCompact || entry["chat_text"] != text || entry["chat_reason"] != trigger || got != durationMS {
		t.Fatalf("compact entry = %v, want text %q reason %q duration %d", entry, text, trigger, durationMS)
	}
}

func TestCompactionStartSetsTheOverlayOnly(t *testing.T) {
	for _, h := range compactHarnesses {
		for sent, want := range h.triggers {
			t.Run(h.name+"/"+sent, func(t *testing.T) {
				run := newCompactRun(t, h)
				before := run.pane()
				run.compactEntries()
				run.fire(h.start(sent), 5*time.Second)
				pane := run.pane()
				if !pane.CompactingSince.Equal(run.now) || pane.CompactingTrigger != want {
					t.Fatalf("overlay = %v %q, want %v %q", pane.CompactingSince, pane.CompactingTrigger, run.now, want)
				}
				// State, plate text and last event are exactly what they were.
				pane.CompactingSince, pane.CompactingTrigger, pane.LastChatAt = time.Time{}, "", before.LastChatAt
				if pane.State != "working" || pane.State != before.State || pane.Activity != before.Activity ||
					!pane.LastEvent.Equal(before.LastEvent) || pane.Seq != before.Seq || pane.LastKind != before.LastKind {
					t.Fatalf("pane after start = %+v, before = %+v", pane, before)
				}
				entries := run.compactEntries()
				if len(entries) != 1 {
					t.Fatalf("entries = %v, want one", entries)
				}
				wantCompactEntry(t, entries[0], "compacting", want, 0)
				if run.pane().LastChatAt != run.now {
					t.Fatalf("chat time = %v, want the start's %v so the app pulls the feed", run.pane().LastChatAt, run.now)
				}
			})
		}
	}
}

func TestCompactionStartIgnoredWithoutAPaneOrForASubagent(t *testing.T) {
	r, rec := newTestRunner(t)
	if stderr := runHookWithStdin(r, "claude", "compacting", "qm-compact", map[string]interface{}{"session_id": "ctx", "trigger": "auto"}); stderr != "" {
		t.Fatal(stderr)
	}
	if rec.lastState != nil && len(rec.lastState.Panes) != 0 {
		t.Fatalf("a compaction with no pane created %+v", rec.lastState.Panes)
	}
	run := newCompactRun(t, compactHarnesses[0])
	run.fire(compactStep{"compacting", map[string]interface{}{"session_id": "ctx", "agent_id": "child", "trigger": "auto"}}, time.Second)
	if !run.pane().CompactingSince.IsZero() {
		t.Fatal("a sub-agent's compaction set the overlay")
	}
}

func TestCompactionEnds(t *testing.T) {
	const started = 5 * time.Second
	type end struct {
		name string
		// step is what the harness sends; harnesses without it skip the case.
		step func(compactHarness) compactStep
		// wantText is the closing entry; "" means the compaction stays open.
		wantText string
		duration time.Duration
	}
	step := func(action string, payload map[string]interface{}) func(compactHarness) compactStep {
		return func(h compactHarness) compactStep {
			switch h.name {
			case "pi":
				return piEquivalent(action, payload)
			case "codex":
				// Codex has no session-end or message-display hook; its permission request is its notification.
				switch action {
				case "stopped", "say":
					return compactStep{}
				case "blocked":
					return compactStep{"permission", map[string]interface{}{"session_id": "ctx", "tool_name": "Bash"}}
				}
			}
			return compactStep{action, payload}
		}
	}
	for _, tc := range []end{
		{"completion", func(h compactHarness) compactStep { return h.done }, "compacted", 30 * time.Second},
		{"failure", func(h compactHarness) compactStep { return h.failed }, "failed", 30 * time.Second},
		{"compact session start", func(h compactHarness) compactStep {
			if h.name == "pi" {
				return compactStep{}
			}
			return compactStep{"starting", map[string]interface{}{"source": "compact", "session_id": "ctx"}}
		}, "compacted", 30 * time.Second},
		{"tool start", func(h compactHarness) compactStep { return h.activity }, "ended", 0},
		{"tool end", step("tool_end", map[string]interface{}{"session_id": "ctx", "tool_name": "Bash"}), "ended", 0},
		{"prompt", step("working", map[string]interface{}{"session_id": "ctx"}), "ended", 0},
		{"stop", step("done", map[string]interface{}{"session_id": "ctx"}), "ended", 0},
		{"notification", step("blocked", map[string]interface{}{"session_id": "ctx", "message": "Needs permission"}), "ended", 0},
		{"session end", step("stopped", map[string]interface{}{"session_id": "ctx"}), "ended", 0},
		{"fresh session start", func(h compactHarness) compactStep {
			if h.name == "pi" {
				return compactStep{}
			}
			return compactStep{"starting", map[string]interface{}{"source": "resume", "session_id": "ctx"}}
		}, "ended", 0},
		{"say", step("say", map[string]interface{}{"session_id": "ctx", "message_id": "m1", "index": 0, "final": true, "delta": "Still here."}), "", 0},
		{"sub-agent start", step("subagent_start", map[string]interface{}{"session_id": "ctx", "agent_id": "child", "agent_type": "worker"}), "", 0},
		{"sub-agent tool", func(h compactHarness) compactStep {
			if h.name == "pi" {
				return compactStep{}
			}
			return compactStep{"tool_start", map[string]interface{}{"session_id": "ctx", "agent_id": "child", "tool_name": "Bash"}}
		}, "", 0},
		{"thinking", func(h compactHarness) compactStep {
			if h.name != "pi" {
				return compactStep{}
			}
			return compactStep{"thinking", map[string]interface{}{"pi_session_id": "ctx", "message": map[string]interface{}{"role": "assistant", "content": "hmm"}}}
		}, "", 0},
	} {
		for _, h := range compactHarnesses {
			t.Run(tc.name+"/"+h.name, func(t *testing.T) {
				ev := tc.step(h)
				if ev.action == "" {
					t.Skip("the harness has no such event")
				}
				run := newCompactRun(t, h)
				run.fire(h.start("auto"), started)
				run.compactEntries()
				wantState := run.pane().State
				run.fire(ev, tc.duration+time.Second)
				pane := run.pane()
				entries := run.compactEntries()
				if tc.wantText == "" {
					if pane.CompactingSince.IsZero() || pane.CompactingTrigger != "auto" {
						t.Fatalf("overlay = %v %q, want it still open", pane.CompactingSince, pane.CompactingTrigger)
					}
					if len(entries) != 0 {
						t.Fatalf("entries = %v, want none", entries)
					}
					return
				}
				if !pane.CompactingSince.IsZero() || pane.CompactingTrigger != "" {
					t.Fatalf("overlay = %v %q, want cleared", pane.CompactingSince, pane.CompactingTrigger)
				}
				if len(entries) != 1 {
					t.Fatalf("entries = %v, want one closing entry", entries)
				}
				var ms int64
				if tc.duration > 0 {
					ms = (tc.duration + time.Second).Milliseconds()
				}
				wantCompactEntry(t, entries[0], tc.wantText, "auto", ms)
				// A closing hook must not change the State it did not set itself.
				if tc.name == "completion" || tc.name == "failure" || tc.name == "compact session start" {
					if pane.State != wantState {
						t.Fatalf("state = %q, want %q: a compaction's end leaves it alone", pane.State, wantState)
					}
				}
			})
		}
	}
}

// piEquivalent maps the Claude and Codex spelling a case uses to Pi's.
func piEquivalent(action string, payload map[string]interface{}) compactStep {
	pi := map[string]interface{}{"pi_session_id": "ctx"}
	switch action {
	case "tool_end":
		return compactStep{"tool_execution_end", pi}
	case "working":
		return compactStep{"agent_start", pi}
	case "done":
		return compactStep{"agent_settled", pi}
	case "blocked":
		return compactStep{"waiting_for_user", map[string]interface{}{"pi_session_id": "ctx", "prompt": "Pick one"}}
	case "stopped":
		return compactStep{"session_shutdown", pi}
	case "say":
		return compactStep{"say", map[string]interface{}{"pi_session_id": "ctx", "message": map[string]interface{}{"role": "assistant", "content": "Still here."}}}
	case "subagent_start":
		return compactStep{"subagent_start", map[string]interface{}{"pi_session_id": "ctx", "subagent_id": "child", "agent_type": "worker"}}
	}
	return compactStep{action, payload}
}

func TestCompactionRestartWhileOpenClosesTheFirst(t *testing.T) {
	for _, h := range compactHarnesses {
		t.Run(h.name, func(t *testing.T) {
			run := newCompactRun(t, h)
			run.compactEntries()
			run.fire(h.start("manual"), time.Second)
			firstSince := run.pane().CompactingSince
			run.fire(h.start("auto"), time.Minute)
			entries := run.compactEntries()
			if len(entries) != 3 {
				t.Fatalf("entries = %v, want start, ended, start", entries)
			}
			wantCompactEntry(t, entries[0], "compacting", "manual", 0)
			wantCompactEntry(t, entries[1], "ended", "manual", 0)
			wantCompactEntry(t, entries[2], "compacting", "auto", 0)
			pane := run.pane()
			if !pane.CompactingSince.After(firstSince) || pane.CompactingTrigger != "auto" {
				t.Fatalf("overlay = %v %q", pane.CompactingSince, pane.CompactingTrigger)
			}
		})
	}
}

func TestCompletionWithoutAStartWritesNothingMore(t *testing.T) {
	for _, h := range compactHarnesses {
		t.Run(h.name, func(t *testing.T) {
			run := newCompactRun(t, h)
			run.compactEntries()
			run.fire(h.done, time.Second)
			if entries := run.compactEntries(); len(entries) != 0 {
				t.Fatalf("entries = %v, want none for a compaction whose start was never seen", entries)
			}
			if !run.pane().CompactingSince.IsZero() {
				t.Fatal("overlay set by a completion")
			}
		})
	}
}

func TestPiCompactionInOneBatch(t *testing.T) {
	run := newCompactRun(t, compactHarnesses[2])
	run.compactEntries()
	pi := map[string]interface{}{"pi_session_id": "ctx"}
	if stderr := runHookWithStdin(run.r, "pi", "batch", "qm-compact", map[string]interface{}{"events": []map[string]interface{}{
		{"action": "compacting", "payload": map[string]interface{}{"pi_session_id": "ctx", "compaction_reason": "overflow"}},
		{"action": "progress", "payload": map[string]interface{}{"progress": ""}},
		{"action": "compact_failed", "payload": pi},
	}}); stderr != "" {
		t.Fatal(stderr)
	}
	entries := run.compactEntries()
	if len(entries) != 2 {
		t.Fatalf("entries = %v, want start and failure", entries)
	}
	wantCompactEntry(t, entries[0], "compacting", "auto", 0)
	if entries[1]["chat_text"] != "failed" || !run.pane().CompactingSince.IsZero() {
		t.Fatalf("closing entry = %v, overlay %v", entries[1], run.pane().CompactingSince)
	}
}

func TestStatusShowsTheCompactionOverlay(t *testing.T) {
	const id = "qm-compact-status"
	root := setTestStateRoot(t)
	t.Setenv("CODEX_THREAD_ID", "")
	store := state.OpenStore(root)
	if err := store.Create(state.Manifest{
		SessionID: id, TmuxServer: "dev_previous",
		Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}},
	}); err != nil {
		t.Fatal(err)
	}
	runner := newHookRunner(store, &tmuxEnvStub{})
	now := time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC)
	runner.Now = func() time.Time { return now }
	fire := func(action string, payload map[string]interface{}) {
		t.Helper()
		now = now.Add(time.Second)
		if stderr := runHookWithStdin(runner, "claude", action, id, payload); stderr != "" {
			t.Fatalf("%s: %s", action, stderr)
		}
	}
	client := tmux.NewClient(hasSessionRunner(id))
	router := tmuxroute.New(store, map[string]*tmux.Client{"dev_previous": client}, func() string { return "dev_previous" }, nil)
	status := func() statusJSONOutput {
		t.Helper()
		result, err := collectStatusRouted(t.Context(), store, router, id)
		if err != nil {
			t.Fatal(err)
		}
		return result
	}

	fire("starting", map[string]interface{}{"source": "startup", "session_id": "ctx"})
	fire("working", map[string]interface{}{"session_id": "ctx"})
	if got := status(); got.Compacting != nil {
		t.Fatalf("compacting before a compaction = %+v", got.Compacting)
	}
	fire("compacting", map[string]interface{}{"session_id": "ctx", "trigger": "manual"})
	got := status()
	if got.Status != "working" || got.Compacting == nil || got.Compacting.Trigger != "manual" || !got.Compacting.Since.Equal(now) {
		t.Fatalf("status during a compaction = %q %+v, want working and compacting since %s", got.Status, got.Compacting, now)
	}
	data, _ := json.Marshal(got)
	if !strings.Contains(string(data), `"compacting":{"since":"2026-05-20T12:00:03Z","trigger":"manual"}`) {
		t.Fatalf("status JSON = %s", data)
	}
	fire("compacted", map[string]interface{}{"session_id": "ctx", "trigger": "manual"})
	got = status()
	data, _ = json.Marshal(got)
	if got.Compacting != nil || strings.Contains(string(data), `"compacting"`) {
		t.Fatalf("status after a compaction = %s", data)
	}
}
