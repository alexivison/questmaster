package cmd

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/state"
)

// addTestFolder adds folder as an added project and returns its ID.
func addTestFolder(t *testing.T, store *state.Store, folder string) string {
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

func writeTestFile(t *testing.T, content string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "instructions.md")
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatalf("write file: %v", err)
	}
	return path
}

func decodeInstructions(t *testing.T, out string) instructionsJSON {
	t.Helper()
	var got instructionsJSON
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("decode instructions JSON %q: %v", out, err)
	}
	return got
}

func TestInstructionsShowGeneralDefaultsAndOverride(t *testing.T) {
	t.Parallel()

	for _, role := range []string{"master", "worker"} {
		t.Run(role, func(t *testing.T) {
			t.Parallel()
			store := setupStore(t)
			def := agent.DefaultInstructions(role)

			got := decodeInstructions(t, runCmd(t, store, allPassRunner(), "instructions", "show", "--audience", role, "--global"))
			if got.Audience != role || got.Scope != "general" || got.Text != def || got.Exists || !got.Default || got.Bytes != len(def) || got.LimitBytes != state.InstructionsLimit || got.ProjectID != "" {
				t.Fatalf("show default = %+v, want the %s default marked as default", got, role)
			}
			if out := runCmd(t, store, allPassRunner(), "instructions", "show", "--audience", role, "--global", "--text"); out != def {
				t.Fatalf("show --text = %q, want the default %q", out, def)
			}

			const mine = "My own policy.\n"
			if err := state.NewInstructionsStore(store.Root()).Write(role, "", mine); err != nil {
				t.Fatal(err)
			}
			got = decodeInstructions(t, runCmd(t, store, allPassRunner(), "instructions", "show", "--audience", role, "--global"))
			if got.Text != mine || !got.Exists || got.Default {
				t.Fatalf("show override = %+v, want the saved text replacing the default", got)
			}
		})
	}
}

func TestInstructionsEditResetGeneral(t *testing.T) {
	t.Parallel()

	store := setupStore(t)
	const mine = "Only my policy.\n"
	out, err := runCmdInputErr(t, store, allPassRunner(), strings.NewReader(mine), "instructions", "edit", "--audience", "master", "--global", "--file", "-")
	if err != nil {
		t.Fatalf("instructions edit: %v", err)
	}
	if got := decodeInstructions(t, out); got.Text != mine || !got.Exists || got.Default {
		t.Fatalf("edit printed %+v", got)
	}
	// The saved file replaces the default entirely.
	text := runCmd(t, store, allPassRunner(), "instructions", "show", "--audience", "master", "--global", "--text")
	if text != mine || strings.Contains(text, "consider giving the coding assignment") {
		t.Fatalf("show after edit = %q", text)
	}
	// The worker role is untouched.
	if got := decodeInstructions(t, runCmd(t, store, allPassRunner(), "instructions", "show", "--audience", "worker", "--global")); !got.Default {
		t.Fatalf("worker after a master edit = %+v, want the default", got)
	}

	got := decodeInstructions(t, runCmd(t, store, allPassRunner(), "instructions", "reset", "--audience", "master", "--global"))
	if got.Exists || !got.Default || got.Text != agent.DefaultInstructions("master") {
		t.Fatalf("reset printed %+v, want the default back", got)
	}
	if state.NewInstructionsStore(store.Root()).Exists("master", "") {
		t.Fatal("reset left the file")
	}
}

