package cmd

import (
	"bufio"
	"errors"
	"fmt"
	"os"
	"strings"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/spf13/cobra"
)

// errInstructionsEditDiscarded ends an interactive edit whose rejected text was thrown away.
var errInstructionsEditDiscarded = errors.New("instructions edit discarded; the instructions are unchanged")

// instructionsJSON is one slot of instructions as `instructions show`, `edit` and
// `reset` print it. A slot is an audience in a scope. Text is what a launch carries
// for the slot: for a general master or worker slot with no file it is the built-in
// default and Default is true. Exists is true when a file holds the text. The project
// fields are set for a project scope.
type instructionsJSON struct {
	Audience    string `json:"audience"`
	Scope       string `json:"scope"`
	ProjectID   string `json:"project_id,omitempty"`
	ProjectPath string `json:"project_path,omitempty"`
	ProjectName string `json:"project_name,omitempty"`
	Text        string `json:"text"`
	Exists      bool   `json:"exists"`
	Default     bool   `json:"default"`
	Bytes       int    `json:"bytes"`
	LimitBytes  int    `json:"limit_bytes"`
}

// instructionSlot is the audience and scope an instructions command acts on.
type instructionSlot struct {
	audience  string
	projectID string
	// project is set for a project scope, from the resolved --project or directory.
	project questProjectMeta
}

func (s instructionSlot) general() bool { return s.projectID == "" }

func (s instructionSlot) scope() string {
	if s.general() {
		return "general"
	}
	return "project"
}

// read returns what a launch carries for the slot and whether a file holds it.
func (s instructionSlot) read(files *state.InstructionsStore) (text string, exists bool, err error) {
	text, exists, err = files.Read(s.audience, s.projectID)
	if err != nil {
		return "", false, err
	}
	if !exists && state.DefaultedInstructionSlot(s.audience, s.projectID) {
		text = agent.DefaultInstructions(s.audience)
	}
	return text, exists, nil
}

func (s instructionSlot) json(files *state.InstructionsStore) (instructionsJSON, error) {
	text, exists, err := s.read(files)
	if err != nil {
		return instructionsJSON{}, err
	}
	return instructionsJSON{
		Audience:    s.audience,
		Scope:       s.scope(),
		ProjectID:   s.projectID,
		ProjectPath: s.project.path,
		ProjectName: s.project.name,
		Text:        text,
		Exists:      exists,
		Default:     !exists && state.DefaultedInstructionSlot(s.audience, s.projectID),
		Bytes:       len(text),
		LimitBytes:  state.InstructionsLimit,
	}, nil
}

// saveCommand is the command that saves a kept copy for the slot.
func (s instructionSlot) saveCommand() string {
	cmd := "questmaster instructions edit --audience " + s.audience
	if s.general() {
		return cmd + " --global --file"
	}
	return cmd + " --project " + config.ShellQuote(s.project.path) + " --file"
}

// instructionsFlags are the flags every instructions command takes.
type instructionsFlags struct {
	audience string
	global   bool
	project  string
}

func (f *instructionsFlags) add(cmd *cobra.Command) {
	cmd.Flags().StringVar(&f.audience, "audience", state.InstructionAudienceShared, "who the general instructions are for: shared (every role), master or worker; a project's one slot is shared")
	cmd.Flags().BoolVar(&f.global, "global", false, "act on the general instructions that apply in every project")
	cmd.Flags().StringVar(&f.project, "project", "", "project path (defaults to the current directory)")
}

// slot resolves the flags: --global names the general scope, otherwise the project
// is --project or the current directory's.
func (f instructionsFlags) slot(store *state.Store, cmd *cobra.Command) (instructionSlot, error) {
	audience, err := state.ParseInstructionAudience(f.audience)
	if err != nil {
		return instructionSlot{}, err
	}
	if f.global {
		if cmd.Flags().Changed("project") {
			return instructionSlot{}, fmt.Errorf("--global names the general instructions, so it cannot be combined with --project")
		}
		return instructionSlot{audience: audience}, nil
	}
	// A project has one slot, for both roles: --audience is shared, its default.
	if audience != state.InstructionAudienceShared {
		return instructionSlot{}, fmt.Errorf("%w: --audience %s applies to --global only", state.ErrInstructionsProjectSlot, audience)
	}
	meta, err := instructionsProject(store, cmd, f.project)
	if err != nil {
		return instructionSlot{}, err
	}
	return instructionSlot{audience: audience, projectID: meta.id, project: meta}, nil
}

