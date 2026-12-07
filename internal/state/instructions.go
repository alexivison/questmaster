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

// Instructions are the user's local guidance for the agents Questmaster launches. They
// stay on this machine, outside the repository, and join the system prompt of a
// master or worker launch. There are two scopes and three audiences. General
// instructions apply in every project; project instructions apply only in one project.
// Shared instructions are for every role; master and worker instructions are for that
// role only. A launch carries its own role's slots: shared and role, general first,
// then the project's. Files live under <state root>/instructions:
//
//	instructions/<audience>.md                       general instructions
//	instructions/<project key>/<audience>.md         that project's instructions
//	instructions/<project key>/project.json          the project ID, so the directory maps back
//	instructions/.lock, instructions/<project key>/.lock   the flock held while a directory changes
//
// <audience> is shared, master or worker. The project key is ProjectStorageKey, so
// every worktree of a repo shares one set. The general master and worker slots start
// from the built-in default text (held by the agent package) when their file is
// missing, and a saved file replaces that default entirely, even when blank. Every
// other slot is empty when its file is missing. Reset removes the file. Project
// instructions used to be the project memory note, and MigrateMemory carries an old
// note over to the project's shared slot.
const (
	// InstructionsDir is the directory under the state root that holds the instructions.
	InstructionsDir = "instructions"
	// InstructionsMetaFile records which project ID a project directory belongs to.
	InstructionsMetaFile = "project.json"
	// InstructionsLimit caps one instructions file at 8 KiB (8192 bytes). Writes over
	// the cap are rejected, and a file grown past it by hand is skipped at launch.
	InstructionsLimit = 8 << 10

	// The three audiences an instructions file can be for.
	InstructionAudienceShared = "shared"
	InstructionAudienceMaster = "master"
	InstructionAudienceWorker = "worker"

	instructionsLockFile = ".lock"
)

var (
	// ErrInstructionsTooLarge marks instructions over InstructionsLimit.
	ErrInstructionsTooLarge = errors.New("instructions are too large")
	// ErrInstructionsInvalid marks instructions that are not UTF-8 text, or hold a
	// control character other than tab, line feed or carriage return.
	ErrInstructionsInvalid = errors.New("instructions are not plain text")
	// ErrInstructionAudience marks an audience other than shared, master or worker.
	ErrInstructionAudience = errors.New("instructions audience must be shared, master or worker")
)

// InstructionAudiences lists the audiences, in display and prompt order.
func InstructionAudiences() []string {
	return []string{InstructionAudienceShared, InstructionAudienceMaster, InstructionAudienceWorker}
}

// ParseInstructionAudience returns audience when it is shared, master or worker.
func ParseInstructionAudience(audience string) (string, error) {
	switch audience {
	case InstructionAudienceShared, InstructionAudienceMaster, InstructionAudienceWorker:
		return audience, nil
	}
	return "", fmt.Errorf("%w, got %q", ErrInstructionAudience, audience)
}

// DefaultedInstructionSlot reports whether a missing file in the scope means the
// built-in default text: only the general master and worker slots have one.
func DefaultedInstructionSlot(audience, projectID string) bool {
	return projectID == "" && audience != InstructionAudienceShared
}

// ValidateInstructions reports whether text can be stored and injected: it fits
// InstructionsLimit, is UTF-8, and holds no control characters except tab, line feed
// and carriage return. Codex passes the launch prompt as a TOML string, and the Go
// quoting it applies to other control characters is not valid TOML.
func ValidateInstructions(text string) error {
	if len(text) > InstructionsLimit {
		return instructionsTooLarge(len(text))
	}
	if !utf8.ValidString(text) {
		return fmt.Errorf("%w: the text must be UTF-8", ErrInstructionsInvalid)
	}
	for _, r := range text {
		if r == '\t' || r == '\n' || r == '\r' {
			continue
		}
		if r < 0x20 || r == 0x7f {
			return fmt.Errorf("%w: control character U+%04X is not allowed; use tabs and line breaks only", ErrInstructionsInvalid, r)
		}
	}
	return nil
}

func instructionsTooLarge(size int) error {
	return fmt.Errorf("%w: %d bytes; the limit is %d bytes (8 KiB)", ErrInstructionsTooLarge, size, InstructionsLimit)
}

// instructionsMeta is the metadata file in a project's instructions directory.
type instructionsMeta struct {
	ProjectID string `json:"project_id"`
}

// InstructionsStore reads and replaces instructions under a state root. A project
// ID of "" names the general scope in every method.
type InstructionsStore struct {
	root string
}

