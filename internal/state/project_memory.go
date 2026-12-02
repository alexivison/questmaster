//go:build linux || darwin

package state

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"unicode/utf8"
)

// Project memory is the user's local note about one project. It stays on this
// machine, is not part of the repository, and joins the system prompt of new
// launches and restarts while its memory switches are on. The user, or an agent
// acting for the user, replaces it through the memory command. Each project has
// one directory under <state root>/memory, named by ProjectStorageKey, so every
// worktree of a repo shares one note:
//
//	memory/settings.json               the memory switches (see MemorySettingsStore)
//	memory/<project key>/note.md       the note
//	memory/<project key>/project.json  the project ID, so the directory maps back
//	memory/<project key>/.lock         the flock held while the directory changes
//
// Later memory files (a digest, pending evidence) join the same directory and
// leave the note where it is.

const (
	// ProjectMemoryDir is the directory under the state root that holds the memory switches and one folder per project.
	ProjectMemoryDir = "memory"
	// ProjectMemoryNoteFile is the note's file name inside a project's directory.
	ProjectMemoryNoteFile = "note.md"
	// ProjectMemoryMetaFile records which project ID a directory belongs to.
	ProjectMemoryMetaFile = "project.json"
	// ProjectMemoryNoteLimit caps a note at 8 KiB (8192 bytes). Writes over the cap
	// are rejected, and a note that was grown past it by hand is skipped at launch.
	ProjectMemoryNoteLimit = 8 << 10

	projectMemoryLockFile = ".lock"
)

var (
	// ErrProjectMemoryTooLarge marks a note over ProjectMemoryNoteLimit.
	ErrProjectMemoryTooLarge = errors.New("project memory note is too large")
	// ErrProjectMemoryInvalid marks a note that is not UTF-8 text, or holds a
	// control character other than tab, line feed or carriage return.
	ErrProjectMemoryInvalid = errors.New("project memory note is not plain text")
)

// projectMemoryMeta is the metadata file in a project's memory directory.
type projectMemoryMeta struct {
	ProjectID string `json:"project_id"`
}

// ValidateProjectMemoryNote reports whether note can be stored and injected: it
// fits ProjectMemoryNoteLimit, is UTF-8, and holds no control characters except
// tab, line feed and carriage return. Codex passes the launch prompt as a TOML
// string, and the Go quoting it applies to other control characters is not valid
// TOML, so such a note would stop the launch.
func ValidateProjectMemoryNote(note string) error {
	if len(note) > ProjectMemoryNoteLimit {
		return projectMemoryTooLarge(len(note))
	}
	if !utf8.ValidString(note) {
		return fmt.Errorf("%w: the note must be UTF-8 text", ErrProjectMemoryInvalid)
	}
	for _, r := range note {
		if r == '\t' || r == '\n' || r == '\r' {
			continue
		}
		if r < 0x20 || r == 0x7f {
			return fmt.Errorf("%w: control character U+%04X is not allowed; use tabs and line breaks only", ErrProjectMemoryInvalid, r)
		}
	}
	return nil
}

func projectMemoryTooLarge(size int) error {
	return fmt.Errorf("%w: %d bytes; the limit is %d bytes (8 KiB)", ErrProjectMemoryTooLarge, size, ProjectMemoryNoteLimit)
}

// ProjectMemoryStore reads and replaces project notes under a state root.
type ProjectMemoryStore struct {
	root string
}

// NewProjectMemoryStore returns a store for the state root.
func NewProjectMemoryStore(root string) *ProjectMemoryStore {
	return &ProjectMemoryStore{root: root}
}

// Dir returns the directory that holds projectID's note and metadata.
func (s *ProjectMemoryStore) Dir(projectID string) string {
	return filepath.Join(s.root, ProjectMemoryDir, ProjectStorageKey(projectID))
}

// Read returns projectID's note, or "" when it has none. A note file that is
// larger than the limit or is not plain text is an error that names the file.
func (s *ProjectMemoryStore) Read(projectID string) (string, error) {
	if projectID == "" {
		return "", nil
	}
	path := filepath.Join(s.Dir(projectID), ProjectMemoryNoteFile)
	f, err := os.Open(path)
	if err != nil {
		if os.IsNotExist(err) {
			return "", nil
		}
		return "", fmt.Errorf("read project memory: %w", err)
	}
	defer f.Close()
	// One byte past the limit is enough to recognise an oversized file without
	// reading all of it.
	data, err := io.ReadAll(io.LimitReader(f, ProjectMemoryNoteLimit+1))
	if err != nil {
		return "", fmt.Errorf("read project memory: %w", err)
	}
	if len(data) > ProjectMemoryNoteLimit {
		return "", fmt.Errorf("%s: %w: larger than %d bytes", path, ErrProjectMemoryTooLarge, ProjectMemoryNoteLimit)
	}
	note := string(data)
	if err := ValidateProjectMemoryNote(note); err != nil {
		return "", fmt.Errorf("%s: %w", path, err)
	}
	return note, nil
}

// Write replaces projectID's note. A note that is blank after trimming clears it:
// the note file is removed and the directory stays. A note that fails
// ValidateProjectMemoryNote is rejected before anything on disk changes.
func (s *ProjectMemoryStore) Write(projectID, note string) error {
	if projectID == "" {
		return fmt.Errorf("project memory needs a project ID")
	}
	if len(note) > ProjectMemoryNoteLimit {
		return projectMemoryTooLarge(len(note))
	}
	if strings.TrimSpace(note) == "" {
		return s.clear(projectID)
	}
	if err := ValidateProjectMemoryNote(note); err != nil {
		return err
	}
	dir := s.Dir(projectID)
	if err := EnsurePrivateStateRoot(filepath.Join(s.root, ProjectMemoryDir)); err != nil {
		return fmt.Errorf("create project memory directory: %w", err)
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create project memory directory: %w", err)
	}
	return withFileLock(filepath.Join(dir, projectMemoryLockFile), func() error {
		meta, err := json.MarshalIndent(projectMemoryMeta{ProjectID: projectID}, "", "  ")
		if err != nil {
			return fmt.Errorf("marshal project memory metadata: %w", err)
		}
		if err := writeFileAtomically(filepath.Join(dir, ProjectMemoryMetaFile), append(meta, '\n')); err != nil {
			return err
		}
		return writeFileAtomically(filepath.Join(dir, ProjectMemoryNoteFile), []byte(note))
	})
}

// clear removes projectID's note file under the directory lock. A project with no
// directory has no note, so nothing is created for it.
func (s *ProjectMemoryStore) clear(projectID string) error {
	dir := s.Dir(projectID)
	if _, err := os.Stat(dir); err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return fmt.Errorf("clear project memory: %w", err)
	}
	return withFileLock(filepath.Join(dir, projectMemoryLockFile), func() error {
		if err := os.Remove(filepath.Join(dir, ProjectMemoryNoteFile)); err != nil && !os.IsNotExist(err) {
			return fmt.Errorf("clear project memory: %w", err)
		}
		return nil
	})
}

// writeFileAtomically replaces path with data through a sibling temporary file, as
// the other stores do. Callers hold the directory lock.
func writeFileAtomically(path string, data []byte) error {
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return fmt.Errorf("write temp %s: %w", filepath.Base(path), err)
	}
	if err := os.Rename(tmp, path); err != nil {
		os.Remove(tmp) //nolint:errcheck
		return fmt.Errorf("rename %s: %w", filepath.Base(path), err)
	}
	return nil
}
