//go:build linux || darwin

package state

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
)

// MemorySettingsFile holds the memory switches: one for the feature and one for
// each project. It sits in the memory directory beside the per-project folders:
//
//	memory/settings.json  {"enabled": bool, "projects": {"<project ID>": {"enabled": bool}}}
//
// Memory is on until a switch says otherwise: a missing file, a missing "enabled"
// key or a missing project entry all mean on. A note is added to a launch only
// when the feature switch and the project's switch are both on. Editing a note
// does not depend on the switches.
const MemorySettingsFile = "settings.json"

// MemorySettingsLimit caps the settings file at 1 MiB (1048576 bytes). Each
// project adds one short entry, so a real file stays far below it. The cap bounds
// what one read or write can take in.
const MemorySettingsLimit = 1 << 20

const memorySettingsLockFile = ".lock"

// MemorySettings is the content of settings.json. The switches are pointers so a
// missing key, which means on, stays distinct from an explicit false.
type MemorySettings struct {
	Global   *bool                            `json:"enabled,omitempty"`
	Projects map[string]MemoryProjectSettings `json:"projects,omitempty"`
}

// MemoryProjectSettings is one project's switch.
type MemoryProjectSettings struct {
	Enabled *bool `json:"enabled,omitempty"`
}

// GlobalEnabled reports the feature switch. A missing key means on.
func (s MemorySettings) GlobalEnabled() bool {
	return s.Global == nil || *s.Global
}

// ProjectEnabled reports one project's own switch. A missing entry or key means on.
func (s MemorySettings) ProjectEnabled(projectID string) bool {
	entry, ok := s.Projects[projectID]
	return !ok || entry.Enabled == nil || *entry.Enabled
}

// Active reports whether projectID's note is added at launch: both switches are on.
func (s MemorySettings) Active(projectID string) bool {
	return s.GlobalEnabled() && s.ProjectEnabled(projectID)
}

// MemorySettingsStore reads and changes the memory switches under a state root.
type MemorySettingsStore struct {
	root string
}

// NewMemorySettingsStore returns a store for the state root.
func NewMemorySettingsStore(root string) *MemorySettingsStore {
	return &MemorySettingsStore{root: root}
}

func (s *MemorySettingsStore) path() string {
	return filepath.Join(s.root, ProjectMemoryDir, MemorySettingsFile)
}

// Read returns the switches. A missing file gives the zero value, which is on
// for everything. A file over MemorySettingsLimit, or one that is not valid
// settings JSON, is an error that names the file. Callers that must not fail treat
// the error as on.
func (s *MemorySettingsStore) Read() (MemorySettings, error) {
	path := s.path()
	f, err := os.Open(path)
	if err != nil {
		if os.IsNotExist(err) {
			return MemorySettings{}, nil
		}
		return MemorySettings{}, fmt.Errorf("read memory settings: %w", err)
	}
	defer f.Close()
	// One byte past the limit is enough to recognise an oversized file.
	data, err := io.ReadAll(io.LimitReader(f, MemorySettingsLimit+1))
	if err != nil {
		return MemorySettings{}, fmt.Errorf("read memory settings: %w", err)
	}
	if len(data) > MemorySettingsLimit {
		return MemorySettings{}, fmt.Errorf("%s: larger than %d bytes", path, MemorySettingsLimit)
	}
	var settings MemorySettings
	if err := json.Unmarshal(data, &settings); err != nil {
		return MemorySettings{}, fmt.Errorf("%s: %w", path, err)
	}
	return settings, nil
}

// SetEnabled sets the feature switch for every project.
func (s *MemorySettingsStore) SetEnabled(enabled bool) error {
	return s.update(func(settings *MemorySettings) {
		settings.Global = &enabled
	})
}

// SetProjectEnabled sets one project's own switch.
func (s *MemorySettingsStore) SetProjectEnabled(projectID string, enabled bool) error {
	if projectID == "" {
		return fmt.Errorf("memory settings need a project ID")
	}
	return s.update(func(settings *MemorySettings) {
		if settings.Projects == nil {
			settings.Projects = make(map[string]MemoryProjectSettings)
		}
		settings.Projects[projectID] = MemoryProjectSettings{Enabled: &enabled}
	})
}

// ClearProject removes one project's switch entry, so the project's memory is on
// again by default. A project with no entry is left as it is.
func (s *MemorySettingsStore) ClearProject(projectID string) error {
	if projectID == "" {
		return fmt.Errorf("memory settings need a project ID")
	}
	return s.update(func(settings *MemorySettings) {
		delete(settings.Projects, projectID)
		if len(settings.Projects) == 0 {
			settings.Projects = nil
		}
	})
}

// update applies change under the directory lock. It reads the file as it is at
// that moment, so two writers cannot drop each other's switch, and it replaces the
// file atomically. A file that cannot be read stops the update, so a damaged file
// is never overwritten with defaults.
func (s *MemorySettingsStore) update(change func(*MemorySettings)) error {
	dir := filepath.Join(s.root, ProjectMemoryDir)
	if err := EnsurePrivateStateRoot(dir); err != nil {
		return fmt.Errorf("create memory directory: %w", err)
	}
	return withFileLock(filepath.Join(dir, memorySettingsLockFile), func() error {
		settings, err := s.Read()
		if err != nil {
			return err
		}
		change(&settings)
		data, err := json.MarshalIndent(settings, "", "  ")
		if err != nil {
			return fmt.Errorf("marshal memory settings: %w", err)
		}
		data = append(data, '\n')
		if len(data) > MemorySettingsLimit {
			return fmt.Errorf("memory settings would be larger than %d bytes", MemorySettingsLimit)
		}
		return writeFileAtomically(s.path(), data)
	})
}
