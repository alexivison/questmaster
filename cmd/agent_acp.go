package cmd

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/alexivison/questmaster/internal/acpheadless"
	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

// acpHomeName is the directory, in a session's state directory, that an ACP
// agent keeps its configuration and conversations in. It is not in the runtime
// directory, which closing a session removes: a Continue resumes from it. Delete
// and prune remove it with the session.
const acpHomeName = "acp"

func newAgentACPCmd(store *state.Store, router *tmuxroute.Router) *cobra.Command {
	var opts acpheadless.Options
	cmd := &cobra.Command{
		Use: "acp <agent> [flags]", Short: "Run a headless worker over the Agent Client Protocol", Hidden: true,
		Args: cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			spec := agent.SpecOf(args[0])
			if spec.ACP == nil {
				return fmt.Errorf("%q does not speak the Agent Client Protocol", args[0])
			}
			sessionID := state.SessionIDFromEnv()
			if !state.IsValidSessionID(sessionID) {
				return errors.New("a headless ACP agent must run inside a managed session")
			}
			questmaster, err := os.Executable()
			if err != nil {
				return err
			}
			opts.Agent, opts.ResumeKey, opts.DisplayName, opts.Profile = spec.Name, spec.ResumeKey, spec.DisplayName, spec.ACP
			opts.RuntimeDir, opts.SessionID, opts.Store = os.Getenv(state.RuntimeDirEnv), sessionID, store
			opts.Home = filepath.Join(state.SessionStateDir(store.Root(), sessionID), acpHomeName)
			opts.Questmaster = questmaster
			// A question reaches the master the way any worker report does.
			opts.Report = func(ctx context.Context, text string) error {
				return reportToMaster(ctx, store, router, sessionID, text)
			}
			opts.Emit = acpEmitter(store, router, spec.Name, sessionID)
			opts.ClosedMidTurn = closedMidTurnRecorder(store, sessionID)
			err = acpheadless.Run(cmd.Context(), opts)
			recordLauncherExit(store, sessionID, spec.Name, err)
			return err
		},
	}
	cmd.Flags().StringVar(&opts.Binary, "binary", "", "resolved agent executable")
	cmd.Flags().StringVar(&opts.ResumeID, "resume", "", "conversation to resume")
	cmd.Flags().StringVar(&opts.Prompt, "prompt", "", "first user turn")
	cmd.Flags().StringVar(&opts.SystemPrompt, "system-prompt", "", "text appended to the agent's system prompt")
	cmd.Flags().StringVar(&opts.Model, "model", "", "model to select")
	cmd.Flags().StringVar(&opts.ReasoningEffort, "reasoning-effort", "", "thought level to select")
	return cmd
}

// acpEmitter records the launcher's events as the hooks of a harness do, in this
// process. Errors go to the session's hook-errors.log only, so the pane stays
// empty.
func acpEmitter(store *state.Store, router *tmuxroute.Router, agentName, sessionID string) func(string, []byte) {
	client := newDaemonTmuxClient(store.Root())
	runner := newHookRunner(store, client)
	runner.initialTmuxClient = client
	runner.TmuxRouter = router
	return func(action string, payload []byte) {
		runHook(runner, hookOptions{agent: agentName, action: action, session: sessionID, stdin: payload}, io.Discard)
	}
}
