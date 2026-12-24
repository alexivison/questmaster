//go:build linux || darwin

package serve

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/modelsuggest"
	"github.com/alexivison/questmaster/internal/sessionactivity"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/tracker"
	"github.com/fsnotify/fsnotify"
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
	return NewSnapshotter(store, client, now, router)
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

func TestSnapshotterSurfacesTracker(t *testing.T) {
	env := seedServeFixture(t)
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })

	got, err := snap.TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("Tracker: %v", err)
	}
	if got.Current == nil || got.Current.ID != "qm-demo" {
		t.Fatalf("tracker current = %#v, want qm-demo", got.Current)
	}
	if len(got.Sessions) != 1 {
		t.Fatalf("tracker sessions = %d, want 1", len(got.Sessions))
	}
	row := got.Sessions[0]
	if row.Status != "active" || row.State != "working" || row.LatestActivity != "Bash: go test ./..." {
		t.Fatalf("tracker row = %#v, want active working with latest activity", row)
	}
	if row.WorktreePath != env.worktree {
		t.Fatalf("worktree = %q, want %q", row.WorktreePath, env.worktree)
	}
}

func TestTrackerKeepsLiveUnsupportedSessionWithUnknownActivity(t *testing.T) {
	env := seedServeFixture(t)
	const retiredAgent = "retired-agent"
	if err := env.store.Update("qm-demo", func(m *state.Manifest) {
		m.Agents[0].Name = retiredAgent
	}); err != nil {
		t.Fatal(err)
	}
	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.Agent = retiredAgent
		pane.RunningTools = []state.RunningTool{{CallID: "call-1", Tool: "Read", StartedAt: env.now}}
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatal(err)
	}
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })

	for _, change := range []Change{{}, {SessionIDs: []string{"qm-demo"}}} {
		got, err := snap.TrackerForChange(change)
		if err != nil || len(got.Sessions) != 1 {
			t.Fatalf("tracker = %+v, %v; want one session", got, err)
		}
		row := got.Sessions[0]
		if row.Agent != retiredAgent || row.Status != "active" || row.State != "unknown" {
			t.Fatalf("tracker row = %+v, want the retired harness's live row with unknown activity", row)
		}
		if row.LatestActivity != "" || row.LastKind != "" || row.ElapsedSince != nil || row.Cast != nil {
			t.Fatalf("tracker row includes stale activity: %+v", row)
		}
	}
}

func TestSnapshotterWorkersFollowMasterReclass(t *testing.T) {
	env := seedServeFixture(t)
	if err := env.store.SetSessionClass("qm-demo", "wizard"); err != nil {
		t.Fatalf("set master class: %v", err)
	}
	if err := env.store.Create(state.Manifest{TmuxServer: "dev_previous",
		SessionID: "qm-worker",
		Cwd:       env.worktree,
		Agents:    []state.AgentManifest{{Name: "codex", Role: "agent"}},
		Display:   &state.DisplayMetadata{Class: "barbarian"},
		Extra:     map[string]json.RawMessage{"parent_session": json.RawMessage(`"qm-demo"`)},
	}); err != nil {
		t.Fatalf("create worker: %v", err)
	}
	snapshotter := testSnapshotter(env.store, tmux.NewClient(fakeTmuxRunner{sessions: "qm-demo\nqm-worker"}), func() time.Time { return env.now })
	classFor := func(snapshot TrackerSnapshot) string {
		for _, row := range snapshot.Sessions {
			if row.ID == "qm-worker" {
				return row.Class
			}
		}
		return ""
	}

	first, err := snapshotter.TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("first tracker snapshot: %v", err)
	}
	if got := classFor(first); got != "wizard" {
		t.Fatalf("worker class = %q, want master's wizard class", got)
	}

	if err := env.store.SetSessionClass("qm-demo", "bard"); err != nil {
		t.Fatalf("reclass master: %v", err)
	}
	second, err := snapshotter.TrackerForChange(Change{BroadTracker: true})
	if err != nil {
		t.Fatalf("second tracker snapshot: %v", err)
	}
	if got := classFor(second); got != "bard" {
		t.Fatalf("worker class after master reclass = %q, want bard", got)
	}
}

func TestSnapshotterTrackerSessionChangeProjectsArtifacts(t *testing.T) {
	env := seedServeFixture(t)
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	if _, err := snap.TrackerForChange(Change{}); err != nil {
		t.Fatalf("initial Tracker: %v", err)
	}

	planPath := filepath.Join(env.worktree, "docs", "plan.html")
	if err := os.MkdirAll(filepath.Dir(planPath), 0o755); err != nil {
		t.Fatalf("mkdir artifact dir: %v", err)
	}
	if err := os.WriteFile(planPath, []byte("<h1>Plan</h1>"), 0o644); err != nil {
		t.Fatalf("write artifact: %v", err)
	}
	missingPath := filepath.Join(env.worktree, "docs", "missing.html")
	if err := state.UpsertArtifactAt(state.StateRoot(), "qm-demo", state.Artifact{
		Kind:    "html",
		Path:    planPath,
		Label:   "Plan",
		AddedAt: "2026-06-19T04:19:00Z",
	}); err != nil {
		t.Fatalf("upsert plan artifact: %v", err)
	}
	if err := state.UpsertArtifactAt(state.StateRoot(), "qm-demo", state.Artifact{
		Kind:    "html",
		Path:    missingPath,
		AddedAt: "2026-06-19T04:21:00Z",
	}); err != nil {
		t.Fatalf("upsert missing artifact: %v", err)
	}
	if err := state.SaveSessionState("qm-demo", &state.SessionState{
		SessionID: "qm-demo",
		Version:   state.SchemaVersion,
		Panes:     map[string]state.PaneState{"agent": {Role: "agent", State: "working"}},
	}); err != nil {
		t.Fatalf("old hook rewrite: %v", err)
	}

	tracker, err := snap.TrackerForChange(Change{Topics: []string{topicTracker}, BroadTracker: true})
	if err != nil {
		t.Fatalf("TrackerForChange: %v", err)
	}
	artifacts := tracker.Sessions[0].Artifacts
	if len(artifacts) != 2 {
		t.Fatalf("artifacts = %#v, want two", artifacts)
	}
	if artifacts[0].Path != missingPath || artifacts[0].Label != "missing.html" || !artifacts[0].Missing {
		t.Fatalf("newest missing artifact = %#v", artifacts[0])
	}
	if artifacts[1].Path != planPath || artifacts[1].Label != "Plan" || artifacts[1].Missing {
		t.Fatalf("existing artifact = %#v", artifacts[1])
	}
	if len(tracker.Artifacts) != 2 {
		t.Fatalf("top-level artifacts = %#v, want two", tracker.Artifacts)
	}
	if tracker.Artifacts[0].SessionID != "qm-demo" || tracker.Artifacts[0].Path != missingPath {
		t.Fatalf("top-level newest artifact = %#v, want session-owned missing artifact", tracker.Artifacts[0])
	}
}

func TestSnapshotterIncludesQuests(t *testing.T) {
	env := seedServeFixture(t)
	if _, err := state.SaveQuestWithAttachmentsAt(env.store.Root(), state.Quest{
		ID:          "qst-serve",
		Content:     "Wire quests into serve",
		ProjectID:   "repo",
		ProjectPath: env.worktree,
		ProjectName: "questmaster",
		SessionID:   "qm-demo",
	}, nil, nil); err != nil {
		t.Fatalf("upsert quest: %v", err)
	}

	tracker, err := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }).TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("TrackerForChange: %v", err)
	}
	if len(tracker.Quests) != 1 || tracker.Quests[0].ID != "qst-serve" || tracker.Quests[0].ProjectPath != env.worktree {
		t.Fatalf("quests = %#v, want qst-serve", tracker.Quests)
	}
}

func TestSnapshotterProjectsCollapseHistoricalWorktrees(t *testing.T) {
	root := filepath.Join(t.TempDir(), "state")
	t.Setenv(state.StateRootEnv, root)
	t.Setenv("QUESTMASTER_SESSION", "")

	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("state store: %v", err)
	}
	repoRoot := filepath.Join(t.TempDir(), "questmaster")
	worktree := filepath.Join(t.TempDir(), "questmaster-worktree")
	gitDir := filepath.Join(repoRoot, ".git")
	worktreeGitDir := filepath.Join(gitDir, "worktrees", "questmaster-worktree")
	for _, dir := range []string{gitDir, worktree, worktreeGitDir} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatalf("mkdir %s: %v", dir, err)
		}
	}
	if err := os.WriteFile(filepath.Join(worktree, ".git"), []byte("gitdir: "+worktreeGitDir+"\n"), 0o644); err != nil {
		t.Fatalf("write worktree git file: %v", err)
	}
	if err := os.WriteFile(filepath.Join(worktreeGitDir, "commondir"), []byte("../..\n"), 0o644); err != nil {
		t.Fatalf("write commondir: %v", err)
	}
	for _, manifest := range []state.Manifest{
		{TmuxServer: "dev_previous", SessionID: "qm-main", Cwd: repoRoot, Title: "main"},
		{TmuxServer: "dev_previous", SessionID: "qm-worktree", Cwd: worktree, Title: "worktree"},
	} {
		if err := store.Create(manifest); err != nil {
			t.Fatalf("create manifest %s: %v", manifest.SessionID, err)
		}
	}
	projectID, err := filepath.EvalSymlinks(gitDir)
	if err != nil {
		t.Fatalf("resolve git dir: %v", err)
	}
	projectPath := filepath.Dir(projectID)
	if err := state.NewRepoColorStore(root).Set(projectID, "green"); err != nil {
		t.Fatalf("set repo color: %v", err)
	}

	tracker, err := testSnapshotter(store, tmux.NewClient(fakeTmuxRunner{}), time.Now).TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("TrackerForChange: %v", err)
	}
	if len(tracker.Projects) != 1 {
		t.Fatalf("projects = %#v, want one collapsed project", tracker.Projects)
	}
	project := tracker.Projects[0]
	if project.ID != projectID || project.Path != projectPath || project.Name != "questmaster" || project.Color != "green" {
		t.Fatalf("project = %#v, want id %q path %q name questmaster color green", project, projectID, projectPath)
	}
}

func TestSnapshotterProjectsUseDurableRepoSourcesWithoutManifests(t *testing.T) {
	root := filepath.Join(t.TempDir(), "state")
	t.Setenv(state.StateRootEnv, root)
	t.Setenv("QUESTMASTER_SESSION", "")

	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("state store: %v", err)
	}
	colorRoot, colorID := makeTestRepo(t, "dotfiles")
	artifactRoot, artifactID := makeTestRepo(t, "example-app")
	questRoot, questID := makeTestRepo(t, "scry")
	if err := state.NewRepoColorStore(root).Set(colorID, "green"); err != nil {
		t.Fatalf("set repo color: %v", err)
	}
	if err := state.UpsertArtifactAt(root, "qm-gone", state.Artifact{
		Kind:      "html",
		Path:      filepath.Join(artifactRoot, "plan.html"),
		ProjectID: artifactID,
		AddedAt:   "2026-07-03T05:00:00Z",
	}); err != nil {
		t.Fatalf("upsert repo artifact: %v", err)
	}
	if err := state.UpsertArtifactAt(root, "qm-gone", state.Artifact{
		Kind:      "html",
		Path:      filepath.Join(colorRoot, "weekly.html"),
		ProjectID: "_weekly",
		AddedAt:   "2026-07-03T05:01:00Z",
	}); err != nil {
		t.Fatalf("upsert bucket artifact: %v", err)
	}
	if _, err := state.SaveQuestWithAttachmentsAt(root, state.Quest{
		ID:          "qst-repo",
		Content:     "Repo quest",
		ProjectID:   questID,
		ProjectPath: questRoot,
		ProjectName: "scry",
	}, nil, nil); err != nil {
		t.Fatalf("upsert repo quest: %v", err)
	}
	if _, err := state.SaveQuestWithAttachmentsAt(root, state.Quest{
		ID:        "qst-bucket",
		Content:   "Bucket quest",
		ProjectID: "_migration",
	}, nil, nil); err != nil {
		t.Fatalf("upsert bucket quest: %v", err)
	}

	tracker, err := testSnapshotter(store, tmux.NewClient(fakeTmuxRunner{}), time.Now).TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("TrackerForChange: %v", err)
	}
	got := map[string]ProjectSnapshot{}
	for _, project := range tracker.Projects {
		got[project.ID] = project
		if strings.HasPrefix(project.ID, "_") {
			t.Fatalf("projects included pseudo bucket: %#v", tracker.Projects)
		}
	}
	for _, id := range []string{colorID, artifactID, questID} {
		if _, ok := got[id]; !ok {
			t.Fatalf("project %q missing from %#v", id, tracker.Projects)
		}
	}
	if got[colorID].Color != "green" {
		t.Fatalf("repo color project = %#v, want green", got[colorID])
	}
	if len(got) != 3 {
		t.Fatalf("projects = %#v, want only durable real repos", tracker.Projects)
	}
}

func TestSnapshotterSessionChangeRefreshesArtifactsFromRegistry(t *testing.T) {
	env := seedServeFixture(t)
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	if _, err := snap.TrackerForChange(Change{}); err != nil {
		t.Fatalf("initial Tracker: %v", err)
	}

	path := filepath.Join(env.worktree, "docs", "plan.html")
	if err := state.UpsertArtifactAt(state.StateRoot(), "qm-demo", state.Artifact{
		Kind:    "html",
		Path:    path,
		Label:   "Plan",
		AddedAt: "2026-06-19T04:21:00Z",
	}); err != nil {
		t.Fatalf("upsert artifact: %v", err)
	}
	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.Activity = "UserPromptSubmit"
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatalf("message state update: %v", err)
	}

	tracker, err := snap.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if err != nil {
		t.Fatalf("TrackerForChange: %v", err)
	}
	if len(tracker.Artifacts) != 1 || tracker.Artifacts[0].Path != path {
		t.Fatalf("top-level artifacts = %#v, want registry artifact", tracker.Artifacts)
	}
	if len(tracker.Sessions[0].Artifacts) != 1 || tracker.Sessions[0].Artifacts[0].Path != path {
		t.Fatalf("session artifacts = %#v, want registry artifact", tracker.Sessions[0].Artifacts)
	}
}

