//go:build linux || darwin

package message

import (
	"context"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/conversation"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// ---------------------------------------------------------------------------
// needsFileIndirection tests
// ---------------------------------------------------------------------------

func TestNeedsFileIndirection_ShortMessage(t *testing.T) {
	t.Parallel()
	if needsFileIndirection("hello") {
		t.Fatal("short message should not need file indirection")
	}
}

func TestNeedsFileIndirection_LongMessage(t *testing.T) {
	t.Parallel()
	long := strings.Repeat("x", LargeMessageThreshold+1)
	if !needsFileIndirection(long) {
		t.Fatal("long message should need file indirection")
	}
}

func TestNeedsFileIndirection_MultilineMessage(t *testing.T) {
	t.Parallel()
	if !needsFileIndirection("line1\nline2") {
		t.Fatal("multiline message should need file indirection")
	}
}

func TestNeedsFileIndirection_ExactThreshold(t *testing.T) {
	t.Parallel()
	exact := strings.Repeat("x", LargeMessageThreshold)
	if needsFileIndirection(exact) {
		t.Fatal("message at exact threshold should not need file indirection")
	}
}

// ---------------------------------------------------------------------------
// writeRelayFile tests
// ---------------------------------------------------------------------------

func TestWriteRelayFile_CreatesFileWithContent(t *testing.T) {
	t.Parallel()
	path, err := writeRelayFile("test content")
	if err != nil {
		t.Fatalf("writeRelayFile: %v", err)
	}
	t.Cleanup(func() { os.Remove(path) })

	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read file: %v", err)
	}
	if string(data) != "test content\n" {
		t.Fatalf("expected 'test content\\n', got %q", string(data))
	}
}

func TestWriteRelayFile_ReturnsPointerMessage(t *testing.T) {
	t.Parallel()
	path, err := writeRelayFile("content")
	if err != nil {
		t.Fatalf("writeRelayFile: %v", err)
	}
	t.Cleanup(func() { os.Remove(path) })

	pointer := relayPointer(path)
	if !strings.HasPrefix(pointer, "Read and follow the instructions in ") {
		t.Fatalf("expected pointer prefix, got %q", pointer)
	}
	if !strings.Contains(pointer, path) {
		t.Fatalf("expected path in pointer, got %q", pointer)
	}
	if !strings.HasSuffix(pointer, ". Act on them now, then report back with results.") {
		t.Fatalf("expected imperative pointer suffix, got %q", pointer)
	}
}

// ---------------------------------------------------------------------------
// Relay tests
// ---------------------------------------------------------------------------

func TestRelay_Success(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-w1", "worker1", "worker")

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	delivery, err := svc.Relay(t.Context(), "qm-w1", "hello worker")
	if err != nil {
		t.Fatalf("relay: %v", err)
	}
	if delivery.Delivery != DeliverySubmitted {
		t.Fatalf("relay delivery = %q, want %q", delivery, DeliverySubmitted)
	}
	if len(sent) == 0 {
		t.Fatal("expected send-keys call")
	}
	if sent[0] != "[FROM:external] hello worker" {
		t.Fatalf("expected external prefix, got %q", sent[0])
	}
}

func TestRelayFrom_PrefixesInlineMessage(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-w1", "worker1", "worker")

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	_, err := svc.RelayFrom(t.Context(), "qm-master", "qm-w1", "hello worker")
	if err != nil {
		t.Fatalf("relay from: %v", err)
	}
	if len(sent) == 0 {
		t.Fatal("expected send-keys call")
	}
	expected := "[FROM:qm-master] hello worker"
	if sent[0] != expected {
		t.Fatalf("expected %q, got %q", expected, sent[0])
	}
}

