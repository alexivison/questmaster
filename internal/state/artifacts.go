//go:build linux || darwin

package state

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"time"
)

const (
	ArtifactKindHTML     = "html"
	ArtifactKindMarkdown = "markdown"
	ArtifactKindImage    = "image"

	ArtifactScopeSession = "session"
	ArtifactScopeProject = "project"
	ArtifactScopeAll     = "all"
)

// Artifact is one file reference that may be linked to several sessions.
type Artifact struct {
	ID                 string   `json:"id,omitempty"`
	Kind               string   `json:"kind"`
	Path               string   `json:"path"`
	Label              string   `json:"label,omitempty"`
	SessionID          string   `json:"session_id,omitempty"` // Legacy projection for older readers.
	SessionIDs         []string `json:"session_ids,omitempty"`
	CreatedBySessionID string   `json:"created_by_session_id,omitempty"`
	ProjectID          string   `json:"project_id"`
	AddedAt            string   `json:"added_at"`
}

type artifactRegistry struct {
	Artifacts []Artifact `json:"artifacts,omitempty"`
}

// ArtifactsRegistryPath returns the durable root-level runtime artifact registry.
func ArtifactsRegistryPath(root string) string {
	return filepath.Join(root, "artifacts.json")
}

// ArtifactsRegistryLockPath returns the root-level artifact registry lock path.
func ArtifactsRegistryLockPath(root string) string {
	return filepath.Join(root, "artifacts.json.lock")
}

// LoadArtifactsGlobal reads the root-level artifact registry.
func LoadArtifactsGlobal(root string) ([]Artifact, error) {
	if root == "" {
		return nil, nil
	}
	if _, err := os.Stat(root); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		return nil, err
	}
	var artifacts []Artifact
	err := withFileLock(ArtifactsRegistryLockPath(root), func() error {
		var err error
		artifacts, err = loadArtifactsGlobalLocked(root)
		return err
	})
	return artifacts, err
}

// UpsertArtifactAt adds an artifact to the registry, or links the session to the
// one already at its path.
func UpsertArtifactAt(root, sessionID string, artifact Artifact) error {
	rawLabel, rawKind := artifact.Label, artifact.Kind
	artifact = normalizeArtifact(artifact)
	if artifact.Path == "" {
		return errors.New("artifact path is required")
	}
	if !filepath.IsAbs(artifact.Path) {
		return fmt.Errorf("artifact path must be absolute: %s", artifact.Path)
	}
	if !IsValidSessionID(sessionID) {
		return fmt.Errorf("invalid session id: %q", sessionID)
	}
	if root == "" {
		return errors.New("no state root resolved")
	}
	return withArtifactsRegistryLock(root, func() error {
		artifacts, err := loadArtifactsGlobalLocked(root)
		if err != nil {
			return err
		}
		for i := range artifacts {
			if artifacts[i].Path != artifact.Path {
				continue
			}
			current := artifacts[i]
			alreadyLinked := artifactHasSession(current, sessionID)
			current.SessionIDs = append(current.SessionIDs, sessionID)
			if alreadyLinked {
				if rawLabel != "" {
					current.Label = rawLabel
				}
				if rawKind != "" {
					current.Kind = rawKind
				}
				if artifact.ProjectID != "" {
					current.ProjectID = artifact.ProjectID
				}
				current.AddedAt = artifact.AddedAt
			}
			current = normalizeArtifact(current)
			artifacts[i] = current
			return writeArtifactsRegistryLocked(root, artifacts)
		}
		artifact.SessionIDs = append(artifact.SessionIDs, sessionID)
		if artifact.CreatedBySessionID == "" {
			artifact.CreatedBySessionID = sessionID
		}
		artifact = normalizeArtifact(artifact)
		artifacts = append(artifacts, artifact)
		return writeArtifactsRegistryLocked(root, artifacts)
	})
}

