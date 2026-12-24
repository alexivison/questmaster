//go:build linux || darwin

package serve

import (
	"bytes"
	"context"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

type fakeTmuxRunner struct {
	sessions string
}

func testSnapshotter(store *state.Store, client *tmux.Client, now func() time.Time) *Snapshotter {
	if store == nil {
		store = state.OpenStore(state.StateRoot())
	}
	if client == nil {
		client = tmux.NewClient(fakeTmuxRunner{})
	}
	router := tmuxroute.New(store, map[string]*tmux.Client{"dev_previous": client}, func() string { return "dev_previous" }, nil)
	return NewSnapshotter(store, now, router)
}

func (r fakeTmuxRunner) Run(context.Context, ...string) (string, error) {
	return r.sessions, nil
}

type countingTmuxRunner struct {
	mu       sync.Mutex
	sessions string
	counts   map[string]int
}

func (r *countingTmuxRunner) Run(_ context.Context, args ...string) (string, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.counts == nil {
		r.counts = map[string]int{}
	}
	if len(args) > 0 {
		r.counts[args[0]]++
	}
	return r.sessions, nil
}

func (r *countingTmuxRunner) Count(command string) int {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.counts[command]
}

type manualChangeSource struct {
	ch chan Change
}

func newManualChangeSource() *manualChangeSource {
	return &manualChangeSource{ch: make(chan Change, 16)}
}

func (s *manualChangeSource) Subscribe(ctx context.Context) (<-chan Change, func()) {
	go func() { <-ctx.Done() }()
	return s.ch, func() {}
}

func (s *manualChangeSource) Close() error { return nil }

func (s *manualChangeSource) Publish(change Change) {
	s.ch <- change
}

func TestServerReadsAndPushesTrackerUpdates(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{
		Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
	}

	source, err := NewFileChangeSource(t.Context(), srv.Snapshotter, time.Hour)
	if err != nil {
		t.Fatalf("file change source: %v", err)
	}
	t.Cleanup(func() { _ = source.Close() })

	assertResponseTopic(t, sendRequest(t, srv, map[string]any{"id": "1", "method": "tracker"}), "tracker")
	_, dec := subscribeServe(t, srv, source)
	assertEventTopic(t, dec, "tracker")

	updateSessionActivity(t, env.now)
	seen := readEventsUntil(t, dec, func(env Envelope, seen map[string]bool) bool {
		return env.Type == "event" && env.Topic == "tracker" && envelopeContains(env, "Question: approve?")
	})
	if !seen["tracker"] {
		t.Fatalf("file-watch events = %v, want tracker", seen)
	}
}

func TestServerClockChangeWithoutStateTransitionProducesNoWirePush(t *testing.T) {
	env := seedServeFixture(t)
	changes := newManualChangeSource()
	srv := &Server{
		Snapshotter:  testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ChangeSource: changes,
	}

	conn, dec := subscribeServe(t, srv, changes)
	assertEventTopic(t, dec, "tracker")

	changes.Publish(clockChange())
	assertNoEvent(t, conn, dec, 250*time.Millisecond)
}

func TestServerDirSuggestReturnsPickerSuggestionsAndRecents(t *testing.T) {
	env := seedServeFixture(t)
	var gotQuery string
	srv := &Server{
		Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		DirQuerier: func(query string) ([]string, error) {
			gotQuery = query
			return []string{"/tmp/not-a-match", "/tmp/project-app", "/tmp/project-log"}, nil
		},
	}
	envResp := assertResponseTopic(t, sendRequest(t, srv, map[string]any{
		"id":     "dir",
		"method": "dir_suggest",
		"data":   map[string]any{"query": "project"},
	}), "dir_suggest")
	if gotQuery != "project" {
		t.Fatalf("dir query = %q, want project", gotQuery)
	}
	data, ok := envResp.Data.(map[string]any)
	if !ok {
		t.Fatalf("dir_suggest data = %#v, want object", envResp.Data)
	}
	suggestions := stringList(data["suggestions"])
	if !reflect.DeepEqual(suggestions, []string{"/tmp/project-app", "/tmp/project-log"}) {
		t.Fatalf("suggestions = %v, want ranked project matches", suggestions)
	}
	recents := stringList(data["recents"])
	if !stringListContains(recents, env.worktree) {
		t.Fatalf("recents = %v, want %s", recents, env.worktree)
	}
}

type serveFixture struct {
	store      *state.Store
	tmuxClient *tmux.Client
	now        time.Time
	worktree   string
}

func seedServeFixture(t *testing.T) serveFixture {
	t.Helper()

	root := filepath.Join(t.TempDir(), "state")
	worktree := filepath.Join(t.TempDir(), "worktree")
	if err := os.MkdirAll(worktree, 0o755); err != nil {
		t.Fatalf("create worktree: %v", err)
	}
	t.Setenv(state.StateRootEnv, root)

	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("state store: %v", err)
	}
	m := state.Manifest{TmuxServer: "dev_previous",
		SessionID:   "qm-demo",
		Title:       "Serve runtime JSON",
		Cwd:         worktree,
		SessionType: "master",
		Agents:      []state.AgentManifest{{Name: "codex", Role: "agent"}},
	}
	if err := store.Create(m); err != nil {
		t.Fatalf("create manifest: %v", err)
	}

	now := time.Date(2026, 6, 19, 4, 20, 0, 0, time.UTC)
	if err := state.SaveSessionState("qm-demo", &state.SessionState{
		SessionID: "qm-demo",
		Version:   state.SchemaVersion,
		Panes: map[string]state.PaneState{
			"agent": {
				Role:         "agent",
				Agent:        "codex",
				State:        "working",
				Activity:     "Bash: go test ./...",
				LastKind:     "PreToolUse",
				LastEvent:    now.Add(-2 * time.Minute),
				WorkingSince: now.Add(-2 * time.Minute),
			},
		},
	}); err != nil {
		t.Fatalf("save session state: %v", err)
	}

	return serveFixture{
		store:      store,
		tmuxClient: tmux.NewClient(fakeTmuxRunner{sessions: "qm-demo"}),
		now:        now,
		worktree:   worktree,
	}
}

