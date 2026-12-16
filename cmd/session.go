package cmd

import (
	"fmt"
	"os"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/modelsuggest"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/sessiontheme"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newSessionCmd(store *state.Store, client *tmux.Client, repoRoot string, router *tmuxroute.Router, routerErr error) *cobra.Command {
	cmd := &cobra.Command{
		Use:   "session",
		Short: "A session is one managed agent or shell: new, ls, status, read, continue, delete, ...",
		Long: `A session is one managed agent (or plain shell) running in its own tmux
session, named qm-<id>. A master session plans and spawns workers (see
"worker"); a worker session does one task for its master.`,
	}
	cmd.AddCommand(
		newSessionNewCmd(store, client, repoRoot, router),
		newSessionLsCmd(store, client, router, routerErr),
		newStatusCmd(store, client, router),
		newReadCmd(store, client, router),
		newContinueCmd(store, client, repoRoot, router),
		newDeleteCmd(store, client, repoRoot, router),
		newHandoffCmd(store, client, repoRoot, router),
		newPruneCmd(store, client, router, routerErr),
		newSessionColorCmd(store, router),
		newSessionReclassCmd(store),
		newSessionEventsCmd(store),
	)
	return cmd
}

func newSessionReclassCmd(store *state.Store) *cobra.Command {
	return &cobra.Command{
		Use:   "reclass <session-id> <class>",
		Short: "Change a master session's display class",
		Args:  cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			class, err := state.ValidateSessionClass(args[1])
			if err != nil {
				return err
			}
			if err := store.SetSessionClass(args[0], class); err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), struct {
				SessionID    string `json:"session_id"`
				Class        string `json:"class"`
				Reclassified bool   `json:"reclassified"`
			}{SessionID: args[0], Class: class, Reclassified: true})
		},
	}
}

func newSessionColorCmd(store *state.Store, router *tmuxroute.Router) *cobra.Command {
	return &cobra.Command{
		Use:   "color <session-id> <color>",
		Short: "Set or clear a session display color",
		Args:  cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			color, err := cleanDisplayColorArg(args[1])
			if err != nil {
				return err
			}
			if err := store.SetDisplayColor(args[0], color); err != nil {
				return err
			}
			if err := sessiontheme.Sync(cmd.Context(), store, router, ""); err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), struct {
				SessionID string `json:"session_id"`
				Color     string `json:"color"`
				Recolored bool   `json:"recolored"`
			}{SessionID: args[0], Color: color, Recolored: true})
		},
	}
}

func newSessionNewCmd(store *state.Store, client *tmux.Client, repoRoot string, router *tmuxroute.Router) *cobra.Command {
	var opts struct {
		cwd             string
		shell           bool
		agentFlags      sessionAgentFlags
		displayColor    string
		prompt          string
		promptFile      string
		model           string
		reasoningEffort string
		class           string
	}

	cmd := &cobra.Command{
		Use:   "new [title]",
		Short: "Start a new master session (or a plain shell with --shell)",
		Long: `Start a new master session in a detached tmux session and print its ID.
Workers are started from a master with "worker spawn", not here.

Example:
  questmaster session new "Fix login" --cwd ~/code/app --agent claude --prompt-file brief.md
  questmaster session new --shell --cwd ~/code/app`,
		Args: cobra.MaximumNArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			var title string
			if len(args) > 0 {
				title = args[0]
			}
			if err := validateStartCwd(opts.cwd); err != nil {
				return err
			}
			if err := validateShellSessionFlags(cmd, opts.shell); err != nil {
				return err
			}
			userPrompt, err := promptFromFlags(cmd, opts.prompt, opts.promptFile)
			if err != nil {
				return err
			}

			var registry *agent.Registry
			var resumeIDs map[string]string
			if !opts.shell {
				var err error
				registry, err = loadSessionRegistryWithOverrides(opts.agentFlags.ConfigOverrides())
				if err != nil {
					return err
				}
				resumeIDs, err = opts.agentFlags.ResolveResumeIDs(registry, cmd.Flags().Changed("resume-agent"))
				if err != nil {
					return err
				}
			}

			svc := session.NewService(store, client, repoRoot, registry)
			if router != nil {
				svc.Router = router
			}
			svc.ReasoningEfforts = modelsuggest.ResolveReasoningEfforts
			result, err := svc.Start(cmd.Context(), session.StartOpts{
				Title:           title,
				Cwd:             opts.cwd,
				Shell:           opts.shell,
				DisplayColor:    opts.displayColor,
				Class:           opts.class,
				ResumeIDs:       resumeIDs,
				Prompt:          userPrompt,
				Detached:        true,
				Model:           opts.model,
				ReasoningEffort: opts.reasoningEffort,
			})
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), struct {
				SessionID  string `json:"session_id"`
				RuntimeDir string `json:"runtime_dir"`
				Cwd        string `json:"cwd"`
				Title      string `json:"title,omitempty"`
				Master     bool   `json:"master"`
			}{
				SessionID:  result.SessionID,
				RuntimeDir: result.RuntimeDir,
				Cwd:        result.Cwd,
				Title:      title,
				Master:     result.Master,
			})
		},
	}

	cmd.Flags().StringVar(&opts.cwd, "cwd", "", "working directory (default: current)")
	cmd.Flags().BoolVar(&opts.shell, "shell", false, "start a plain terminal session")
	opts.agentFlags.AddFlags(cmd)
	cmd.Flags().StringVar(&opts.displayColor, "color", "", "session display color")
	cmd.Flags().StringVar(&opts.class, "class", "", "master session display class")
	cmd.Flags().StringVar(&opts.prompt, "prompt", "", "initial prompt for the agent")
	cmd.Flags().StringVar(&opts.promptFile, "prompt-file", "", "read initial prompt from a file, or '-' for stdin")
	cmd.Flags().StringVar(&opts.model, "model", "", "override the agent model")
	cmd.Flags().StringVar(&opts.reasoningEffort, "reasoning-effort", "", "override agent reasoning effort (valid levels depend on the agent harness)")

	return cmd
}

func validateStartCwd(cwd string) error {
	if cwd == "" {
		return nil
	}
	info, err := os.Stat(cwd)
	if err != nil {
		if os.IsNotExist(err) {
			return fmt.Errorf("working directory does not exist: %s", cwd)
		}
		return fmt.Errorf("stat working directory %s: %w", cwd, err)
	}
	if !info.IsDir() {
		return fmt.Errorf("working directory is not a directory: %s", cwd)
	}
	return nil
}

func loadSessionRegistryWithOverrides(overrides *agent.ConfigOverrides) (*agent.Registry, error) {
	cfg, err := agent.LoadConfig(overrides)
	if err != nil {
		return nil, err
	}
	return agent.NewRegistry(cfg)
}
