//go:build linux || darwin

package message

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/conversation"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

func TestMain(m *testing.M) {
	stateRoot, err := os.MkdirTemp("", "qm-message-state-*")
	if err != nil {
		panic(err)
	}
	_ = os.Setenv("QUESTMASTER_STATE_ROOT", stateRoot)
	code := m.Run()
	_ = os.RemoveAll(stateRoot)
	os.Exit(code)
}

// ---------------------------------------------------------------------------
// Mock tmux runner
// ---------------------------------------------------------------------------

type mockRunner struct {
	fn func(ctx context.Context, args ...string) (string, error)
	// input, when set, sees each command run with stdin (a paste's load-buffer).
	input func(stdin string, args []string)
}

// RunInput makes mockRunner a tmux.InputRunner: stdin goes to input, the command to fn.
func (m *mockRunner) RunInput(ctx context.Context, stdin string, args ...string) (string, error) {
	if m.input != nil {
		m.input(stdin, args)
	}
	return m.fn(ctx, args...)
}

func (m *mockRunner) Run(ctx context.Context, args ...string) (string, error) {
	return m.fn(ctx, args...)
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func setupStore(t *testing.T) *state.Store {
	t.Helper()
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	return store
}

func createManifest(t *testing.T, store *state.Store, id, title, sessionType string) {
	t.Helper()
	m := state.Manifest{
		SessionID:   id,
		TmuxServer:  "dev_previous",
		RuntimeDir:  state.NewRuntimeDir(store.Root(), id),
		Title:       title,
		Cwd:         "/tmp",
		SessionType: sessionType,
		Agents: []state.AgentManifest{
			{Name: "claude", Role: agentRole, CLI: "/usr/bin/claude", Window: 1},
		},
	}
	if err := store.Create(m); err != nil {
		t.Fatalf("create manifest %s: %v", id, err)
	}
}

func createPlainManifest(t *testing.T, store *state.Store, id, title string) {
	t.Helper()
	if err := store.Create(state.Manifest{SessionID: id,
		TmuxServer: "dev_previous", Title: title, Cwd: "/tmp"}); err != nil {
		t.Fatalf("create plain manifest %s: %v", id, err)
	}
}

func setAgent(t *testing.T, store *state.Store, id, name string) {
	t.Helper()
	if err := store.Update(id, func(m *state.Manifest) {
		m.Agents = []state.AgentManifest{{Name: name, Role: "agent", CLI: "/usr/bin/" + name, Window: 1}}
	}); err != nil {
		t.Fatalf("set agent for %s: %v", id, err)
	}
}

type piActivityFixture struct {
	State       string
	Activity    string
	Recent      []string
	LastEvent   time.Time
	SessionFile string
	PiSessionID string
}

func writePiActivityState(t *testing.T, sessionID string, fixture piActivityFixture) {
	t.Helper()
	removePiActivityState(t, sessionID)
	if fixture.State == "" {
		fixture.State = "done"
	}
	if fixture.LastEvent.IsZero() {
		fixture.LastEvent = time.Now()
	}
	if err := state.SaveSessionState(sessionID, &state.SessionState{
		SessionID: sessionID,
		Version:   state.SchemaVersion,
		SeenAt:    fixture.LastEvent,
		Panes: map[string]state.PaneState{
			agentRole: {
				Role:        agentRole,
				Agent:       "pi",
				State:       fixture.State,
				Activity:    fixture.Activity,
				Recent:      fixture.Recent,
				LastEvent:   fixture.LastEvent,
				Seq:         fixture.LastEvent.UnixNano(),
				SessionFile: fixture.SessionFile,
				PiSessionID: fixture.PiSessionID,
			},
		},
	}); err != nil {
		t.Fatalf("save Pi state: %v", err)
	}
}

func writeAgentPaneState(t *testing.T, sessionID, paneState string) {
	t.Helper()
	now := time.Now().UTC()
	removePiActivityState(t, sessionID)
	if err := state.SaveSessionState(sessionID, &state.SessionState{
		SessionID: sessionID,
		Version:   state.SchemaVersion,
		SeenAt:    now,
		Panes: map[string]state.PaneState{
			agentRole: {
				Role:      agentRole,
				Agent:     "codex",
				State:     paneState,
				Activity:  paneState,
				LastEvent: now,
				Seq:       now.UnixNano(),
			},
		},
	}); err != nil {
		t.Fatalf("save session state: %v", err)
	}
}

func removePiActivityState(t *testing.T, sessionID string) {
	t.Helper()
	root := state.StateRoot()
	if root == "" {
		t.Fatal("state root not resolved")
	}
	dir := state.SessionStateDir(root, sessionID)
	if err := os.RemoveAll(dir); err != nil {
		t.Fatalf("remove Pi state dir: %v", err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
}

func createWorkerManifest(t *testing.T, store *state.Store, id, parentID string) {
	t.Helper()
	m := state.Manifest{
		SessionID:  id,
		TmuxServer: "dev_previous",
		RuntimeDir: state.NewRuntimeDir(store.Root(), id),
		Cwd:        "/tmp",
		Agents: []state.AgentManifest{
			{Name: "claude", Role: agentRole, CLI: "/usr/bin/claude", Window: 1},
		},
		Extra: map[string]json.RawMessage{
			"parent_session": json.RawMessage(`"` + parentID + `"`),
		},
	}
	if err := store.Create(m); err != nil {
		t.Fatalf("create worker manifest %s: %v", id, err)
	}
	if err := store.AddWorker(parentID, id); err != nil {
		t.Fatalf("add worker %s to %s: %v", id, parentID, err)
	}
}

func newService(store *state.Store, runner tmux.Runner) *Service {
	router := tmuxroute.New(store, map[string]*tmux.Client{"dev_previous": tmux.NewClient(idlePromptScreen(runner))}, func() string { return "dev_previous" }, nil)
	svc := NewServiceWithRouter(store, router)
	// A send to a headless worker that is not taking messages waits for it; a
	// test that expects the refusal must not wait the production five seconds.
	svc.inboxWait = 20 * time.Millisecond
	return svc
}

// promptRule is a full-width rule, as Claude draws it around its input box.
var promptRule = strings.Repeat("─", 40)

// idleClaudePrompt is the screen of an ordinary Claude pane at its prompt: an empty
// input box between two rules, with a status line under it.
var idleClaudePrompt = "● Renamed the helper.\n\n" + promptRule + "\n❯ \n" + promptRule + "\n  ? for shortcuts"

// idlePromptScreen answers the visible-screen query a keystroke send makes
// (capture-pane -e) with idleClaudePrompt, and passes every other command to runner.
// A Claude pane is typed into only at its prompt (keystrokeCheck), so a test whose
// runner does not model the screen gets an ordinary pane, whose box holds what a send
// types until Enter.
func idlePromptScreen(runner tmux.Runner) tmux.Runner {
	return promptScreenRunner{inner: runner, box: &fakeBox{}}
}

type promptScreenRunner struct {
	inner tmux.Runner
	box   *fakeBox
}

func (r promptScreenRunner) Run(ctx context.Context, args ...string) (string, error) {
	if len(args) > 0 && args[0] == "capture-pane" && slices.Contains(args, "-e") {
		return r.box.draw(idleClaudePrompt), nil
	}
	r.box.see(args)
	return r.inner.Run(ctx, args...)
}

// RunInput passes a command with stdin to the wrapped runner, as a paste needs.
func (r promptScreenRunner) RunInput(ctx context.Context, stdin string, args ...string) (string, error) {
	if in, ok := r.inner.(tmux.InputRunner); ok {
		r.box.paste(stdin)
		return in.RunInput(ctx, stdin, args...)
	}
	return "", errors.New("wrapped runner takes no stdin")
}

func flagValue(args []string, flag string) string {
	for i, arg := range args {
		if arg == flag && i+1 < len(args) {
			return args[i+1]
		}
	}
	return ""
}

func relayFilePathFromPointer(t *testing.T, pointer string) string {
	t.Helper()

	idx := strings.Index(pointer, "/")
	if idx < 0 {
		t.Fatalf("could not locate relay path in pointer: %q", pointer)
	}
	tail := pointer[idx:]
	end := strings.Index(tail, ".md")
	if end < 0 {
		t.Fatalf("could not locate relay path end in pointer: %q", pointer)
	}
	return tail[:end+3]
}

// livePaneDisplay answers display-message like tmux for one live pane that is
// not in copy mode.
func livePaneDisplay(args []string) string {
	if args[len(args)-1] == "#{pane_id}\t#{pane_dead}" {
		return "%1\t0"
	}
	return "0"
}

// idleAndSendRunner returns a runner that reports panes as idle
// and records send-keys calls.
func idleAndSendRunner(sent *[]string) *mockRunner {
	return &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "display-message" {
			return livePaneDisplay(args), nil
		}
		if len(args) >= 1 && args[0] == "send-keys" {
			// Record literal text sends (not Enter)
			for i, a := range args {
				if a == "-l" && i+2 < len(args) {
					*sent = append(*sent, args[i+2])
				}
			}
			return "", nil
		}
		if len(args) >= 1 && args[0] == "has-session" {
			return "", nil // session exists
		}
		if len(args) >= 1 && args[0] == "list-panes" {
			return "1 0 agent", nil
		}
		if len(args) >= 1 && (args[0] == "load-buffer" || args[0] == "paste-buffer") {
			return "", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}
}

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

func TestReportPointer_ReadOrientedPhrasing(t *testing.T) {
	t.Parallel()
	path := "/tmp/qm-report-xyz.md"
	pointer := reportPointer(path, "Status: DONE\nmore")
	if !strings.Contains(pointer, path) {
		t.Fatalf("expected path in pointer, got %q", pointer)
	}
	if strings.Contains(pointer, "Act on them") || strings.Contains(pointer, "follow the instructions") {
		t.Fatalf("report pointer must not be imperative — it is a readout, got %q", pointer)
	}
	if !strings.Contains(pointer, "report") {
		t.Fatalf("expected the pointer to identify itself as a worker report, got %q", pointer)
	}
}

func TestReportPointer_CarriesSanitizedFirstLine(t *testing.T) {
	t.Parallel()
	const path = "/tmp/qm-relay-1.md"
	long := strings.Repeat("é", maxPointerFirstLine+50)
	for _, tc := range []struct {
		name, report, want string
	}{
		{"status line", "Status: DONE\nNot verified: none\nFor master: none", "First line: Status: DONE"},
		{"skips blank lines", "\n  \nStatus: ISSUES\nx", "First line: Status: ISSUES"},
		{"controls and spacing", "Status:\x1b[31m\tDONE\r  now\x00", "First line: Status:[31m DONE now"},
		{"capped", long, "First line: " + strings.Repeat("é", maxPointerFirstLine-1) + "…"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			got := reportPointer(path, tc.report)
			if !strings.HasPrefix(got, "Worker report available at "+path+". ") || !strings.HasSuffix(got, tc.want) {
				t.Fatalf("pointer = %q, want suffix %q", got, tc.want)
			}
			if strings.ContainsAny(got, "\n\r\x1b\x00") {
				t.Fatalf("pointer must stay one clean line: %q", got)
			}
			if got := conversation.Classify(got); got.Kind != conversation.Automated {
				t.Fatalf("pointer classified as %+v", got)
			}
		})
	}
	if got := reportPointer(path, " \n\t"); strings.Contains(got, "First line") {
		t.Fatalf("a blank report has no first line: %q", got)
	}
}

func TestReport_FallbackPointerShowsFirstLineNotPrefix(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	if _, err := svc.Report(t.Context(), "qm-w1", "Status: DONE\nNot verified: none\nFor master: none"); err != nil {
		t.Fatal(err)
	}
	if len(sent) != 1 || !strings.HasPrefix(sent[0], "[WORKER:qm-w1] Worker report available at ") || !strings.HasSuffix(sent[0], " First line: Status: DONE") {
		t.Fatalf("pointer = %v", sent)
	}
	t.Cleanup(func() { os.Remove(relayFilePathFromPointer(t, sent[0])) })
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

// ---------------------------------------------------------------------------
// Read tests
// ---------------------------------------------------------------------------

func TestReadPlainTerminalCapturesWorkspacePaneRaw(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	sessionID := "qm-plain-read"
	createPlainManifest(t, store, sessionID, "plain")

	var captureTarget string
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", nil
		}
		if len(args) >= 1 && args[0] == "list-panes" {
			t.Fatalf("plain read should capture the session's pane directly, not resolve roles")
		}
		if len(args) >= 1 && args[0] == "capture-pane" {
			captureTarget = flagValue(args, "-t")
			return "\nfirst\n\n  second  \nthird\n", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)

	output, err := svc.Read(t.Context(), sessionID, 2)
	if err != nil {
		t.Fatalf("read: %v", err)
	}
	// The session's own pane, whatever the server's base indexes make it.
	if captureTarget != tmux.SessionTarget(sessionID) {
		t.Fatalf("capture target = %q, want the session's pane %q", captureTarget, tmux.SessionTarget(sessionID))
	}
	if output != "second\nthird" {
		t.Fatalf("plain read output = %q, want trimmed tail", output)
	}
}

func TestRead_PiUsesActivitySidecarWithoutCapture(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	sessionID := "qm-pi-read-sidecar"
	createManifest(t, store, sessionID, "pi worker", "")
	setAgent(t, store, sessionID, "pi")
	writePiActivityState(t, sessionID, piActivityFixture{
		State:     "working",
		LastEvent: time.Now().Add(-time.Hour), // stale is still usable for read output
		Activity:  "fallback snippet",
		Recent:    []string{"one", "two", "three", "four"},
	})

	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", nil
		}
		if len(args) >= 1 && (args[0] == "list-panes" || args[0] == "capture-pane") {
			t.Fatalf("Pi sidecar read should not call tmux %s", args[0])
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	output, err := svc.Read(t.Context(), sessionID, 2)
	if err != nil {
		t.Fatalf("read: %v", err)
	}
	want := "three\nfour"
	if output != want {
		t.Fatalf("expected sidecar recent tail %q, got %q", want, output)
	}
}

// noPaneCaptureRunner is a running session whose pane must never be read.
func noPaneCaptureRunner(t *testing.T) *mockRunner {
	t.Helper()
	return &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", nil
		}
		if len(args) >= 1 && (args[0] == "list-panes" || args[0] == "capture-pane") {
			t.Errorf("an agent session's pane was read: tmux %v", args)
		}
		return "", &tmux.ExitError{Code: 1}
	}}
}