func TestServerSocketReadsAndPushesTrackerUpdates(t *testing.T) {
	env := seedServeFixture(t)
	socketPath := tempSocketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	srv := &Server{
		SocketPath:    socketPath,
		Snapshotter:   testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval: time.Hour,
	}
	errc := serveInBackground(t, ctx, srv, socketPath)

	conn, enc, dec := dialServe(t, socketPath)
	defer conn.Close() //nolint:errcheck
	writeRequest(t, enc, map[string]any{"id": "1", "method": "tracker"})
	assertResponseTopic(t, dec, "tracker")
	writeRequest(t, enc, map[string]any{
		"id":     "sub",
		"method": "subscribe",
		"topics": []string{"tracker"},
	})
	assertResponseTopic(t, dec, "subscribe")
	assertEventTopic(t, dec, "tracker")

	updateSessionActivity(t, env.now)
	seen := readEventsUntil(t, dec, func(env Envelope, seen map[string]bool) bool {
		return env.Type == "event" && env.Topic == "tracker" && envelopeContains(env, "Question: approve?")
	})
	if !seen["tracker"] {
		t.Fatalf("file-watch events = %v, want tracker", seen)
	}

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

func TestServerSocketRestrictsOwnerAccess(t *testing.T) {
	env := seedServeFixture(t)
	socketDir := filepath.Join("/tmp", fmt.Sprintf("qm-serve-mode-%d", time.Now().UnixNano()))
	t.Cleanup(func() { os.RemoveAll(socketDir) }) //nolint:errcheck
	socketPath := filepath.Join(socketDir, "serve.sock")
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	srv := &Server{
		SocketPath:    socketPath,
		Snapshotter:   testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval: time.Hour,
	}
	errc := serveInBackground(t, ctx, srv, socketPath)

	dirInfo, err := os.Stat(socketDir)
	if err != nil {
		t.Fatalf("stat socket dir: %v", err)
	}
	if got := dirInfo.Mode().Perm(); got != 0o700 {
		t.Fatalf("socket dir mode = %03o, want 700", got)
	}
	socketInfo, err := os.Stat(socketPath)
	if err != nil {
		t.Fatalf("stat socket: %v", err)
	}
	if got := socketInfo.Mode().Perm(); got != 0o600 {
		t.Fatalf("socket mode = %03o, want 600", got)
	}

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

func TestSnapshotterTrackerCachesTmuxListSessions(t *testing.T) {
	env := seedServeFixture(t)
	runner := &countingTmuxRunner{sessions: "qm-demo"}
	snap := testSnapshotter(env.store, tmux.NewClient(runner), func() time.Time { return env.now })

	if _, err := snap.TrackerForChange(Change{}); err != nil {
		t.Fatalf("first Tracker: %v", err)
	}
	if _, err := snap.TrackerForChange(Change{}); err != nil {
		t.Fatalf("second Tracker: %v", err)
	}
	if got := runner.Count("list-sessions"); got != 1 {
		t.Fatalf("list-sessions calls = %d, want cached single call", got)
	}
	snap.Invalidate(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if _, err := snap.TrackerForChange(Change{}); err != nil {
		t.Fatalf("Tracker after invalidate: %v", err)
	}
	if got := runner.Count("list-sessions"); got != 1 {
		t.Fatalf("list-sessions calls after state invalidate = %d, want cached single call", got)
	}
	lifecycle := mergeChanges(
		Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}, Lifecycle: true},
		Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}},
	)
	if !lifecycle.Lifecycle {
		t.Fatalf("merged lifecycle change lost its lifecycle flag: %#v", lifecycle)
	}
	snap.Invalidate(lifecycle)
	if _, err := snap.TrackerForChange(Change{}); err != nil {
		t.Fatalf("Tracker after lifecycle invalidate: %v", err)
	}
	if got := runner.Count("list-sessions"); got != 2 {
		t.Fatalf("list-sessions calls after lifecycle invalidate = %d, want 2", got)
	}
}

func TestSnapshotterTrackerIncrementalSessionChangeReusesCachedSnapshot(t *testing.T) {
	env := seedServeFixture(t)
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	fetches := 0
	snap.fetcher = func(tracker.SessionInfo) (tracker.TrackerSnapshot, error) {
		fetches++
		return tracker.TrackerSnapshot{
			ObservedAt: env.now,
			Sessions: []tracker.SessionRow{{
				ID:          "qm-demo",
				Title:       "Serve runtime JSON",
				Status:      "active",
				SessionType: "master",
				Agent:       "codex",
			}},
		}, nil
	}

	if _, err := snap.TrackerForChange(Change{}); err != nil {
		t.Fatalf("initial Tracker: %v", err)
	}
	updateSessionActivity(t, env.now)
	got, err := snap.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if err != nil {
		t.Fatalf("incremental Tracker: %v", err)
	}
	if fetches != 1 {
		t.Fatalf("full tracker fetches = %d, want only initial fetch", fetches)
	}
	if got.Sessions[0].State != "blocked" || got.Sessions[0].LatestActivity != "Question: approve?" {
		t.Fatalf("incremental tracker row = %#v, want blocked Question activity", got.Sessions)
	}
}

func TestSnapshotterManifestChangeRefreshesAgentAndRepo(t *testing.T) {
	env := seedServeFixture(t)
	if err := env.store.Update("qm-demo", func(m *state.Manifest) {
		m.Title = "probe"
		m.Cwd = "/tmp"
		m.Agents = nil
	}); err != nil {
		t.Fatalf("seed shell manifest: %v", err)
	}
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	initial, err := snap.TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("initial Tracker: %v", err)
	}
	if initial.Sessions[0].Agent != "" {
		t.Fatalf("initial agent = %q, want empty shell row", initial.Sessions[0].Agent)
	}

	repoRoot := filepath.Join(t.TempDir(), "adopted")
	if err := os.MkdirAll(filepath.Join(repoRoot, ".git"), 0o755); err != nil {
		t.Fatalf("create adopted repo: %v", err)
	}
	if err := env.store.Update("qm-demo", func(m *state.Manifest) {
		m.Cwd = repoRoot
		m.Agents = []state.AgentManifest{{Name: "claude", Role: "agent", CLI: "claude"}}
	}); err != nil {
		t.Fatalf("adopt manifest: %v", err)
	}

	change := (&FileChangeSource{stateRoot: env.store.Root()}).sessionManifestChange("qm-demo")
	if !change.BroadTracker {
		t.Fatalf("manifest change = %#v, want broad tracker refresh", change)
	}
	snap.Invalidate(change)
	got, err := snap.TrackerForChange(change)
	if err != nil {
		t.Fatalf("manifest-change Tracker: %v", err)
	}
	row := got.Sessions[0]
	if row.Agent != "claude" {
		t.Fatalf("agent = %q, want claude", row.Agent)
	}
	if row.WorktreePath != repoRoot || row.Repo.Name != "adopted" || row.Repo.Identity == "" {
		t.Fatalf("row repo/worktree = %#v, want adopted repo at %s", row, repoRoot)
	}
}

func TestSnapshotterTrackerSessionChangeKeepsCachedObservedAtUntilRowChanges(t *testing.T) {
	env := seedServeFixture(t)
	now := env.now
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return now })

	cached, err := snap.TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("initial Tracker: %v", err)
	}
	now = env.now.Add(time.Second)
	got, err := snap.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if err != nil {
		t.Fatalf("no-op session Tracker: %v", err)
	}
	if !reflect.DeepEqual(got, cached) {
		t.Fatalf("no-op session tracker = %#v, want cached %#v", got, cached)
	}

	updateSessionActivity(t, now)
	now = env.now.Add(2 * time.Second)
	got, err = snap.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if err != nil {
		t.Fatalf("changed session Tracker: %v", err)
	}
	if !got.ObservedAt.Equal(now) {
		t.Fatalf("changed ObservedAt = %v, want %v", got.ObservedAt, now)
	}
	if got.Sessions[0].State != "blocked" || got.Sessions[0].LatestActivity != "Question: approve?" {
		t.Fatalf("changed tracker row = %#v, want blocked Question activity", got.Sessions)
	}
}

func TestSnapshotterTrackerBroadRepoColorChangeCoalescedWithSessionRefreshes(t *testing.T) {
	env := seedServeFixture(t)
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	color := "#111111"
	fetches := 0
	snap.fetcher = func(tracker.SessionInfo) (tracker.TrackerSnapshot, error) {
		fetches++
		return tracker.TrackerSnapshot{
			ObservedAt: env.now,
			Sessions: []tracker.SessionRow{{
				ID:           "qm-demo",
				Title:        "Serve runtime JSON",
				Status:       "active",
				State:        "working",
				SessionType:  "master",
				Agent:        "codex",
				RepoColor:    color,
				DisplayColor: color,
			}},
		}, nil
	}

	if _, err := snap.TrackerForChange(Change{}); err != nil {
		t.Fatalf("initial Tracker: %v", err)
	}
	color = "#222222"
	broad := topicChange(topicTracker)
	broad.BroadTracker = true
	merged := mergeChanges(broad, Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if !merged.BroadTracker || len(merged.SessionIDs) != 1 {
		t.Fatalf("merged change lost its shape: %#v", merged)
	}
	snap.Invalidate(merged)
	got, err := snap.TrackerForChange(merged)
	if err != nil {
		t.Fatalf("merged Tracker: %v", err)
	}
	if fetches != 2 {
		t.Fatalf("full tracker fetches = %d, want a rebuild after repo color change", fetches)
	}
	if got.Sessions[0].DisplayColor != "#222222" || got.Sessions[0].Repo.Color != "#222222" {
		t.Fatalf("merged tracker row = %#v, want refreshed #222222 color", got.Sessions)
	}
}

func TestSnapshotterClockReconcilesDoneToIdle(t *testing.T) {
	env := seedServeFixture(t)
	now := env.now
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return now })

	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.State = "done"
		pane.Activity = "Finished"
		pane.LastKind = "Stop"
		pane.LastEvent = now.Add(-state.DoneToIdleGrace + time.Second)
		pane.WorkingSince = time.Time{}
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatalf("write done state: %v", err)
	}
	if _, err := snap.TrackerForChange(Change{}); err != nil {
		t.Fatalf("initial Tracker: %v", err)
	}

	now = env.now.Add(state.DoneToIdleGrace)
	got, err := snap.TrackerForChange(clockChange())
	if err != nil {
		t.Fatalf("clock Tracker: %v", err)
	}
	if got.Sessions[0].State != "idle" || got.Sessions[0].LatestActivity != "Finished" {
		t.Fatalf("clock tracker row = %#v, want reconciled idle state", got.Sessions)
	}
}

func TestSnapshotterClockLoadsTypicalWhenDoneRowFindsRunningTool(t *testing.T) {
	env := seedServeFixture(t)
	now := env.now
	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.State = "done"
		pane.Activity = "Finished"
		pane.LastKind = "Stop"
		pane.LastEvent = now.Add(-time.Second)
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatalf("seed done state: %v", err)
	}
	for _, sample := range []time.Duration{4, 6, 8} {
		if err := state.RecordToolDurationAt(t.Context(), env.store.Root(), "codex", "Bash", "go test", sample*time.Second); err != nil {
			t.Fatalf("record duration: %v", err)
		}
	}
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return now })
	snap.fetcher = func(tracker.SessionInfo) (tracker.TrackerSnapshot, error) {
		return tracker.TrackerSnapshot{ObservedAt: env.now, Sessions: []tracker.SessionRow{{
			ID: "qm-demo", Status: "active", State: "done", Agent: "codex",
		}}}, nil
	}
	if _, err := snap.TrackerForChange(Change{}); err != nil {
		t.Fatalf("initial Tracker: %v", err)
	}
	startedAt := now
	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.State = "working"
		pane.LastEvent = startedAt
		pane.RunningTools = []state.RunningTool{{CallID: "call-1", Tool: "Bash", Command: "go test", StartedAt: startedAt}}
		pane.Tool = "Bash"
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatalf("seed running tool: %v", err)
	}
	stored, err := state.LoadSessionStateAt(env.store.Root(), "qm-demo")
	if err != nil || stored.Panes["agent"].State != "working" {
		t.Fatalf("stored running state = %+v, err %v", stored, err)
	}
	now = now.Add(time.Second)
	got, err := snap.TrackerForChange(clockChange())
	if err != nil {
		t.Fatalf("clock Tracker: %v", err)
	}
	if cast := got.Sessions[0].Cast; cast == nil || cast.TypicalMS != 6000 {
		t.Fatalf("clock row = %+v, want cast typical_ms 6000", got.Sessions[0])
	}
}

func TestServerClockChangeWithoutStateTransitionProducesNoWirePush(t *testing.T) {
	env := seedServeFixture(t)
	socketPath := tempSocketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	changes := newManualChangeSource()
	srv := &Server{
		SocketPath:    socketPath,
		Snapshotter:   testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval: time.Hour,
		ChangeSource:  changes,
	}
	errc := serveInBackground(t, ctx, srv, socketPath)

	conn, enc, dec := dialServe(t, socketPath)
	defer conn.Close() //nolint:errcheck
	writeRequest(t, enc, map[string]any{
		"id":     "sub",
		"method": "subscribe",
		"topics": []string{"tracker"},
	})
	assertResponseTopic(t, dec, "subscribe")
	assertEventTopic(t, dec, "tracker")

	changes.Publish(clockChange())
	assertNoEvent(t, conn, dec, 250*time.Millisecond)

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

func TestFileChangeSourceClassifiesArtifactsJSONAsSessionChange(t *testing.T) {
	env := seedServeFixture(t)
	watcher, err := fsnotify.NewWatcher()
	if err != nil {
		t.Fatalf("create watcher: %v", err)
	}
	t.Cleanup(func() { _ = watcher.Close() })
	source := &FileChangeSource{
		snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		watcher:     watcher,
		stateRoot:   env.store.Root(),
		watched:     map[string]struct{}{},
	}

	change := source.classify(filepath.Join(env.store.Root(), "qm-demo", "artifacts.json"))

	if !reflect.DeepEqual(change.Topics, []string{topicTracker}) {
		t.Fatalf("topics = %v, want tracker", change.Topics)
	}
	if !reflect.DeepEqual(change.SessionIDs, []string{"qm-demo"}) {
		t.Fatalf("session ids = %v, want qm-demo", change.SessionIDs)
	}

	change = source.classify(filepath.Join(env.store.Root(), "qm-demo.json"))
	if !reflect.DeepEqual(change.Topics, []string{topicTracker}) || !reflect.DeepEqual(change.SessionIDs, []string{"qm-demo"}) ||
		!change.BroadTracker || !change.Lifecycle {
		t.Fatalf("manifest change = %#v, want broad lifecycle tracker change for qm-demo", change)
	}

	change = source.classify(state.ArtifactsRegistryPath(env.store.Root()))
	if !reflect.DeepEqual(change.Topics, []string{topicTracker}) || !change.BroadTracker || len(change.SessionIDs) != 0 {
		t.Fatalf("root artifacts change = %#v, want broad tracker change", change)
	}

	change = source.classify(state.QuestsRegistryPath(env.store.Root()))
	if !reflect.DeepEqual(change.Topics, []string{topicTracker}) || !change.BroadTracker || len(change.SessionIDs) != 0 {
		t.Fatalf("root quests change = %#v, want broad tracker change", change)
	}
}

func TestManifestClassWriteBroadRefreshReadsPersistedClass(t *testing.T) {
	env := seedServeFixture(t)
	snapshotter := testSnapshotter(env.store, tmux.NewClient(fakeTmuxRunner{sessions: "qm-demo"}), func() time.Time { return env.now })
	first, err := snapshotter.TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("initial tracker snapshot: %v", err)
	}
	if len(first.Sessions) != 1 || first.Sessions[0].Class != "" {
		t.Fatalf("initial master row = %#v, want no class before job runs", first.Sessions)
	}

	watcher, err := fsnotify.NewWatcher()
	if err != nil {
		t.Fatalf("create watcher: %v", err)
	}
	defer watcher.Close() //nolint:errcheck
	source := &FileChangeSource{
		snapshotter: snapshotter,
		watcher:     watcher,
		stateRoot:   env.store.Root(),
		watched:     map[string]struct{}{},
	}
	if _, err := env.store.SetSessionClassIfMissing("qm-demo", "wizard"); err != nil {
		t.Fatalf("backfill manifest class: %v", err)
	}
	change := source.classify(filepath.Join(env.store.Root(), "qm-demo.json"))
	if !change.BroadTracker || !change.Lifecycle {
		t.Fatalf("manifest event = %#v, want broad lifecycle rebuild", change)
	}

	updated, err := snapshotter.TrackerForChange(change)
	if err != nil {
		t.Fatalf("tracker snapshot after manifest event: %v", err)
	}
	if len(updated.Sessions) != 1 || updated.Sessions[0].Class != "wizard" {
		t.Fatalf("updated master rows = %#v, want persisted wizard class", updated.Sessions)
	}
}

