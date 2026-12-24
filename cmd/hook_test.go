package cmd

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"go/ast"
	"go/parser"
	"go/token"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

// newTestRunner is newParallelHookRunner for a test that may set the
// environment: it clears the caller's Codex thread and records transcript reads.
func newTestRunner(t *testing.T) (*HookRunner, *recordedHookCalls) {
	t.Helper()
	t.Setenv("CODEX_THREAD_ID", "")
	r, rec := newParallelHookRunner()
	// Fixed timestamp keeps assertions deterministic; the production Now is
	// time.Now.
	r.Now = func() time.Time { return time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC) }
	r.LoadTranscriptTail = func(path string) ([]byte, error) {
		rec.transcriptPaths = append(rec.transcriptPaths, path)
		return rec.transcriptTail, nil
	}
	return r, rec
}

// writeToStore points r's single-event writes at the real state store under root.
func writeToStore(r *HookRunner, root string) {
	r.UpdateAndLog = func(ctx context.Context, sessionID string, event *state.StateEvent, mutate func(*state.SessionState) bool, extraEvents func(*state.StateEvent) []*state.StateEvent) error {
		return state.UpdateAndLogWithEventsAt(ctx, root, sessionID, event, mutate, extraEvents)
	}
}

type recordedHookCalls struct {
	events          []state.StateEvent
	updateCalls     int
	writeCalls      int
	lastState       *state.SessionState
	transcriptPaths []string
	transcriptTail  []byte
}

// updateAndLog is state.UpdateAndLogWithEvents held in memory: the same steps in
// the same order, without the lock and the files.
func (rec *recordedHookCalls) updateAndLog(_ context.Context, sessionID string, ev *state.StateEvent, mutate func(*state.SessionState) bool, extraEvents func(*state.StateEvent) []*state.StateEvent) error {
	stampEvents(ev)
	ss, err := rec.loadForWrite(sessionID)
	if err != nil {
		return err
	}
	changed := mutate(ss)
	extras := extraEvents(ev)
	rec.record(ev)
	rec.record(extras...)
	rec.write(ss, changed)
	return nil
}

// updateAndLogEvents is state.UpdateAndLogBatch held in memory.
func (rec *recordedHookCalls) updateAndLogEvents(_ context.Context, sessionID string, events []*state.StateEvent, mutate func(*state.SessionState) bool) error {
	stampEvents(events...)
	ss, err := rec.loadForWrite(sessionID)
	if err != nil {
		return err
	}
	changed := mutate(ss)
	rec.record(events...)
	rec.write(ss, changed)
	return nil
}

// loadForWrite returns a private copy, as the store decodes state.json afresh:
// what a mutate that returns false did to it is lost.
func (rec *recordedHookCalls) loadForWrite(sessionID string) (*state.SessionState, error) {
	rec.updateCalls++
	ss := &state.SessionState{SessionID: sessionID, Version: state.SchemaVersion}
	if rec.lastState != nil {
		data, err := json.Marshal(rec.lastState)
		if err != nil {
			return nil, err
		}
		ss = &state.SessionState{}
		if err := json.Unmarshal(data, ss); err != nil {
			return nil, err
		}
	}
	if ss.Panes == nil {
		ss.Panes = map[string]state.PaneState{}
	}
	return ss, nil
}

func (rec *recordedHookCalls) record(events ...*state.StateEvent) {
	for _, ev := range events {
		rec.events = append(rec.events, *ev)
	}
}

func (rec *recordedHookCalls) write(ss *state.SessionState, changed bool) {
	if changed {
		rec.lastState = ss
		rec.writeCalls++
	}
}

func stampEvents(events ...*state.StateEvent) {
	for _, ev := range events {
		if ev.Ts.IsZero() {
			ev.Ts = time.Now().UTC()
		}
	}
}

func chatEntries(event state.StateEvent) []map[string]interface{} {
	if entries, ok := event.Fields["chat_entries"].([]interface{}); ok {
		out := make([]map[string]interface{}, 0, len(entries))
		for _, raw := range entries {
			if fields, ok := raw.(map[string]interface{}); ok {
				out = append(out, fields)
			}
		}
		return out
	}
	return nil
}

func chatKinds(event state.StateEvent) []string {
	entries := chatEntries(event)
	kinds := make([]string, 0, len(entries))
	for _, entry := range entries {
		kind, _ := entry["chat_kind"].(string)
		kinds = append(kinds, kind)
	}
	return kinds
}

func chatTextFor(event state.StateEvent, kind string) string {
	for _, entry := range chatEntries(event) {
		if entry["chat_kind"] == kind {
			text, _ := entry["chat_text"].(string)
			return text
		}
	}
	return ""
}

