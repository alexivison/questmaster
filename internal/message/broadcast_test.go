//go:build linux || darwin

package message

import (
	"context"
	"os"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// ---------------------------------------------------------------------------
// Broadcast tests
// ---------------------------------------------------------------------------

func TestBroadcastFrom_PrefixesDeliveredText(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	createWorkerManifest(t, store, "qm-w2", "qm-master")

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	result, err := svc.BroadcastFrom(t.Context(), "questmaster", "qm-master", "hello all")
	if err != nil {
		t.Fatalf("broadcast from: %v", err)
	}
	if result.Submitted != 2 {
		t.Fatalf("expected 2 sends, got %d", result.Submitted)
	}
	for _, msg := range sent {
		if msg != "[FROM:questmaster] hello all" {
			t.Fatalf("expected prefixed broadcast message, got %q", msg)
		}
	}
}

func TestBroadcastFrom_OnlyActualChildrenGetMasterPrefix(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createManifest(t, store, "qm-other", "other", "master")
	createWorkerManifest(t, store, "qm-child", "qm-master")
	createWorkerManifest(t, store, "qm-unrelated", "qm-other")
	if err := store.AddWorker("qm-master", "qm-unrelated"); err != nil {
		t.Fatal(err)
	}

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	result, err := svc.BroadcastFrom(t.Context(), "qm-master", "qm-master", "hello")
	if err != nil {
		t.Fatal(err)
	}
	if result.Submitted != 2 || len(sent) != 2 || sent[0] != "[MASTER:qm-master] hello" || sent[1] != "[FROM:qm-master] hello" {
		t.Fatalf("result = %+v, sent = %v", result, sent)
	}
	page, err := workerfeed.ReadSince(store.Root(), "qm-master", nil)
	if err != nil {
		t.Fatalf("read feed: %v", err)
	}
	if len(page.Entries) != 1 || page.Entries[0].WorkerID != "qm-child" || page.Entries[0].Kind != "instructions" || page.Entries[0].Text != "hello" {
		t.Fatalf("broadcast instruction entries = %#v", page.Entries)
	}
}

func TestBroadcastFrom_UnrelatedWorkerGetsNeutralPointer(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createManifest(t, store, "qm-other", "other", "master")
	createWorkerManifest(t, store, "qm-unrelated", "qm-other")
	if err := store.AddWorker("qm-master", "qm-unrelated"); err != nil {
		t.Fatal(err)
	}
	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	if _, err := svc.BroadcastFrom(t.Context(), "qm-master", "qm-master", strings.Repeat("x", LargeMessageThreshold+1)); err != nil {
		t.Fatal(err)
	}
	if len(sent) != 1 || !strings.HasPrefix(sent[0], "[FROM:qm-master] Message available at ") || strings.Contains(sent[0], "Act on them") {
		t.Fatalf("unrelated broadcast pointer = %v", sent)
	}
	path := relayFilePathFromPointer(t, sent[0])
	t.Cleanup(func() { os.Remove(path) })
}

func TestBroadcastFrom_NoWorkers(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")

	svc := newService(store, idleAndSendRunner(new([]string)))
	result, err := svc.BroadcastFrom(t.Context(), "qm-master", "qm-master", "hello")
	if err != nil {
		t.Fatalf("broadcast: %v", err)
	}
	if result.Registered != 0 {
		t.Fatalf("expected 0 registered, got %d", result.Registered)
	}
}

func TestBroadcastFrom_SkipsDeadWorkers(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	createWorkerManifest(t, store, "qm-w2", "qm-master")

	// w1 alive, w2 dead
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			target := args[len(args)-1]
			if target == tmux.SessionTarget("qm-w2") {
				return "", &tmux.ExitError{Code: 1}
			}
			return "", nil
		}
		if len(args) >= 1 && args[0] == "display-message" {
			return livePaneDisplay(args), nil
		}
		if len(args) >= 1 && args[0] == "send-keys" {
			return "", nil
		}
		if len(args) >= 1 && args[0] == "list-panes" {
			return "1 0 agent", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	result, err := svc.BroadcastFrom(t.Context(), "qm-master", "qm-master", "hello")
	if err != nil {
		t.Fatalf("broadcast: %v", err)
	}
	if result.Submitted != 1 {
		t.Fatalf("expected 1 send (skipping dead worker), got %d", result.Submitted)
	}
	if result.Registered != 2 {
		t.Fatalf("expected 2 registered, got %d", result.Registered)
	}
}

func TestBroadcastFrom_LargeMessage_UsesFileIndirection(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	long := strings.Repeat("x", LargeMessageThreshold+1)
	result, err := svc.BroadcastFrom(t.Context(), "qm-master", "qm-master", long)
	if err != nil {
		t.Fatalf("broadcast: %v", err)
	}
	if result.Submitted != 1 {
		t.Fatalf("expected 1 send, got %d", result.Submitted)
	}
	if len(sent) == 0 || !strings.HasPrefix(sent[0], "[MASTER:qm-master] Read and follow the instructions in ") {
		t.Fatalf("expected file pointer for large message, got %v", sent)
	}
}

// Regression: a broadcast to a LIVE, registered worker whose Send fails must
// surface an error. Previously the per-worker Send error was swallowed (Delivered
// only incremented on success, transportErr only set on HasSession errors), so a
// zero-delivery broadcast returned (Delivered:0, err:nil) — silent, exactly the
// reported TUI symptom.
func TestBroadcastFrom_LiveWorkerSendFailureIsSurfaced(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		switch {
		case len(args) >= 1 && args[0] == "has-session":
			return "", nil // worker is alive
		case len(args) >= 1 && args[0] == "list-panes":
			return "1 0 agent", nil // agent pane resolves
		case len(args) >= 1 && args[0] == "display-message":
			return livePaneDisplay(args), nil
		case len(args) >= 1 && args[0] == "send-keys":
			return "", &tmux.ExitError{Code: 1} // delivery fails
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)

	result, err := svc.BroadcastFrom(t.Context(), "qm-master", "qm-master", "hello")
	if result.Submitted != 0 {
		t.Fatalf("expected 0 delivered when send fails, got %d", result.Submitted)
	}
	if err == nil {
		t.Fatal("broadcast to a live worker whose send failed must surface an error, not silently report zero delivery")
	}
	page, readErr := workerfeed.ReadSince(store.Root(), "qm-master", nil)
	if readErr != nil || len(page.Entries) != 0 {
		t.Fatalf("failed delivery chat entries = %#v, %v", page.Entries, readErr)
	}
}

// Regression: a live worker whose agent pane cannot be resolved must surface an
// error. Previously ResolveRole failures were silently `continue`d.
func TestBroadcastFrom_LiveWorkerResolveFailureIsSurfaced(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		switch {
		case len(args) >= 1 && args[0] == "has-session":
			return "", nil // worker is alive
		case len(args) >= 1 && args[0] == "list-panes":
			return "1 0 shell", nil // no agent pane → ResolveRole fails
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)

	result, err := svc.BroadcastFrom(t.Context(), "qm-master", "qm-master", "hello")
	if result.Submitted != 0 {
		t.Fatalf("expected 0 delivered when pane resolution fails, got %d", result.Submitted)
	}
	if err == nil {
		t.Fatal("broadcast to a live worker whose agent pane cannot be resolved must surface an error")
	}
}

// W1: BroadcastFrom() silently skips workers on tmux transport errors.
// A transport error (connection refused, socket timeout) is different from
// "session not found" — it should be surfaced, not silently swallowed.
func TestBroadcastFrom_TmuxTransportError(t *testing.T) {
	t.Parallel()

	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", &tmux.ExitError{Code: 1, Stderr: "error connecting to /tmp/tmux-501/default (Permission denied)"}
		}
		return "", nil
	}}

	svc := newService(store, runner)

	_, err := svc.BroadcastFrom(t.Context(), "qm-master", "qm-master", "hello")
	if err == nil {
		t.Error("BroadcastFrom should propagate tmux transport errors, not silently skip workers")
	}
}
