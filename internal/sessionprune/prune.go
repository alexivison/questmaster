//go:build linux || darwin

// Package sessionprune removes stale session manifests and the state and runtime
// directories they leave behind. "qm session prune" and the daemon's session-prune job
// share it.
package sessionprune

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/daemon"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

// Result is what a prune run removed, or in a dry run would remove.
type Result struct {
	Days           int      `json:"days"`
	DryRun         bool     `json:"dry_run"`
	Pruned         int      `json:"pruned"`
	DroppedWatches int      `json:"dropped_watches"`
	Paths          []string `json:"paths,omitempty"`
}

// Options sets one run.
type Options struct {
	// Days is the age in days before a manifest or directory is pruned.
	Days   int
	DryRun bool
	// LegacyRoot is the parent of old-layout runtime directories (/tmp for the
	// real state root); empty skips them. It is never scanned: only the
	// <LegacyRoot>/<id> of a manifest pruned in this run, one that records no
	// runtime_dir, is removed. Tests leave it empty or point it at a temporary
	// directory so they never remove real /tmp paths.
	LegacyRoot string
	// LegacyShims also prunes app-authored legacy shim directories that no live
	// manifest uses.
	LegacyShims bool
}

// Run prunes the state root of store. It needs a complete tmux inventory from
// router before it mutates anything, and never touches a live session.
func Run(ctx context.Context, store *state.Store, router *tmuxroute.Router, opts Options) (Result, error) {
	maxDays, dryRun, legacyRoot := opts.Days, opts.DryRun, opts.LegacyRoot
	result := Result{Days: maxDays, DryRun: dryRun}
	if router == nil {
		return result, fmt.Errorf("tmux router is required for prune")
	}
	// Prune needs a fresh, complete view before its first mutation.
	router.Invalidate()
	liveSet, err := router.LiveIDs(ctx)
	if err != nil {
		return result, fmt.Errorf("list tmux sessions: %w", err)
	}

	// Walk files directly (not DiscoverSessions) so corrupt manifests are eligible.
	root := store.Root()
	entries, err := os.ReadDir(root)
	if err != nil {
		if os.IsNotExist(err) {
			return result, nil
		}
		return result, fmt.Errorf("read state dir: %w", err)
	}
	cutoff := time.Now().Add(-time.Duration(maxDays) * 24 * time.Hour)
	// Lock files in the root now. A run reports only these: removing a worker
	// takes its master's lock, which creates the file for a moment.
	lockedAtStart := map[string]bool{}
	for _, e := range entries {
		if _, ok := lockFileSessionID(e.Name()); ok && !e.IsDir() {
			lockedAtStart[filepath.Join(root, e.Name())] = true
		}
	}
	wouldDelete := map[string]bool{} // manifests pruned (or, in a dry run, to be pruned) in this run
	seen := map[string]bool{}        // paths already reported, so a dry run lists each once

	pruneSession := func(m state.Manifest, readErr error, sessionID string) bool {
		path := filepath.Join(root, sessionID+".json")
		if !dryRun {
			// Deregister from parent before deleting manifest.
			if readErr == nil {
				if parent := m.ExtraString("parent_session"); parent != "" {
					_ = store.RemoveWorkerKeepingModTime(parent, sessionID)
				}
			}
			if err := os.Remove(path); err != nil {
				return false
			}
		}
		wouldDelete[sessionID] = true
		result.Paths = append(result.Paths, path)
		result.Pruned++
		// The session's state and runtime directories go with its manifest.
		if info, err := os.Lstat(filepath.Join(root, sessionID)); err == nil && info.IsDir() {
			pruneStateDir(&result, filepath.Join(root, sessionID), dryRun)
		}
		pruneRecordedRuntimeDir(&result, seen, m, readErr, sessionID, legacyRoot, dryRun)
		pruneLocks(ctx, &result, store, lockedAtStart, sessionID, time.Time{}, dryRun)
		return true
	}

	type masterCandidate struct {
		id string
		m  state.Manifest
	}
	var masters []masterCandidate
	for _, e := range entries {
		name := e.Name()
		if e.IsDir() || !strings.HasSuffix(name, ".json") || strings.HasSuffix(name, ".lock") {
			continue
		}
		sessionID := strings.TrimSuffix(name, ".json")
		if !state.IsValidSessionID(sessionID) || liveSet[sessionID] {
			continue
		}
		info, err := e.Info()
		if err != nil || lastActivity(root, sessionID, info.ModTime()).After(cutoff) {
			continue
		}

		// A corrupt manifest can be removed once the server view is complete.
		m, readErr := store.Read(sessionID)
		if readErr == nil && m.AgentSessionType() == "master" && len(m.Workers) > 0 {
			masters = append(masters, masterCandidate{sessionID, m})
			continue
		}
		pruneSession(m, readErr, sessionID)
	}
	// An old master goes once none of its listed workers is left: each was
	// pruned in this run, or has no manifest and is not live. A worker that is
	// live or has a manifest (any age) keeps its master.
	for _, c := range masters {
		kept := false
		for _, w := range c.m.Workers {
			if wouldDelete[w] {
				continue
			}
			if _, err := os.Lstat(filepath.Join(root, w+".json")); liveSet[w] || !os.IsNotExist(err) {
				kept = true
				break
			}
		}
		if !kept {
			pruneSession(c.m, nil, c.id)
		}
	}
	// Directories with no manifest are pruned by age.
	for _, e := range entries {
		name := e.Name()
		if !e.IsDir() || !state.IsValidSessionID(name) || liveSet[name] || wouldDelete[name] {
			continue
		}
		if _, err := os.Lstat(filepath.Join(root, name+".json")); !os.IsNotExist(err) {
			continue
		}
		info, err := e.Info()
		if err != nil || info.ModTime().After(cutoff) {
			continue
		}
		pruneStateDir(&result, filepath.Join(root, name), dryRun)
	}
	// Lock files of sessions with no manifest, such as those deleted long ago.
	// A manifest pruned in this run already took its locks. A lock file younger
	// than the cutoff stays, like a directory: a session being created can have
	// one before its manifest.
	orphans := map[string]bool{}
	for _, e := range entries {
		if id, ok := lockFileSessionID(e.Name()); ok && !e.IsDir() && !liveSet[id] && !wouldDelete[id] && !orphans[id] {
			if _, err := os.Lstat(filepath.Join(root, id+".json")); os.IsNotExist(err) {
				orphans[id] = true
				pruneLocks(ctx, &result, store, lockedAtStart, id, cutoff, dryRun)
			}
		}
	}
	// Runtime directories with no manifest are pruned only under the state
	// root's own runtime directory. The legacy root (/tmp) is never scanned:
	// any qm-* name passes IsValidSessionID there, including the daemon's own
	// socket directory and other tools' scratch directories. A legacy runtime
	// directory goes only with the manifest that records it
	// (pruneRecordedRuntimeDir).
	if runtimeRoot := filepath.Join(root, "runtime"); isDir(runtimeRoot) {
		dirs, err := os.ReadDir(runtimeRoot)
		if err != nil {
			return result, fmt.Errorf("read runtime dir %s: %w", runtimeRoot, err)
		}
		for _, dir := range dirs {
			id := dir.Name()
			if !dir.IsDir() || !state.IsValidSessionID(id) || liveSet[id] {
				continue
			}
			if !wouldDelete[id] {
				if _, err := os.Lstat(filepath.Join(root, id+".json")); !os.IsNotExist(err) {
					continue
				}
				// With no manifest, a runtime directory goes by age, like a
				// state directory: a session being created can have one
				// before its manifest.
				if info, err := dir.Info(); err != nil || info.ModTime().After(cutoff) {
					continue
				}
			}
			pruneRuntimePath(&result, seen, filepath.Join(runtimeRoot, id), dryRun)
		}
	}
	result.DroppedWatches, err = state.DropPullRequestWatches(root, func(id string) bool {
		if liveSet[id] {
			return false
		}
		if wouldDelete[id] {
			return true
		}
		_, err := store.Read(id)
		return err != nil
	}, dryRun)
	if err != nil {
		return result, err
	}
	if opts.LegacyShims {
		home, err := os.UserHomeDir()
		if err != nil {
			return result, err
		}
		var agentPaths []string
		for sessionID := range liveSet {
			manifest, err := store.Read(sessionID)
			if os.IsNotExist(err) {
				continue
			}
			if err != nil {
				return result, nil
			} // Keep shims when a live session cannot be inspected.
			agentPaths = append(agentPaths, manifest.AgentPath)
		}
		paths, err := daemon.PruneLegacyShims(home, agentPaths, dryRun)
		if err != nil {
			return result, err
		}
		result.Paths = append(result.Paths, paths...)
		result.Pruned += len(paths)
	}
	return result, nil
}

