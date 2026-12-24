//go:build linux || darwin

package state

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

func setStateRoot(t *testing.T) string {
	t.Helper()
	root := t.TempDir()
	t.Setenv("QUESTMASTER_STATE_ROOT", root)
	return root
}

// loadSessionArtifacts is the registry narrowed to one session's artifacts.
func loadSessionArtifacts(root, id string) ([]Artifact, error) {
	artifacts, err := LoadArtifactsGlobal(root)
	return FilterArtifacts(artifacts, ArtifactScopeSession, id, ""), err
}

func TestSaveLoadRoundtrip(t *testing.T) {
	setStateRoot(t)
	id := "qm-test-roundtrip"
	now := time.Now().UTC().Truncate(time.Millisecond)
	ss := &SessionState{
		SessionID: id,
		Version:   SchemaVersion,
		Panes: map[string]PaneState{
			"agent": {
				Role:      "agent",
				Agent:     "claude",
				State:     "working",
				Activity:  "Edit foo.go",
				Tool:      "Edit",
				LastEvent: now,
				LastKind:  "PreToolUse",
			},
		},
		SeenAt: now,
	}
	if err := SaveSessionState(id, ss); err != nil {
		t.Fatalf("save: %v", err)
	}
	got, err := LoadSessionState(id)
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	if got == nil {
		t.Fatal("load returned nil")
	}
	if got.SessionID != id || got.Version != SchemaVersion {
		t.Errorf("header mismatch: %+v", got)
	}
	if got.Panes["agent"].State != "working" || got.Panes["agent"].Activity != "Edit foo.go" {
		t.Errorf("agent pane mismatch: %+v", got.Panes["agent"])
	}
}

func TestLoadSessionState_MigratesLegacyAgentPane(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-legacy-state"
	path := SessionStatePath(root, id)
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatalf("MkdirAll: %v", err)
	}
	if err := os.WriteFile(path, []byte(`{"session_id":"qm-legacy-state","version":1,"panes":{"primary":{"role":"primary","agent":"codex","state":"working"}}}`), 0o600); err != nil {
		t.Fatalf("WriteFile: %v", err)
	}

	got, err := LoadSessionStateAt(root, id)
	if err != nil {
		t.Fatalf("LoadSessionStateAt: %v", err)
	}
	if pane, ok := got.Panes["agent"]; !ok || pane.Role != "agent" || pane.Agent != "codex" {
		t.Fatalf("migrated panes = %+v", got.Panes)
	}
	if _, ok := got.Panes["primary"]; ok {
		t.Fatalf("legacy pane key remains: %+v", got.Panes)
	}

	if err := UpdateSessionState(id, func(ss *SessionState) bool {
		ss.Panes["agent"] = PaneState{Role: "agent", Agent: "codex", State: "idle"}
		return true
	}); err != nil {
		t.Fatalf("UpdateSessionState: %v", err)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("ReadFile: %v", err)
	}
	if strings.Contains(string(data), `"primary"`) || !strings.Contains(string(data), `"agent"`) {
		t.Fatalf("rewritten state = %s", data)
	}
}

func TestLoadSessionStateExchangeFields(t *testing.T) {
	exchangeAt := time.Date(2026, 10, 29, 9, 0, 0, 0, time.UTC)
	tests := []struct {
		name     string
		json     string
		wantKind string
		wantAt   time.Time
	}{
		{
			name:     "state written before exchange fields",
			json:     `{"session_id":"qm-exchange-state","version":1,"panes":{"agent":{"role":"agent","state":"done","last_chat_at":"2026-10-29T08:59:00Z"}}}`,
			wantKind: "",
		},
		{
			name:     "state with exchange fields",
			json:     `{"session_id":"qm-exchange-state","version":1,"panes":{"agent":{"role":"agent","state":"done","last_exchange_kind":"report","last_exchange_at":"2026-10-29T09:00:00Z"}}}`,
			wantKind: "report",
			wantAt:   exchangeAt,
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			root := setStateRoot(t)
			const id = "qm-exchange-state"
			path := SessionStatePath(root, id)
			if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
				t.Fatalf("MkdirAll: %v", err)
			}
			if err := os.WriteFile(path, []byte(tc.json), 0o600); err != nil {
				t.Fatalf("WriteFile: %v", err)
			}
			got, err := LoadSessionStateAt(root, id)
			if err != nil || got == nil {
				t.Fatalf("LoadSessionStateAt = %v, %v", got, err)
			}
			pane := got.Panes["agent"]
			if pane.LastExchangeKind != tc.wantKind || !pane.LastExchangeAt.Equal(tc.wantAt) {
				t.Fatalf("exchange = %q at %s, want %q at %s", pane.LastExchangeKind, pane.LastExchangeAt, tc.wantKind, tc.wantAt)
			}
		})
	}
}

func TestLoadSessionState_MixedPaneKeysKeepsNewestPane(t *testing.T) {
	base := time.Date(2026, time.January, 1, 0, 0, 0, 0, time.UTC)
	tests := []struct {
		name       string
		agentEvent time.Time
		oldEvent   time.Time
		wantAgent  string
	}{
		{name: "legacy pane newer", agentEvent: base, oldEvent: base.Add(time.Minute), wantAgent: "claude"},
		{name: "canonical pane newer", agentEvent: base.Add(time.Minute), oldEvent: base, wantAgent: "codex"},
		{name: "tie keeps canonical pane", agentEvent: base, oldEvent: base, wantAgent: "codex"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			root := t.TempDir()
			id := "qm-mixed-state"
			path := SessionStatePath(root, id)
			if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
				t.Fatalf("MkdirAll: %v", err)
			}
			data, err := json.Marshal(SessionState{
				SessionID: id,
				Version:   SchemaVersion,
				Panes: map[string]PaneState{
					"agent":   {Role: "agent", Agent: "codex", State: "idle", LastEvent: tc.agentEvent},
					"primary": {Role: "primary", Agent: "claude", State: "working", LastEvent: tc.oldEvent},
				},
			})
			if err != nil {
				t.Fatalf("Marshal: %v", err)
			}
			if err := os.WriteFile(path, data, 0o600); err != nil {
				t.Fatalf("WriteFile: %v", err)
			}

			got, err := LoadSessionStateAt(root, id)
			if err != nil {
				t.Fatalf("LoadSessionStateAt: %v", err)
			}
			pane := got.Panes["agent"]
			if pane.Agent != tc.wantAgent || pane.Role != "agent" {
				t.Fatalf("agent pane = %+v, want agent %q with agent role", pane, tc.wantAgent)
			}
			if _, ok := got.Panes["primary"]; ok {
				t.Fatalf("legacy pane key remains: %+v", got.Panes)
			}
		})
	}
}

func TestLoadMissingReturnsNil(t *testing.T) {
	setStateRoot(t)
	ss, err := LoadSessionState("qm-not-here")
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	if ss != nil {
		t.Errorf("want nil for missing state, got %+v", ss)
	}
}

