//go:build linux || darwin

package state

import (
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const instructionsTestProject = "/example/workspace/example-app/.git"

func TestInstructionsStoreRoundTripAndLayout(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	store := NewInstructionsStore(root)
	key := ProjectStorageKey(instructionsTestProject)

	if text, exists, err := store.Read("master", ""); err != nil || exists || text != "" {
		t.Fatalf("Read with no file = %q, %t, %v; want blank, missing, no error", text, exists, err)
	}
	if err := store.Write("master", "", "General master text.\n\t- café ✓\r\n"); err != nil {
		t.Fatalf("Write general: %v", err)
	}
	if err := store.Write("shared", instructionsTestProject, "Project text."); err != nil {
		t.Fatalf("Write project: %v", err)
	}

	for _, tc := range []struct {
		role, project, want, path string
	}{
		{"master", "", "General master text.\n\t- café ✓\r\n", filepath.Join(root, InstructionsDir, "master.md")},
		{"shared", instructionsTestProject, "Project text.", filepath.Join(root, InstructionsDir, key, "shared.md")},
	} {
		got, exists, err := store.Read(tc.role, tc.project)
		if err != nil || !exists || got != tc.want {
			t.Fatalf("Read(%s, %q) = %q, %t, %v; want %q", tc.role, tc.project, got, exists, err, tc.want)
		}
		if path := store.Path(tc.role, tc.project); path != tc.path {
			t.Fatalf("Path(%s, %q) = %q, want %q", tc.role, tc.project, path, tc.path)
		}
		info, err := os.Stat(tc.path)
		if err != nil || info.Mode().Perm() != 0o600 {
			t.Fatalf("stat %s = %v, %v; want a private file", tc.path, info, err)
		}
	}
	// The other role and the other scope stay empty.
	if _, exists, _ := store.Read("worker", ""); exists {
		t.Fatal("a worker general file appeared")
	}
	if _, exists, _ := store.Read("shared", ""); exists {
		t.Fatal("a general shared file appeared")
	}
	if !store.Exists("master", "") || !store.Exists("shared", instructionsTestProject) || store.Exists("worker", "") {
		t.Fatal("Exists disagrees with the files")
	}
	// The project directory maps back to the project, as project memory's does.
	raw, err := os.ReadFile(filepath.Join(root, InstructionsDir, key, InstructionsMetaFile))
	if err != nil {
		t.Fatalf("read project.json: %v", err)
	}
	var meta struct {
		ProjectID string `json:"project_id"`
	}
	if err := json.Unmarshal(raw, &meta); err != nil || meta.ProjectID != instructionsTestProject {
		t.Fatalf("project.json = %s (%v), want the project ID", raw, err)
	}
	for _, dir := range []string{filepath.Join(root, InstructionsDir), filepath.Join(root, InstructionsDir, key)} {
		if info, err := os.Stat(dir); err != nil || info.Mode().Perm() != 0o700 {
			t.Fatalf("stat %s = %v, %v; want a private directory", dir, info, err)
		}
	}
	// Instructions do not touch the memory directory.
	if _, err := os.Stat(filepath.Join(root, "memory")); !os.IsNotExist(err) {
		t.Fatalf("instructions created the memory directory: %v", err)
	}
}

func TestInstructionsStoreBlankText(t *testing.T) {
	t.Parallel()

	store := NewInstructionsStore(t.TempDir())
	// Blank text in a slot with a default replaces the default with nothing, so the file stays.
	if err := store.Write("master", "", " \n"); err != nil {
		t.Fatal(err)
	}
	if text, exists, err := store.Read("master", ""); err != nil || !exists || text != " \n" {
		t.Fatalf("blank general file = %q, %t, %v; want it stored", text, exists, err)
	}
	// Blank text anywhere else clears the slot.
	if err := store.Write("shared", "", "General."); err != nil {
		t.Fatal(err)
	}
	if err := store.Write("shared", "", " "); err != nil {
		t.Fatal(err)
	}
	if store.Exists("shared", "") {
		t.Fatal("blank general shared text left the file")
	}
	if err := store.Write("shared", instructionsTestProject, "Project text."); err != nil {
		t.Fatal(err)
	}
	if err := store.Write("shared", instructionsTestProject, "\n\t "); err != nil {
		t.Fatal(err)
	}
	if store.Exists("shared", instructionsTestProject) {
		t.Fatal("blank project text left the file")
	}
	if !DefaultedInstructionSlot("master", "") || !DefaultedInstructionSlot("worker", "") || DefaultedInstructionSlot("shared", "") || DefaultedInstructionSlot("master", instructionsTestProject) {
		t.Fatal("only the general master and worker slots have a default")
	}
	// Clearing a project that has no directory creates nothing.
	empty := NewInstructionsStore(t.TempDir())
	if err := empty.Write("shared", instructionsTestProject, ""); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(empty.base()); !os.IsNotExist(err) {
		t.Fatalf("clearing a missing project created %s", empty.base())
	}
}

func TestInstructionsStoreReset(t *testing.T) {
	t.Parallel()

	store := NewInstructionsStore(t.TempDir())
	if err := store.Reset("master", ""); err != nil {
		t.Fatalf("Reset with nothing saved: %v", err)
	}
	if err := store.Write("master", "", "Text."); err != nil {
		t.Fatal(err)
	}
	if err := store.Write("worker", "", "Text."); err != nil {
		t.Fatal(err)
	}
	if err := store.Reset("master", ""); err != nil {
		t.Fatalf("Reset(master): %v", err)
	}
	if store.Exists("master", "") || !store.Exists("worker", "") {
		t.Fatal("Reset(master) must remove only that role's file")
	}
	// A project's one slot is reset on its own, and leaves the general shared file.
	if err := store.Write("shared", "", "General."); err != nil {
		t.Fatal(err)
	}
	if err := store.Write("shared", instructionsTestProject, "Project."); err != nil {
		t.Fatal(err)
	}
	if err := store.Reset("shared", instructionsTestProject); err != nil {
		t.Fatalf("Reset(shared, project): %v", err)
	}
	if store.Exists("shared", instructionsTestProject) || !store.Exists("shared", "") {
		t.Fatal("Reset(shared, project) must remove only the project's file")
	}
}

func TestInstructionsProjectHasOneSlot(t *testing.T) {
	t.Parallel()

	store := NewInstructionsStore(t.TempDir())
	for _, audience := range []string{"master", "worker"} {
		if _, err := ParseInstructionSlot(audience, instructionsTestProject); !errors.Is(err, ErrInstructionsProjectSlot) {
			t.Fatalf("ParseInstructionSlot(%s, project) error = %v, want the one-slot refusal", audience, err)
		}
		if _, err := ParseInstructionSlot(audience, ""); err != nil {
			t.Fatalf("ParseInstructionSlot(%s, general): %v", audience, err)
		}
		if err := store.Write(audience, instructionsTestProject, "Text."); !errors.Is(err, ErrInstructionsProjectSlot) {
			t.Fatalf("Write(%s, project) error = %v, want the one-slot refusal", audience, err)
		}
		if _, err := store.WriteIfRev(audience, instructionsTestProject, "Text.", ""); !errors.Is(err, ErrInstructionsProjectSlot) {
			t.Fatalf("WriteIfRev(%s, project) error = %v, want the one-slot refusal", audience, err)
		}
		if _, _, err := store.Read(audience, instructionsTestProject); !errors.Is(err, ErrInstructionsProjectSlot) {
			t.Fatalf("Read(%s, project) error = %v, want the one-slot refusal", audience, err)
		}
		if err := store.Reset(audience, instructionsTestProject); !errors.Is(err, ErrInstructionsProjectSlot) {
			t.Fatalf("Reset(%s, project) error = %v, want the one-slot refusal", audience, err)
		}
		if store.Exists(audience, instructionsTestProject) || store.Rev(audience, instructionsTestProject) != "" {
			t.Fatalf("a project %s slot exists", audience)
		}
	}
	if _, err := ParseInstructionSlot("shared", instructionsTestProject); err != nil {
		t.Fatalf("ParseInstructionSlot(shared, project): %v", err)
	}
	if _, err := os.Stat(store.base()); !os.IsNotExist(err) {
		t.Fatalf("a refused write created %s", store.base())
	}
}

func TestInstructionsValidation(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name    string
		text    string
		wantErr error
	}{
		{name: "limit exactly", text: strings.Repeat("a", InstructionsLimit)},
		{name: "one byte over the limit", text: strings.Repeat("a", InstructionsLimit+1), wantErr: ErrInstructionsTooLarge},
		{name: "invalid UTF-8", text: "bad \xff text", wantErr: ErrInstructionsInvalid},
		{name: "NUL", text: "bad \x00 text", wantErr: ErrInstructionsInvalid},
		{name: "escape", text: "bad \x1b[0m text", wantErr: ErrInstructionsInvalid},
		{name: "delete", text: "bad \x7f text", wantErr: ErrInstructionsInvalid},
		{name: "tabs and line breaks are fine", text: "a\tb\nc\r\n"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			if err := ValidateInstructions(tt.text); !errors.Is(err, tt.wantErr) {
				t.Fatalf("ValidateInstructions = %v, want %v", err, tt.wantErr)
			}
			store := NewInstructionsStore(t.TempDir())
			err := store.Write("worker", "", tt.text)
			if !errors.Is(err, tt.wantErr) {
				t.Fatalf("Write = %v, want %v", err, tt.wantErr)
			}
			if tt.wantErr != nil && store.Exists("worker", "") {
				t.Fatal("a rejected write left a file")
			}
		})
	}
}

