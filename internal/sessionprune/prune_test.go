//go:build linux || darwin

package sessionprune

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

const longAgo = 400 * 24 * time.Hour

func runPrune(t *testing.T, dryRun bool, setup func(root string)) (Result, string) {
	t.Helper()
	root := t.TempDir()
	t.Setenv(state.StateRootEnv, t.TempDir())
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	setup(root)
	res, err := Run(context.Background(), store, newRouter(store, &listRunner{}), Options{Days: 7, DryRun: dryRun})
	if err != nil {
		t.Fatalf("Run: %v", err)
	}
	return res, root
}

// touchState writes a state file for id, last modified age ago.
func touchState(t *testing.T, root, id, name string, age time.Duration) {
	t.Helper()
	path := filepath.Join(root, id, name)
	if err := os.WriteFile(path, []byte("{}\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	past := time.Now().Add(-age)
	if err := os.Chtimes(path, past, past); err != nil {
		t.Fatal(err)
	}
}

func TestPruneAgesBySessionStateFiles(t *testing.T) {
	for _, dryRun := range []bool{false, true} {
		tests := []struct {
			name   string
			files  map[string]time.Duration // state file -> age
			pruned bool
		}{
			{"manifest old, no state files", nil, true},
			{"recent state.json keeps it", map[string]time.Duration{"state.json": time.Hour}, false},
			{"recent state.jsonl keeps it", map[string]time.Duration{"state.jsonl": time.Hour}, false},
			{"old state files prune it", map[string]time.Duration{"state.json": longAgo, "state.jsonl": longAgo}, true},
			{"one recent of two keeps it", map[string]time.Duration{"state.json": longAgo, "state.jsonl": time.Hour}, false},
		}
		for _, tt := range tests {
			name := tt.name
			if dryRun {
				name += " (dry run)"
			}
			t.Run(name, func(t *testing.T) {
				res, root := runPrune(t, dryRun, func(root string) {
					writeOldManifest(t, root, "qm-s1", longAgo)
					for file, age := range tt.files {
						touchState(t, root, "qm-s1", file, age)
					}
				})
				removed := !exists(root, "qm-s1")
				switch {
				case dryRun && removed:
					t.Fatal("a dry run removed the session")
				case dryRun && (res.Pruned > 0) != tt.pruned:
					t.Fatalf("dry run would prune %d paths, want pruned=%v", res.Pruned, tt.pruned)
				case !dryRun && removed != tt.pruned:
					t.Fatalf("removed = %v, want %v", removed, tt.pruned)
				case !tt.pruned && res.Pruned != 0:
					t.Fatalf("a kept session reported %d pruned paths: %v", res.Pruned, res.Paths)
				}
				if tt.pruned && !dryRun {
					for _, p := range []string{filepath.Join(root, "qm-s1"), state.NewRuntimeDir(root, "qm-s1")} {
						if _, err := os.Lstat(p); err == nil {
							t.Fatalf("%s was not removed", p)
						}
					}
				}
			})
		}
	}
}

func TestPruneDryRunListsWhatARealRunRemoves(t *testing.T) {
	setup := func(root string) {
		writeOldManifest(t, root, "qm-gone", longAgo)
		writeOldManifest(t, root, "qm-kept", longAgo)
		touchState(t, root, "qm-kept", "state.json", time.Minute)
	}
	dry, _ := runPrune(t, true, setup)
	real, _ := runPrune(t, false, setup)
	if len(dry.Paths) == 0 || len(dry.Paths) != len(real.Paths) || dry.Pruned != real.Pruned {
		t.Fatalf("dry run %v (%d), real run %v (%d)", dry.Paths, dry.Pruned, real.Paths, real.Pruned)
	}
}

func TestPruneKeepsMasterWithRecentOwnState(t *testing.T) {
	_, root := runPrune(t, false, func(root string) {
		writeOldManifest(t, root, "qm-master", longAgo)
		writeOldManifest(t, root, "qm-worker", longAgo)
		raw, err := json.Marshal(map[string]any{
			"session_id": "qm-master", "cwd": "/tmp", "runtime_dir": state.NewRuntimeDir(root, "qm-master"),
			"agent_session_type": "master", "workers": []string{"qm-worker"},
		})
		if err != nil {
			t.Fatal(err)
		}
		path := filepath.Join(root, "qm-master.json")
		if err := os.WriteFile(path, raw, 0o644); err != nil {
			t.Fatal(err)
		}
		past := time.Now().Add(-longAgo)
		if err := os.Chtimes(path, past, past); err != nil {
			t.Fatal(err)
		}
		touchState(t, root, "qm-master", "state.json", time.Hour)
	})
	if exists(root, "qm-worker") {
		t.Fatal("the old worker was not pruned")
	}
	if !exists(root, "qm-master") {
		t.Fatal("the master with a recent state.json was pruned")
	}
}

func TestPruneCorruptManifestStillPrunesByAge(t *testing.T) {
	_, root := runPrune(t, false, func(root string) {
		writeOldManifest(t, root, "qm-bad", longAgo)
		path := filepath.Join(root, "qm-bad.json")
		if err := os.WriteFile(path, []byte("{not json"), 0o644); err != nil {
			t.Fatal(err)
		}
		past := time.Now().Add(-longAgo)
		if err := os.Chtimes(path, past, past); err != nil {
			t.Fatal(err)
		}
	})
	if exists(root, "qm-bad") {
		t.Fatal("the corrupt old manifest was not pruned")
	}
}
