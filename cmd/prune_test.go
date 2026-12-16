//go:build linux || darwin

package cmd

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

func testPruneRouter(store *state.Store, client *tmux.Client) *tmuxroute.Router {
	return tmuxroute.New(store, map[string]*tmux.Client{"default": tmux.NewClient(allPassRunner()), "dev_previous": client}, func() string { return "dev_previous" }, nil)
}

func TestPruneHelpDoesNotMentionArtifacts(t *testing.T) {
	t.Parallel()

	cmd := newPruneCmd(nil, nil, nil, nil)
	var buf bytes.Buffer
	cmd.SetOut(&buf)
	cmd.SetErr(&buf)
	cmd.SetArgs([]string{"--help"})

	if err := cmd.Execute(); err != nil {
		t.Fatalf("help: %v", err)
	}

	if cmd.Flags().Lookup("artifacts") != nil {
		t.Fatal("artifacts flag should not be registered")
	}

	out := buf.String()
	if strings.Contains(out, "--artifacts") || strings.Contains(out, "artifacts") {
		t.Fatalf("help should not mention artifacts, got:\n%s", out)
	}
}

// ---------------------------------------------------------------------------
// Mock tmux runner for runPrune tests
// ---------------------------------------------------------------------------

type pruneRunner struct {
	sessions map[string]bool
}

func (r *pruneRunner) Run(_ context.Context, args ...string) (string, error) {
	if len(args) >= 1 && args[0] == "list-sessions" {
		var names []string
		for s := range r.sessions {
			names = append(names, s)
		}
		if len(names) == 0 {
			return "", &tmux.ExitError{Code: 1, Stderr: "no server running"}
		}
		result := ""
		for i, s := range names {
			if i > 0 {
				result += "\n"
			}
			result += s
		}
		return result, nil
	}
	return "", &tmux.ExitError{Code: 1}
}

func writeManifestFile(t *testing.T, root, sessionID string, data map[string]any, age time.Duration) {
	t.Helper()
	raw, err := json.Marshal(data)
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	path := filepath.Join(root, sessionID+".json")
	if err := os.WriteFile(path, raw, 0o644); err != nil {
		t.Fatalf("write: %v", err)
	}
	past := time.Now().Add(-age)
	if err := os.Chtimes(path, past, past); err != nil {
		t.Fatalf("chtimes: %v", err)
	}
}

func TestClassBackfillPreservesOldManifestRecencyForPrune(t *testing.T) {
	root := t.TempDir()
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	if err := store.Create(state.Manifest{TmuxServer: "dev_previous",
		SessionID: "qm-old",
		Cwd:       "/tmp",
		Agents:    []state.AgentManifest{{Name: "codex", Role: "agent"}},
	}); err != nil {
		t.Fatalf("create manifest: %v", err)
	}
	manifest, err := store.Read("qm-old")
	if err != nil {
		t.Fatalf("read manifest: %v", err)
	}
	manifest.UpdatedAt = "2020-01-02T03:04:05Z"
	raw, err := json.Marshal(manifest)
	if err != nil {
		t.Fatalf("marshal manifest: %v", err)
	}
	manifestPath := filepath.Join(root, "qm-old.json")
	if err := os.WriteFile(manifestPath, raw, 0o644); err != nil {
		t.Fatalf("write old manifest: %v", err)
	}
	oldTime := time.Now().Add(-30 * 24 * time.Hour)
	if err := os.Chtimes(manifestPath, oldTime, oldTime); err != nil {
		t.Fatalf("age manifest: %v", err)
	}
	watcher := watchManifestDirectory(t, root)
	beforeInfo, err := os.Stat(manifestPath)
	if err != nil {
		t.Fatalf("stat old manifest: %v", err)
	}

	client := tmux.NewClient(&pruneRunner{sessions: map[string]bool{}})
	job := session.NewClassBackfillJob(store, client, testPruneRouter(store, client))
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan error, 1)
	go func() { done <- job.Run(ctx) }()
	after := waitForManifestDisplayClass(t, watcher, store, "qm-old", done)
	cancel()
	if err := <-done; err != nil {
		t.Fatalf("backfill job: %v", err)
	}
	if _, err := state.ValidateSessionClass(after.DisplayClass()); err != nil {
		t.Fatalf("backfilled class = %q, want a valid non-empty class: %v", after.DisplayClass(), err)
	}
	if after.UpdatedAt != manifest.UpdatedAt {
		t.Fatalf("updated_at = %q, want preserved %q", after.UpdatedAt, manifest.UpdatedAt)
	}
	if after.CreatedAt != manifest.CreatedAt {
		t.Fatalf("created_at = %q, want preserved %q", after.CreatedAt, manifest.CreatedAt)
	}
	afterInfo, err := os.Stat(manifestPath)
	if err != nil {
		t.Fatalf("stat backfilled manifest: %v", err)
	}
	if !afterInfo.ModTime().Equal(beforeInfo.ModTime()) {
		t.Fatalf("manifest mtime = %v, want preserved %v", afterInfo.ModTime(), beforeInfo.ModTime())
	}

	result, err := pruneManifests(t.Context(), store, client, 7, true, testPruneRouter(store, client))
	if err != nil {
		t.Fatalf("prune old manifest: %v", err)
	}
	if result.Pruned != 2 || len(result.Paths) != 2 || result.Paths[0] != manifestPath || result.Paths[1] != manifestPath+".lock" {
		t.Fatalf("prune result = %#v, want old manifest candidate", result)
	}
}

