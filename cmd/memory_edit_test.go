package cmd

import (
	"bufio"
	"bytes"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

// rejectedNote is a text the note checks refuse: it holds an escape sequence.
const rejectedNote = "colour \x1b[31mred"

// memoryEditTest is one project with an optional stored note, ready for an edit.
type memoryEditTest struct {
	store *state.Store
	notes *state.ProjectMemoryStore
	id    string
}

func newMemoryEditTest(t *testing.T, stored string) memoryEditTest {
	t.Helper()
	store := setupStore(t)
	id := addMemoryTestFolder(t, store, t.TempDir())
	notes := state.NewProjectMemoryStore(store.Root())
	if stored != "" {
		if err := notes.Write(id, stored); err != nil {
			t.Fatalf("write note: %v", err)
		}
	}
	return memoryEditTest{store: store, notes: notes, id: id}
}

// fakeMemoryEditor stands in for the editor, so no real editor runs. Each run
// records the copy's path, text and permissions, then writes the next entry of
// writes (the last one repeats), deletes the copy when removeCopy is set, or
// changes nothing when writes is empty. The run returns fail.
type fakeMemoryEditor struct {
	t          *testing.T
	writes     []string
	removeCopy bool
	fail       error
	paths      []string
	seen       []string
	filePerms  []os.FileMode
	dirPerms   []os.FileMode
}

func (f *fakeMemoryEditor) run(_ string, path string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		f.t.Fatalf("editor cannot read its copy: %v", err)
	}
	info := mustStat(f.t, path)
	dir := mustStat(f.t, filepath.Dir(path))
	f.paths = append(f.paths, path)
	f.seen = append(f.seen, string(data))
	f.filePerms = append(f.filePerms, info.Mode().Perm())
	f.dirPerms = append(f.dirPerms, dir.Mode().Perm())
	switch {
	case f.removeCopy:
		if err := os.Remove(path); err != nil {
			f.t.Fatalf("remove copy: %v", err)
		}
	case len(f.writes) > 0:
		text := f.writes[0]
		if len(f.writes) > 1 {
			f.writes = f.writes[1:]
		}
		if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
			f.t.Fatalf("write copy: %v", err)
		}
	}
	return f.fail
}

// options returns the edit options that run this fake and answer its questions from in.
func (f *fakeMemoryEditor) options(in string, out io.Writer) memoryEditOptions {
	return memoryEditOptions{editor: "fake-editor", run: f.run, in: bufio.NewReader(strings.NewReader(in)), out: out}
}

func TestResolveMemoryEditor(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name string
		env  map[string]string
		want string
	}{
		{name: "VISUAL wins over EDITOR", env: map[string]string{"VISUAL": "code --wait", "EDITOR": "vim"}, want: "code --wait"},
		{name: "EDITOR when VISUAL is unset", env: map[string]string{"EDITOR": "nano"}, want: "nano"},
		{name: "a blank VISUAL falls through to EDITOR", env: map[string]string{"VISUAL": "  ", "EDITOR": " emacs -nw "}, want: "emacs -nw"},
		{name: "vi when neither is set", env: map[string]string{}, want: "vi"},
		{name: "vi when both are blank", env: map[string]string{"VISUAL": "", "EDITOR": "\t"}, want: "vi"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			got := resolveMemoryEditor(func(name string) string { return tt.env[name] })
			if got != tt.want {
				t.Fatalf("resolveMemoryEditor() = %q, want %q", got, tt.want)
			}
		})
	}
}

func TestEditMemoryNoteSavesTheEditedCopy(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name   string
		stored string
		edited string
		want   string
	}{
		{name: "replaces the stored note", stored: "old note\n", edited: "Prefer table-driven tests.\n", want: "Prefer table-driven tests.\n"},
		{name: "creates a note for a project without one", edited: "New note.\n", want: "New note.\n"},
		{name: "a blank edit clears the note", stored: "old note\n", edited: " \n\t\n", want: ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			m := newMemoryEditTest(t, tt.stored)
			editor := &fakeMemoryEditor{t: t, writes: []string{tt.edited}}

			got, err := editMemoryNote(m.notes, m.id, editor.options("", io.Discard))
			if err != nil {
				t.Fatalf("editMemoryNote: %v", err)
			}
			if got != tt.want {
				t.Fatalf("editMemoryNote() = %q, want %q", got, tt.want)
			}
			if stored := readStoredMemory(t, m.store, m.id); stored != tt.want {
				t.Fatalf("stored note = %q, want %q", stored, tt.want)
			}
			if len(editor.seen) != 1 || editor.seen[0] != tt.stored {
				t.Fatalf("the editor opened %q, want the stored note %q", editor.seen, tt.stored)
			}
			if editor.paths[0] == filepath.Join(m.notes.Dir(m.id), state.ProjectMemoryNoteFile) {
				t.Fatalf("the editor was given the stored note file, want a copy")
			}
			if editor.filePerms[0] != 0o600 || editor.dirPerms[0] != 0o700 {
				t.Fatalf("copy permissions file=%o dir=%o, want 0600 and 0700", editor.filePerms[0], editor.dirPerms[0])
			}
			assertMemoryCopyGone(t, editor.paths[0])
		})
	}
}

