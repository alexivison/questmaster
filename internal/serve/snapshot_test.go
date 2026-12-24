//go:build linux || darwin

package serve

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tracker"
)

func TestSnapshotterSurfacesTracker(t *testing.T) {
	env := seedServeFixture(t)
	snap := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })

	got, err := snap.TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("Tracker: %v", err)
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
	snap.fetcher = func() (tracker.TrackerSnapshot, error) {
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
	snap.fetcher = func() (tracker.TrackerSnapshot, error) {
		fetches++
		return tracker.TrackerSnapshot{
			ObservedAt: env.now,
			Sessions: []tracker.SessionRow{{
				ID:           "qm-demo",
				Title:        "Serve runtime JSON",
				Status:       "active",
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
	snap.fetcher = func() (tracker.TrackerSnapshot, error) {
		return tracker.TrackerSnapshot{ObservedAt: env.now, Sessions: []tracker.SessionRow{{
			ID: "qm-demo", Status: "active", Agent: "codex",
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
