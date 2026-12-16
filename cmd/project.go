package cmd

import (
	"github.com/alexivison/questmaster/internal/sessiontheme"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newProjectCmd(store *state.Store, router *tmuxroute.Router) *cobra.Command {
	cmd := &cobra.Command{
		Use:   "project",
		Short: "A project groups sessions, quests and artifacts: color",
	}
	cmd.AddCommand(newProjectColorCmd(store, router))
	return cmd
}

func newProjectColorCmd(store *state.Store, router *tmuxroute.Router) *cobra.Command {
	return &cobra.Command{
		Use:   "color <repo-identity> <color>",
		Short: "Set or clear a project's display color",
		Args:  cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			color, err := cleanDisplayColorArg(args[1])
			if err != nil {
				return err
			}
			if err := state.NewRepoColorStore(store.Root()).Set(args[0], color); err != nil {
				return err
			}
			if err := sessiontheme.Sync(cmd.Context(), store, router, ""); err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), struct {
				RepoIdentity string `json:"repo_identity"`
				Color        string `json:"color"`
				Recolored    bool   `json:"recolored"`
			}{RepoIdentity: args[0], Color: color, Recolored: true})
		},
	}
}