// lastActivity is a session's newest sign of life: the latest of its manifest's
// mtime and the mtimes of its hook-written state.json and state.jsonl. A
// session that stopped without the close handler (a reboot, a tmux server
// crash) leaves a manifest nothing has rewritten since it was created, while
// its hooks kept writing state until the end. A missing file adds nothing.
func lastActivity(root, sessionID string, manifestModTime time.Time) time.Time {
	latest := manifestModTime
	for _, path := range []string{state.SessionStatePath(root, sessionID), state.SessionStateLogPath(root, sessionID)} {
		if info, err := os.Stat(path); err == nil && info.ModTime().After(latest) {
			latest = info.ModTime()
		}
	}
	return latest
}

// lockFileSessionID returns the session a state root lock file name belongs
// to: <id>.json.lock, <id>.lifecycle.lock, <id>.delivery.lock or <id>.handoff.lock.
func lockFileSessionID(name string) (string, bool) {
	for _, suffix := range []string{".json.lock", ".lifecycle.lock", ".delivery.lock", ".handoff.lock"} {
		if id, ok := strings.CutSuffix(name, suffix); ok && state.IsValidSessionID(id) {
			return id, true
		}
	}
	return "", false
}

// lockRemovalTimeout bounds the wait on one lock file; a held one stays.
const lockRemovalTimeout = 2 * time.Second

