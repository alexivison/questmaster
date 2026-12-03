//go:build linux || darwin

package serve

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"

	"github.com/alexivison/questmaster/internal/state"
)

// ProjectDeleteResult is the reply to project.delete. The project is hidden, not
// removed: its sessions, quests, artifacts and memory note stay where they are.
type ProjectDeleteResult struct {
	ProjectID string `json:"project_id"`
	Deleted   bool   `json:"deleted"`
}

// projectUpdatePayload separates an absent field from an empty one. An absent
// name or color leaves the stored value alone; an empty one clears it.
type projectUpdatePayload struct {
	ProjectID string  `json:"project_id"`
	Name      *string `json:"name"`
	Color     *string `json:"color"`
}

type projectReorderPayload struct {
	ProjectIDs []string `json:"project_ids"`
}

func (s *Server) mutateProjectAdd(payload mutationPayload) (any, error) {
	color, err := mutationDisplayColor(payload.Color)
	if err != nil {
		return nil, err
	}
	id, folder, err := state.ProjectIDForFolder(payload.Path)
	if err != nil {
		return nil, err
	}
	store := s.mutationStore()
	name := strings.TrimSpace(payload.Name)
	if err := state.NewProjectStore(store.Root()).Update(func(reg *state.ProjectRegistry) error {
		reg.SetPath(id, folder)
		if name != "" {
			reg.SetName(id, name)
		}
		return nil
	}); err != nil {
		return nil, err
	}
	if color != "" {
		if err := state.NewRepoColorStore(store.Root()).Set(id, color); err != nil {
			return nil, err
		}
	}
	return s.project(id)
}

func (s *Server) mutateProjectUpdate(raw json.RawMessage) (any, error) {
	var payload projectUpdatePayload
	if err := json.Unmarshal(raw, &payload); err != nil {
		return nil, fmt.Errorf("decode project update: %w", err)
	}
	id, err := requiredValue("project_id", payload.ProjectID)
	if err != nil {
		return nil, err
	}
	if _, err := s.project(id); err != nil {
		return nil, err
	}
	color := ""
	if payload.Color != nil {
		if color, err = mutationDisplayColor(*payload.Color); err != nil {
			return nil, err
		}
	}

	store := s.mutationStore()
	if payload.Name != nil {
		name := *payload.Name
		if err := state.NewProjectStore(store.Root()).Update(func(reg *state.ProjectRegistry) error {
			reg.SetName(id, name)
			return nil
		}); err != nil {
			return nil, err
		}
	}
	if payload.Color != nil {
		if err := state.NewRepoColorStore(store.Root()).Set(id, color); err != nil {
			return nil, err
		}
	}
	return s.project(id)
}

// mutateProjectDelete deletes a project from the user's view. The project's name,
// colour, order entry and memory switch are forgotten; its sessions, quests,
// artifacts and memory note stay. It is refused while a session in the project is
// running, and an unknown project is refused as the other project mutations refuse it.
// The colour and memory switch are cleared before the project is hidden, so a failed
// delete leaves the project listed and a retry finds it.
func (s *Server) mutateProjectDelete(ctx context.Context, payload mutationPayload) (any, error) {
	id, err := requiredValue("project_id", payload.ProjectID)
	if err != nil {
		return nil, err
	}
	if _, err := s.project(id); err != nil {
		return nil, err
	}
	store := s.mutationStore()
	if err := s.refuseRunningProject(ctx, store, id); err != nil {
		return nil, err
	}
	if err := state.NewRepoColorStore(store.Root()).Set(id, ""); err != nil {
		return nil, err
	}
	if err := state.NewMemorySettingsStore(store.Root()).ClearProject(id); err != nil {
		return nil, err
	}
	if err := state.NewProjectStore(store.Root()).Update(func(reg *state.ProjectRegistry) error {
		reg.Hide(id)
		return nil
	}); err != nil {
		return nil, err
	}
	return ProjectDeleteResult{ProjectID: id, Deleted: true}, nil
}

