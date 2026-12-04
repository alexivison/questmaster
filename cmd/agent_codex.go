package cmd

import (
	"context"
	"errors"
	"os"
	"time"

	"github.com/alexivison/questmaster/internal/codexnative"
	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/workerfeed"
	"github.com/spf13/cobra"
)

func newAgentCodexCmd(store *state.Store, client *tmux.Client, routes ...*tmuxroute.Router) *cobra.Command {
	var binary, resume, prompt string
	var headless bool
	var settings []string
	cmd := &cobra.Command{
		Use: "codex [flags] -- [TUI arguments]", Short: "Run a session-owned Codex app-server, headless or with its TUI", Hidden: true,
		RunE: func(cmd *cobra.Command, args []string) error {
			opts := codexnative.Options{
				Binary: binary, RuntimeDir: os.Getenv(state.RuntimeDirEnv), Config: settings, Args: args,
				In: cmd.InOrStdin(), Out: cmd.OutOrStdout(), Err: cmd.ErrOrStderr(),
			}
			if headless {
				sessionID := state.SessionIDFromEnv()
				if !state.IsValidSessionID(sessionID) {
					return errors.New("headless Codex must run inside a managed session")
				}
				opts.Headless, opts.SessionID, opts.Store = true, sessionID, store
				opts.ResumeID, opts.Prompt = resume, prompt
				// A question reaches the master the way any worker report does.
				opts.Report = func(ctx context.Context, text string) error {
					router, err := commandRouter(store, client, routes)
					if err != nil {
						return err
					}
					_, err = message.NewServiceWithRouter(store, router).Report(ctx, sessionID, text)
					return err
				}
				opts.RecordThinking = thinkingRecorder(store, sessionID)
				opts.RecordStatus = func(text string, at time.Time) error {
					return recordWorkerFailure(store, sessionID, "codex", text, false, at)
				}
				opts.ClosedMidTurn = closedMidTurnRecorder(store, sessionID)
			}
			// The session lifecycle already checked availability before preparing the native runtime.
			err := codexnative.Run(cmd.Context(), opts)
			if headless {
				recordLauncherExit(store, opts.SessionID, "codex", err)
			}
			return err
		},
	}
	cmd.Flags().StringVar(&binary, "binary", "", "resolved Codex executable")
	cmd.Flags().StringArrayVar(&settings, "config", nil, "session configuration override")
	cmd.Flags().BoolVar(&headless, "headless", false, "run without a TUI until a jump asks for one")
	cmd.Flags().StringVar(&resume, "resume", "", "Codex thread to resume (headless)")
	cmd.Flags().StringVar(&prompt, "prompt", "", "first user turn (headless)")
	return cmd
}

// thinkingRecorder returns the launcher's recorder of a headless Codex worker's
// reasoning summaries: each goes to the worker's thinking log and its plate. Only a
// worker's is recorded: nothing reads a master's, and a master does not run headless.
// The session's type is read once, here, since it does not change while the session
// runs. Reasoning can quote what the model read, so credentials go first.
func thinkingRecorder(store *state.Store, sessionID string) func(text string, at time.Time) error {
	manifest, err := store.Read(sessionID)
	if err != nil {
		return func(string, time.Time) error { return err }
	}
	if manifest.AgentSessionType() != "worker" {
		return func(string, time.Time) error { return nil }
	}
	return func(text string, at time.Time) error {
		return workerfeed.RecordChatEntryAt(store.Root(), sessionID, workerfeed.KindThinking, redactCredentials(text), at)
	}
}