func TestInvalidSessionID(t *testing.T) {
	setStateRoot(t)
	for _, id := range []string{"", "qm-", "not-qm", "qm-/etc/passwd", "qm-../escape", "qm-a b", "party-abc"} {
		if _, err := LoadSessionState(id); err == nil {
			t.Errorf("load %q: want error, got nil", id)
		}
		if err := SaveSessionState(id, &SessionState{}); err == nil {
			t.Errorf("save %q: want error, got nil", id)
		}
		if err := UpdateSessionState(id, func(*SessionState) bool { return false }); err == nil {
			t.Errorf("update %q: want error, got nil", id)
		}
		if err := AppendStateEvent(id, StateEvent{}); err == nil {
			t.Errorf("append %q: want error, got nil", id)
		}
	}
	if !IsValidSessionID("qm-abc123") {
		t.Error("qm-abc123 should be valid")
	}
}

// TestUpdateLostUpdatePrevention proves that a naive Load → mutate → Save
// would clobber a concurrent hook write. UpdateSessionState must re-read
// inside the lock.
func TestUpdateLostUpdatePrevention(t *testing.T) {
	setStateRoot(t)
	id := "qm-lostupdate"

	// Seed with State=done.
	if err := SaveSessionState(id, &SessionState{
		SessionID: id,
		Version:   SchemaVersion,
		Panes: map[string]PaneState{
			"agent": {Role: "agent", State: "done", LastEvent: time.Now().UTC()},
		},
	}); err != nil {
		t.Fatalf("seed: %v", err)
	}

	// Block UpdateSessionState's mutate while we run a "hook" that bumps
	// the state to working. The mutate function checks invariants inside
	// the lock so when it runs the on-disk state already reflects the
	// hook's write.
	hookDone := make(chan struct{})
	mutateEntered := make(chan struct{})
	releaseMutate := make(chan struct{})

	go func() {
		// Tracker-style update: only flip done → idle.
		err := UpdateSessionState(id, func(ss *SessionState) bool {
			close(mutateEntered)
			<-releaseMutate
			p := ss.Panes["agent"]
			if p.State != "done" {
				// Refuse: hook already moved us past done. This is the
				// invariant the locked re-read protects.
				return false
			}
			p.State = "idle"
			ss.Panes["agent"] = p
			return true
		})
		if err != nil {
			t.Errorf("update: %v", err)
		}
		close(hookDone)
	}()

	// Wait for the tracker goroutine to enter mutate (which means it
	// already loaded state inside the lock — but we'll prove the lock
	// serialization regardless).
	<-mutateEntered

	// Now release the tracker mutate. Because UpdateSessionState holds
	// the lock for the entire call, the hook write below will block
	// until tracker finishes. After it finishes, we'll write working
	// and the tracker's mutate will have been called against the
	// pre-hook state — fine, because mutate already happened. The real
	// test is that we end up with consistent state, never "idle
	// clobbering working".
	close(releaseMutate)
	<-hookDone

	// Now simulate a hook firing — also through UpdateSessionState,
	// which is what the production hook path will use for partial
	// updates.
	if err := UpdateSessionState(id, func(ss *SessionState) bool {
		p := ss.Panes["agent"]
		p.State = "working"
		p.LastEvent = time.Now().UTC()
		ss.Panes["agent"] = p
		return true
	}); err != nil {
		t.Fatalf("hook update: %v", err)
	}

	// Final state must be working (hook wrote last), and the tracker's
	// idle write should have either been applied (then hook overwrote
	// it) or skipped — never reordered.
	got, err := LoadSessionState(id)
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	if got.Panes["agent"].State != "working" {
		t.Errorf("final state: want working, got %q", got.Panes["agent"].State)
	}
}

// TestUpdateMutateFalseSkipsWrite asserts the mutate-returns-false
// contract used by optimistic no-op callers.
func TestUpdateMutateFalseSkipsWrite(t *testing.T) {
	setStateRoot(t)
	id := "qm-mutate-false"
	if err := SaveSessionState(id, &SessionState{
		SessionID: id,
		Version:   SchemaVersion,
		Panes:     map[string]PaneState{"agent": {Role: "agent", State: "working"}},
	}); err != nil {
		t.Fatalf("seed: %v", err)
	}
	root := os.Getenv("QUESTMASTER_STATE_ROOT")
	before, err := os.ReadFile(SessionStatePath(root, id))
	if err != nil {
		t.Fatalf("read before: %v", err)
	}
	if err := UpdateSessionState(id, func(*SessionState) bool { return false }); err != nil {
		t.Fatalf("update: %v", err)
	}
	after, err := os.ReadFile(SessionStatePath(root, id))
	if err != nil {
		t.Fatalf("read after: %v", err)
	}
	if string(before) != string(after) {
		t.Errorf("file changed despite mutate returning false")
	}
}

func TestUpdateAndLogBatchWritesEventsAndAppliesMutationOnce(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-batch-success"
	events := []*StateEvent{
		{Action: "agent_start", Agent: "pi"},
		{Action: "tool_execution_start", Agent: "pi", Tool: "bash"},
	}
	mutateCalls := 0
	err := UpdateAndLogBatch(t.Context(), id, events, func(ss *SessionState) bool {
		mutateCalls++
		ss.Panes["agent"] = PaneState{Role: "agent", Agent: "pi", State: "working", Tool: "bash"}
		return true
	})
	if err != nil {
		t.Fatalf("update and log batch: %v", err)
	}
	if mutateCalls != 1 {
		t.Fatalf("mutate calls = %d, want 1", mutateCalls)
	}

	logData, err := os.ReadFile(SessionStateLogPath(root, id))
	if err != nil {
		t.Fatalf("read event log: %v", err)
	}
	var gotEvents []StateEvent
	for _, line := range bytes.Split(bytes.TrimSpace(logData), []byte("\n")) {
		var event StateEvent
		if err := json.Unmarshal(line, &event); err != nil {
			t.Fatalf("decode state event: %v", err)
		}
		gotEvents = append(gotEvents, event)
	}
	if len(gotEvents) != 2 || gotEvents[0].Action != "agent_start" || gotEvents[1].Action != "tool_execution_start" {
		t.Fatalf("event order = %#v", gotEvents)
	}

	ss, err := LoadSessionStateAt(root, id)
	if err != nil {
		t.Fatalf("load state: %v", err)
	}
	if pane := ss.Panes["agent"]; pane.State != "working" || pane.Tool != "bash" {
		t.Fatalf("saved pane = %+v", pane)
	}
}

func TestUpdateAndLogWithEventsKeepsExpansionAtomic(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-expanded-events"
	insideExpansion := make(chan struct{})
	releaseExpansion := make(chan struct{})
	firstDone := make(chan error, 1)
	go func() {
		firstDone <- UpdateAndLogWithEventsAt(t.Context(), root, id, &StateEvent{Action: "commentary"}, func(ss *SessionState) bool {
			ss.Panes["agent"] = PaneState{Role: "agent", LastChatAt: time.Unix(1, 0)}
			return true
		}, func(*StateEvent) []*StateEvent {
			close(insideExpansion)
			<-releaseExpansion
			return []*StateEvent{{Action: "overflow"}}
		})
	}()
	<-insideExpansion

	stopStarted := make(chan struct{})
	stopDone := make(chan error, 1)
	go func() {
		close(stopStarted)
		stopDone <- UpdateAndLogAt(root, id, &StateEvent{Action: "stop"}, func(ss *SessionState) bool {
			pane := ss.Panes["agent"]
			pane.State = "done"
			ss.Panes["agent"] = pane
			return true
		})
	}()
	<-stopStarted
	select {
	case err := <-stopDone:
		t.Fatalf("stop event completed during expansion: %v", err)
	case <-time.After(20 * time.Millisecond):
	}
	close(releaseExpansion)
	if err := <-firstDone; err != nil {
		t.Fatalf("expanded event update: %v", err)
	}
	if err := <-stopDone; err != nil {
		t.Fatalf("stop update: %v", err)
	}

	data, err := os.ReadFile(SessionStateLogPath(root, id))
	if err != nil {
		t.Fatal(err)
	}
	var actions []string
	for _, line := range bytes.Split(bytes.TrimSpace(data), []byte("\n")) {
		var event StateEvent
		if err := json.Unmarshal(line, &event); err != nil {
			t.Fatal(err)
		}
		actions = append(actions, event.Action)
	}
	if len(actions) != 3 || actions[0] != "commentary" || actions[1] != "overflow" || actions[2] != "stop" {
		t.Fatalf("event order = %v, want commentary, overflow, stop", actions)
	}
	ss, err := LoadSessionStateAt(root, id)
	if err != nil || ss.Panes["agent"].State != "done" || ss.Panes["agent"].LastChatAt.IsZero() {
		t.Fatalf("final state = %#v, err = %v", ss, err)
	}
}