// refuseRunningProject refuses when a session whose folder belongs to the project
// is running in tmux. An inventory that cannot be read refuses too, so a delete
// never hides a project whose sessions it could not check.
func (s *Server) refuseRunningProject(ctx context.Context, store *state.Store, id string) error {
	router, err := s.mutationRouter(store)
	if err != nil {
		return fmt.Errorf("check project sessions: %w", err)
	}
	live, err := router.LiveIDs(ctx)
	if err != nil {
		return fmt.Errorf("check project sessions: %w", err)
	}
	manifests, err := store.DiscoverSessions()
	if err != nil {
		return fmt.Errorf("check project sessions: %w", err)
	}
	registry, err := state.NewProjectStore(store.Root()).Load()
	if err != nil {
		return fmt.Errorf("check project sessions: %w", err)
	}
	resolver := state.NewProjectResolver()
	running := 0
	for _, manifest := range manifests {
		if !live[manifest.SessionID] {
			continue
		}
		if project, ok := resolver.Resolve(registry, manifest.Cwd); ok && project.ID == id {
			running++
		}
	}
	switch running {
	case 0:
		return nil
	case 1:
		return fmt.Errorf("stop the 1 running session in this project before deleting it")
	default:
		return fmt.Errorf("stop the %d running sessions in this project before deleting it", running)
	}
}

func (s *Server) mutateProjectReorder(raw json.RawMessage) (any, error) {
	var payload projectReorderPayload
	if err := json.Unmarshal(raw, &payload); err != nil {
		return nil, fmt.Errorf("decode project reorder: %w", err)
	}
	if len(payload.ProjectIDs) == 0 {
		return nil, fmt.Errorf("project_ids is required")
	}
	current, err := s.knownProjects()
	if err != nil {
		return nil, err
	}
	ordered, err := reorderProjects(current, payload.ProjectIDs)
	if err != nil {
		return nil, err
	}
	if err := state.NewProjectStore(s.mutationStore().Root()).Update(func(reg *state.ProjectRegistry) error {
		reg.Order = ordered
		return nil
	}); err != nil {
		return nil, err
	}
	return map[string][]string{"project_ids": ordered}, nil
}

// reorderProjects puts the listed projects first, in the listed order, and
// keeps every other project after them in its current order. Each listed ID
// must name a known project, and none may repeat.
func reorderProjects(current []ProjectSnapshot, listed []string) ([]string, error) {
	known := make(map[string]bool, len(current))
	for _, project := range current {
		known[project.ID] = true
	}
	seen := make(map[string]bool, len(listed))
	ordered := make([]string, 0, len(current))
	for _, raw := range listed {
		id := strings.TrimSpace(raw)
		if id == "" {
			return nil, fmt.Errorf("project_ids must not contain an empty id")
		}
		if !known[id] {
			return nil, fmt.Errorf("project %q not found", id)
		}
		if seen[id] {
			return nil, fmt.Errorf("project %q is listed more than once", id)
		}
		seen[id] = true
		ordered = append(ordered, id)
	}
	for _, project := range current {
		if !seen[project.ID] {
			ordered = append(ordered, project.ID)
		}
	}
	return ordered, nil
}

// project returns one project's current snapshot, or an error when no project
// has that ID.
func (s *Server) project(id string) (ProjectSnapshot, error) {
	projects, err := s.knownProjects()
	if err != nil {
		return ProjectSnapshot{}, err
	}
	for _, project := range projects {
		if project.ID == id {
			return project, nil
		}
	}
	return ProjectSnapshot{}, fmt.Errorf("project %q not found", id)
}

// knownProjects lists the projects the tracker shows, in the user's order.
func (s *Server) knownProjects() ([]ProjectSnapshot, error) {
	store := s.mutationStore()
	artifacts, err := state.LoadArtifactsGlobal(store.Root())
	if err != nil {
		return nil, fmt.Errorf("load artifacts: %w", err)
	}
	quests, err := state.LoadQuestsAt(store.Root())
	if err != nil {
		return nil, fmt.Errorf("load quests: %w", err)
	}
	// An unreadable settings file reads as its defaults, which keep memory on.
	memory, _ := state.NewMemorySettingsStore(store.Root()).Read()
	projects, _, err := buildProjectSnapshots(store, state.NewProjectResolver(), artifacts, quests, memory)
	return projects, err
}