// ---------------------------------------------------------------------------
// runPrune deregistration test
// ---------------------------------------------------------------------------

func TestPrune_DeregistersFromParent(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	runner := &pruneRunner{sessions: map[string]bool{
		"qm-master": true, // master is alive
	}}
	client := tmux.NewClient(runner)

	// Create master manifest (alive, won't be pruned) with worker in list
	masterData := map[string]any{
		"session_id":   "qm-master",
		"cwd":          "/tmp",
		"session_type": "master",
		"workers":      []string{"qm-old-worker"},
	}
	writeManifestFile(t, root, "qm-master", masterData, 0)

	// Create old dead worker manifest referencing parent
	workerData := map[string]any{
		"session_id":     "qm-old-worker",
		"cwd":            "/tmp",
		"parent_session": "qm-master",
	}
	writeManifestFile(t, root, "qm-old-worker", workerData, 10*24*time.Hour)

	result, err := pruneManifests(t.Context(), store, client, 7, false, testPruneRouter(store, client))
	if err != nil {
		t.Fatalf("prune: %v", err)
	}
	if result.Pruned != 1 {
		t.Fatalf("pruned = %d, want 1", result.Pruned)
	}

	// Worker manifest should be deleted
	if _, err := os.Stat(filepath.Join(root, "qm-old-worker.json")); !os.IsNotExist(err) {
		t.Fatal("expected worker manifest to be pruned")
	}

	// Worker should be deregistered from master's Workers list
	m, err := store.Read("qm-master")
	if err != nil {
		t.Fatalf("read master: %v", err)
	}
	for _, w := range m.Workers {
		if w == "qm-old-worker" {
			t.Fatal("pruned worker should have been removed from master's Workers list")
		}
	}
}

func TestRunPrune_SkipsLiveSessionManifests(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	runner := &pruneRunner{sessions: map[string]bool{
		"qm-alive": true,
	}}
	client := tmux.NewClient(runner)

	writeManifestFile(t, root, "qm-alive", map[string]any{
		"session_id": "qm-alive",
		"cwd":        "/tmp",
	}, 10*24*time.Hour)

	result, err := pruneManifests(t.Context(), store, client, 7, false, testPruneRouter(store, client))
	if err != nil {
		t.Fatalf("prune: %v", err)
	}
	if result.Pruned != 0 {
		t.Fatalf("pruned = %d, want 0", result.Pruned)
	}

	if _, err := os.Stat(filepath.Join(root, "qm-alive.json")); err != nil {
		t.Fatal("live session manifest should not be pruned")
	}
}

func TestRunPrune_DryRunPreviewsManifestAndPreservesState(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	runner := &pruneRunner{sessions: map[string]bool{
		"qm-master": true,
	}}
	client := tmux.NewClient(runner)

	masterData := map[string]any{
		"session_id":   "qm-master",
		"cwd":          "/tmp",
		"session_type": "master",
		"workers":      []string{"qm-old-worker"},
	}
	writeManifestFile(t, root, "qm-master", masterData, 0)

	workerData := map[string]any{
		"session_id":     "qm-old-worker",
		"cwd":            "/tmp",
		"parent_session": "qm-master",
	}
	writeManifestFile(t, root, "qm-old-worker", workerData, 10*24*time.Hour)

	result, err := pruneManifests(t.Context(), store, client, 7, true, testPruneRouter(store, client))
	if err != nil {
		t.Fatalf("prune: %v", err)
	}
	if result.Pruned != 1 {
		t.Fatalf("pruned = %d, want 1", result.Pruned)
	}

	workerPath := filepath.Join(root, "qm-old-worker.json")
	if len(result.Paths) != 1 || result.Paths[0] != workerPath {
		t.Fatalf("dry-run paths = %#v, want %s", result.Paths, workerPath)
	}
	if _, err := os.Stat(workerPath); err != nil {
		t.Fatal("dry-run should not delete stale worker manifest")
	}

	m, err := store.Read("qm-master")
	if err != nil {
		t.Fatalf("read master: %v", err)
	}
	found := false
	for _, w := range m.Workers {
		if w == "qm-old-worker" {
			found = true
			break
		}
	}
	if !found {
		t.Fatal("dry-run should not deregister the worker from its parent manifest")
	}

}

