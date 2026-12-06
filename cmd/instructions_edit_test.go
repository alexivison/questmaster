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

// rejectedText is a text the text checks refuse: it holds an escape sequence.
const rejectedText = "colour \x1b[31mred"

// instructionsEditTest is one project's shared slot with optional stored text, ready for an edit.
type instructionsEditTest struct {
	files *state.InstructionsStore
	slot  instructionSlot
}

func newInstructionsEditTest(t *testing.T, stored string) instructionsEditTest {
	t.Helper()
	store := setupStore(t)
	files := state.NewInstructionsStore(store.Root())
	slot := instructionSlot{
		audience:  state.InstructionAudienceShared,
		projectID: "/tmp/example-app/.git",
		project:   questProjectMeta{path: "/tmp/example-app"},
	}
	if stored != "" {
		if err := files.Write(slot.audience, slot.projectID, stored); err != nil {
			t.Fatalf("write instructions: %v", err)
		}
	}
	return instructionsEditTest{files: files, slot: slot}
}

// stored returns the text a file holds for the slot.
func (m instructionsEditTest) stored(t *testing.T) string {
	t.Helper()
	text, _, err := m.files.Read(m.slot.audience, m.slot.projectID)
	if err != nil {
		t.Fatalf("read instructions: %v", err)
	}
	return text
}

// path is the slot's file.
func (m instructionsEditTest) path() string {
	return m.files.Path(m.slot.audience, m.slot.projectID)
}

// fakeInstructionsEditor stands in for the editor, so no real editor runs. Each run
// records the copy's path, text and permissions, then writes the next entry of
// writes (the last one repeats), deletes the copy when removeCopy is set, or
// changes nothing when writes is empty. The run returns fail.
type fakeInstructionsEditor struct {
	t          *testing.T
	writes     []string
	removeCopy bool
	fail       error
	paths      []string
	seen       []string
	filePerms  []os.FileMode
	dirPerms   []os.FileMode
}

func (f *fakeInstructionsEditor) run(_ string, path string) error {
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
func (f *fakeInstructionsEditor) options(in string, out io.Writer) editOptions {
	return editOptions{editor: "fake-editor", run: f.run, in: bufio.NewReader(strings.NewReader(in)), out: out}
}

func TestResolveEditor(t *testing.T) {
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
			got := resolveEditor(func(name string) string { return tt.env[name] })
			if got != tt.want {
				t.Fatalf("resolveEditor() = %q, want %q", got, tt.want)
			}
		})
	}
}

func TestEditInstructionsSavesTheEditedCopy(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name   string
		stored string
		edited string
		want   string
	}{
		{name: "replaces the stored text", stored: "old text\n", edited: "Prefer table-driven tests.\n", want: "Prefer table-driven tests.\n"},
		{name: "creates text for a project without one", edited: "New text.\n", want: "New text.\n"},
		{name: "a blank edit clears the text", stored: "old text\n", edited: " \n\t\n", want: ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			m := newInstructionsEditTest(t, tt.stored)
			editor := &fakeInstructionsEditor{t: t, writes: []string{tt.edited}}

			got, err := editInstructions(m.files, m.slot, editor.options("", io.Discard))
			if err != nil {
				t.Fatalf("editInstructions: %v", err)
			}
			if got != tt.want {
				t.Fatalf("editInstructions() = %q, want %q", got, tt.want)
			}
			if stored := m.stored(t); stored != tt.want {
				t.Fatalf("stored text = %q, want %q", stored, tt.want)
			}
			if len(editor.seen) != 1 || editor.seen[0] != tt.stored {
				t.Fatalf("the editor opened %q, want the stored text %q", editor.seen, tt.stored)
			}
			if editor.paths[0] == m.path() {
				t.Fatalf("the editor was given the stored text file, want a copy")
			}
			if editor.filePerms[0] != 0o600 || editor.dirPerms[0] != 0o700 {
				t.Fatalf("copy permissions file=%o dir=%o, want 0600 and 0700", editor.filePerms[0], editor.dirPerms[0])
			}
			assertCopyGone(t, editor.paths[0])
		})
	}
}

func TestEditInstructionsLeavesAnUnchangedTextAlone(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name   string
		stored string
	}{
		{name: "stored text", stored: "kept\n"},
		{name: "no text", stored: ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			m := newInstructionsEditTest(t, tt.stored)
			var before os.FileInfo
			if tt.stored != "" {
				before = mustStat(t, m.path())
			}
			editor := &fakeInstructionsEditor{t: t} // the editor changes nothing

			got, err := editInstructions(m.files, m.slot, editor.options("", io.Discard))
			if err != nil {
				t.Fatalf("editInstructions: %v", err)
			}
			if got != tt.stored {
				t.Fatalf("editInstructions() = %q, want the stored text %q", got, tt.stored)
			}
			if tt.stored != "" {
				if !os.SameFile(before, mustStat(t, m.path())) {
					t.Fatal("the stored text file was replaced, want it left alone")
				}
			} else if _, err := os.Stat(m.path()); !os.IsNotExist(err) {
				t.Fatalf("an unchanged empty text created %s (stat error %v)", m.path(), err)
			}
			assertCopyGone(t, editor.paths[0])
		})
	}
}

