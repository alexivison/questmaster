package cmd

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newArtifactCmd(store *state.Store, router *tmuxroute.Router) *cobra.Command {
	var sessionFlag string
	cmd := &cobra.Command{
		Use:   "artifact",
		Short: "An artifact is a file shown to the user: create, add, ls, unlink, delete",
	}
	cmd.PersistentFlags().StringVar(&sessionFlag, "session", "", "session ID (defaults to current session)")
	cmd.AddCommand(
		newArtifactCreateCmd(store, router, &sessionFlag),
		newArtifactAddCmd(store, router, &sessionFlag),
		newArtifactListCmd(store, router, &sessionFlag),
		newArtifactUnlinkCmd(store, router, &sessionFlag),
		newArtifactDeleteCmd(store),
	)
	return cmd
}

func newArtifactAddCmd(store *state.Store, router *tmuxroute.Router, sessionFlag *string) *cobra.Command {
	var label string
	var kind string
	cmd := &cobra.Command{
		Use:   "add <id-or-path>",
		Short: "Register an artifact file for the current session",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			sessionID, err := resolveArtifactSession(cmd.Context(), store, router, *sessionFlag)
			if err != nil {
				return err
			}
			sessionID = artifactOwnerSession(store, sessionID)
			root := artifactStateRoot(store)
			artifacts, err := state.LoadArtifactsGlobal(root)
			if err != nil {
				return err
			}
			path := args[0]
			existing, found := state.ArtifactByIDOrPath(artifacts, path)
			if !found && looksLikeArtifactID(path) {
				return fmt.Errorf("artifact %q not found", path)
			}
			if found && existing.ID == path {
				path = existing.Path
			} else {
				path, err = resolveArtifactPath(path)
				if err != nil {
					return err
				}
				existing, found = state.ArtifactByIDOrPath(artifacts, path)
			}
			if found && slices.Contains(existing.SessionIDs, sessionID) && label == "" && kind == "" {
				fmt.Fprintf(cmd.OutOrStdout(), "session\t%s\npath\t%s\n", sessionID, path)
				return nil
			}
			if kind != "" {
				if err := state.ValidateArtifactKind(kind); err != nil {
					return err
				}
			}
			if !found {
				if err := state.ValidateArtifactFile(path); err != nil {
					return err
				}
			}
			projectID := resolveArtifactProjectID(store, sessionID)
			if pathProjectID := state.ProjectIDAt(root, path); pathProjectID != "" {
				projectID = pathProjectID
			}
			if found {
				projectID = existing.ProjectID
			}
			artifact := state.Artifact{
				Kind: kind, Path: path, Label: label, ProjectID: projectID,
				AddedAt: time.Now().UTC().Format(time.RFC3339Nano),
			}
			if err := state.UpsertArtifactAt(root, sessionID, artifact); err != nil {
				return err
			}
			if state.ArtifactMissing(path) {
				fmt.Fprintf(cmd.ErrOrStderr(), "warning: artifact file does not exist yet: %s\n", path)
			}
			fmt.Fprintf(cmd.OutOrStdout(), "session\t%s\npath\t%s\n", sessionID, path)
			return nil
		},
	}
	cmd.Flags().StringVar(&label, "label", "", "display label (defaults to file name)")
	cmd.Flags().StringVar(&kind, "kind", "", "artifact kind override (defaults from file extension)")
	return cmd
}

func looksLikeArtifactID(value string) bool {
	if !strings.HasPrefix(value, "art-") {
		return false
	}
	hex := strings.TrimPrefix(value, "art-")
	if len(hex) != 24 && len(hex) != 32 {
		return false
	}
	for _, c := range hex {
		if c < '0' || c > '9' {
			if c < 'a' || c > 'f' {
				return false
			}
		}
	}
	return true
}

func newArtifactListCmd(store *state.Store, router *tmuxroute.Router, sessionFlag *string) *cobra.Command {
	var scope string
	cmd := &cobra.Command{
		Use:     "ls",
		Aliases: []string{"list"},
		Short:   "List the session's artifacts",
		RunE: func(cmd *cobra.Command, _ []string) error {
			scope, err := normalizeArtifactScope(scope)
			if err != nil {
				return err
			}
			sessionID, projectID, err := resolveArtifactScopeContext(cmd.Context(), store, router, *sessionFlag, scope)
			if err != nil {
				return err
			}
			artifacts, err := loadScopedArtifacts(store, scope, sessionID, projectID)
			if err != nil {
				return err
			}
			for i, artifact := range artifacts {
				status := "ok"
				if state.ArtifactMissing(artifact.Path) {
					status = "missing"
				}
				fmt.Fprintf(cmd.OutOrStdout(), "%d\t%s\t%s\t%s\t%s\t%s\n", i+1, status, artifact.Kind, artifact.Label, artifact.Path, artifact.AddedAt)
			}
			return nil
		},
	}
	cmd.Flags().StringVar(&scope, "scope", state.ArtifactScopeSession, "artifact scope (session, project, all)")
	return cmd
}