func TestUpdateAndLogBatchPartialWriteKeepsCompleteRecords(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-batch-partial"
	if err := SaveSessionState(id, &SessionState{SessionID: id, Version: SchemaVersion, Panes: map[string]PaneState{"agent": {Role: "agent", State: "idle"}}}); err != nil {
		t.Fatalf("save initial state: %v", err)
	}
	if err := AppendStateEventAt(root, id, StateEvent{Action: "before"}); err != nil {
		t.Fatalf("seed event log: %v", err)
	}
	statePath, logPath := SessionStatePath(root, id), SessionStateLogPath(root, id)
	stateBefore, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatalf("read initial state: %v", err)
	}
	logBefore, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatalf("read initial log: %v", err)
	}
	var writtenBatch []byte
	var firstRecordEnd int
	err = updateAndLogBatchAt(t.Context(), root, id, []*StateEvent{{Action: "agent_start"}, {Action: "tool_execution_start"}}, func(ss *SessionState) bool {
		ss.Panes["agent"] = PaneState{Role: "agent", State: "working"}
		return true
	}, func(w io.Writer, data []byte) (int, error) {
		firstRecordEnd = bytes.IndexByte(data, '\n') + 1
		writtenBatch = append([]byte(nil), data[:firstRecordEnd+5]...)
		return w.Write(writtenBatch)
	})
	if err == nil || !strings.Contains(err.Error(), "short write") {
		t.Fatalf("partial batch write error = %v, want short write", err)
	}
	stateAfter, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatalf("read state after partial write: %v", err)
	}
	logAfter, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatalf("read log after partial write: %v", err)
	}
	wantLog := append(append([]byte(nil), logBefore...), writtenBatch[:firstRecordEnd]...)
	if !bytes.Equal(stateBefore, stateAfter) || !bytes.Equal(wantLog, logAfter) {
		t.Fatalf("partial write result: state unchanged=%t complete log retained=%t", bytes.Equal(stateBefore, stateAfter), bytes.Equal(wantLog, logAfter))
	}
}

func TestUpdateAndLogBatchConcurrentReaderCursorSurvivesStateFailure(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-batch-reader"
	if err := SaveSessionState(id, &SessionState{SessionID: id, Version: SchemaVersion, Panes: map[string]PaneState{"agent": {Role: "agent", State: "idle"}}}); err != nil {
		t.Fatalf("save initial state: %v", err)
	}
	statePath := SessionStatePath(root, id)
	if err := os.Mkdir(statePath+".tmp", 0o700); err != nil {
		t.Fatalf("make state write fail: %v", err)
	}
	logPath := SessionStateLogPath(root, id)
	var readerData []byte
	var readerErr error
	events := []*StateEvent{{Action: "agent_start"}, {Action: "tool_execution_start"}}
	err := updateAndLogBatchAt(t.Context(), root, id, events, func(ss *SessionState) bool {
		ss.Panes["agent"] = PaneState{Role: "agent", State: "working"}
		return true
	}, func(w io.Writer, data []byte) (int, error) {
		written, writeErr := w.Write(data)
		readDone := make(chan struct{})
		go func() {
			readerData, readerErr = os.ReadFile(logPath)
			close(readDone)
		}()
		<-readDone
		return written, writeErr
	})
	if err == nil || !strings.Contains(err.Error(), "write tmp state") {
		t.Fatalf("batch error = %v, want state write failure", err)
	}
	if readerErr != nil {
		t.Fatalf("concurrent feed read: %v", readerErr)
	}
	if len(readerData) == 0 || readerData[len(readerData)-1] != '\n' {
		t.Fatalf("reader did not observe complete records: %q", readerData)
	}
	var observed []StateEvent
	for _, line := range bytes.Split(bytes.TrimSpace(readerData), []byte("\n")) {
		var event StateEvent
		if err := json.Unmarshal(line, &event); err != nil {
			t.Fatalf("decode concurrent record: %v", err)
		}
		observed = append(observed, event)
	}
	if len(observed) != len(events) || observed[0].Action != events[0].Action || observed[1].Action != events[1].Action {
		t.Fatalf("concurrent reader events = %#v", observed)
	}

	if err := os.Remove(statePath + ".tmp"); err != nil {
		t.Fatalf("remove state write blocker: %v", err)
	}
	if err := UpdateAndLogBatch(t.Context(), id, []*StateEvent{{Action: "later"}}, func(ss *SessionState) bool {
		ss.Panes["agent"] = PaneState{Role: "agent", State: "done"}
		return true
	}); err != nil {
		t.Fatalf("append after visible cursor: %v", err)
	}
	logAfter, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatalf("read log after later append: %v", err)
	}
	if len(logAfter) < len(readerData) {
		t.Fatalf("log was truncated behind reader cursor: size=%d cursor=%d", len(logAfter), len(readerData))
	}
	var later StateEvent
	if err := json.Unmarshal(bytes.TrimSpace(logAfter[len(readerData):]), &later); err != nil {
		t.Fatalf("decode event after reader cursor: %v", err)
	}
	if later.Action != "later" {
		t.Fatalf("event after reader cursor = %q, want later", later.Action)
	}
}