// RemoveArtifactAt unlinks the artifact at path from the session, dropping it
// once no session is linked.
func RemoveArtifactAt(root, sessionID, path string) (bool, error) {
	if path == "" {
		return false, errors.New("artifact path is required")
	}
	path = filepath.Clean(path)
	if !IsValidSessionID(sessionID) {
		return false, fmt.Errorf("invalid session id: %q", sessionID)
	}
	if root == "" {
		return false, errors.New("no state root resolved")
	}
	removed := false
	err := withArtifactsRegistryLock(root, func() error {
		artifacts, err := loadArtifactsGlobalLocked(root)
		if err != nil {
			return err
		}
		next := make([]Artifact, 0, len(artifacts))
		for _, artifact := range artifacts {
			if artifact.Path != path || !artifactHasSession(artifact, sessionID) {
				next = append(next, artifact)
				continue
			}
			removed = true
			artifact.SessionIDs = removeArtifactSession(artifact.SessionIDs, sessionID)
			artifact.SessionID = ""
			if len(artifact.SessionIDs) != 0 {
				next = append(next, normalizeArtifact(artifact))
			}
		}
		if !removed {
			return nil
		}
		return writeArtifactsRegistryLocked(root, next)
	})
	return removed, err
}

// RemoveArtifactGlobal removes an artifact by path from the root registry.
func RemoveArtifactGlobal(root, path string) (bool, error) {
	if path == "" {
		return false, errors.New("artifact path is required")
	}
	path = filepath.Clean(path)
	if root == "" {
		return false, errors.New("no state root resolved")
	}
	removed := false
	err := withArtifactsRegistryLock(root, func() error {
		artifacts, err := loadArtifactsGlobalLocked(root)
		if err != nil {
			return err
		}
		next := make([]Artifact, 0, len(artifacts))
		for _, artifact := range artifacts {
			if artifact.Path == path {
				removed = true
				continue
			}
			next = append(next, artifact)
		}
		if !removed {
			return nil
		}
		return writeArtifactsRegistryLocked(root, next)
	})
	return removed, err
}

// DeleteArtifactAt removes the registered file and every session link. The
// registry lock keeps deletion ordered with registration and relinking.
func DeleteArtifactAt(root, idOrPath string) (bool, error) {
	if idOrPath == "" {
		return false, errors.New("artifact id or path is required")
	}
	if root == "" {
		return false, errors.New("no state root resolved")
	}
	removed := false
	err := withArtifactsRegistryLock(root, func() error {
		artifacts, err := loadArtifactsGlobalLocked(root)
		if err != nil {
			return err
		}
		target, found := ArtifactByIDOrPath(artifacts, idOrPath)
		if !found {
			return nil
		}
		info, err := os.Lstat(target.Path)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("inspect artifact file: %w", err)
		}
		stagedPath := ""
		if err == nil {
			if !info.Mode().IsRegular() && info.Mode()&os.ModeSymlink == 0 {
				return fmt.Errorf("artifact path is not a file: %s", target.Path)
			}
			temp, err := os.CreateTemp(filepath.Dir(target.Path), ".artifact-delete-*")
			if err != nil {
				return fmt.Errorf("stage artifact deletion: %w", err)
			}
			stagedPath = temp.Name()
			if err := temp.Close(); err != nil {
				_ = os.Remove(stagedPath)
				return fmt.Errorf("close deletion staging file: %w", err)
			}
			if err := os.Rename(target.Path, stagedPath); err != nil {
				_ = os.Remove(stagedPath)
				if !errors.Is(err, os.ErrNotExist) {
					return fmt.Errorf("stage artifact file: %w", err)
				}
				stagedPath = ""
			}
		}
		next := make([]Artifact, 0, len(artifacts)-1)
		for _, artifact := range artifacts {
			if artifact.ID != target.ID {
				next = append(next, artifact)
			}
		}
		if err := writeArtifactsRegistryLocked(root, next); err != nil {
			if stagedPath != "" {
				if restoreErr := os.Rename(stagedPath, target.Path); restoreErr != nil {
					return errors.Join(err, fmt.Errorf("restore artifact file from %s: %w", stagedPath, restoreErr))
				}
			}
			return err
		}
		if stagedPath != "" {
			if err := os.Remove(stagedPath); err != nil {
				// Put the file and its links back, so a reported failure keeps it registered.
				cause := fmt.Errorf("remove staged artifact file %s: %w", stagedPath, err)
				if restoreErr := os.Rename(stagedPath, target.Path); restoreErr != nil {
					return errors.Join(cause, fmt.Errorf("restore artifact file from %s: %w", stagedPath, restoreErr))
				}
				return errors.Join(cause, writeArtifactsRegistryLocked(root, artifacts))
			}
		}
		removed = true
		cleanupManagedArtifactDirectory(root, target)
		return nil
	})
	return removed, err
}