func recordFeed(t *testing.T, store *state.Store, workerID string, entries ...[2]string) {
	t.Helper()
	at := time.Now().Add(-time.Minute)
	for i, e := range entries {
		if err := workerfeed.RecordChatEntryAt(store.Root(), workerID, e[0], e[1], at.Add(time.Duration(i)*time.Second)); err != nil {
			t.Fatalf("record feed entry: %v", err)
		}
	}
}

func TestRead_AgentWorkerReadsItsFeedNotItsPane(t *testing.T) {
	t.Parallel()
	for _, agentName := range []string{"claude", "codex", "pi", "opencode"} {
		t.Run(agentName, func(t *testing.T) {
			t.Parallel()
			store := setupStore(t)
			createManifest(t, store, "qm-master", "master", "master")
			workerID := "qm-feed-" + agentName
			createWorkerManifest(t, store, workerID, "qm-master")
			setAgent(t, store, workerID, agentName)
			recordFeed(t, store, workerID,
				[2]string{"instructions", "fix the login bug"},
				[2]string{"action", "Bash"},
				[2]string{"action", "Edit"},
				[2]string{"report", "all fixed"},
			)
			output, err := newService(store, noPaneCaptureRunner(t)).Read(t.Context(), workerID, 50)
			if err != nil {
				t.Fatalf("read: %v", err)
			}
			for _, want := range []string{"[Instructions] fix the login bug", "Cast [Bash] [Edit]", "[Report] all fixed"} {
				if !strings.Contains(output, want) {
					t.Errorf("output lacks %q:\n%s", want, output)
				}
			}
		})
	}
}