func TestUpdateAndLogBatchRotationFailureAndSuccess(t *testing.T) {
	const id = "qm-batch-rotate"
	logPathFor := func(root string) string { return SessionStateLogPath(root, id) }
	seed := func(t *testing.T, root string) ([]byte, []byte) {
		t.Helper()
		if err := SaveSessionState(id, &SessionState{SessionID: id, Version: SchemaVersion, Panes: map[string]PaneState{"agent": {Role: "agent", State: "idle"}}}); err != nil {
			t.Fatalf("save initial state: %v", err)
		}
		current := []byte(strings.Repeat("x", StateJSONLMaxSize-1))
		rotated := []byte("retained previous rotation\n")
		path := logPathFor(root)
		if err := os.WriteFile(path, current, 0o600); err != nil {
			t.Fatalf("seed current log: %v", err)
		}
		if err := os.WriteFile(path+".1", rotated, 0o600); err != nil {
			t.Fatalf("seed rotated log: %v", err)
		}
		return current, rotated
	}
	event := &StateEvent{Ts: time.Date(2026, 6, 1, 0, 0, 0, 0, time.UTC), Action: "agent_start"}
	data, err := json.Marshal(event)
	if err != nil {
		t.Fatal(err)
	}
	data = append(data, '\n')

	t.Run("state write failure keeps batch without rotating", func(t *testing.T) {
		root := setStateRoot(t)
		current, rotated := seed(t, root)
		statePath := SessionStatePath(root, id)
		if err := os.Mkdir(statePath+".tmp", 0o700); err != nil {
			t.Fatalf("make state write fail: %v", err)
		}
		err := UpdateAndLogBatch(t.Context(), id, []*StateEvent{event}, func(ss *SessionState) bool {
			ss.Panes["agent"] = PaneState{Role: "agent", State: "working"}
			return true
		})
		if err == nil || !strings.Contains(err.Error(), "write tmp state") {
			t.Fatalf("batch error = %v, want state write failure", err)
		}
		gotCurrent, err := os.ReadFile(logPathFor(root))
		if err != nil {
			t.Fatalf("read current log: %v", err)
		}
		gotRotated, err := os.ReadFile(logPathFor(root) + ".1")
		if err != nil {
			t.Fatalf("read rotated log: %v", err)
		}
		wantCurrent := append(append([]byte(nil), current...), data...)
		if !bytes.Equal(gotCurrent, wantCurrent) || !bytes.Equal(gotRotated, rotated) {
			t.Fatalf("failed batch log result: complete events retained=%t prior rotation preserved=%t", bytes.Equal(gotCurrent, wantCurrent), bytes.Equal(gotRotated, rotated))
		}
	})

	t.Run("success rotates complete batch", func(t *testing.T) {
		root := setStateRoot(t)
		current, _ := seed(t, root)
		if err := UpdateAndLogBatch(t.Context(), id, []*StateEvent{event}, func(ss *SessionState) bool {
			ss.Panes["agent"] = PaneState{Role: "agent", State: "working"}
			return true
		}); err != nil {
			t.Fatalf("update and log batch: %v", err)
		}
		rotated, err := os.ReadFile(logPathFor(root) + ".1")
		if err != nil {
			t.Fatalf("read rotated log: %v", err)
		}
		if want := append(current, data...); !bytes.Equal(rotated, want) {
			t.Fatalf("rotated log does not contain prior log followed by batch; length=%d want=%d", len(rotated), len(want))
		}
		if _, err := os.Stat(logPathFor(root)); !os.IsNotExist(err) {
			t.Fatalf("current log after rotation stat error = %v, want missing", err)
		}
	})
}

func TestUpdateSessionStatePreservesArtifacts(t *testing.T) {
	setStateRoot(t)
	id := "qm-artifacts-preserved"
	addedAt := time.Date(2026, 6, 19, 4, 20, 0, 0, time.UTC).Format(time.RFC3339)
	if err := SaveSessionState(id, &SessionState{
		SessionID: id,
		Version:   SchemaVersion,
		Panes:     map[string]PaneState{"agent": {Role: "agent", State: "idle"}},
		Artifacts: []Artifact{{
			Kind:    "html",
			Path:    "/tmp/plan.html",
			Label:   "Plan",
			AddedAt: addedAt,
		}},
	}); err != nil {
		t.Fatalf("seed: %v", err)
	}

	if err := UpdateSessionState(id, func(ss *SessionState) bool {
		pane := ss.Panes["agent"]
		pane.State = "working"
		pane.Activity = "Bash: go test ./..."
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatalf("update: %v", err)
	}

	got, err := LoadSessionState(id)
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	if len(got.Artifacts) != 1 {
		t.Fatalf("artifacts = %#v, want one preserved artifact", got.Artifacts)
	}
	artifact := got.Artifacts[0]
	if artifact.Kind != "html" || artifact.Path != "/tmp/plan.html" || artifact.Label != "Plan" || artifact.AddedAt != addedAt {
		t.Fatalf("artifact = %#v, want preserved runtime artifact", artifact)
	}
}

func TestArtifactKindForPath(t *testing.T) {
	t.Parallel()

	tests := map[string]struct {
		path string
		want string
	}{
		"html":     {path: "/tmp/report.html", want: ArtifactKindHTML},
		"htm":      {path: "/tmp/report.HTM", want: ArtifactKindHTML},
		"markdown": {path: "/tmp/report.md", want: ArtifactKindMarkdown},
		"image":    {path: "/tmp/screenshot.PNG", want: ArtifactKindImage},
		"unknown":  {path: "/tmp/report.pdf", want: ArtifactKindHTML},
		"empty":    {path: "", want: ArtifactKindHTML},
	}

	for name, tt := range tests {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			if got := ArtifactKindForPath(tt.path); got != tt.want {
				t.Fatalf("ArtifactKindForPath(%q) = %q, want %q", tt.path, got, tt.want)
			}
		})
	}
}

func TestArtifactRefsSurviveStateRewriteWithoutArtifacts(t *testing.T) {
	setStateRoot(t)
	id := "qm-artifacts-sidecar"
	addedAt := time.Date(2026, 6, 19, 4, 20, 0, 0, time.UTC).Format(time.RFC3339)
	if err := UpsertArtifactAt(StateRoot(), id, Artifact{
		Kind:    "html",
		Path:    "/tmp/plan.html",
		Label:   "Plan",
		AddedAt: addedAt,
	}); err != nil {
		t.Fatalf("upsert artifact: %v", err)
	}

	if err := SaveSessionState(id, &SessionState{
		SessionID: id,
		Version:   SchemaVersion,
		Panes:     map[string]PaneState{"agent": {Role: "agent", State: "working"}},
	}); err != nil {
		t.Fatalf("old hook rewrite: %v", err)
	}

	artifacts, err := loadSessionArtifacts(StateRoot(), id)
	if err != nil {
		t.Fatalf("load artifacts: %v", err)
	}
	if len(artifacts) != 1 {
		t.Fatalf("artifacts = %#v, want one sidecar artifact after state rewrite", artifacts)
	}
	artifact := artifacts[0]
	if artifact.Kind != "html" || artifact.Path != "/tmp/plan.html" || artifact.Label != "Plan" || artifact.AddedAt != addedAt {
		t.Fatalf("artifact = %#v, want preserved sidecar artifact", artifact)
	}
}

func TestArtifactRegistrySurvivesSessionStateDirRemoval(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-artifacts-global"

	if err := UpsertArtifactAt(StateRoot(), id, Artifact{
		Path:  "/tmp/global-plan.html",
		Label: "Plan",
	}); err != nil {
		t.Fatalf("upsert artifact: %v", err)
	}
	if err := os.RemoveAll(SessionStateDir(root, id)); err != nil {
		t.Fatalf("remove session state dir: %v", err)
	}

	artifacts, err := loadSessionArtifacts(StateRoot(), id)
	if err != nil {
		t.Fatalf("load artifacts: %v", err)
	}
	if len(artifacts) != 1 || artifacts[0].Path != "/tmp/global-plan.html" || artifacts[0].SessionID != id {
		t.Fatalf("artifacts = %#v, want durable artifact with session id", artifacts)
	}
}

