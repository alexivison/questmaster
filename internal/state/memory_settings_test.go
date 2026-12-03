//go:build linux || darwin

package state

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

const memorySettingsTestProject = "/example/workspace/example-app/.git"

func TestMemorySettingsDefaultToOnWithoutAFile(t *testing.T) {
	t.Parallel()

	settings, err := NewMemorySettingsStore(t.TempDir()).Read()
	if err != nil {
		t.Fatalf("Read: %v", err)
	}
	if !settings.GlobalEnabled() || !settings.ProjectEnabled(memorySettingsTestProject) || !settings.Active(memorySettingsTestProject) {
		t.Fatalf("settings with no file = %+v, want everything on", settings)
	}
}

func TestMemorySettingsMissingKeysMeanOn(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name string
		file string
	}{
		{name: "empty object", file: `{}`},
		{name: "project entry without a key", file: `{"projects": {"` + memorySettingsTestProject + `": {}}}`},
		{name: "other project switched off", file: `{"projects": {"/example/other": {"enabled": false}}}`},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			writeMemorySettingsFile(t, root, tc.file)
			settings, err := NewMemorySettingsStore(root).Read()
			if err != nil {
				t.Fatalf("Read: %v", err)
			}
			if !settings.Active(memorySettingsTestProject) {
				t.Fatalf("settings %s: project note inactive, want on", tc.file)
			}
		})
	}
}

func TestMemorySettingsSwitchesRoundTrip(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	store := NewMemorySettingsStore(root)
	const other = "/example/workspace/other/.git"

	if err := store.SetEnabled(false); err != nil {
		t.Fatalf("SetEnabled(false): %v", err)
	}
	settings := mustReadMemorySettings(t, store)
	if settings.GlobalEnabled() || settings.Active(memorySettingsTestProject) {
		t.Fatalf("after global off: %+v, want the note inactive", settings)
	}
	if !settings.ProjectEnabled(memorySettingsTestProject) {
		t.Fatalf("global off changed the project switch: %+v", settings)
	}

	if err := store.SetEnabled(true); err != nil {
		t.Fatalf("SetEnabled(true): %v", err)
	}
	if err := store.SetProjectEnabled(memorySettingsTestProject, false); err != nil {
		t.Fatalf("SetProjectEnabled(false): %v", err)
	}
	settings = mustReadMemorySettings(t, store)
	if !settings.GlobalEnabled() || settings.ProjectEnabled(memorySettingsTestProject) || settings.Active(memorySettingsTestProject) {
		t.Fatalf("after project off: %+v, want only that project inactive", settings)
	}
	if !settings.ProjectEnabled(other) || !settings.Active(other) {
		t.Fatalf("project off changed another project: %+v", settings)
	}

	if err := store.SetProjectEnabled(memorySettingsTestProject, true); err != nil {
		t.Fatalf("SetProjectEnabled(true): %v", err)
	}
	if settings = mustReadMemorySettings(t, store); !settings.Active(memorySettingsTestProject) {
		t.Fatalf("after project on: %+v, want the note active", settings)
	}
}

func TestMemorySettingsFileHasTheDocumentedShape(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	store := NewMemorySettingsStore(root)
	if err := store.SetEnabled(false); err != nil {
		t.Fatalf("SetEnabled: %v", err)
	}
	if err := store.SetProjectEnabled(memorySettingsTestProject, false); err != nil {
		t.Fatalf("SetProjectEnabled: %v", err)
	}

	path := filepath.Join(root, ProjectMemoryDir, MemorySettingsFile)
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read settings file: %v", err)
	}
	var got struct {
		Enabled  *bool `json:"enabled"`
		Projects map[string]struct {
			Enabled *bool `json:"enabled"`
		} `json:"projects"`
	}
	if err := json.Unmarshal(data, &got); err != nil {
		t.Fatalf("decode settings file: %v", err)
	}
	if got.Enabled == nil || *got.Enabled || got.Projects[memorySettingsTestProject].Enabled == nil || *got.Projects[memorySettingsTestProject].Enabled {
		t.Fatalf("settings file = %s, want enabled false globally and for the project", data)
	}
	if _, err := os.Stat(path + ".tmp"); !os.IsNotExist(err) {
		t.Fatalf("temporary settings file left behind: %v", err)
	}
}

