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
		Long: `The memory note is a local Markdown note about one project, kept on this machine and not part of the repository. New agent launches and restarts in that project get it in their system prompt while memory is on. Running sessions keep the note they started with.

Memory is on by default. "memory disable" turns it off for one project, and "memory disable --global" turns it off for every project; "memory enable" turns it back on. A note is added to a launch only while both switches are on. Showing and editing the note work either way.

For Claude, Continue resumes the conversation with the system prompt it recorded at its first request, so an edit reaches an existing Claude conversation only after that conversation is compacted. A new session gets the edit at once.`,
	}
	cmd.AddCommand(newMemoryShowCmd(store), newMemoryEditCmd(store), newMemorySwitchCmd(store, true), newMemorySwitchCmd(store, false))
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
			switches, err := memorySwitchesFor(store, meta.id)
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), memoryShowJSON{memoryNoteJSON: memoryNoteFor(meta, note), memorySwitchJSON: switches})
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

const memoryEnableLong = `Turn memory on for a project, or for every project with --global. Memory is on by default, so this undoes a disable. The project is the one --project names, or the current directory's project. A note is added to a launch only while both the global switch and the project's switch are on.`

const memoryDisableLong = `Turn memory off for a project, or for every project with --global. The project is the one --project names, or the current directory's project. While either switch is off, a launch does not get the note. The note is kept, and memory show and memory edit still work.`

// memorySwitchJSON is the memory switch state for one project. Enabled is the
// effective state: a note is added to a launch only while it is true.
type memorySwitchJSON struct {
	Enabled        bool `json:"enabled"`
	GlobalEnabled  bool `json:"global_enabled"`
	ProjectEnabled bool `json:"project_enabled"`
}

// memoryShowJSON is what memory show prints: the note and its switch state.
type memoryShowJSON struct {
	memoryNoteJSON
	memorySwitchJSON
}

// memoryProjectSwitchJSON is what memory enable and disable print for a project.
type memoryProjectSwitchJSON struct {
	ProjectID   string `json:"project_id"`
	ProjectPath string `json:"project_path"`
	ProjectName string `json:"project_name"`
	memorySwitchJSON
}

// memoryGlobalSwitchJSON is what memory enable and disable print with --global.
type memoryGlobalSwitchJSON struct {
	GlobalEnabled bool `json:"global_enabled"`
}

// memorySwitchesFor reads the switch state that applies to projectID.
func memorySwitchesFor(store *state.Store, projectID string) (memorySwitchJSON, error) {
	settings, err := state.NewMemorySettingsStore(store.Root()).Read()
	if err != nil {
		return memorySwitchJSON{}, err
	}
	return memorySwitchJSON{
		Enabled:        settings.Active(projectID),
		GlobalEnabled:  settings.GlobalEnabled(),
		ProjectEnabled: settings.ProjectEnabled(projectID),
	}, nil
}

// newMemorySwitchCmd returns the enable or disable command. It sets one project's
// memory switch, or the global switch with --global.
func newMemorySwitchCmd(store *state.Store, enabled bool) *cobra.Command {
	use, short, long := "disable", "Turn memory off for a project, or for every project with --global", memoryDisableLong
	if enabled {
		use, short, long = "enable", "Turn memory on for a project, or for every project with --global", memoryEnableLong
	}
	var project string
	var global bool
	cmd := &cobra.Command{
		Use:   use,
		Short: short,
		Long:  long,
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, args []string) error {
			settings := state.NewMemorySettingsStore(store.Root())
			if global {
				if cmd.Flags().Changed("project") {
					return fmt.Errorf("--global switches memory for every project, so it cannot be combined with --project")
				}
				if err := settings.SetEnabled(enabled); err != nil {
					return err
				}
				return writeJSON(cmd.OutOrStdout(), memoryGlobalSwitchJSON{GlobalEnabled: enabled})
			}
			meta, err := memoryProject(store, cmd, project)
			if err != nil {
				return err
			}
			if err := settings.SetProjectEnabled(meta.id, enabled); err != nil {
				return err
			}
			switches, err := memorySwitchesFor(store, meta.id)
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), memoryProjectSwitchJSON{
				ProjectID:        meta.id,
				ProjectPath:      meta.path,
				ProjectName:      meta.name,
				memorySwitchJSON: switches,
			})
		},
	}
	cmd.Flags().StringVar(&project, "project", "", "project path (defaults to the current directory)")
	cmd.Flags().BoolVar(&global, "global", false, "switch memory for every project instead of one project")
	return cmd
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
