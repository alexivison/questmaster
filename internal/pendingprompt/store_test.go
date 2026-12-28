//go:build linux || darwin

package pendingprompt

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"syscall"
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
	h, err := Publish(root, testSession, p, Match{Conversation: "conv"}, Spawn{})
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
	if _, err := Publish(root, testSession, question(), Match{}, Spawn{}); err == nil {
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

	if err := End(context.Background(), root, testSession, func(_ Prompt, m Match) bool { return m.Conversation == "other" }); err != nil {
		t.Fatal(err)
	}
	if len(Open(root, testSession)) != 1 {
		t.Fatal("another conversation's event ended the prompt")
	}
	if err := End(context.Background(), root, testSession, func(_ Prompt, m Match) bool { return m.Conversation == "conv" }); err != nil {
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

// What is published is bounded too: indenting and re-encoding grow the input.
func TestPublishBoundsContent(t *testing.T) {
	t.Parallel()
	long := strings.Repeat("x", MaxContentBytes+1)
	for name, p := range map[string]Prompt{
		"input":     {Kind: KindPermission, Tool: "Bash", Input: long, Answerable: true},
		"plan":      {Kind: KindPlan, Plan: long, Answerable: true},
		"questions": {Kind: KindQuestion, Questions: []Question{{Text: long}}, Answerable: true},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			h := publish(t, root, p)
			open := Open(root, testSession)
			if len(open) != 1 || open[0].Answerable || open[0].Reason != reasonTooLarge ||
				open[0].Input != "" || open[0].Plan != "" || open[0].Questions != nil {
				t.Fatalf("Open() answerable %v, reason %q", open[0].Answerable, open[0].Reason)
			}
			if h.Prompt().Answerable {
				t.Fatal("the held prompt is answerable")
			}
		})
	}
}

// The terminal answers queued dialogs in an order that leaves only the newest
// one known to be open, so only it takes an answer.
func TestOnlyTheNewestPromptTakesAnAnswer(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	first := publish(t, root, question())
	second := publish(t, root, question())

	if p, ok := Current(root, testSession); !ok || p.ID != second.Prompt().ID {
		t.Fatalf("Current() = %+v, %v; want the second", p, ok)
	}
	if reason := send(t, root, first.Prompt().ID, pick("a")); reason != ReasonNewer {
		t.Fatalf("Send(first) = %q, want %q", reason, ReasonNewer)
	}
	if exists(first.path(answerExt)) {
		t.Fatal("the refused answer was stored")
	}
	second.Close()
	got := serve(first)
	if reason := send(t, root, first.Prompt().ID, pick("a")); reason != "" {
		t.Fatalf("Send(first) once it is the newest = %q", reason)
	}
	<-got
}

// holdPromptLock is a process stopped while holding the session's prompt lock.
func holdPromptLock(t *testing.T, root string) {
	t.Helper()
	lock, err := os.OpenFile(filepath.Join(state.SessionStateDir(root, testSession), lockName), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	if err := flock(lock, syscall.LOCK_EX); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { lock.Close() })
}

// within fails the test where fn is still waiting.
func within(t *testing.T, d time.Duration, fn func()) {
	t.Helper()
	done := make(chan struct{})
	go func() { defer close(done); fn() }()
	select {
	case <-done:
	case <-time.After(d):
		t.Fatalf("still waiting after %v", d)
	}
}

func TestAHeldLockDoesNotStall(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	h, err := Publish(root, testSession, question(), Match{}, Spawn{})
	if err != nil {
		t.Fatal(err)
	}
	holdPromptLock(t, root)
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()
	within(t, 5*time.Second, func() {
		if err := End(ctx, root, testSession, func(Prompt, Match) bool { return true }); !errors.Is(err, context.DeadlineExceeded) {
			t.Errorf("End() = %v", err)
		}
		if _, err := Send(ctx, root, testSession, h.Prompt().ID, pick("a")); !errors.Is(err, context.DeadlineExceeded) {
			t.Errorf("Send() = %v", err)
		}
	})
	within(t, 5*lockWait, func() {
		if _, err := Publish(root, testSession, question(), Match{}, Spawn{}); err == nil {
			t.Error("Publish() under a held lock succeeded")
		}
		h.Delivered()
		h.Close()
	})
	if len(Open(root, testSession)) != 0 {
		t.Fatal("a closed prompt is still open")
	}
}

// A waiter that dies before it takes the answer did not take it.
func TestSendToAWaiterThatDies(t *testing.T) {
	t.Parallel()
	for name, c := range map[string]struct {
		taken bool
		sweep bool
		want  string
	}{
		"before taking":                       {want: ReasonNotTaken},
		"before taking, then another publish": {sweep: true, want: ReasonNotTaken},
		"after taking":                        {taken: true, want: ReasonUnconfirmed},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			h := publish(t, root, question())
			reason := make(chan string, 1)
			go func() {
				got, err := Send(context.Background(), root, testSession, h.Prompt().ID, pick("a"))
				if err != nil {
					got = err.Error()
				}
				reason <- got
			}()
			for !exists(h.path(answerExt)) {
				time.Sleep(time.Millisecond)
			}
			if c.taken {
				if _, ok := h.take(); !ok {
					t.Fatal("take() failed")
				}
			}
			h.lock.Close()
			if c.sweep {
				publish(t, root, question())
			}
			if got := <-reason; got != c.want {
				t.Fatalf("Send() = %q, want %q", got, c.want)
			}
			if exists(h.path(answerExt)) || exists(h.path(takenExt)) {
				t.Fatal("the answer was left behind")
			}
		})
	}
}

