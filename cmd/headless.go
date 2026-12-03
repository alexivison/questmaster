//go:build linux || darwin

package cmd

import (
	"github.com/alexivison/questmaster/internal/modelsuggest"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newHeadlessCmd(store *state.Store, client *tmux.Client, repoRoot string, router *tmuxroute.Router) *cobra.Command {
	return &cobra.Command{
		Use:   "headless <worker-id>",
		Short: "Return a TUI worker to headless mode",
		Long: `Stop a worker's interactive TUI and resume the same conversation under its
headless launcher in the same pane: the reverse of questmaster tui. The model and
reasoning effort the TUI last ran with (a /model typed there) carry over. The daemon
does the same for a TUI worker that has been left idle with nobody attached.

Only a worker running as a TUI switches. A master, a worker that is already headless,
a stopped worker, and a TUI that is working, blocked, still starting, showing a
dialog or holding typed text are refused, and the refusal says why.`,
		Args: cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			svc := session.NewService(store, client, repoRoot)
			svc.ReasoningEfforts = modelsuggest.ResolveReasoningEfforts
			if router != nil {
				svc.Router = router
			}
			result, err := svc.SwitchToHeadless(cmd.Context(), args[0])
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), result)
		},
	}
}