func TestHookChatEntriesForHarnesses(t *testing.T) {
	for _, tc := range []struct {
		name       string
		agent      string
		action     string
		payload    map[string]interface{}
		final      string
		finalEvent string
	}{
		{name: "claude", agent: "claude", action: "tool_start", payload: map[string]interface{}{"tool_name": "Bash"}, final: "last_assistant_message", finalEvent: "done"},
		{name: "codex", agent: "codex", action: "tool_start", payload: map[string]interface{}{"tool_name": "Bash"}, final: "last_assistant_message", finalEvent: "done"},
		{name: "pi", agent: "pi", action: "tool_execution_start", payload: map[string]interface{}{"tool_name": "Bash"}, final: "message", finalEvent: "agent_settled"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			runHookWithStdin(r, tc.agent, tc.action, "qm-chat", tc.payload)
			if got := chatKinds(rec.events[len(rec.events)-1]); !slices.Equal(got, []string{"status", "action"}) {
				t.Fatalf("tool event chat kinds = %v, want status and action", got)
			}

			finalText := strings.Join([]string{strings.Repeat("猫", 1501), "second paragraph", "third paragraph", "fourth"}, "\n\n")
			payload := map[string]interface{}{tc.final: finalText}
			if tc.agent == "pi" {
				payload = map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": finalText}}
			}
			runHookWithStdin(r, tc.agent, tc.finalEvent, "qm-chat", payload)
			last := rec.events[len(rec.events)-1]
			message := chatTextFor(last, "message")
			if len([]rune(message)) != 1500 || strings.Contains(message, "fourth") {
				runes := []rune(message)
				if len(runes) > 4 {
					runes = runes[len(runes)-4:]
				}
				t.Fatalf("capped final message runes=%d, suffix=%q", len([]rune(message)), string(runes))
			}
			if !slices.Contains(chatKinds(last), "status") || last.Fields["chat_summary"] != nil {
				t.Fatalf("final event chat kinds/summary = %v/%v", chatKinds(last), last.Fields["chat_summary"])
			}
		})
	}
}

func TestHookLastMessageForHarnesses(t *testing.T) {
	for _, tc := range []struct {
		name       string
		agent      string
		finalEvent string
		payload    func(text string) map[string]interface{}
	}{
		{name: "claude", agent: "claude", finalEvent: "done", payload: func(text string) map[string]interface{} {
			return map[string]interface{}{"last_assistant_message": text}
		}},
		{name: "codex", agent: "codex", finalEvent: "done", payload: func(text string) map[string]interface{} {
			return map[string]interface{}{"last_assistant_message": text}
		}},
		{name: "pi", agent: "pi", finalEvent: "agent_settled", payload: func(text string) map[string]interface{} {
			return map[string]interface{}{"message": map[string]interface{}{"role": "assistant", "content": text}}
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			// The clock advances: Claude and Codex skip a write without looking at LastMessage, so a frozen one drops a reply whose capped narration repeats.
			now := r.Now()
			r.Now = func() time.Time { now = now.Add(time.Millisecond); return now }
			runHookWithStdin(r, tc.agent, tc.finalEvent, "qm-chat", tc.payload("Tests pass.\n\nAPI_KEY=sk-secret-value is set.\n- next: open the PR"))
			pane := rec.lastState.Panes["agent"]
			if !strings.HasPrefix(pane.LastMessage, "Tests pass.\n\n") || !strings.HasSuffix(pane.LastMessage, "\n- next: open the PR") || strings.Contains(pane.LastMessage, "sk-secret-value") {
				t.Fatalf("last message = %q, want the text with newlines kept and the credential redacted", pane.LastMessage)
			}
			if pane.LastMessageAt.IsZero() {
				t.Fatal("last message time is unset")
			}
			if !pane.LastMessageFinal {
				t.Fatal("the turn-end reply is not marked final")
			}

			long := strings.Repeat("猫", 5000)
			runHookWithStdin(r, tc.agent, tc.finalEvent, "qm-chat", tc.payload(long))
			if got := rec.lastState.Panes["agent"].LastMessage; got != long {
				t.Fatalf("long last message has %d runes, want all %d kept: the row preview is cut when the row is built", len([]rune(got)), len([]rune(long)))
			}

			runHookWithStdin(r, tc.agent, tc.finalEvent, "qm-chat", tc.payload(strings.Repeat("猫", state.LastMessageRunes+500)))
			if got := rec.lastState.Panes["agent"].LastMessage; len([]rune(got)) != state.LastMessageRunes || !strings.HasSuffix(got, "...") {
				t.Fatalf("huge last message has %d runes, want %d ending in an ellipsis", len([]rune(got)), state.LastMessageRunes)
			}
		})
	}
}

func TestHookSubagentTaggingAndChatExclusion(t *testing.T) {
	for _, agent := range []string{"claude", "codex"} {
		t.Run(agent, func(t *testing.T) {
			r, rec := newTestRunner(t)
			runHookWithStdin(r, agent, "tool_start", "qm-chat", map[string]interface{}{
				"agent_id": "task-42", "agent_type": "explorer", "tool_name": "Bash",
			})
			event := rec.events[len(rec.events)-1]
			if event.AgentID != "task-42" || event.AgentType != "explorer" || len(chatEntries(event)) != 0 {
				t.Fatalf("subagent event = %+v, feed entries %v", event, chatEntries(event))
			}
			if event.Fields["agent_id"] != nil || event.Fields["agent_type"] != nil {
				t.Fatalf("duplicate subagent fields: %#v", event.Fields)
			}
		})
	}
}