func cleanupManagedArtifactDirectory(root string, artifact Artifact) {
	library := filepath.Join(root, "artifact-files")
	relative, err := filepath.Rel(library, artifact.Path)
	if err != nil || relative == "." || strings.HasPrefix(relative, ".."+string(filepath.Separator)) {
		return
	}
	parts := strings.Split(relative, string(filepath.Separator))
	if len(parts) != 3 || parts[1] != artifact.ID || (parts[0] != "ungrouped" && !strings.HasPrefix(parts[0], "project-")) {
		return
	}
	dir := filepath.Join(library, parts[0], parts[1])
	if err := os.Remove(dir); err != nil {
		return // Keep directories containing any other files.
	}
	_ = os.Remove(filepath.Dir(dir))
	_ = os.Remove(library)
}

func FilterArtifacts(artifacts []Artifact, scope, sessionID, projectID string) []Artifact {
	if scope == ArtifactScopeAll {
		return SortedArtifacts(artifacts)
	}
	if scope == ArtifactScopeProject {
		if projectID == "" {
			return nil
		}
		filtered := make([]Artifact, 0, len(artifacts))
		for _, artifact := range artifacts {
			if artifact.ProjectID == projectID {
				filtered = append(filtered, artifact)
			}
		}
		return SortedArtifacts(filtered)
	}

	filtered := make([]Artifact, 0, len(artifacts))
	for _, artifact := range artifacts {
		if artifactHasSession(artifact, sessionID) {
			filtered = append(filtered, artifact)
		}
	}
	return SortedArtifacts(filtered)
}

func loadArtifactsGlobalLocked(root string) ([]Artifact, error) {
	data, err := os.ReadFile(ArtifactsRegistryPath(root))
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		return nil, err
	}
	var payload artifactRegistry
	if err := json.Unmarshal(data, &payload); err != nil {
		return nil, fmt.Errorf("decode artifacts registry: %w", err)
	}
	return SortedArtifacts(dedupeArtifactsByPath(payload.Artifacts)), nil
}

func withArtifactsRegistryLock(root string, fn func() error) error {
	if err := EnsurePrivateStateRoot(root); err != nil {
		return fmt.Errorf("create state root: %w", err)
	}
	return withFileLock(ArtifactsRegistryLockPath(root), fn)
}

func writeArtifactsRegistryLocked(root string, artifacts []Artifact) error {
	data, err := json.Marshal(artifactRegistry{Artifacts: SortedArtifacts(dedupeArtifactsByPath(artifacts))})
	if err != nil {
		return fmt.Errorf("marshal artifacts registry: %w", err)
	}
	data = append(data, '\n')
	return replaceFile(ArtifactsRegistryPath(root), data, 0o644, "write tmp artifacts registry", "rename artifacts registry")
}

func dedupeArtifactsByPath(artifacts []Artifact) []Artifact {
	byPath := map[string]Artifact{}
	for _, artifact := range artifacts {
		artifact = normalizeArtifact(artifact)
		if artifact.Path == "" {
			continue
		}
		if current, ok := byPath[artifact.Path]; ok {
			artifact = mergeArtifactRecords(current, artifact)
		}
		byPath[artifact.Path] = artifact
	}
	out := make([]Artifact, 0, len(byPath))
	for _, artifact := range byPath {
		out = append(out, artifact)
	}
	return out
}

func mergeArtifactRecords(current, incoming Artifact) Artifact {
	preferred := current
	if artifactNewer(incoming, current) {
		preferred = incoming
	}
	preferred.SessionIDs = append(append([]string(nil), current.SessionIDs...), incoming.SessionIDs...)
	if preferred.CreatedBySessionID == "" {
		preferred.CreatedBySessionID = current.CreatedBySessionID
	}
	if preferred.ID == "" {
		preferred.ID = current.ID
	}
	return normalizeArtifact(preferred)
}

