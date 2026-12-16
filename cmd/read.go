package cmd

import (
	"fmt"

	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newReadCmd(store *state.Store, client *tmux.Client, routes ...*tmuxroute.Router) *cobra.Command {
	var limit int
	var textOut, noThinking bool

	cmd := &cobra.Command{
		Use:   "read <session-id>",
		Short: "Read what a session's agent has done lately (master or worker)",
		Long: `Read what a session's agent has done lately, from its recorded feed (or its
pane for a plain shell). --limit bounds how many lines come back.

Example:
  questmaster session read qm-1234567890 --limit 30 --text`,
		Args: cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			router, err := commandRouter(store, client, routes)
			if err != nil {
				return err
			}
			svc := message.NewServiceWithRouter(store, router)
			read := svc.Read
			if noThinking {
				read = svc.ReadWithoutThinking
			}
			output, err := read(cmd.Context(), args[0], limit)
			if err != nil {
				return err
			}
			if textOut {
				fmt.Fprintln(cmd.OutOrStdout(), output)
				return nil
			}
			return writeJSON(cmd.OutOrStdout(), struct {
				SessionID string `json:"session_id"`
				Output    string `json:"output"`
			}{SessionID: args[0], Output: output})
		},
	}

	cmd.Flags().IntVar(&limit, "limit", 50, "number of lines to read")
	cmd.Flags().BoolVar(&textOut, "text", false, "print plain text")
	cmd.Flags().BoolVar(&noThinking, "no-thinking", false, "leave out the agent's thinking entries")
	return cmd
}
