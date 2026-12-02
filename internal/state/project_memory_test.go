//go:build linux || darwin

package state

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const projectMemoryTestProject = "/example/workspace/example-app/.git"

func TestProjectMemoryStoreRoundTrip(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name string
		note string
	}{
		{name: "plain text", note: "Prefer table-driven tests."},
		{name: "markdown with tabs, breaks and unicode", note: "# Notes\n\n\t- indented item\r\n- café ✓\n"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			store := NewProjectMemoryStore(root)

			if err := store.Write(projectMemoryTestProject, tc.note); err != nil {
				t.Fatalf("Write: %v", err)
			}
			got, err := store.Read(projectMemoryTestProject)
			if err != nil {
				t.Fatalf("Read: %v", err)
			}
			if got != tc.note {
				t.Fatalf("Read = %q, want %q", got, tc.note)
			}

			wantDir := filepath.Join(root, ProjectMemoryDir, ProjectStorageKey(projectMemoryTestProject))
			if dir := store.Dir(projectMemoryTestProject); dir != wantDir {
				t.Fatalf("Dir = %q, want %q", dir, wantDir)
			}
			raw, err := os.ReadFile(filepath.Join(wantDir, ProjectMemoryNoteFile))
			if err != nil {
				t.Fatalf("read note file: %v", err)
			}
			if string(raw) != tc.note {
				t.Fatalf("note file = %q, want the note exactly as written", raw)
			}
			meta, err := os.ReadFile(filepath.Join(wantDir, ProjectMemoryMetaFile))
			if err != nil {
				t.Fatalf("read project metadata: %v", err)
			}
			if !strings.Contains(string(meta), `"project_id": "`+projectMemoryTestProject+`"`) {
				t.Fatalf("project metadata = %s, want the project ID so the directory maps back", meta)
			}
			if _, err := os.Stat(filepath.Join(wantDir, projectMemoryLockFile)); err != nil {
				t.Fatalf("lock file: %v", err)
			}
		})
	}
}

func TestProjectMemoryNoteLimit(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name    string
		size    int
		wantErr error
	}{
		{name: "exactly the limit is stored", size: ProjectMemoryNoteLimit},
		{name: "one byte over the limit is rejected", size: ProjectMemoryNoteLimit + 1, wantErr: ErrProjectMemoryTooLarge},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := NewProjectMemoryStore(t.TempDir())
			note := strings.Repeat("a", tc.size)

			err := store.Write(projectMemoryTestProject, note)
			if tc.wantErr == nil {
				if err != nil {
					t.Fatalf("Write at the limit: %v", err)
				}
				if got, _ := store.Read(projectMemoryTestProject); got != note {
					t.Fatalf("Read at the limit returned %d bytes, want %d", len(got), len(note))
				}
				return
			}
			if !errors.Is(err, tc.wantErr) {
				t.Fatalf("Write over the limit error = %v, want %v", err, tc.wantErr)
			}
			if !strings.Contains(err.Error(), "limit is 8192 bytes") {
				t.Fatalf("error %q does not name the limit", err)
			}
		})
	}

	t.Run("a rejected write keeps the stored note", func(t *testing.T) {
		t.Parallel()
		store := NewProjectMemoryStore(t.TempDir())
		if err := store.Write(projectMemoryTestProject, "kept"); err != nil {
			t.Fatalf("Write: %v", err)
		}
		if err := store.Write(projectMemoryTestProject, strings.Repeat("a", ProjectMemoryNoteLimit+1)); !errors.Is(err, ErrProjectMemoryTooLarge) {
			t.Fatalf("oversized Write error = %v, want ErrProjectMemoryTooLarge", err)
		}
		if got, _ := store.Read(projectMemoryTestProject); got != "kept" {
			t.Fatalf("Read after rejected write = %q, want %q", got, "kept")
		}
	})

	t.Run("a file grown past the limit by hand is an error on read", func(t *testing.T) {
		t.Parallel()
		store := NewProjectMemoryStore(t.TempDir())
		if err := store.Write(projectMemoryTestProject, "short"); err != nil {
			t.Fatalf("Write: %v", err)
		}
		path := filepath.Join(store.Dir(projectMemoryTestProject), ProjectMemoryNoteFile)
		if err := os.WriteFile(path, []byte(strings.Repeat("a", ProjectMemoryNoteLimit+1)), 0o600); err != nil {
			t.Fatalf("grow note file: %v", err)
		}
		if _, err := store.Read(projectMemoryTestProject); !errors.Is(err, ErrProjectMemoryTooLarge) {
			t.Fatalf("Read of an oversized file error = %v, want ErrProjectMemoryTooLarge", err)
		}
	})
}

func TestProjectMemoryClear(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name     string
		clearing string
	}{
		{name: "empty write", clearing: ""},
		{name: "blank write", clearing: " \n\t\r\n"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := NewProjectMemoryStore(t.TempDir())
			if err := store.Write(projectMemoryTestProject, "to be cleared"); err != nil {
				t.Fatalf("Write: %v", err)
			}
			if err := store.Write(projectMemoryTestProject, tc.clearing); err != nil {
				t.Fatalf("clearing Write: %v", err)
			}
			if got, err := store.Read(projectMemoryTestProject); err != nil || got != "" {
				t.Fatalf("Read after clear = %q, %v; want empty", got, err)
			}
			dir := store.Dir(projectMemoryTestProject)
			if _, err := os.Stat(filepath.Join(dir, ProjectMemoryNoteFile)); !os.IsNotExist(err) {
				t.Fatalf("note file after clear: err = %v, want it removed", err)
			}
			if _, err := os.Stat(filepath.Join(dir, ProjectMemoryMetaFile)); err != nil {
				t.Fatalf("metadata after clear: %v; the directory must keep its project mapping", err)
			}
		})
	}

	t.Run("clearing a project with no note creates nothing", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		store := NewProjectMemoryStore(root)
		if err := store.Write(projectMemoryTestProject, " "); err != nil {
			t.Fatalf("clearing Write: %v", err)
		}
		if _, err := os.Stat(filepath.Join(root, ProjectMemoryDir)); !os.IsNotExist(err) {
			t.Fatalf("memory directory after clearing an empty project: err = %v, want none", err)
		}
	})
}