func TestFileChangeSourceWatchesOnlyManifestDirectories(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	for _, id := range []string{"qm-manifest", "qm-orphan"} {
		if err := os.Mkdir(filepath.Join(root, id), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	manifest := filepath.Join(root, "qm-manifest.json")
	if err := os.WriteFile(manifest, []byte("{}"), 0o600); err != nil {
		t.Fatal(err)
	}
	source, err := NewFileChangeSource(t.Context(), testSnapshotter(state.OpenStore(root), tmux.NewClient(fakeTmuxRunner{}), nil), time.Hour)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	assertWatches := func(want ...string) {
		t.Helper()
		source.mu.Lock()
		defer source.mu.Unlock()
		if len(source.watched) != len(want) {
			t.Fatalf("watched=%v, want %v", source.watched, want)
		}
		for _, path := range want {
			if _, ok := source.watched[path]; !ok {
				t.Fatalf("%s not watched: %v", path, source.watched)
			}
		}
	}
	assertWatches(root, filepath.Join(root, "qm-manifest"))
	if err := os.Remove(manifest); err != nil {
		t.Fatal(err)
	}
	if err := source.watchSessionDir("qm-manifest"); err != nil {
		t.Fatal(err)
	}
	assertWatches(root)
	if err := os.WriteFile(filepath.Join(root, "qm-orphan.json"), []byte("{}"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := source.watchSessionDir("qm-orphan"); err != nil {
		t.Fatal(err)
	}
	assertWatches(root, filepath.Join(root, "qm-orphan"))
}

func TestFileChangeSourceSlowSubscriberCoalescesWithoutBlockingOthers(t *testing.T) {
	t.Parallel()
	slow := make(chan Change, 1)
	fast := make(chan Change, 2)
	source := &FileChangeSource{subscribers: map[chan Change]struct{}{slow: {}, fast: {}}}
	source.publish(topicChange(topicModels))
	done := make(chan struct{})
	go func() {
		source.publish(topicChange(topicDirSuggest))
		close(done)
	}()
	_ = receiveServeTestValue(t, done, "second publish to finish")
	if got := receiveServeTestValue(t, slow, "slow subscriber update"); !got.Affects(topicTracker) || !got.Affects(topicTmuxHooks) || !got.TmuxHooks.Refresh {
		t.Fatalf("slow subscriber did not coalesce to all topics: %+v", got)
	}
	first := receiveServeTestValue(t, fast, "first fast subscriber update")
	second := receiveServeTestValue(t, fast, "second fast subscriber update")
	if !reflect.DeepEqual(first.Topics, []string{topicModels}) || !reflect.DeepEqual(second.Topics, []string{topicDirSuggest}) {
		t.Fatalf("fast subscriber missed changes: first=%+v second=%+v", first, second)
	}
}

func TestFileChangeSourceClassifiesStateJSONLAsSessionChange(t *testing.T) {
	env := seedServeFixture(t)
	source := &FileChangeSource{
		snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		stateRoot:   env.store.Root(),
	}

	for _, name := range []string{"state.jsonl", "state.jsonl.1"} {
		change := source.classify(filepath.Join(env.store.Root(), "qm-demo", name))
		if !reflect.DeepEqual(change.Topics, []string{topicTracker}) {
			t.Fatalf("%s topics = %v, want tracker", name, change.Topics)
		}
		if !reflect.DeepEqual(change.SessionIDs, []string{"qm-demo"}) {
			t.Fatalf("%s session ids = %v, want qm-demo", name, change.SessionIDs)
		}
		if change.BroadTracker || change.Lifecycle {
			t.Fatalf("%s change = %#v, want narrow session tracker change", name, change)
		}
	}
}

type manualFileChangeTimer struct {
	initial time.Duration
	fired   chan time.Time
	resets  chan time.Duration
}

func (t *manualFileChangeTimer) C() <-chan time.Time { return t.fired }
func (t *manualFileChangeTimer) Stop() bool          { return true }
func (t *manualFileChangeTimer) Reset(d time.Duration) bool {
	t.resets <- d
	return true
}

func TestFileChangeSourceBurstFlushesAtMaxWait(t *testing.T) {
	const (
		sessionID  = "qm-burst"
		eventCount = 20
	)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	changes := make(chan Change, 1)
	source := &FileChangeSource{
		stateRoot:   t.TempDir(),
		subscribers: map[chan Change]struct{}{changes: {}},
		watched:     map[string]struct{}{},
	}
	events := make(chan fsnotify.Event)
	eventErrors := make(chan error)
	timers := make(chan *manualFileChangeTimer, 2)
	newTimer := func(d time.Duration) fileChangeTimer {
		timer := &manualFileChangeTimer{
			initial: d,
			fired:   make(chan time.Time, 1),
			resets:  make(chan time.Duration, eventCount),
		}
		timers <- timer
		return timer
	}
	done := make(chan struct{})
	source.wg.Add(1)
	go func() {
		source.runWith(ctx, 0, events, eventErrors, newTimer)
		close(done)
	}()
	path := filepath.Join(source.stateRoot, sessionID, "state.json")
	event := fsnotify.Event{Name: path, Op: fsnotify.Write}
	events <- event
	debounce := receiveServeTestValue(t, timers, "debounce timer")
	maxWait := receiveServeTestValue(t, timers, "max-wait timer")
	if debounce.initial != watchDebounceWindow || maxWait.initial != watchDebounceMaxWait {
		t.Fatalf("initial timers = %s and %s, want debounce %s and max wait %s", debounce.initial, maxWait.initial, watchDebounceWindow, watchDebounceMaxWait)
	}
	for range eventCount - 1 {
		events <- event
		if got := receiveServeTestValue(t, debounce.resets, "debounce timer reset"); got != watchDebounceWindow {
			t.Fatalf("debounce reset = %s, want %s", got, watchDebounceWindow)
		}
	}
	select {
	case change := <-changes:
		t.Fatalf("burst flushed before max wait: %+v", change)
	default:
	}
	maxWait.fired <- time.Time{}
	change := receiveServeTestValue(t, changes, "max-wait change notification")
	if !change.Affects(topicTracker) || !slices.Contains(change.SessionIDs, sessionID) {
		t.Fatalf("max-wait change = %+v", change)
	}
	cancel()
	_ = receiveServeTestValue(t, done, "file change source to stop")
}

func TestServerSessionMutationEndpointsReexecQM(t *testing.T) {
	env := seedServeFixture(t)
	socketPath := tempSocketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	runner := &recordingMutationRunner{}
	srv := &Server{
		SocketPath:     socketPath,
		Snapshotter:    testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval:  time.Hour,
		MutationRunner: runner,
	}
	errc := serveInBackground(t, ctx, srv, socketPath)

	tests := []struct {
		name      string
		request   map[string]any
		wantArgs  []string
		wantStdin string
	}{
		{
			name: "delete",
			request: map[string]any{
				"id":     "delete",
				"method": "delete",
				"data":   map[string]any{"session_id": "qm-old"},
			},
			wantArgs: []string{"session", "delete", "qm-old"},
		},
		{
			name: "continue",
			request: map[string]any{
				"id":     "continue",
				"method": "continue",
				"data":   map[string]any{"session_id": "qm-stopped"},
			},
			wantArgs: []string{"session", "continue", "qm-stopped"},
		},
		{
			name: "dashboard terminal",
			request: map[string]any{
				"id":     "dashboard-terminal",
				"method": "dashboard.terminal",
				"data":   map[string]any{"cwd": "/tmp/project"},
			},
			wantArgs: []string{"tmux", "dashboard-shell", "--cwd", "/tmp/project"},
		},
		{
			name: "tui",
			request: map[string]any{
				"id":     "tui",
				"method": "tui",
				"data":   map[string]any{"session_id": "qm-headless"},
			},
			wantArgs: []string{"worker", "tui", "qm-headless"},
		},
		{
			name: "headless",
			request: map[string]any{
				"id":     "headless",
				"method": "headless",
				"data":   map[string]any{"session_id": "qm-tui-worker"},
			},
			wantArgs: []string{"worker", "headless", "qm-tui-worker"},
		},
		{
			name: "spawn",
			request: map[string]any{
				"id":     "spawn",
				"method": "spawn",
				"data": map[string]any{
					"master_id": "qm-master",
					"title":     "worker title",
					"cwd":       "/tmp/worker",
					"agent":     "codex",
					"prompt":    "work this",
				},
			},
			wantArgs:  []string{"worker", "spawn", "--cwd", "/tmp/worker", "--agent", "codex", "--prompt-file", "-", "--master", "qm-master", "--", "worker title"},
			wantStdin: "work this",
		},
		{
			name: "start",
			request: map[string]any{
				"id":     "start",
				"method": "start",
				"data": map[string]any{
					"title":  "session title",
					"cwd":    "/tmp/project",
					"agent":  "codex",
					"color":  "violet",
					"class":  "wizard",
					"prompt": "start this",
				},
			},
			wantArgs:  []string{"session", "new", "--cwd", "/tmp/project", "--agent", "codex", "--color", "violet", "--class", "wizard", "--prompt-file", "-", "--", "session title"},
			wantStdin: "start this",
		},
		{
			name: "start shell",
			request: map[string]any{
				"id":     "start-shell",
				"method": "start",
				"data": map[string]any{
					"title": "plain terminal",
					"cwd":   "/tmp/project",
					"shell": "true",
				},
			},
			wantArgs: []string{"session", "new", "--cwd", "/tmp/project", "--shell", "--", "plain terminal"},
		},
		{
			// An unrecognized model is forwarded verbatim: the harness, not
			// questmaster, decides whether a model exists.
			name: "start with model override",
			request: map[string]any{
				"id":     "start-model",
				"method": "start",
				"data": map[string]any{
					"cwd":   "/tmp/project",
					"agent": "claude",
					"model": "claude-opus-9-unreleased",
				},
			},
			wantArgs: []string{"session", "new", "--cwd", "/tmp/project", "--agent", "claude", "--model", "claude-opus-9-unreleased"},
		},
		{
			name: "start shell ignores a model",
			request: map[string]any{
				"id":     "start-shell-model",
				"method": "start",
				"data": map[string]any{
					"cwd":   "/tmp/project",
					"shell": "true",
					"model": "claude-opus-5",
				},
			},
			wantArgs: []string{"session", "new", "--cwd", "/tmp/project", "--shell"},
		},
		{
			name: "spawn with model override",
			request: map[string]any{
				"id":     "spawn-model",
				"method": "spawn",
				"data": map[string]any{
					"master_id": "qm-master",
					"cwd":       "/tmp/worker",
					"agent":     "codex",
					"model":     "gpt-5.6-sol",
				},
			},
			wantArgs: []string{"worker", "spawn", "--cwd", "/tmp/worker", "--agent", "codex", "--model", "gpt-5.6-sol", "--master", "qm-master"},
		},
		{
			name: "start with reasoning effort override",
			request: map[string]any{
				"id":     "start-effort",
				"method": "start",
				"data": map[string]any{
					"cwd":              "/tmp/project",
					"agent":            "claude",
					"reasoning_effort": "max",
				},
			},
			wantArgs: []string{"session", "new", "--cwd", "/tmp/project", "--agent", "claude", "--reasoning-effort", "max"},
		},
		{
			name: "start shell ignores a reasoning effort",
			request: map[string]any{
				"id":     "start-shell-effort",
				"method": "start",
				"data": map[string]any{
					"cwd":              "/tmp/project",
					"shell":            "true",
					"reasoning_effort": "max",
				},
			},
			wantArgs: []string{"session", "new", "--cwd", "/tmp/project", "--shell"},
		},
		{
			name: "spawn with reasoning effort override",
			request: map[string]any{
				"id":     "spawn-effort",
				"method": "spawn",
				"data": map[string]any{
					"master_id":        "qm-master",
					"cwd":              "/tmp/worker",
					"agent":            "codex",
					"reasoning_effort": "high",
				},
			},
			wantArgs: []string{"worker", "spawn", "--cwd", "/tmp/worker", "--agent", "codex", "--reasoning-effort", "high", "--master", "qm-master"},
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			runner.Reset()
			env := sendMutation(t, socketPath, tc.request)
			if env.Type != "response" || env.OK == nil || !*env.OK {
				t.Fatalf("mutation response = %#v, want ok", env)
			}
			got := runner.Commands()
			if len(got) != 1 {
				t.Fatalf("commands = %#v, want one", got)
			}
			if !reflect.DeepEqual(got[0].Args, tc.wantArgs) || got[0].Stdin != tc.wantStdin {
				t.Fatalf("command = %#v, want args %#v stdin %q", got[0], tc.wantArgs, tc.wantStdin)
			}
		})
	}

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

func TestDashboardTerminalMutationNeedsCwd(t *testing.T) {
	runner := &recordingMutationRunner{}
	srv := &Server{MutationRunner: runner}
	_, err := srv.mutate(context.Background(), Request{Method: "dashboard.terminal", Data: json.RawMessage(`{}`)})
	if err == nil || !strings.Contains(err.Error(), "cwd is required") {
		t.Fatalf("mutate error = %v, want cwd is required", err)
	}
	if commands := runner.Commands(); len(commands) != 0 {
		t.Fatalf("commands = %#v, want none", commands)
	}
}

func TestSessionMutationsRejectLegacyAgentField(t *testing.T) {
	for _, method := range []string{"start", "spawn"} {
		t.Run(method, func(t *testing.T) {
			runner := &recordingMutationRunner{}
			srv := &Server{MutationRunner: runner}
			_, err := srv.mutate(context.Background(), Request{
				Method: method,
				Data:   json.RawMessage(`{"primary":"codex"}`),
			})
			if err == nil || !strings.Contains(err.Error(), `unsupported field "primary"`) {
				t.Fatalf("mutate error = %v, want unsupported field error", err)
			}
			if commands := runner.Commands(); len(commands) != 0 {
				t.Fatalf("commands = %#v, want none", commands)
			}
		})
	}
}

func TestMutationMethodRegistryDrivesRouting(t *testing.T) {
	methods := mutationMethodNames()
	if len(methods) == 0 {
		t.Fatal("mutation registry is empty")
	}
	for _, method := range methods {
		if !isMutationMethod(method) {
			t.Fatalf("registered mutation method %q is not routed as a mutation", method)
		}
		if !isMutationMethod("mutation." + method) {
			t.Fatalf("registered mutation method %q is not routed through mutation. prefix", method)
		}
	}
	for _, method := range []string{"mutate", "unknown", "mutation.unknown", "tracker", "relay", "broadcast", "mutation.relay", "mutation.broadcast"} {
		if isMutationMethod(method) {
			t.Fatalf("unregistered method %q routed as mutation", method)
		}
	}
}

func TestQuestEditMutationUpdatesAndClearsProject(t *testing.T) {
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	if _, err := state.SaveQuestWithAttachmentsAt(store.Root(), state.Quest{
		ID:          "qst-edit",
		Content:     "Original",
		ProjectID:   "repo-a",
		ProjectPath: "/tmp/repo-a",
		ProjectName: "Repo A",
	}, nil, nil); err != nil {
		t.Fatalf("seed quest: %v", err)
	}
	server := &Server{Snapshotter: &Snapshotter{store: store}}

	editData, _ := json.Marshal(map[string]string{
		"quest_id":        "qst-edit",
		"content":         "Updated",
		"project_changed": "true",
		"project_id":      "repo-b",
		"project_path":    "/tmp/repo-b",
		"project_name":    "Repo B",
	})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.edit", Data: editData}); err != nil {
		t.Fatalf("edit quest project: %v", err)
	}
	quests, err := state.LoadQuestsAt(store.Root())
	if err != nil {
		t.Fatalf("load edited quest: %v", err)
	}
	if len(quests) != 1 || quests[0].ProjectID != "repo-b" || quests[0].ProjectPath != "/tmp/repo-b" || quests[0].ProjectName != "Repo B" {
		t.Fatalf("edited quest = %#v, want repo-b metadata", quests)
	}

	clearData, _ := json.Marshal(map[string]string{
		"quest_id":        "qst-edit",
		"content":         "Updated",
		"project_changed": "true",
	})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.edit", Data: clearData}); err != nil {
		t.Fatalf("clear quest project: %v", err)
	}
	quests, err = state.LoadQuestsAt(store.Root())
	if err != nil {
		t.Fatalf("load cleared quest: %v", err)
	}
	if len(quests) != 1 || quests[0].ProjectID != "" || quests[0].ProjectPath != "" || quests[0].ProjectName != "" {
		t.Fatalf("cleared quest = %#v, want no project metadata", quests)
	}
}

func TestQuestMutationsSetClearLeaveTagsUnchangedAndRejectInvalid(t *testing.T) {
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	server := &Server{Snapshotter: &Snapshotter{store: store}}
	addData, _ := json.Marshal(map[string]any{
		"content": "Tagged through socket",
		"types":   []string{"Research", "BUG"},
		"size":    "m",
	})
	added, err := server.mutate(t.Context(), Request{Method: "quest.add", Data: addData})
	if err != nil {
		t.Fatalf("add tagged quest: %v", err)
	}
	addedQuest, ok := added.(state.Quest)
	if !ok || strings.Join(addedQuest.Types, ",") != "bug,research" || addedQuest.Size != "M" {
		t.Fatalf("add response = %#v, want canonical quest tags", added)
	}

	editData, _ := json.Marshal(map[string]any{
		"quest_id": addedQuest.ID,
		"types":    []string{"Feature"},
		"size":     "S",
	})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.edit", Data: editData}); err != nil {
		t.Fatalf("set quest tags: %v", err)
	}
	assertQuestTags(t, store, addedQuest.ID, []string{"feature"}, "S")

	unchangedData, _ := json.Marshal(map[string]string{"quest_id": addedQuest.ID, "content": "Edited without tag fields"})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.edit", Data: unchangedData}); err != nil {
		t.Fatalf("edit without tag fields: %v", err)
	}
	assertQuestTags(t, store, addedQuest.ID, []string{"feature"}, "S")

	clearData, _ := json.Marshal(map[string]any{"quest_id": addedQuest.ID, "types": []string{}, "size": ""})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.edit", Data: clearData}); err != nil {
		t.Fatalf("clear quest tags: %v", err)
	}
	assertQuestTags(t, store, addedQuest.ID, nil, "")

	for _, tc := range []struct {
		name string
		data map[string]any
		want string
	}{
		{name: "invalid type on add", data: map[string]any{"content": "Invalid", "types": []string{"urgent"}}, want: "invalid quest type"},
		{name: "invalid size on add", data: map[string]any{"content": "Invalid", "size": "XL"}, want: "invalid quest size"},
		{name: "invalid type on edit", data: map[string]any{"quest_id": addedQuest.ID, "types": []string{"urgent"}}, want: "invalid quest type"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			data, _ := json.Marshal(tc.data)
			method := "quest.add"
			if tc.data["quest_id"] != nil {
				method = "quest.edit"
			}
			if _, err := server.mutate(t.Context(), Request{Method: method, Data: data}); err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("mutation error = %v, want %q", err, tc.want)
			}
		})
	}
}

