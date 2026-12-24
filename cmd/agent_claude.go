package cmd

import (
	"errors"
	"os"
	"time"

	"github.com/alexivison/questmaster/internal/claudeheadless"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/spf13/cobra"
)

func newAgentClaudeCmd(store *state.Store) *cobra.Command {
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
				RecordFailure: func(text string) error {
					return recordWorkerFailure(store, sessionID, "claude", text, false, time.Now().UTC())
				},
				ClosedMidTurn: closedMidTurnRecorder(store, sessionID),
				RecordUsage: func(reading state.UsageReading) error {
					return state.RecordUsage(store.Root(), state.UsageAccountClaude, reading, time.Now())
				},
				RenewUsage: func(reading state.UsageReading) error {
					return state.RenewUsage(store.Root(), state.UsageAccountClaude, reading, time.Now())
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