// Pi's own recent lines say nothing of mode switches, so a read of a Pi worker that
// has them still shows its newest switches, and the other harnesses show them in
// the feed they read.
func TestRead_ModeEntriesShowForEveryHarness(t *testing.T) {
	t.Parallel()
	for _, agentName := range []string{"claude", "codex", "pi", "opencode"} {
		for _, withRecent := range []bool{false, true} {
			if withRecent && agentName != "pi" {
				continue
			}
			t.Run(fmt.Sprintf("%s recent=%v", agentName, withRecent), func(t *testing.T) {
				t.Parallel()
				store := setupStore(t)
				createManifest(t, store, "qm-master", "master", "master")
				workerID := fmt.Sprintf("qm-mode-%s-%v", agentName, withRecent) // Pi's recent lines live in a shared state root
				createWorkerManifest(t, store, workerID, "qm-master")
				setAgent(t, store, workerID, agentName)
				if withRecent {
					writePiActivityState(t, workerID, piActivityFixture{State: "done", Recent: []string{"one", "two", "three"}})
				}
				recordFeed(t, store, workerID, [2]string{"say", "working on it"})
				at := time.Now().Add(-30 * time.Second)
				for i, entry := range []struct{ mode, reason string }{
					{state.ModeTUI, workerfeed.ReasonJump},
					{state.ModeHeadless, workerfeed.ReasonIdle},
				} {
					if err := workerfeed.RecordModeEntryAt(store.Root(), workerID, entry.mode, entry.reason, at.Add(time.Duration(i)*time.Second)); err != nil {
						t.Fatal(err)
					}
				}
				output, err := newService(store, noPaneCaptureRunner(t)).Read(t.Context(), workerID, 2)
				if err != nil {
					t.Fatalf("read: %v", err)
				}
				for _, want := range []string{"[Mode] Switched to TUI (jump)", "[Mode] Returned to headless (idle)"} {
					if !strings.Contains(output, want) {
						t.Errorf("output lacks %q:\n%s", want, output)
					}
				}
				if withRecent && (!strings.Contains(output, "two\nthree") || strings.Contains(output, "one")) {
					t.Errorf("a Pi read lost its own tail of two lines:\n%s", output)
				}
			})
		}
	}
}