func TestRelayFrom_OnlyParentGetsMasterPrefix(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-parent", "parent", "master")
	createManifest(t, store, "qm-other-master", "other master", "master")
	createManifest(t, store, "qm-root", "root", "")
	createWorkerManifest(t, store, "qm-worker", "qm-parent")
	createWorkerManifest(t, store, "qm-child-parent", "qm-parent")
	createWorkerManifest(t, store, "qm-nested", "qm-child-parent")

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	for _, tc := range []struct{ sender, want string }{
		{"qm-parent", "[MASTER:qm-parent] hello"},
		{"qm-other-master", "[FROM:qm-other-master] hello"},
		{"qm-root", "[FROM:qm-root] hello"},
	} {
		if _, err := svc.RelayFrom(t.Context(), tc.sender, "qm-worker", "hello"); err != nil {
			t.Fatal(err)
		}
		if got := sent[len(sent)-1]; got != tc.want {
			t.Fatalf("sender %s: got %q, want %q", tc.sender, got, tc.want)
		}
	}
	if _, err := svc.RelayFrom(t.Context(), "qm-child-parent", "qm-nested", "hello"); err != nil {
		t.Fatal(err)
	}
	if got := sent[len(sent)-1]; got != "[FROM:qm-child-parent] hello" {
		t.Fatalf("worker sender with child was treated as master: %q", got)
	}
	if err := store.Update("qm-worker", func(m *state.Manifest) { m.SessionType = "master" }); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.RelayFrom(t.Context(), "qm-parent", "qm-worker", "hello"); err != nil {
		t.Fatal(err)
	}
	if got := sent[len(sent)-1]; got != "[MASTER:qm-parent] hello" {
		t.Fatalf("parent-linked child lost worker semantics: %q", got)
	}
}

func TestRelayFrom_LogsInstructionsFromParentMaster(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name string
		text string
		want string
	}{
		{name: "plain", text: "start with the failing test", want: "start with the failing test"},
		{name: "capped", text: strings.Repeat("x", 2000), want: workerfeed.CapText(strings.Repeat("x", 2000))},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := setupStore(t)
			createManifest(t, store, "qm-master", "master", "master")
			createWorkerManifest(t, store, "qm-worker", "qm-master")

			svc := newService(store, idleAndSendRunner(new([]string)))
			if _, err := svc.RelayFrom(t.Context(), "qm-master", "qm-worker", tc.text); err != nil {
				t.Fatalf("relay from: %v", err)
			}
			page, err := workerfeed.ReadSince(store.Root(), "qm-master", nil)
			if err != nil {
				t.Fatalf("read feed: %v", err)
			}
			if len(page.Entries) != 1 || page.Entries[0].Kind != "instructions" || page.Entries[0].Text != tc.want {
				t.Fatalf("instruction entries = %#v", page.Entries)
			}
			ss, err := state.LoadSessionStateAt(store.Root(), "qm-worker")
			if err != nil || ss == nil {
				t.Fatalf("load worker state = %v, %v", ss, err)
			}
			if got := ss.Panes[agentRole].LastChatAt; !got.Equal(page.Entries[0].Timestamp) {
				t.Fatalf("LastChatAt = %s, want entry timestamp %s", got, page.Entries[0].Timestamp)
			}
			if pane := ss.Panes[agentRole]; pane.LastExchangeKind != "instructions" || !pane.LastExchangeAt.Equal(page.Entries[0].Timestamp) {
				t.Fatalf("instructions exchange = %q at %s, want instructions at %s", pane.LastExchangeKind, pane.LastExchangeAt, page.Entries[0].Timestamp)
			}
		})
	}
}

func TestRelayFrom_DoesNotLogInstructionsFromOtherSenders(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name       string
		workerSend bool
	}{
		{name: "other master"},
		{name: "peer worker", workerSend: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := setupStore(t)
			createManifest(t, store, "qm-master", "master", "master")
			createManifest(t, store, "qm-other", "other master", "master")
			createWorkerManifest(t, store, "qm-worker", "qm-master")
			senderID := "qm-other"
			if tc.workerSend {
				senderID = "qm-peer"
				createWorkerManifest(t, store, senderID, "qm-other")
			}

			svc := newService(store, idleAndSendRunner(new([]string)))
			if _, err := svc.RelayFrom(t.Context(), senderID, "qm-worker", "hello"); err != nil {
				t.Fatalf("relay from %s: %v", senderID, err)
			}
			page, err := workerfeed.ReadSince(store.Root(), "qm-master", nil)
			if err != nil {
				t.Fatalf("read feed: %v", err)
			}
			if len(page.Entries) != 0 {
				t.Fatalf("entries from non-parent sender = %#v", page.Entries)
			}
		})
	}
}

func TestRelay_LargeMessage_UsesFileIndirection(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-w1", "worker1", "worker")

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	long := strings.Repeat("x", LargeMessageThreshold+1)
	_, err := svc.Relay(t.Context(), "qm-w1", long)
	if err != nil {
		t.Fatalf("relay: %v", err)
	}
	if len(sent) == 0 {
		t.Fatal("expected send-keys call")
	}
	if !strings.HasPrefix(sent[0], "[FROM:external] Message available at ") || strings.Contains(sent[0], "Act on them") {
		t.Fatalf("expected neutral external pointer, got %q", sent[0])
	}
	path := relayFilePathFromPointer(t, sent[0])
	t.Cleanup(func() { os.Remove(path) })
	content, err := os.ReadFile(path)
	if err != nil || !strings.HasPrefix(string(content), "[FROM:external] ") {
		t.Fatalf("external file content = %q, err = %v", content, err)
	}
}