func newArtifactUnlinkCmd(store *state.Store, router *tmuxroute.Router, sessionFlag *string) *cobra.Command {
	var scope string
	cmd := &cobra.Command{
		Use:   "unlink <path|index>",
		Short: "Unlink an artifact from the session (the file stays; \"artifact delete\" destroys it)",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			scope, err := normalizeArtifactScope(scope)
			if err != nil {
				return err
			}
			sessionID, projectID, err := resolveArtifactScopeContext(cmd.Context(), store, router, *sessionFlag, scope)
			if err != nil {
				return err
			}
			target, err := resolveArtifactRemoveTarget(store, scope, sessionID, projectID, args[0])
			if err != nil {
				return err
			}
			var removed bool
			root := artifactStateRoot(store)
			if scope == state.ArtifactScopeSession {
				removed, err = state.RemoveArtifactAt(root, sessionID, target.Path)
			} else {
				removed, err = state.RemoveArtifactGlobal(root, target.Path)
			}
			if err != nil {
				return err
			}
			if !removed {
				return artifactNotFoundError(args[0], scope, sessionID)
			}
			fmt.Fprintf(cmd.OutOrStdout(), "session\t%s\nremoved\t%s\n", sessionID, target.Path)
			return nil
		},
	}
	cmd.Flags().StringVar(&scope, "scope", state.ArtifactScopeSession, "artifact scope (session, project, all)")
	return cmd
}

func resolveArtifactSession(ctx context.Context, store *state.Store, router *tmuxroute.Router, sessionFlag string) (string, error) {
	if sessionFlag != "" {
		if !state.IsValidSessionID(sessionFlag) {
			return "", fmt.Errorf("invalid session id %q (expected qm-*)", sessionFlag)
		}
		return sessionFlag, nil
	}
	if name := state.SessionIDFromEnv(); name != "" {
		if !state.IsValidSessionID(name) {
			return "", fmt.Errorf("invalid session id %q (expected qm-*)", name)
		}
		return name, nil
	}
	return discoverSessionRouted(ctx, store, router)
}

// artifactOwnerSession returns the session an artifact is linked to: a worker's
// master, never the worker, so the user finds it where they are talking and it
// outlives the worker. Any other session, or an unreadable manifest, is itself.
func artifactOwnerSession(store *state.Store, sessionID string) string {
	if store == nil || sessionID == "" {
		return sessionID
	}
	m, err := store.Read(sessionID)
	if err != nil {
		return sessionID
	}
	if parent := m.ExtraString("parent_session"); parent != "" && state.IsValidSessionID(parent) {
		return parent
	}
	return sessionID
}

func resolveArtifactScopeContext(ctx context.Context, store *state.Store, router *tmuxroute.Router, sessionFlag, scope string) (string, string, error) {
	if scope == state.ArtifactScopeAll && sessionFlag == "" {
		sessionID := state.SessionIDFromEnv()
		return sessionID, resolveArtifactProjectID(store, sessionID), nil
	}
	sessionID, err := resolveArtifactSession(ctx, store, router, sessionFlag)
	if err != nil {
		return "", "", err
	}
	return sessionID, resolveArtifactProjectID(store, sessionID), nil
}

func resolveArtifactProjectID(store *state.Store, sessionID string) string {
	if store == nil || sessionID == "" {
		return ""
	}
	m, err := store.Read(sessionID)
	if err != nil {
		return ""
	}
	return state.ProjectIDAt(store.Root(), m.Cwd)
}

func artifactStateRoot(store *state.Store) string {
	if store != nil {
		return store.Root()
	}
	return state.StateRoot()
}

func resolveArtifactPath(raw string) (string, error) {
	if raw == "" {
		return "", fmt.Errorf("artifact path is required")
	}
	path := raw
	if !filepath.IsAbs(path) {
		cwd, err := os.Getwd()
		if err != nil {
			return "", fmt.Errorf("resolve cwd: %w", err)
		}
		path = filepath.Join(cwd, path)
	}
	return filepath.Clean(path), nil
}

func loadScopedArtifacts(store *state.Store, scope, sessionID, projectID string) ([]state.Artifact, error) {
	artifacts, err := state.LoadArtifactsGlobal(artifactStateRoot(store))
	if err != nil {
		return nil, err
	}
	return state.FilterArtifacts(artifacts, scope, sessionID, projectID), nil
}

func resolveArtifactRemoveTarget(store *state.Store, scope, sessionID, projectID, raw string) (state.Artifact, error) {
	artifacts, err := loadScopedArtifacts(store, scope, sessionID, projectID)
	if err != nil {
		return state.Artifact{}, err
	}
	if idx, ok := parseArtifactIndex(raw); ok {
		if idx < 1 || idx > len(artifacts) {
			if scope == state.ArtifactScopeSession {
				return state.Artifact{}, fmt.Errorf("artifact index %d out of range for session %s", idx, sessionID)
			}
			return state.Artifact{}, fmt.Errorf("artifact index %d out of range for %s scope", idx, scope)
		}
		return artifacts[idx-1], nil
	}
	path, err := resolveArtifactPath(raw)
	if err != nil {
		return state.Artifact{}, err
	}
	for _, artifact := range artifacts {
		if artifact.Path == path {
			return artifact, nil
		}
	}
	if scope == state.ArtifactScopeSession {
		return state.Artifact{Path: path, SessionID: sessionID}, nil
	}
	return state.Artifact{Path: path}, artifactNotFoundError(raw, scope, sessionID)
}

func normalizeArtifactScope(scope string) (string, error) {
	switch scope {
	case "", state.ArtifactScopeSession:
		return state.ArtifactScopeSession, nil
	case state.ArtifactScopeProject, state.ArtifactScopeAll:
		return scope, nil
	default:
		return "", fmt.Errorf("invalid artifact scope %q (expected session, project, or all)", scope)
	}
}

func artifactNotFoundError(raw, scope, sessionID string) error {
	if scope == state.ArtifactScopeSession {
		return fmt.Errorf("artifact %q not found in session %s", raw, sessionID)
	}
	return fmt.Errorf("artifact %q not found in %s scope", raw, scope)
}

func parseArtifactIndex(raw string) (int, bool) {
	if raw == "" {
		return 0, false
	}
	for _, r := range raw {
		if r < '0' || r > '9' {
			return 0, false
		}
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n < 1 {
		return 0, false
	}
	return n, true
}