func TestHookSubagentFeedLifecycleForHarnesses(t *testing.T) {
	t.Parallel()

	type harness struct {
		name   string
		start  func(*testing.T, *HookRunner, string)
		finish func(*testing.T, *HookRunner, string)
		spawn  func(*testing.T, *HookRunner, string)
	}
	const sessionID = "qm-subagent-feed"
	const subagentID = "child-1"
	harnesses := []harness{
		{
			name: "claude",
			start: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "claude", "subagent_start", session, map[string]interface{}{"agent_id": subagentID, "agent_type": familiar})
			},
			finish: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "claude", "subagent_stop", session, map[string]interface{}{"agent_id": subagentID, "agent_type": familiar})
			},
			spawn: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "claude", "tool_start", session, map[string]interface{}{"tool_name": "Task"})
			},
		},
		{
			name: "codex",
			start: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "codex", "subagent_start", session, map[string]interface{}{"agent_id": subagentID, "agent_type": familiar})
			},
			finish: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "codex", "subagent_stop", session, map[string]interface{}{"agent_id": subagentID, "agent_type": familiar})
			},
			spawn: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "codex", "tool_start", session, map[string]interface{}{"tool_name": "spawn_agent"})
			},
		},
		{
			name: "pi",
			start: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "pi", "subagent_start", session, map[string]interface{}{"subagent_id": subagentID, "agent_type": familiar})
			},
			finish: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "pi", "subagent_stop", session, map[string]interface{}{"subagent_id": subagentID})
			},
			spawn: func(t *testing.T, r *HookRunner, session string) {
				runHookWithStdin(r, "pi", "tool_execution_start", session, map[string]interface{}{"tool_name": "Agent"})
			},
		},
	}

	for _, tc := range harnesses {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			r, rec := newParallelHookRunner()
			rec.lastState = &state.SessionState{
				SessionID: sessionID,
				Version:   state.SchemaVersion,
				Panes:     map[string]state.PaneState{"agent": {Role: "agent", Agent: tc.name, State: "working"}},
			}
			tc.start(t, r, sessionID)
			assertSubagentChat(t, latestHookEvent(t, rec), "summon")
			if got := rec.lastState.Panes["agent"].State; got != "working" {
				t.Fatalf("start changed parent state to %q", got)
			}
			tc.start(t, r, sessionID)
			if got := chatKinds(latestHookEvent(t, rec)); len(got) != 0 {
				t.Fatalf("repeated start chat kinds = %v, want none", got)
			}

			tc.finish(t, r, sessionID)
			assertSubagentChat(t, latestHookEvent(t, rec), "dismiss")
			if got := rec.lastState.Panes["agent"].State; got != "working" {
				t.Fatalf("finish changed parent state to %q", got)
			}
			tc.finish(t, r, sessionID)
			if got := chatKinds(latestHookEvent(t, rec)); len(got) != 0 {
				t.Fatalf("repeated finish chat kinds = %v, want none", got)
			}
			tc.start(t, r, sessionID)
			assertSubagentChat(t, latestHookEvent(t, rec), "summon")
			tc.finish(t, r, sessionID)
			assertSubagentChat(t, latestHookEvent(t, rec), "dismiss")

			tc.spawn(t, r, sessionID)
			if got := chatKinds(latestHookEvent(t, rec)); slices.Contains(got, "action") {
				t.Fatalf("spawn tool produced action entry: %v", got)
			}
		})
	}
}

func newParallelHookRunner() (*HookRunner, *recordedHookCalls) {
	rec := &recordedHookCalls{}
	r := &HookRunner{
		Now:                func() time.Time { return time.Date(2026, 10, 26, 0, 0, 0, 0, time.UTC) },
		LoadState:          func(string) (*state.SessionState, error) { return rec.lastState, nil },
		UpdateAndLog:       rec.updateAndLog,
		UpdateAndLogEvents: rec.updateAndLogEvents,
	}
	return r, rec
}

// familiar is the sub-agent type the sub-agent feed test summons.
const familiar = "Explore"

func assertSubagentChat(t *testing.T, event state.StateEvent, kind string) {
	t.Helper()
	entries := chatEntries(event)
	if len(entries) != 1 || entries[0]["chat_kind"] != kind || entries[0]["chat_text"] != familiar {
		t.Fatalf("subagent chat entries = %#v, want one %s entry for %q; event=%+v", entries, kind, familiar, event)
	}
}

func latestHookEvent(t *testing.T, rec *recordedHookCalls) state.StateEvent {
	t.Helper()
	if len(rec.events) == 0 {
		t.Fatal("hook action did not record an event")
	}
	return rec.events[len(rec.events)-1]
}

func TestHookChatStatusDedupesAcrossStarting(t *testing.T) {
	r, rec := newTestRunner(t)
	rec.lastState = &state.SessionState{SessionID: "qm-chat", Version: state.SchemaVersion, Panes: map[string]state.PaneState{
		"agent": {Role: "agent", Agent: "claude", State: "starting", LastChatStatus: "working"},
	}}
	for _, action := range []string{"working", "blocked", "blocked", "done"} {
		runHookWithStdin(r, "claude", action, "qm-chat", map[string]interface{}{"last_assistant_message": "finished"})
	}
	var statuses []string
	for _, event := range rec.events {
		for _, entry := range chatEntries(event) {
			if entry["chat_kind"] == "status" {
				status, _ := entry["chat_text"].(string)
				statuses = append(statuses, status)
			}
		}
	}
	if !slices.Equal(statuses, []string{"blocked", "done"}) {
		t.Fatalf("status feed = %v, want blocked then done (no duplicate working or idle)", statuses)
	}
}