func TestInstructionsStoreReadRejectsDamagedFiles(t *testing.T) {
	t.Parallel()

	store := NewInstructionsStore(t.TempDir())
	if err := os.MkdirAll(store.base(), 0o700); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name    string
		content string
		wantErr error
	}{
		{"oversized", strings.Repeat("a", InstructionsLimit+1), ErrInstructionsTooLarge},
		{"control character", "bad \x00", ErrInstructionsInvalid},
	} {
		if err := os.WriteFile(store.Path("master", ""), []byte(tc.content), 0o600); err != nil {
			t.Fatal(err)
		}
		_, exists, err := store.Read("master", "")
		if !errors.Is(err, tc.wantErr) || exists || !strings.Contains(err.Error(), "master.md") {
			t.Fatalf("%s: Read = %t, %v; want %v naming the file", tc.name, exists, err, tc.wantErr)
		}
	}
}

func TestInstructionsAudiences(t *testing.T) {
	t.Parallel()

	for _, role := range InstructionAudiences() {
		if got, err := ParseInstructionAudience(role); err != nil || got != role {
			t.Fatalf("ParseInstructionAudience(%q) = %q, %v", role, got, err)
		}
	}
	for _, role := range []string{"", "shell", "Master", "reviewer", "../master", "project"} {
		if _, err := ParseInstructionAudience(role); !errors.Is(err, ErrInstructionAudience) {
			t.Fatalf("ParseInstructionAudience(%q) = %v, want ErrInstructionAudience", role, err)
		}
	}
	store := NewInstructionsStore(t.TempDir())
	if err := store.Write("../escape", "", "x"); !errors.Is(err, ErrInstructionAudience) {
		t.Fatalf("Write with a path-like role = %v, want ErrInstructionAudience", err)
	}
	if _, _, err := store.Read("shell", ""); !errors.Is(err, ErrInstructionAudience) {
		t.Fatalf("Read with an unknown role = %v", err)
	}
	if err := store.Reset("shell", ""); !errors.Is(err, ErrInstructionAudience) {
		t.Fatalf("Reset with an unknown role = %v", err)
	}
}

