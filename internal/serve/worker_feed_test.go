//go:build linux || darwin

package serve

import (
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

func TestDecodeWorkerFeedPayloadVisibleWorkers(t *testing.T) {
	t.Parallel()

	var omitted workerFeedPayload
	if err := json.Unmarshal([]byte(`{"master_id":"qm-master"}`), &omitted); err != nil {
		t.Fatal(err)
	}
	if omitted.VisibleWorkerIDs != nil {
		t.Fatalf("omitted visible_worker_ids = %#v, want nil for the legacy all-visible default", omitted.VisibleWorkerIDs)
	}

	var explicit workerFeedPayload
	if err := json.Unmarshal([]byte(`{"master_id":"qm-master","visible_worker_ids":[]}`), &explicit); err != nil {
		t.Fatal(err)
	}
	if explicit.VisibleWorkerIDs == nil || len(explicit.VisibleWorkerIDs) != 0 {
		t.Fatalf("explicit empty visible_worker_ids = %#v, want an empty list for all-hidden workers", explicit.VisibleWorkerIDs)
	}

	var listed workerFeedPayload
	if err := json.Unmarshal([]byte(`{"master_id":"qm-master","visible_worker_ids":["qm-worker"]}`), &listed); err != nil {
		t.Fatal(err)
	}
	if len(listed.VisibleWorkerIDs) != 1 || listed.VisibleWorkerIDs[0] != "qm-worker" {
		t.Fatalf("visible_worker_ids = %#v, want qm-worker", listed.VisibleWorkerIDs)
	}
}

func TestWorkerFeedKeepsOmittedVisibilityRequestRaw(t *testing.T) {
	store := state.OpenStore(t.TempDir())
	t.Setenv("QUESTMASTER_STATE_ROOT", store.Root())
	master := state.Manifest{SessionID: "qm-master", Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}, Workers: []string{"qm-worker"}}
	if err := store.Create(master); err != nil {
		t.Fatal(err)
	}
	worker := state.Manifest{SessionID: "qm-worker", Title: "Worker"}
	worker.SetExtra("parent_session", "qm-master")
	if err := store.Create(worker); err != nil {
		t.Fatal(err)
	}
	event := state.StateEvent{
		Ts: time.Unix(1, 0),
		Fields: map[string]interface{}{
			"chat_entries": []interface{}{map[string]interface{}{"chat_kind": "status", "chat_text": "Checkpoint saved"}},
		},
	}
	if err := state.AppendStateEventAt(store.Root(), worker.SessionID, event); err != nil {
		t.Fatal(err)
	}
	server := &Server{Snapshotter: &Snapshotter{store: store}}

	raw, err := server.workerFeed(Request{Data: json.RawMessage(`{"master_id":"qm-master"}`)})
	if err != nil {
		t.Fatal(err)
	}
	legacyFeed := raw.(workerfeed.Response)
	if len(legacyFeed.Entries) != 1 || legacyFeed.Entries[0].Text != "Checkpoint saved" {
		t.Fatalf("omitted visibility feed = %#v, want the raw closed-worker status", legacyFeed.Entries)
	}

	native, err := server.workerFeed(Request{Data: json.RawMessage(`{"master_id":"qm-master","visible_worker_ids":[]}`)})
	if err != nil {
		t.Fatal(err)
	}
	nativeFeed := native.(workerfeed.Response)
	if len(nativeFeed.Entries) != 0 {
		t.Fatalf("explicit empty visibility feed = %#v, want no entries the Worker Log cannot display", nativeFeed.Entries)
	}
}