type manifestStoreStub struct {
	manifest    state.Manifest
	readCalls   int
	updateCalls int
	readErr     error
	updateErr   error
	afterUpdate func(*state.Manifest)
}

func newManifestStoreStub(sessionID string, extras map[string]string) *manifestStoreStub {
	m := state.Manifest{TmuxServer: "dev_previous", SessionID: sessionID}
	for key, value := range extras {
		m.SetExtra(key, value)
	}
	return &manifestStoreStub{manifest: m}
}

func manifestHasExtra(m state.Manifest, key string) bool {
	_, ok := m.Extra[key]
	return ok
}

func (s *manifestStoreStub) Read(sessionID string) (state.Manifest, error) {
	s.readCalls++
	if s.readErr != nil {
		return state.Manifest{TmuxServer: "dev_previous"}, s.readErr
	}
	return s.manifest, nil
}

func (s *manifestStoreStub) Update(sessionID string, fn func(*state.Manifest)) error {
	s.updateCalls++
	if s.updateErr != nil {
		return s.updateErr
	}
	fn(&s.manifest)
	s.manifest.SessionID = sessionID
	if s.afterUpdate != nil {
		s.afterUpdate(&s.manifest)
	}
	return nil
}

type tmuxEnvCall struct {
	session string
	key     string
	value   string
}

type tmuxRenameCall struct {
	target string
	name   string
}

type tmuxPaneOptionCall struct {
	target string
	key    string
	value  string
}

type tmuxEnvStub struct {
	calls           []tmuxEnvCall
	paneTitleCalls  []tmuxRenameCall
	paneOptionCalls []tmuxPaneOptionCall
	resolvedPane    string
	err             error
}

func (s *tmuxEnvStub) SetEnvironment(_ context.Context, session, key, value string) error {
	s.calls = append(s.calls, tmuxEnvCall{session: session, key: key, value: value})
	return s.err
}

func (s *tmuxEnvStub) SelectPaneTitle(_ context.Context, target, title string) error {
	s.paneTitleCalls = append(s.paneTitleCalls, tmuxRenameCall{target: target, name: title})
	return s.err
}

func (s *tmuxEnvStub) SetManagedPaneTitle(ctx context.Context, target, title string) error {
	return s.SelectPaneTitle(ctx, target, title)
}

func (s *tmuxEnvStub) ResolveRole(_ context.Context, sessionID, _ string, _ int) (string, error) {
	if s.err != nil {
		return "", s.err
	}
	if s.resolvedPane != "" {
		return s.resolvedPane, nil
	}
	return tmux.PaneTarget(sessionID, tmux.WindowWorkspace, 0), nil
}

func (s *tmuxEnvStub) SetPaneOption(_ context.Context, target, key, value string) error {
	s.paneOptionCalls = append(s.paneOptionCalls, tmuxPaneOptionCall{target: target, key: key, value: value})
	return s.err
}

func runHookWithStdin(r *HookRunner, agent, action, session string, payload interface{}) (stderr string) {
	var data []byte
	if payload != nil {
		data, _ = json.Marshal(payload)
	}
	var buf bytes.Buffer
	opts := hookOptions{agent: agent, action: action, session: session, stdin: data}
	runHook(r, opts, &buf)
	return buf.String()
}

type failOnRead struct{}

func (failOnRead) Read([]byte) (int, error) {
	return 0, errors.New("read should not be called")
}

func TestReadStdinNonBlockingSkipsInteractiveInput(t *testing.T) {
	orig := stdinLooksInteractive
	t.Cleanup(func() { stdinLooksInteractive = orig })
	stdinLooksInteractive = func(io.Reader) bool { return true }

	data, err := readStdinNonBlocking(failOnRead{})
	if err != nil {
		t.Fatalf("readStdinNonBlocking: %v", err)
	}
	if data != nil {
		t.Fatalf("data = %q, want nil for interactive stdin", data)
	}
}

func TestReadStdinNonBlockingReadsPipedInput(t *testing.T) {
	orig := stdinLooksInteractive
	t.Cleanup(func() { stdinLooksInteractive = orig })
	stdinLooksInteractive = func(io.Reader) bool { return false }

	data, err := readStdinNonBlocking(strings.NewReader("payload"))
	if err != nil {
		t.Fatalf("readStdinNonBlocking: %v", err)
	}
	if string(data) != "payload" {
		t.Fatalf("data = %q, want payload", data)
	}
}

func TestReadStdinNonBlockingAcceptsPayloadsOver64KiB(t *testing.T) {
	orig := stdinLooksInteractive
	t.Cleanup(func() { stdinLooksInteractive = orig })
	stdinLooksInteractive = func(io.Reader) bool { return false }

	want := strings.Repeat("x", 128*1024)
	data, err := readStdinNonBlocking(strings.NewReader(want))
	if err != nil {
		t.Fatalf("readStdinNonBlocking: %v", err)
	}
	if string(data) != want {
		t.Fatalf("read %d bytes, want %d", len(data), len(want))
	}
}

