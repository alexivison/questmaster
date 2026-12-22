package cmd

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"github.com/alexivison/questmaster/internal/modelsuggest"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/worktree"
	"github.com/spf13/cobra"
)

func newWorkerSpawnCmd(store *state.Store, client *tmux.Client, repoRoot string, routers ...*tmuxroute.Router) *cobra.Command {
	var router *tmuxroute.Router
	if len(routers) > 0 {
		router = routers[0]
	}
	var opts struct {
		cwd             string
		agentFlags      sessionAgentFlags
		prompt          string
		promptFile      string
		model           string
		chrome          bool
		reasoningEffort string
		masterID        string
		worktree        string
		base            string
		noSetup         bool
	}

	cmd := &cobra.Command{
		Use:   "spawn <title>",
		Short: "Spawn a worker session from a master",
		Long: `Spawn a worker session from a master and print its ID.

--master defaults to the current session, which must be a master. A worker
title is required and may contain at most 16 Unicode characters (runes). It
must be unique among the master's workers, running or stopped, ignoring case
and surrounding spaces; a clash is refused and names the existing worker.

--worktree <branch> makes a git worktree for the worker and starts it there. The
repository is the one that holds the master's cwd, or --cwd. The worktree goes to
<main checkout>-worktrees/<branch, slashes as dashes>; an existing path is refused.
  A new branch starts at the remote's default branch, just fetched, or at --base,
  and has no upstream. An existing local branch is checked out as it is, and one
  that is only on the remote is checked out tracking it; a branch checked out
  elsewhere is refused.
  .worktreeinclude (gitignore syntax) names files to copy from the main checkout.
  Only a file git ignores both there and in the new worktree is copied; a file the
  new branch does not ignore is skipped and named on stderr.
  .questmaster/worktree-setup, when executable, then runs in the new worktree for
  at most 5 minutes, with ` + worktree.MainCheckoutEnv + ` set to the main checkout.
  --no-setup skips it. Give the command a tool timeout that covers the script.
Both files are read from the remote's default branch, not from <branch>. A spawn
that fails removes the worktree and branch it made, unless the agent had started.
Nothing else removes a worktree: run git worktree remove when it is done with.

Example:
  questmaster worker spawn "Fix login" --prompt-file brief.md
  questmaster worker spawn "Fix login" --worktree fix/login --prompt-file brief.md
  questmaster worker spawn Review --agent codex --prompt "Review PR 42"`,
		Args: cobra.MaximumNArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			ctx := cmd.Context()
			useWorktree := cmd.Flags().Changed("worktree")
			if useWorktree && opts.worktree == "" {
				return errors.New("--worktree needs a branch name")
			}
			if !useWorktree && (cmd.Flags().Changed("base") || opts.noSetup) {
				return errors.New("--base and --no-setup need --worktree")
			}
			var title string
			if len(args) > 0 {
				title = args[0]
			}
			masterID := opts.masterID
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
			var made *worktree.Worktree
			var prepareCwd func(context.Context, string) (session.Cwd, error)
			if useWorktree {
				// An interrupt has to undo the worktree, so it cancels the spawn instead of
				// ending the process. A write to a closed stderr must not end it either:
				// with SIGPIPE taken, the write only fails.
				var stop context.CancelFunc
				ctx, stop = signal.NotifyContext(ctx, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
				defer stop()
				broken := make(chan os.Signal, 1)
				signal.Notify(broken, syscall.SIGPIPE)
				defer signal.Stop(broken)
				prepareCwd = func(ctx context.Context, cwd string) (session.Cwd, error) {
					var err error
					made, err = worktree.Create(ctx, worktree.Options{
						Dir: cwd, Branch: opts.worktree, Base: opts.base, NoSetup: opts.noSetup, Log: cmd.ErrOrStderr(),
					})
					if err != nil {
						return session.Cwd{}, err
					}
					return session.Cwd{Path: made.Path, Undo: made.Remove}, nil
				}
			}
			result, err := svc.Spawn(ctx, masterID, session.SpawnOpts{
				Title:           title,
				Cwd:             opts.cwd,
				ResumeIDs:       resumeIDs,
				Prompt:          userPrompt,
				Detached:        true, // shell wrappers handle attach
				Registry:        registry,
				Model:           opts.model,
				ReasoningEffort: opts.reasoningEffort,
				Chrome:          opts.chrome,
				PrepareCwd:      prepareCwd,
			})
			if err != nil {
				return err
			}

			output := struct {
				SessionID  string `json:"session_id"`
				MasterID   string `json:"master_id"`
				RuntimeDir string `json:"runtime_dir"`
				Cwd        string `json:"cwd"`
				Title      string `json:"title,omitempty"`
				Worktree   string `json:"worktree,omitempty"`
				Branch     string `json:"branch,omitempty"`
			}{
				SessionID:  result.SessionID,
				MasterID:   masterID,
				RuntimeDir: result.RuntimeDir,
				Cwd:        result.Cwd,
				Title:      title,
			}
			if made != nil {
				output.Worktree, output.Branch = made.Path, made.Branch
			}
			return writeJSON(cmd.OutOrStdout(), output)
		},
	}

	cmd.Flags().StringVar(&opts.cwd, "cwd", "", "working directory (default: master's cwd)")
	cmd.Flags().StringVar(&opts.worktree, "worktree", "", "start the worker in a new git worktree with this `branch` checked out")
	cmd.Flags().StringVar(&opts.base, "base", "", "commit a new --worktree branch starts from (default: the remote's default branch, fetched)")
	cmd.Flags().BoolVar(&opts.noSetup, "no-setup", false, "with --worktree, skip .questmaster/worktree-setup")
	opts.agentFlags.AddFlags(cmd)
	cmd.Flags().StringVar(&opts.prompt, "prompt", "", "initial prompt for the worker's agent")
	cmd.Flags().StringVar(&opts.promptFile, "prompt-file", "", "read initial prompt from a file, or '-' for stdin")
	cmd.Flags().StringVar(&opts.model, "model", "", "override the worker model")
	cmd.Flags().StringVar(&opts.reasoningEffort, "reasoning-effort", "", "override worker reasoning effort (valid levels depend on the agent harness)")
	cmd.Flags().BoolVar(&opts.chrome, "chrome", false, "start the worker with Claude in Chrome (claude --chrome; Claude workers only)")
	cmd.Flags().StringVar(&opts.masterID, "master", "", "master session ID (default: the current session)")

	return cmd
}
