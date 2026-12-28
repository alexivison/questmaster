//go:build linux || darwin

package serve

import (
	"context"
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/pendingprompt"
)

func publishTestPrompt(t *testing.T, root string) *pendingprompt.Held {
	t.Helper()
	held, err := pendingprompt.Publish(root, "qm-demo", pendingprompt.Prompt{
		Kind: pendingprompt.KindQuestion, Answerable: true,
		Questions: []pendingprompt.Question{{Text: "Which?", FreeText: true, Options: []pendingprompt.Option{{Label: "a"}}}},
	}, pendingprompt.Match{}, pendingprompt.Spawn{})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(held.Close)
	return held
}

func TestTrackerShowsPendingPrompt(t *testing.T) {
	env := seedServeFixture(t)
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	promptOf := func(change Change) *pendingprompt.Prompt {
		t.Helper()
		got, err := snap.TrackerForChange(change)
		if err != nil {
			t.Fatal(err)
		}
		return got.Sessions[0].PendingPrompt
	}
	row := Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}}
	if p := promptOf(Change{}); p != nil {
		t.Fatalf("prompt = %+v, want none", p)
	}

	held := publishTestPrompt(t, env.store.Root())
	if p := promptOf(row); p == nil || p.ID != held.Prompt().ID {
		t.Fatalf("after publish: prompt = %+v", p)
	}
	if p := promptOf(clockChange()); p == nil {
		t.Fatal("a clock tick dropped an open prompt")
	}
	// A killed hook leaves no file event: the clock notices.
	held.Close()
	if p := promptOf(clockChange()); p != nil {
		t.Fatalf("after the hook ended: prompt = %+v", p)
	}
}

func TestPendingPromptOnlyOnActiveMasters(t *testing.T) {
	env := seedServeFixture(t)
	publishTestPrompt(t, env.store.Root())
	snap := testSnapshotter(env.store, env.tmuxClient, nil)
	for _, tc := range []struct {
		status, sessionType string
		want                bool
	}{
		{"active", "master", true},
		{"stopped", "master", false},
		{"active", "worker", false},
		{"active", "shell", false},
	} {
		if got := snap.pendingPrompt("qm-demo", tc.status, tc.sessionType) != nil; got != tc.want {
			t.Errorf("%s %s: shown = %v", tc.status, tc.sessionType, got)
		}
	}
}

func TestPromptAnswerMutation(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, nil)}
	held := publishTestPrompt(t, env.store.Root())
	id := held.Prompt().ID
	answer := func(data string) Envelope {
		return srv.HandleRequest(t.Context(), Request{ID: json.RawMessage(`"a"`), Method: "prompt.answer", Data: json.RawMessage(data)})
	}
	request := `{"session_id":"qm-demo","prompt_id":"` + id + `","answers":[{"selected":["a"]}]}`
	reply := func(resp Envelope) string {
		t.Helper()
		if resp.OK == nil || !*resp.OK {
			t.Fatalf("prompt.answer: %s", resp.Error)
		}
		data, err := json.Marshal(resp.Data)
		if err != nil {
			t.Fatal(err)
		}
		return string(data)
	}

	for data, want := range map[string]string{
		`{"prompt_id":"x"}`:                          "session_id is required",
		`{"session_id":"qm-demo"}`:                   "prompt_id is required",
		`{"session_id":"qm-nobody","prompt_id":"x"}`: "qm-nobody",
		`{"session_id":"qm-demo","prompt_id":"` + id + `","answers":[{"selected":["z"]}]}`: "invalid answer",
	} {
		if resp := answer(data); resp.OK == nil || *resp.OK || !strings.Contains(resp.Error, want) {
			t.Errorf("%s: response = %+v, want error %q", data, resp, want)
		}
	}

	waited := make(chan pendingprompt.Answer, 1)
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		got, ok := held.Wait(ctx, time.Millisecond, nil)
		if ok {
			held.Delivered()
		}
		held.Close()
		waited <- got
	}()
	if got, want := reply(answer(request)), `{"session_id":"qm-demo","prompt_id":"`+id+`","delivery":"accepted"}`; got != want {
		t.Fatalf("reply = %s, want %s", got, want)
	}
	if got := <-waited; len(got.Answers) != 1 {
		t.Fatalf("the hook got %+v", got)
	}
	if got, want := reply(answer(request)), `{"session_id":"qm-demo","prompt_id":"`+id+`","delivery":"","reason":"`+pendingprompt.ReasonGone+`"}`; got != want {
		t.Fatalf("reply = %s, want %s", got, want)
	}
}

func TestWatcherSeesPromptRecords(t *testing.T) {
	env := seedServeFixture(t)
	source := &FileChangeSource{stateRoot: env.store.Root()}
	for name, want := range map[string]bool{
		"prompt-0123456789abcdef.json":        true,
		"prompt-0123456789abcdef.answer":      false,
		"prompt-0123456789abcdef.result":      false,
		".prompt-123.tmp":                     false,
		"prompt.lock":                         false,
		"prompt-0123456789abcdef.json.backup": false,
	} {
		change := source.classify(filepath.Join(env.store.Root(), "qm-demo", name))
		if got := change.Affects(topicTracker); got != want {
			t.Errorf("%s: tracker change = %v, want %v", name, got, want)
		}
	}
}

// Queued dialogs: the row carries the newest, the one known to be open.
func TestTrackerShowsTheNewestPrompt(t *testing.T) {
	env := seedServeFixture(t)
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	publishTestPrompt(t, env.store.Root())
	newest := publishTestPrompt(t, env.store.Root())
	got, err := snap.TrackerForChange(Change{})
	if err != nil {
		t.Fatal(err)
	}
	if p := got.Sessions[0].PendingPrompt; p == nil || p.ID != newest.Prompt().ID {
		t.Fatalf("prompt = %+v, want %s", p, newest.Prompt().ID)
	}
}