// Pi's own recent lines show a blocked call only as a failed one, so a read of a Pi
// worker appends its newest guard blocks, and the other harnesses show them in the
// feed they read.
func TestRead_GuardBlocksShowForEveryHarness(t *testing.T) {
	t.Parallel()
	for _, agentName := range []string{"claude", "codex", "pi"} {
		for _, withRecent := range []bool{false, true} {
			if withRecent && agentName != "pi" {
				continue
			}
			t.Run(fmt.Sprintf("%s recent=%v", agentName, withRecent), func(t *testing.T) {
				t.Parallel()
				store := setupStore(t)
				createManifest(t, store, "qm-master", "master", "master")
				workerID := fmt.Sprintf("qm-guard-%s-%v", agentName, withRecent) // Pi's recent lines live in a shared state root
				createWorkerManifest(t, store, workerID, "qm-master")
				setAgent(t, store, workerID, agentName)
				if withRecent {
					writePiActivityState(t, workerID, piActivityFixture{State: "done", Recent: []string{"one", "two", "three"}})
				}
				recordFeed(t, store, workerID, [2]string{"say", "cleaning up"})
				at := time.Now().Add(-30 * time.Second)
				for i := 1; i <= maxReadKindEntries+1; i++ {
					command := fmt.Sprintf("rm -rf ~/example-%d", i)
					event := state.StateEvent{Ts: at.Add(time.Duration(i) * time.Second), Agent: agentName, Role: "worker", Action: "guard_block", Fields: map[string]interface{}{"rule": "delete-outside-worktree", "command": command}}
					if err := workerfeed.RecordGuardBlockAt(store.Root(), workerID, event, command, "delete-outside-worktree", fmt.Sprintf("g%d", i)); err != nil {
						t.Fatal(err)
					}
				}
				output, err := newService(store, noPaneCaptureRunner(t)).ReadWithoutThinking(t.Context(), workerID, 50)
				if err != nil {
					t.Fatalf("read: %v", err)
				}
				last := maxReadKindEntries + 1
				want := fmt.Sprintf("Blocked by [Guard]: rm -rf ~/example-%d (delete-outside-worktree) — grant g%d", last, last)
				if !strings.Contains(output, want) {
					t.Errorf("output lacks %q:\n%s", want, output)
				}
				if withRecent {
					if !strings.HasPrefix(output, "one\ntwo\nthree\n\n") {
						t.Errorf("a Pi read lost its own lines:\n%s", output)
					}
					if strings.Contains(output, "example-1 ") {
						t.Errorf("a Pi read shows more than its newest %d guard blocks:\n%s", maxReadKindEntries, output)
					}
				}
			})
		}
	}
}