func TestMigrateMemoryMovesNotesAndDropsSwitches(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	key := ProjectStorageKey(instructionsTestProject)
	oldDir := filepath.Join(root, "memory", key)
	if err := os.MkdirAll(oldDir, 0o700); err != nil {
		t.Fatal(err)
	}
	const meta = "{\n  \"project_id\": \"" + instructionsTestProject + "\"\n}\n"
	for name, content := range map[string]string{
		filepath.Join(root, "memory", "settings.json"): `{"enabled":false}`,
		filepath.Join(root, "memory", ".lock"):         "",
		filepath.Join(oldDir, "note.md"):               "Prefer table-driven tests.\n",
		filepath.Join(oldDir, "project.json"):          meta,
		filepath.Join(oldDir, ".lock"):                 "",
	} {
		if err := os.WriteFile(name, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
	}

	var log strings.Builder
	if err := MigrateMemory(root, &log); err != nil {
		t.Fatalf("MigrateMemory: %v", err)
	}
	store := NewInstructionsStore(root)
	if text, exists, err := store.Read("shared", instructionsTestProject); err != nil || !exists || text != "Prefer table-driven tests.\n" {
		t.Fatalf("migrated shared slot = %q, %t, %v", text, exists, err)
	}
	raw, err := os.ReadFile(filepath.Join(root, InstructionsDir, key, InstructionsMetaFile))
	if err != nil || string(raw) != meta {
		t.Fatalf("migrated project.json = %q, %v", raw, err)
	}
	if _, err := os.Stat(filepath.Join(root, "memory")); !os.IsNotExist(err) {
		t.Fatalf("the memory directory is still there: %v", err)
	}
	if !strings.Contains(log.String(), "moved the project memory note") || !strings.Contains(log.String(), "dropped the memory switches") {
		t.Fatalf("log = %q, want the move and the dropped switches", log.String())
	}
	// A second run finds nothing and says nothing.
	log.Reset()
	if err := MigrateMemory(root, &log); err != nil || log.Len() != 0 {
		t.Fatalf("second MigrateMemory = %v, log %q; want a quiet no-op", err, log.String())
	}
}

func TestMigrateMemoryKeepsAnExistingSharedFile(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	key := ProjectStorageKey(instructionsTestProject)
	oldDir := filepath.Join(root, "memory", key)
	if err := os.MkdirAll(oldDir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(oldDir, "note.md"), []byte("Old note."), 0o600); err != nil {
		t.Fatal(err)
	}
	store := NewInstructionsStore(root)
	if err := store.Write("shared", instructionsTestProject, "Newer instructions."); err != nil {
		t.Fatal(err)
	}
	var log strings.Builder
	if err := MigrateMemory(root, &log); err != nil {
		t.Fatalf("MigrateMemory: %v", err)
	}
	if text, _, _ := store.Read("shared", instructionsTestProject); text != "Newer instructions." {
		t.Fatalf("shared slot = %q, want the existing file kept", text)
	}
	if raw, err := os.ReadFile(filepath.Join(oldDir, "note.md")); err != nil || string(raw) != "Old note." {
		t.Fatalf("old note = %q, %v; want it left in place", raw, err)
	}
	if !strings.Contains(log.String(), "kept the old project memory note") {
		t.Fatalf("log = %q", log.String())
	}
}

func TestMigrateMemoryWithNothingToMove(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	if err := MigrateMemory(root, io.Discard); err != nil {
		t.Fatalf("no memory directory: %v", err)
	}
	// A project directory with no note, and one stray file, are cleaned or left as they are.
	key := ProjectStorageKey(instructionsTestProject)
	dir := filepath.Join(root, "memory", key)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "project.json"), []byte("{}"), 0o600); err != nil {
		t.Fatal(err)
	}
	stray := filepath.Join(root, "memory", "notes-from-the-user.txt")
	if err := os.WriteFile(stray, []byte("keep"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := MigrateMemory(root, io.Discard); err != nil {
		t.Fatalf("MigrateMemory: %v", err)
	}
	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		t.Fatal("the empty project directory was not removed")
	}
	if _, err := os.Stat(stray); err != nil {
		t.Fatalf("an unrecognised file was removed: %v", err)
	}
	if _, err := os.Stat(filepath.Join(root, InstructionsDir)); !os.IsNotExist(err) {
		t.Fatal("a migration with no note created the instructions directory")
	}
}

