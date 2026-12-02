package session

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

func TestMemorySwitchesDecideWhetherMemoryLaunches(t *testing.T) {
	t.Parallel()

	const note = "Prefer table-driven tests."
	tests := []struct {
		name       string
		apply      func(t *testing.T, root, projectID string)
		wantMemory bool
	}{
		{name: "no settings file", wantMemory: true},
		{name: "feature switch off", apply: func(t *testing.T, root, _ string) {
			if err := state.NewMemorySettingsStore(root).SetEnabled(false); err != nil {
				t.Fatalf("SetEnabled(false): %v", err)
			}
		}},
		{name: "project switch off", apply: func(t *testing.T, root, projectID string) {
			if err := state.NewMemorySettingsStore(root).SetProjectEnabled(projectID, false); err != nil {
				t.Fatalf("SetProjectEnabled(false): %v", err)
			}
		}},
		{name: "both switches on", wantMemory: true, apply: func(t *testing.T, root, projectID string) {
			store := state.NewMemorySettingsStore(root)
			if err := store.SetEnabled(true); err != nil {
				t.Fatalf("SetEnabled(true): %v", err)
			}
			if err := store.SetProjectEnabled(projectID, true); err != nil {
				t.Fatalf("SetProjectEnabled(true): %v", err)
			}
		}},
		{name: "another project switched off", wantMemory: true, apply: func(t *testing.T, root, _ string) {
			if err := state.NewMemorySettingsStore(root).SetProjectEnabled("/example/other/.git", false); err != nil {
				t.Fatalf("SetProjectEnabled(other): %v", err)
			}
		}},
		{name: "unreadable settings file", wantMemory: true, apply: func(t *testing.T, root, _ string) {
			dir := filepath.Join(root, state.ProjectMemoryDir)
			if err := os.MkdirAll(dir, 0o700); err != nil {
				t.Fatalf("create memory directory: %v", err)
			}
			if err := os.WriteFile(filepath.Join(dir, state.MemorySettingsFile), []byte(`{"enabled": fal`), 0o600); err != nil {
				t.Fatalf("write settings file: %v", err)
			}
		}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			svc, runner := setupService(t)
			cwd := t.TempDir()
			projectID := addMemoryFolderProject(t, svc.Store.Root(), cwd, note)
			if tt.apply != nil {
				tt.apply(t, svc.Store.Root(), projectID)
			}
			got := svc.projectMemoryFor(cwd)
			if got.On != tt.wantMemory || (got.Note != "") != tt.wantMemory {
				t.Fatalf("projectMemoryFor() = %+v, want memory on = %t with its note", got, tt.wantMemory)
			}
			if _, err := svc.Start(t.Context(), StartOpts{Cwd: cwd}); err != nil {
				t.Fatalf("Start(): %v", err)
			}
			launch := findLaunchArgContaining(runner, "exec '/bin/sh'")
			if got := strings.Contains(launch, projectMemoryBlockOpen); got != tt.wantMemory {
				t.Fatalf("master launch carries the project memory block = %t, want %t: %q", got, tt.wantMemory, launch)
			}
			if got := strings.Contains(launch, projectMemoryGuideLead); got != tt.wantMemory {
				t.Fatalf("master launch carries the memory guide = %t, want %t: %q", got, tt.wantMemory, launch)
			}
		})
	}
}