// A read shows a worker's thinking for every harness, in time order among the rest, and leaves it
// out when asked. Pi's own recent lines have none, so a Pi read appends its newest thinking entries,
// at most maxReadKindEntries of them, after those lines.
func TestRead_ThinkingShowsForEveryHarnessUnlessLeftOut(t *testing.T) {
	t.Parallel()
	for _, agentName := range []string{"claude", "codex", "pi"} {
		for _, withRecent := range []bool{false, true} {
			if withRecent && agentName != "pi" {
				continue
			}
			t.Run(fmt.Sprintf("%s recent=%v", agentName, withRecent), func(t *testing.T) {
				t.Parallel()
				store := setupStore(t)
				createManifest(t, store, "qm-master", "master", "master")
				workerID := fmt.Sprintf("qm-think-%s-%v", agentName, withRecent) // Pi's recent lines live in a shared state root
				createWorkerManifest(t, store, workerID, "qm-master")
				setAgent(t, store, workerID, agentName)
				if withRecent {
					writePiActivityState(t, workerID, piActivityFixture{State: "done", Recent: []string{"one", "two", "three"}})
				}
				entries := [][2]string{{"say", "reading the config"}}
				for i := 1; i <= maxReadKindEntries+2; i++ {
					entries = append(entries, [2]string{"thinking", fmt.Sprintf("thought %d", i)})
				}
				entries = append(entries, [2]string{"message", "all done"})
				recordFeed(t, store, workerID, entries...)

				shown, err := newService(store, noPaneCaptureRunner(t)).Read(t.Context(), workerID, 50)
				if err != nil {
					t.Fatalf("read: %v", err)
				}
				hidden, err := newService(store, noPaneCaptureRunner(t)).ReadWithoutThinking(t.Context(), workerID, 50)
				if err != nil {
					t.Fatalf("read without thinking: %v", err)
				}
				if strings.Contains(hidden, "thought") {
					t.Errorf("a read without thinking shows it:\n%s", hidden)
				}
				if !withRecent {
					for _, want := range []string{"reading the config", "[Thinking] thought 1", "[Thinking] thought 7", "all done"} {
						if !strings.Contains(shown, want) {
							t.Errorf("output lacks %q:\n%s", want, shown)
						}
					}
					if strings.Index(shown, "reading the config") > strings.Index(shown, "[Thinking] thought 1") || strings.Index(shown, "[Thinking] thought 7") > strings.Index(shown, "all done") {
						t.Errorf("thinking is out of time order among the rest:\n%s", shown)
					}
					for _, want := range []string{"reading the config", "all done"} {
						if !strings.Contains(hidden, want) {
							t.Errorf("a read without thinking lacks %q:\n%s", want, hidden)
						}
					}
					return
				}
				// Pi's own lines, then the newest five thinking entries and nothing older.
				if !strings.HasPrefix(shown, "one\ntwo\nthree\n\n") || !strings.HasPrefix(hidden, "one\ntwo\nthree") || strings.Contains(hidden, "[") {
					t.Errorf("a Pi read lost its own lines or its tail changed:\nshown:\n%s\nhidden:\n%s", shown, hidden)
				}
				for _, want := range []string{"[Thinking] thought 3", "[Thinking] thought 7"} {
					if !strings.Contains(shown, want) {
						t.Errorf("output lacks %q:\n%s", want, shown)
					}
				}
				if strings.Contains(shown, "thought 2") || strings.Contains(shown, "thought 1\n") {
					t.Errorf("a Pi read shows more than its newest %d thinking entries:\n%s", maxReadKindEntries, shown)
				}
			})
		}
	}
}

// The line count bounds a read that includes thinking as it does one that leaves it out.
func TestRead_LineCountBoundsThinkingToo(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	var entries [][2]string
	for i := 1; i <= 4; i++ {
		entries = append(entries, [2]string{"say", fmt.Sprintf("say-%d", i)}, [2]string{"thinking", fmt.Sprintf("think-%d", i)})
	}
	recordFeed(t, store, "qm-w1", entries...)
	shown, err := newService(store, noPaneCaptureRunner(t)).Read(t.Context(), "qm-w1", 3)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(shown, "say-1") || strings.Contains(shown, "think-2") || !strings.Contains(shown, "think-3") || !strings.Contains(shown, "think-4") {
		t.Errorf("three lines with thinking = %q, want the newest three entries: think-3, say-4 and think-4", shown)
	}
	hidden, err := newService(store, noPaneCaptureRunner(t)).ReadWithoutThinking(t.Context(), "qm-w1", 3)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(hidden, "think") || !strings.Contains(hidden, "say-2") || !strings.Contains(hidden, "say-4") {
		t.Errorf("three lines without thinking = %q, want the newest three says", hidden)
	}
}

func TestRead_LineCountBoundsTheFeed(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	var entries [][2]string
	for i := 1; i <= 6; i++ {
		entries = append(entries, [2]string{"say", fmt.Sprintf("line-%d", i)})
	}
	recordFeed(t, store, "qm-w1", entries...)
	svc := newService(store, noPaneCaptureRunner(t))
	two, err := svc.Read(t.Context(), "qm-w1", 2)
	if err != nil {
		t.Fatalf("read: %v", err)
	}
	if strings.Contains(two, "line-4") || !strings.Contains(two, "line-5") || !strings.Contains(two, "line-6") {
		t.Fatalf("lines=2 returned %q, want only the newest two entries", two)
	}
	// No count reads the default tail rather than nothing.
	all, err := svc.Read(t.Context(), "qm-w1", 0)
	if err != nil {
		t.Fatalf("read: %v", err)
	}
	if !strings.Contains(all, "line-1") || !strings.Contains(all, "line-6") {
		t.Fatalf("lines=0 returned %q, want the default tail", all)
	}
}

func TestRead_WithoutFeedFallsBackToActivityThenNothing(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	sessionID := "qm-read-activity"
	createManifest(t, store, sessionID, "worker", "")
	setAgent(t, store, sessionID, "pi")
	svc := newService(store, noPaneCaptureRunner(t))

	if output, err := svc.Read(t.Context(), sessionID, 10); err != nil || output != "(no recorded activity)" {
		t.Fatalf("nothing recorded: %q, %v", output, err)
	}
	writePiActivityState(t, sessionID, piActivityFixture{State: "working", Activity: "Editing main.go"})
	if output, err := svc.Read(t.Context(), sessionID, 10); err != nil || output != "Editing main.go" {
		t.Fatalf("activity snippet: %q, %v", output, err)
	}
}

// A plain terminal is read by capturing its pane, so it must be running.
func TestRead_PlainTerminalNotRunning(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createPlainManifest(t, store, "qm-w1", "worker1")

	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	_, err := svc.Read(t.Context(), "qm-w1", 50)
	if err == nil {
		t.Fatal("expected error for non-running session")
	}
}

