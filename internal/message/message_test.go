//go:build linux || darwin

package message

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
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