func makeTestRepo(t *testing.T, name string) (string, string) {
	t.Helper()
	root := filepath.Join(t.TempDir(), name)
	gitDir := filepath.Join(root, ".git")
	if err := os.MkdirAll(gitDir, 0o755); err != nil {
		t.Fatalf("create git dir: %v", err)
	}
	projectID, err := filepath.EvalSymlinks(gitDir)
	if err != nil {
		t.Fatalf("resolve git dir: %v", err)
	}
	return filepath.Dir(projectID), projectID
}

func assertResponseTopic(t *testing.T, env Envelope, topic string) Envelope {
	t.Helper()
	if env.Type != "response" || env.Topic != topic || env.OK == nil || !*env.OK {
		t.Fatalf("response = %#v, want ok %s response", env, topic)
	}
	return env
}

func assertEventTopic(t *testing.T, dec *json.Decoder, topic string) Envelope {
	t.Helper()
	var env Envelope
	if err := dec.Decode(&env); err != nil {
		t.Fatalf("decode event %s: %v", topic, err)
	}
	if env.Type != "event" || env.Topic != topic {
		t.Fatalf("event = %#v, want %s event", env, topic)
	}
	return env
}

func stringList(value any) []string {
	raw, ok := value.([]any)
	if !ok {
		return nil
	}
	out := make([]string, 0, len(raw))
	for _, item := range raw {
		if s, ok := item.(string); ok {
			out = append(out, s)
		}
	}
	return out
}

func stringListContains(values []string, target string) bool {
	for _, value := range values {
		if value == target {
			return true
		}
	}
	return false
}

func sendMutation(t *testing.T, srv *Server, req map[string]any) Envelope {
	t.Helper()
	env := sendRequest(t, srv, req)
	if env.Type != "response" || env.OK == nil || !*env.OK {
		t.Fatalf("mutation response = %#v, want ok", env)
	}
	return env
}

// sendRequest returns HandleRequest's reply as a client reads it, encoded and
// decoded again.
func sendRequest(t *testing.T, srv *Server, req map[string]any) Envelope {
	t.Helper()
	raw, err := json.Marshal(req)
	if err != nil {
		t.Fatalf("encode request: %v", err)
	}
	var request Request
	if err := json.Unmarshal(raw, &request); err != nil {
		t.Fatalf("decode request: %v", err)
	}
	var wire bytes.Buffer
	if err := WriteEnvelope(json.NewEncoder(&wire), srv.HandleRequest(t.Context(), request)); err != nil {
		t.Fatalf("encode response: %v", err)
	}
	var env Envelope
	if err := json.NewDecoder(&wire).Decode(&env); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	return env
}

type recordedMutationCommand struct {
	Args  []string
	Stdin string
}

type recordingMutationRunner struct {
	mu       sync.Mutex
	commands []recordedMutationCommand
	err      error
}