// An agent worker reads as its feed, which is on disk: a worker whose tmux session
// is gone still reads, since that is when its master wants to see why it stopped.
func TestRead_StoppedAgentWorkerStillReadsItsFeed(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-stopped", "qm-master")
	recordFeed(t, store, "qm-stopped",
		[2]string{"instructions", "fix the login bug"},
		[2]string{"message", "Claude exited: exit status 1"},
	)
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		return "", &tmux.ExitError{Code: 1} // no session, no pane
	}}
	output, err := newService(store, runner).Read(t.Context(), "qm-stopped", 50)
	if err != nil {
		t.Fatalf("read of a stopped worker: %v", err)
	}
	if !strings.Contains(output, "Claude exited: exit status 1") {
		t.Fatalf("output lacks the recorded status:\n%s", output)
	}
}

// ---------------------------------------------------------------------------
// Report tests
// ---------------------------------------------------------------------------

func TestReport_Success(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	_, err := svc.Report(t.Context(), "qm-w1", "done: fixed the bug")
	if err != nil {
		t.Fatalf("report: %v", err)
	}
	if len(sent) == 0 {
		t.Fatal("expected send-keys call")
	}
	expected := "[WORKER:qm-w1] done: fixed the bug"
	if sent[0] != expected {
		t.Fatalf("expected %q, got %q", expected, sent[0])
	}
}

func TestReport_LogsCappedFeedEntry(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name string
		text string
		want string
	}{
		{name: "plain", text: "done: fixed the bug", want: "done: fixed the bug"},
		{name: "paragraph cap", text: "one\n\ntwo\n\nthree\n\nfour", want: "one\n\ntwo\n\nthree"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := setupStore(t)
			createManifest(t, store, "qm-master", "master", "master")
			createWorkerManifest(t, store, "qm-w1", "qm-master")
			svc := newService(store, idleAndSendRunner(new([]string)))
			if _, err := svc.Report(t.Context(), "qm-w1", tc.text); err != nil {
				t.Fatalf("report: %v", err)
			}
			log, err := os.ReadFile(state.SessionStateLogPath(store.Root(), "qm-w1"))
			if err != nil {
				t.Fatal(err)
			}
			line := strings.TrimSpace(string(log))
			var event state.StateEvent
			if err := json.Unmarshal([]byte(line), &event); err != nil {
				t.Fatalf("decode report event: %v", err)
			}
			entries, _ := event.Fields["chat_entries"].([]interface{})
			if len(entries) != 1 || entries[0].(map[string]interface{})["chat_kind"] != "report" || entries[0].(map[string]interface{})["chat_text"] != tc.want {
				t.Fatalf("report chat fields = %#v, want one report/%q entry", event.Fields, tc.want)
			}
			ss, err := state.LoadSessionStateAt(store.Root(), "qm-w1")
			if err != nil || ss == nil {
				t.Fatalf("load report state = %v, %v", ss, err)
			}
			if got := ss.Panes["agent"].LastChatAt; !got.Equal(event.Ts) {
				t.Fatalf("report LastChatAt = %s, want event timestamp %s", got, event.Ts)
			}
			if pane := ss.Panes["agent"]; pane.LastExchangeKind != "report" || !pane.LastExchangeAt.Equal(event.Ts) {
				t.Fatalf("report exchange = %q at %s, want report at %s", pane.LastExchangeKind, pane.LastExchangeAt, event.Ts)
			}
		})
	}
}

func TestReport_ParentLinkedSessionUsesWorkerPrefix(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-child", "qm-master")
	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	if _, err := svc.Report(t.Context(), "qm-child", "hello"); err != nil {
		t.Fatal(err)
	}
	if len(sent) != 1 || sent[0] != "[WORKER:qm-child] hello" {
		t.Fatalf("worker report payloads = %v", sent)
	}
	if _, err := svc.Report(t.Context(), "qm-child", strings.Repeat("x", LargeMessageThreshold+1)); err != nil {
		t.Fatal(err)
	}
	if len(sent) != 2 || !strings.HasPrefix(sent[1], "[WORKER:qm-child] Worker report available at ") {
		t.Fatalf("worker report pointer = %v", sent)
	}
	path := relayFilePathFromPointer(t, sent[1])
	t.Cleanup(func() { os.Remove(path) })
	content, err := os.ReadFile(path)
	if err != nil || !strings.HasPrefix(string(content), "[WORKER:qm-child] ") {
		t.Fatalf("worker report file = %q, err = %v", content, err)
	}
}

func TestReport_NoParentSession(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-solo", "solo", "")

	svc := newService(store, idleAndSendRunner(new([]string)))
	_, err := svc.Report(t.Context(), "qm-solo", "done")
	if err == nil {
		t.Fatal("expected error for session without parent")
	}
	if !strings.Contains(err.Error(), "parent") {
		t.Fatalf("expected parent-related error, got: %v", err)
	}
}

func TestReport_MasterNotRunning(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", &tmux.ExitError{Code: 1} // master not running
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	_, err := svc.Report(t.Context(), "qm-w1", "done")
	if err == nil {
		t.Fatal("expected error when master is not running")
	}
	if !strings.Contains(err.Error(), "not running") {
		t.Fatalf("expected 'not running' error, got: %v", err)
	}
}

func TestReport_LargeMessage_UsesFileIndirection(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	long := strings.Repeat("x", LargeMessageThreshold+1)
	_, err := svc.Report(t.Context(), "qm-w1", long)
	if err != nil {
		t.Fatalf("report: %v", err)
	}
	if len(sent) == 0 {
		t.Fatal("expected send-keys call")
	}
	if !strings.HasPrefix(sent[0], "[WORKER:qm-w1] ") {
		t.Fatalf("expected [WORKER:] prefix, got %q", sent[0])
	}
	if strings.Contains(sent[0], "Act on them") || strings.Contains(sent[0], "follow the instructions") {
		t.Fatalf("worker-report pointer must not be imperative, got %q", sent[0])
	}
	if !strings.Contains(sent[0], "qm-relay-") {
		t.Fatalf("expected pointer to the relay file, got %q", sent[0])
	}
}

