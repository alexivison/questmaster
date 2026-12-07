//go:build linux || darwin

package serve

import (
	"context"
	"encoding/json"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

// newDeleteServer returns a server whose tmux inventory lists the running session
// names given, on its one server and on the default probe. The router has no other
// server, so nothing reaches a real tmux.
func newDeleteServer(t *testing.T, running string) (*Server, *state.Store) {
	t.Helper()
	store := state.OpenStore(t.TempDir())
	client := tmux.NewClient(fakeTmuxRunner{sessions: running})
	router := tmuxroute.New(store, map[string]*tmux.Client{"dev_previous": client, "default": client}, func() string { return "dev_previous" }, nil)
	return &Server{Snapshotter: testSnapshotter(store, client, nil), TmuxRouter: router}, store
}

func seedDeleteSession(t *testing.T, store *state.Store, sessionID, cwd string) {
	t.Helper()
	if err := store.Create(state.Manifest{TmuxServer: "dev_previous", SessionID: sessionID, Cwd: cwd}); err != nil {
		t.Fatalf("create session %s: %v", sessionID, err)
	}
}

func deleteProject(t *testing.T, server *Server, id string) (ProjectDeleteResult, error) {
	t.Helper()
	got, err := server.mutateProjectDelete(context.Background(), mutationPayload{ProjectID: id})
	if err != nil {
		return ProjectDeleteResult{}, err
	}
	return got.(ProjectDeleteResult), nil
}

func TestProjectDeleteHidesADiscoveredProjectAndForgetsItsSettings(t *testing.T) {
	t.Parallel()

	server, store := newDeleteServer(t, "")
	repoRoot := resolvedProjectTempDir(t)
	mkProjectFolder(t, filepath.Join(repoRoot, ".git"))
	identity := filepath.Join(repoRoot, ".git")
	if err := state.NewRepoColorStore(store.Root()).Set(identity, "red"); err != nil {
		t.Fatalf("seed color: %v", err)
	}
	if _, err := server.mutateProjectUpdate(mustProjectJSON(t, map[string]any{"project_id": identity, "name": "Dots"})); err != nil {
		t.Fatalf("seed name: %v", err)
	}
	if err := state.NewInstructionsStore(store.Root()).Write("shared", identity, "Keep the API stable."); err != nil {
		t.Fatalf("seed instructions: %v", err)
	}
	if err := state.NewProjectStore(store.Root()).Update(func(reg *state.ProjectRegistry) error {
		reg.Order = []string{identity}
		return nil
	}); err != nil {
		t.Fatalf("seed order: %v", err)
	}
	seedDeleteSession(t, store, "qm-stopped", repoRoot)

	got, err := deleteProject(t, server, identity)
	if err != nil {
		t.Fatalf("delete discovered project: %v", err)
	}
	if want := (ProjectDeleteResult{ProjectID: identity, Deleted: true}); got != want {
		t.Fatalf("delete reply = %#v, want %#v", got, want)
	}

	if _, ok, err := state.NewRepoColorStore(store.Root()).Get(identity); err != nil || ok {
		t.Fatalf("color after delete: ok=%v err=%v, want none", ok, err)
	}
	// The project's instructions are the user's text, so a delete keeps them.
	if text, exists, err := state.NewInstructionsStore(store.Root()).Read("shared", identity); err != nil || !exists || text != "Keep the API stable." {
		t.Fatalf("instructions after delete = %q, %v, %v; want them kept", text, exists, err)
	}
	reg, err := state.NewProjectStore(store.Root()).Load()
	if err != nil {
		t.Fatalf("load registry: %v", err)
	}
	if !reg.IsHidden(identity) || reg.Projects[identity].Name != "" || len(reg.Order) != 0 {
		t.Fatalf("registry after delete = %#v, want hidden, name and order cleared", reg)
	}
	if ids := projectIDs(t, server); len(ids) != 0 {
		t.Fatalf("known projects after delete = %v, want none", ids)
	}
	if _, err := server.mutateProjectUpdate(mustProjectJSON(t, map[string]any{"project_id": identity, "name": "Again"})); err == nil || !strings.Contains(err.Error(), "not found") {
		t.Fatalf("update of a deleted project error = %v, want not found", err)
	}
	if _, err := store.Read("qm-stopped"); err != nil {
		t.Fatalf("session after delete: %v, want it kept", err)
	}
	_, unlisted, err := buildProjectSnapshots(store, state.NewProjectResolver(), nil, nil)
	if err != nil {
		t.Fatalf("build projects: %v", err)
	}
	if len(unlisted) != 0 {
		t.Fatalf("unlisted folders after delete = %#v, want the deleted project's folder left out", unlisted)
	}
}

func TestProjectDeleteRefusesUnknownProjectsAndBadRequests(t *testing.T) {
	t.Parallel()

	server, _ := newDeleteServer(t, "")

	tests := []struct {
		name    string
		id      string
		wantErr string
	}{
		{name: "unknown project", id: "/nowhere", wantErr: "not found"},
		{name: "missing project id", id: "", wantErr: "project_id is required"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, err := deleteProject(t, server, tt.id)
			if err == nil || !strings.Contains(err.Error(), tt.wantErr) {
				t.Fatalf("delete error = %v, want one containing %q", err, tt.wantErr)
			}
		})
	}
}