func assertQuestTags(t *testing.T, store *state.Store, id string, wantTypes []string, wantSize string) {
	t.Helper()
	quests, err := state.LoadQuestsAt(store.Root())
	if err != nil {
		t.Fatalf("load quest tags: %v", err)
	}
	for _, quest := range quests {
		if quest.ID == id {
			if !slices.Equal(quest.Types, wantTypes) || quest.Size != wantSize {
				t.Fatalf("quest tags = %v / %q, want %v / %q", quest.Types, quest.Size, wantTypes, wantSize)
			}
			return
		}
	}
	t.Fatalf("quest %q missing", id)
}

func TestQuestSnapshotsCarryOptionalTags(t *testing.T) {
	snapshots := questSnapshots([]state.Quest{
		{ID: "qst-tagged", Content: "Tagged", Types: []string{"bug", "research"}, Size: "M"},
		{ID: "qst-untagged", Content: "Untagged"},
	})
	if len(snapshots) != 2 || strings.Join(snapshots[0].Types, ",") != "bug,research" || snapshots[0].Size != "M" {
		t.Fatalf("tagged quest snapshots = %#v", snapshots)
	}
	if len(snapshots[1].Types) != 0 || snapshots[1].Size != "" {
		t.Fatalf("untagged quest snapshot = %#v, want no tags", snapshots[1])
	}
}

func TestQuestMutationsResolveAProjectSentAsAPathOnly(t *testing.T) {
	t.Parallel()
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	root := filepath.Join(t.TempDir(), "realm")
	sub := filepath.Join(root, "app")
	if err := os.MkdirAll(filepath.Join(root, ".git"), 0o755); err != nil {
		t.Fatalf("git dir: %v", err)
	}
	if err := os.MkdirAll(sub, 0o755); err != nil {
		t.Fatalf("sub dir: %v", err)
	}
	wantID, wantPath, wantName, err := state.ResolveQuestProject(t.TempDir(), sub, true)
	if err != nil || wantID == "" || wantName != "realm" || wantPath != sub {
		t.Fatalf("resolve %s = %q %q %q, %v", sub, wantID, wantPath, wantName, err)
	}
	server := &Server{Snapshotter: &Snapshotter{store: store}}

	addData, _ := json.Marshal(map[string]string{"content": "Typed path", "project_path": sub})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.add", Data: addData}); err != nil {
		t.Fatalf("add quest: %v", err)
	}
	quests, err := state.LoadQuestsAt(store.Root())
	if err != nil {
		t.Fatalf("load quests: %v", err)
	}
	if len(quests) != 1 || quests[0].ProjectID != wantID || quests[0].ProjectPath != wantPath || quests[0].ProjectName != wantName {
		t.Fatalf("added quest = %#v, want the CLI's project %q %q %q", quests, wantID, wantPath, wantName)
	}

	other := filepath.Join(t.TempDir(), "other")
	if err := os.MkdirAll(filepath.Join(other, ".git"), 0o755); err != nil {
		t.Fatalf("other git dir: %v", err)
	}
	editData, _ := json.Marshal(map[string]string{"quest_id": quests[0].ID, "content": "Typed path", "project_changed": "true", "project_path": other})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.edit", Data: editData}); err != nil {
		t.Fatalf("edit quest: %v", err)
	}
	quests, err = state.LoadQuestsAt(store.Root())
	if err != nil {
		t.Fatalf("load edited quests: %v", err)
	}
	if len(quests) != 1 || quests[0].ProjectName != "other" || quests[0].ProjectPath != other || quests[0].ProjectID == wantID {
		t.Fatalf("edited quest = %#v, want the other repo", quests)
	}

	rejected := map[string]struct {
		path string
		want string
	}{
		"outside a repo":          {path: t.TempDir(), want: "not in a git repo"},
		"missing dir in a repo":   {path: filepath.Join(root, "missing"), want: "not a directory"},
		"file in a repo":          {path: writeQuestTestFile(t, root), want: "not a directory"},
		"relative to serve's cwd": {path: "realm/app", want: "must be absolute"},
		"another user's home":     {path: "~nobody/realm", want: "must be absolute"},
	}
	for name, tc := range rejected {
		data, _ := json.Marshal(map[string]string{"content": "Nowhere", "project_path": tc.path})
		if _, err := server.mutate(t.Context(), Request{Method: "quest.add", Data: data}); err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Fatalf("%s: add %q: err = %v, want %q", name, tc.path, err, tc.want)
		}
	}
}

func writeQuestTestFile(t *testing.T, dir string) string {
	t.Helper()
	path := filepath.Join(dir, "notes.txt")
	if err := os.WriteFile(path, []byte("x"), 0o644); err != nil {
		t.Fatalf("write file: %v", err)
	}
	return path
}

