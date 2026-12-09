//go:build linux || darwin

package serve

import (
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func conversationRequest(sessionID string, limit int) Request {
	data, _ := json.Marshal(map[string]any{"session_id": sessionID, "limit": limit})
	return Request{ID: json.RawMessage(`"conversation"`), Method: "conversation", Data: data}
}

func TestConversationServesEntriesAndRowSignalMoves(t *testing.T) {
	env := seedServeFixture(t)
	snapshotter := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	srv := &Server{Snapshotter: snapshotter}

	resp := srv.HandleRequest(t.Context(), conversationRequest("qm-demo", 0))
	if resp.OK == nil || !*resp.OK {
		t.Fatalf("conversation with none yet: %s", resp.Error)
	}
	data, _ := json.Marshal(resp.Data)
	if string(data) != `{"session_id":"qm-demo","entries":[]}` {
		t.Fatalf("no conversation encodes as %s", data)
	}
	tracker, err := snapshotter.TrackerForChange(Change{})
	if err != nil || tracker.Sessions[0].ConversationAt != nil {
		t.Fatalf("row before any entry = %v, %v", tracker.Sessions[0].ConversationAt, err)
	}

	first := env.now.Add(-time.Minute)
	for i, e := range []state.ConversationEntry{
		{Role: state.ConversationRoleUser, Text: "fix it\nplease", At: first},
		{Role: state.ConversationRoleAgent, Text: "done", At: first.Add(time.Second)},
	} {
		if err := state.RecordConversationAt(t.Context(), env.store.Root(), "qm-demo", e); err != nil {
			t.Fatalf("record %d: %v", i, err)
		}
	}
	tracker, err = snapshotter.TrackerForChange(Change{})
	if err != nil {
		t.Fatal(err)
	}
	row := tracker.Sessions[0].ConversationAt
	if row == nil || !row.Equal(first.Add(time.Second)) {
		t.Fatalf("row conversation_at = %v, want %v", row, first.Add(time.Second))
	}

	resp = srv.HandleRequest(t.Context(), conversationRequest("qm-demo", 0))
	got, ok := resp.Data.(ConversationResult)
	if !ok || got.SessionID != "qm-demo" || got.Truncated || len(got.Entries) != 2 ||
		got.Entries[0].Role != "user" || got.Entries[0].Text != "fix it\nplease" || got.Entries[1].Role != "agent" || !got.Entries[1].At.Equal(first.Add(time.Second)) {
		t.Fatalf("conversation = %+v", resp.Data)
	}

	resp = srv.HandleRequest(t.Context(), conversationRequest("qm-demo", 1))
	if got := resp.Data.(ConversationResult); len(got.Entries) != 1 || got.Entries[0].Role != "agent" || !got.Truncated {
		t.Fatalf("limit 1 = %+v", got)
	}
}

func TestConversationIsBounded(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })}
	for i := 0; i < state.ConversationMaxEntries+20; i++ {
		e := state.ConversationEntry{Role: state.ConversationRoleUser, Text: "m", At: env.now.Add(time.Duration(i-1000) * time.Second)}
		if err := state.RecordConversationAt(t.Context(), env.store.Root(), "qm-demo", e); err != nil {
			t.Fatal(err)
		}
	}
	got := srv.HandleRequest(t.Context(), conversationRequest("qm-demo", 10000)).Data.(ConversationResult)
	if len(got.Entries) != state.ConversationMaxEntries || !got.Truncated {
		t.Fatalf("%d entries, truncated %v; want the %d-entry cap", len(got.Entries), got.Truncated, state.ConversationMaxEntries)
	}

	big := strings.Repeat("猫", state.ConversationEntryRunes)
	for i := 0; i < 3; i++ {
		e := state.ConversationEntry{Role: state.ConversationRoleAgent, Text: big, At: env.now.Add(time.Duration(i) * time.Second)}
		if err := state.RecordConversationAt(t.Context(), env.store.Root(), "qm-demo", e); err != nil {
			t.Fatal(err)
		}
	}
	got = srv.HandleRequest(t.Context(), conversationRequest("qm-demo", 50)).Data.(ConversationResult)
	total := 0
	for _, e := range got.Entries {
		total += len([]rune(e.Text))
	}
	if total > state.ConversationMaxRunes || got.Entries[len(got.Entries)-1].Text != big {
		t.Fatalf("%d runes in %d entries, newest whole %v; want at most %d", total, len(got.Entries), got.Entries[len(got.Entries)-1].Text == big, state.ConversationMaxRunes)
	}
}

func TestConversationRefusals(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })}

	resp := srv.HandleRequest(t.Context(), conversationRequest("qm-nobody", 5))
	if resp.OK == nil || *resp.OK || resp.ErrorCode != "session_not_found" {
		t.Fatalf("unknown session = ok %v code %q error %q", resp.OK, resp.ErrorCode, resp.Error)
	}
	for _, req := range []Request{
		{Method: "conversation"},
		conversationRequest("", 5),
		conversationRequest("qm-demo", -1),
		{Method: "conversation", Data: json.RawMessage(`{"session_id":`)},
	} {
		if resp := srv.HandleRequest(t.Context(), req); resp.OK == nil || *resp.OK || resp.ErrorCode != "" {
			t.Fatalf("bad request %s = ok %v code %q", req.Data, resp.OK, resp.ErrorCode)
		}
	}
}

func TestConversationServesReceipts(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })}
	root := env.store.Root()
	at := env.now.Add(-time.Minute)
	record := func(e state.ConversationEntry) {
		t.Helper()
		if err := state.RecordConversationAt(t.Context(), root, "qm-demo", e); err != nil {
			t.Fatal(err)
		}
	}
	record(state.ConversationEntry{Role: state.ConversationRoleUser, Text: "idle", At: at})
	record(state.ConversationEntry{Role: state.ConversationRoleUser, Text: "waits", At: at.Add(time.Second), Queued: true})
	record(state.ConversationEntry{Role: state.ConversationRoleUser, Text: "taken later", At: at.Add(2 * time.Second), Queued: true})
	record(state.ConversationEntry{Role: state.ConversationRoleUser, Text: "pulled back", At: at.Add(3 * time.Second), Queued: true})
	for _, r := range []state.ConversationResolution{
		{For: at.Add(2 * time.Second), Receipt: state.ConversationReceiptTaken, At: at.Add(10 * time.Second)},
		{For: at.Add(3 * time.Second), Receipt: state.ConversationReceiptWithdrawn, At: at.Add(11 * time.Second)},
	} {
		if err := state.ResolveConversationQueued(t.Context(), root, "qm-demo", []state.ConversationResolution{r}); err != nil {
			t.Fatal(err)
		}
	}
	got := srv.HandleRequest(t.Context(), conversationRequest("qm-demo", 0)).Data.(ConversationResult)
	if len(got.Entries) != 3 {
		t.Fatalf("entries = %+v", got.Entries)
	}
	idle, waits, taken := got.Entries[0], got.Entries[1], got.Entries[2]
	if idle.Queued || idle.TakenAt == nil || !idle.TakenAt.Equal(at) {
		t.Fatalf("idle = %+v", idle)
	}
	if !waits.Queued || waits.TakenAt != nil {
		t.Fatalf("waiting = %+v", waits)
	}
	if !taken.Queued || taken.TakenAt == nil || !taken.TakenAt.Equal(at.Add(10*time.Second)) {
		t.Fatalf("taken = %+v", taken)
	}
}
