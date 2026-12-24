package cmd

import (
	"fmt"
	"sort"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/workerfeed"
	"github.com/spf13/cobra"
)

func newWorkerLogCmd(store *state.Store, router *tmuxroute.Router) *cobra.Command {
	var workerID, masterFlag, beforeText string
	var limit int
	var textOutput, expand, noThinking bool
	cmd := &cobra.Command{
		Use:   "log",
		Short: "Read a master's Worker Log: what its workers said and did",
		Long: `Read a master's Worker Log, the feed of what its workers said and did, newest
page last. --master defaults to the current session, which must be a master.`,
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			masterID := masterFlag
			if masterID == "" {
				id, err := discoverMasterSessionRouted(cmd.Context(), store, router)
				if err != nil {
					return err
				}
				masterID = id
			}
			read := workerfeed.ReadHistory
			if noThinking {
				read = workerfeed.ReadHistoryWithoutThinking
			}
			page, err := read(store.Root(), masterID, workerID, beforeText, limit)
			if err != nil {
				return err
			}
			if textOutput || expand {
				out := cmd.OutOrStdout()
				if rendered := workerfeed.RenderText(page.Entries, expand); rendered != "" {
					if _, err := fmt.Fprintln(out, rendered); err != nil {
						return err
					}
				}
				workerIDs := make([]string, 0, len(page.Errors))
				for id := range page.Errors {
					workerIDs = append(workerIDs, id)
				}
				sort.Strings(workerIDs)
				for _, id := range workerIDs {
					if _, err := fmt.Fprintf(out, "Worker %s: [Error] %s\n", id, page.Errors[id]); err != nil {
						return err
					}
				}
				return nil
			}
			return writeJSON(cmd.OutOrStdout(), page)
		},
	}
	cmd.Flags().StringVar(&masterFlag, "master", "", "master session ID (default: the current session)")
	cmd.Flags().StringVar(&workerID, "worker", "", "show one worker's feed")
	cmd.Flags().IntVar(&limit, "limit", workerfeed.DefaultLimit, "maximum entries to return")
	cmd.Flags().StringVar(&beforeText, "before", "", "return entries before an RFC3339 timestamp or page cursor")
	cmd.Flags().BoolVar(&textOutput, "text", false, "render a human-readable feed")
	cmd.Flags().BoolVar(&expand, "expand", false, "render each tool call with its safe activity summary")
	cmd.Flags().BoolVar(&noThinking, "no-thinking", false, "leave out the workers' thinking entries")
	return cmd
}
