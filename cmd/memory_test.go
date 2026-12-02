package cmd

import (
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

// addMemoryTestFolder adds folder as an added project and returns its ID.
func addMemoryTestFolder(t *testing.T, store *state.Store, folder string) string {
	t.Helper()
	id, resolved, err := state.ProjectIDForFolder(folder)
	if err != nil {
		t.Fatalf("ProjectIDForFolder(%s): %v", folder, err)
	}
	if err := state.NewProjectStore(store.Root()).Update(func(reg *state.ProjectRegistry) error {
		reg.SetPath(id, resolved)
		return nil
	}); err != nil {
		t.Fatalf("add project folder: %v", err)
	}
	return id
}

func decodeMemoryNote(t *testing.T, out string) memoryNoteJSON {
	t.Helper()
	var got memoryNoteJSON
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("decode memory JSON %q: %v", out, err)
	}
	return got
}

func writeMemoryTestFile(t *testing.T, content string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "note.md")
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatalf("write note file: %v", err)
	}
	return path
}

func readStoredMemory(t *testing.T, store *state.Store, id string) string {
	t.Helper()
	note, err := state.NewProjectMemoryStore(store.Root()).Read(id)
	if err != nil {
		t.Fatalf("read stored note: %v", err)
	}
	return note
}

func TestMemoryShowPrintsNoteAsJSON(t *testing.T) {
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
			store := setupStore(t)
			folder := t.TempDir()
			id := addMemoryTestFolder(t, store, folder)
			if err := state.NewProjectMemoryStore(store.Root()).Write(id, tt.note); err != nil {
				t.Fatalf("write note: %v", err)
			}

			got := decodeMemoryNote(t, runCmd(t, store, allPassRunner(), "memory", "show", "--project", folder))
			if got.ProjectID != id || got.Note != tt.note || got.Bytes != len(tt.note) || got.LimitBytes != state.ProjectMemoryNoteLimit {
				t.Fatalf("memory show = %+v, want note %q with %d bytes and limit %d", got, tt.note, len(tt.note), state.ProjectMemoryNoteLimit)
			}
			if got.ProjectPath != filepath.Clean(folder) {
				t.Fatalf("project_path = %q, want %q", got.ProjectPath, filepath.Clean(folder))
			}
		})
	}
}

func TestMemoryShowTextPrintsRawNote(t *testing.T) {
	t.Parallel()

	store := setupStore(t)
	folder := t.TempDir()
	id := addMemoryTestFolder(t, store, folder)
	const note = "# Notes\n\n\t- indented item\r\n- café ✓"
	if err := state.NewProjectMemoryStore(store.Root()).Write(id, note); err != nil {
		t.Fatalf("write note: %v", err)
	}

	if out := runCmd(t, store, allPassRunner(), "memory", "show", "--project", folder, "--text"); out != note {
		t.Fatalf("memory show --text = %q, want the note exactly as stored %q", out, note)
	}
}

func TestMemoryEditStoresNoteFromInput(t *testing.T) {
	t.Parallel()

	const note = "Prefer table-driven tests.\n"
	tests := []struct {
		name     string
		fromFile bool // otherwise the note arrives on stdin through --file -
	}{
		{name: "file", fromFile: true},
		{name: "stdin"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			store := setupStore(t)
			folder := t.TempDir()
			id := addMemoryTestFolder(t, store, folder)

			args := []string{"memory", "edit", "--project", folder}
			var in io.Reader = strings.NewReader("")
			if tt.fromFile {
				args = append(args, "--file", writeMemoryTestFile(t, note))
			} else {
				args = append(args, "--file", "-")
				in = strings.NewReader(note)
			}
			out, err := runCmdInputErr(t, store, allPassRunner(), in, args...)
			if err != nil {
				t.Fatalf("memory edit: %v", err)
			}
			got := decodeMemoryNote(t, out)
			if got.Note != note || got.Bytes != len(note) || got.ProjectID != id {
				t.Fatalf("memory edit printed %+v, want the saved note", got)
			}
			if stored := readStoredMemory(t, store, id); stored != note {
				t.Fatalf("stored note = %q, want %q", stored, note)
			}
		})
	}
}

func TestMemoryEditBlankNoteClearsProject(t *testing.T) {
	t.Parallel()

	store := setupStore(t)
	folder := t.TempDir()
	id := addMemoryTestFolder(t, store, folder)
	if err := state.NewProjectMemoryStore(store.Root()).Write(id, "to be cleared"); err != nil {
		t.Fatalf("write note: %v", err)
	}

	out := runCmd(t, store, allPassRunner(), "memory", "edit", "--project", folder, "--file", writeMemoryTestFile(t, " \n\t\n"))
	if got := decodeMemoryNote(t, out); got.Note != "" || got.Bytes != 0 {
		t.Fatalf("memory edit printed %+v, want an empty note", got)
	}
	if stored := readStoredMemory(t, store, id); stored != "" {
		t.Fatalf("stored note after clear = %q, want none", stored)
	}
}

func TestMemoryEditRejectsInvalidNoteAndKeepsStoredNote(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name    string
		content string
		wantErr error
	}{
		{name: "over the limit", content: strings.Repeat("a", state.ProjectMemoryNoteLimit+1), wantErr: state.ErrProjectMemoryTooLarge},
		{name: "escape sequence", content: "colour \x1b[31mred", wantErr: state.ErrProjectMemoryInvalid},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			store := setupStore(t)
			folder := t.TempDir()
			id := addMemoryTestFolder(t, store, folder)
			if err := state.NewProjectMemoryStore(store.Root()).Write(id, "kept"); err != nil {
				t.Fatalf("write note: %v", err)
			}

			_, err := runCmdErr(t, store, allPassRunner(), "memory", "edit", "--project", folder, "--file", writeMemoryTestFile(t, tt.content))
			if !errors.Is(err, tt.wantErr) {
				t.Fatalf("memory edit error = %v, want %v", err, tt.wantErr)
			}
			if stored := readStoredMemory(t, store, id); stored != "kept" {
				t.Fatalf("stored note after rejected edit = %q, want %q", stored, "kept")
			}
		})
	}
}

func TestMemoryEditRequiresFileFlag(t *testing.T) {
	t.Parallel()

	store := setupStore(t)
	folder := t.TempDir()
	addMemoryTestFolder(t, store, folder)

	_, err := runCmdErr(t, store, allPassRunner(), "memory", "edit", "--project", folder)
	if err == nil || !strings.Contains(err.Error(), "needs --file") {
		t.Fatalf("memory edit without --file error = %v, want a message naming --file", err)
	}
}

func TestMemoryNeedsAProject(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name    string
		project func(t *testing.T) string
		wantErr string
	}{
		{
			name:    "empty project path",
			project: func(*testing.T) string { return "" },
			wantErr: "project path is required",
		},
		{
			name:    "folder outside any project",
			project: func(t *testing.T) string { return t.TempDir() },
			wantErr: "not in a git repo or an added project folder",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			store := setupStore(t)
			_, err := runCmdErr(t, store, allPassRunner(), "memory", "show", "--project", tt.project(t))
			if err == nil || !strings.Contains(err.Error(), tt.wantErr) {
				t.Fatalf("memory show error = %v, want %q", err, tt.wantErr)
			}
		})
	}
}