func TestMemorySettingsReadErrorsLeaveTheFileAlone(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name    string
		content string
	}{
		{name: "not JSON", content: `{"enabled": fal`},
		{name: "over the limit", content: strings.Repeat(" ", MemorySettingsLimit+1)},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			writeMemorySettingsFile(t, root, tc.content)
			store := NewMemorySettingsStore(root)
			if _, err := store.Read(); err == nil {
				t.Fatal("Read() succeeded, want an error")
			}
			if err := store.SetProjectEnabled(memorySettingsTestProject, false); err == nil {
				t.Fatal("SetProjectEnabled() succeeded on an unreadable file, want an error")
			}
			data, err := os.ReadFile(filepath.Join(root, ProjectMemoryDir, MemorySettingsFile))
			if err != nil {
				t.Fatalf("read settings file: %v", err)
			}
			if string(data) != tc.content {
				t.Fatal("an unreadable settings file was overwritten")
			}
		})
	}
}

func TestMemorySettingsRefusesAWriteThatWouldBeOverTheLimit(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	store := NewMemorySettingsStore(root)
	huge := strings.Repeat("p", MemorySettingsLimit)
	if err := store.SetProjectEnabled(huge, false); err == nil {
		t.Fatal("SetProjectEnabled() accepted a settings file over the limit")
	}
	if _, err := os.Stat(filepath.Join(root, ProjectMemoryDir, MemorySettingsFile)); !os.IsNotExist(err) {
		t.Fatalf("settings file written despite the refusal: %v", err)
	}
}

func TestMemorySettingsRejectsAnEmptyProjectID(t *testing.T) {
	t.Parallel()

	if err := NewMemorySettingsStore(t.TempDir()).SetProjectEnabled("", false); err == nil {
		t.Fatal("SetProjectEnabled(\"\") succeeded, want an error")
	}
}

func TestMemorySettingsClearProjectForgetsOnlyThatProjectsSwitch(t *testing.T) {
	t.Parallel()

	store := NewMemorySettingsStore(t.TempDir())
	if err := store.SetProjectEnabled("/a/.git", false); err != nil {
		t.Fatalf("disable a: %v", err)
	}
	if err := store.SetProjectEnabled("/b/.git", false); err != nil {
		t.Fatalf("disable b: %v", err)
	}

	if err := store.ClearProject("/a/.git"); err != nil {
		t.Fatalf("clear a: %v", err)
	}

	settings := mustReadMemorySettings(t, store)
	if !settings.ProjectEnabled("/a/.git") {
		t.Fatal("cleared project is still off, want its default (on)")
	}
	if settings.ProjectEnabled("/b/.git") {
		t.Fatal("another project's switch was cleared with it")
	}
	if err := store.ClearProject("/b/.git"); err != nil {
		t.Fatalf("clear b: %v", err)
	}
	if settings := mustReadMemorySettings(t, store); settings.Projects != nil {
		t.Fatalf("projects after clearing the last switch = %#v, want none", settings.Projects)
	}
}

func TestMemorySettingsClearProjectRejectsAnEmptyProjectID(t *testing.T) {
	t.Parallel()

	if err := NewMemorySettingsStore(t.TempDir()).ClearProject(""); err == nil {
		t.Fatal("ClearProject(\"\") succeeded, want an error")
	}
}

func TestMemorySettingsConcurrentWritersKeepEverySwitch(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	store := NewMemorySettingsStore(root)
	const writers = 8
	var wg sync.WaitGroup
	errs := make(chan error, writers)
	for i := range writers {
		wg.Add(1)
		go func() {
			defer wg.Done()
			errs <- store.SetProjectEnabled("/example/project-"+string(rune('a'+i)), false)
		}()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		if err != nil {
			t.Fatalf("SetProjectEnabled: %v", err)
		}
	}
	settings := mustReadMemorySettings(t, store)
	for i := range writers {
		id := "/example/project-" + string(rune('a'+i))
		if settings.ProjectEnabled(id) {
			t.Fatalf("switch for %s was lost: %+v", id, settings)
		}
	}
}

func mustReadMemorySettings(t *testing.T, store *MemorySettingsStore) MemorySettings {
	t.Helper()
	settings, err := store.Read()
	if err != nil {
		t.Fatalf("Read: %v", err)
	}
	return settings
}

func writeMemorySettingsFile(t *testing.T, root, content string) {
	t.Helper()
	dir := filepath.Join(root, ProjectMemoryDir)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatalf("create memory directory: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, MemorySettingsFile), []byte(content), 0o600); err != nil {
		t.Fatalf("write settings file: %v", err)
	}
}