func TestEditInstructionsDiscardDropsARejectedEdit(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name string
		text string
	}{
		{name: "escape sequence", text: rejectedText},
		{name: "over the limit", text: strings.Repeat("a", state.InstructionsLimit+1)},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			m := newInstructionsEditTest(t, "kept\n")
			editor := &fakeInstructionsEditor{t: t, writes: []string{tt.text}}
			var out bytes.Buffer

			_, err := editInstructions(m.files, m.slot, editor.options("d\n", &out))
			if !errors.Is(err, errInstructionsEditDiscarded) {
				t.Fatalf("editInstructions error = %v, want the discard", err)
			}
			if stored := m.stored(t); stored != "kept\n" {
				t.Fatalf("stored text = %q, want the kept text", stored)
			}
			if !strings.Contains(out.String(), "instructions not saved") {
				t.Fatalf("output %q does not say the text was not saved", out.String())
			}
			assertCopyGone(t, editor.paths[0])
		})
	}
}

func TestEditInstructionsReopensARejectedEdit(t *testing.T) {
	t.Parallel()

	const fixed = "Prefer table-driven tests.\n"
	m := newInstructionsEditTest(t, "kept\n")
	editor := &fakeInstructionsEditor{t: t, writes: []string{rejectedText, fixed}}

	got, err := editInstructions(m.files, m.slot, editor.options("e\n", io.Discard))
	if err != nil {
		t.Fatalf("editInstructions: %v", err)
	}
	if got != fixed || m.stored(t) != fixed {
		t.Fatalf("editInstructions() = %q, want the corrected text saved", got)
	}
	if len(editor.seen) != 2 || editor.seen[1] != rejectedText {
		t.Fatalf("the reopened editor saw %q, want the rejected text", editor.seen)
	}
	assertCopyGone(t, editor.paths[0])
}

func TestEditInstructionsAsksAgainForAnUnclearAnswer(t *testing.T) {
	t.Parallel()

	m := newInstructionsEditTest(t, "kept\n")
	editor := &fakeInstructionsEditor{t: t, writes: []string{rejectedText}}
	var out bytes.Buffer

	_, err := editInstructions(m.files, m.slot, editor.options("maybe\nd\n", &out))
	if !errors.Is(err, errInstructionsEditDiscarded) {
		t.Fatalf("editInstructions error = %v, want the discard after the second answer", err)
	}
	if n := strings.Count(out.String(), "Reopen the editor"); n != 2 {
		t.Fatalf("the question was asked %d times, want 2", n)
	}
	assertCopyGone(t, editor.paths[0])
}

func TestEditInstructionsKeepsTheCopyWhenNoAnswerComes(t *testing.T) {
	t.Parallel()

	m := newInstructionsEditTest(t, "kept\n")
	editor := &fakeInstructionsEditor{t: t, writes: []string{rejectedText}}

	_, err := editInstructions(m.files, m.slot, editor.options("", io.Discard))
	copyPath := editor.paths[0]
	t.Cleanup(func() { os.RemoveAll(filepath.Dir(copyPath)) })
	if err == nil || !strings.Contains(err.Error(), copyPath) {
		t.Fatalf("editInstructions error = %v, want it to name the kept copy %s", err, copyPath)
	}
	if got := readCopy(t, copyPath); got != rejectedText {
		t.Fatalf("kept copy = %q, want the rejected text", got)
	}
	if stored := m.stored(t); stored != "kept\n" {
		t.Fatalf("stored text = %q, want the kept text", stored)
	}
}

func TestEditInstructionsKeepsTheCopyWhenTheEditorFails(t *testing.T) {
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
			m := newInstructionsEditTest(t, "kept\n")
			editor := &fakeInstructionsEditor{t: t, writes: tt.writes, fail: errors.New("exit status 1")}

			_, err := editInstructions(m.files, m.slot, editor.options("", io.Discard))
			copyPath := editor.paths[0]
			if err == nil || !strings.Contains(err.Error(), "exit status 1") {
				t.Fatalf("editInstructions error = %v, want the editor's failure", err)
			}
			if tt.wantKept {
				t.Cleanup(func() { os.RemoveAll(filepath.Dir(copyPath)) })
				if !strings.Contains(err.Error(), copyPath) {
					t.Fatalf("editInstructions error = %v, want it to name the kept copy %s", err, copyPath)
				}
				if got := readCopy(t, copyPath); got != tt.writes[0] {
					t.Fatalf("kept copy = %q, want the changed text", got)
				}
			} else {
				assertCopyGone(t, copyPath)
			}
			if stored := m.stored(t); stored != "kept\n" {
				t.Fatalf("stored text = %q, want the kept text", stored)
			}
		})
	}
}

func TestEditInstructionsNeverClearsOnAVanishedCopy(t *testing.T) {
	t.Parallel()

	m := newInstructionsEditTest(t, "kept\n")
	editor := &fakeInstructionsEditor{t: t, removeCopy: true}

	_, err := editInstructions(m.files, m.slot, editor.options("", io.Discard))
	if err == nil || !strings.Contains(err.Error(), "read instructions edit copy") {
		t.Fatalf("editInstructions error = %v, want the vanished copy reported", err)
	}
	if stored := m.stored(t); stored != "kept\n" {
		t.Fatalf("stored text = %q after the copy vanished, want the kept text", stored)
	}
	assertCopyGone(t, editor.paths[0])
}

// assertCopyGone fails when the directory holding an edit's copy is still on disk.
func assertCopyGone(t *testing.T, copyPath string) {
	t.Helper()
	if _, err := os.Stat(filepath.Dir(copyPath)); !os.IsNotExist(err) {
		t.Fatalf("the edit directory %s is still there (stat error %v)", filepath.Dir(copyPath), err)
	}
}

func readCopy(t *testing.T, copyPath string) string {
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