func TestProjectMemoryRejectsControlCharacters(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name    string
		note    string
		wantErr bool
	}{
		{name: "tab, line feed and carriage return are kept", note: "a\tb\nc\r\n"},
		{name: "escape sequence", note: "colour \x1b[31mred", wantErr: true},
		{name: "NUL byte", note: "a\x00b", wantErr: true},
		{name: "delete", note: "a\x7fb", wantErr: true},
		{name: "invalid UTF-8", note: "bad \xff byte", wantErr: true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := NewProjectMemoryStore(t.TempDir())
			err := store.Write(projectMemoryTestProject, tc.note)
			if !tc.wantErr {
				if err != nil {
					t.Fatalf("Write: %v", err)
				}
				if got, _ := store.Read(projectMemoryTestProject); got != tc.note {
					t.Fatalf("Read = %q, want %q", got, tc.note)
				}
				return
			}
			if !errors.Is(err, ErrProjectMemoryInvalid) {
				t.Fatalf("Write error = %v, want ErrProjectMemoryInvalid", err)
			}
			if got, _ := store.Read(projectMemoryTestProject); got != "" {
				t.Fatalf("Read after rejected note = %q, want nothing stored", got)
			}
		})
	}
}

func TestProjectMemoryWorktreesShareOneNote(t *testing.T) {
	t.Parallel()

	fx := newProjectFixture(t)
	root := t.TempDir()
	store := NewProjectMemoryStore(root)
	repoID := ProjectIDAt(root, fx.toolRepo)
	worktreeID := ProjectIDAt(root, fx.worktree)
	if repoID == "" || worktreeID != repoID {
		t.Fatalf("project IDs: repo %q, worktree %q; want one shared ID", repoID, worktreeID)
	}

	if err := store.Write(repoID, "written from the checkout"); err != nil {
		t.Fatalf("Write: %v", err)
	}
	got, err := store.Read(worktreeID)
	if err != nil {
		t.Fatalf("Read via the worktree: %v", err)
	}
	if got != "written from the checkout" {
		t.Fatalf("worktree read = %q, want the checkout's note", got)
	}
}

func TestProjectMemoryFolderProjects(t *testing.T) {
	t.Parallel()

	fx := newProjectFixture(t)
	root := t.TempDir()
	projectID, folder, err := ProjectIDForFolder(fx.scratch)
	if err != nil {
		t.Fatalf("ProjectIDForFolder: %v", err)
	}
	if err := NewProjectStore(root).Update(func(reg *ProjectRegistry) error {
		reg.SetPath(projectID, folder)
		return nil
	}); err != nil {
		t.Fatalf("add folder project: %v", err)
	}
	store := NewProjectMemoryStore(root)

	nested := filepath.Join(fx.scratch, "notes")
	mustMkdir(t, nested)
	if got := ProjectIDAt(root, nested); got != projectID {
		t.Fatalf("ProjectIDAt(nested folder) = %q, want the added folder %q", got, projectID)
	}
	if err := store.Write(projectID, "scratch folder note"); err != nil {
		t.Fatalf("Write: %v", err)
	}
	if got, err := store.Read(ProjectIDAt(root, nested)); err != nil || got != "scratch folder note" {
		t.Fatalf("Read via a folder under the project = %q, %v; want the folder's note", got, err)
	}
	meta, err := os.ReadFile(filepath.Join(store.Dir(projectID), ProjectMemoryMetaFile))
	if err != nil {
		t.Fatalf("read metadata: %v", err)
	}
	if !strings.Contains(string(meta), projectID) {
		t.Fatalf("metadata = %s, want the folder's project ID", meta)
	}

	ungrouped := ProjectIDAt(root, fx.home)
	if ungrouped != "" {
		t.Fatalf("ProjectIDAt(ungrouped) = %q, want none", ungrouped)
	}
	if got, err := store.Read(ungrouped); err != nil || got != "" {
		t.Fatalf("Read(no project) = %q, %v; want an empty note", got, err)
	}
}

func TestProjectMemoryNeedsAProjectID(t *testing.T) {
	t.Parallel()

	store := NewProjectMemoryStore(t.TempDir())
	if err := store.Write("", "a note"); err == nil {
		t.Fatal("Write with no project ID succeeded, want an error")
	}
	if got, err := store.Read(""); err != nil || got != "" {
		t.Fatalf("Read with no project ID = %q, %v; want an empty note", got, err)
	}
}

func TestProjectStorageKey(t *testing.T) {
	t.Parallel()

	projectIDs := []string{"/example/workspace/example-app/.git", "/example/workspace/scratch"}
	seen := make(map[string]string, len(projectIDs))
	for _, projectID := range projectIDs {
		key := ProjectStorageKey(projectID)
		if !strings.HasPrefix(key, "project-") || len(key) != len("project-")+16 {
			t.Fatalf("ProjectStorageKey(%q) = %q, want project- and 16 hex digits", projectID, key)
		}
		if key != ProjectStorageKey(projectID) {
			t.Fatalf("ProjectStorageKey is not stable for %q", projectID)
		}
		if other, dup := seen[key]; dup {
			t.Fatalf("keys for %q and %q collide", projectID, other)
		}
		seen[key] = projectID
	}
}
