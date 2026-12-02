package state

import (
	"crypto/sha256"
	"fmt"
)

// ProjectStorageKey names a project's directory in the stores that keep one
// folder per project. It is "project-" and the first eight bytes of the
// SHA-256 of the project ID in hex, so every worktree of a repo shares one key
// and the ID itself never becomes a path.
func ProjectStorageKey(projectID string) string {
	sum := sha256.Sum256([]byte(projectID))
	return fmt.Sprintf("project-%x", sum[:8])
}