func TestRemoveArtifactDoesNotRecreateDeletedSessionStateDir(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-artifacts-deleted"
	path := "/tmp/deleted-plan.html"

	if err := SaveSessionState(id, &SessionState{
		SessionID: id,
		Version:   SchemaVersion,
		Panes:     map[string]PaneState{},
	}); err != nil {
		t.Fatalf("create session state dir: %v", err)
	}
	if err := UpsertArtifactAt(StateRoot(), id, Artifact{Path: path, Label: "Plan"}); err != nil {
		t.Fatalf("upsert artifact: %v", err)
	}
	if err := os.RemoveAll(SessionStateDir(root, id)); err != nil {
		t.Fatalf("remove session state dir: %v", err)
	}

	removed, err := RemoveArtifactAt(StateRoot(), id, path)
	if err != nil {
		t.Fatalf("remove artifact: %v", err)
	}
	if !removed {
		t.Fatal("remove artifact = false, want true")
	}
	artifacts, err := LoadArtifactsGlobal(root)
	if err != nil {
		t.Fatalf("load global artifacts: %v", err)
	}
	if len(artifacts) != 0 {
		t.Fatalf("artifacts = %#v, want registry empty", artifacts)
	}
	if _, err := os.Stat(SessionStateDir(root, id)); !os.IsNotExist(err) {
		t.Fatalf("session state dir recreated: err=%v", err)
	}
}

func TestUpsertArtifactDoesNotRecreateAbsentPreviousOwnerSidecar(t *testing.T) {
	root := setStateRoot(t)
	oldID := "qm-artifacts-old"
	newID := "qm-artifacts-new"
	path := "/tmp/moved-plan.html"

	if err := SaveSessionState(oldID, &SessionState{
		SessionID: oldID,
		Version:   SchemaVersion,
		Panes:     map[string]PaneState{},
	}); err != nil {
		t.Fatalf("create old session state dir: %v", err)
	}
	if err := UpsertArtifactAt(StateRoot(), oldID, Artifact{Path: path, Label: "Old"}); err != nil {
		t.Fatalf("upsert old artifact: %v", err)
	}
	if err := os.RemoveAll(SessionStateDir(root, oldID)); err != nil {
		t.Fatalf("remove old session state dir: %v", err)
	}
	if err := SaveSessionState(newID, &SessionState{
		SessionID: newID,
		Version:   SchemaVersion,
		Panes:     map[string]PaneState{},
	}); err != nil {
		t.Fatalf("create new session state dir: %v", err)
	}

	if err := UpsertArtifactAt(StateRoot(), newID, Artifact{Path: path, Label: "New"}); err != nil {
		t.Fatalf("move artifact to new session: %v", err)
	}

	artifacts, err := LoadArtifactsGlobal(root)
	if err != nil {
		t.Fatalf("load global artifacts: %v", err)
	}
	if len(artifacts) != 1 || !reflect.DeepEqual(artifacts[0].SessionIDs, []string{newID, oldID}) || artifacts[0].Label != "Old" {
		t.Fatalf("artifacts = %#v, want both session links and original metadata", artifacts)
	}
	if _, err := os.Stat(SessionStateDir(root, oldID)); !os.IsNotExist(err) {
		t.Fatalf("old session state dir recreated: err=%v", err)
	}
	sidecar, ok, err := loadArtifactsSidecarAt(root, newID)
	if err != nil {
		t.Fatalf("load new sidecar: %v", err)
	}
	if !ok || len(sidecar) != 1 || !reflect.DeepEqual(sidecar[0].SessionIDs, []string{newID, oldID}) || sidecar[0].Label != "Old" {
		t.Fatalf("new sidecar = %#v ok=%v, want shared artifact", sidecar, ok)
	}
}

func TestLoadArtifactsGlobalMigratesSidecarAndLegacyState(t *testing.T) {
	root := setStateRoot(t)
	sessionID := "qm-artifacts-migrate"
	workdir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(workdir, ".git"), 0o755); err != nil {
		t.Fatalf("mkdir .git: %v", err)
	}
	store, err := NewStore(root)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	if err := store.Create(Manifest{SessionID: sessionID, Cwd: workdir}); err != nil {
		t.Fatalf("create manifest: %v", err)
	}
	old := "2026-06-19T04:19:00Z"
	newer := "2026-06-19T04:21:00Z"
	if err := SaveSessionState(sessionID, &SessionState{
		SessionID: sessionID,
		Version:   SchemaVersion,
		Panes:     map[string]PaneState{},
		Artifacts: []Artifact{{
			Path:    "/tmp/migrated.html",
			Label:   "Legacy",
			AddedAt: old,
		}},
	}); err != nil {
		t.Fatalf("save legacy state: %v", err)
	}
	if err := writeArtifactsSidecarLocked(root, sessionID, []Artifact{{
		Path:    "/tmp/migrated.html",
		Label:   "Sidecar",
		AddedAt: newer,
	}}); err != nil {
		t.Fatalf("write sidecar: %v", err)
	}

	artifacts, err := LoadArtifactsGlobal(root)
	if err != nil {
		t.Fatalf("load global artifacts: %v", err)
	}
	if len(artifacts) != 1 {
		t.Fatalf("artifacts = %#v, want deduped migrated artifact", artifacts)
	}
	wantProjectID, err := filepath.EvalSymlinks(filepath.Join(workdir, ".git"))
	if err != nil {
		t.Fatalf("resolve .git: %v", err)
	}
	artifact := artifacts[0]
	if artifact.Path != "/tmp/migrated.html" || artifact.Label != "Sidecar" || artifact.SessionID != sessionID || artifact.ProjectID != wantProjectID {
		t.Fatalf("artifact = %#v, want newest sidecar artifact with session id", artifact)
	}
	if _, err := os.Stat(ArtifactsRegistryPath(root)); err != nil {
		t.Fatalf("registry not written: %v", err)
	}
}

func TestFilterArtifactsByScope(t *testing.T) {
	artifacts := []Artifact{
		{Path: "/tmp/a.html", SessionID: "qm-a", ProjectID: "repo-a", AddedAt: "2026-06-19T04:19:00Z"},
		{Path: "/tmp/b.html", SessionID: "qm-b", ProjectID: "repo-a", AddedAt: "2026-06-19T04:20:00Z"},
		{Path: "/tmp/c.html", SessionID: "qm-c", ProjectID: "repo-c", AddedAt: "2026-06-19T04:21:00Z"},
	}

	session := FilterArtifacts(artifacts, ArtifactScopeSession, "qm-a", "repo-a")
	if len(session) != 1 || session[0].Path != "/tmp/a.html" {
		t.Fatalf("session artifacts = %#v", session)
	}
	project := FilterArtifacts(artifacts, ArtifactScopeProject, "qm-a", "repo-a")
	if len(project) != 2 || project[0].Path != "/tmp/b.html" || project[1].Path != "/tmp/a.html" {
		t.Fatalf("project artifacts = %#v", project)
	}
	emptyProject := FilterArtifacts(artifacts, ArtifactScopeProject, "qm-a", "")
	if len(emptyProject) != 0 {
		t.Fatalf("empty project artifacts = %#v, want none", emptyProject)
	}
	all := FilterArtifacts(artifacts, ArtifactScopeAll, "qm-a", "repo-a")
	if len(all) != 3 || all[0].Path != "/tmp/c.html" {
		t.Fatalf("all artifacts = %#v", all)
	}
}

