package cmd

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/alexivison/questmaster/internal/state"
)

// editOptions is the terminal side of an interactive instructions edit.
type editOptions struct {
	// editor is the command line that opens the editor, from resolveEditor.
	editor string
	// run opens the editor on the file at path and returns once it exits.
	run func(editor, path string) error
	// in answers the question a rejected text raises.
	in *bufio.Reader
	// out carries the messages for the user.
	out io.Writer
}

// resolveEditor returns the command that edits instructions: $VISUAL, then
// $EDITOR, then vi. A blank value is skipped.
func resolveEditor(getenv func(string) string) string {
	for _, name := range []string{"VISUAL", "EDITOR"} {
		if editor := strings.TrimSpace(getenv(name)); editor != "" {
			return editor
		}
	}
	return "vi"
}

// runEditor runs the editor command on path through the shell, as git runs
// its editor, so a setting such as "code --wait" keeps its arguments. The editor
// uses this process's terminal.
func runEditor(editor, path string) error {
	cmd := exec.Command("/bin/sh", "-c", editor+` "$@"`, "sh", path)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	return cmd.Run()
}

// editInstructions lets the user change one slot of instructions in an editor, and
// returns the text a launch carries for the slot afterwards (the built-in default for
// a general master or worker slot with no file). The editor works on a private copy
// in a new temporary directory, never on the stored text. Nothing is saved unless the
// text changed and can be stored. When the editor fails or the text is rejected, the
// copy stays where the error says, so the user's text is not lost. At rejected text
// the user can also reopen the editor or discard the edit.
func editInstructions(files *state.InstructionsStore, slot instructionSlot, opts editOptions) (string, error) {
	current, _, err := slot.read(files)
	if err != nil {
		return "", err
	}
	dir, err := os.MkdirTemp("", "questmaster-instructions-")
	if err != nil {
		return "", fmt.Errorf("create instructions edit directory: %w", err)
	}
	path := filepath.Join(dir, slot.audience+"-instructions.md")
	if err := os.WriteFile(path, []byte(current), 0o600); err != nil {
		os.RemoveAll(dir)
		return "", fmt.Errorf("write instructions edit copy: %w", err)
	}
	for {
		runErr := opts.run(opts.editor, path)
		edited, err := os.ReadFile(path)
		if err != nil {
			// With no copy there is no text to save. Leaving the stored text as it
			// is keeps a vanished copy from clearing it.
			os.RemoveAll(dir)
			return "", errors.Join(runErr, fmt.Errorf("read instructions edit copy: %w", err))
		}
		text := string(edited)
		if text == current {
			os.RemoveAll(dir)
			if runErr != nil {
				return "", fmt.Errorf("editor %s failed: %w", opts.editor, runErr)
			}
			return current, nil
		}
		if runErr != nil {
			return "", keptEdit(slot, path, fmt.Errorf("editor %s failed: %w", opts.editor, runErr))
		}
		if verr := state.ValidateInstructions(text); verr != nil {
			fmt.Fprintf(opts.out, "instructions not saved: %v\n", verr)
			answer, err := askEditRetry(opts.in, opts.out)
			if err != nil {
				return "", keptEdit(slot, path, verr)
			}
			if answer == 'e' {
				continue
			}
			os.RemoveAll(dir)
			return "", errInstructionsEditDiscarded
		}
		if err := files.Write(slot.audience, slot.projectID, text); err != nil {
			return "", keptEdit(slot, path, err)
		}
		os.RemoveAll(dir)
		stored, _, err := slot.read(files)
		return stored, err
	}
}

// askEditRetry asks whether to reopen the editor on a rejected text. It returns
// 'e' to reopen or 'd' to discard, and an error when the input ends first, so the
// caller keeps the text.
func askEditRetry(in *bufio.Reader, out io.Writer) (byte, error) {
	for {
		fmt.Fprint(out, "Reopen the editor (e) or discard the edit (d)? ")
		line, err := in.ReadString('\n')
		switch strings.ToLower(strings.TrimSpace(line)) {
		case "e":
			return 'e', nil
		case "d":
			return 'd', nil
		}
		if err != nil {
			return 0, err
		}
	}
}

// keptEdit leaves the edited copy where it is and names it in the error. The
// copy holds the only copy of the text until it is saved.
func keptEdit(slot instructionSlot, path string, cause error) error {
	return fmt.Errorf("instructions not saved (%w); your edit is kept at %s: save it with %s %s, or delete it to discard", cause, path, slot.saveCommand(), path)
}
