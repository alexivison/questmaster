package session

import (
	"fmt"
	"os"

	"github.com/alexivison/questmaster/internal/state"
)

// projectMemoryNote returns the user's local memory note for the project cwd
// belongs to, or "" when the folder is ungrouped, the project has no note, or a
// memory switch is off. A note that cannot be read is logged and skipped. A
// settings file that cannot be read is logged and leaves memory on. Neither
// failure fails a launch.
func (s *Service) projectMemoryNote(cwd string) string {
	root := s.Store.Root()
	projectID := state.ProjectIDAt(root, cwd)
	if projectID == "" {
		return ""
	}
	settings, err := state.NewMemorySettingsStore(root).Read()
	if err != nil {
		fmt.Fprintf(os.Stderr, "questmaster: warning: memory settings unreadable, so memory stays on: %v\n", err)
	}
	if !settings.Active(projectID) {
		return ""
	}
	note, err := state.NewProjectMemoryStore(root).Read(projectID)
	if err != nil {
		fmt.Fprintf(os.Stderr, "questmaster: warning: skip project memory for %s: %v\n", cwd, err)
		return ""
	}
	return note
}
