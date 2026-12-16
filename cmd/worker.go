package cmd

import (
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newWorkerCmd(store *state.Store, client *tmux.Client, repoRoot string, router *tmuxroute.Router) *cobra.Command {
	cmd := &cobra.Command{
		Use:   "worker",
		Short: "A worker is a session a master spawned for one task: spawn, ls, log, tui, headless",
		Long: `A worker is a session a master spawned to do one task. It reports back to its
master with "send master". Workers run headless (no terminal UI) unless one is
switched to its TUI. spawn, ls and log take --master (default: the current
session, which must be a master); tui and headless take a worker ID.`,
	}
	cmd.AddCommand(
		newWorkerSpawnCmd(store, client, repoRoot, router),
		newWorkerLsCmd(store, client, router),
		newWorkerLogCmd(store, client),
		newTUICmd(store, client, repoRoot, router),
		newHeadlessCmd(store, client, repoRoot, router),
	)
	return cmd
}