func TestEditMemoryNoteLeavesAnUnchangedNoteAlone(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name   string
		stored string
	}{
		{name: "stored note", stored: "kept\n"},
		{name: "no note", stored: ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			m := newMemoryEditTest(t, tt.stored)
			notePath := filepath.Join(m.notes.Dir(m.id), state.ProjectMemoryNoteFile)
			var before os.FileInfo
			if tt.stored != "" {
				before = mustStat(t, notePath)
			}
			editor := &fakeMemoryEditor{t: t} // the editor changes nothing

			got, err := editMemoryNote(m.notes, m.id, editor.options("", io.Discard))
			if err != nil {
				t.Fatalf("editMemoryNote: %v", err)
			}
			if got != tt.stored {
				t.Fatalf("editMemoryNote() = %q, want the stored note %q", got, tt.stored)
			}
			if tt.stored != "" {
				if !os.SameFile(before, mustStat(t, notePath)) {
					t.Fatal("the stored note file was replaced, want it left alone")
				}
			} else if _, err := os.Stat(m.notes.Dir(m.id)); !os.IsNotExist(err) {
				t.Fatalf("an unchanged empty note created %s (stat error %v)", m.notes.Dir(m.id), err)
			}
			assertMemoryCopyGone(t, editor.paths[0])
		})
	}
}

func TestEditMemoryNoteDiscardDropsARejectedEdit(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name string
		text string
	}{
		{name: "escape sequence", text: rejectedNote},
		{name: "over the limit", text: strings.Repeat("a", state.ProjectMemoryNoteLimit+1)},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			m := newMemoryEditTest(t, "kept\n")
			editor := &fakeMemoryEditor{t: t, writes: []string{tt.text}}
			var out bytes.Buffer

			_, err := editMemoryNote(m.notes, m.id, editor.options("d\n", &out))
			if !errors.Is(err, errMemoryEditDiscarded) {
				t.Fatalf("editMemoryNote error = %v, want the discard", err)
			}
			if stored := readStoredMemory(t, m.store, m.id); stored != "kept\n" {
				t.Fatalf("stored note = %q, want the kept note", stored)
			}
			if !strings.Contains(out.String(), "memory note not saved") {
				t.Fatalf("output %q does not say the note was not saved", out.String())
			}
			assertMemoryCopyGone(t, editor.paths[0])
		})
	}
}

func TestEditMemoryNoteReopensARejectedEdit(t *testing.T) {
	t.Parallel()

	const fixed = "Prefer table-driven tests.\n"
	m := newMemoryEditTest(t, "kept\n")
	editor := &fakeMemoryEditor{t: t, writes: []string{rejectedNote, fixed}}

	got, err := editMemoryNote(m.notes, m.id, editor.options("e\n", io.Discard))
	if err != nil {
		t.Fatalf("editMemoryNote: %v", err)
	}
	if got != fixed || readStoredMemory(t, m.store, m.id) != fixed {
		t.Fatalf("editMemoryNote() = %q, want the corrected note saved", got)
	}
	if len(editor.seen) != 2 || editor.seen[1] != rejectedNote {
		t.Fatalf("the reopened editor saw %q, want the rejected text", editor.seen)
	}
	assertMemoryCopyGone(t, editor.paths[0])
}

