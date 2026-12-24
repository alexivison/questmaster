//go:build linux || darwin

package serve

import (
	"path/filepath"
	"sort"
	"strings"

	"github.com/alexivison/questmaster/internal/state"
)

// instructionsPresence reads which audiences have a file in the scope (projectID ""
// is general), or nil when none does.
func instructionsPresence(store *state.InstructionsStore, projectID string) *InstructionsSnapshot {
	presence := InstructionsSnapshot{
		Shared: store.Exists(state.InstructionAudienceShared, projectID),
		Master: store.Exists(state.InstructionAudienceMaster, projectID),
		Worker: store.Exists(state.InstructionAudienceWorker, projectID),
	}
	if presence == (InstructionsSnapshot{}) {
		return nil
	}
	return &presence
}

// instructionsRevs reads the rev of each audience's file in the scope (projectID ""
// is general), or nil when none has a file. Revs of unchanged files come from a
// cache keyed on size, modification time and inode, so a rebuild reads only files
// that changed.
func instructionsRevs(store *state.InstructionsStore, projectID string) *InstructionsRevsSnapshot {
	revs := InstructionsRevsSnapshot{
		Shared: store.Rev(state.InstructionAudienceShared, projectID),
		Master: store.Rev(state.InstructionAudienceMaster, projectID),
		Worker: store.Rev(state.InstructionAudienceWorker, projectID),
	}
	if revs == (InstructionsRevsSnapshot{}) {
		return nil
	}
	return &revs
}

func (s *Snapshotter) globalArtifacts() []state.Artifact {
	artifacts, err := state.LoadArtifactsGlobal(s.StateRoot())
	if err != nil {
		return nil
	}
	return artifacts
}

func (s *Snapshotter) globalQuests() []state.Quest {
	quests, err := state.LoadQuestsAt(s.StateRoot())
	if err != nil {
		return nil
	}
	return quests
}

// buildProjectSnapshots lists every project the tracker shows, in the user's
// order, and the session folders that belong to none. A project is found from
// a session cwd, a repo color, an artifact, or a quest. An added folder is
// listed even when nothing lives in it yet.
func buildProjectSnapshots(store *state.Store, resolver *state.ProjectResolver, artifacts []state.Artifact, quests []state.Quest) ([]ProjectSnapshot, []UnlistedFolderSnapshot, error) {
	manifests, err := store.DiscoverSessions()
	if err != nil {
		return nil, nil, err
	}
	// Graceful degradation: an unreadable store leaves no added folders, names or order.
	registry, _ := state.NewProjectStore(store.Root()).Load()
	colors, _ := state.NewRepoColorStore(store.Root()).Load()

	found := make(map[string]state.Project)
	addPath := func(path string) bool {
		if !isProjectPath(path) {
			return false
		}
		project, ok := resolver.Resolve(registry, path)
		if ok {
			found[project.ID] = project
		}
		return ok
	}
	// A deleted project's folder is not an unlisted folder either: Settings does not offer it back
	// until the folder is added again. Its sessions stay in the tracker, ungrouped.
	deletedPath := func(path string) bool {
		return isProjectPath(path) && resolver.HiddenAt(registry, path)
	}
	sessionCwdCounts := make(map[string]int)
	for _, manifest := range manifests {
		if !addPath(manifest.Cwd) && !deletedPath(manifest.Cwd) {
			sessionCwdCounts[manifest.Cwd]++
		}
	}
	unlisted := unlistedFolderSnapshots(sessionCwdCounts, store.Root())
	for _, project := range registry.AddedProjects() {
		found[project.ID] = project
	}
	for id := range colors {
		addPath(id)
	}
	for _, artifact := range artifacts {
		addPath(artifact.ProjectID)
	}
	for _, quest := range quests {
		if !addPath(quest.ProjectID) {
			addPath(quest.ProjectPath)
		}
	}
	if len(found) == 0 {
		return nil, unlisted, nil
	}

	instructions := state.NewInstructionsStore(store.Root())
	out := make([]ProjectSnapshot, 0, len(found))
	for _, project := range found {
		out = append(out, ProjectSnapshot{
			ID:           project.ID,
			Name:         project.Name,
			DefaultName:  project.DefaultName,
			Path:         project.Path,
			Color:        colors[project.ID].Color,
			Instructions: instructionsPresence(instructions, project.ID),

			InstructionsRevs: instructionsRevs(instructions, project.ID),
		})
	}
	ranks := state.NewProjectOrder(registry.Order)
	sort.SliceStable(out, func(i, j int) bool {
		return ranks.Less(out[i].ID, out[i].Name, out[j].ID, out[j].Name)
	})
	return out, unlisted, nil
}

