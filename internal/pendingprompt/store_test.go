//go:build linux || darwin

package pendingprompt

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

const testSession = "qm-1"

func question() Prompt {
	return Prompt{Kind: KindQuestion, Answerable: true, Questions: []Question{
		{Text: "Which?", FreeText: true, Options: []Option{{Label: "a"}, {Label: "b"}}},
	}}
}

func pick(label string) Answer {
	return Answer{Answers: []QuestionAnswer{{Selected: []string{label}}}}
}

func publish(t *testing.T, root string, p Prompt) *Held {
	t.Helper()
	h, err := Publish(root, testSession, p, Match{Conversation: "conv"})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(h.Close)
	return h
}

// promptFiles is what a prompt left in the session directory.
func promptFiles(t *testing.T, root string) []string {
	t.Helper()
	entries, err := os.ReadDir(state.SessionStateDir(root, testSession))
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, e := range entries {
		if e.Name() != lockName {
			names = append(names, e.Name())
		}
	}
	return names
}

func send(t *testing.T, root, id string, a Answer) string {
	t.Helper()
	reason, err := Send(context.Background(), root, testSession, id, a)
	if err != nil {
		t.Fatal(err)
	}
	return reason
}

// serve waits for one answer as a hook does, and reports it.
func serve(h *Held) <-chan Answer {
	got := make(chan Answer, 1)
	go func() {
		defer close(got)
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		if a, ok := h.Wait(ctx, time.Millisecond, nil); ok {
			got <- a
			h.Delivered()
		}
		h.Close()
	}()
	return got
}

func TestPublishOpen(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	first := publish(t, root, question())
	time.Sleep(time.Millisecond)
	second := publish(t, root, question())

	open := Open(root, testSession)
	if len(open) != 2 || open[0].ID != first.Prompt().ID || open[1].ID != second.Prompt().ID {
		t.Fatalf("Open() = %+v", open)
	}
	if open[0].ID == open[1].ID || open[0].AskedAt.IsZero() {
		t.Fatalf("Open() = %+v", open)
	}
	info, err := os.Stat(first.path(recordExt))
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0o600 {
		t.Fatalf("record mode = %v", info.Mode())
	}
	first.Close()
	second.Close()
	if left := promptFiles(t, root); len(left) != 0 {
		t.Fatalf("left %v", left)
	}
}

func TestPublishBound(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	for range maxOpen {
		publish(t, root, question())
	}
	if _, err := Publish(root, testSession, question(), Match{}); err == nil {
		t.Fatal("Publish() past the bound succeeded")
	}
}

func TestSendDelivers(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	h := publish(t, root, question())
	got := serve(h)
	if reason := send(t, root, h.Prompt().ID, pick("b")); reason != "" {
		t.Fatalf("Send() = %q", reason)
	}
	a := <-got
	if len(a.Answers) != 1 || !slices.Equal(a.Answers[0].Selected, []string{"b"}) {
		t.Fatalf("answer = %+v", a)
	}
	<-got // closed once the waiter is done
	if left := promptFiles(t, root); len(left) != 0 {
		t.Fatalf("left %v", left)
	}
	if reason := send(t, root, h.Prompt().ID, pick("a")); reason != ReasonGone {
		t.Fatalf("second Send() = %q, want %q", reason, ReasonGone)
	}
}

func TestSendRace(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	h := publish(t, root, question())
	got := serve(h)

	reasons := make([]string, 2)
	var wg sync.WaitGroup
	for i, label := range []string{"a", "b"} {
		wg.Go(func() {
			reasons[i], _ = Send(context.Background(), root, testSession, h.Prompt().ID, pick(label))
		})
	}
	wg.Wait()
	slices.Sort(reasons)
	if reasons[0] != "" || (reasons[1] != ReasonAnswered && reasons[1] != ReasonGone) {
		t.Fatalf("reasons = %q, want one delivery and one refusal", reasons)
	}
	<-got
}

func TestSendRefusals(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	terminalOnly := publish(t, root, Prompt{Kind: KindQuestion, Reason: "too large"})
	open := publish(t, root, question())

	if reason := send(t, root, "0123456789abcdef", pick("a")); reason != ReasonGone {
		t.Errorf("unknown prompt: %q", reason)
	}
	if reason := send(t, root, "../../x", pick("a")); reason != ReasonGone {
		t.Errorf("malformed ID: %q", reason)
	}
	if reason := send(t, root, terminalOnly.Prompt().ID, pick("a")); reason != ReasonTerminalOnly {
		t.Errorf("not answerable: %q", reason)
	}
	if _, err := Send(context.Background(), root, testSession, open.Prompt().ID, pick("c")); !errors.Is(err, ErrInvalidAnswer) {
		t.Errorf("invalid answer: error = %v", err)
	}
	if exists(open.path(answerExt)) {
		t.Error("an invalid answer was stored")
	}
}

// A waiter that does not take the answer loses it: it must not arrive after the
// sender was told it did not.
func TestSendWithdraws(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	h := publish(t, root, question())
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	reason, err := Send(ctx, root, testSession, h.Prompt().ID, pick("a"))
	if err != nil || reason != ReasonNotTaken {
		t.Fatalf("Send() = %q, %v", reason, err)
	}
	if _, ok := h.take(); ok {
		t.Fatal("the withdrawn answer was taken")
	}
	if len(Open(root, testSession)) != 1 {
		t.Fatal("the prompt is no longer open")
	}
}

func TestEnd(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	h := publish(t, root, question())
	got := serve(h)

	if err := End(root, testSession, func(_ Prompt, m Match) bool { return m.Conversation == "other" }); err != nil {
		t.Fatal(err)
	}
	if len(Open(root, testSession)) != 1 {
		t.Fatal("another conversation's event ended the prompt")
	}
	if err := End(root, testSession, func(_ Prompt, m Match) bool { return m.Conversation == "conv" }); err != nil {
		t.Fatal(err)
	}
	if _, answered := <-got; answered {
		t.Fatal("an ended prompt produced an answer")
	}
	if reason := send(t, root, h.Prompt().ID, pick("a")); reason != ReasonGone {
		t.Fatalf("Send() = %q", reason)
	}
}

// An answer sent after the terminal answered is refused, not delivered.
func TestWaitClosed(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	h := publish(t, root, question())
	if err := writeJSON(h.path(answerExt), pick("a")); err != nil {
		t.Fatal(err)
	}
	if _, ok := h.Wait(context.Background(), time.Millisecond, func() bool { return true }); ok {
		t.Fatal("Wait() took an answer to a closed prompt")
	}
	h.Close()
	if reason, ok := readResult(h.files); !ok || reason != ReasonClosed {
		t.Fatalf("result = %q, %v", reason, ok)
	}
}

func TestDeadWaiter(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	h := publish(t, root, question())
	// A killed process releases its lock and removes nothing.
	h.lock.Close()

	if open := Open(root, testSession); len(open) != 0 {
		t.Fatalf("Open() = %+v", open)
	}
	if _, err := os.Stat(h.path(recordExt)); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("record still there: %v", err)
	}
}

func TestPublishSweeps(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	dir := state.SessionStateDir(root, testSession)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	stale := filepath.Join(dir, filePrefix+"0123456789abcdef"+answerExt)
	if err := os.WriteFile(stale, []byte(`{}`), 0o600); err != nil {
		t.Fatal(err)
	}
	publish(t, root, question())
	if exists(stale) {
		t.Fatal("orphaned answer not swept")
	}
}
