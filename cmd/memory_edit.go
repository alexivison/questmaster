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

// errMemoryEditDiscarded ends an interactive edit whose rejected note was thrown away.
var errMemoryEditDiscarded = errors.New("memory edit discarded; the note is unchanged")

// memoryEditOptions is the terminal side of an interactive memory edit.
type memoryEditOptions struct {
	// editor is the command line that opens the editor, from resolveMemoryEditor.
	editor string
	// run opens the editor on the file at path and returns once it exits.
	run func(editor, path string) error
	// in answers the question a rejected note raises.
	in *bufio.Reader
	// out carries the messages for the user.
	out io.Writer
}

// resolveMemoryEditor returns the command that edits a memory note: $VISUAL, then
// $EDITOR, then vi. A blank value is skipped.
func resolveMemoryEditor(getenv func(string) string) string {
	for _, name := range []string{"VISUAL", "EDITOR"} {
		if editor := strings.TrimSpace(getenv(name)); editor != "" {
			return editor
		}
	}
	return "vi"
}

// runMemoryEditor runs the editor command on path through the shell, as git runs
// its editor, so a setting such as "code --wait" keeps its arguments. The editor
// uses this process's terminal.
func runMemoryEditor(editor, path string) error {
	cmd := exec.Command("/bin/sh", "-c", editor+` "$@"`, "sh", path)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	return cmd.Run()
}

// editMemoryNote lets the user change projectID's note in an editor, and returns
// the note as stored afterwards. The editor works on a private copy in a new
// temporary directory, never on the stored note. Nothing is saved unless the text
// changed and passes state.ValidateProjectMemoryNote. When the editor fails or a
// note is rejected, the copy stays where the error says, so the user's text is
// not lost. At a rejected note the user can also reopen the editor or discard
// the edit.
func editMemoryNote(notes *state.ProjectMemoryStore, projectID string, opts memoryEditOptions) (string, error) {
	current, err := notes.Read(projectID)
	if err != nil {
		return "", err
	}
	dir, err := os.MkdirTemp("", "questmaster-memory-")
	if err != nil {
		return "", fmt.Errorf("create memory edit directory: %w", err)
	}
	path := filepath.Join(dir, "memory-note.md")
	if err := os.WriteFile(path, []byte(current), 0o600); err != nil {
		os.RemoveAll(dir)
		return "", fmt.Errorf("write memory edit copy: %w", err)
	}
	for {
		runErr := opts.run(opts.editor, path)
		edited, err := os.ReadFile(path)
		if err != nil {
			// With no copy there is no text to save. Leaving the stored note as it
			// is keeps a vanished copy from clearing it.
			os.RemoveAll(dir)
			return "", errors.Join(runErr, fmt.Errorf("read memory edit copy: %w", err))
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
			return "", keptMemoryEdit(path, fmt.Errorf("editor %s failed: %w", opts.editor, runErr))
		}
		if verr := state.ValidateProjectMemoryNote(text); verr != nil {
			fmt.Fprintf(opts.out, "memory note not saved: %v\n", verr)
			answer, err := askMemoryRetry(opts.in, opts.out)
			if err != nil {
				return "", keptMemoryEdit(path, verr)
			}
			if answer == 'e' {
				continue
			}
			os.RemoveAll(dir)
			return "", errMemoryEditDiscarded
		}
		if err := notes.Write(projectID, text); err != nil {
			return "", keptMemoryEdit(path, err)
		}
		os.RemoveAll(dir)
		return notes.Read(projectID)
	}
}

// askMemoryRetry asks whether to reopen the editor on a rejected note. It returns
// 'e' to reopen or 'd' to discard, and an error when the input ends first, so the
// caller keeps the text.
func askMemoryRetry(in *bufio.Reader, out io.Writer) (byte, error) {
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

// keptMemoryEdit leaves the edited copy where it is and names it in the error. The
// copy holds the only copy of the text until it is saved.
func keptMemoryEdit(path string, cause error) error {
	return fmt.Errorf("memory note not saved (%w); your edit is kept at %s: save it with questmaster memory edit --file %s, or delete it to discard", cause, path, path)
}