func TestWorkerFeedSendsThinkingOnlyWhenAsked(t *testing.T) {
	store := state.OpenStore(t.TempDir())
	t.Setenv("QUESTMASTER_STATE_ROOT", store.Root())
	master := state.Manifest{SessionID: "qm-master", Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}, Workers: []string{"qm-worker"}}
	if err := store.Create(master); err != nil {
		t.Fatal(err)
	}
	worker := state.Manifest{SessionID: "qm-worker", Title: "Worker"}
	worker.SetExtra("parent_session", "qm-master")
	if err := store.Create(worker); err != nil {
		t.Fatal(err)
	}
	for i, item := range []struct{ kind, text string }{
		{"say", "Checking the build."},
		{workerfeed.KindThinking, "the build may be cached"},
		{"message", "Build is clean."},
	} {
		event := state.StateEvent{Ts: time.Unix(int64(i+1), 0), Fields: map[string]interface{}{
			"chat_entries": []interface{}{map[string]interface{}{"chat_kind": item.kind, "chat_text": item.text}},
		}}
		if err := state.AppendStateEventAt(store.Root(), worker.SessionID, event); err != nil {
			t.Fatal(err)
		}
	}
	server := &Server{Snapshotter: &Snapshotter{store: store}}

	// What an app that does not ask gets is the feed it always got: no thinking, no thinking cursors.
	for name, data := range map[string]string{
		"raw":    `{"master_id":"qm-master"}`,
		"native": `{"master_id":"qm-master","visible_worker_ids":["qm-worker"]}`,
	} {
		got, err := server.workerFeed(Request{Data: json.RawMessage(data)})
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		response := got.(workerfeed.Response)
		if len(response.Entries) != 2 || response.Entries[0].Kind != "say" || response.Entries[1].Kind != "message" {
			t.Fatalf("%s feed = %#v, want the say and the message without the thinking entry", name, response.Entries)
		}
		if response.ThinkingCursors != nil {
			t.Fatalf("%s feed carries thinking cursors %#v to a caller that did not ask", name, response.ThinkingCursors)
		}
		encoded, err := json.Marshal(response)
		if err != nil || strings.Contains(string(encoded), "thinking") {
			t.Fatalf("%s feed encodes as %s (err %v), want no thinking key at all", name, encoded, err)
		}
	}

	// Asking for it adds the thinking entry, in time order, and a thinking cursor to send back.
	got, err := server.workerFeed(Request{Data: json.RawMessage(`{"master_id":"qm-master","visible_worker_ids":["qm-worker"],"include_thinking":true}`)})
	if err != nil {
		t.Fatal(err)
	}
	response := got.(workerfeed.Response)
	if len(response.Entries) != 3 || response.Entries[1].Kind != workerfeed.KindThinking || response.Entries[1].Text != "the build may be cached" {
		t.Fatalf("thinking feed = %#v, want the say, the thinking and the message in order", response.Entries)
	}
	cursor := response.ThinkingCursors["qm-worker"]
	if cursor.FileID == "" || cursor.Offset == 0 {
		t.Fatalf("thinking cursors = %#v, want a position in the thinking log", response.ThinkingCursors)
	}

	// Sent back, the cursors read nothing again; a new thought is the only entry.
	event := state.StateEvent{Ts: time.Unix(10, 0), Fields: map[string]interface{}{
		"chat_entries": []interface{}{map[string]interface{}{"chat_kind": workerfeed.KindThinking, "chat_text": "one more thought"}},
	}}
	if err := state.AppendStateEventAt(store.Root(), worker.SessionID, event); err != nil {
		t.Fatal(err)
	}
	next, err := json.Marshal(map[string]any{
		"master_id": "qm-master", "visible_worker_ids": []string{"qm-worker"}, "include_thinking": true,
		"cursors": response.Cursors, "thinking_cursors": response.ThinkingCursors,
	})
	if err != nil {
		t.Fatal(err)
	}
	again, err := server.workerFeed(Request{Data: next})
	if err != nil {
		t.Fatal(err)
	}
	entries := again.(workerfeed.Response).Entries
	if len(entries) != 1 || entries[0].Text != "one more thought" {
		t.Fatalf("incremental thinking feed = %#v, want only the new thought", entries)
	}
}
