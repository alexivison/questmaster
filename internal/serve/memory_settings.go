package serve

import (
	"encoding/json"
	"fmt"

	"github.com/alexivison/questmaster/internal/state"
)

// MemorySwitchResult is the reply to memory.enable and project.memory.enable: the
// switch the mutation set. ProjectID is set only for a project's own switch.
type MemorySwitchResult struct {
	ProjectID string `json:"project_id,omitempty"`
	Enabled   bool   `json:"enabled"`
}

// mutateMemoryEnable sets the global memory switch. A note is added to a launch
// only while this switch and the project's own switch are both on.
func (s *Server) mutateMemoryEnable(payload mutationPayload) (any, error) {
	enabled, err := memoryEnabledValue(payload.Enabled)
	if err != nil {
		return nil, err
	}
	if err := state.NewMemorySettingsStore(s.mutationStore().Root()).SetEnabled(enabled); err != nil {
		return nil, err
	}
	return MemorySwitchResult{Enabled: enabled}, nil
}

// mutateProjectMemoryEnable sets one project's own memory switch. A project the
// tracker does not list is refused, as project.memory.edit refuses it.
func (s *Server) mutateProjectMemoryEnable(payload mutationPayload) (any, error) {
	projectID, err := requiredValue("project_id", payload.ProjectID)
	if err != nil {
		return nil, err
	}
	enabled, err := memoryEnabledValue(payload.Enabled)
	if err != nil {
		return nil, err
	}
	if _, err := s.project(projectID); err != nil {
		return nil, err
	}
	if err := state.NewMemorySettingsStore(s.mutationStore().Root()).SetProjectEnabled(projectID, enabled); err != nil {
		return nil, err
	}
	return MemorySwitchResult{ProjectID: projectID, Enabled: enabled}, nil
}

// memoryEnabledValue reads a memory switch's enabled value, which must be a JSON
// boolean. A string, a number, null and a missing value are all refused.
func memoryEnabledValue(raw json.RawMessage) (bool, error) {
	var enabled *bool
	if err := json.Unmarshal(raw, &enabled); err != nil || enabled == nil {
		return false, fmt.Errorf("enabled must be true or false")
	}
	return *enabled, nil
}