func TestHookFastPathLogsOversizedStdin(t *testing.T) {
	var stderr bytes.Buffer
	handled := executeHookFastPath([]string{"pi", "batch"}, io.LimitReader(repeatedHookByte{value: 'x'}, (64<<20)+1), &stderr)
	if !handled {
		t.Fatalf("executeHookFastPath = %t", handled)
	}
	if !strings.Contains(stderr.String(), "stdin exceeds 67108864-byte limit") {
		t.Fatalf("stderr = %q", stderr.String())
	}
}

func TestHookNoSessionExitsCleanly(t *testing.T) {
	t.Setenv("QUESTMASTER_SESSION", "")
	r, rec := newTestRunner(t)
	stderr := runHookWithStdin(r, "claude", "starting", "", nil)
	if stderr != "" {
		t.Errorf("unexpected stderr: %q", stderr)
	}
	if rec.updateCalls != 0 || len(rec.events) != 0 {
		t.Errorf("no-session call should be a no-op, got updates=%d events=%d", rec.updateCalls, len(rec.events))
	}
}

func TestHookInvalidSessionIsRejected(t *testing.T) {
	t.Setenv("QUESTMASTER_SESSION", "")
	r, rec := newTestRunner(t)
	stderr := runHookWithStdin(r, "claude", "starting", "../escape", nil)
	if !strings.Contains(stderr, "invalid QUESTMASTER_SESSION") {
		t.Errorf("expected invalid-session warning, got %q", stderr)
	}
	if rec.updateCalls != 0 {
		t.Errorf("invalid session must not touch state, got %d updates", rec.updateCalls)
	}
}

func TestHookAcceptsQMSessionIDs(t *testing.T) {
	t.Setenv("QUESTMASTER_SESSION", "")
	r, rec := newTestRunner(t)
	stderr := runHookWithStdin(r, "claude", "starting", "qm-hook", nil)
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if rec.updateCalls == 0 {
		t.Fatal("expected hook to update state")
	}
}

func TestHookSessionFromEnv(t *testing.T) {
	t.Setenv("QUESTMASTER_SESSION", "qm-env")
	r, rec := newTestRunner(t)
	stderr := runHookWithStdin(r, "claude", "starting", "", nil)
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	if rec.lastState == nil || rec.lastState.SessionID != "qm-env" {
		t.Fatalf("SessionID = %#v, want qm-env", rec.lastState)
	}
}

// TestHookStartingSnippetIsStarted pins the starting-state Activity snippet
// to "started" (not "starting…") for every agent. The tracker renders the
// state as "idle (started)" with the idle glyph, so the snippet has to
// match — anything else (the old ellipsis variant included) would either
// look like a stale pre-PR string or fight the new render.
func TestHookStartingSnippetIsStarted(t *testing.T) {
	cases := []struct {
		agent  string
		action string
	}{
		{agent: "claude", action: "starting"},
		{agent: "codex", action: "starting"},
		{agent: "pi", action: "session_start"},
		{agent: "pi", action: "before_agent_start"},
	}
	for _, tc := range cases {
		t.Run(tc.agent+"/"+tc.action, func(t *testing.T) {
			r, rec := newTestRunner(t)
			stderr := runHookWithStdin(r, tc.agent, tc.action, "qm-abc", nil)
			if stderr != "" {
				t.Fatalf("stderr: %q", stderr)
			}
			pane := rec.lastState.Panes["agent"]
			if pane.State != "starting" {
				t.Fatalf("state = %q, want starting", pane.State)
			}
			if pane.Activity != "started" {
				t.Fatalf("activity = %q, want %q", pane.Activity, "started")
			}
		})
	}
}

// A jump marks the row blocked when the TUI never opens its inbox (a trust dialog
// is up). The TUI's SessionStart only fires once that is answered, so it clears
// the mark, and the master's attention episode ends with it.
func TestHookStartingClearsAJumpsDialogWaitBlock(t *testing.T) {
	for _, agent := range []string{"claude", "codex"} {
		t.Run(agent, func(t *testing.T) {
			r, rec := newTestRunner(t)
			since := time.Now().UTC().Add(-time.Minute)
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes: map[string]state.PaneState{
					"agent": {
						Role: "agent", Agent: agent, State: "blocked", Activity: "The TUI has not started",
						LastKind: state.LastKindTUIDialogWait, LastEvent: since, BlockedSince: since, BlockedAlerted: true,
					},
				},
			}
			if stderr := runHookWithStdin(r, agent, "starting", "qm-abc", nil); stderr != "" {
				t.Fatalf("stderr: %q", stderr)
			}
			pane := rec.lastState.Panes["agent"]
			if pane.State != "starting" || pane.HasBlockedEpisode() || !pane.BlockedSince.IsZero() || pane.BlockedAlerted {
				t.Errorf("pane after SessionStart = %+v, want a fresh start with the block cleared", pane)
			}
		})
	}
}

