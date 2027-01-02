package cmd

import (
	"fmt"
	"strings"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/agentavailability"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newAgentCmd(store *state.Store, router *tmuxroute.Router) *cobra.Command {
	cmd := &cobra.Command{
		Use:   "agent",
		Short: "An agent is a coding-agent harness (" + strings.Join(agent.Names(), ", ") + "): ls, models",
	}
	cmd.AddCommand(newAgentLsCmd(store))
	cmd.AddCommand(newAgentModelsCmd(store))
	cmd.AddCommand(newAgentCodexCmd(store, router))
	cmd.AddCommand(newAgentClaudeCmd(store))
	cmd.AddCommand(newAgentPiCmd(store, router))
	cmd.AddCommand(newAgentACPCmd(store, router))
	cmd.AddCommand(newAgentStatuslineCmd())
	return cmd
}

func newAgentLsCmd(store *state.Store) *cobra.Command {
	return &cobra.Command{
		Use:     "ls",
		Aliases: []string{"list"},
		Short:   "List the enabled agents, one name per line",
		Args:    cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			names, err := agentavailability.EnabledNames(store.Root())
			if err != nil {
				return err
			}
			for _, name := range names {
				fmt.Fprintln(cmd.OutOrStdout(), name)
			}
			return nil
		},
	}
}