// A killed process leaves the temporary file it was writing, which can hold
// prompt content.
func TestLeftoverTemporaryFilesAreSwept(t *testing.T) {
	t.Parallel()
	for name, sweeps := range map[string]func(*testing.T, string){
		"publish": func(t *testing.T, root string) { publish(t, root, question()) },
		"end": func(t *testing.T, root string) {
			if err := End(context.Background(), root, testSession, func(Prompt, Match) bool { return false }); err != nil {
				t.Fatal(err)
			}
		},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			dir := state.SessionStateDir(root, testSession)
			if err := os.MkdirAll(dir, 0o700); err != nil {
				t.Fatal(err)
			}
			stale := filepath.Join(dir, ".prompt-123456.tmp")
			if err := os.WriteFile(stale, []byte(`{"prompt":{}}`), 0o600); err != nil {
				t.Fatal(err)
			}
			sweeps(t, root)
			if exists(stale) {
				t.Fatal("temporary file not swept")
			}
		})
	}
}

// An answer that cannot be read must not leave the prompt hidden and unanswerable.
func TestAnUnreadableAnswer(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	h := publish(t, root, question())
	if err := os.WriteFile(h.path(answerExt), []byte(`{`), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, ok := h.take(); ok {
		t.Fatal("take() succeeded")
	}
	if exists(h.path(takenExt)) || len(Open(root, testSession)) != 1 {
		t.Fatal("the prompt is stuck")
	}
	if reason, ok := readResult(h.files); !ok || reason != ReasonNotTaken {
		t.Fatalf("result = %q, %v", reason, ok)
	}

	// One left by a waiter that stopped half way.
	if err := os.WriteFile(h.path(takenExt), []byte(`{`), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := End(context.Background(), root, testSession, func(Prompt, Match) bool { return false }); err != nil {
		t.Fatal(err)
	}
	if exists(h.path(takenExt)) || len(Open(root, testSession)) != 1 {
		t.Fatal("the prompt is stuck")
	}
}

// Hooks started together reach Publish in any order, so the order the harness
// started them in decides which prompt is the newest.
func TestNewestIsTheLastSpawned(t *testing.T) {
	t.Parallel()
	for name, spawns := range map[string][2]Spawn{
		"by start time":          {{Started: 2000, PID: 10}, {Started: 1000, PID: 11}},
		"by pid where they tie":  {{Started: 1000, PID: 11}, {Started: 1000, PID: 10}},
		"over a pid's low value": {{Started: 2000, PID: 1}, {Started: 1000, PID: 99}},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			// The one spawned last is published first.
			last := publishSpawned(t, root, spawns[0])
			publishSpawned(t, root, spawns[1])
			if p, ok := Current(root, testSession); !ok || p.ID != last.Prompt().ID {
				t.Fatalf("Current() = %+v, %v; want %s", p, ok, last.Prompt().ID)
			}
		})
	}
}

func publishSpawned(t *testing.T, root string, spawn Spawn) *Held {
	t.Helper()
	h, err := Publish(root, testSession, question(), Match{}, spawn)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(h.Close)
	return h
}

func TestProcessSpawn(t *testing.T) {
	t.Parallel()
	start := func() Spawn {
		cmd := exec.Command("sleep", "30")
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = cmd.Process.Kill(); _ = cmd.Wait() })
		spawn, err := ProcessSpawn(cmd.Process.Pid)
		if err != nil || spawn.PID != cmd.Process.Pid {
			t.Fatalf("ProcessSpawn() = %+v, %v", spawn, err)
		}
		return spawn
	}
	first := start()
	// Well under a second, and over the coarsest clock the kernels keep.
	time.Sleep(50 * time.Millisecond)
	second := start()
	if second.Started <= first.Started {
		t.Fatalf("started %d then %d", first.Started, second.Started)
	}
	if _, err := ProcessSpawn(1 << 30); err == nil {
		t.Fatal("ProcessSpawn() of no process succeeded")
	}
}

// A lock that cannot be had while the outcome is written must not turn an
// answer already handed over into one never taken.
func TestAnOutcomeThatCouldNotBeWritten(t *testing.T) {
	t.Parallel()
	for name, report := range map[string]func(*Held){"delivered": (*Held).Delivered, "unconfirmed": (*Held).Unconfirmed} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			h := publish(t, root, question())
			reason := make(chan string, 1)
			go func() {
				got, err := Send(context.Background(), root, testSession, h.Prompt().ID, pick("a"))
				if err != nil {
					got = err.Error()
				}
				reason <- got
			}()
			for !exists(h.path(answerExt)) {
				time.Sleep(time.Millisecond)
			}
			if _, ok := h.take(); !ok {
				t.Fatal("take() failed")
			}
			lock, err := os.OpenFile(filepath.Join(h.dir, lockName), os.O_RDWR, 0o600)
			if err != nil {
				t.Fatal(err)
			}
			if err := flock(lock, syscall.LOCK_EX); err != nil {
				t.Fatal(err)
			}
			report(h) // gives up after lockWait
			lock.Close()
			h.Close()
			if got := <-reason; got != ReasonUnconfirmed {
				t.Fatalf("Send() = %q, want %q", got, ReasonUnconfirmed)
			}
		})
	}
}
