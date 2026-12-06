package session

import (
	"fmt"
	"os"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/state"
)

// instructionsFor returns the instructions a launch of role in cwd carries: the
// slots for its own role, shared and role, in the general scope and then the
// cwd's project. The general master and worker slots are the user's file, or the
// built-in default when they have none; a saved file replaces the default entirely.
// Every other slot is empty when its file is missing, and the project slots are
// empty for a folder outside any project. A file that cannot be read is logged and
// skipped: a general role slot falls back to its default and the rest to empty.
// None of this fails a launch.
func (s *Service) instructionsFor(role agent.SessionRole, cwd string) agent.RoleInstructions {
	name := state.InstructionAudienceMaster
	if role == agent.RoleWorker {
		name = state.InstructionAudienceWorker
	}
	root := s.Store.Root()
	files := state.NewInstructionsStore(root)
	read := func(audience, projectID, fallback string) string {
		text, exists, err := files.Read(audience, projectID)
		switch {
		case err != nil:
			fmt.Fprintf(os.Stderr, "questmaster: warning: skip %s instructions for %s: %v\n", audience, cwd, err)
			return fallback
		case !exists:
			return fallback
		}
		return text
	}
	instructions := agent.RoleInstructions{
		On:            true,
		GeneralShared: read(state.InstructionAudienceShared, "", ""),
		GeneralRole:   read(name, "", agent.DefaultInstructions(name)),
	}
	if projectID := state.ProjectIDAt(root, cwd); projectID != "" {
		instructions.ProjectShared = read(state.InstructionAudienceShared, projectID, "")
		instructions.ProjectRole = read(name, projectID, "")
	}
	return instructions
}