// ---------------------------------------------------------------------------
// B2: Report file content must include sender prefix
// ---------------------------------------------------------------------------

func TestReport_LargeMessage_FileContentIncludesPrefix(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	long := strings.Repeat("x", LargeMessageThreshold+1)
	_, err := svc.Report(t.Context(), "qm-w1", long)
	if err != nil {
		t.Fatalf("report: %v", err)
	}
	if len(sent) == 0 {
		t.Fatal("expected send-keys call")
	}

	// Extract file path from pointer message. The pointer reads:
	// "[WORKER:qm-w1] Worker report available at <path>. Read it to see the results."
	const marker = " at "
	idx := strings.Index(sent[0], marker)
	if idx < 0 {
		t.Fatalf("could not locate relay path marker in pointer: %q", sent[0])
	}
	tail := sent[0][idx+len(marker):]
	end := strings.Index(tail, ".md")
	if end < 0 {
		t.Fatalf("could not locate relay path end in pointer: %q", sent[0])
	}
	path := tail[:end+3]
	defer os.Remove(path)

	content, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read relay file: %v", err)
	}

	// The file content must include the sender prefix so the receiver knows the sender.
	if !strings.Contains(string(content), "[WORKER:qm-w1]") {
		t.Errorf("relay file must contain sender prefix, got: %s", string(content)[:min(100, len(content))])
	}
}

// ---------------------------------------------------------------------------
// Workers tests
// ---------------------------------------------------------------------------

// W1: Workers() collapses all HasSession errors to status "stopped".
// Transient tmux failures (socket timeout, permission denied) should not be
// silently reported as "stopped" — that triggers ghost-pruning of workers
// that are actually running.
func TestWorkers_TmuxErrorNotMaskedAsStopped(t *testing.T) {
	t.Parallel()

	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	// HasSession returns an ExitError with connection-error stderr,
	// matching real tmux behavior (e.g. dead socket).
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", &tmux.ExitError{Code: 1, Stderr: "error connecting to /tmp/tmux-501/default (Permission denied)"}
		}
		return "", nil
	}}

	svc := newService(store, runner)

	workers, err := svc.Workers(t.Context(), "qm-master")

	// After fix: either returns an error OR uses a status other than "stopped".
	if err != nil {
		return // propagating the error is one valid fix
	}

	for _, w := range workers {
		if w.SessionID == "qm-w1" && w.Status == "stopped" {
			t.Error("tmux transport error should not be reported as 'stopped'; " +
				"should be 'error' or Workers() should return an error")
		}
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

func TestWorkers_ReturnsAllWithStatus(t *testing.T) {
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
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	workers, err := svc.Workers(t.Context(), "qm-master")
	if err != nil {
		t.Fatalf("workers: %v", err)
	}
	if len(workers) != 2 {
		t.Fatalf("expected 2 workers, got %d", len(workers))
	}

	statusMap := make(map[string]string)
	for _, w := range workers {
		statusMap[w.SessionID] = w.Status
	}
	if statusMap["qm-w1"] != "active" {
		t.Fatalf("expected qm-w1 active, got %q", statusMap["qm-w1"])
	}
	if statusMap["qm-w2"] != "stopped" {
		t.Fatalf("expected qm-w2 stopped, got %q", statusMap["qm-w2"])
	}
}

func TestWorkers_UsesHookDerivedPaneState(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-status-master", "master", "master")

	createWorkerManifest(t, store, "qm-status-working", "qm-status-master")
	createWorkerManifest(t, store, "qm-status-idle", "qm-status-master")
	createWorkerManifest(t, store, "qm-status-hookless", "qm-status-master")
	createWorkerManifest(t, store, "qm-status-dead", "qm-status-master")

	writeAgentPaneState(t, "qm-status-working", "working")
	writeAgentPaneState(t, "qm-status-idle", "idle")
	writeAgentPaneState(t, "qm-status-dead", "working")

	live := map[string]bool{
		tmux.SessionTarget("qm-status-working"):  true,
		tmux.SessionTarget("qm-status-idle"):     true,
		tmux.SessionTarget("qm-status-hookless"): true,
	}
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			target := args[len(args)-1]
			if live[target] {
				return "", nil
			}
			return "", &tmux.ExitError{Code: 1}
		}
		return "", &tmux.ExitError{Code: 1}
	}}

	svc := newService(store, runner)
	workers, err := svc.Workers(t.Context(), "qm-status-master")
	if err != nil {
		t.Fatalf("workers: %v", err)
	}

	statusByID := make(map[string]string)
	for _, w := range workers {
		statusByID[w.SessionID] = w.Status
	}
	want := map[string]string{
		"qm-status-working":  "working",
		"qm-status-idle":     "idle",
		"qm-status-hookless": "active",
		"qm-status-dead":     "stopped",
	}
	for id, expected := range want {
		if statusByID[id] != expected {
			t.Fatalf("%s status = %q, want %q", id, statusByID[id], expected)
		}
	}
}