func TestPruneOrphanDirectories(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"qm-orphan", "qm-recent", "qm-live", "qm-manifest", "not-a-session"} {
		if err := os.Mkdir(filepath.Join(root, name), 0o700); err != nil {
			t.Fatal(err)
		}
		past := time.Now().Add(-10 * 24 * time.Hour)
		if name == "qm-recent" {
			past = time.Now()
		}
		if err := os.Chtimes(filepath.Join(root, name), past, past); err != nil {
			t.Fatal(err)
		}
	}
	writeManifestFile(t, root, "qm-manifest", map[string]any{"session_id": "qm-manifest", "cwd": "/tmp"}, 0)
	outside := t.TempDir()
	if err := os.Symlink(outside, filepath.Join(root, "qm-symlink")); err != nil {
		t.Fatal(err)
	}
	client := tmux.NewClient(&pruneRunner{sessions: map[string]bool{"qm-live": true}})
	orphan := filepath.Join(root, "qm-orphan")
	for _, dryRun := range []bool{true, false} {
		result, err := pruneManifests(t.Context(), store, client, 7, dryRun, testPruneRouter(store, client))
		if err != nil {
			t.Fatal(err)
		}
		if result.Pruned != 1 || len(result.Paths) != 1 || result.Paths[0] != orphan {
			t.Fatalf("dry_run=%t result=%+v", dryRun, result)
		}
		_, err = os.Stat(orphan)
		if dryRun && err != nil || !dryRun && !os.IsNotExist(err) {
			t.Fatalf("dry_run=%t orphan stat=%v", dryRun, err)
		}
	}
	for _, name := range []string{"qm-recent", "qm-live", "qm-manifest", "not-a-session", "qm-symlink"} {
		if _, err := os.Lstat(filepath.Join(root, name)); err != nil {
			t.Fatalf("%s was removed: %v", name, err)
		}
	}
	if _, err := os.Stat(outside); err != nil {
		t.Fatalf("symlink target was removed: %v", err)
	}
}

