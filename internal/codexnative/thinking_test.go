//go:build linux || darwin

package codexnative

import (
	"encoding/json"
	"fmt"
	"io"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

// recorded collects what a writer records, in order.
type recorded struct {
	mu    sync.Mutex
	texts []string
}

func (r *recorded) record(text string, _ time.Time) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.texts = append(r.texts, text)
	return nil
}

func (r *recorded) all() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return slices.Clone(r.texts)
}

// newTestHeadless is the read loop's state for thread thread-x, with a thinking writer
// that records through record. The writer is stopped when the test ends.
func newTestHeadless(t *testing.T, record func(string, time.Time) error) *headless {
	t.Helper()
	h := &headless{log: io.Discard, threadID: "thread-x", changed: make(chan struct{})}
	h.opts.RecordThinking = record
	h.thinking = newThinkingLog(record, h.logf)
	t.Cleanup(h.thinking.stop)
	return h
}

// reasoningNotification is item/completed for a reasoning item with the given summary.
func reasoningNotification(t *testing.T, id string, summary ...string) json.RawMessage {
	t.Helper()
	raw, err := json.Marshal(map[string]any{
		"threadId": "thread-x", "completedAtMs": time.Now().UnixMilli(),
		"item": map[string]any{"type": "reasoning", "id": id, "summary": summary},
	})
	if err != nil {
		t.Fatal(err)
	}
	return raw
}

// summaryDelta is a summary delta of a reasoning item.
func summaryDelta(t *testing.T, id string, part int, delta string) json.RawMessage {
	t.Helper()
	raw, err := json.Marshal(map[string]any{"threadId": "thread-x", "itemId": id, "summaryIndex": part, "delta": delta})
	if err != nil {
		t.Fatal(err)
	}
	return raw
}

// The read loop queues a summary and goes on while the writer is still recording an
// earlier one, so a slow store does not hold up the notifications behind it.
func TestThinkingLogDoesNotHoldTheReadLoopWhileTheStoreIsSlow(t *testing.T) {
	t.Parallel()
	release := make(chan struct{})
	var releaseOnce sync.Once
	releaseWriter := func() { releaseOnce.Do(func() { close(release) }) }
	defer releaseWriter()

	var got recorded
	h := newTestHeadless(t, func(text string, at time.Time) error {
		<-release
		return got.record(text, at)
	})
	const items = 10 // the writer holds the first; the rest wait in the queue
	notes := make([]json.RawMessage, items)
	want := make([]string, items)
	for i := range items {
		notes[i] = reasoningNotification(t, fmt.Sprintf("rs-%d", i), fmt.Sprintf("summary %d", i))
		want[i] = fmt.Sprintf("summary %d", i)
	}
	queued := make(chan struct{})
	go func() {
		defer close(queued)
		for _, note := range notes {
			h.onNotify("item/completed", note)
		}
	}()
	select {
	case <-queued:
	case <-time.After(5 * time.Second):
		t.Fatal("the read loop waited for the store")
	}
	releaseWriter()
	h.thinking.stop()
	if have := got.all(); !slices.Equal(have, want) {
		t.Errorf("recorded %q, want %q in order", have, want)
	}
}

// Stopping the writer records what is queued before it returns.
func TestThinkingLogStopRecordsWhatIsQueued(t *testing.T) {
	t.Parallel()
	var got recorded
	l := newThinkingLog(func(text string, at time.Time) error {
		time.Sleep(time.Millisecond)
		return got.record(text, at)
	}, func(string, ...any) {})
	want := make([]string, 20)
	for i := range want {
		want[i] = fmt.Sprint(i)
		l.add(want[i], time.Time{})
	}
	l.stop()
	if have := got.all(); !slices.Equal(have, want) {
		t.Errorf("recorded %q, want %q", have, want)
	}
}

// A store that never returns does not hold up the launcher's exit for longer than the
// drain wait.
func TestThinkingLogStopGivesUpOnAStuckStore(t *testing.T) {
	t.Parallel()
	release := make(chan struct{})
	defer close(release)
	l := newThinkingLog(func(string, time.Time) error { <-release; return nil }, func(string, ...any) {})
	l.drainWait = 20 * time.Millisecond
	l.add("stuck", time.Time{})
	time.Sleep(10 * time.Millisecond) // let the writer take it
	start := time.Now()
	l.stop()
	if elapsed := time.Since(start); elapsed > 5*time.Second {
		t.Errorf("stop waited %s for a stuck store", elapsed)
	}
}

// A summary queued after the writer has stopped returns at once and is not recorded.
func TestThinkingLogAddAfterStopReturns(t *testing.T) {
	t.Parallel()
	var got recorded
	l := newThinkingLog(got.record, func(string, ...any) {})
	l.stop()
	returned := make(chan struct{})
	go func() {
		l.add("late", time.Time{})
		close(returned)
	}()
	select {
	case <-returned:
	case <-time.After(5 * time.Second):
		t.Fatal("a summary queued after the writer stopped blocked")
	}
	if have := got.all(); len(have) != 0 {
		t.Errorf("recorded %q after stop", have)
	}
}

// A turn that ends forgets the summary its deltas streamed, so an item that never
// completes records nothing.
func TestHeadlessForgetsStreamedSummariesWhenTheTurnEnds(t *testing.T) {
	t.Parallel()
	var got recorded
	h := newTestHeadless(t, got.record)
	h.onNotify("item/reasoning/summaryTextDelta", summaryDelta(t, "rs-1", 0, "stale"))
	h.onNotify("turn/completed", json.RawMessage(`{"threadId":"thread-x","turn":{"id":"turn-1","status":"interrupted"}}`))
	h.onNotify("item/completed", reasoningNotification(t, "rs-1"))
	h.thinking.stop()
	if have := got.all(); len(have) != 0 {
		t.Errorf("recorded %q from a turn that ended", have)
	}
}

// A summary streamed in parts is joined in part order, as a completed summary is, and
// the text kept is bounded.
func TestStreamedSummaryJoinsPartsInIndexOrderAndBoundsThem(t *testing.T) {
	t.Parallel()
	var s streamedSummary
	s.add(1, "Read the")
	s.add(0, "**Plan")
	s.add(0, "ning**")
	s.add(1, " failing test.")
	s.add(2, "  ") // a blank part is left out
	if got, want := s.text(), "**Planning**\n\nRead the failing test."; got != want {
		t.Errorf("text = %q, want %q", got, want)
	}

	var long streamedSummary
	long.add(0, strings.Repeat("x", maxThinkingBytes))
	long.add(0, "more")
	long.add(3, "later")
	if got := long.text(); len(got) != maxThinkingBytes {
		t.Errorf("kept %d bytes, want %d", len(got), maxThinkingBytes)
	}
}