func (r *recordingMutationRunner) RunMutationCommand(_ context.Context, args []string, stdin []byte) ([]byte, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.commands = append(r.commands, recordedMutationCommand{
		Args:  append([]string(nil), args...),
		Stdin: string(stdin),
	})
	if r.err != nil {
		return nil, r.err
	}
	return []byte(`{"delegated":true}`), nil
}

func (r *recordingMutationRunner) Reset() {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.commands = nil
}

func (r *recordingMutationRunner) Commands() []recordedMutationCommand {
	r.mu.Lock()
	defer r.mu.Unlock()
	out := make([]recordedMutationCommand, len(r.commands))
	copy(out, r.commands)
	return out
}

type blockingMutationRunner struct {
	started chan struct{}
}

func (r blockingMutationRunner) RunMutationCommand(ctx context.Context, _ []string, _ []byte) ([]byte, error) {
	close(r.started)
	<-ctx.Done()
	return nil, ctx.Err()
}

type recordingTmuxRunner struct {
	mu    sync.Mutex
	calls [][]string
}

func (r *recordingTmuxRunner) Run(_ context.Context, args ...string) (string, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.calls = append(r.calls, append([]string(nil), args...))
	if len(args) > 0 {
		switch args[0] {
		case "list-panes":
			return "0 0 agent", nil
		case "display-message":
			return "#{pane_title}", nil
		}
	}
	return "", nil
}

func (r *recordingTmuxRunner) Calls() [][]string {
	r.mu.Lock()
	defer r.mu.Unlock()
	out := make([][]string, len(r.calls))
	for i := range r.calls {
		out[i] = append([]string(nil), r.calls[i]...)
	}
	return out
}

// subscribeServe subscribes to the tracker the way the daemon does for a
// connection, over a pipe, and returns the client's end.
func subscribeServe(t *testing.T, srv *Server, source ChangeSource) (net.Conn, *json.Decoder) {
	t.Helper()
	req := map[string]any{"id": "sub", "method": "subscribe", "topics": []string{"tracker"}}
	assertResponseTopic(t, sendRequest(t, srv, req), "subscribe")
	server, client := net.Pipe()
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan error, 1)
	go func() {
		done <- srv.Subscribe(ctx, json.NewEncoder(server), Request{Method: "subscribe", Topics: []string{topicTracker}}, source)
	}()
	t.Cleanup(func() {
		cancel()
		_ = client.Close()
		receiveServeTestValue(t, done, "subscription to return")
		_ = server.Close()
	})
	return client, json.NewDecoder(client)
}

func updateSessionActivity(t *testing.T, now time.Time) {
	t.Helper()
	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.State = "blocked"
		pane.Activity = "Question: approve?"
		pane.LastKind = "Notification"
		pane.LastEvent = now.Add(-time.Minute)
		pane.WorkingSince = time.Time{}
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatalf("update session activity: %v", err)
	}
}

func readEventsUntil(t *testing.T, dec *json.Decoder, done func(Envelope, map[string]bool) bool) map[string]bool {
	t.Helper()
	seen := map[string]bool{}

	for {
		var env Envelope
		if err := dec.Decode(&env); err != nil {
			if netErr, ok := err.(net.Error); ok && netErr.Timeout() {
				t.Fatalf("timed out waiting for event; saw %v", seen)
			}
			t.Fatalf("decode event: %v; saw %v", err, seen)
		}
		if env.Type == "event" {
			seen[env.Topic] = true
		}
		if done(env, seen) {
			return seen
		}
	}
}

func assertNoEvent(t *testing.T, conn net.Conn, dec *json.Decoder, timeout time.Duration) {
	t.Helper()
	if err := conn.SetReadDeadline(time.Now().Add(timeout)); err != nil {
		t.Fatalf("set deadline: %v", err)
	}
	defer conn.SetReadDeadline(time.Time{}) //nolint:errcheck
	var env Envelope
	if err := dec.Decode(&env); err == nil && env.Type == "event" {
		t.Fatalf("unexpected event after idle change: %#v", env)
	}
}

func envelopeContains(env Envelope, needle string) bool {
	raw, _ := json.Marshal(env.Data)
	return strings.Contains(string(raw), needle)
}

// getRepoColor returns a repo's color under root and whether one is set.
func getRepoColor(root, identity string) (state.RepoColor, bool, error) {
	m, err := state.NewRepoColorStore(root).Load()
	rc, ok := m[identity]
	return rc, ok, err
}