// Any other block is a real one: a stray SessionStart does not clear it.
func TestHookStartingKeepsOtherBlocks(t *testing.T) {
	for _, agent := range []string{"claude", "codex"} {
		t.Run(agent, func(t *testing.T) {
			r, rec := newTestRunner(t)
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes: map[string]state.PaneState{
					"agent": {Role: "agent", Agent: agent, State: "blocked", Activity: "Notification: permission", LastKind: "Notification"},
				},
			}
			runHookWithStdin(r, agent, "starting", "qm-abc", nil)
			if got := rec.lastState.Panes["agent"].State; got != "blocked" {
				t.Errorf("a stray SessionStart cleared a real block: state = %q", got)
			}
		})
	}
}

// The harness's SessionEnd fires while the launcher stops it for a jump to the
// TUI. That is a mode change, not a worker ending, so it leaves the row alone; any
// other SessionEnd (no flag, or a flag from a launcher that died long ago) still
// marks the worker stopped.
func TestHookStoppedLeavesAJumpingWorkersRowAlone(t *testing.T) {
	cases := []struct {
		name      string
		agent     string
		action    string
		flagAge   time.Duration // negative: no flag
		wantState string
	}{
		{"claude switching", "claude", "stopped", 3 * time.Second, "working"},
		{"claude no switch", "claude", "stopped", -1, "stopped"},
		{"claude stale flag", "claude", "stopped", time.Hour, "stopped"},
		{"pi switching", "pi", "session_shutdown", 3 * time.Second, "working"},
		{"pi no switch", "pi", "session_shutdown", -1, "stopped"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			r, rec := newTestRunner(t)
			store := newManifestStoreStub("qm-abc", nil)
			if tc.flagAge >= 0 {
				state.SetTUISwitching(&store.manifest, r.Now().Add(-tc.flagAge))
			}
			r.Store = store
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes: map[string]state.PaneState{
					"agent": {Role: "agent", Agent: tc.agent, State: "working", Activity: "running", LastKind: "UserPromptSubmit"},
				},
			}
			runHookWithStdin(r, tc.agent, tc.action, "qm-abc", nil)
			if got := rec.lastState.Panes["agent"].State; got != tc.wantState {
				t.Errorf("state after %s = %q, want %q", tc.action, got, tc.wantState)
			}
		})
	}
}