func TestProjectDeleteRefusesWhileASessionInTheProjectRuns(t *testing.T) {
	t.Parallel()

	server, store := newDeleteServer(t, "qm-running\nqm-elsewhere")
	folder := mkProjectFolder(t, filepath.Join(resolvedProjectTempDir(t), "notes"))
	other := mkProjectFolder(t, filepath.Join(resolvedProjectTempDir(t), "other"))
	addProjectFolder(t, server, folder, "Scratch", "green")
	seedDeleteSession(t, store, "qm-running", folder)
	seedDeleteSession(t, store, "qm-elsewhere", other)

	_, err := deleteProject(t, server, folder)

	if err == nil || !strings.Contains(err.Error(), "stop the 1 running session in this project before deleting it") {
		t.Fatalf("delete error = %v, want the running-session refusal", err)
	}
	if ids := projectIDs(t, server); !reflect.DeepEqual(ids, []string{folder}) {
		t.Fatalf("known projects after refusal = %v, want the project still listed", ids)
	}
	if got := addProjectFolder(t, server, folder, "", "green"); got.Color != "green" {
		t.Fatalf("color after refusal = %q, want green kept", got.Color)
	}
}

func TestProjectDeleteRefusesWhenTheTmuxInventoryIsUnreadable(t *testing.T) {
	t.Parallel()

	store := state.OpenStore(t.TempDir())
	client := tmux.NewClient(fakeTmuxRunner{})
	// No default client: the inventory cannot be checked, so the delete must not hide anything.
	router := tmuxroute.New(store, map[string]*tmux.Client{"dev_previous": client}, func() string { return "dev_previous" }, nil)
	server := &Server{Snapshotter: testSnapshotter(store, client, nil), TmuxRouter: router}
	folder := mkProjectFolder(t, filepath.Join(resolvedProjectTempDir(t), "notes"))
	addProjectFolder(t, server, folder, "", "")

	if _, err := deleteProject(t, server, folder); err == nil || !strings.Contains(err.Error(), "check project sessions") {
		t.Fatalf("delete error = %v, want the inventory refusal", err)
	}
	if ids := projectIDs(t, server); len(ids) != 1 {
		t.Fatalf("known projects after refusal = %v, want the project still listed", ids)
	}
}

func TestProjectAddShowsADeletedFolderAgainWithItsNameAndColorForgotten(t *testing.T) {
	t.Parallel()

	server, store := newDeleteServer(t, "")
	folder := mkProjectFolder(t, filepath.Join(resolvedProjectTempDir(t), "notes"))
	addProjectFolder(t, server, folder, "Scratch", "green")
	seedDeleteSession(t, store, "qm-kept", folder)
	if _, err := deleteProject(t, server, folder); err != nil {
		t.Fatalf("delete added folder: %v", err)
	}
	if ids := projectIDs(t, server); len(ids) != 0 {
		t.Fatalf("known projects after delete = %v, want none", ids)
	}
	_, unlisted, err := buildProjectSnapshots(store, state.NewProjectResolver(), nil, nil)
	if err != nil {
		t.Fatalf("build projects: %v", err)
	}
	if len(unlisted) != 0 {
		t.Fatalf("unlisted folders after delete = %#v, want none", unlisted)
	}

	got := addProjectFolder(t, server, folder, "", "")

	if got.ID != folder || got.Name != "notes" || got.Color != "" {
		t.Fatalf("re-added project = %#v, want the folder back with its name and color forgotten", got)
	}
	if ids := projectIDs(t, server); !reflect.DeepEqual(ids, []string{folder}) {
		t.Fatalf("known projects after re-add = %v, want the folder", ids)
	}
}

func TestProjectDeleteReplyIsAFlatProjectIDAndDeletedFlag(t *testing.T) {
	t.Parallel()

	raw, err := json.Marshal(ProjectDeleteResult{ProjectID: "/example/.git", Deleted: true})
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	if want := `{"project_id":"/example/.git","deleted":true}`; string(raw) != want {
		t.Fatalf("reply JSON = %s, want %s", raw, want)
	}
}
