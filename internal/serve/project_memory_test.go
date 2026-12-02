//go:build linux || darwin

package serve

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

// addMemoryProject adds a known project folder, as the tracker shows it, and
// returns its snapshot.
func addMemoryProject(t *testing.T, server *Server) ProjectSnapshot {
	t.Helper()
	folder := mkProjectFolder(t, filepath.Join(resolvedProjectTempDir(t), "example-app"))
	return addProjectFolder(t, server, folder, "example-app", "")
}

func projectMemoryTestRequest(t *testing.T, method string, data map[string]any) Request {
	t.Helper()
	return Request{ID: json.RawMessage(`"memory-test"`), Method: method, Data: mustProjectJSON(t, data)}
}

func TestProjectMemoryReadReturnsTheNote(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name string
		note string
	}{
		{name: "project with a note", note: "Prefer table-driven tests.\n"},
		{name: "project without a note"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			server, store := newProjectTestServer(t)
			project := addMemoryProject(t, server)
			if err := state.NewProjectMemoryStore(store.Root()).Write(project.ID, tt.note); err != nil {
				t.Fatalf("write note: %v", err)
			}

			resp := server.HandleRequest(t.Context(), projectMemoryTestRequest(t, "project.memory", map[string]any{"project_id": project.ID}))
			if resp.OK == nil || !*resp.OK {
				t.Fatalf("project.memory: %s", resp.Error)
			}
			got, ok := resp.Data.(ProjectMemorySnapshot)
			if !ok {
				t.Fatalf("project.memory data = %T, want ProjectMemorySnapshot", resp.Data)
			}
			want := ProjectMemorySnapshot{ProjectID: project.ID, Note: tt.note, Bytes: len(tt.note), LimitBytes: state.ProjectMemoryNoteLimit}
			if got != want {
				t.Fatalf("project.memory = %+v, want %+v", got, want)
			}
		})
	}
}

func TestProjectMemorySetPersistsNote(t *testing.T) {
	t.Parallel()

	server, store := newProjectTestServer(t)
	project := addMemoryProject(t, server)
	const note = "# Notes\n\n\t- indented item\n- café ✓\n"

	resp := server.HandleRequest(t.Context(), projectMemoryTestRequest(t, "project.memory.set", map[string]any{"project_id": project.ID, "note": note}))
	if resp.OK == nil || !*resp.OK {
		t.Fatalf("project.memory.set: %s", resp.Error)
	}
	got, ok := resp.Data.(ProjectMemorySnapshot)
	if !ok {
		t.Fatalf("project.memory.set data = %T, want ProjectMemorySnapshot", resp.Data)
	}
	want := ProjectMemorySnapshot{ProjectID: project.ID, Note: note, Bytes: len(note), LimitBytes: state.ProjectMemoryNoteLimit}
	if got != want {
		t.Fatalf("project.memory.set = %+v, want %+v", got, want)
	}
	if stored, err := state.NewProjectMemoryStore(store.Root()).Read(project.ID); err != nil || stored != note {
		t.Fatalf("stored note = %q, %v; want the set note", stored, err)
	}
}

func TestProjectMemorySetBlankNoteClears(t *testing.T) {
	t.Parallel()

	server, store := newProjectTestServer(t)
	project := addMemoryProject(t, server)
	if err := state.NewProjectMemoryStore(store.Root()).Write(project.ID, "to be cleared"); err != nil {
		t.Fatalf("write note: %v", err)
	}

	resp := server.HandleRequest(t.Context(), projectMemoryTestRequest(t, "project.memory.set", map[string]any{"project_id": project.ID, "note": " \n\t"}))
	if resp.OK == nil || !*resp.OK {
		t.Fatalf("project.memory.set: %s", resp.Error)
	}
	if got := resp.Data.(ProjectMemorySnapshot); got.Note != "" || got.Bytes != 0 {
		t.Fatalf("project.memory.set after blank = %+v, want no note", got)
	}
	if stored, _ := state.NewProjectMemoryStore(store.Root()).Read(project.ID); stored != "" {
		t.Fatalf("stored note after blank set = %q, want none", stored)
	}
}

func TestProjectMemorySetRejectsInvalidNoteAndKeepsStoredNote(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name    string
		note    string
		wantErr string
	}{
		{name: "over the limit", note: strings.Repeat("a", state.ProjectMemoryNoteLimit+1), wantErr: "too large"},
		{name: "escape sequence", note: "colour \x1b[31mred", wantErr: "not plain text"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			server, store := newProjectTestServer(t)
			project := addMemoryProject(t, server)
			if err := state.NewProjectMemoryStore(store.Root()).Write(project.ID, "kept"); err != nil {
				t.Fatalf("write note: %v", err)
			}

			resp := server.HandleRequest(t.Context(), projectMemoryTestRequest(t, "project.memory.set", map[string]any{"project_id": project.ID, "note": tt.note}))
			if resp.OK == nil || *resp.OK {
				t.Fatalf("project.memory.set accepted an invalid note")
			}
			if !strings.Contains(resp.Error, tt.wantErr) {
				t.Fatalf("project.memory.set error = %q, want it to mention %q", resp.Error, tt.wantErr)
			}
			if stored, _ := state.NewProjectMemoryStore(store.Root()).Read(project.ID); stored != "kept" {
				t.Fatalf("stored note after rejected set = %q, want %q", stored, "kept")
			}
		})
	}
}

func TestProjectMemoryRejectsUnknownProject(t *testing.T) {
	t.Parallel()

	server, store := newProjectTestServer(t)
	const unknown = "/example/workspace/unknown/.git"
	for _, method := range []string{"project.memory", "project.memory.set"} {
		t.Run(method, func(t *testing.T) {
			t.Parallel()
			resp := server.HandleRequest(t.Context(), projectMemoryTestRequest(t, method, map[string]any{"project_id": unknown, "note": "a note"}))
			if resp.OK == nil || *resp.OK {
				t.Fatalf("%s accepted an unknown project", method)
			}
			if !strings.Contains(resp.Error, "not found") {
				t.Fatalf("%s error = %q, want a not-found error", method, resp.Error)
			}
		})
	}
	if _, err := os.Stat(state.NewProjectMemoryStore(store.Root()).Dir(unknown)); !os.IsNotExist(err) {
		t.Fatalf("a note directory was created for an unknown project: %v", err)
	}
}

func TestProjectMemoryRejectsMalformedRequests(t *testing.T) {
	t.Parallel()

	// A set request is decoded by the shared mutation payload first, so its
	// malformed-JSON error names the mutation decoder, as every mutation's does.
	tests := []struct {
		name    string
		method  string
		data    string
		wantErr string
	}{
		{name: "read with malformed JSON", method: "project.memory", data: `{"project_id":`, wantErr: "decode project memory"},
		{name: "set with malformed JSON", method: "project.memory.set", data: `{"project_id":`, wantErr: "decode mutation data"},
		{name: "read with no project ID", method: "project.memory", data: `{"note":"a note"}`, wantErr: "project_id is required"},
		{name: "set with no project ID", method: "project.memory.set", data: `{"note":"a note"}`, wantErr: "project_id is required"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			server, _ := newProjectTestServer(t)
			resp := server.HandleRequest(t.Context(), Request{Method: tt.method, Data: json.RawMessage(tt.data)})
			if resp.OK == nil || *resp.OK {
				t.Fatalf("%s accepted %s", tt.method, tt.data)
			}
			if !strings.Contains(resp.Error, tt.wantErr) {
				t.Fatalf("%s error = %q, want it to mention %q", tt.method, resp.Error, tt.wantErr)
			}
		})
	}
}
