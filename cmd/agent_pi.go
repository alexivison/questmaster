package cmd

import (
	"context"
	"errors"
	"os"

	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/piheadless"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newAgentPiCmd(store *state.Store, client *tmux.Client, routes ...*tmuxroute.Router) *cobra.Command {
	var binary, resume, prompt string
	cmd := &cobra.Command{
		Use: "pi [flags] -- [Pi session flags]", Short: "Run a headless Pi worker and switch it to its TUI on request", Hidden: true,
		RunE: func(cmd *cobra.Command, args []string) error {
			sessionID := state.SessionIDFromEnv()
			if !state.IsValidSessionID(sessionID) {
				return errors.New("headless Pi must run inside a managed session")
			}
			err := piheadless.Run(cmd.Context(), piheadless.Options{
				Binary: binary, RuntimeDir: os.Getenv(state.RuntimeDirEnv), SessionID: sessionID,
				Store: store, ResumeID: resume, Prompt: prompt, Args: args,
				// A dialog's question reaches the master the way any worker report does.
				Report: func(ctx context.Context, text string) error {
					router, err := commandRouter(store, client, routes)
					if err != nil {
						return err
					}
					_, err = message.NewServiceWithRouter(store, router).Report(ctx, sessionID, text)
					return err
				},
				ClosedMidTurn: closedMidTurnRecorder(store, sessionID),
			})
			recordLauncherExit(store, sessionID, "pi", err)
			return err
		},
	}
	cmd.Flags().StringVar(&binary, "binary", "", "resolved Pi executable")
	cmd.Flags().StringVar(&resume, "resume", "", "Pi conversation to resume")
	cmd.Flags().StringVar(&prompt, "prompt", "", "first user turn")
	return cmd
}