func TestInstructionsRevIsAStableContentHash(t *testing.T) {
	t.Parallel()

	store := NewInstructionsStore(t.TempDir())
	if rev := store.Rev("shared", ""); rev != "" {
		t.Fatalf("Rev with no file = %q, want blank", rev)
	}
	if err := store.Write("shared", "", "Same text.\n"); err != nil {
		t.Fatal(err)
	}
	rev := store.Rev("shared", "")
	if len(rev) != 16 || rev != InstructionsRevOf([]byte("Same text.\n")) {
		t.Fatalf("Rev = %q, want the 16-digit hash of the file's bytes", rev)
	}
	if again := store.Rev("shared", ""); again != rev {
		t.Fatalf("Rev changed with the file: %q then %q", rev, again)
	}
	text, exists, readRev, err := store.ReadWithRev("shared", "")
	if err != nil || !exists || text != "Same text.\n" || readRev != rev {
		t.Fatalf("ReadWithRev = %q, %t, %q, %v; want the text and rev %q", text, exists, readRev, err, rev)
	}
	// Rewriting the same text leaves the rev alone; different text of the same size changes it,
	// which the cache keyed on size, mtime and inode must not hide.
	if err := store.Write("shared", "", "Same text.\n"); err != nil {
		t.Fatal(err)
	}
	if got := store.Rev("shared", ""); got != rev {
		t.Fatalf("Rev after rewriting the same text = %q, want %q", got, rev)
	}
	if err := store.Write("shared", "", "Some text.\n"); err != nil {
		t.Fatal(err)
	}
	if got := store.Rev("shared", ""); got == rev || got != InstructionsRevOf([]byte("Some text.\n")) {
		t.Fatalf("Rev after an edit of equal size = %q, want a new hash", got)
	}
	if err := store.Reset("shared", ""); err != nil {
		t.Fatal(err)
	}
	if got := store.Rev("shared", ""); got != "" {
		t.Fatalf("Rev after a reset = %q, want blank", got)
	}
	if got := store.Rev("reviewer", ""); got != "" {
		t.Fatalf("Rev of an unknown audience = %q, want blank", got)
	}
}

