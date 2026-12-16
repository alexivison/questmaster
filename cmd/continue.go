package cmd

import (
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newContinueCmd(store *state.Store, client *tmux.Client, repoRoot string, routers ...*tmuxroute.Router) *cobra.Command {
	var router *tmuxroute.Router
	if len(routers) > 0 {
		router = routers[0]
	}
	cmd := &cobra.Command{
		Use:   "continue <session-id>",
		Short: "Resume a stopped session (a master also revives its workers)",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			sessionID := args[0]
			if _, err := store.Read(sessionID); err != nil {
				return err
			}
			svc := session.NewService(store, client, repoRoot)
			if router != nil {
				svc.Router = router
			}
			result, err := svc.Continue(cmd.Context(), sessionID)
			if err != nil {
				return err
			}

			return writeJSON(cmd.OutOrStdout(), result)
		},
	}
	return cmd
}