func TestExpandHomeExpandsOnlyTheUsersHome(t *testing.T) {
	t.Parallel()
	home, err := os.UserHomeDir()
	if err != nil {
		t.Skipf("no home: %v", err)
	}
	cases := map[string]string{
		"~":          home,
		"~/Code/x":   filepath.Join(home, "Code/x"),
		"~nobody/x":  "~nobody/x",
		"/abs/~/x":   "/abs/~/x",
		"relative/x": "relative/x",
	}
	for in, want := range cases {
		if got := state.ExpandHome(in); got != want {
			t.Fatalf("ExpandHome(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestArtifactDeleteMutationRemovesSessionAndGlobalArtifacts(t *testing.T) {
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	server := &Server{Snapshotter: &Snapshotter{store: store}}
	tests := []struct {
		name     string
		mutation map[string]string
		seed     func() error
		wantPath string
	}{
		{
			name:     "session artifact",
			mutation: map[string]string{"path": "/tmp/session-report.html", "session_id": "qm-demo"},
			seed: func() error {
				return state.UpsertArtifactAt(store.Root(), "qm-demo", state.Artifact{Path: "/tmp/session-report.html"})
			},
			wantPath: "/tmp/session-report.html",
		},
		{
			name:     "global artifact",
			mutation: map[string]string{"path": "/tmp/global-report.html"},
			seed: func() error {
				return state.UpsertArtifactAt(store.Root(), "qm-other", state.Artifact{Path: "/tmp/global-report.html"})
			},
			wantPath: "/tmp/global-report.html",
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if err := tc.seed(); err != nil {
				t.Fatalf("seed artifact: %v", err)
			}
			data, err := json.Marshal(tc.mutation)
			if err != nil {
				t.Fatalf("encode mutation: %v", err)
			}
			if _, err := server.mutate(t.Context(), Request{Method: "artifact.delete", Data: data}); err != nil {
				t.Fatalf("delete artifact: %v", err)
			}
			artifacts, err := state.LoadArtifactsGlobal(store.Root())
			if err != nil {
				t.Fatalf("load artifacts: %v", err)
			}
			if anyArtifactHasPath(artifacts, tc.wantPath) {
				t.Fatalf("artifacts = %#v, want %q removed", artifacts, tc.wantPath)
			}
		})
	}
}

func TestArtifactDeleteMutationRemovesEverySessionAndFile(t *testing.T) {
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "shared.md")
	if err := os.WriteFile(path, []byte("shared"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"qm-a", "qm-b"} {
		if err := state.UpsertArtifactAt(store.Root(), id, state.Artifact{Path: path}); err != nil {
			t.Fatal(err)
		}
	}
	artifacts, err := state.LoadArtifactsGlobal(store.Root())
	if err != nil || len(artifacts) != 1 {
		t.Fatalf("registry = %#v, %v", artifacts, err)
	}
	snapshots := artifactSnapshots(artifacts)
	if len(snapshots) != 1 || snapshots[0].ID != artifacts[0].ID || !reflect.DeepEqual(snapshots[0].SessionIDs, []string{"qm-a", "qm-b"}) {
		t.Fatalf("snapshot = %#v", snapshots)
	}
	server := &Server{Snapshotter: &Snapshotter{store: store}}
	data, err := json.Marshal(map[string]string{"id": artifacts[0].ID, "session_id": "qm-a"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := server.mutate(t.Context(), Request{Method: "artifact.delete", Data: data}); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(path); !os.IsNotExist(err) {
		t.Fatalf("file remains: %v", err)
	}
	artifacts, err = state.LoadArtifactsGlobal(store.Root())
	if err != nil || len(artifacts) != 0 {
		t.Fatalf("registry after delete = %#v, %v", artifacts, err)
	}
}

func anyArtifactHasPath(artifacts []state.Artifact, path string) bool {
	for _, artifact := range artifacts {
		if artifact.Path == path {
			return true
		}
	}
	return false
}

func TestServerDirSuggestReturnsPickerSuggestionsAndRecents(t *testing.T) {
	env := seedServeFixture(t)
	socketPath := tempSocketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	var gotQuery string
	srv := &Server{
		SocketPath:    socketPath,
		Snapshotter:   testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval: time.Hour,
		DirQuerier: func(query string) ([]string, error) {
			gotQuery = query
			return []string{"/tmp/not-a-match", "/tmp/project-app", "/tmp/project-log"}, nil
		},
	}
	errc := serveInBackground(t, ctx, srv, socketPath)

	conn, enc, dec := dialServe(t, socketPath)
	defer conn.Close() //nolint:errcheck
	writeRequest(t, enc, map[string]any{
		"id":     "dir",
		"method": "dir_suggest",
		"data":   map[string]any{"query": "project"},
	})
	envResp := assertResponseTopic(t, dec, "dir_suggest")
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

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

func TestServerModelsTopicCanReturnFullNativeInventory(t *testing.T) {
	const modelCount = 205
	entries := make([]string, modelCount)
	for i := range entries {
		entries[i] = fmt.Sprintf(`{"id":"model-%03d","name":"Model %d","provider":"example"}`, i, i)
	}
	script := "#!/bin/sh\ncat <<'MODELS'\n" +
		`{"type":"response","command":"get_available_models","success":true,"data":{"models":[` + strings.Join(entries, ",") + "]}}\nMODELS\n"
	pi := filepath.Join(t.TempDir(), "pi")
	if err := os.WriteFile(pi, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PI_BIN", pi)
	t.Setenv("QUESTMASTER_STATE_ROOT", t.TempDir())
	srv := &Server{}
	for _, tc := range []struct {
		name, request string
		wantCount     int
	}{
		{"picker inventory", `{"agent":"pi","role":"worker","limit":20,"all_native":true}`, modelCount},
		{"limited suggestions", `{"agent":"pi","role":"worker","limit":20}`, 20},
	} {
		t.Run(tc.name, func(t *testing.T) {
			response, err := srv.models(t.Context(), Request{Data: json.RawMessage(tc.request)})
			if err != nil {
				t.Fatal(err)
			}
			got := response.(modelsuggest.Suggestions)
			if got.Source != modelsuggest.SourceHarness || len(got.Models) != tc.wantCount {
				t.Fatalf("source = %q, got %d models, want %d native models", got.Source, len(got.Models), tc.wantCount)
			}
		})
	}
}

func TestServerModelsTopicServesSuggestionsForOneAgent(t *testing.T) {
	env := seedServeFixture(t)
	// Never reach the network from a test: with fetching off and no cache,
	// suggestions rely only on recents and the persisted role default —
	// there is no hardcoded per-harness floor anymore.
	t.Setenv(modelsuggest.CatalogURLEnv, "off")
	if err := env.store.Create(state.Manifest{TmuxServer: "dev_previous",
		SessionID: "qm-recent-claude",
		Cwd:       t.TempDir(),
		Agents:    []state.AgentManifest{{Name: "claude", Role: "agent", Model: "claude-opus-9-unreleased"}},
	}); err != nil {
		t.Fatalf("seed recent model: %v", err)
	}
	if err := state.NewRoleDefaultsStore(env.store.Root()).Set("claude", "master", state.RoleDefault{Model: "opus"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}
	socketPath := tempSocketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	srv := &Server{
		SocketPath:    socketPath,
		Snapshotter:   testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval: time.Hour,
	}
	errc := serveInBackground(t, ctx, srv, socketPath)

	conn, enc, dec := dialServe(t, socketPath)
	defer conn.Close() //nolint:errcheck

	writeRequest(t, enc, map[string]any{
		"id":     "models",
		"method": "models",
		"data":   map[string]any{"agent": "claude", "role": "master"},
	})
	envResp := assertResponseTopic(t, dec, "models")
	data, ok := envResp.Data.(map[string]any)
	if !ok {
		t.Fatalf("models data = %#v, want object", envResp.Data)
	}
	if data["agent"] != "claude" || data["role"] != "master" {
		t.Fatalf("models data = %#v, want claude/master", data)
	}
	if data["default"] != "opus" {
		t.Fatalf("models default = %#v, want the persisted role default opus", data["default"])
	}
	models, ok := data["models"].([]any)
	if !ok || len(models) != 2 {
		t.Fatalf("models = %#v, want the recent model plus the backfilled persisted default", data["models"])
	}

	// limit caps the ranked, dynamic part of the list, but the persisted
	// default always survives past it (it's backfilled after truncation) —
	// so limit=1 here still yields 2: the one ranked entry plus the default.
	writeRequest(t, enc, map[string]any{
		"id":     "models-limit",
		"method": "models",
		"data":   map[string]any{"agent": "claude", "role": "master", "limit": 1},
	})
	limited := assertResponseTopic(t, dec, "models")
	limitedData, ok := limited.Data.(map[string]any)
	if !ok {
		t.Fatalf("models limit data = %#v, want object", limited.Data)
	}
	limitedModels, ok := limitedData["models"].([]any)
	if !ok || len(limitedModels) != 2 {
		t.Fatalf("models with limit=1 = %#v, want the one ranked entry plus the backfilled default", limitedData["models"])
	}

	// query filters the list: a substring that matches nothing must yield no
	// models, even the backfilled persisted default.
	writeRequest(t, enc, map[string]any{
		"id":     "models-query-match",
		"method": "models",
		"data":   map[string]any{"agent": "claude", "role": "master", "query": "unreleased"},
	})
	matched := assertResponseTopic(t, dec, "models")
	matchedData, ok := matched.Data.(map[string]any)
	if !ok {
		t.Fatalf("models query data = %#v, want object", matched.Data)
	}
	matchedModels, _ := matchedData["models"].([]any)
	if len(matchedModels) == 0 {
		t.Fatalf("models query=unreleased = %#v, want at least the recent model", matchedData["models"])
	}

	writeRequest(t, enc, map[string]any{
		"id":     "models-query-nomatch",
		"method": "models",
		"data":   map[string]any{"agent": "claude", "role": "master", "query": "zzz-does-not-match-anything"},
	})
	unmatched := assertResponseTopic(t, dec, "models")
	unmatchedData, ok := unmatched.Data.(map[string]any)
	if !ok {
		t.Fatalf("models query data = %#v, want object", unmatched.Data)
	}
	if unmatchedModels, _ := unmatchedData["models"].([]any); len(unmatchedModels) != 0 {
		t.Fatalf("models with a non-matching query = %#v, want none", unmatchedData["models"])
	}

	// refresh must decode without error (its cache-bypass effect is covered
	// at the modelsuggest package level).
	writeRequest(t, enc, map[string]any{
		"id":     "models-refresh",
		"method": "models",
		"data":   map[string]any{"agent": "claude", "role": "master", "refresh": true},
	})
	assertResponseTopic(t, dec, "models")

	// A request without an agent is a client error, not an empty list.
	writeRequest(t, enc, map[string]any{"id": "models-missing", "method": "models"})
	var errEnv Envelope
	if err := dec.Decode(&errEnv); err != nil {
		t.Fatalf("decode models error envelope: %v", err)
	}
	if errEnv.OK == nil || *errEnv.OK || errEnv.Error == "" {
		t.Fatalf("models without an agent = %#v, want an error envelope", errEnv)
	}

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

func TestServerReasoningEffortsTopicServesLevelsForOneAgentAndModel(t *testing.T) {
	env := seedServeFixture(t)
	socketPath := tempSocketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	srv := &Server{
		SocketPath:    socketPath,
		Snapshotter:   testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval: time.Hour,
		ReasoningEfforts: func(_ context.Context, agentName, model string) []string {
			if agentName == "codex" && model == "gpt-6-luna" {
				return []string{"low", "medium", "high", "xhigh", "max"}
			}
			return nil
		},
	}
	errc := serveInBackground(t, ctx, srv, socketPath)

	conn, enc, dec := dialServe(t, socketPath)
	defer conn.Close() //nolint:errcheck

	if err := state.NewRoleDefaultsStore(env.store.Root()).Set("codex", "master", state.RoleDefault{ReasoningEffort: "xhigh"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}

	writeRequest(t, enc, map[string]any{
		"id":     "reasoning-efforts",
		"method": "reasoning_efforts",
		"data":   map[string]any{"agent": "codex", "role": "master", "model": "gpt-6-luna"},
	})
	envResp := assertResponseTopic(t, dec, "reasoning_efforts")
	data, ok := envResp.Data.(map[string]any)
	if !ok {
		t.Fatalf("reasoning_efforts data = %#v, want object", envResp.Data)
	}
	if data["agent"] != "codex" || data["role"] != "master" {
		t.Fatalf("reasoning_efforts data = %#v, want codex/master", data)
	}
	if data["default"] != "xhigh" {
		t.Fatalf("reasoning_efforts default = %#v, want the persisted role default xhigh", data["default"])
	}
	efforts := stringList(data["efforts"])
	if !reflect.DeepEqual(efforts, []string{"low", "medium", "high", "xhigh", "max"}) {
		t.Fatalf("reasoning_efforts efforts = %v, want the reported gpt-6-luna levels", efforts)
	}

	// An unrecognized Codex model has no reported levels and no forced
	// default either.
	writeRequest(t, enc, map[string]any{
		"id":     "reasoning-efforts-model-unknown",
		"method": "reasoning_efforts",
		"data":   map[string]any{"agent": "codex", "role": "worker", "model": "example-model"},
	})
	unknownResp := assertResponseTopic(t, dec, "reasoning_efforts")
	unknownData, ok := unknownResp.Data.(map[string]any)
	if !ok {
		t.Fatalf("reasoning_efforts data = %#v, want object", unknownResp.Data)
	}
	if unknownData["default"] != "" {
		t.Fatalf("reasoning_efforts default = %#v, want no configured default", unknownData["default"])
	}
	if len(stringList(unknownData["efforts"])) != 0 {
		t.Fatalf("reasoning_efforts efforts = %#v, want none for an unrecognized Codex model", unknownData["efforts"])
	}

	// A request without an agent is a client error, not an empty list.
	writeRequest(t, enc, map[string]any{"id": "reasoning-efforts-missing", "method": "reasoning_efforts"})
	var errEnv Envelope
	if err := dec.Decode(&errEnv); err != nil {
		t.Fatalf("decode reasoning_efforts error envelope: %v", err)
	}
	if errEnv.OK == nil || *errEnv.OK || errEnv.Error == "" {
		t.Fatalf("reasoning_efforts without an agent = %#v, want an error envelope", errEnv)
	}

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

// TestServerReasoningEffortsTopicUsesPersistedModelWhenCallerModelIsEmpty
// guards the Settings sheet's first-open request: it fires a row's model and
// reasoning_efforts requests at the same time, so the very first
// reasoning_efforts call for a row goes out with an empty model (the model
// request hasn't resolved yet). If that empty model were read literally,
// model-specific levels would be missing from Efforts even though they are
// exactly the persisted override — reproducing a
// real incident where confirming Settings without touching that row silently
// cleared its already-configured reasoning effort.
func TestServerReasoningEffortsTopicUsesPersistedModelWhenCallerModelIsEmpty(t *testing.T) {
	env := seedServeFixture(t)
	if err := state.NewRoleDefaultsStore(env.store.Root()).Set("codex", "worker", state.RoleDefault{
		Model:           "gpt-5.6-luna",
		ReasoningEffort: "max",
	}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}
	socketPath := tempSocketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	srv := &Server{
		SocketPath:    socketPath,
		Snapshotter:   testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval: time.Hour,
		ReasoningEfforts: func(_ context.Context, agentName, model string) []string {
			if agentName == "codex" && model == "gpt-5.6-luna" {
				return []string{"low", "medium", "high", "xhigh", "max"}
			}
			return nil
		},
	}
	errc := serveInBackground(t, ctx, srv, socketPath)

	conn, enc, dec := dialServe(t, socketPath)
	defer conn.Close() //nolint:errcheck

	writeRequest(t, enc, map[string]any{
		"id":     "reasoning-efforts-empty-model",
		"method": "reasoning_efforts",
		"data":   map[string]any{"agent": "codex", "role": "worker", "model": ""},
	})
	resp := assertResponseTopic(t, dec, "reasoning_efforts")
	data, ok := resp.Data.(map[string]any)
	if !ok {
		t.Fatalf("reasoning_efforts data = %#v, want object", resp.Data)
	}
	if data["default"] != "max" {
		t.Fatalf("reasoning_efforts default = %#v, want max", data["default"])
	}
	efforts := stringList(data["efforts"])
	if !slices.Contains(efforts, "max") {
		t.Fatalf("reasoning_efforts efforts = %v, want the persisted override's model to shape the list (max present)", efforts)
	}

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

// TestServerModelsAndReasoningEffortsTopicsReflectPersistedRoleDefault guards
// the read side of Settings: once a default is persisted, the same topics the
// New Session sheet already polls must report it, without any wire-shape
// change.
func TestServerModelsAndReasoningEffortsTopicsReflectPersistedRoleDefault(t *testing.T) {
	env := seedServeFixture(t)
	t.Setenv(modelsuggest.CatalogURLEnv, "off")
	if err := state.NewRoleDefaultsStore(env.store.Root()).Set("claude", "worker", state.RoleDefault{
		Model:           "claude-opus-9-unreleased",
		ReasoningEffort: "low",
	}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}
	socketPath := tempSocketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	srv := &Server{
		SocketPath:    socketPath,
		Snapshotter:   testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval: time.Hour,
		ReasoningEfforts: func(_ context.Context, agentName, _ string) []string {
			if agentName == "claude" {
				return []string{"low", "medium", "high", "xhigh", "max"}
			}
			return nil
		},
	}
	errc := serveInBackground(t, ctx, srv, socketPath)

	conn, enc, dec := dialServe(t, socketPath)
	defer conn.Close() //nolint:errcheck

	writeRequest(t, enc, map[string]any{
		"id":     "models",
		"method": "models",
		"data":   map[string]any{"agent": "claude", "role": "worker"},
	})
	modelsResp := assertResponseTopic(t, dec, "models")
	modelsData, ok := modelsResp.Data.(map[string]any)
	if !ok || modelsData["default"] != "claude-opus-9-unreleased" {
		t.Fatalf("models default = %#v, want the persisted role default", modelsResp.Data)
	}

	writeRequest(t, enc, map[string]any{
		"id":     "reasoning-efforts",
		"method": "reasoning_efforts",
		"data":   map[string]any{"agent": "claude", "role": "worker"},
	})
	effortsResp := assertResponseTopic(t, dec, "reasoning_efforts")
	effortsData, ok := effortsResp.Data.(map[string]any)
	if !ok || effortsData["default"] != "low" {
		t.Fatalf("reasoning_efforts default = %#v, want the persisted role default", effortsResp.Data)
	}

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

func TestServerRecolorMutationMutatesStateAndPushesTracker(t *testing.T) {
	env := seedServeFixture(t)
	if err := os.MkdirAll(filepath.Join(env.worktree, ".git"), 0o755); err != nil {
		t.Fatalf("create fixture .git: %v", err)
	}
	repoIdentity, err := filepath.EvalSymlinks(filepath.Join(env.worktree, ".git"))
	if err != nil {
		t.Fatalf("resolve repo identity: %v", err)
	}
	socketPath := tempSocketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	runner := &recordingMutationRunner{}
	changes := newManualChangeSource()
	srv := &Server{
		SocketPath:     socketPath,
		Snapshotter:    testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval:  time.Hour,
		MutationRunner: runner,
		ChangeSource:   changes,
	}
	errc := serveInBackground(t, ctx, srv, socketPath)

	conn, enc, dec := dialServe(t, socketPath)
	defer conn.Close() //nolint:errcheck
	writeRequest(t, enc, map[string]any{
		"id":     "sub",
		"method": "subscribe",
		"topics": []string{"tracker"},
	})
	assertResponseTopic(t, dec, "subscribe")
	assertEventTopic(t, dec, "tracker")

	sessionResp := sendMutation(t, socketPath, map[string]any{
		"id":     "session-color",
		"method": "recolor",
		"data": map[string]any{
			"scope":      "session",
			"session_id": "qm-demo",
			"color":      "violet",
		},
	})
	if !envelopeContains(sessionResp, `"scope":"session"`) || !envelopeContains(sessionResp, `"color":"violet"`) {
		t.Fatalf("session recolor response = %#v, want session violet", sessionResp)
	}
	if got := runner.Commands(); len(got) != 0 {
		t.Fatalf("recolor should mutate in-process, delegated commands = %#v", got)
	}
	manifest, err := env.store.Read("qm-demo")
	if err != nil {
		t.Fatalf("read recolored manifest: %v", err)
	}
	if manifest.DisplayColor() != "violet" || manifest.Display == nil || state.ParseColorStamp(manifest.Display.ColorChangedAt).IsZero() {
		t.Fatalf("manifest display after recolor = %#v, want violet with timestamp", manifest.Display)
	}
	change := topicChange(topicTracker)
	change.BroadTracker = true
	changes.Publish(change)
	readEventsUntil(t, dec, func(env Envelope, seen map[string]bool) bool {
		return env.Type == "event" && env.Topic == "tracker" && envelopeContains(env, `"display_color":"violet"`)
	})

	repoResp := sendMutation(t, socketPath, map[string]any{
		"id":     "repo-color",
		"method": "recolor",
		"data": map[string]any{
			"scope":         "repo",
			"repo_identity": repoIdentity,
			"color":         "pink",
		},
	})
	if !envelopeContains(repoResp, `"scope":"repo"`) || !envelopeContains(repoResp, `"color":"pink"`) {
		t.Fatalf("repo recolor response = %#v, want repo pink", repoResp)
	}
	repoColor, ok, err := getRepoColor(env.store.Root(), repoIdentity)
	if err != nil {
		t.Fatalf("get repo color: %v", err)
	}
	if !ok || repoColor.Color != "pink" || state.ParseColorStamp(repoColor.UpdatedAt).IsZero() {
		t.Fatalf("repo color = %#v ok=%v, want pink with timestamp", repoColor, ok)
	}

	bad := sendRawMutation(t, socketPath, map[string]any{
		"id":     "bad-color",
		"method": "recolor",
		"data": map[string]any{
			"scope":      "session",
			"session_id": "qm-demo",
			"color":      "brown",
		},
	})
	if bad.Type != "response" || bad.OK == nil || *bad.OK || !strings.Contains(bad.Error, "invalid color") {
		t.Fatalf("bad color response = %#v, want invalid color error", bad)
	}

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

func TestServerReclassMutationRequiresMasterAndPersists(t *testing.T) {
	tests := []struct {
		name     string
		id       string
		class    string
		manifest state.Manifest
		wantErr  string
	}{
		{
			name:  "master",
			id:    "qm-class-master",
			class: " Wizard ",
			manifest: state.Manifest{TmuxServer: "dev_previous",
				SessionID: "qm-class-master",
				Agents:    []state.AgentManifest{{Name: "codex", Role: "agent"}},
			},
		},
		{
			name: "worker",
			id:   "qm-class-worker",
			manifest: state.Manifest{TmuxServer: "dev_previous",
				SessionID: "qm-class-worker",
				Agents:    []state.AgentManifest{{Name: "codex", Role: "agent"}},
				Extra:     map[string]json.RawMessage{"parent_session": json.RawMessage(`"qm-master"`)},
			},
			class:   "bard",
			wantErr: "workers inherit their master's class",
		},
		{
			name:     "shell",
			id:       "qm-class-shell",
			manifest: state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-class-shell"},
			class:    "bard",
			wantErr:  "shell sessions have no class",
		},
		{
			name: "invalid class",
			id:   "qm-class-invalid",
			manifest: state.Manifest{TmuxServer: "dev_previous",
				SessionID: "qm-class-invalid",
				Agents:    []state.AgentManifest{{Name: "codex", Role: "agent"}},
			},
			class:   "unknown",
			wantErr: "paladin, wizard, druid, barbarian, rogue, cleric, bard, ranger, necromancer, sorcerer, fighter",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			store, err := state.NewStore(t.TempDir())
			if err != nil {
				t.Fatal(err)
			}
			if err := store.Create(tt.manifest); err != nil {
				t.Fatal(err)
			}
			handler, ok := mutationRegistry["reclass"]
			if !ok {
				t.Fatal("reclass mutation is not registered")
			}
			response, err := handler(&Server{Snapshotter: &Snapshotter{store: store}}, context.Background(), Request{}, mutationPayload{
				SessionID: tt.id,
				Class:     tt.class,
			})
			if tt.wantErr != "" {
				if err == nil || !strings.Contains(err.Error(), tt.wantErr) {
					t.Fatalf("reclass error = %v, want %q", err, tt.wantErr)
				}
				return
			}
			if err != nil {
				t.Fatalf("reclass: %v", err)
			}
			result, ok := response.(map[string]any)
			if !ok || result["session_id"] != tt.id || result["class"] != "wizard" || result["reclassified"] != true {
				t.Fatalf("reclass response = %#v, want normalized class response", response)
			}
			manifest, err := store.Read(tt.id)
			if err != nil {
				t.Fatal(err)
			}
			if manifest.DisplayClass() != "wizard" {
				t.Fatalf("stored class = %q, want wizard", manifest.DisplayClass())
			}
		})
	}
}

func TestServerRoleDefaultSetMutationValidatesAndPersists(t *testing.T) {
	env := seedServeFixture(t)
	socketPath := tempSocketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	runner := &recordingMutationRunner{}
	srv := &Server{
		SocketPath:     socketPath,
		Snapshotter:    testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval:  time.Hour,
		MutationRunner: runner,
		ReasoningEfforts: func(_ context.Context, agentName, model string) []string {
			if agentName == "claude" {
				return []string{"low", "medium", "high", "xhigh", "max"}
			}
			if agentName == "codex" && model == "gpt-5.4" {
				return []string{"low", "medium", "high", "xhigh"}
			}
			return nil
		},
	}
	errc := serveInBackground(t, ctx, srv, socketPath)

	setResp := sendMutation(t, socketPath, map[string]any{
		"id":     "role-default-set",
		"method": "role_default.set",
		"data": map[string]any{
			"agent":            "claude",
			"role":             "worker",
			"model":            "claude-opus-9-unreleased",
			"reasoning_effort": "low",
		},
	})
	if !envelopeContains(setResp, `"model":"claude-opus-9-unreleased"`) || !envelopeContains(setResp, `"reasoning_effort":"low"`) {
		t.Fatalf("role_default.set response = %#v, want claude-opus-9-unreleased/low", setResp)
	}
	if got := runner.Commands(); len(got) != 0 {
		t.Fatalf("role_default.set should mutate in-process, delegated commands = %#v", got)
	}
	def, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("claude", "worker")
	if err != nil {
		t.Fatalf("get role default: %v", err)
	}
	if !ok || def.Model != "claude-opus-9-unreleased" || def.ReasoningEffort != "low" {
		t.Fatalf("persisted role default = %+v ok=%v, want claude-opus-9-unreleased/low", def, ok)
	}

	// codex's plain gpt-5.4 does not support "max" — the reasoning effort must
	// be validated against the given model before anything is persisted.
	bad := sendRawMutation(t, socketPath, map[string]any{
		"id":     "role-default-bad-effort",
		"method": "role_default.set",
		"data": map[string]any{
			"agent":            "codex",
			"role":             "worker",
			"model":            "gpt-5.4",
			"reasoning_effort": "max",
		},
	})
	if bad.Type != "response" || bad.OK == nil || *bad.OK || !strings.Contains(bad.Error, "supported: low, medium, high, xhigh") {
		t.Fatalf("role_default.set with an unsupported effort = %#v, want a validation error", bad)
	}
	if _, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("codex", "worker"); err != nil || ok {
		t.Fatalf("codex worker default after invalid set: ok=%v err=%v, want nothing persisted", ok, err)
	}

	// Sending both fields empty is rejected — there is no more implicit
	// clear now that Settings is the sole source of a default. The prior
	// entry must survive untouched.
	clearResp := sendRawMutation(t, socketPath, map[string]any{
		"id":     "role-default-clear",
		"method": "role_default.set",
		"data":   map[string]any{"agent": "claude", "role": "worker"},
	})
	if clearResp.Type != "response" || clearResp.OK == nil || *clearResp.OK || clearResp.Error == "" {
		t.Fatalf("role_default.set with both fields empty = %#v, want a validation error", clearResp)
	}
	if def, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("claude", "worker"); err != nil || !ok || def.Model != "claude-opus-9-unreleased" || def.ReasoningEffort != "low" {
		t.Fatalf("claude worker default after a rejected clear: def=%+v ok=%v err=%v, want the prior entry untouched", def, ok, err)
	}

	// Removed roles are rejected rather than falling back to another bucket.
	removedRole := sendRawMutation(t, socketPath, map[string]any{
		"id":     "role-default-set-standalone",
		"method": "role_default.set",
		"data": map[string]any{
			"agent":            "claude",
			"role":             "standalone",
			"model":            "sonnet",
			"reasoning_effort": "medium",
		},
	})
	if removedRole.OK == nil || *removedRole.OK || !strings.Contains(removedRole.Error, "role is required") {
		t.Fatalf("role_default.set with a removed role = %#v, want validation error", removedRole)
	}
	if def, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("claude", "worker"); err != nil || !ok || def.Model != "claude-opus-9-unreleased" {
		t.Fatalf("claude worker default after rejected role: def=%+v ok=%v err=%v, want prior value", def, ok, err)
	}
	if _, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("claude", "standalone"); err != nil || ok {
		t.Fatalf("removed role default persisted: ok=%v err=%v", ok, err)
	}

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

func TestServerRoleDefaultSetClearsCarriedEffortWhenModelChanges(t *testing.T) {
	env := seedServeFixture(t)
	defaults := state.NewRoleDefaultsStore(env.store.Root())
	if err := defaults.Set("codex", "master", state.RoleDefault{Model: "gpt-6-sol", ReasoningEffort: "ultra"}); err != nil {
		t.Fatalf("seed role default: %v", err)
	}
	socketPath := tempSocketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	srv := &Server{
		SocketPath:     socketPath,
		Snapshotter:    testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval:  time.Hour,
		MutationRunner: &recordingMutationRunner{},
		ReasoningEfforts: func(_ context.Context, agentName, model string) []string {
			if agentName == "codex" && model == "gpt-6-luna" {
				return []string{"low", "medium", "high", "xhigh", "max"}
			}
			return nil
		},
	}
	errC := serveInBackground(t, ctx, srv, socketPath)

	response := sendMutation(t, socketPath, map[string]any{
		"id":     "role-default-model-switch",
		"method": "role_default.set",
		"data": map[string]any{
			"agent":            "codex",
			"role":             "master",
			"model":            "gpt-6-luna",
			"reasoning_effort": "ultra",
		},
	})
	if !envelopeContains(response, `"model":"gpt-6-luna"`) || !envelopeContains(response, `"reasoning_effort":""`) {
		t.Fatalf("role_default.set model switch response = %#v, want gpt-6-luna with cleared effort", response)
	}
	if def, ok, err := defaults.Get("codex", "master"); err != nil || !ok || def.Model != "gpt-6-luna" || def.ReasoningEffort != "" {
		t.Fatalf("persisted role default = %+v ok=%v err=%v, want gpt-6-luna with cleared effort", def, ok, err)
	}
	if err := defaults.Set("codex", "worker", state.RoleDefault{Model: "gpt-6-sol", ReasoningEffort: "ultra"}); err != nil {
		t.Fatalf("seed worker role default: %v", err)
	}
	newEffort := sendRawMutation(t, socketPath, map[string]any{
		"id":     "role-default-new-invalid-effort",
		"method": "role_default.set",
		"data": map[string]any{
			"agent":            "codex",
			"role":             "worker",
			"model":            "gpt-6-luna",
			"reasoning_effort": "minimal",
		},
	})
	if newEffort.OK == nil || *newEffort.OK || !strings.Contains(newEffort.Error, "supported: low, medium, high, xhigh, max") {
		t.Fatalf("role_default.set with newly chosen invalid effort = %#v, want validation error", newEffort)
	}
	if def, ok, err := defaults.Get("codex", "worker"); err != nil || !ok || def.Model != "gpt-6-sol" || def.ReasoningEffort != "ultra" {
		t.Fatalf("worker role default = %+v ok=%v err=%v, want original value after rejection", def, ok, err)
	}

	cancel()
	if err := receiveServeTestValue(t, errC, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

// TestServerRoleDefaultSetMutationMergesPartialUpdates guards a real bug:
// Set() replaces the whole persisted record, so a caller that sends only
// reasoning_effort (or only model) must not silently wipe the other,
// already-configured field. mutateRoleDefaultSet's own reasoning-effort
// validation already falls back to the persisted model when none is given —
// the write must honor that same merge, not just the validation.
func TestServerRoleDefaultSetMutationMergesPartialUpdates(t *testing.T) {
	env := seedServeFixture(t)
	socketPath := tempSocketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	srv := &Server{
		SocketPath:     socketPath,
		Snapshotter:    testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval:  time.Hour,
		MutationRunner: &recordingMutationRunner{},
	}
	errc := serveInBackground(t, ctx, srv, socketPath)

	sendMutation(t, socketPath, map[string]any{
		"id":     "role-default-set-full",
		"method": "role_default.set",
		"data": map[string]any{
			"agent":            "codex",
			"role":             "master",
			"model":            "gpt-5.6-sol",
			"reasoning_effort": "high",
		},
	})

	effortOnlyResp := sendMutation(t, socketPath, map[string]any{
		"id":     "role-default-set-effort-only",
		"method": "role_default.set",
		"data":   map[string]any{"agent": "codex", "role": "master", "reasoning_effort": "max"},
	})
	if !envelopeContains(effortOnlyResp, `"model":"gpt-5.6-sol"`) {
		t.Fatalf("role_default.set effort-only response = %#v, want the persisted model still reported", effortOnlyResp)
	}
	if def, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("codex", "master"); err != nil || !ok || def.Model != "gpt-5.6-sol" || def.ReasoningEffort != "max" {
		t.Fatalf("codex master after effort-only update: def=%+v ok=%v err=%v, want model unaffected and effort updated", def, ok, err)
	}

	modelOnlyResp := sendMutation(t, socketPath, map[string]any{
		"id":     "role-default-set-model-only",
		"method": "role_default.set",
		"data":   map[string]any{"agent": "codex", "role": "master", "model": "gpt-5.6-terra"},
	})
	if !envelopeContains(modelOnlyResp, `"reasoning_effort":"max"`) {
		t.Fatalf("role_default.set model-only response = %#v, want the persisted effort still reported", modelOnlyResp)
	}
	if def, ok, err := state.NewRoleDefaultsStore(env.store.Root()).Get("codex", "master"); err != nil || !ok || def.Model != "gpt-5.6-terra" || def.ReasoningEffort != "max" {
		t.Fatalf("codex master after model-only update: def=%+v ok=%v err=%v, want effort unaffected and model updated", def, ok, err)
	}

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

func TestServerRenameMutationUpdatesAndPushesTracker(t *testing.T) {
	env := seedServeFixture(t)
	if err := env.store.Update("qm-demo", func(m *state.Manifest) {
		m.SetExtra("title_provisional", "1")
	}); err != nil {
		t.Fatalf("mark title provisional: %v", err)
	}
	socketPath := tempSocketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	changes := newManualChangeSource()
	srv := &Server{
		SocketPath:    socketPath,
		Snapshotter:   testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		TmuxClient:    tmux.NewClient(&recordingTmuxRunner{}),
		ClockInterval: time.Hour,
		ChangeSource:  changes,
	}
	srv.TmuxRouter = tmuxroute.New(env.store, map[string]*tmux.Client{"dev_previous": srv.TmuxClient}, func() string { return "dev_previous" }, nil)
	errc := serveInBackground(t, ctx, srv, socketPath)

	conn, enc, dec := dialServe(t, socketPath)
	defer conn.Close() //nolint:errcheck
	writeRequest(t, enc, map[string]any{
		"id":     "sub",
		"method": "subscribe",
		"topics": []string{"tracker"},
	})
	assertResponseTopic(t, dec, "subscribe")
	assertEventTopic(t, dec, "tracker")

	response := sendMutation(t, socketPath, map[string]any{
		"id":     "rename",
		"method": "rename",
		"data": map[string]any{
			"session_id": "qm-demo",
			"title":      "  Release triage  ",
		},
	})
	if !envelopeContains(response, `"title":"Release triage"`) {
		t.Fatalf("rename response = %#v, want trimmed title", response)
	}
	manifest, err := env.store.Read("qm-demo")
	if err != nil {
		t.Fatalf("read renamed manifest: %v", err)
	}
	if manifest.Title != "Release triage" || manifest.ExtraString("title_locked") != "1" || manifest.ExtraString("title_provisional") != "" {
		t.Fatalf("renamed manifest = %#v, want title locked and no provisional marker", manifest)
	}

	change := topicChange(topicTracker)
	change.BroadTracker = true
	changes.Publish(change)
	readEventsUntil(t, dec, func(env Envelope, seen map[string]bool) bool {
		return env.Type == "event" && env.Topic == "tracker" && envelopeContains(env, `"title":"Release triage"`)
	})

	blank := sendRawMutation(t, socketPath, map[string]any{
		"id":     "blank-rename",
		"method": "rename",
		"data":   map[string]any{"session_id": "qm-demo", "title": " "},
	})
	if blank.OK == nil || *blank.OK || !strings.Contains(blank.Error, "title is required") {
		t.Fatalf("blank rename response = %#v, want title validation error", blank)
	}

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

func TestRenameMutationUpdatesAgentPaneTitle(t *testing.T) {
	for _, agentName := range []string{"claude", "codex"} {
		t.Run(agentName, func(t *testing.T) {
			env := seedServeFixture(t)
			if err := env.store.Update("qm-demo", func(m *state.Manifest) {
				m.Agents[0].Name = agentName
			}); err != nil {
				t.Fatal(err)
			}
			runner := &recordingTmuxRunner{}
			srv := &Server{Snapshotter: testSnapshotter(env.store, tmux.NewClient(runner), nil)}
			srv.TmuxRouter = srv.Snapshotter.router
			if _, err := srv.mutateRename(t.Context(), mutationPayload{SessionID: "qm-demo", Title: "New session title"}); err != nil {
				t.Fatalf("rename: %v", err)
			}
			found := false
			for _, args := range runner.Calls() {
				if slices.Equal(args, []string{"set-option", "-p", "-t", "=qm-demo:0.0", "@questmaster_title", "New session title"}) {
					found = true
				}
			}
			if !found {
				t.Fatalf("managed pane title was not set: %v", runner.Calls())
			}
		})
	}
}

func TestRenameMutationTargetsAdoptedAgentPane(t *testing.T) {
	env := seedServeFixture(t)
	if err := env.store.Update("qm-demo", func(m *state.Manifest) {
		m.SetExtra("adopted_pane", "%7")
	}); err != nil {
		t.Fatal(err)
	}
	runner := &adoptedPaneTmuxRunner{}
	srv := &Server{Snapshotter: testSnapshotter(env.store, tmux.NewClient(runner), nil)}
	srv.TmuxRouter = srv.Snapshotter.router
	if _, err := srv.mutateRename(t.Context(), mutationPayload{SessionID: "qm-demo", Title: "Adopted agent"}); err != nil {
		t.Fatalf("rename: %v", err)
	}
	for _, args := range runner.calls {
		if len(args) == 6 && args[0] == "set-option" && args[1] == "-p" && args[3] == "=qm-demo:0.1" && args[4] == "@questmaster_title" && args[5] == "Adopted agent" {
			return
		}
	}
	t.Fatalf("agent pane title was not set on 0.1: %v", runner.calls)
}

// The one untagged pane is the new agent pane whatever its indexes: a server
// with base-index and pane-base-index 1 numbers it 1.1.
func TestRenameMutationDuringContinueBeforeRoleTag(t *testing.T) {
	for _, pane := range []string{"0 0", "1 1"} {
		env := seedServeFixture(t)
		runner := &untaggedPaneTmuxRunner{pane: pane}
		srv := &Server{Snapshotter: testSnapshotter(env.store, tmux.NewClient(runner), nil)}
		srv.TmuxRouter = srv.Snapshotter.router
		if _, err := srv.mutateRename(t.Context(), mutationPayload{SessionID: "qm-demo", Title: "Renamed during continue"}); err != nil {
			t.Fatalf("rename while pane %s has no role tag: %v", pane, err)
		}
		want := "=qm-demo:" + strings.ReplaceAll(pane, " ", ".")
		if !slices.ContainsFunc(runner.calls, func(args []string) bool {
			return slices.Equal(args, []string{"set-option", "-p", "-t", want, "@questmaster_title", "Renamed during continue"})
		}) {
			t.Fatalf("new agent pane %s title was not set: %v", want, runner.calls)
		}
	}
}

type untaggedPaneTmuxRunner struct {
	pane  string
	calls [][]string
}

func (r *untaggedPaneTmuxRunner) Run(_ context.Context, args ...string) (string, error) {
	r.calls = append(r.calls, append([]string(nil), args...))
	switch args[0] {
	case "list-panes":
		return r.pane, nil
	case "display-message":
		return "#{pane_title}", nil
	}
	return "", nil
}

type adoptedPaneTmuxRunner struct{ calls [][]string }

func (r *adoptedPaneTmuxRunner) Run(_ context.Context, args ...string) (string, error) {
	r.calls = append(r.calls, append([]string(nil), args...))
	switch args[0] {
	case "list-panes":
		return "0 0 shell\n0 1 agent", nil
	case "display-message":
		return "#{pane_title}", nil
	}
	return "", nil
}

func TestRenameMutationKeepsStoppedSessionTitle(t *testing.T) {
	env := seedServeFixture(t)
	client := tmux.NewClient(stoppedTmuxRunner{})
	// A stopped session has no pane to title, but its manifest still takes the rename.
	srv := &Server{Snapshotter: testSnapshotter(env.store, client, nil)}
	srv.TmuxRouter = srv.Snapshotter.router
	_, err := srv.mutateRename(t.Context(), mutationPayload{SessionID: "qm-demo", Title: "Next title"})
	if err != nil {
		t.Fatalf("rename: %v", err)
	}
	m, err := env.store.Read("qm-demo")
	if err != nil {
		t.Fatal(err)
	}
	if m.Title != "Next title" {
		t.Fatalf("stored title = %q", m.Title)
	}
}

type stoppedTmuxRunner struct{}

func (stoppedTmuxRunner) Run(_ context.Context, args ...string) (string, error) {
	if len(args) > 0 && args[0] == "has-session" {
		return "", &tmux.ExitError{Code: 1}
	}
	return "", fmt.Errorf("unexpected tmux call: %v", args)
}

func TestServerMutationRunnerTimeoutReturnsError(t *testing.T) {
	env := seedServeFixture(t)
	socketPath := tempSocketPath(t)
	const mutationResponseWatchdog = 10 * time.Second
	oldTimeout := mutationOperationTimeout
	mutationOperationTimeout = 75 * time.Millisecond
	t.Cleanup(func() { mutationOperationTimeout = oldTimeout })
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	runner := blockingMutationRunner{started: make(chan struct{})}
	srv := &Server{
		SocketPath:     socketPath,
		Snapshotter:    testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ClockInterval:  time.Hour,
		MutationRunner: runner,
	}
	errc := serveInBackground(t, ctx, srv, socketPath)

	startedAt := time.Now()
	got := sendRawMutationWithDeadline(t, socketPath, map[string]any{
		"id":     "slow",
		"method": "delete",
		"data":   map[string]any{"session_id": "qm-slow"},
	}, mutationResponseWatchdog)
	if elapsed := time.Since(startedAt); elapsed > mutationResponseWatchdog {
		t.Fatalf("mutation timeout response took %s, want within %s", elapsed, mutationResponseWatchdog)
	}
	if got.Type != "response" || got.OK == nil || *got.OK || !strings.Contains(got.Error, "context deadline exceeded") {
		t.Fatalf("timeout response = %#v, want context deadline exceeded error", got)
	}

	cancel()
	if err := receiveServeTestValue(t, errc, "serve goroutine to return"); err != nil {
		t.Fatalf("server returned error: %v", err)
	}
}

// A jump to the TUI waits for a launcher to stop its harness and for the new TUI's
// inbox, so it may run twice as long as any other mutation; the switch back to
// headless stops a TUI and waits for a launcher's inbox, and runs as long.
func TestMutationTimeoutGivesTheTUIJumpTwiceTheTime(t *testing.T) {
	old := mutationOperationTimeout
	t.Cleanup(func() { mutationOperationTimeout = old })
	mutationOperationTimeout = 30 * time.Second
	for method, want := range map[string]time.Duration{
		"tui":          60 * time.Second,
		"mutation.tui": 60 * time.Second,
		"headless":     60 * time.Second,
		"continue":     30 * time.Second,
		"delete":       30 * time.Second,
	} {
		if got := mutationTimeout(method); got != want {
			t.Errorf("mutationTimeout(%q) = %s, want %s", method, got, want)
		}
	}
	mutationOperationTimeout = 0 // no bound stays no bound
	if got := mutationTimeout("tui"); got != 0 {
		t.Errorf("mutationTimeout(tui) = %s with no timeout configured, want 0", got)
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
	t.Setenv("QUESTMASTER_SESSION", "qm-demo")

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

func TestSnapshotterTrackerSessionChangeIncludesLastChatAt(t *testing.T) {
	env := seedServeFixture(t)
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	if _, err := snap.TrackerForChange(Change{}); err != nil {
		t.Fatalf("initial Tracker: %v", err)
	}
	chatAt := env.now.Add(-time.Second)
	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.LastChatAt = chatAt
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatalf("update chat timestamp: %v", err)
	}
	got, err := snap.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if err != nil {
		t.Fatalf("tracker change: %v", err)
	}
	if got.Sessions[0].LastChatAt == nil || !got.Sessions[0].LastChatAt.Equal(chatAt) {
		t.Fatalf("last_chat_at = %v, want %s", got.Sessions[0].LastChatAt, chatAt)
	}
}

func TestTrackerSessionHealthIsIndependentForMasterAndStoppedWorker(t *testing.T) {
	env := seedServeFixture(t)
	worker := state.Manifest{
		SessionID: "qm-worker", TmuxServer: "dev_previous", Cwd: env.worktree,
		Agents: []state.AgentManifest{{Name: "pi", Role: "agent"}},
	}
	worker.SetExtra("parent_session", "qm-demo")
	if err := env.store.Create(worker); err != nil {
		t.Fatal(err)
	}
	observedSince := env.now.Add(-time.Hour)
	if err := state.UpdateSessionState("qm-worker", func(ss *state.SessionState) bool {
		ss.Health = state.ConversationState{
			Agent: "pi", ID: "worker-context",
			ConversationHealth: state.ConversationHealth{ObservedSince: observedSince, Compactions: 2},
		}
		return true
	}); err != nil {
		t.Fatal(err)
	}
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	before, err := snap.TrackerForChange(Change{})
	if err != nil {
		t.Fatal(err)
	}
	masterIndex := trackerSessionIndex(before.Sessions, "qm-demo")
	workerIndex := trackerSessionIndex(before.Sessions, "qm-worker")
	if masterIndex < 0 || workerIndex < 0 {
		t.Fatalf("missing master or worker: %+v", before.Sessions)
	}
	master, workerRow := before.Sessions[masterIndex], before.Sessions[workerIndex]
	if master.Health.CreatedAt == "" || !master.Health.Conversation.ObservedSince.IsZero() ||
		workerRow.Status != "stopped" || workerRow.Health.Conversation.Compactions != 2 {
		t.Fatalf("initial health: master = %+v, worker = %+v", master.Health, workerRow.Health)
	}

	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		ss.Health = state.ConversationState{
			Agent: "codex", ID: "master-context",
			ConversationHealth: state.ConversationHealth{ObservedSince: observedSince, Compactions: 1, LastCompactionAt: env.now},
		}
		return true
	}); err != nil {
		t.Fatal(err)
	}
	after, err := snap.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if err != nil {
		t.Fatal(err)
	}
	if after.Sessions[masterIndex].Health.Conversation.Compactions != 1 ||
		after.Sessions[workerIndex].Health != workerRow.Health || after.Sessions[masterIndex].State != master.State {
		t.Fatalf("updated rows: %+v", after.Sessions)
	}
}

func TestTrackerRowsReportModeAndActualRuntime(t *testing.T) {
	env := seedServeFixture(t)
	add := func(id string, agent state.AgentManifest) {
		t.Helper()
		m := state.Manifest{SessionID: id, TmuxServer: "dev_previous", Cwd: env.worktree, Agents: []state.AgentManifest{agent}}
		m.SetExtra("parent_session", "qm-demo")
		if err := env.store.Create(m); err != nil {
			t.Fatal(err)
		}
	}
	add("qm-headless", state.AgentManifest{Name: "claude", Role: "agent", Mode: state.ModeHeadless,
		ActualModel: "claude-sonnet-5-5", ActualReasoningEffort: "medium"})
	add("qm-tui", state.AgentManifest{Name: "claude", Role: "agent", Mode: state.ModeTUI,
		ActualModel: "claude-sonnet-5-5", ActualReasoningEffort: "medium"})
	add("qm-old", state.AgentManifest{Name: "claude", Role: "agent"}) // started before modes existed
	if err := env.store.Create(state.Manifest{SessionID: "qm-shell", TmuxServer: "dev_previous", Cwd: env.worktree}); err != nil {
		t.Fatal(err)
	}

	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	got, err := snap.TrackerForChange(Change{})
	if err != nil {
		t.Fatal(err)
	}
	row := func(id string) SessionSnapshot {
		t.Helper()
		i := trackerSessionIndex(got.Sessions, id)
		if i < 0 {
			t.Fatalf("no row for %s", id)
		}
		return got.Sessions[i]
	}
	if r := row("qm-headless"); r.Mode != "headless" || r.Model != "claude-sonnet-5-5" || r.ReasoningEffort != "medium" {
		t.Errorf("headless row = mode %q model %q effort %q", r.Mode, r.Model, r.ReasoningEffort)
	}
	// A worker switched to its TUI resumes with the flags it started with, so
	// what it reported stays true.
	if r := row("qm-tui"); r.Mode != "tui" || r.Model != "claude-sonnet-5-5" || r.ReasoningEffort != "medium" {
		t.Errorf("tui row = mode %q model %q effort %q", r.Mode, r.Model, r.ReasoningEffort)
	}
	// A TUI that never ran headless reports nothing.
	if r := row("qm-old"); r.Mode != "tui" || r.Model != "" || r.ReasoningEffort != "" {
		t.Errorf("a session from before modes = mode %q model %q effort %q, want a bare tui", r.Mode, r.Model, r.ReasoningEffort)
	}
	if r := row("qm-shell"); r.Mode != "" {
		t.Errorf("a plain terminal has mode %q, want none", r.Mode)
	}
	data, err := json.Marshal(row("qm-shell"))
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{`"mode"`, `"model"`, `"reasoning_effort"`} {
		if strings.Contains(string(data), key) {
			t.Errorf("a plain terminal row carries %s: %s", key, data)
		}
	}
}

func TestSnapshotterTrackerLastExchangeOnlyWhenSet(t *testing.T) {
	exchangeAt := time.Date(2026, 10, 29, 9, 0, 0, 0, time.UTC)
	tests := []struct {
		name string
		kind string
		at   time.Time
		want *ExchangeRow
	}{
		{name: "unset", want: nil},
		{name: "kind without time", kind: "report", want: nil},
		{name: "time without kind", at: exchangeAt, want: nil},
		{name: "report", kind: "report", at: exchangeAt, want: &ExchangeRow{Kind: "report", At: exchangeAt}},
		{name: "instructions", kind: "instructions", at: exchangeAt, want: &ExchangeRow{Kind: "instructions", At: exchangeAt}},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			env := seedServeFixture(t)
			snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
			if _, err := snap.TrackerForChange(Change{}); err != nil {
				t.Fatalf("initial Tracker: %v", err)
			}
			if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
				pane := ss.Panes["agent"]
				pane.LastExchangeKind = tc.kind
				pane.LastExchangeAt = tc.at
				ss.Panes["agent"] = pane
				return true
			}); err != nil {
				t.Fatalf("update exchange: %v", err)
			}
			got, err := snap.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
			if err != nil {
				t.Fatalf("tracker change: %v", err)
			}
			row := got.Sessions[0]
			if !sameExchange(row.LastExchange, tc.want) {
				t.Fatalf("last_exchange = %+v, want %+v", row.LastExchange, tc.want)
			}
			data, err := json.Marshal(row)
			if err != nil {
				t.Fatalf("marshal row: %v", err)
			}
			if hasKey := strings.Contains(string(data), `"last_exchange"`); hasKey != (tc.want != nil) {
				t.Fatalf("row JSON has last_exchange = %t, want %t: %s", hasKey, tc.want != nil, data)
			}
		})
	}
}

func TestSnapshotterTrackerIncludesNarrationCastAndTypicalDuration(t *testing.T) {
	env := seedServeFixture(t)
	startedAt := env.now.Add(-time.Second)
	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.Narration = "It seems that something is still running."
		pane.LastMessage = "It seems that something is still running.\n\nWaiting."
		pane.LastMessageAt = startedAt
		pane.LastMessageFinal = true
		pane.RunningTools = []state.RunningTool{{CallID: "call-1", Tool: "Bash", Command: "go test", StartedAt: startedAt}}
		pane.Tool = "Bash"
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatalf("update cast state: %v", err)
	}
	for _, sample := range []time.Duration{4, 6, 8} {
		if err := state.RecordToolDurationAt(t.Context(), env.store.Root(), "codex", "Bash", "go test", sample*time.Second); err != nil {
			t.Fatalf("record duration: %v", err)
		}
	}

	snap, err := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }).TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("tracker snapshot: %v", err)
	}
	got := snap.Sessions[0]
	if got.Narration != "It seems that something is still running." {
		t.Fatalf("narration = %q", got.Narration)
	}
	if got.LastMessage == nil || got.LastMessage.Text != "It seems that something is still running.\n\nWaiting." || !got.LastMessage.At.Equal(startedAt) || !got.LastMessage.Final {
		t.Fatalf("last message = %+v", got.LastMessage)
	}
	if got.Cast == nil || got.Cast.Tool != "Bash" || !got.Cast.StartedAt.Equal(startedAt) || got.Cast.TypicalMS != 6000 {
		t.Fatalf("cast = %+v, want Bash at %s with 6000ms typical", got.Cast, startedAt)
	}
}

func TestTrackerSessionChangeIncludesPiProgress(t *testing.T) {
	env := seedServeFixture(t)
	snapshotter := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	setProgress := func(progress string) {
		t.Helper()
		if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
			pane := ss.Panes["agent"]
			pane.Agent = "pi"
			pane.PiProgress = progress
			ss.Panes["agent"] = pane
			return true
		}); err != nil {
			t.Fatalf("update progress: %v", err)
		}
	}
	setProgress("")
	if _, err := snapshotter.TrackerForChange(Change{}); err != nil {
		t.Fatalf("initial tracker: %v", err)
	}
	for _, progress := range []string{"Reviewing index changes", ""} {
		setProgress(progress)
		got, err := snapshotter.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
		if err != nil {
			t.Fatalf("tracker change: %v", err)
		}
		if row := got.Sessions[0]; row.PiProgress != progress || row.LatestActivity != "Bash: go test ./..." {
			t.Fatalf("want progress %q with the existing activity, got %+v", progress, row)
		}
	}
}

func TestTrackerRowCarriesTheCompactionOverlayBesideState(t *testing.T) {
	env := seedServeFixture(t)
	snapshotter := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	since := env.now.Add(-20 * time.Second)
	set := func(since time.Time, trigger string) {
		t.Helper()
		if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
			pane := ss.Panes["agent"]
			pane.CompactingSince, pane.CompactingTrigger = since, trigger
			ss.Panes["agent"] = pane
			return true
		}); err != nil {
			t.Fatalf("update compaction: %v", err)
		}
	}
	initial, err := snapshotter.TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("initial tracker: %v", err)
	}
	if initial.Sessions[0].Compacting != nil {
		t.Fatalf("a session that is not compacting has %+v", initial.Sessions[0].Compacting)
	}
	for _, trigger := range []string{"manual", "auto"} {
		set(since, trigger)
		got, err := snapshotter.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
		if err != nil {
			t.Fatalf("tracker change: %v", err)
		}
		row := got.Sessions[0]
		if row.Compacting == nil || row.Compacting.Trigger != trigger || !row.Compacting.Since.Equal(since) {
			t.Fatalf("compacting = %+v, want %s since %s", row.Compacting, trigger, since)
		}
		// The overlay is beside the state: what the row said before still stands.
		if row.State != initial.Sessions[0].State || row.LatestActivity != initial.Sessions[0].LatestActivity {
			t.Fatalf("row state %q activity %q changed from %q %q", row.State, row.LatestActivity, initial.Sessions[0].State, initial.Sessions[0].LatestActivity)
		}
		data, err := json.Marshal(row)
		if err != nil || !strings.Contains(string(data), `"compacting":{"since":"`) || !strings.Contains(string(data), `"trigger":"`+trigger+`"`) {
			t.Fatalf("row JSON = %s, err = %v", data, err)
		}
	}
	set(time.Time{}, "")
	got, err := snapshotter.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if err != nil {
		t.Fatalf("tracker change: %v", err)
	}
	data, _ := json.Marshal(got.Sessions[0])
	if got.Sessions[0].Compacting != nil || strings.Contains(string(data), `"compacting"`) {
		t.Fatalf("a finished compaction stays on the row: %s", data)
	}
}

func TestStoppedTrackerRowsCopyOnlyNarrationFromSessionState(t *testing.T) {
	env := seedServeFixture(t)
	lastChatAt := env.now.Add(-time.Minute)
	if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.State = "working"
		pane.Activity = "stale state activity"
		pane.LastKind = "PreToolUse"
		pane.LastEvent = env.now.Add(-time.Minute)
		pane.WorkingSince = env.now.Add(-time.Minute)
		pane.LastChatAt = lastChatAt
		pane.LastExchangeKind = "report"
		pane.LastExchangeAt = lastChatAt
		pane.Narration = "latest narration"
		pane.LastMessage = "latest message"
		pane.LastMessageAt = lastChatAt
		pane.Agent = "pi"
		pane.PiProgress = "Stale heading"
		pane.CompactingSince, pane.CompactingTrigger = env.now.Add(-time.Minute), "auto"
		pane.RunningTools = []state.RunningTool{{Tool: "Bash", StartedAt: env.now.Add(-time.Minute)}}
		ss.Panes["agent"] = pane
		return true
	}); err != nil {
		t.Fatalf("seed stopped session state: %v", err)
	}
	assertStopped := func(path string, row SessionSnapshot) {
		t.Helper()
		if row.Status != "stopped" || row.State != "stopped" || row.Narration != "latest narration" {
			t.Fatalf("%s stopped row state/narration = %#v", path, row)
		}
		if row.LastMessage == nil || row.LastMessage.Text != "latest message" {
			t.Fatalf("%s stopped row last message = %+v", path, row.LastMessage)
		}
		if row.ElapsedMS != 0 || row.ElapsedSince != nil || row.LatestActivity != "" || row.LastKind != "" || row.LastChatAt != nil || row.LastExchange != nil || row.Cast != nil || row.PiProgress != "" || row.Compacting != nil {
			t.Fatalf("%s stopped row retained live state: %#v", path, row)
		}
	}

	full := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	full.fetcher = func(tracker.SessionInfo) (tracker.TrackerSnapshot, error) {
		return tracker.TrackerSnapshot{ObservedAt: env.now, Sessions: []tracker.SessionRow{{ID: "qm-demo", Status: "stopped", State: "stopped"}}}, nil
	}
	got, err := full.TrackerForChange(Change{BroadTracker: true})
	if err != nil {
		t.Fatalf("full stopped snapshot: %v", err)
	}
	assertStopped("full refresh", got.Sessions[0])

	incremental := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	incremental.fetcher = func(tracker.SessionInfo) (tracker.TrackerSnapshot, error) {
		return tracker.TrackerSnapshot{ObservedAt: env.now, Sessions: []tracker.SessionRow{{ID: "qm-demo", Status: "active", Agent: "codex"}}}, nil
	}
	if _, err := incremental.TrackerForChange(Change{}); err != nil {
		t.Fatalf("initial active snapshot: %v", err)
	}
	incremental.tmuxClient = tmux.NewClient(fakeTmuxRunner{})
	incremental.router = tmuxroute.New(env.store, map[string]*tmux.Client{"dev_previous": incremental.tmuxClient}, func() string { return "dev_previous" }, nil)
	got, err = incremental.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
	if err != nil {
		t.Fatalf("incremental stopped snapshot: %v", err)
	}
	assertStopped("incremental update", got.Sessions[0])
}

func TestCastSnapshotUsesCommandThenToolMedianFallback(t *testing.T) {
	t.Parallel()
	result := sessionactivity.Result{
		Agent:       "claude",
		RunningTool: &state.RunningTool{Tool: "Bash", Command: "sleep"},
	}
	commandKey := state.ToolDurationKey{Agent: "claude", Tool: "Bash", Command: "sleep"}
	toolKey := state.ToolDurationKey{Agent: "claude", Tool: "Bash"}
	for _, tc := range []struct {
		name     string
		typicals map[state.ToolDurationKey]int64
		want     int64
	}{
		{name: "command median preferred", typicals: map[state.ToolDurationKey]int64{commandKey: 15000, toolKey: 400}, want: 15000},
		{name: "tool median fallback", typicals: map[state.ToolDurationKey]int64{toolKey: 400}, want: 400},
		{name: "no trained median", typicals: map[state.ToolDurationKey]int64{}, want: 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			if got := castSnapshot(result, "", tc.typicals).TypicalMS; got != tc.want {
				t.Fatalf("typical_ms = %d, want %d", got, tc.want)
			}
		})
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

func tempSocketPath(t *testing.T) string {
	t.Helper()
	path := filepath.Join(os.TempDir(), fmt.Sprintf("qm-serve-test-%d.sock", time.Now().UnixNano()))
	t.Cleanup(func() { os.Remove(path) }) //nolint:errcheck
	return path
}

func serveInBackground(t *testing.T, ctx context.Context, srv *Server, socketPath string) <-chan error {
	t.Helper()
	ready := make(chan struct{})
	srv.onListen = func() { close(ready) }
	errc := make(chan error, 1)
	go func() { errc <- srv.Serve(ctx) }()
	waitForSocket(t, ready, socketPath, errc)
	return errc
}

func waitForSocket(t *testing.T, ready <-chan struct{}, path string, serveDone <-chan error) {
	t.Helper()
	select {
	case <-ready:
	case err := <-serveDone:
		t.Fatalf("server stopped before socket appeared: %v", err)
	case <-time.After(serveTestWaitTimeout):
		t.Fatalf("timed out after %s waiting for the server socket", serveTestWaitTimeout)
	}
	conn, err := net.Dial("unix", path)
	if err != nil {
		t.Fatalf("dial socket after listener ready signal: %v", err)
	}
	conn.Close() //nolint:errcheck
}

func writeRequest(t *testing.T, enc *json.Encoder, req map[string]any) {
	t.Helper()
	if err := enc.Encode(req); err != nil {
		t.Fatalf("write request: %v", err)
	}
}

func assertResponseTopic(t *testing.T, dec *json.Decoder, topic string) Envelope {
	t.Helper()
	var env Envelope
	if err := dec.Decode(&env); err != nil {
		t.Fatalf("decode response %s: %v", topic, err)
	}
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

func sendMutation(t *testing.T, socketPath string, req map[string]any) Envelope {
	t.Helper()
	env := sendRawMutation(t, socketPath, req)
	if env.Type != "response" || env.OK == nil || !*env.OK {
		t.Fatalf("mutation response = %#v, want ok", env)
	}
	return env
}

func sendRawMutation(t *testing.T, socketPath string, req map[string]any) Envelope {
	return sendRawMutationWithDeadline(t, socketPath, req, 0)
}

func sendRawMutationWithDeadline(t *testing.T, socketPath string, req map[string]any, timeout time.Duration) Envelope {
	t.Helper()
	conn, enc, dec := dialServe(t, socketPath)
	defer conn.Close() //nolint:errcheck
	if timeout > 0 {
		if err := conn.SetDeadline(time.Now().Add(timeout)); err != nil {
			t.Fatalf("set mutation socket deadline: %v", err)
		}
	}
	writeRequest(t, enc, req)
	var env Envelope
	if err := dec.Decode(&env); err != nil {
		t.Fatalf("decode mutation response: %v", err)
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

func dialServe(t *testing.T, socketPath string) (net.Conn, *json.Encoder, *json.Decoder) {
	t.Helper()
	conn, err := net.Dial("unix", socketPath)
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	return conn, json.NewEncoder(conn), json.NewDecoder(conn)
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

func TestSnapshotterTrackerActiveSubagentsCountsRunningChildren(t *testing.T) {
	tests := []struct {
		name  string
		count int
		want  int
	}{
		{name: "none", count: 0, want: 0},
		{name: "two running", count: 2, want: 2},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			env := seedServeFixture(t)
			snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
			if _, err := snap.TrackerForChange(Change{}); err != nil {
				t.Fatalf("initial Tracker: %v", err)
			}
			if err := state.UpdateSessionState("qm-demo", func(ss *state.SessionState) bool {
				pane := ss.Panes["agent"]
				pane.ActiveSubagents = make(map[string]string, tc.count)
				for i := 0; i < tc.count; i++ {
					pane.ActiveSubagents[fmt.Sprintf("task-%d", i)] = "general-purpose"
				}
				ss.Panes["agent"] = pane
				return true
			}); err != nil {
				t.Fatalf("update sub-agents: %v", err)
			}
			got, err := snap.TrackerForChange(Change{Topics: []string{topicTracker}, SessionIDs: []string{"qm-demo"}})
			if err != nil {
				t.Fatalf("tracker change: %v", err)
			}
			if row := got.Sessions[0]; row.ActiveSubagents != tc.want {
				t.Fatalf("active_subagents = %d, want %d", row.ActiveSubagents, tc.want)
			}
			data, err := json.Marshal(got.Sessions[0])
			if err != nil {
				t.Fatalf("marshal row: %v", err)
			}
			if hasKey := strings.Contains(string(data), `"active_subagents"`); hasKey != (tc.want > 0) {
				t.Fatalf("row JSON has active_subagents = %t, want %t: %s", hasKey, tc.want > 0, data)
			}
		})
	}
}

// getRepoColor returns a repo's color under root and whether one is set.
func getRepoColor(root, identity string) (state.RepoColor, bool, error) {
	m, err := state.NewRepoColorStore(root).Load()
	rc, ok := m[identity]
	return rc, ok, err
}
