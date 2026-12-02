//go:build linux || darwin

package serve

import (
	"encoding/json"
	"fmt"

	"github.com/alexivison/questmaster/internal/state"
)

// ProjectMemorySnapshot is one project's local memory note. Bytes is the note's
// size and LimitBytes the cap a write must fit under.
type ProjectMemorySnapshot struct {
	ProjectID  string `json:"project_id"`
	Note       string `json:"note"`
	Bytes      int    `json:"bytes"`
	LimitBytes int    `json:"limit_bytes"`
}

// projectMemoryPayload is the data of project.memory, which reads only the
// project ID, and of project.memory.set, which also carries the new note.
type projectMemoryPayload struct {
	ProjectID string `json:"project_id"`
	Note      string `json:"note"`
}

// projectMemory reads one known project's note (project.memory).
func (s *Server) projectMemory(req Request) (any, error) {
	payload, err := decodeProjectMemoryPayload(req.Data)
	if err != nil {
		return nil, err
	}
	id, err := requiredValue("project_id", payload.ProjectID)
	if err != nil {
		return nil, err
	}
	if _, err := s.project(id); err != nil {
		return nil, err
	}
	return s.projectMemorySnapshot(id)
}

// mutateProjectMemorySet replaces one known project's note (project.memory.set).
// The state package validates the note first, so a note over the limit leaves
// the stored note unchanged.
func (s *Server) mutateProjectMemorySet(raw json.RawMessage) (any, error) {
	payload, err := decodeProjectMemoryPayload(raw)
	if err != nil {
		return nil, err
	}
	id, err := requiredValue("project_id", payload.ProjectID)
	if err != nil {
		return nil, err
	}
	if _, err := s.project(id); err != nil {
		return nil, err
	}
	if err := state.NewProjectMemoryStore(s.mutationStore().Root()).Write(id, payload.Note); err != nil {
		return nil, err
	}
	return s.projectMemorySnapshot(id)
}

func decodeProjectMemoryPayload(raw json.RawMessage) (projectMemoryPayload, error) {
	var payload projectMemoryPayload
	if len(raw) == 0 {
		return payload, nil
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		return projectMemoryPayload{}, fmt.Errorf("decode project memory: %w", err)
	}
	return payload, nil
}

// projectMemorySnapshot reads a project's note for the wire.
func (s *Server) projectMemorySnapshot(id string) (ProjectMemorySnapshot, error) {
	note, err := state.NewProjectMemoryStore(s.mutationStore().Root()).Read(id)
	if err != nil {
		return ProjectMemorySnapshot{}, err
	}
	return ProjectMemorySnapshot{ProjectID: id, Note: note, Bytes: len(note), LimitBytes: state.ProjectMemoryNoteLimit}, nil
}