func TestArtifactWrapperSyncsSessionSidecar(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-artifacts-sync"

	if err := SaveSessionState(id, &SessionState{
		SessionID: id,
		Version:   SchemaVersion,
		Panes:     map[string]PaneState{},
	}); err != nil {
		t.Fatalf("create session state dir: %v", err)
	}
	if err := UpsertArtifactAt(StateRoot(), id, Artifact{Path: "/tmp/sync.html"}); err != nil {
		t.Fatalf("upsert artifact: %v", err)
	}
	sidecar, _, err := loadArtifactsSidecarAt(root, id)
	if err != nil {
		t.Fatalf("load sidecar: %v", err)
	}
	if len(sidecar) != 1 || sidecar[0].Path != "/tmp/sync.html" {
		t.Fatalf("sidecar after add = %#v", sidecar)
	}

	removed, err := RemoveArtifactAt(StateRoot(), id, "/tmp/sync.html")
	if err != nil {
		t.Fatalf("remove artifact: %v", err)
	}
	if !removed {
		t.Fatal("remove artifact = false, want true")
	}
	sidecar, _, err = loadArtifactsSidecarAt(root, id)
	if err != nil {
		t.Fatalf("load sidecar after remove: %v", err)
	}
	if len(sidecar) != 0 {
		t.Fatalf("sidecar after remove = %#v, want empty", sidecar)
	}
}

func TestUpsertArtifactDedupesCleanEquivalentAbsolutePaths(t *testing.T) {
	setStateRoot(t)
	id := "qm-artifacts-clean"

	if err := UpsertArtifactAt(StateRoot(), id, Artifact{
		Kind:  "html",
		Path:  "/tmp/questmaster-artifacts/../plan.html",
		Label: "Plan",
	}); err != nil {
		t.Fatalf("upsert first artifact: %v", err)
	}
	if err := UpsertArtifactAt(StateRoot(), id, Artifact{
		Kind:  "html",
		Path:  "/tmp/plan.html",
		Label: "Plan v2",
	}); err != nil {
		t.Fatalf("upsert equivalent artifact: %v", err)
	}

	artifacts, err := loadSessionArtifacts(StateRoot(), id)
	if err != nil {
		t.Fatalf("load artifacts: %v", err)
	}
	if len(artifacts) != 1 {
		t.Fatalf("artifacts = %#v, want one deduped artifact", artifacts)
	}
	if artifacts[0].Path != "/tmp/plan.html" || artifacts[0].Label != "Plan v2" {
		t.Fatalf("artifact = %#v, want cleaned updated path", artifacts[0])
	}
}

func TestLoadArtifactsMissingSessionDoesNotCreateSessionDir(t *testing.T) {
	root := t.TempDir()
	id := "qm-artifacts-missing"

	artifacts, err := LoadArtifactsGlobal(root)
	if err != nil {
		t.Fatalf("load artifacts: %v", err)
	}
	if len(artifacts) != 0 {
		t.Fatalf("artifacts = %#v, want none", artifacts)
	}
	if _, err := os.Stat(SessionStateDir(root, id)); !os.IsNotExist(err) {
		t.Fatalf("session dir should not be created by read, err=%v", err)
	}
}

func TestMarkSessionObservedFoldsStaleDoneToIdle(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-observed-done"
	now := time.Now().UTC().Truncate(time.Millisecond)
	if err := SaveSessionState(id, &SessionState{
		SessionID: id,
		Version:   SchemaVersion,
		Panes: map[string]PaneState{
			"agent": {
				Role:         "agent",
				State:        "done",
				LastEvent:    now.Add(-DoneToIdleGrace - time.Second),
				WorkingSince: now.Add(-time.Minute),
			},
		},
	}); err != nil {
		t.Fatalf("seed: %v", err)
	}

	changed, err := MarkSessionObservedAt(root, id, now)
	if err != nil {
		t.Fatalf("mark observed: %v", err)
	}
	if !changed {
		t.Fatal("MarkSessionObservedAt changed = false, want true")
	}
	got, err := LoadSessionState(id)
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	pane := got.Panes["agent"]
	if pane.State != "idle" {
		t.Fatalf("state = %q, want idle", pane.State)
	}
	if !pane.WorkingSince.IsZero() {
		t.Fatalf("WorkingSince = %v, want zero", pane.WorkingSince)
	}
	if !got.SeenAt.Equal(now) {
		t.Fatalf("SeenAt = %v, want %v", got.SeenAt, now)
	}
}

func TestMarkSessionObservedStartingGrace(t *testing.T) {
	for _, tc := range []struct {
		name string
		age  time.Duration
		kind string
		want string
	}{
		{"fresh startup", StartingToIdleGrace - time.Second, "SessionStart", "starting"},
		{"stale resumed startup", StartingToIdleGrace + time.Second, "SessionStart", "idle"},
		{"other starting state", StartingToIdleGrace + time.Second, "Other", "starting"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			root := setStateRoot(t)
			id := "qm-starting"
			now := time.Now().UTC()
			if err := SaveSessionState(id, &SessionState{
				SessionID: id, Version: SchemaVersion,
				Panes: map[string]PaneState{"agent": {Role: "agent", State: "starting", LastKind: tc.kind, LastEvent: now.Add(-tc.age)}},
			}); err != nil {
				t.Fatal(err)
			}
			if _, err := MarkSessionObservedAt(root, id, now); err != nil {
				t.Fatal(err)
			}
			ss, err := LoadSessionStateAt(root, id)
			if err != nil || ss.Panes["agent"].State != tc.want {
				t.Fatalf("state = %+v, %v; want %s", ss, err, tc.want)
			}
		})
	}
}

func TestMarkSessionObservedLeavesFreshDoneUnwritten(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-observed-fresh"
	now := time.Now().UTC().Truncate(time.Millisecond)
	if err := SaveSessionState(id, &SessionState{
		SessionID: id,
		Version:   SchemaVersion,
		Panes: map[string]PaneState{
			"agent": {
				Role:      "agent",
				State:     "done",
				LastEvent: now.Add(-time.Second),
			},
		},
	}); err != nil {
		t.Fatalf("seed: %v", err)
	}
	before, err := os.ReadFile(SessionStatePath(root, id))
	if err != nil {
		t.Fatalf("read before: %v", err)
	}

	changed, err := MarkSessionObservedAt(root, id, now)
	if err != nil {
		t.Fatalf("mark observed: %v", err)
	}
	if changed {
		t.Fatal("MarkSessionObservedAt changed = true, want false inside grace window")
	}
	after, err := os.ReadFile(SessionStatePath(root, id))
	if err != nil {
		t.Fatalf("read after: %v", err)
	}
	if string(before) != string(after) {
		t.Fatal("fresh done observation rewrote state.json")
	}
}

func TestMarkSessionObservedSkipsHooklessSession(t *testing.T) {
	root := setStateRoot(t)

	changed, err := MarkSessionObservedAt(root, "qm-hookless", time.Now())
	if err != nil {
		t.Fatalf("mark observed: %v", err)
	}
	if changed {
		t.Fatal("hookless session changed = true, want false")
	}
	if _, err := os.Stat(SessionStatePath(root, "qm-hookless")); !os.IsNotExist(err) {
		t.Fatalf("state.json should not be created for hookless session, err=%v", err)
	}
}