func TestEditMemoryNoteAsksAgainForAnUnclearAnswer(t *testing.T) {
	t.Parallel()

	m := newMemoryEditTest(t, "kept\n")
	editor := &fakeMemoryEditor{t: t, writes: []string{rejectedNote}}
	var out bytes.Buffer

	_, err := editMemoryNote(m.notes, m.id, editor.options("maybe\nd\n", &out))
	if !errors.Is(err, errMemoryEditDiscarded) {
		t.Fatalf("editMemoryNote error = %v, want the discard after the second answer", err)
	}
	if n := strings.Count(out.String(), "Reopen the editor"); n != 2 {
		t.Fatalf("the question was asked %d times, want 2", n)
	}
	assertMemoryCopyGone(t, editor.paths[0])
}

func TestEditMemoryNoteKeepsTheCopyWhenNoAnswerComes(t *testing.T) {
	t.Parallel()

	m := newMemoryEditTest(t, "kept\n")
	editor := &fakeMemoryEditor{t: t, writes: []string{rejectedNote}}

	_, err := editMemoryNote(m.notes, m.id, editor.options("", io.Discard))
	copyPath := editor.paths[0]
	t.Cleanup(func() { os.RemoveAll(filepath.Dir(copyPath)) })
	if err == nil || !strings.Contains(err.Error(), copyPath) {
		t.Fatalf("editMemoryNote error = %v, want it to name the kept copy %s", err, copyPath)
	}
	if got := readMemoryCopy(t, copyPath); got != rejectedNote {
		t.Fatalf("kept copy = %q, want the rejected text", got)
	}
	if stored := readStoredMemory(t, m.store, m.id); stored != "kept\n" {
		t.Fatalf("stored note = %q, want the kept note", stored)
	}
}

func TestEditMemoryNoteKeepsTheCopyWhenTheEditorFails(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name     string
		writes   []string
		wantKept bool
	}{
		{name: "changed text is kept", writes: []string{"Changed before the editor failed.\n"}, wantKept: true},
		{name: "unchanged copy is removed"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			m := newMemoryEditTest(t, "kept\n")
			editor := &fakeMemoryEditor{t: t, writes: tt.writes, fail: errors.New("exit status 1")}

			_, err := editMemoryNote(m.notes, m.id, editor.options("", io.Discard))
			copyPath := editor.paths[0]
			if err == nil || !strings.Contains(err.Error(), "exit status 1") {
				t.Fatalf("editMemoryNote error = %v, want the editor's failure", err)
			}
			if tt.wantKept {
				t.Cleanup(func() { os.RemoveAll(filepath.Dir(copyPath)) })
				if !strings.Contains(err.Error(), copyPath) {
					t.Fatalf("editMemoryNote error = %v, want it to name the kept copy %s", err, copyPath)
				}
				if got := readMemoryCopy(t, copyPath); got != tt.writes[0] {
					t.Fatalf("kept copy = %q, want the changed text", got)
				}
			} else {
				assertMemoryCopyGone(t, copyPath)
			}
			if stored := readStoredMemory(t, m.store, m.id); stored != "kept\n" {
				t.Fatalf("stored note = %q, want the kept note", stored)
			}
		})
	}
}

func TestEditMemoryNoteNeverClearsOnAVanishedCopy(t *testing.T) {
	t.Parallel()

	m := newMemoryEditTest(t, "kept\n")
	editor := &fakeMemoryEditor{t: t, removeCopy: true}

	_, err := editMemoryNote(m.notes, m.id, editor.options("", io.Discard))
	if err == nil || !strings.Contains(err.Error(), "read memory edit copy") {
		t.Fatalf("editMemoryNote error = %v, want the vanished copy reported", err)
	}
	if stored := readStoredMemory(t, m.store, m.id); stored != "kept\n" {
		t.Fatalf("stored note = %q after the copy vanished, want the kept note", stored)
	}
	assertMemoryCopyGone(t, editor.paths[0])
}

// assertMemoryCopyGone fails when the directory holding an edit's copy is still on disk.
func assertMemoryCopyGone(t *testing.T, copyPath string) {
	t.Helper()
	if _, err := os.Stat(filepath.Dir(copyPath)); !os.IsNotExist(err) {
		t.Fatalf("the edit directory %s is still there (stat error %v)", filepath.Dir(copyPath), err)
	}
}

func readMemoryCopy(t *testing.T, copyPath string) string {
	t.Helper()
	data, err := os.ReadFile(copyPath)
	if err != nil {
		t.Fatalf("read copy %s: %v", copyPath, err)
	}
	return string(data)
}

func mustStat(t *testing.T, path string) os.FileInfo {
	t.Helper()
	info, err := os.Stat(path)
	if err != nil {
		t.Fatalf("stat %s: %v", path, err)
	}
	return info
}