// ArtifactByIDOrPath resolves a registry record by stable ID or canonical path.
func ArtifactByIDOrPath(artifacts []Artifact, value string) (Artifact, bool) {
	path := value
	if filepath.IsAbs(value) {
		path = filepath.Clean(value)
	}
	for _, artifact := range artifacts {
		if artifact.ID == value || artifact.Path == path {
			return artifact, true
		}
	}
	return Artifact{}, false
}

func artifactHasSession(artifact Artifact, sessionID string) bool {
	for _, id := range artifact.SessionIDs {
		if id == sessionID {
			return true
		}
	}
	return artifact.SessionID == sessionID
}

func removeArtifactSession(ids []string, sessionID string) []string {
	next := make([]string, 0, len(ids))
	for _, id := range ids {
		if id != sessionID {
			next = append(next, id)
		}
	}
	return next
}

func artifactNewer(left, right Artifact) bool {
	leftTime, leftOK := parseArtifactTime(left.AddedAt)
	rightTime, rightOK := parseArtifactTime(right.AddedAt)
	if leftOK && rightOK && !leftTime.Equal(rightTime) {
		return leftTime.After(rightTime)
	}
	if left.AddedAt != right.AddedAt {
		return left.AddedAt > right.AddedAt
	}
	return false
}

func SortedArtifacts(artifacts []Artifact) []Artifact {
	if len(artifacts) == 0 {
		return nil
	}
	out := make([]Artifact, 0, len(artifacts))
	for _, artifact := range artifacts {
		artifact = normalizeArtifact(artifact)
		if artifact.Path == "" {
			continue
		}
		out = append(out, artifact)
	}
	sort.SliceStable(out, func(i, j int) bool {
		left, leftOK := parseArtifactTime(out[i].AddedAt)
		right, rightOK := parseArtifactTime(out[j].AddedAt)
		if leftOK && rightOK && !left.Equal(right) {
			return left.After(right)
		}
		if out[i].AddedAt != out[j].AddedAt {
			return out[i].AddedAt > out[j].AddedAt
		}
		return out[i].Path < out[j].Path
	})
	return out
}

func ArtifactMissing(path string) bool {
	if path == "" {
		return true
	}
	_, err := os.Stat(path)
	return err != nil
}

func ArtifactKindForPath(path string) string {
	switch strings.ToLower(filepath.Ext(path)) {
	case ".html", ".htm":
		return ArtifactKindHTML
	case ".md", ".markdown":
		return ArtifactKindMarkdown
	case ".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg":
		return ArtifactKindImage
	default:
		return ArtifactKindHTML
	}
}

func normalizeArtifact(artifact Artifact) Artifact {
	if artifact.Path != "" {
		artifact.Path = filepath.Clean(artifact.Path)
		if artifact.ID == "" {
			sum := sha256.Sum256([]byte(artifact.Path))
			artifact.ID = fmt.Sprintf("art-%x", sum[:12])
		}
	}
	artifact.Kind = strings.ToLower(strings.TrimSpace(artifact.Kind))
	if artifact.Kind == "" {
		artifact.Kind = ArtifactKindForPath(artifact.Path)
	}
	if artifact.Label == "" && artifact.Path != "" {
		artifact.Label = filepath.Base(artifact.Path)
	}
	if artifact.AddedAt == "" {
		artifact.AddedAt = time.Now().UTC().Format(time.RFC3339Nano)
	}
	if artifact.CreatedBySessionID == "" && artifact.SessionID != "" {
		artifact.CreatedBySessionID = artifact.SessionID
	}
	ids := append([]string(nil), artifact.SessionIDs...)
	if artifact.SessionID != "" {
		ids = append(ids, artifact.SessionID)
	}
	sort.Strings(ids)
	ids = slices.Compact(ids)
	artifact.SessionIDs = ids
	artifact.SessionID = ""
	if len(ids) > 0 {
		artifact.SessionID = ids[0]
	}
	return artifact
}

func parseArtifactTime(raw string) (time.Time, bool) {
	if raw == "" {
		return time.Time{}, false
	}
	t, err := time.Parse(time.RFC3339Nano, raw)
	return t, err == nil
}
