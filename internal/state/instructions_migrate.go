//go:build linux || darwin

package state

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// legacyMemoryDir is where project memory lived before it became the shared slot of
// a project's instructions: memory/<project key>/note.md with project.json beside it,
// and memory/settings.json for the memory switches.
const legacyMemoryDir = "memory"

// MigrateMemory moves the old project memory under root into instructions, once. A
// note at memory/<key>/note.md becomes instructions/<key>/shared.md (with its
// project.json) unless that file already exists, in which case the old note stays
// where it is and the log says so. The memory switches file is dropped, since an
// empty slot is the off switch now, and the old directories are removed once empty.
// It is idempotent: with no memory directory it does nothing, and a second run finds
// nothing to move. Every move and drop is written to log. A failure on one entry is
// collected, does not stop the others, and is the caller's to log: it never needs to
// fail a command.
func MigrateMemory(root string, log io.Writer) error {
	memoryDir := filepath.Join(root, legacyMemoryDir)
	entries, err := os.ReadDir(memoryDir)
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return fmt.Errorf("migrate memory: %w", err)
	}
	var errs []error
	for _, entry := range entries {
		path := filepath.Join(memoryDir, entry.Name())
		switch {
		case !entry.IsDir() && (entry.Name() == "settings.json" || entry.Name() == instructionsLockFile):
			if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
				errs = append(errs, fmt.Errorf("drop %s: %w", path, err))
			} else if entry.Name() == "settings.json" {
				fmt.Fprintf(log, "questmaster: dropped the memory switches %s: an empty instructions slot is the off switch now\n", path)
			}
		case entry.IsDir() && strings.HasPrefix(entry.Name(), "project-"):
			if err := migrateMemoryProject(root, entry.Name(), log); err != nil {
				errs = append(errs, err)
			}
		}
	}
	// Remove only when empty: anything the migration did not recognise stays.
	if err := os.Remove(memoryDir); err != nil && !os.IsNotExist(err) && !isDirNotEmpty(err) {
		errs = append(errs, fmt.Errorf("remove %s: %w", memoryDir, err))
	}
	return errors.Join(errs...)
}

// migrateMemoryProject moves one project's note and metadata, then removes the
// old project directory if it is empty.
func migrateMemoryProject(root, key string, log io.Writer) error {
	oldDir := filepath.Join(root, legacyMemoryDir, key)
	oldNote := filepath.Join(oldDir, "note.md")
	newDir := filepath.Join(root, InstructionsDir, key)
	newNote := filepath.Join(newDir, InstructionAudienceShared+".md")

	var errs []error
	if _, err := os.Stat(oldNote); err == nil {
		if _, err := os.Stat(newNote); err == nil {
			fmt.Fprintf(log, "questmaster: kept the old project memory note %s: %s already exists\n", oldNote, newNote)
		} else if !os.IsNotExist(err) {
			errs = append(errs, fmt.Errorf("check %s: %w", newNote, err))
		} else if err := moveMemoryNote(root, oldDir, newDir, oldNote, newNote); err != nil {
			errs = append(errs, err)
		} else {
			fmt.Fprintf(log, "questmaster: moved the project memory note %s to %s\n", oldNote, newNote)
		}
	}
	// The lock file is the directory's own and goes with it. project.json goes when
	// the note is gone, which is after a move or when there was no note.
	if _, err := os.Stat(oldNote); os.IsNotExist(err) {
		for _, name := range []string{instructionsLockFile, InstructionsMetaFile} {
			if err := os.Remove(filepath.Join(oldDir, name)); err != nil && !os.IsNotExist(err) {
				errs = append(errs, fmt.Errorf("drop %s: %w", filepath.Join(oldDir, name), err))
			}
		}
	}
	if err := os.Remove(oldDir); err != nil && !os.IsNotExist(err) && !isDirNotEmpty(err) {
		errs = append(errs, fmt.Errorf("remove %s: %w", oldDir, err))
	}
	return errors.Join(errs...)
}

// moveMemoryNote renames the note into the project's instructions directory and
// carries project.json with it when the new directory has none.
func moveMemoryNote(root, oldDir, newDir, oldNote, newNote string) error {
	if err := EnsurePrivateStateRoot(filepath.Join(root, InstructionsDir)); err != nil {
		return fmt.Errorf("create instructions directory: %w", err)
	}
	if err := os.MkdirAll(newDir, 0o700); err != nil {
		return fmt.Errorf("create instructions directory: %w", err)
	}
	oldMeta, newMeta := filepath.Join(oldDir, InstructionsMetaFile), filepath.Join(newDir, InstructionsMetaFile)
	if _, err := os.Stat(newMeta); os.IsNotExist(err) {
		if err := os.Rename(oldMeta, newMeta); err != nil && !os.IsNotExist(err) {
			return fmt.Errorf("move %s: %w", oldMeta, err)
		}
	}
	if err := os.Rename(oldNote, newNote); err != nil {
		if os.IsNotExist(err) {
			return nil // another process moved it first
		}
		return fmt.Errorf("move %s: %w", oldNote, err)
	}
	return nil
}

func isDirNotEmpty(err error) bool {
	return errors.Is(err, os.ErrExist) || strings.Contains(err.Error(), "directory not empty")
}
