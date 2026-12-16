package cmd

import (
	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

type workersJSONOutput struct {
	MasterID string               `json:"master_id"`
	Workers  []message.WorkerInfo `json:"workers"`
}

func newWorkerLsCmd(store *state.Store, client *tmux.Client, routes ...*tmuxroute.Router) *cobra.Command {
	var masterFlag string
	cmd := &cobra.Command{
		Use:     "ls",
		Aliases: []string{"list"},
		Short:   "List a master's workers with their status",
		Long: `List a master's workers with their status.

--master defaults to the current session, which must be a master.`,
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			ctx := cmd.Context()
			router, err := commandRouter(store, client, routes)
			if err != nil {
				return err
			}
			masterID := masterFlag
			if masterID == "" {
				id, err := discoverMasterSessionRouted(ctx, store, router)
				if err != nil {
					return err
				}
				masterID = id
			}

			svc := message.NewServiceWithRouter(store, router)
			workers, err := svc.Workers(ctx, masterID)
			if err != nil {
				return err
			}

			return writeJSON(cmd.OutOrStdout(), workersJSONOutput{
				MasterID: masterID,
				Workers:  workers,
			})
		},
	}
	cmd.Flags().StringVar(&masterFlag, "master", "", "master session ID (default: the current session)")
	return cmd
}
