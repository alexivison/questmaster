//go:build linux || darwin

package serve

import (
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func lastMessageRequest(sessionID string) Request {
	data, _ := json.Marshal(map[string]string{"session_id": sessionID})
	return Request{ID: json.RawMessage(`"last-message"`), Method: "last_message", Data: data}
}

func TestLastMessageServesFullTextWhileRowKeepsPreview(t *testing.T) {
	env := seedServeFixture(t)
	at := env.now.Add(-time.Second)
	full := state.CapLastMessage("Report:\n\n" + strings.Repeat("猫", 5000))
	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.LastMessage, pane.LastMessageAt = full, at
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatal(err)
	}
	snapshotter := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	srv := &Server{Snapshotter: snapshotter}

	tracker, err := snapshotter.TrackerForChange(Change{})
	if err != nil {
		t.Fatal(err)
	}
	row := tracker.Sessions[0].LastMessage
	if row == nil || len([]rune(row.Text)) != state.LastMessagePreviewRunes || !strings.HasSuffix(row.Text, "...") || !row.At.Equal(at) {
		t.Fatalf("row last message = %+v, want a %d-rune preview at %v", row, state.LastMessagePreviewRunes, at)
	}

	resp := srv.HandleRequest(t.Context(), lastMessageRequest("qm-demo"))
	if resp.OK == nil || !*resp.OK {
		t.Fatalf("last_message: %s", resp.Error)
	}
	got, ok := resp.Data.(LastMessageResult)
	if !ok || got.SessionID != "qm-demo" || got.Text != full || got.At == nil || !got.At.Equal(at) {
		t.Fatalf("last_message = %+v, want the full %d-rune text at %v", resp.Data, len([]rune(full)), at)
	}
}

func TestLastMessageEmptyAndUnknownSession(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })}

	resp := srv.HandleRequest(t.Context(), lastMessageRequest("qm-demo"))
	if resp.OK == nil || !*resp.OK {
		t.Fatalf("last_message with no text yet: %s", resp.Error)
	}
	if got := resp.Data.(LastMessageResult); got.Text != "" || got.At != nil || got.SessionID != "qm-demo" {
		t.Fatalf("no text yet = %+v", got)
	}
	data, _ := json.Marshal(resp.Data)
	if string(data) != `{"session_id":"qm-demo"}` {
		t.Fatalf("no text yet encodes as %s", data)
	}

	resp = srv.HandleRequest(t.Context(), lastMessageRequest("qm-nobody"))
	if resp.OK == nil || *resp.OK || resp.ErrorCode != "session_not_found" {
		t.Fatalf("unknown session = ok %v code %q error %q, want session_not_found", resp.OK, resp.ErrorCode, resp.Error)
	}

	for _, req := range []Request{
		{Method: "last_message"},
		lastMessageRequest(""),
		{Method: "last_message", Data: json.RawMessage(`{"session_id":`)},
	} {
		if resp := srv.HandleRequest(t.Context(), req); resp.OK == nil || *resp.OK || resp.ErrorCode != "" {
			t.Fatalf("bad request %s = ok %v code %q", req.Data, resp.OK, resp.ErrorCode)
		}
	}
}

// A running turn's newer thinking is the row's last message and the full read's alike.
func TestLastMessageServesNewerThinkingWhileTheTurnRuns(t *testing.T) {
	env := seedServeFixture(t)
	said, thought := env.now.Add(-2*time.Second), env.now.Add(-time.Second)
	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.State = "working"
		pane.LastMessage, pane.LastMessageAt, pane.LastMessageFinal = "Last turn's reply.", said, true
		pane.NoteLatestThinking("Weighing\n\nthe options.", thought)
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatal(err)
	}
	snapshotter := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	tracker, err := snapshotter.TrackerForChange(Change{})
	if err != nil {
		t.Fatal(err)
	}
	row := tracker.Sessions[0].LastMessage
	if row == nil || row.Text != "Weighing\n\nthe options." || row.Final || !row.At.Equal(thought) {
		t.Fatalf("row last message = %+v, want the thinking, not final, at %v", row, thought)
	}
	if got := tracker.Sessions[0].SpokenAt; got == nil || !got.Equal(said) {
		t.Fatalf("row spoken_at = %v, want %v: thinking does not move it", got, said)
	}
	resp := (&Server{Snapshotter: snapshotter}).HandleRequest(t.Context(), lastMessageRequest("qm-demo"))
	if got, ok := resp.Data.(LastMessageResult); !ok || got.Text != row.Text || got.At == nil || !got.At.Equal(thought) {
		t.Fatalf("last_message = %+v, want the row's thinking", resp.Data)
	}
}
