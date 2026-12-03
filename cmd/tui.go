package cmd

import (
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newTUICmd(store *state.Store, client *tmux.Client, repoRoot string, router *tmuxroute.Router) *cobra.Command {
	return &cobra.Command{
		Use:   "tui <worker-id>",
		Short: "Switch a headless worker to its interactive TUI",
		Long: `Interrupt a headless worker, stop its headless harness and resume the same
conversation as an interactive TUI in its pane. The worker stays a TUI, including
after a restart, until it returns to headless (questmaster headless, or the daemon
once the TUI has been left idle). A Claude worker cut off mid-turn carries on with
that task in the TUI and answers the messages that arrived meanwhile; an idle one
waits. A stopped worker has no launcher to ask: it is continued directly as a TUI,
resuming the same conversation. A worker already running as a TUI is left alone.`,
		Args: cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			svc := session.NewService(store, client, repoRoot)
			if router != nil {
				svc.Router = router
			}
			result, err := svc.SwitchToTUI(cmd.Context(), args[0])
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), result)
		},
	}
}
