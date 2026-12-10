package cmd

import (
	"fmt"

	"github.com/alexivison/questmaster/internal/modelsuggest"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newSpawnCmd(store *state.Store, client *tmux.Client, repoRoot string, routers ...*tmuxroute.Router) *cobra.Command {
	var router *tmuxroute.Router
	if len(routers) > 0 {
		router = routers[0]
	}
	var opts struct {
		cwd             string
		agentFlags      sessionAgentFlags
		prompt          string
		promptFile      string
		fromApp         bool
		model           string
		chrome          bool
		reasoningEffort string
	}

	cmd := &cobra.Command{
		Use:   "spawn [master-id] [title]",
		Short: "Spawn a worker session from a master",
		Long: `Spawn a worker session from a master.

If master-id is omitted, discovers the current tmux session and validates
it is a master session. A worker title is required and may contain at most
16 Unicode characters (runes). It must be unique among the master's workers,
running or stopped, ignoring case and surrounding spaces; a clash is refused
and names the existing worker.`,
		Args: cobra.MaximumNArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			ctx := cmd.Context()
			var masterID, title string
			switch len(args) {
			case 2:
				masterID, title = args[0], args[1]
			case 1:
				// Single arg is always treated as title. Master is auto-discovered.
				// Use the two-arg form to specify master-id explicitly.
				title = args[0]
			}
			if masterID == "" {
				id, err := discoverMasterSession(ctx, store, client)
				if err != nil {
					return err
				}
				masterID = id
			}
			userPrompt, err := promptFromFlags(cmd, opts.prompt, opts.promptFile)
			if err != nil {
				return err
			}

			masterManifest, err := store.Read(masterID)
			if err != nil {
				return fmt.Errorf("read master manifest: %w", err)
			}

			registry, err := session.WorkerSpawnRegistry(masterManifest, opts.agentFlags.ConfigOverrides())
			if err != nil {
				return err
			}
			resumeIDs, err := opts.agentFlags.ResolveResumeIDs(registry, cmd.Flags().Changed("resume-agent"))
			if err != nil {
				return err
			}
			svc := session.NewService(store, client, repoRoot, registry)
			if router != nil {
				svc.Router = router
			}
			svc.ReasoningEfforts = modelsuggest.ResolveReasoningEfforts
			result, err := svc.Spawn(cmd.Context(), masterID, session.SpawnOpts{
				Title:           title,
				Cwd:             opts.cwd,
				ResumeIDs:       resumeIDs,
				Prompt:          userPrompt,
				Detached:        true, // shell wrappers handle attach
				Registry:        registry,
				FromApp:         opts.fromApp,
				Model:           opts.model,
				ReasoningEffort: opts.reasoningEffort,
				Chrome:          opts.chrome,
			})
			if err != nil {
				return err
			}

			w := cmd.OutOrStdout()
			return writeJSON(w, struct {
				SessionID  string `json:"session_id"`
				MasterID   string `json:"master_id"`
				RuntimeDir string `json:"runtime_dir"`
				Cwd        string `json:"cwd"`
				Title      string `json:"title,omitempty"`
			}{
				SessionID:  result.SessionID,
				MasterID:   masterID,
				RuntimeDir: result.RuntimeDir,
				Cwd:        result.Cwd,
				Title:      title,
			})
		},
	}

	cmd.Flags().StringVar(&opts.cwd, "cwd", "", "working directory (default: master's cwd)")
	opts.agentFlags.AddFlags(cmd)
	addDeprecatedLayoutFlag(cmd)
	cmd.Flags().StringVar(&opts.prompt, "prompt", "", "initial prompt for the worker's agent")
	cmd.Flags().StringVar(&opts.promptFile, "prompt-file", "", "read initial prompt from a file, or '-' for stdin")
	cmd.Flags().StringVar(&opts.model, "model", "", "override the worker model")
	cmd.Flags().StringVar(&opts.reasoningEffort, "reasoning-effort", "", "override worker reasoning effort (valid levels depend on the agent harness)")
	cmd.Flags().BoolVar(&opts.chrome, "chrome", false, "start the worker with Claude in Chrome (claude --chrome; Claude workers only)")
	cmd.Flags().BoolVar(&opts.fromApp, "from-app", false, "deprecated compatibility no-op")

	return cmd
}
