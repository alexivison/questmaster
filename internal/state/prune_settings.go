//go:build linux || darwin

package state

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
)

// PruneSettingsFile is the basename of the automatic prune settings under the
// state root: {"enabled": bool, "days": int}.
const PruneSettingsFile = "prune-settings.json"

// DefaultPruneDays is the age after which the daemon's session-prune job removes
// a stopped session when no file says otherwise.
const DefaultPruneDays = 30

const pruneSettingsLimit = 1 << 16

// PruneSettings says whether the daemon prunes by itself and how old a session
// must be first.
type PruneSettings struct {
	Enabled bool `json:"enabled"`
	Days    int  `json:"days"`
}

// pruneSettingsFile keeps a missing key (which means the default) apart from an
// explicit value.
type pruneSettingsFile struct {
	Enabled *bool `json:"enabled"`
	Days    *int  `json:"days"`
}

// DefaultPruneSettings is automatic prune on at DefaultPruneDays.
func DefaultPruneSettings() PruneSettings {
	return PruneSettings{Enabled: true, Days: DefaultPruneDays}
}

// ReadPruneSettings returns the settings the daemon job uses. A missing file or
// key means enabled and DefaultPruneDays. A file that cannot be read, is over
// the size cap, is not valid JSON or sets days below 1 is an error that names
// the file, and the returned settings are then the defaults.
func ReadPruneSettings(root string) (PruneSettings, error) {
	settings := DefaultPruneSettings()
	path := filepath.Join(root, PruneSettingsFile)
	f, err := os.Open(path)
	if err != nil {
		if os.IsNotExist(err) {
			return settings, nil
		}
		return settings, fmt.Errorf("read prune settings: %w", err)
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, pruneSettingsLimit+1))
	if err != nil {
		return settings, fmt.Errorf("read prune settings: %w", err)
	}
	if len(data) > pruneSettingsLimit {
		return settings, fmt.Errorf("%s: larger than %d bytes", path, pruneSettingsLimit)
	}
	var file pruneSettingsFile
	if err := json.Unmarshal(data, &file); err != nil {
		return settings, fmt.Errorf("%s: %w", path, err)
	}
	if file.Days != nil && *file.Days < 1 {
		return settings, fmt.Errorf("%s: days must be at least 1", path)
	}
	if file.Enabled != nil {
		settings.Enabled = *file.Enabled
	}
	if file.Days != nil {
		settings.Days = *file.Days
	}
	return settings, nil
}

// UpdatePruneSettings reads the settings, applies change and writes the result.
// days must be at least 1. A file that cannot be read stops the update, so a
// damaged file is never overwritten with defaults.
func UpdatePruneSettings(root string, change func(*PruneSettings)) (PruneSettings, error) {
	settings, err := ReadPruneSettings(root)
	if err != nil {
		return settings, err
	}
	change(&settings)
	if settings.Days < 1 {
		return settings, fmt.Errorf("days must be at least 1")
	}
	if err := EnsurePrivateStateRoot(root); err != nil {
		return settings, fmt.Errorf("create state root: %w", err)
	}
	data, err := json.MarshalIndent(settings, "", "  ")
	if err != nil {
		return settings, fmt.Errorf("marshal prune settings: %w", err)
	}
	if err := writeFileAtomically(filepath.Join(root, PruneSettingsFile), append(data, '\n')); err != nil {
		return settings, err
	}
	return settings, nil
}
