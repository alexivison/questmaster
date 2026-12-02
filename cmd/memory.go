package cmd

import (
	"bufio"
	"fmt"
	"os"
	"strings"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/spf13/cobra"
)

// memoryNoteJSON is a project's memory note as `memory show` and `memory edit`
// print it.
type memoryNoteJSON struct {
	ProjectID   string `json:"project_id"`
	ProjectPath string `json:"project_path"`
	ProjectName string `json:"project_name"`
	Note        string `json:"note"`
	Bytes       int    `json:"bytes"`
	LimitBytes  int    `json:"limit_bytes"`
}

func newMemoryCmd(store *state.Store) *cobra.Command {
	cmd := &cobra.Command{
		Use:   "memory",
		Short: "Show or replace a project's local memory note",
		Long: `The memory note is a local Markdown note about one project, kept on this machine and not part of the repository. New agent launches and restarts in that project get it in their system prompt. Running sessions keep the note they started with.

For Claude, Continue resumes the conversation with the system prompt it recorded at its first request, so an edit reaches an existing Claude conversation only after that conversation is compacted. A new session gets the edit at once.`,
	}
	cmd.AddCommand(newMemoryShowCmd(store), newMemoryEditCmd(store))
	return cmd
}

func newMemoryShowCmd(store *state.Store) *cobra.Command {
	var project string
	var textOut bool
	cmd := &cobra.Command{
		Use:   "show",
		Short: "Show a project's memory note",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, args []string) error {
			meta, err := memoryProject(store, cmd, project)
			if err != nil {
				return err
			}
			note, err := state.NewProjectMemoryStore(store.Root()).Read(meta.id)
			if err != nil {
				return err
			}
			if textOut {
				_, err := fmt.Fprint(cmd.OutOrStdout(), note)
				return err
			}
			return writeJSON(cmd.OutOrStdout(), memoryNoteFor(meta, note))
		},
	}
	cmd.Flags().StringVar(&project, "project", "", "project path (defaults to the current directory)")
	cmd.Flags().BoolVar(&textOut, "text", false, "print the raw note instead of JSON")
	return cmd
}

func newMemoryEditCmd(store *state.Store) *cobra.Command {
	var project string
	var file string
	cmd := &cobra.Command{
		Use:   "edit",
		Short: "Edit a project's memory note in an editor, or replace it from a file",
		Long: `Edit the project's memory note in $VISUAL, then $EDITOR, then vi. The editor works on a private copy. When it exits, a changed note is saved if it passes the checks below. A note that fails them stays in the copy, and you choose whether to reopen the editor or discard the edit. A save replaces the note as it is at that moment, so a change made with --file while the editor was open is overwritten.

With --file, the note is replaced by the contents of that file, or by stdin when --file is -, and no editor opens. Scripts and agents use this form. An empty or blank note clears it.

A note is capped at 8 KiB (8192 bytes) and must be plain text: UTF-8 with tabs and line breaks as the only control characters.`,
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, args []string) error {
			meta, err := memoryProject(store, cmd, project)
			if err != nil {
				return err
			}
			notes := state.NewProjectMemoryStore(store.Root())
			if !cmd.Flags().Changed("file") {
				saved, err := editMemoryNote(notes, meta.id, memoryEditOptions{
					editor: resolveMemoryEditor(os.Getenv),
					run:    runMemoryEditor,
					in:     bufio.NewReader(cmd.InOrStdin()),
					out:    cmd.ErrOrStderr(),
				})
				if err != nil {
					return err
				}
				return writeJSON(cmd.OutOrStdout(), memoryNoteFor(meta, saved))
			}
			note, err := readFileOrStdin(cmd, file, "memory note")
			if err != nil {
				return err
			}
			if err := notes.Write(meta.id, note); err != nil {
				return err
			}
			saved, err := notes.Read(meta.id)
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), memoryNoteFor(meta, saved))
		},
	}
	cmd.Flags().StringVar(&project, "project", "", "project path (defaults to the current directory)")
	cmd.Flags().StringVar(&file, "file", "", "replace the note from a file, or '-' for stdin, instead of opening an editor")
	return cmd
}

// memoryProject resolves the project a memory command acts on, the way quest
// --project does: the path must lie inside a git repo or an added project
// folder. Without --project the current directory is used.
func memoryProject(store *state.Store, cmd *cobra.Command, project string) (questProjectMeta, error) {
	path := project
	if !cmd.Flags().Changed("project") {
		cwd, err := os.Getwd()
		if err != nil {
			return questProjectMeta{}, fmt.Errorf("get working directory: %w", err)
		}
		path = cwd
	}
	if strings.TrimSpace(path) == "" {
		return questProjectMeta{}, fmt.Errorf("project path is required")
	}
	return questProjectFromPath(questStateRoot(store), path, true)
}

func memoryNoteFor(meta questProjectMeta, note string) memoryNoteJSON {
	return memoryNoteJSON{
		ProjectID:   meta.id,
		ProjectPath: meta.path,
		ProjectName: meta.name,
		Note:        note,
		Bytes:       len(note),
		LimitBytes:  state.ProjectMemoryNoteLimit,
	}
}
