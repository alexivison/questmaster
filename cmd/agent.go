package cmd

import (
	"fmt"

	"github.com/alexivison/questmaster/internal/agentavailability"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newAgentCmd(store *state.Store, client *tmux.Client, routes ...*tmuxroute.Router) *cobra.Command {
	cmd := &cobra.Command{
		Use:   "agent",
		Short: "Query enabled agents",
	}
	cmd.AddCommand(newAgentQueryCmd(store))
	cmd.AddCommand(newAgentCodexCmd(store, client, routes...))
	cmd.AddCommand(newAgentClaudeCmd(store, client, routes...))
	cmd.AddCommand(newAgentPiCmd(store, client, routes...))
	return cmd
}

func newAgentQueryCmd(store *state.Store) *cobra.Command {
	return &cobra.Command{
		Use:   "query <mode>",
		Short: "Query agent config for hooks and scripts",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			switch args[0] {
			case "names":
				names, err := agentavailability.EnabledNames(store.Root())
				if err != nil {
					return err
				}
				for _, name := range names {
					fmt.Fprintln(cmd.OutOrStdout(), name)
				}
				return nil
			default:
				return fmt.Errorf("unknown query %q", args[0])
			}
		},
	}
}