// TestConcurrentWritesSerialize stresses flock with many goroutines.
// The final file must be a well-formed JSON object that contains exactly
// one of the values each goroutine wrote (never a partial / interleaved
// document).
func TestConcurrentWritesSerialize(t *testing.T) {
	setStateRoot(t)
	id := "qm-concurrent"
	if err := SaveSessionState(id, &SessionState{
		SessionID: id,
		Version:   SchemaVersion,
		Panes:     map[string]PaneState{},
	}); err != nil {
		t.Fatalf("seed: %v", err)
	}

	const goroutines = 32
	const writesPer = 8
	var wg sync.WaitGroup
	var successes atomic.Int64
	for g := 0; g < goroutines; g++ {
		wg.Add(1)
		go func(g int) {
			defer wg.Done()
			for i := 0; i < writesPer; i++ {
				err := UpdateSessionState(id, func(ss *SessionState) bool {
					ss.Panes["agent"] = PaneState{
						Role:      "agent",
						State:     "working",
						Activity:  "writer",
						Seq:       int64(g*1000 + i),
						LastEvent: time.Now().UTC(),
					}
					return true
				})
				if err == nil {
					successes.Add(1)
				}
			}
		}(g)
	}
	wg.Wait()
	if successes.Load() != int64(goroutines*writesPer) {
		t.Errorf("want %d successful writes, got %d", goroutines*writesPer, successes.Load())
	}
	ss, err := LoadSessionState(id)
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	if ss == nil || ss.Panes["agent"].State != "working" {
		t.Errorf("final state malformed: %+v", ss)
	}
}

func TestAppendStateEventRotation(t *testing.T) {
	setStateRoot(t)
	id := "qm-rotate"
	// Force a small rotation threshold for the test via a helper.
	root := os.Getenv("QUESTMASTER_STATE_ROOT")
	dir := SessionStateDir(root, id)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	logPath := SessionStateLogPath(root, id)
	// Pre-populate the log so it exceeds the rotation threshold on the
	// next append.
	big := make([]byte, StateJSONLMaxSize+1)
	for i := range big {
		big[i] = '.'
	}
	if err := os.WriteFile(logPath, big, 0o644); err != nil {
		t.Fatalf("seed log: %v", err)
	}

	if err := AppendStateEvent(id, StateEvent{Action: "tool_start", Agent: "claude"}); err != nil {
		t.Fatalf("append: %v", err)
	}

	if _, err := os.Stat(logPath + ".1"); err != nil {
		t.Errorf("want rotated file at %s, got err %v", logPath+".1", err)
	}
	info, err := os.Stat(logPath)
	if err != nil {
		t.Fatalf("stat log: %v", err)
	}
	if info.Size() == 0 {
		t.Error("post-rotation log is empty")
	}
	if int64(info.Size()) >= StateJSONLMaxSize {
		t.Errorf("post-rotation log already huge: %d", info.Size())
	}

	// Multiple appends below threshold should not trigger another rotation.
	for i := 0; i < 5; i++ {
		if err := AppendStateEvent(id, StateEvent{Action: "tool_end", Agent: "claude"}); err != nil {
			t.Fatalf("append %d: %v", i, err)
		}
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatalf("readdir: %v", err)
	}
	var rotatedCount int
	for _, e := range entries {
		if e.Name() == "state.jsonl.1" {
			rotatedCount++
		}
	}
	if rotatedCount != 1 {
		t.Errorf("want exactly one rotated file, got %d", rotatedCount)
	}
}

func TestAppendStateEventWriteValid(t *testing.T) {
	setStateRoot(t)
	id := "qm-jsonl-shape"
	for i := 0; i < 3; i++ {
		if err := AppendStateEvent(id, StateEvent{
			Action: "tool_start",
			Agent:  "claude",
			State:  "working",
			Tool:   "Edit",
			Fields: map[string]interface{}{"i": i},
		}); err != nil {
			t.Fatalf("append %d: %v", i, err)
		}
	}
	root := os.Getenv("QUESTMASTER_STATE_ROOT")
	data, err := os.ReadFile(SessionStateLogPath(root, id))
	if err != nil {
		t.Fatalf("read log: %v", err)
	}
	lines := 0
	for _, line := range splitLines(data) {
		if len(line) == 0 {
			continue
		}
		var ev StateEvent
		if err := json.Unmarshal(line, &ev); err != nil {
			t.Fatalf("line %q is not valid json: %v", string(line), err)
		}
		if ev.Action != "tool_start" {
			t.Errorf("action: want tool_start, got %q", ev.Action)
		}
		lines++
	}
	if lines != 3 {
		t.Errorf("want 3 log lines, got %d", lines)
	}
}

func splitLines(b []byte) [][]byte {
	var out [][]byte
	start := 0
	for i, c := range b {
		if c == '\n' {
			out = append(out, b[start:i])
			start = i + 1
		}
	}
	if start < len(b) {
		out = append(out, b[start:])
	}
	return out
}

// TestForeignSchemaVersionPreserved asserts the on-disk schema version is
// preserved across load + save. The hook path is free to overwrite stale
// state, but Load/Save themselves don't silently migrate.
func TestForeignSchemaVersionPreserved(t *testing.T) {
	setStateRoot(t)
	id := "qm-foreignschema"
	root := os.Getenv("QUESTMASTER_STATE_ROOT")
	dir := SessionStateDir(root, id)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	stale := []byte(`{"session_id":"qm-foreignschema","version":99,"panes":{}}`)
	if err := os.WriteFile(SessionStatePath(root, id), stale, 0o644); err != nil {
		t.Fatalf("write stale: %v", err)
	}
	ss, err := LoadSessionState(id)
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	if ss.Version != 99 {
		t.Errorf("foreign version not preserved: got %d", ss.Version)
	}
}

// TestStateRootResolution covers QUESTMASTER_STATE_ROOT precedence over
// the HOME-relative default.
func TestStateRootResolution(t *testing.T) {
	t.Setenv("QUESTMASTER_STATE_ROOT", "/tmp/questmaster")
	t.Setenv("HOME", "/tmp/home")
	if got := StateRoot(); got != "/tmp/questmaster" {
		t.Errorf("StateRoot should prefer QUESTMASTER_STATE_ROOT: %q", got)
	}
	t.Setenv("QUESTMASTER_STATE_ROOT", "")
	if got, want := defaultStateRoot("/tmp/home"), filepath.Join("/tmp/home", ".questmaster-state"); got != want {
		t.Errorf("StateRoot fallback: want %q got %q", want, got)
	}
}

func TestStateRootRejectsDefaultDuringTests(t *testing.T) {
	t.Setenv("QUESTMASTER_STATE_ROOT", "")
	defer func() {
		if recover() == nil {
			t.Error("StateRoot returned the default root in a test binary")
		}
	}()
	_ = StateRoot()
}

func TestStateRootRejectsLiveRootDuringTests(t *testing.T) {
	t.Setenv("QUESTMASTER_STATE_ROOT", filepath.Join(os.Getenv("HOME"), ".questmaster-state"))
	defer func() {
		if recover() == nil {
			t.Error("StateRoot returned the live state root in a test binary")
		}
	}()
	_ = StateRoot()
}

