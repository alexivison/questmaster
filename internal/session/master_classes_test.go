//go:build linux || darwin

package session

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

type classViewRunner func(context.Context, ...string) (string, error)

func (f classViewRunner) Run(ctx context.Context, args ...string) (string, error) {
	return f(ctx, args...)
}

func createClassMaster(t *testing.T, store *state.Store, id, class string) {
	t.Helper()
	manifest := state.Manifest{TmuxServer: "questmaster",
		SessionID: id,
		Agents:    []state.AgentManifest{{Name: "codex", Role: "agent"}},
	}
	if class != "" {
		manifest.Display = &state.DisplayMetadata{Class: class}
	}
	if err := store.Create(manifest); err != nil {
		t.Fatalf("create master %s: %v", id, err)
	}
}

func TestActiveMasterClassesSeesBothServers(t *testing.T) {
	store := state.OpenStore(t.TempDir())
	createClassMaster(t, store, "qm-one", "paladin")
	if err := store.Update("qm-one", func(m *state.Manifest) { m.TmuxServer = "dev_previous" }); err != nil {
		t.Fatal(err)
	}
	createClassMaster(t, store, "qm-two", "wizard")
	previous := tmux.NewClient(classViewRunner(func(context.Context, ...string) (string, error) { return "qm-one", nil }))
	named := tmux.NewClient(classViewRunner(func(context.Context, ...string) (string, error) { return "qm-two", nil }))
	router := tmuxroute.New(store, map[string]*tmux.Client{"dev_previous": previous, "questmaster": named}, func() string { return "questmaster" }, nil)
	classes := (&Service{Store: store, Router: router}).activeMasterClasses(t.Context())
	slices.Sort(classes)
	if !slices.Equal(classes, []string{"paladin", "wizard"}) {
		t.Fatalf("classes = %v", classes)
	}
}

func TestActiveMasterClassesBalancesFromAvailableServer(t *testing.T) {
	store := state.OpenStore(t.TempDir())
	createClassMaster(t, store, "qm-visible", "wizard")
	visible := tmux.NewClient(classViewRunner(func(context.Context, ...string) (string, error) { return "qm-visible", nil }))
	unavailable := tmux.NewClient(classViewRunner(func(context.Context, ...string) (string, error) { return "", fmt.Errorf("server unavailable") }))
	router := tmuxroute.New(store, map[string]*tmux.Client{"dev_previous": unavailable, "questmaster": visible}, func() string { return "questmaster" }, nil)
	classes := (&Service{Store: store, Router: router}).activeMasterClasses(t.Context())
	if !slices.Equal(classes, []string{"wizard"}) {
		t.Fatalf("classes = %v", classes)
	}
}

func TestContinueAssignsMissingMasterClass(t *testing.T) {
	t.Parallel()

	for _, tt := range []struct {
		name string
		live bool
	}{
		{name: "stopped"},
		{name: "running", live: true},
	} {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			svc, runner := setupService(t)
			sessionID := "qm-classless"
			if err := svc.Store.Create(state.Manifest{TmuxServer: "questmaster",
				SessionID:   sessionID,
				Cwd:         t.TempDir(),
				SessionType: "master",
				RuntimeDir:  state.NewRuntimeDir(svc.Store.Root(), sessionID),
				Agents:      []state.AgentManifest{{Name: "claude", Role: "agent", CLI: "/bin/sh", ResumeID: "classless-resume"}},
			}); err != nil {
				t.Fatalf("create manifest: %v", err)
			}
			path := filepath.Join(svc.Store.Root(), sessionID+".json")
			old := time.Date(2020, 1, 2, 3, 4, 5, 0, time.UTC)
			if err := os.Chtimes(path, old, old); err != nil {
				t.Fatal(err)
			}
			runner.sessions[sessionID] = tt.live
			svc.RandClassIndex = func(int) int { return 6 }

			if _, err := svc.Continue(t.Context(), sessionID); err != nil {
				t.Fatalf("Continue: %v", err)
			}
			got, err := svc.Store.Read(sessionID)
			if err != nil {
				t.Fatal(err)
			}
			if got.DisplayClass() != "bard" {
				t.Fatalf("DisplayClass() = %q, want bard", got.DisplayClass())
			}
			info, err := os.Stat(path)
			if err != nil {
				t.Fatal(err)
			}
			// A reattach writes nothing else, so the manifest keeps its age.
			if tt.live && !info.ModTime().Equal(old) {
				t.Fatalf("manifest mtime = %v, want preserved %v", info.ModTime(), old)
			}
			if launched := findLaunchArgContaining(runner, "Your session class is the Bard.") != ""; launched == tt.live {
				t.Fatalf("launched with the class voice = %v, live = %v", launched, tt.live)
			}
		})
	}
}