func TestWorkers_CarriesTheCompactionOverlayOfLiveWorkers(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-compact-master", "master", "master")
	createWorkerManifest(t, store, "qm-compact-live", "qm-compact-master")
	createWorkerManifest(t, store, "qm-compact-idle", "qm-compact-master")
	createWorkerManifest(t, store, "qm-compact-dead", "qm-compact-master")
	since := time.Now().UTC().Add(-30 * time.Second).Truncate(time.Second)
	for _, id := range []string{"qm-compact-live", "qm-compact-dead"} {
		writeAgentPaneState(t, id, "working")
		if err := state.UpdateSessionState(id, func(ss *state.SessionState) bool {
			pane := ss.Panes[agentRole]
			pane.CompactingSince, pane.CompactingTrigger = since, "auto"
			ss.Panes[agentRole] = pane
			return true
		}); err != nil {
			t.Fatal(err)
		}
	}
	writeAgentPaneState(t, "qm-compact-idle", "idle")
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" && args[len(args)-1] != tmux.SessionTarget("qm-compact-dead") {
			return "", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	workers, err := newService(store, runner).Workers(t.Context(), "qm-compact-master")
	if err != nil {
		t.Fatalf("workers: %v", err)
	}
	got := make(map[string]WorkerInfo)
	for _, w := range workers {
		got[w.SessionID] = w
	}
	live := got["qm-compact-live"]
	if live.Status != "working" || live.Compacting == nil || live.Compacting.Trigger != "auto" || !live.Compacting.Since.Equal(since) {
		t.Fatalf("live worker = %+v, want working and compacting since %s", live, since)
	}
	if got["qm-compact-idle"].Compacting != nil || got["qm-compact-dead"].Compacting != nil {
		t.Fatalf("an idle or stopped worker is compacting: %+v, %+v", got["qm-compact-idle"], got["qm-compact-dead"])
	}
	data, err := json.Marshal(workers)
	if err != nil || strings.Count(string(data), `"compacting"`) != 1 {
		t.Fatalf("workers JSON = %s, err = %v: only the live worker carries compacting", data, err)
	}
}

func TestWorkers_NoWorkers(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")

	svc := newService(store, idleAndSendRunner(new([]string)))
	workers, err := svc.Workers(t.Context(), "qm-master")
	if err != nil {
		t.Fatalf("workers: %v", err)
	}
	if len(workers) != 0 {
		t.Fatalf("expected 0 workers, got %d", len(workers))
	}
}

func TestWorkers_AutoPrunesGhostEntries(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	// qm-w2 is in master's Workers list but has NO manifest (simulating prune)
	if err := store.AddWorker("qm-master", "qm-w2"); err != nil {
		t.Fatalf("add ghost worker: %v", err)
	}

	// Both workers dead (no tmux sessions)
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", &tmux.ExitError{Code: 1}
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	workers, err := svc.Workers(t.Context(), "qm-master")
	if err != nil {
		t.Fatalf("workers: %v", err)
	}

	// qm-w2 (no manifest + no tmux) should be auto-pruned from the list
	for _, w := range workers {
		if w.SessionID == "qm-w2" {
			t.Fatal("ghost worker qm-w2 (no manifest, no tmux) should have been auto-pruned")
		}
	}

	// Verify qm-w2 was removed from master's Workers list on disk
	remaining, err := store.GetWorkers("qm-master")
	if err != nil {
		t.Fatalf("get workers: %v", err)
	}
	for _, id := range remaining {
		if id == "qm-w2" {
			t.Fatal("ghost worker qm-w2 should have been removed from master's Workers list")
		}
	}
}

func TestWorkers_IncludesTitles(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")

	// Create worker with title
	m := state.Manifest{TmuxServer: "dev_previous",
		SessionID: "qm-w1",
		Title:     "Fix auth bug",
		Cwd:       "/tmp",
		Extra: map[string]json.RawMessage{
			"parent_session": json.RawMessage(`"qm-master"`),
		},
	}
	if err := store.Create(m); err != nil {
		t.Fatalf("create: %v", err)
	}
	if err := store.AddWorker("qm-master", "qm-w1"); err != nil {
		t.Fatalf("add worker: %v", err)
	}

	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	workers, err := svc.Workers(t.Context(), "qm-master")
	if err != nil {
		t.Fatalf("workers: %v", err)
	}
	if len(workers) != 1 {
		t.Fatalf("expected 1 worker, got %d", len(workers))
	}
	if workers[0].Title != "Fix auth bug" {
		t.Fatalf("expected title 'Fix auth bug', got %q", workers[0].Title)
	}
}

func TestWorkers_ReportsModeModelAndEffort(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	m := state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-w1", Title: "headless", Cwd: "/tmp",
		Agents: []state.AgentManifest{{
			Name: "claude", Role: "agent", Mode: state.ModeHeadless, Model: "haiku", ReasoningEffort: "medium",
			ActualModel: "claude-haiku-5-5", ActualReasoningEffort: "medium", ActualModelName: "Haiku",
		}},
		Extra: map[string]json.RawMessage{"parent_session": json.RawMessage(`"qm-master"`)},
	}
	if err := store.Create(m); err != nil {
		t.Fatal(err)
	}
	if err := store.AddWorker("qm-master", "qm-w1"); err != nil {
		t.Fatal(err)
	}
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	workers, err := newService(store, runner).Workers(t.Context(), "qm-master")
	if err != nil || len(workers) != 1 {
		t.Fatalf("workers = %v, %v", workers, err)
	}
	want := state.AgentRuntime{
		Mode: state.ModeHeadless, Model: "claude-haiku-5-5", ReasoningEffort: "medium", ModelName: "Haiku",
		RequestedModel: "haiku", RequestedReasoningEffort: "medium",
	}
	if workers[0].AgentRuntime != want {
		t.Fatalf("runtime = %+v, want %+v", workers[0].AgentRuntime, want)
	}
	out, err := json.Marshal(workers[0])
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{`"mode":"headless"`, `"model":"claude-haiku-5-5"`, `"model_name":"Haiku"`, `"reasoning_effort":"medium"`, `"requested_model":"haiku"`, `"requested_reasoning_effort":"medium"`, `"session_id":"qm-w1"`} {
		if !strings.Contains(string(out), key) {
			t.Errorf("worker JSON lacks %s: %s", key, out)
		}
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