func TestRelayFrom_LargeMessage_PrefixesPointerAndFileContent(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	long := strings.Repeat("x", LargeMessageThreshold+1)
	_, err := svc.RelayFrom(t.Context(), "qm-master", "qm-w1", long)
	if err != nil {
		t.Fatalf("relay from: %v", err)
	}
	if len(sent) == 0 {
		t.Fatal("expected send-keys call")
	}
	if !strings.HasPrefix(sent[0], "[MASTER:qm-master] Read and follow the instructions in ") {
		t.Fatalf("expected prefixed file pointer, got %q", sent[0])
	}

	path := relayFilePathFromPointer(t, sent[0])
	defer os.Remove(path)

	content, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read relay file: %v", err)
	}
	if !strings.HasPrefix(string(content), "[MASTER:qm-master] ") {
		t.Fatalf("expected file content provenance prefix, got %q", string(content))
	}
}

func TestRelayFrom_PeerFilePointerIsNeutral(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createManifest(t, store, "qm-peer", "peer", "master")
	createWorkerManifest(t, store, "qm-worker", "qm-master")
	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	if _, err := svc.RelayFrom(t.Context(), "qm-peer", "qm-worker", strings.Repeat("x", LargeMessageThreshold+1)); err != nil {
		t.Fatal(err)
	}
	if len(sent) != 1 || !strings.HasPrefix(sent[0], "[FROM:qm-peer] Message available at ") || strings.Contains(sent[0], "Act on them") {
		t.Fatalf("peer pointer = %v", sent)
	}
	path := relayFilePathFromPointer(t, sent[0])
	t.Cleanup(func() { os.Remove(path) })
	content, err := os.ReadFile(path)
	if err != nil || !strings.HasPrefix(string(content), "[FROM:qm-peer] ") {
		t.Fatalf("peer file content = %q, err = %v", content, err)
	}
}

func TestRelay_SessionNotRunning(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-w1", "worker1", "worker")

	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", &tmux.ExitError{Code: 1} // not running
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	_, err := svc.Relay(t.Context(), "qm-w1", "hello")
	if err == nil {
		t.Fatal("expected error for non-running session")
	}
	if !strings.Contains(err.Error(), "not running") {
		t.Fatalf("expected 'not running' error, got: %v", err)
	}
}

func TestRelay_NoPaneFound(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-w1", "worker1", "worker")

	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", nil
		}
		if len(args) >= 1 && args[0] == "list-panes" {
			return "1 0 codex", nil // no agent or claude role
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	_, err := svc.Relay(t.Context(), "qm-w1", "hello")
	if err == nil {
		t.Fatal("expected error when no agent pane found")
	}
}

func TestRelay_RejectsInvalidWorkerID(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		t.Fatalf("relay should reject invalid worker id before tmux call: %v", args)
		return "", nil
	}}
	svc := newService(store, runner)

	_, err := svc.Relay(t.Context(), "../qm-w1", "hello")
	if err == nil || !strings.Contains(err.Error(), "invalid worker id") {
		t.Fatalf("relay error = %v, want invalid worker id", err)
	}
}

func TestRelay_RejectsMissingManifest(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		t.Fatalf("relay should reject missing manifest before tmux call: %v", args)
		return "", nil
	}}
	svc := newService(store, runner)

	_, err := svc.Relay(t.Context(), "qm-missing", "hello")
	if err == nil || !strings.Contains(err.Error(), "read worker manifest") {
		t.Fatalf("relay error = %v, want missing manifest", err)
	}
}

func TestAgentOnlyCommandsRejectPlainTerminalSessions(t *testing.T) {
	t.Parallel()

	tests := map[string]func(*testing.T, *state.Store, *Service) error{
		"relay": func(t *testing.T, store *state.Store, svc *Service) error {
			t.Helper()
			createPlainManifest(t, store, "qm-plain", "plain")
			_, err := svc.Relay(t.Context(), "qm-plain", "hello")
			return err
		},
		"broadcast": func(t *testing.T, store *state.Store, svc *Service) error {
			t.Helper()
			createPlainManifest(t, store, "qm-plain", "plain")
			_, err := svc.BroadcastFrom(t.Context(), "qm-master", "qm-plain", "hello")
			return err
		},
		"report": func(t *testing.T, store *state.Store, svc *Service) error {
			t.Helper()
			createPlainManifest(t, store, "qm-plain-master", "plain master")
			createWorkerManifest(t, store, "qm-worker", "qm-plain-master")
			_, err := svc.Report(t.Context(), "qm-worker", "done")
			return err
		},
	}

	for name, run := range tests {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			store := setupStore(t)
			svc := newService(store, idleAndSendRunner(new([]string)))

			err := run(t, store, svc)
			if err == nil || !strings.Contains(err.Error(), "has no agent (plain terminal session)") {
				t.Fatalf("%s error = %v, want plain terminal guard", name, err)
			}
		})
	}
}

