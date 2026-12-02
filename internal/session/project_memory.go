package session

import (
	"fmt"
	"os"

	"github.com/alexivison/questmaster/internal/state"
)

// projectMemoryNote returns the user's local memory note for the project cwd
// belongs to, or "" when the folder is ungrouped or the project has no note. A
// note that cannot be read is logged and skipped, so it never fails a launch.
func (s *Service) projectMemoryNote(cwd string) string {
	root := s.Store.Root()
	projectID := state.ProjectIDAt(root, cwd)
	if projectID == "" {
		return ""
	}
	note, err := state.NewProjectMemoryStore(root).Read(projectID)
	if err != nil {
		fmt.Fprintf(os.Stderr, "questmaster: warning: skip project memory for %s: %v\n", cwd, err)
		return ""
	}
	return note
}