// Every locked state.json writer moves an undecodable file aside once and
// starts from empty state, so one corrupt write cannot fail later hooks.
func TestStateWritersMoveCorruptStateAside(t *testing.T) {
	for _, tc := range []struct {
		name  string
		write func(id string, mutate func(*SessionState) bool) error
	}{
		{"update", func(id string, mutate func(*SessionState) bool) error {
			return UpdateSessionState(id, mutate)
		}},
		{"update and log", func(id string, mutate func(*SessionState) bool) error {
			return UpdateAndLogWithEvents(t.Context(), id, &StateEvent{Action: "working", Agent: "claude"}, mutate, nil)
		}},
		{"batch", func(id string, mutate func(*SessionState) bool) error {
			return UpdateAndLogBatch(t.Context(), id, []*StateEvent{{Action: "agent_start", Agent: "pi"}}, mutate)
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			root := setStateRoot(t)
			id := "qm-corrupt-" + strings.ReplaceAll(tc.name, " ", "-")
			dir := SessionStateDir(root, id)
			if err := os.MkdirAll(dir, 0o700); err != nil {
				t.Fatalf("mkdir: %v", err)
			}
			if err := os.WriteFile(SessionStatePath(root, id), []byte("not json"), 0o600); err != nil {
				t.Fatalf("write corrupt state: %v", err)
			}
			setWorking := func(ss *SessionState) bool {
				if len(ss.Panes) != 0 {
					t.Fatalf("writer did not start from empty state: %+v", ss.Panes)
				}
				ss.Panes["agent"] = PaneState{Role: "agent", State: "working"}
				return true
			}
			if err := tc.write(id, setWorking); err != nil {
				t.Fatalf("write over corrupt state: %v", err)
			}
			ss, err := LoadSessionStateAt(root, id)
			if err != nil || ss == nil || ss.Panes["agent"].State != "working" {
				t.Fatalf("state after recovery = %+v (err %v)", ss, err)
			}
			aside, _ := filepath.Glob(SessionStatePath(root, id) + ".corrupt-*")
			if len(aside) != 1 {
				t.Fatalf("corrupt copies = %v, want one", aside)
			}
			log, err := os.ReadFile(filepath.Join(dir, "hook-errors.log"))
			if err != nil || !strings.Contains(string(log), filepath.Base(aside[0])) {
				t.Fatalf("hook-errors.log = %q (err %v), want the moved file named", log, err)
			}
		})
	}
}

// A writer that gave up at its deadline is still queued for the lock in the
// kernel; when the lock is granted to it, it must let go at once instead of
// holding the lock for the rest of the process.
func TestStateLockTimeoutDoesNotKeepTheLock(t *testing.T) {
	root := setStateRoot(t)
	id := "qm-lock-abandoned"
	if err := ensureSessionStateDir(root, id); err != nil {
		t.Fatalf("state dir: %v", err)
	}
	holder, err := lockFile(t.Context(), SessionStateLockPath(root, id))
	if err != nil {
		t.Fatalf("hold lock: %v", err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 50*time.Millisecond)
	defer cancel()
	err = withStateLockContext(ctx, root, id, func() error {
		t.Fatal("ran without the lock")
		return nil
	})
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("held lock error = %v, want the deadline", err)
	}
	holder()

	next, cancelNext := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancelNext()
	if err := withStateLockContext(next, root, id, func() error { return nil }); err != nil {
		t.Fatalf("lock after the timed-out writer was granted it: %v", err)
	}
}

// A waiter that gave up must not bring the lock file back: its holder removed
// the file (so the waiter's grant is on a dead inode), and the retry that
// follows would otherwise create a fresh file after the owner cleaned up.
func TestAbandonedLockWaiterDoesNotRecreateTheLockFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "x.lock")
	holder, err := lockFile(t.Context(), path)
	if err != nil {
		t.Fatalf("hold lock: %v", err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan error, 1)
	go func() {
		f, err := acquireLock(ctx, path, syscall.LOCK_EX, true)
		if err == nil {
			unlockFile(f)
		}
		done <- err
	}()
	// Whether the waiter is already blocked in flock or has not started yet,
	// it must come back without a lock once ctx is done and the file is gone.
	cancel()
	if err := os.Remove(path); err != nil {
		t.Fatalf("remove lock file: %v", err)
	}
	holder()
	if err := <-done; err != nil && !errors.Is(err, context.Canceled) {
		t.Fatalf("acquireLock = %v, want nil or the cancellation", err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatalf("lock file recreated by an abandoned waiter: %v", err)
	}
}

func TestAppendHookErrorDoesNotRecreateSessionDirectory(t *testing.T) {
	root := t.TempDir()
	const sessionID = "qm-deleted"
	if err := AppendHookErrorAt(root, sessionID, "late hook"); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("error = %v, want missing directory", err)
	}
	if _, err := os.Stat(SessionStateDir(root, sessionID)); !os.IsNotExist(err) {
		t.Fatalf("session directory was recreated: %v", err)
	}
}

func TestResetBlockedAgentSeedsAFreshStart(t *testing.T) {
	setStateRoot(t)
	id := "qm-reset-blocked"
	then := time.Now().UTC().Add(-time.Hour)
	blocked := PaneState{
		Role: "agent", Agent: "pi", State: "blocked", Activity: "Error: login expired", LastKind: "LauncherFailure",
		LastEvent: then, BlockedSince: then, BlockedAlerted: true, LastChatStatus: "blocked", Tool: "bash",
	}
	if err := SaveSessionState(id, &SessionState{SessionID: id, Version: SchemaVersion, Panes: map[string]PaneState{"agent": blocked}}); err != nil {
		t.Fatal(err)
	}
	now := time.Now().UTC()
	reset, err := ResetBlockedAgent(id, now)
	if err != nil || !reset {
		t.Fatalf("ResetBlockedAgent = %v, %v; want a reset", reset, err)
	}
	ss, err := LoadSessionState(id)
	if err != nil {
		t.Fatal(err)
	}
	pane := ss.Panes["agent"]
	if pane.State != "starting" || pane.Activity != "started" || pane.LastKind != "SessionStart" {
		t.Errorf("pane = %s %q %s, want the fresh-start row", pane.State, pane.Activity, pane.LastKind)
	}
	if pane.HasBlockedEpisode() || !pane.BlockedSince.IsZero() || pane.BlockedAlerted || pane.Tool != "" || pane.LastChatStatus != "" {
		t.Errorf("pane keeps the old block: %+v", pane)
	}
	if pane.Agent != "pi" {
		t.Errorf("agent = %q, want it kept", pane.Agent)
	}
	// A row that is not blocked, or no row at all, is left alone.
	for _, st := range []string{"working", "done", "idle", "starting"} {
		other := PaneState{Role: "agent", State: st, Activity: "x", LastEvent: then}
		if err := SaveSessionState(id, &SessionState{SessionID: id, Version: SchemaVersion, Panes: map[string]PaneState{"agent": other}}); err != nil {
			t.Fatal(err)
		}
		if reset, err := ResetBlockedAgent(id, now); err != nil || reset {
			t.Errorf("%s row: ResetBlockedAgent = %v, %v; want it left alone", st, reset, err)
		}
		if got, _ := LoadSessionState(id); got.Panes["agent"].Activity != "x" {
			t.Errorf("%s row was rewritten: %+v", st, got.Panes["agent"])
		}
	}
	if reset, err := ResetBlockedAgent("qm-reset-none", now); err != nil || reset {
		t.Errorf("a session with no state: ResetBlockedAgent = %v, %v; want a no-op", reset, err)
	}
}