// pruneLocks removes a session's lock files, or in a dry run lists those it
// would, as paths in the root at the start of the run (lockedAtStart). The caller
// has checked that the session is not live and has no manifest (or is pruning
// it in this run). A lock modified after notAfter stays; the zero time sets no limit.
func pruneLocks(ctx context.Context, result *Result, store *state.Store, lockedAtStart map[string]bool, sessionID string, notAfter time.Time, dryRun bool) {
	var paths []string
	if dryRun {
		paths = store.ExistingSessionLocks(sessionID, notAfter)
	} else {
		lockCtx, cancel := context.WithTimeout(ctx, lockRemovalTimeout)
		defer cancel()
		paths, _ = store.RemoveSessionLocks(lockCtx, sessionID, notAfter)
	}
	for _, path := range paths {
		if lockedAtStart[path] {
			result.Paths = append(result.Paths, path)
			result.Pruned++
		}
	}
}

func pruneStateDir(result *Result, path string, dryRun bool) {
	if !dryRun {
		if err := os.RemoveAll(path); err != nil {
			return
		}
	}
	result.Paths = append(result.Paths, path)
	result.Pruned++
}

func pruneRecordedRuntimeDir(result *Result, seen map[string]bool, m state.Manifest, readErr error, sessionID, legacyRoot string, dryRun bool) {
	if readErr != nil || m.SessionID != sessionID {
		return
	}
	dir, err := m.RuntimeDirOrLegacy()
	if err != nil {
		return
	}
	if m.RuntimeDir == "" {
		if legacyRoot == "" {
			return
		}
		dir = filepath.Join(legacyRoot, sessionID)
	}
	pruneRuntimePath(result, seen, dir, dryRun)
}

func pruneRuntimePath(result *Result, seen map[string]bool, path string, dryRun bool) {
	if seen[path] {
		return
	}
	removed, err := state.PruneRuntimeDir(path, dryRun)
	if err == nil && removed {
		seen[path] = true
		result.Paths = append(result.Paths, path)
		result.Pruned++
	}
}

// isDir reports whether path is a directory, without following a final symlink.
func isDir(path string) bool {
	info, err := os.Lstat(path)
	return err == nil && info.IsDir()
}