// NewInstructionsStore returns a store for the state root.
func NewInstructionsStore(root string) *InstructionsStore {
	return &InstructionsStore{root: root}
}

func (s *InstructionsStore) base() string {
	return filepath.Join(s.root, InstructionsDir)
}

// dir returns the directory that holds the scope's files: the instructions
// directory for general, the project's folder under it otherwise.
func (s *InstructionsStore) dir(projectID string) string {
	if projectID == "" {
		return s.base()
	}
	return filepath.Join(s.base(), ProjectStorageKey(projectID))
}

// Path returns the file that holds the audience's instructions in the scope.
func (s *InstructionsStore) Path(audience, projectID string) string {
	return filepath.Join(s.dir(projectID), audience+".md")
}

// Read returns the audience's instructions in the scope and whether a file exists. A file
// larger than the limit or not plain text is an error that names the file.
func (s *InstructionsStore) Read(audience, projectID string) (string, bool, error) {
	if _, err := ParseInstructionAudience(audience); err != nil {
		return "", false, err
	}
	path := s.Path(audience, projectID)
	f, err := os.Open(path)
	if err != nil {
		if os.IsNotExist(err) {
			return "", false, nil
		}
		return "", false, fmt.Errorf("read instructions: %w", err)
	}
	defer f.Close()
	// One byte past the limit is enough to recognise an oversized file without
	// reading all of it.
	data, err := io.ReadAll(io.LimitReader(f, InstructionsLimit+1))
	if err != nil {
		return "", false, fmt.Errorf("read instructions: %w", err)
	}
	if len(data) > InstructionsLimit {
		return "", false, fmt.Errorf("%s: %w: larger than %d bytes", path, ErrInstructionsTooLarge, InstructionsLimit)
	}
	text := string(data)
	if err := ValidateInstructions(text); err != nil {
		return "", false, fmt.Errorf("%s: %w", path, err)
	}
	return text, true, nil
}

// Exists reports whether a file holds the audience's instructions in the scope. It does
// not read the file, so an unreadable or oversized file still counts.
func (s *InstructionsStore) Exists(audience, projectID string) bool {
	if _, err := ParseInstructionAudience(audience); err != nil {
		return false
	}
	info, err := os.Stat(s.Path(audience, projectID))
	return err == nil && info.Mode().IsRegular()
}

// Write replaces the audience's instructions in the scope. Text that fails
// ValidateInstructions is rejected before anything on disk changes. Blank text
// (after trimming) clears a slot, as Reset does, except in a slot that has a
// built-in default: there a blank file is stored, and replaces the default with nothing.
func (s *InstructionsStore) Write(audience, projectID, text string) error {
	if _, err := ParseInstructionAudience(audience); err != nil {
		return err
	}
	if len(text) > InstructionsLimit {
		return instructionsTooLarge(len(text))
	}
	if !DefaultedInstructionSlot(audience, projectID) && strings.TrimSpace(text) == "" {
		return s.Reset(audience, projectID)
	}
	if err := ValidateInstructions(text); err != nil {
		return err
	}
	dir := s.dir(projectID)
	if err := EnsurePrivateStateRoot(s.base()); err != nil {
		return fmt.Errorf("create instructions directory: %w", err)
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create instructions directory: %w", err)
	}
	return withFileLock(filepath.Join(dir, instructionsLockFile), func() error {
		if projectID != "" {
			meta, err := json.MarshalIndent(instructionsMeta{ProjectID: projectID}, "", "  ")
			if err != nil {
				return fmt.Errorf("marshal instructions metadata: %w", err)
			}
			if err := writeFileAtomically(filepath.Join(dir, InstructionsMetaFile), append(meta, '\n')); err != nil {
				return err
			}
		}
		return writeFileAtomically(s.Path(audience, projectID), []byte(text))
	})
}

// Reset removes the audience's file in the scope: a general master or worker slot
// returns to its default, and every other slot becomes empty. A missing file is not an error,
// and nothing is created for it.
func (s *InstructionsStore) Reset(audience, projectID string) error {
	if _, err := ParseInstructionAudience(audience); err != nil {
		return err
	}
	dir := s.dir(projectID)
	if _, err := os.Stat(dir); err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return fmt.Errorf("reset instructions: %w", err)
	}
	return withFileLock(filepath.Join(dir, instructionsLockFile), func() error {
		if err := os.Remove(s.Path(audience, projectID)); err != nil && !os.IsNotExist(err) {
			return fmt.Errorf("reset instructions: %w", err)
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