func TestCaptureResumeIDFirstEventWritesManifestAndTmuxEnv(t *testing.T) {
	t.Setenv("CLAUDE_SESSION_ID", "")
	store := newManifestStoreStub("qm-abc", nil)
	tmuxEnv := &tmuxEnvStub{}
	r := &HookRunner{Store: store, TmuxClient: tmuxEnv}

	var stderr bytes.Buffer
	captureResumeID(context.Background(), r, &stderr, "qm-abc", "claude_session_id", "CLAUDE_SESSION_ID", "claude-session-1", "claude")

	if stderr.String() != "" {
		t.Fatalf("stderr: %q", stderr.String())
	}
	if store.readCalls != 1 {
		t.Fatalf("manifest reads: got %d, want 1", store.readCalls)
	}
	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want 1", store.updateCalls)
	}
	if got := store.manifest.ExtraString("claude_session_id"); got != "claude-session-1" {
		t.Fatalf("claude_session_id: got %q, want %q", got, "claude-session-1")
	}
	if len(tmuxEnv.calls) != 1 || tmuxEnv.calls[0] != (tmuxEnvCall{session: "qm-abc", key: "CLAUDE_SESSION_ID", value: "claude-session-1"}) {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestCaptureResumeIDCurrentEnvPersistsMissingManifestAndSkipsTmuxEnv(t *testing.T) {
	t.Setenv("CLAUDE_SESSION_ID", "claude-session-1")
	store := newManifestStoreStub("qm-abc", nil)
	tmuxEnv := &tmuxEnvStub{}
	r := &HookRunner{Store: store, TmuxClient: tmuxEnv}

	var stderr bytes.Buffer
	captureResumeID(context.Background(), r, &stderr, "qm-abc", "claude_session_id", "CLAUDE_SESSION_ID", "claude-session-1", "claude")

	if stderr.String() != "" {
		t.Fatalf("stderr: %q", stderr.String())
	}
	if store.readCalls != 1 {
		t.Fatalf("manifest reads: got %d, want 1", store.readCalls)
	}
	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want 1", store.updateCalls)
	}
	if got := store.manifest.ExtraString("claude_session_id"); got != "claude-session-1" {
		t.Fatalf("claude_session_id: got %q, want %q", got, "claude-session-1")
	}
	if len(tmuxEnv.calls) != 0 {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestCaptureResumeIDPersistedManifestSkipsSecondTmuxEnv(t *testing.T) {
	t.Setenv("CLAUDE_SESSION_ID", "")
	store := newManifestStoreStub("qm-abc", nil)
	tmuxEnv := &tmuxEnvStub{}
	r := &HookRunner{Store: store, TmuxClient: tmuxEnv}

	var stderr bytes.Buffer
	captureResumeID(context.Background(), r, &stderr, "qm-abc", "claude_session_id", "CLAUDE_SESSION_ID", "claude-session-1", "claude")
	captureResumeID(context.Background(), r, &stderr, "qm-abc", "claude_session_id", "CLAUDE_SESSION_ID", "claude-session-1", "claude")

	if stderr.String() != "" {
		t.Fatalf("stderr: %q", stderr.String())
	}
	if store.readCalls != 2 {
		t.Fatalf("manifest reads: got %d, want 2", store.readCalls)
	}
	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want 1", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 1 {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestHookAdoptedSessionSamePaneSuccession(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	t.Setenv("TMUX_PANE", "%7")
	store := newManifestStoreStub("qm-abc", map[string]string{
		"adopted_pane":    "%7",
		"codex_thread_id": "codex-thread-1",
	})
	store.manifest.Cwd = "/old"
	store.manifest.Agents = []state.AgentManifest{{
		Name: "codex", Role: "agent", CLI: "codex", ResumeID: "codex-thread-1", Window: tmux.WindowWorkspace,
	}}
	newCwd := t.TempDir()
	t.Chdir(newCwd)
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}

	if len(store.manifest.Agents) != 1 {
		t.Fatalf("agents = %+v, want one successor", store.manifest.Agents)
	}
	agent := store.manifest.Agents[0]
	if agent.Name != "claude" || agent.Role != "agent" || agent.CLI != "claude" ||
		agent.ResumeID != "claude-session-1" || agent.Window != tmux.WindowWorkspace {
		t.Fatalf("successor agent = %+v", agent)
	}
	if store.manifest.Cwd != newCwd {
		t.Fatalf("cwd = %q, want %q", store.manifest.Cwd, newCwd)
	}
	if got := store.manifest.ExtraString("adopted_pane"); got != "%7" {
		t.Fatalf("adopted_pane: got %q, want %%7", got)
	}
	if got := store.manifest.ExtraString("claude_session_id"); got != "claude-session-1" {
		t.Fatalf("claude_session_id: got %q, want claude-session-1", got)
	}
	if got := store.manifest.ExtraString("title_provisional"); got != "1" {
		t.Fatalf("title_provisional: got %q, want 1", got)
	}
	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want 1", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 1 || tmuxEnv.calls[0] != (tmuxEnvCall{session: "qm-abc", key: "CLAUDE_SESSION_ID", value: "claude-session-1"}) {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

func TestHookAdoptedSessionDifferentPaneDoesNotSucceed(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	t.Setenv("TMUX_PANE", "%8")
	store := newManifestStoreStub("qm-abc", map[string]string{"adopted_pane": "%7"})
	store.manifest.Cwd = "/old"
	store.manifest.Agents = []state.AgentManifest{{
		Name: "codex", Role: "agent", CLI: "codex", ResumeID: "codex-thread-1", Window: tmux.WindowWorkspace,
	}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv
	before, err := json.Marshal(store.manifest)
	if err != nil {
		t.Fatalf("marshal before: %v", err)
	}

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	after, err := json.Marshal(store.manifest)
	if err != nil {
		t.Fatalf("marshal after: %v", err)
	}
	if !bytes.Equal(after, before) {
		t.Fatalf("manifest changed\nbefore: %s\nafter:  %s", before, after)
	}
	if store.updateCalls != 0 {
		t.Fatalf("manifest updates: got %d, want 0", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 0 || len(tmuxEnv.paneOptionCalls) != 0 {
		t.Fatalf("tmux calls: env=%+v pane=%+v", tmuxEnv.calls, tmuxEnv.paneOptionCalls)
	}
}

func TestHookSpawnedSessionSamePaneForeignAgentDoesNotSucceed(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	t.Setenv("TMUX_PANE", "%7")
	store := newManifestStoreStub("qm-abc", nil)
	store.manifest.Cwd = "/old"
	store.manifest.Agents = []state.AgentManifest{{
		Name: "codex", Role: "agent", CLI: "codex", ResumeID: "codex-thread-1", Window: tmux.WindowWorkspace,
	}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv
	before, err := json.Marshal(store.manifest)
	if err != nil {
		t.Fatalf("marshal before: %v", err)
	}

	stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", map[string]interface{}{
		"session_id": "claude-session-1",
	})
	if stderr != "" {
		t.Fatalf("stderr: %q", stderr)
	}
	after, err := json.Marshal(store.manifest)
	if err != nil {
		t.Fatalf("marshal after: %v", err)
	}
	if !bytes.Equal(after, before) {
		t.Fatalf("manifest changed\nbefore: %s\nafter:  %s", before, after)
	}
	if store.updateCalls != 0 {
		t.Fatalf("manifest updates: got %d, want 0", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 0 || len(tmuxEnv.paneOptionCalls) != 0 {
		t.Fatalf("tmux calls: env=%+v pane=%+v", tmuxEnv.calls, tmuxEnv.paneOptionCalls)
	}
}

func TestHookAdoptedSessionSuccessorSecondEventSkipsManifestWork(t *testing.T) {
	r, _ := newTestRunner(t)
	t.Setenv("CLAUDE_SESSION_ID", "")
	t.Setenv("TMUX_PANE", "%7")
	store := newManifestStoreStub("qm-abc", map[string]string{"adopted_pane": "%7"})
	store.manifest.Agents = []state.AgentManifest{{
		Name: "codex", Role: "agent", CLI: "codex", ResumeID: "codex-thread-1", Window: tmux.WindowWorkspace,
	}}
	tmuxEnv := &tmuxEnvStub{}
	r.Store = store
	r.TmuxClient = tmuxEnv
	payload := map[string]interface{}{"session_id": "claude-session-1"}

	if stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", payload); stderr != "" {
		t.Fatalf("first stderr: %q", stderr)
	}
	if stderr := runHookWithStdin(r, "claude", "starting", "qm-abc", payload); stderr != "" {
		t.Fatalf("second stderr: %q", stderr)
	}

	if store.updateCalls != 1 {
		t.Fatalf("manifest updates: got %d, want one succession update", store.updateCalls)
	}
	if len(tmuxEnv.calls) != 1 {
		t.Fatalf("tmux env calls: %+v", tmuxEnv.calls)
	}
}

// A prompt that arrives while the session works (a worker's report typed in mid-turn) continues the
// same working stretch, so the class avatar's bow counts the whole turn.
func TestHookPromptWhileWorkingKeepsTheWorkingStretch(t *testing.T) {
	for _, agent := range []string{"claude", "codex"} {
		t.Run(agent, func(t *testing.T) {
			r, rec := newTestRunner(t)
			since := r.Now().Add(-80 * time.Second)
			rec.lastState = &state.SessionState{
				SessionID: "qm-abc",
				Version:   state.SchemaVersion,
				Panes: map[string]state.PaneState{
					"agent": {Role: "agent", Agent: agent, State: "working", Activity: "Bash: sleep 5", Tool: "Bash",
						LastKind: "PostToolUse", LastEvent: since.Add(70 * time.Second), WorkingSince: since},
				},
			}
			runHookWithStdin(r, agent, "working", "qm-abc", map[string]interface{}{"prompt": "[WORKER:qm-1] Report: done."})
			pane := rec.lastState.Panes["agent"]
			if pane.State != "working" || !pane.WorkingSince.Equal(since) {
				t.Fatalf("state %q working_since %v, want working since %v", pane.State, pane.WorkingSince, since)
			}
		})
	}
}

// TestHookDoesNotCallDiscoverSessions enforces that the hook hot path
// never enumerates sessions. We parse every non-test hook*.go source and walk
// its AST for any reference to "DiscoverSessions".
func TestHookDoesNotCallDiscoverSessions(t *testing.T) {
	paths, err := filepath.Glob("hook*.go")
	if err != nil {
		t.Fatalf("glob hook sources: %v", err)
	}
	paths = slices.DeleteFunc(paths, func(path string) bool { return strings.HasSuffix(path, "_test.go") })
	if !slices.Contains(paths, "hook.go") {
		t.Fatalf("hook sources = %v, want hook.go among them", paths)
	}
	for _, path := range paths {
		fset := token.NewFileSet()
		f, err := parser.ParseFile(fset, path, nil, 0)
		if err != nil {
			t.Fatalf("parse %s: %v", path, err)
		}
		ast.Inspect(f, func(n ast.Node) bool {
			switch node := n.(type) {
			case *ast.SelectorExpr:
				if node.Sel != nil && node.Sel.Name == "DiscoverSessions" {
					t.Errorf("%s references DiscoverSessions at %s", path, fset.Position(node.Pos()))
				}
			case *ast.Ident:
				if node.Name == "DiscoverSessions" {
					t.Errorf("%s references DiscoverSessions at %s", path, fset.Position(node.Pos()))
				}
			}
			return true
		})
	}
}

// TestRoundTripState writes via UpdateSessionState then loads via
// LoadSessionState. This double-checks the runHook path against the real
// disk-backed store (no fake HookRunner).
func TestHookEndToEndOnDisk(t *testing.T) {
	root := setTestStateRoot(t)
	seedHookSession(t, root, "qm-disk")

	r := defaultHookRunner()
	r.Now = func() time.Time { return time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC) }
	r.LoadTranscriptTail = func(string) ([]byte, error) { return nil, nil }

	for _, step := range []struct {
		action  string
		payload map[string]interface{}
	}{
		{"starting", nil},
		{"working", map[string]interface{}{"prompt": "hi there"}},
		{"tool_start", map[string]interface{}{"tool_name": "Edit", "tool_input": map[string]interface{}{"file_path": "/x/y.go"}}},
		{"tool_end", map[string]interface{}{"tool_name": "Edit"}},
		{"done", nil},
	} {
		var data []byte
		if step.payload != nil {
			data, _ = json.Marshal(step.payload)
		}
		var buf bytes.Buffer
		runHook(r, hookOptions{agent: "claude", action: step.action, session: "qm-disk", stdin: data}, &buf)
		if s := buf.String(); s != "" {
			t.Errorf("step %s stderr: %q", step.action, s)
		}
	}

	ss, err := state.LoadSessionState("qm-disk")
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	if ss.Panes["agent"].State != "done" {
		t.Errorf("final state: %+v", ss.Panes["agent"])
	}
	if _, err := os.Stat(filepath.Join(root, "qm-disk", "state.jsonl")); err != nil {
		t.Errorf("state.jsonl missing: %v", err)
	}
}