func TestInstructionsProjectScope(t *testing.T) {
	t.Parallel()

	store := setupStore(t)
	folder := t.TempDir()
	id := addTestFolder(t, store, folder)
	files := state.NewInstructionsStore(store.Root())

	got := decodeInstructions(t, runCmd(t, store, allPassRunner(), "instructions", "show", "--project", folder))
	if got.Scope != "project" || got.ProjectID != id || got.ProjectPath != filepath.Clean(folder) || got.Text != "" || got.Exists || got.Default {
		t.Fatalf("show with none = %+v, want the empty project slot with no default", got)
	}

	const text = "Use the scratch folder here.\n"
	out, err := runCmdInputErr(t, store, allPassRunner(), strings.NewReader(text), "instructions", "edit", "--project", folder, "--file", "-")
	if err != nil {
		t.Fatalf("instructions edit: %v", err)
	}
	if got := decodeInstructions(t, out); got.Text != text || !got.Exists || got.ProjectID != id {
		t.Fatalf("edit printed %+v", got)
	}
	if stored, _, _ := files.Read("shared", id); stored != text {
		t.Fatalf("stored = %q", stored)
	}
	if files.Exists("shared", "") || files.Exists("master", "") || files.Exists("worker", "") {
		t.Fatal("a project edit touched the general scope")
	}

	// Blank text clears the project's instructions.
	runCmd(t, store, allPassRunner(), "instructions", "edit", "--project", folder, "--file", writeTestFile(t, " \n"))
	if files.Exists("shared", id) {
		t.Fatal("blank project text left the file")
	}

	if err := files.Write("shared", id, text); err != nil {
		t.Fatal(err)
	}
	if got := decodeInstructions(t, runCmd(t, store, allPassRunner(), "instructions", "reset", "--project", folder)); got.Exists || got.Text != "" {
		t.Fatalf("reset printed %+v", got)
	}
	if files.Exists("shared", id) {
		t.Fatal("reset left the project file")
	}
}

// A project has one slot, for both roles: --project means the shared slot, and master or worker with a project is an error.
func TestInstructionsProjectHasOneSlot(t *testing.T) {
	t.Parallel()

	store := setupStore(t)
	folder := t.TempDir()
	addTestFolder(t, store, folder)
	for _, audience := range []string{"master", "worker"} {
		for _, sub := range [][]string{{"show"}, {"reset"}, {"edit", "--file", writeTestFile(t, "Text.\n")}} {
			args := append([]string{"instructions", sub[0], "--audience", audience, "--project", folder}, sub[1:]...)
			if _, err := runCmdInputErr(t, store, allPassRunner(), strings.NewReader(""), args...); err == nil || !strings.Contains(err.Error(), "a project has one instructions slot, for both roles") {
				t.Fatalf("%v error = %v, want the one-slot refusal", args, err)
			}
		}
	}
	if got := decodeInstructions(t, runCmd(t, store, allPassRunner(), "instructions", "show", "--audience", "shared", "--project", folder)); got.Audience != "shared" || got.Scope != "project" {
		t.Fatalf("explicit shared with a project = %+v", got)
	}
	if state.NewInstructionsStore(store.Root()).Exists("master", "") {
		t.Fatal("a refused edit created a general file")
	}
}

// Shared slots have no default: an unset shared slot is empty and a blank save clears it.
func TestInstructionsSharedHasNoDefault(t *testing.T) {
	t.Parallel()

	store := setupStore(t)
	got := decodeInstructions(t, runCmd(t, store, allPassRunner(), "instructions", "show", "--global"))
	if got.Audience != "shared" || got.Scope != "general" || got.Text != "" || got.Exists || got.Default {
		t.Fatalf("show general shared = %+v, want empty with no default", got)
	}
	out, err := runCmdInputErr(t, store, allPassRunner(), strings.NewReader("For everyone.\n"), "instructions", "edit", "--global", "--file", "-")
	if err != nil {
		t.Fatal(err)
	}
	if got := decodeInstructions(t, out); got.Text != "For everyone.\n" || !got.Exists {
		t.Fatalf("edit printed %+v", got)
	}
	runCmd(t, store, allPassRunner(), "instructions", "edit", "--global", "--file", writeTestFile(t, "\n"))
	if state.NewInstructionsStore(store.Root()).Exists("shared", "") {
		t.Fatal("blank text left the shared file")
	}
}