// instructionsProject resolves the project an instructions command acts on, the way
// quest --project does: the path must lie inside a git repo or an added project
// folder. Without --project the current directory is used.
func instructionsProject(store *state.Store, cmd *cobra.Command, project string) (questProjectMeta, error) {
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

func newInstructionsCmd(store *state.Store) *cobra.Command {
	cmd := &cobra.Command{
		Use:   "instructions",
		Short: "Instructions are the user's local guidance for agents: show, edit, reset",
		Long: `Instructions are the user's local guidance for the agents Questmaster launches: how they want work done and facts about the project that the repository does not hold. They are kept on this machine and are not part of the repository. Questmaster's own mechanics (CLI usage, message tags, alerts, the worker guard) stay in code and are not editable.

There are two scopes, four slots in all. General instructions apply in every project (--global) and have three audiences: shared, for every role (--audience shared, the default); master and worker, for that role only. A project has one slot, for both roles, which applies only in that project: the one --project names or the current directory's (--audience master or worker with a project is an error). A fresh master or worker launch carries the general shared slot, the general slot for its role, then the project's slot. Shells carry none.

The general master and worker slots start from a built-in default, and a saved file replaces the default entirely. Every other slot starts empty. Reset removes the file: a general master or worker slot returns to its default and any other slot becomes empty. An empty slot is how instructions are switched off; there is no other switch.

A fresh launch picks up changed instructions. Continue and restart resume the recorded conversation instead: Claude and Codex keep the instructions they recorded until it is compacted. On Pi a changed instruction comes as a labelled update, also until compaction.`,
	}
	cmd.AddCommand(newInstructionsShowCmd(store), newInstructionsEditCmd(store), newInstructionsResetCmd(store))
	return cmd
}

func newInstructionsShowCmd(store *state.Store) *cobra.Command {
	var flags instructionsFlags
	var textOut bool
	cmd := &cobra.Command{
		Use:   "show",
		Short: "Show one slot of instructions",
		Long:  "Show the instructions of one audience in one scope. A general master or worker slot with no file shows the built-in default and says so (default: true in the JSON).",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, args []string) error {
			slot, err := flags.slot(store, cmd)
			if err != nil {
				return err
			}
			files := state.NewInstructionsStore(store.Root())
			if textOut {
				text, _, err := slot.read(files)
				if err != nil {
					return err
				}
				_, err = fmt.Fprint(cmd.OutOrStdout(), text)
				return err
			}
			out, err := slot.json(files)
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), out)
		},
	}
	flags.add(cmd)
	cmd.Flags().BoolVar(&textOut, "text", false, "print the raw text instead of JSON")
	return cmd
}

func newInstructionsEditCmd(store *state.Store) *cobra.Command {
	var flags instructionsFlags
	var file string
	cmd := &cobra.Command{
		Use:   "edit",
		Short: "Edit one slot of instructions in an editor, or replace it from a file",
		Long: `Edit the instructions in $VISUAL, then $EDITOR, then vi. The editor works on a private copy; a general master or worker slot with no file yet starts from a copy of the default. When it exits, changed text is saved if it passes the checks below. Text that fails them stays in the copy, and you choose whether to reopen the editor or discard the edit. A save replaces the slot as it is at that moment, so a change made with --file while the editor was open is overwritten.

With --file, the slot is replaced by the contents of that file, or by stdin when --file is -, and no editor opens. Scripts and agents use this form. Blank text clears the slot, except a general master or worker slot: there a saved blank file replaces the default with nothing.

Instructions are capped at 8 KiB (8192 bytes) per slot and must be plain text: UTF-8 with tabs and line breaks as the only control characters.`,
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, args []string) error {
			slot, err := flags.slot(store, cmd)
			if err != nil {
				return err
			}
			files := state.NewInstructionsStore(store.Root())
			if !cmd.Flags().Changed("file") {
				if _, err := editInstructions(files, slot, editOptions{
					editor: resolveEditor(os.Getenv),
					run:    runEditor,
					in:     bufio.NewReader(cmd.InOrStdin()),
					out:    cmd.ErrOrStderr(),
				}); err != nil {
					return err
				}
			} else {
				text, err := readFileOrStdin(cmd, file, "instructions")
				if err != nil {
					return err
				}
				if err := files.Write(slot.audience, slot.projectID, text); err != nil {
					return err
				}
			}
			out, err := slot.json(files)
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), out)
		},
	}
	flags.add(cmd)
	cmd.Flags().StringVar(&file, "file", "", "replace the instructions from a file, or '-' for stdin, instead of opening an editor")
	return cmd
}

func newInstructionsResetCmd(store *state.Store) *cobra.Command {
	var flags instructionsFlags
	cmd := &cobra.Command{
		Use:   "reset",
		Short: "Remove one slot's saved instructions: a general master or worker slot returns to its default, any other becomes empty",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, args []string) error {
			slot, err := flags.slot(store, cmd)
			if err != nil {
				return err
			}
			files := state.NewInstructionsStore(store.Root())
			if err := files.Reset(slot.audience, slot.projectID); err != nil {
				return err
			}
			out, err := slot.json(files)
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), out)
		},
	}
	flags.add(cmd)
	return cmd
}
