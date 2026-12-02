package cmd

import (
	"context"
	"errors"
	"os"
	"time"

	"github.com/alexivison/questmaster/internal/claudeheadless"
	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newAgentClaudeCmd(store *state.Store, client *tmux.Client, routes ...*tmuxroute.Router) *cobra.Command {
	var binary, resume, prompt string
	cmd := &cobra.Command{
		Use: "claude [flags] -- [Claude session flags]", Short: "Run a headless Claude worker and switch it to its TUI on request", Hidden: true,
		RunE: func(cmd *cobra.Command, args []string) error {
			sessionID := state.SessionIDFromEnv()
			if !state.IsValidSessionID(sessionID) {
				return errors.New("headless Claude must run inside a managed session")
			}
			err := claudeheadless.Run(cmd.Context(), claudeheadless.Options{
				Binary: binary, RuntimeDir: os.Getenv(state.RuntimeDirEnv), SessionID: sessionID,
				Store: store, ResumeID: resume, Prompt: prompt, Args: args,
				// A question reaches the master the way any worker report does.
				Report: func(ctx context.Context, text string) error {
					router, err := commandRouter(store, client, routes)
					if err != nil {
						return err
					}
					_, err = message.NewServiceWithRouter(store, router).Report(ctx, sessionID, text)
					return err
				},
				RecordFailure: func(text string) error {
					return recordWorkerFailure(store, sessionID, "claude", text, false, time.Now().UTC())
				},
			})
			recordLauncherExit(store, sessionID, "claude", err)
			return err
		},
	}
	cmd.Flags().StringVar(&binary, "binary", "", "resolved Claude executable")
	cmd.Flags().StringVar(&resume, "resume", "", "Claude conversation to resume")
	cmd.Flags().StringVar(&prompt, "prompt", "", "first user turn")
	return cmd
}
