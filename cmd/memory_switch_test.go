package cmd

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

func decodeMemoryJSON(t *testing.T, out string, v any) {
	t.Helper()
	if err := json.Unmarshal([]byte(out), v); err != nil {
		t.Fatalf("decode %q: %v", out, err)
	}
}

func TestMemorySwitchCommandsSwitchTheProjectAndTheFeature(t *testing.T) {
	t.Parallel()

	const note = "Prefer table-driven tests."
	store := setupStore(t)
	folder := t.TempDir()
	id := addMemoryTestFolder(t, store, folder)
	if err := state.NewProjectMemoryStore(store.Root()).Write(id, note); err != nil {
		t.Fatalf("write note: %v", err)
	}
	show := func() memoryShowJSON {
		t.Helper()
		var got memoryShowJSON
		decodeMemoryJSON(t, runCmd(t, store, allPassRunner(), "memory", "show", "--project", folder), &got)
		if got.Note != note {
			t.Fatalf("memory show note = %q, want %q: switches must not hide the note", got.Note, note)
		}
		return got
	}

	if got := show(); !got.Enabled || !got.GlobalEnabled || !got.ProjectEnabled {
		t.Fatalf("memory show with no switch set = %+v, want memory on", got)
	}

	var project memoryProjectSwitchJSON
	decodeMemoryJSON(t, runCmd(t, store, allPassRunner(), "memory", "disable", "--project", folder), &project)
	if project.ProjectID != id || project.ProjectPath != filepath.Clean(folder) || project.Enabled || project.ProjectEnabled || !project.GlobalEnabled {
		t.Fatalf("memory disable --project = %+v, want this project off and the feature on", project)
	}
	if got := show(); got.Enabled || got.ProjectEnabled || !got.GlobalEnabled {
		t.Fatalf("memory show after project disable = %+v", got)
	}

	decodeMemoryJSON(t, runCmd(t, store, allPassRunner(), "memory", "enable", "--project", folder), &project)
	if !project.Enabled || !project.ProjectEnabled {
		t.Fatalf("memory enable --project = %+v, want this project on", project)
	}
	if got := show(); !got.Enabled {
		t.Fatalf("memory show after project enable = %+v", got)
	}

	var global memoryGlobalSwitchJSON
	decodeMemoryJSON(t, runCmd(t, store, allPassRunner(), "memory", "disable", "--global"), &global)
	if global.GlobalEnabled {
		t.Fatalf("memory disable --global = %+v, want the feature off", global)
	}
	if got := show(); got.Enabled || got.GlobalEnabled || !got.ProjectEnabled {
		t.Fatalf("memory show after global disable = %+v, want the project switch still on", got)
	}

	decodeMemoryJSON(t, runCmd(t, store, allPassRunner(), "memory", "enable", "--global"), &global)
	if !global.GlobalEnabled {
		t.Fatalf("memory enable --global = %+v, want the feature on", global)
	}
	if got := show(); !got.Enabled {
		t.Fatalf("memory show after global enable = %+v", got)
	}
}

func TestMemorySwitchCommandsRefuseWhatTheyCannotSet(t *testing.T) {
	t.Parallel()

	t.Run("global with a project", func(t *testing.T) {
		t.Parallel()
		store := setupStore(t)
		folder := t.TempDir()
		addMemoryTestFolder(t, store, folder)
		_, err := runCmdErr(t, store, allPassRunner(), "memory", "disable", "--global", "--project", folder)
		if err == nil || !strings.Contains(err.Error(), "cannot be combined") {
			t.Fatalf("memory disable --global --project error = %v, want a refusal", err)
		}
		if got := readMemoryFeature(t, store); !got.GlobalEnabled() {
			t.Fatal("a refused --global command still turned the feature off")
		}
	})

	t.Run("folder outside any project", func(t *testing.T) {
		t.Parallel()
		store := setupStore(t)
		_, err := runCmdErr(t, store, allPassRunner(), "memory", "disable", "--project", t.TempDir())
		if err == nil || !strings.Contains(err.Error(), "not in a git repo or an added project folder") {
			t.Fatalf("memory disable outside a project error = %v", err)
		}
	})

	t.Run("unreadable settings file", func(t *testing.T) {
		t.Parallel()
		store := setupStore(t)
		folder := t.TempDir()
		addMemoryTestFolder(t, store, folder)
		const damaged = `{"enabled": fal`
		path := filepath.Join(store.Root(), state.ProjectMemoryDir, state.MemorySettingsFile)
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatalf("create memory directory: %v", err)
		}
		if err := os.WriteFile(path, []byte(damaged), 0o600); err != nil {
			t.Fatalf("write damaged settings: %v", err)
		}
		if _, err := runCmdErr(t, store, allPassRunner(), "memory", "show", "--project", folder); err == nil {
			t.Fatal("memory show read a damaged settings file without an error")
		}
		if _, err := runCmdErr(t, store, allPassRunner(), "memory", "disable", "--project", folder); err == nil {
			t.Fatal("memory disable overwrote a damaged settings file")
		}
		if _, err := runCmdErr(t, store, allPassRunner(), "memory", "disable", "--global"); err == nil {
			t.Fatal("memory disable --global overwrote a damaged settings file")
		}
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatalf("read damaged settings: %v", err)
		}
		if string(data) != damaged {
			t.Fatalf("damaged settings file was changed to %q", data)
		}
	})
}

func readMemoryFeature(t *testing.T, store *state.Store) state.MemorySettings {
	t.Helper()
	settings, err := state.NewMemorySettingsStore(store.Root()).Read()
	if err != nil {
		t.Fatalf("read memory settings: %v", err)
	}
	return settings
}