func TestInstructionsRejectInvalidTextAndKeepStored(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name    string
		content string
		wantErr error
	}{
		{name: "over the limit", content: strings.Repeat("a", state.InstructionsLimit+1), wantErr: state.ErrInstructionsTooLarge},
		{name: "escape sequence", content: "colour \x1b[31mred", wantErr: state.ErrInstructionsInvalid},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			store := setupStore(t)
			files := state.NewInstructionsStore(store.Root())
			if err := files.Write("master", "", "kept"); err != nil {
				t.Fatal(err)
			}
			_, err := runCmdErr(t, store, allPassRunner(), "instructions", "edit", "--audience", "master", "--global", "--file", writeTestFile(t, tt.content))
			if !errors.Is(err, tt.wantErr) {
				t.Fatalf("edit error = %v, want %v", err, tt.wantErr)
			}
			if stored, _, _ := files.Read("master", ""); stored != "kept" {
				t.Fatalf("stored after a rejected edit = %q, want kept", stored)
			}
		})
	}
}

func TestInstructionsFlagErrors(t *testing.T) {
	t.Parallel()

	store := setupStore(t)
	folder := t.TempDir()
	addTestFolder(t, store, folder)
	tests := []struct {
		name    string
		args    []string
		wantErr string
	}{
		{name: "unknown audience", args: []string{"instructions", "show", "--audience", "reviewer", "--global"}, wantErr: "audience"},
		{name: "global with project", args: []string{"instructions", "show", "--audience", "master", "--global", "--project", folder}, wantErr: "cannot be combined with --project"},
		{name: "reset unknown audience", args: []string{"instructions", "reset", "--audience", "shell", "--global"}, wantErr: "audience"},
		{name: "project outside any repo", args: []string{"instructions", "show", "--audience", "master", "--project", t.TempDir()}, wantErr: "project"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			if _, err := runCmdErr(t, store, allPassRunner(), tt.args...); err == nil || !strings.Contains(err.Error(), tt.wantErr) {
				t.Fatalf("%v error = %v, want it to mention %q", tt.args, err, tt.wantErr)
			}
		})
	}
}

// The interactive edit of general instructions with no file starts from a copy
// of the default, and leaving it unchanged saves nothing.
func TestInstructionsEditInEditorStartsFromTheDefault(t *testing.T) {
	store := setupStore(t)
	files := state.NewInstructionsStore(store.Root())
	dir := t.TempDir()
	edited := filepath.Join(dir, "edited.md")
	if err := os.WriteFile(edited, []byte("Edited in the editor.\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	seen := filepath.Join(dir, "seen.md")

	// An editor that records what it was given and leaves it unchanged.
	t.Setenv("VISUAL", "")
	t.Setenv("EDITOR", "sh -c 'cp \"$1\" "+seen+"' sh")
	out := runCmd(t, store, allPassRunner(), "instructions", "edit", "--audience", "worker", "--global")
	if got := decodeInstructions(t, out); !got.Default || got.Exists {
		t.Fatalf("unchanged edit printed %+v, want the default and no file", got)
	}
	if files.Exists("worker", "") {
		t.Fatal("an unchanged edit saved a file")
	}
	if given, err := os.ReadFile(seen); err != nil || string(given) != agent.DefaultInstructions("worker") {
		t.Fatalf("the editor was given %q (%v), want a copy of the default", given, err)
	}

	// An editor that replaces the text.
	t.Setenv("EDITOR", "cp "+edited)
	out = runCmd(t, store, allPassRunner(), "instructions", "edit", "--audience", "worker", "--global")
	if got := decodeInstructions(t, out); got.Text != "Edited in the editor.\n" || !got.Exists || got.Default {
		t.Fatalf("edit printed %+v", got)
	}
	if stored, _, _ := files.Read("worker", ""); stored != "Edited in the editor.\n" {
		t.Fatalf("stored = %q", stored)
	}
}
