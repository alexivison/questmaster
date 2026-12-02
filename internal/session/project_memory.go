package session

import (
	"fmt"
	"os"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/state"
)

// projectMemoryFor returns the project memory a launch in cwd carries. It is off,
// with no note, for a folder outside any project or while a memory switch is
// off. While memory is on it carries the project's note, which is blank when the
// note cannot be read. A note that cannot be read is logged and skipped. A
// settings file that cannot be read is logged and leaves memory on. Neither
// failure fails a launch.
func (s *Service) projectMemoryFor(cwd string) agent.ProjectMemory {
	root := s.Store.Root()
	projectID := state.ProjectIDAt(root, cwd)
	if projectID == "" {
		return agent.ProjectMemory{}
	}
	settings, err := state.NewMemorySettingsStore(root).Read()
	if err != nil {
		fmt.Fprintf(os.Stderr, "questmaster: warning: memory settings unreadable, so memory stays on: %v\n", err)
	}
	if !settings.Active(projectID) {
		return agent.ProjectMemory{}
	}
	memory := agent.ProjectMemory{On: true}
	note, err := state.NewProjectMemoryStore(root).Read(projectID)
	if err != nil {
		fmt.Fprintf(os.Stderr, "questmaster: warning: skip project memory for %s: %v\n", cwd, err)
		return memory
	}
	memory.Note = note
	return memory
}