func TestMessagingRejectsUnsupportedRecipients(t *testing.T) {
	t.Parallel()

	const retiredAgent = "retired-agent"
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-retired-worker", "qm-master")
	setAgent(t, store, "qm-retired-worker", retiredAgent)
	createManifest(t, store, "qm-retired-master", "retired master", "master")
	setAgent(t, store, "qm-retired-master", retiredAgent)
	createWorkerManifest(t, store, "qm-worker", "qm-retired-master")
	if err := state.UpdateAndLogAt(store.Root(), "qm-retired-worker", &state.StateEvent{Ts: time.Now()}, func(ss *state.SessionState) bool {
		ss.Panes[agentRole] = state.PaneState{Role: agentRole, Agent: retiredAgent, State: "idle"}
		return true
	}); err != nil {
		t.Fatal(err)
	}

	var sent []string
	runner := idleAndSendRunner(&sent)
	run := runner.fn
	runner.fn = func(ctx context.Context, args ...string) (string, error) {
		if args[0] == "list-clients" {
			return "", nil
		}
		return run(ctx, args...)
	}
	svc := newService(store, runner)
	for name, send := range map[string]func(context.Context) error{
		"relay": func(ctx context.Context) error {
			_, err := svc.Relay(ctx, "qm-retired-worker", "hello")
			return err
		},
		"relay from": func(ctx context.Context) error {
			_, err := svc.RelayFrom(ctx, "qm-master", "qm-retired-worker", "hello")
			return err
		},
		"broadcast": func(ctx context.Context) error {
			_, err := svc.BroadcastFrom(ctx, "qm-master", "qm-master", "hello")
			return err
		},
		"report": func(ctx context.Context) error {
			_, err := svc.Report(ctx, "qm-worker", "done")
			return err
		},
		"notify": func(ctx context.Context) error {
			_, err := svc.Notify(ctx, "qm-retired-worker", "update")
			return err
		},
	} {
		t.Run(name, func(t *testing.T) {
			sent = nil
			err := send(t.Context())
			if err == nil || !strings.Contains(err.Error(), "uses unsupported agent") || len(sent) != 0 {
				t.Fatalf("error = %v, sends = %v; want a rejected recipient", err, sent)
			}
		})
	}
}

func childOf(parent string) state.Manifest {
	var m state.Manifest
	m.SetExtra("parent_session", parent)
	return m
}

// Everything the service types into an agent as a user turn is not the user's own words, except
// the user's send, which is.
func TestTypedTextClassifiesByWhoWroteIt(t *testing.T) {
	t.Parallel()
	for name, text := range map[string]string{
		"sender prefix":    senderPrefix("qm-1") + "hello",
		"external":         "[FROM:external] hello",
		"master prefix":    recipientPrefix("qm-m", state.Manifest{Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}}, childOf("qm-m")) + "go",
		"worker report":    "[WORKER:qm-1] done",
		"peer pointer":     peerPointer("/tmp/qm-relay-1.md"),
		"report pointer":   reportPointer("/tmp/qm-relay-1.md", "Status: DONE"),
		"relay pointer":    relayPointer("/tmp/qm-relay-1.md"),
		"tagged pointer":   senderPrefix("qm-1") + peerPointer("/tmp/qm-relay-1.md"),
		"worker's pointer": "[WORKER:qm-1] " + reportPointer("/tmp/qm-relay-1.md", "Status: DONE"),
	} {
		if got := conversation.Classify(text); got.Kind != conversation.Automated {
			t.Errorf("%s classified as %+v: %q", name, got, text)
		}
	}
	if got := conversation.Classify(userPointer("/tmp/qm-relay-1.md")); got.Kind != conversation.UserFile || got.Path != "/tmp/qm-relay-1.md" {
		t.Errorf("the user's pointer classified as %+v", got)
	}
	if got := conversation.Classify("plain words typed by the user"); got.Kind != conversation.User {
		t.Errorf("the user's text classified as %+v", got)
	}
}