// unlistedFolderSnapshots keeps the session folders that still exist, sit
// outside the state root, and are project paths, sorted by path. Each distinct
// folder is looked up once, however many sessions it holds.
func unlistedFolderSnapshots(sessionCounts map[string]int, stateRoot string) []UnlistedFolderSnapshot {
	resolvedRoot := resolvedFolderPath(stateRoot)
	var out []UnlistedFolderSnapshot
	for path, count := range sessionCounts {
		if !isProjectPath(path) {
			continue
		}
		// EvalSymlinks also fails when the folder no longer exists.
		resolved, err := filepath.EvalSymlinks(path)
		if err != nil || state.PathWithin(resolvedRoot, resolved) {
			continue
		}
		out = append(out, UnlistedFolderSnapshot{Path: path, SessionCount: count})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Path < out[j].Path })
	return out
}

// resolvedFolderPath follows symlinks when the path exists, so a state root
// reached through a link still matches the real path of a session folder.
func resolvedFolderPath(path string) string {
	if resolved, err := filepath.EvalSymlinks(path); err == nil {
		return resolved
	}
	return filepath.Clean(path)
}

// isProjectPath reports whether a stored reference names a folder. Pseudo
// buckets such as "_misc" or "ungrouped", and relative paths, name no project.
func isProjectPath(path string) bool {
	path = strings.TrimSpace(path)
	return path != "" && !strings.HasPrefix(path, "_") && path != "ungrouped" && filepath.IsAbs(path)
}

func artifactSnapshots(artifacts []state.Artifact) []ArtifactSnapshot {
	sorted := state.SortedArtifacts(artifacts)
	if len(sorted) == 0 {
		return nil
	}
	out := make([]ArtifactSnapshot, 0, len(sorted))
	for _, artifact := range sorted {
		out = append(out, ArtifactSnapshot{
			ID:                 artifact.ID,
			Kind:               artifact.Kind,
			Path:               artifact.Path,
			Label:              artifact.Label,
			SessionID:          artifact.SessionID,
			SessionIDs:         artifact.SessionIDs,
			CreatedBySessionID: artifact.CreatedBySessionID,
			ProjectID:          artifact.ProjectID,
			AddedAt:            artifact.AddedAt,
			Missing:            state.ArtifactMissing(artifact.Path),
		})
	}
	return out
}

func questSnapshots(quests []state.Quest) []QuestSnapshot {
	sorted := state.SortedQuests(quests)
	if len(sorted) == 0 {
		return nil
	}
	out := make([]QuestSnapshot, 0, len(sorted))
	for _, quest := range sorted {
		out = append(out, QuestSnapshot{
			Attachments:  quest.Attachments,
			ID:           quest.ID,
			Content:      quest.Content,
			Types:        quest.Types,
			Size:         quest.Size,
			PullRequests: quest.PullRequests,
			ProjectID:    quest.ProjectID,
			ProjectPath:  quest.ProjectPath,
			ProjectName:  quest.ProjectName,
			CreatedAt:    quest.CreatedAt,
			UpdatedAt:    quest.UpdatedAt,
			SessionID:    quest.SessionID,
		})
	}
	return out
}