func TestPruneRuntimeDirectories(t *testing.T) {
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	// qm-young has no manifest either, but is younger than the cutoff: a session
	// being created can have a runtime directory before its manifest.
	ids := []string{"qm-orphan", "qm-manifest", "qm-live", "qm-symlink", "not-a-session", "qm-young"}
	for _, id := range ids {
		if id == "qm-symlink" {
			continue
		}
		if err := state.EnsureRuntimeDir(state.NewRuntimeDir(root, id)); err != nil {
			t.Fatal(err)
		}
	}
	target := t.TempDir()
	if err := os.WriteFile(filepath.Join(target, "keep"), []byte("untouched"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, filepath.Join(state.NewRuntimeDir(root, "qm-orphan"), "escape")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, state.NewRuntimeDir(root, "qm-symlink")); err != nil {
		t.Fatal(err)
	}
	writeManifestFile(t, root, "qm-manifest", map[string]any{"session_id": "qm-manifest", "cwd": "/tmp"}, 0)
	client := tmux.NewClient(&pruneRunner{sessions: map[string]bool{"qm-live": true}})
	orphan := state.NewRuntimeDir(root, "qm-orphan")
	old := time.Now().Add(-10 * 24 * time.Hour)
	if err := os.Chtimes(orphan, old, old); err != nil {
		t.Fatal(err)
	}
	legacyRoot := filepath.Join(t.TempDir(), "legacy")
	for _, dryRun := range []bool{true, false} {
		result, err := pruneManifestsWithLegacyRoot(t.Context(), store, client, 7, dryRun, legacyRoot, testPruneRouter(store, client))
		if err != nil {
			t.Fatal(err)
		}
		if result.Pruned != 1 || len(result.Paths) != 1 || result.Paths[0] != orphan {
			t.Fatalf("dry_run=%t result=%+v, want %s", dryRun, result, orphan)
		}
		_, err = os.Lstat(orphan)
		if dryRun && err != nil || !dryRun && !os.IsNotExist(err) {
			t.Fatalf("dry_run=%t orphan stat=%v", dryRun, err)
		}
	}
	for _, id := range ids[1:] {
		if _, err := os.Lstat(state.NewRuntimeDir(root, id)); err != nil {
			t.Fatalf("%s was removed: %v", id, err)
		}
	}
	if _, err := os.Stat(target); err != nil {
		t.Fatalf("symlink target was removed: %v", err)
	}
	if data, err := os.ReadFile(filepath.Join(target, "keep")); err != nil || string(data) != "untouched" {
		t.Fatalf("symlink target changed: %q, %v", data, err)
	}
}

func TestPruneStaleManifestRemovesRecordedRuntimeDir(t *testing.T) {
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	id := "qm-stale-runtime"
	dir := state.NewRuntimeDir(root, id)
	if err := state.EnsureRuntimeDir(dir); err != nil {
		t.Fatal(err)
	}
	writeManifestFile(t, root, id, map[string]any{"session_id": id, "cwd": "/tmp", "runtime_dir": dir}, 10*24*time.Hour)
	manifestPath := filepath.Join(root, id+".json")
	client := tmux.NewClient(&pruneRunner{sessions: map[string]bool{}})
	legacyRoot := filepath.Join(t.TempDir(), "legacy")
	for _, dryRun := range []bool{true, false} {
		result, err := pruneManifestsWithLegacyRoot(t.Context(), store, client, 7, dryRun, legacyRoot, testPruneRouter(store, client))
		if err != nil {
			t.Fatal(err)
		}
		if result.Pruned != 2 || len(result.Paths) != 2 || result.Paths[0] != manifestPath || result.Paths[1] != dir {
			t.Fatalf("dry_run=%t result=%+v", dryRun, result)
		}
		for _, path := range []string{manifestPath, dir} {
			_, err := os.Lstat(path)
			if dryRun && err != nil || !dryRun && !os.IsNotExist(err) {
				t.Fatalf("dry_run=%t stat %s: %v", dryRun, path, err)
			}
		}
	}
}

func TestPruneLegacyRuntimeDirectories(t *testing.T) {
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	t.Setenv("HOME", t.TempDir())
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	base := t.TempDir()
	realRoot := filepath.Join(base, "real")
	legacyRoot := filepath.Join(base, "link")
	if err := os.Mkdir(realRoot, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(realRoot, legacyRoot); err != nil {
		t.Fatal(err)
	}
	// qm-orphan has no manifest; qm-502 and qm-probe stand for the daemon's
	// socket directory and another tool's scratch directory, which share the
	// qm- prefix. The legacy root is never scanned, so all three stay.
	for _, id := range []string{"qm-orphan", "qm-live", "qm-manifest", "qm-stale", "qm-502", "qm-probe"} {
		if err := os.Mkdir(filepath.Join(realRoot, id), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	target := filepath.Join(base, "target")
	if err := os.Mkdir(target, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, filepath.Join(realRoot, "qm-symlink")); err != nil {
		t.Fatal(err)
	}
	writeManifestFile(t, root, "qm-manifest", map[string]any{"session_id": "qm-manifest", "cwd": "/tmp"}, 0)
	writeManifestFile(t, root, "qm-stale", map[string]any{"session_id": "qm-stale", "cwd": "/tmp"}, 10*24*time.Hour)
	client := tmux.NewClient(&pruneRunner{sessions: map[string]bool{"qm-live": true}})
	for _, dryRun := range []bool{true, false} {
		result, err := pruneManifestsWithLegacyRoot(t.Context(), store, client, 7, dryRun, legacyRoot, testPruneRouter(store, client))
		if err != nil {
			t.Fatal(err)
		}
		want := map[string]bool{
			filepath.Join(root, "qm-stale.json"):  true,
			filepath.Join(legacyRoot, "qm-stale"): true,
		}
		if result.Pruned != len(want) || len(result.Paths) != len(want) {
			t.Fatalf("dry_run=%t result=%+v", dryRun, result)
		}
		for _, path := range result.Paths {
			if !want[path] {
				t.Fatalf("dry_run=%t unexpected path %s", dryRun, path)
			}
			delete(want, path)
		}
		if len(want) != 0 {
			t.Fatalf("dry_run=%t missing paths %v", dryRun, want)
		}
		for _, id := range []string{"qm-stale"} {
			_, err := os.Lstat(filepath.Join(legacyRoot, id))
			if dryRun && err != nil || !dryRun && !os.IsNotExist(err) {
				t.Fatalf("dry_run=%t stat %s: %v", dryRun, id, err)
			}
		}
	}
	for _, id := range []string{"qm-live", "qm-manifest", "qm-orphan", "qm-502", "qm-probe"} {
		if _, err := os.Lstat(filepath.Join(legacyRoot, id)); err != nil {
			t.Fatalf("protected legacy directory %s removed: %v", id, err)
		}
	}
	if _, err := os.Lstat(filepath.Join(realRoot, "qm-symlink")); err != nil {
		t.Fatalf("symlinked entry was removed: %v", err)
	}
	if _, err := os.Stat(target); err != nil {
		t.Fatalf("symlinked entry's target was removed: %v", err)
	}
}

func TestPruneLegacyRuntimeParentSymlinkToFile(t *testing.T) {
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	t.Setenv("HOME", t.TempDir())
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	base := t.TempDir()
	file := filepath.Join(base, "file")
	if err := os.WriteFile(file, []byte("untouched"), 0o600); err != nil {
		t.Fatal(err)
	}
	legacyRoot := filepath.Join(base, "link")
	if err := os.Symlink(file, legacyRoot); err != nil {
		t.Fatal(err)
	}
	client := tmux.NewClient(&pruneRunner{sessions: map[string]bool{}})
	result, err := pruneManifestsWithLegacyRoot(t.Context(), store, client, 7, false, legacyRoot, testPruneRouter(store, client))
	if err != nil {
		t.Fatal(err)
	}
	if result.Pruned != 0 || len(result.Paths) != 0 {
		t.Fatalf("prune result = %+v, want no paths", result)
	}
	if data, err := os.ReadFile(file); err != nil || string(data) != "untouched" {
		t.Fatalf("symlink target changed: %q, %v", data, err)
	}
}

func TestPruneRuntimeParentSymlinkIsSkipped(t *testing.T) {
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	t.Setenv("HOME", t.TempDir())
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	realRoot := filepath.Join(t.TempDir(), "real")
	if err := os.Mkdir(realRoot, 0o700); err != nil {
		t.Fatal(err)
	}
	orphan := filepath.Join(realRoot, "qm-orphan")
	if err := os.Mkdir(orphan, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(realRoot, filepath.Join(root, "runtime")); err != nil {
		t.Fatal(err)
	}
	client := tmux.NewClient(&pruneRunner{sessions: map[string]bool{}})
	result, err := pruneManifestsWithLegacyRoot(t.Context(), store, client, 7, false, "", testPruneRouter(store, client))
	if err != nil {
		t.Fatal(err)
	}
	if result.Pruned != 0 || len(result.Paths) != 0 {
		t.Fatalf("prune result = %+v, want no paths", result)
	}
	if _, err := os.Stat(orphan); err != nil {
		t.Fatalf("runtime symlink target was removed: %v", err)
	}
}

func TestPrune_JSONDryRun(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-stale", "old", "/tmp/old", "regular")
	ageManifest(t, store, "qm-stale", 8)

	out := runCmd(t, store, sessionsRunner(), "session", "prune", "--dry-run")

	var got struct {
		Days   int      `json:"days"`
		DryRun bool     `json:"dry_run"`
		Pruned int      `json:"pruned"`
		Paths  []string `json:"paths"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("prune output is not JSON: %v\n%s", err, out)
	}
	if got.Days != defaultPruneDays || !got.DryRun || got.Pruned != 2 || len(got.Paths) != 2 {
		t.Fatalf("prune JSON mismatch: %#v", got)
	}
	if _, err := store.Read("qm-stale"); err != nil {
		t.Fatalf("dry-run should keep manifest: %v", err)
	}
}

// pruneTreeFixture writes a master with workers, each with a state directory
// and a runtime directory, and returns the master's workers.
func pruneTreeFixture(t *testing.T, root, master string, masterAge time.Duration, workerAges map[string]time.Duration) []string {
	t.Helper()
	var workers []string
	for id := range workerAges {
		workers = append(workers, id)
	}
	writeManifestFile(t, root, master, map[string]any{"session_id": master, "cwd": "/tmp", "session_type": "master", "agents": []map[string]any{{"name": "claude", "role": "master", "cli": "claude"}}, "workers": workers, "runtime_dir": state.NewRuntimeDir(root, master)}, masterAge)
	ids := append([]string{master}, workers...)
	for id, age := range workerAges {
		writeManifestFile(t, root, id, map[string]any{"session_id": id, "cwd": "/tmp", "parent_session": master, "runtime_dir": state.NewRuntimeDir(root, id)}, age)
	}
	for _, id := range ids {
		if err := os.Mkdir(filepath.Join(root, id), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := state.EnsureRuntimeDir(state.NewRuntimeDir(root, id)); err != nil {
			t.Fatal(err)
		}
	}
	return workers
}

func sessionLeftovers(root string, ids ...string) []string {
	var left []string
	for _, id := range ids {
		for _, p := range []string{filepath.Join(root, id+".json"), filepath.Join(root, id), state.NewRuntimeDir(root, id)} {
			if _, err := os.Lstat(p); err == nil {
				left = append(left, p)
			}
		}
	}
	return left
}

func TestPruneOneRunRemovesWholeSessionTree(t *testing.T) {
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	old := 10 * 24 * time.Hour
	var ids []string
	for _, m := range []string{"qm-m1", "qm-m2"} {
		ages := map[string]time.Duration{}
		for _, w := range []string{"qm-" + m[3:] + "-w1", "qm-" + m[3:] + "-w2", "qm-" + m[3:] + "-w3", "qm-" + m[3:] + "-w4", "qm-" + m[3:] + "-w5"} {
			ages[w] = old
		}
		ids = append(ids, m)
		for _, w := range pruneTreeFixture(t, root, m, old, ages) {
			ids = append(ids, w)
		}
	}
	client := tmux.NewClient(&pruneRunner{sessions: map[string]bool{}})
	legacyRoot := filepath.Join(t.TempDir(), "legacy")
	dry, err := pruneManifestsWithLegacyRoot(t.Context(), store, client, 7, true, legacyRoot, testPruneRouter(store, client))
	if err != nil {
		t.Fatal(err)
	}
	if len(sessionLeftovers(root, ids...)) != 36 {
		t.Fatalf("dry run changed the tree: %v", sessionLeftovers(root, ids...))
	}
	real, err := pruneManifestsWithLegacyRoot(t.Context(), store, client, 7, false, legacyRoot, testPruneRouter(store, client))
	if err != nil {
		t.Fatal(err)
	}
	if left := sessionLeftovers(root, ids...); len(left) != 0 {
		t.Fatalf("left after one run: %v", left)
	}
	if real.Pruned != 36 || len(real.Paths) != 36 {
		t.Fatalf("real run pruned %d, paths %d, want 36", real.Pruned, len(real.Paths))
	}
	if strings.Join(sorted(dry.Paths), "\n") != strings.Join(sorted(real.Paths), "\n") || dry.Pruned != real.Pruned {
		t.Fatalf("dry-run paths differ from real run:\n%v\n%v", sorted(dry.Paths), sorted(real.Paths))
	}
}

func sorted(in []string) []string {
	out := append([]string(nil), in...)
	sort.Strings(out)
	return out
}

func TestPruneMasterKeepsRecentWorkerAndModTime(t *testing.T) {
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	old := 10 * 24 * time.Hour
	pruneTreeFixture(t, root, "qm-m", old, map[string]time.Duration{"qm-old1": old, "qm-old2": old, "qm-recent": time.Hour})
	masterPath := filepath.Join(root, "qm-m.json")
	before, err := os.Stat(masterPath)
	if err != nil {
		t.Fatal(err)
	}
	client := tmux.NewClient(&pruneRunner{sessions: map[string]bool{}})
	legacyRoot := filepath.Join(t.TempDir(), "legacy")
	for _, dryRun := range []bool{true, false} {
		if _, err := pruneManifestsWithLegacyRoot(t.Context(), store, client, 7, dryRun, legacyRoot, testPruneRouter(store, client)); err != nil {
			t.Fatal(err)
		}
	}
	if left := sessionLeftovers(root, "qm-old1", "qm-old2"); len(left) != 0 {
		t.Fatalf("old workers left: %v", left)
	}
	if left := sessionLeftovers(root, "qm-m", "qm-recent"); len(left) != 6 {
		t.Fatalf("master and recent worker should keep all 6 paths, have %v", left)
	}
	after, err := os.Stat(masterPath)
	if err != nil {
		t.Fatal(err)
	}
	if !after.ModTime().Equal(before.ModTime()) {
		t.Fatalf("master mtime changed: %v -> %v", before.ModTime(), after.ModTime())
	}
	m, err := store.Read("qm-m")
	if err != nil {
		t.Fatal(err)
	}
	if len(m.Workers) != 1 || m.Workers[0] != "qm-recent" {
		t.Fatalf("master workers = %v, want [qm-recent]", m.Workers)
	}
}

func TestPruneKeepsLiveSessionTree(t *testing.T) {
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	old := 10 * 24 * time.Hour
	pruneTreeFixture(t, root, "qm-live-m", old, map[string]time.Duration{"qm-old": old})
	pruneTreeFixture(t, root, "qm-dead-m", old, map[string]time.Duration{"qm-live-w": old})
	client := tmux.NewClient(&pruneRunner{sessions: map[string]bool{"qm-live-m": true, "qm-live-w": true}})
	legacyRoot := filepath.Join(t.TempDir(), "legacy")
	if _, err := pruneManifestsWithLegacyRoot(t.Context(), store, client, 7, false, legacyRoot, testPruneRouter(store, client)); err != nil {
		t.Fatal(err)
	}
	if left := sessionLeftovers(root, "qm-live-m", "qm-live-w", "qm-dead-m"); len(left) != 9 {
		t.Fatalf("live sessions, and the master of a live worker, must stay whole: %v", left)
	}
	if left := sessionLeftovers(root, "qm-old"); len(left) != 0 {
		t.Fatalf("old worker left: %v", left)
	}
}

func TestPruneMasterWithDanglingWorker(t *testing.T) {
	old := 10 * 24 * time.Hour
	for _, tc := range []struct {
		name     string
		live     map[string]bool
		wantGone bool
	}{
		{name: "dangling not live", live: map[string]bool{}, wantGone: true},
		{name: "dangling live", live: map[string]bool{"qm-ghost": true}, wantGone: false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			root := t.TempDir()
			t.Setenv(state.StateRootEnv, root)
			store, err := state.NewStore(root)
			if err != nil {
				t.Fatal(err)
			}
			// qm-ghost has no manifest; the master lists it.
			writeManifestFile(t, root, "qm-m", map[string]any{"session_id": "qm-m", "cwd": "/tmp", "session_type": "master", "agents": []map[string]any{{"name": "claude", "role": "master", "cli": "claude"}}, "workers": []string{"qm-ghost"}}, old)
			client := tmux.NewClient(&pruneRunner{sessions: tc.live})
			legacyRoot := filepath.Join(t.TempDir(), "legacy")
			var paths [2][]string
			for i, dryRun := range []bool{true, false} {
				result, err := pruneManifestsWithLegacyRoot(t.Context(), store, client, 7, dryRun, legacyRoot, testPruneRouter(store, client))
				if err != nil {
					t.Fatal(err)
				}
				paths[i] = result.Paths
			}
			if strings.Join(paths[0], "\n") != strings.Join(paths[1], "\n") {
				t.Fatalf("dry-run paths %v differ from real run %v", paths[0], paths[1])
			}
			_, err = os.Lstat(filepath.Join(root, "qm-m.json"))
			if gone := os.IsNotExist(err); gone != tc.wantGone {
				t.Fatalf("master removed = %t, want %t (err %v)", gone, tc.wantGone, err)
			}
		})
	}
}

func runPruneAuto(t *testing.T, store *state.Store, args ...string) (string, error) {
	t.Helper()
	cmd := newPruneCmd(store, nil, nil, nil)
	var out bytes.Buffer
	cmd.SetOut(&out)
	cmd.SetErr(&bytes.Buffer{})
	cmd.SetArgs(append([]string{"auto"}, args...))
	err := cmd.Execute()
	var compact bytes.Buffer
	if json.Compact(&compact, out.Bytes()) != nil {
		return strings.TrimSpace(out.String()), err
	}
	return compact.String(), err
}

func TestPruneAutoShowsAndSetsSettings(t *testing.T) {
	t.Parallel()
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	steps := []struct {
		args []string
		want string
	}{
		{nil, `{"enabled":true,"days":30}`},
		{[]string{"--days", "10"}, `{"enabled":true,"days":10}`},
		{[]string{"--off"}, `{"enabled":false,"days":10}`},
		{nil, `{"enabled":false,"days":10}`},
		{[]string{"--on", "--days", "3"}, `{"enabled":true,"days":3}`},
	}
	for _, step := range steps {
		got, err := runPruneAuto(t, store, step.args...)
		if err != nil || got != step.want {
			t.Fatalf("prune auto %v = %q, %v; want %q", step.args, got, err, step.want)
		}
	}
}

func TestPruneAutoRejectsBadInput(t *testing.T) {
	t.Parallel()
	for _, args := range [][]string{{"--on", "--off"}, {"--days", "0"}, {"--days", "-1"}} {
		store, err := state.NewStore(t.TempDir())
		if err != nil {
			t.Fatal(err)
		}
		if got, err := runPruneAuto(t, store, args...); err == nil {
			t.Fatalf("prune auto %v succeeded: %q", args, got)
		}
		if _, err := os.Stat(filepath.Join(store.Root(), state.PruneSettingsFile)); err == nil {
			t.Fatalf("prune auto %v wrote a settings file", args)
		}
	}
}

func TestPruneAutoLeavesAnUnparsableFile(t *testing.T) {
	t.Parallel()
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(store.Root(), state.PruneSettingsFile)
	if err := os.WriteFile(path, []byte("{"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{nil, {"--off"}} {
		if got, err := runPruneAuto(t, store, args...); err == nil {
			t.Fatalf("prune auto %v succeeded on a broken file: %q", args, got)
		}
	}
	if data, _ := os.ReadFile(path); string(data) != "{" {
		t.Fatalf("file changed: %q", data)
	}
}

func writeLockFiles(t *testing.T, store *state.Store, id string) []string {
	t.Helper()
	paths := store.SessionLockPaths(id)
	for _, p := range paths {
		if err := os.WriteFile(p, nil, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return paths
}

func TestPruneRemovesLockFilesOfSessionsWithoutManifest(t *testing.T) {
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, root)
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	old := 10 * 24 * time.Hour
	gone := writeLockFiles(t, store, "qm-gone") // deleted long ago
	for _, p := range gone {
		if err := os.Chtimes(p, time.Now().Add(-old), time.Now().Add(-old)); err != nil {
			t.Fatal(err)
		}
	}
	fresh := writeLockFiles(t, store, "qm-fresh")   // no manifest yet, locks younger than the cutoff
	live := writeLockFiles(t, store, "qm-live")     // no manifest, but tmux has it
	recent := writeLockFiles(t, store, "qm-recent") // manifest too young to prune
	pruned := writeLockFiles(t, store, "qm-pruned") // manifest pruned in this run
	writeManifestFile(t, root, "qm-recent", map[string]any{"session_id": "qm-recent", "cwd": "/tmp"}, time.Hour)
	writeManifestFile(t, root, "qm-pruned", map[string]any{"session_id": "qm-pruned", "cwd": "/tmp"}, old)
	if err := os.WriteFile(filepath.Join(root, "notes.lock"), nil, 0o644); err != nil {
		t.Fatal(err)
	}
	client := tmux.NewClient(&pruneRunner{sessions: map[string]bool{"qm-live": true}})
	legacyRoot := filepath.Join(t.TempDir(), "legacy")

	dry, err := pruneManifestsWithLegacyRoot(t.Context(), store, client, 7, true, legacyRoot, testPruneRouter(store, client))
	if err != nil {
		t.Fatal(err)
	}
	real, err := pruneManifestsWithLegacyRoot(t.Context(), store, client, 7, false, legacyRoot, testPruneRouter(store, client))
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range append(append([]string(nil), gone...), pruned...) {
		if _, err := os.Lstat(p); !os.IsNotExist(err) {
			t.Fatalf("%s should be removed: %v", p, err)
		}
	}
	for _, p := range append(append(append(append([]string(nil), live...), recent...), fresh...), filepath.Join(root, "notes.lock")) {
		if _, err := os.Lstat(p); err != nil {
			t.Fatalf("%s must stay: %v", p, err)
		}
	}
	want := append(append([]string{filepath.Join(root, "qm-pruned.json")}, gone...), pruned...)
	if strings.Join(sorted(real.Paths), "\n") != strings.Join(sorted(want), "\n") || real.Pruned != len(want) {
		t.Fatalf("real run paths:\n%v\nwant:\n%v", sorted(real.Paths), sorted(want))
	}
	if strings.Join(sorted(dry.Paths), "\n") != strings.Join(sorted(real.Paths), "\n") || dry.Pruned != real.Pruned {
		t.Fatalf("dry-run paths differ from real run:\n%v\n%v", sorted(dry.Paths), sorted(real.Paths))
	}
	if again, err := pruneManifestsWithLegacyRoot(t.Context(), store, client, 7, false, legacyRoot, testPruneRouter(store, client)); err != nil || again.Pruned != 0 {
		t.Fatalf("second run = %#v, %v", again, err)
	}
}