func TestInstructionsWriteIfRev(t *testing.T) {
	t.Parallel()

	store := NewInstructionsStore(t.TempDir())
	readText := func(audience, project string) string {
		t.Helper()
		text, _, err := store.Read(audience, project)
		if err != nil {
			t.Fatal(err)
		}
		return text
	}

	// A file that does not exist has the rev "", so that creates it.
	rev, err := store.WriteIfRev("shared", instructionsTestProject, "First.", "")
	if err != nil || rev != InstructionsRevOf([]byte("First.")) {
		t.Fatalf("create = %q, %v; want the new text's rev", rev, err)
	}
	// Creating again from "" is a conflict: the file exists now.
	if _, err := store.WriteIfRev("shared", instructionsTestProject, "Second.", ""); !errors.Is(err, ErrInstructionsConflict) {
		t.Fatalf("create over an existing file error = %v, want a conflict", err)
	}
	// A stale rev is refused and the file is untouched.
	if _, err := store.WriteIfRev("shared", instructionsTestProject, "Second.", "0000000000000000"); !errors.Is(err, ErrInstructionsConflict) {
		t.Fatalf("stale rev error = %v, want a conflict", err)
	}
	if got := readText("shared", instructionsTestProject); got != "First." {
		t.Fatalf("a refused write changed the file to %q", got)
	}
	// The current rev replaces it.
	next, err := store.WriteIfRev("shared", instructionsTestProject, "Second.", rev)
	if err != nil || next != InstructionsRevOf([]byte("Second.")) || readText("shared", instructionsTestProject) != "Second." {
		t.Fatalf("replace = %q, %v", next, err)
	}

	// Blank text clears a slot without a default, under the same check, and reports rev "".
	if _, err := store.WriteIfRev("shared", instructionsTestProject, " ", rev); !errors.Is(err, ErrInstructionsConflict) {
		t.Fatalf("clear with a stale rev error = %v, want a conflict", err)
	}
	if cleared, err := store.WriteIfRev("shared", instructionsTestProject, " ", next); err != nil || cleared != "" || store.Exists("shared", instructionsTestProject) {
		t.Fatalf("clear = %q, %v, exists %t", cleared, err, store.Exists("shared", instructionsTestProject))
	}
	// Clearing what does not exist needs the rev "".
	missing := NewInstructionsStore(t.TempDir())
	if _, err := missing.WriteIfRev("shared", instructionsTestProject, "", "abc"); !errors.Is(err, ErrInstructionsConflict) {
		t.Fatalf("clear of a missing project with a rev error = %v, want a conflict", err)
	}
	if _, err := missing.WriteIfRev("shared", instructionsTestProject, "", ""); err != nil {
		t.Fatalf("clear of a missing project: %v", err)
	}

	// A general master slot stores blank text, and its default has no file: rev "".
	if blank, err := store.WriteIfRev("master", "", "", ""); err != nil || blank != InstructionsRevOf(nil) || !store.Exists("master", "") {
		t.Fatalf("blank general master = %q, %v", blank, err)
	}

	// The same checks as Write run first and leave the file alone.
	for name, text := range map[string]string{"too large": strings.Repeat("a", InstructionsLimit+1), "control": "bad\x00text", "not utf-8": "bad\xff"} {
		if _, err := store.WriteIfRev("worker", "", text, ""); err == nil || errors.Is(err, ErrInstructionsConflict) {
			t.Fatalf("%s: error = %v, want a validation error", name, err)
		}
	}
	if store.Exists("worker", "") {
		t.Fatal("a refused write created the file")
	}
	if _, err := store.WriteIfRev("reviewer", "", "text", ""); !errors.Is(err, ErrInstructionAudience) {
		t.Fatalf("unknown audience error = %v", err)
	}
}
