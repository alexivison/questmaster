package cmd

import (
	"context"
	"fmt"
	"io"
	"os"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/guard"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func isGuardInvocation(args []string) bool {
	return len(args) > 1 && args[0] == "guard" && args[1] == "check"
}

// executeGuardFastPath runs `guard check` without building the command tree: a
// harness runs it before every tool call, so it must start fast. Anything it
// does not recognise falls back to cobra.
func executeGuardFastPath(args []string, in io.Reader, out, stderr io.Writer) bool {
	var agent, session string
	for i := 0; i < len(args); i++ {
		arg := args[i]
		switch {
		case arg == "--agent" && i+1 < len(args):
			i++
			agent = args[i]
		case strings.HasPrefix(arg, "--agent="):
			agent = strings.TrimPrefix(arg, "--agent=")
		case arg == "--session" && i+1 < len(args):
			i++
			session = args[i]
		case strings.HasPrefix(arg, "--session="):
			session = strings.TrimPrefix(arg, "--session=")
		default:
			return false
		}
	}
	if agent == "" {
		return false
	}
	runGuardCheck(agent, session, in, out, stderr)
	return true
}

// runGuardCheck decides one tool call and prints the harness's hook output. It
// never fails the hook: a guard that cannot run allows the call and says why on
// stderr, which the hook script logs.
func runGuardCheck(agent, session string, in io.Reader, out, stderr io.Writer) {
	if session == "" {
		session = state.SessionIDFromEnv()
	}
	var stdin io.Reader = in
	if in == nil || stdinLooksInteractive(in) {
		stdin = strings.NewReader("")
	}
	decision, err := guard.Check(guard.Options{
		Harness: agent, Session: session, Root: state.StateRoot(), Stdin: stdin,
	})
	if err != nil {
		fmt.Fprintf(stderr, "guard check (%s, %s): %v\n", agent, session, err)
	}
	_, _ = out.Write(guard.Output(agent, decision))
}

func newGuardCmd(store *state.Store, client *tmux.Client, routes ...*tmuxroute.Router) *cobra.Command {
	cmd := &cobra.Command{
		Use:   "guard",
		Short: "The guard blocks risky worker actions until the master approves: list, approve, deny",
		Long: `The worker guard blocks a few actions that destroy work or leak secrets:
force pushes, hard resets, branch deletes, history rewrites on the default
branch, deletes outside the worker's worktree, process kills by name, and
reads of .env, .env.* and secrets/. It checks workers only, before each tool
call, on Claude, Codex and Pi. <state root>/guard.json turns a rule off:
{"rules": {"process-kill": {"enabled": false}}}.

A blocked worker names a grant ID. Its master looks at the request with
"guard list <worker>", then approves it with "guard approve <worker> <grant>"
(or drops it with "guard deny"). An approval lets the exact same call run once,
in the same directory, within 10 minutes. Only the worker's master, or you
outside any Questmaster session, can decide a grant. The guard catches mistakes;
it is not a security boundary.`,
	}
	cmd.AddCommand(newGuardCheckCmd(), newGuardListCmd(store), newGuardDecideCmd(store, client, true, routes), newGuardDecideCmd(store, client, false, routes))
	return cmd
}

func newGuardCheckCmd() *cobra.Command {
	var agent, session string
	cmd := &cobra.Command{
		Use:    "check --agent claude|codex|pi",
		Hidden: true,
		Short:  "Check one tool call from a harness hook (reads the hook JSON on stdin)",
		Args:   cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			switch agent {
			case guard.HarnessClaude, guard.HarnessCodex, guard.HarnessPi:
			default:
				return fmt.Errorf("--agent must be claude, codex or pi")
			}
			runGuardCheck(agent, session, cmd.InOrStdin(), cmd.OutOrStdout(), cmd.ErrOrStderr())
			return nil
		},
	}
	cmd.Flags().StringVar(&agent, "agent", "", "harness the hook runs in: claude, codex or pi")
	cmd.Flags().StringVar(&session, "session", "", "session to check (default: $QUESTMASTER_SESSION)")
	_ = cmd.MarkFlagRequired("agent")
	return cmd
}

type guardGrantJSON struct {
	ID        string    `json:"id"`
	Worker    string    `json:"worker"`
	Rule      string    `json:"rule"`
	Reason    string    `json:"reason"`
	Tool      string    `json:"tool"`
	Cwd       string    `json:"cwd"`
	Command   string    `json:"command"`
	Status    string    `json:"status"`
	ExpiresAt time.Time `json:"expires_at"`
}

func guardGrantView(g guard.Grant) guardGrantJSON {
	status := "pending"
	if g.Approved() {
		status = "approved"
	}
	return guardGrantJSON{
		ID: g.ID, Worker: g.Worker, Rule: g.Rule, Reason: g.Reason, Tool: g.Tool,
		Cwd: g.Cwd, Command: g.Command, Status: status, ExpiresAt: g.ExpiresAt,
	}
}

// guardWorker reads a worker's manifest and refuses a session that is not one.
func guardWorker(store *state.Store, id string) (state.Manifest, error) {
	if !state.IsValidSessionID(id) {
		return state.Manifest{}, fmt.Errorf("%q is not a questmaster session ID (expected qm-*)", id)
	}
	m, err := store.Read(id)
	if err != nil {
		return state.Manifest{}, fmt.Errorf("read worker %q: %w", id, err)
	}
	if m.AgentSessionType() != "worker" {
		return state.Manifest{}, fmt.Errorf("%q is not a worker session: the guard checks workers only", id)
	}
	return m, nil
}

func newGuardListCmd(store *state.Store) *cobra.Command {
	return &cobra.Command{
		Use:     "list <worker-id>",
		Aliases: []string{"ls"},
		Short:   "Show a worker's pending and approved guard requests",
		Args:    cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			if _, err := guardWorker(store, args[0]); err != nil {
				return err
			}
			grants, err := (&guard.Grants{Root: store.Root()}).List(args[0])
			if err != nil {
				return err
			}
			views := make([]guardGrantJSON, 0, len(grants))
			for _, g := range grants {
				views = append(views, guardGrantView(g))
			}
			return writeJSON(cmd.OutOrStdout(), struct {
				Worker string           `json:"worker"`
				Grants []guardGrantJSON `json:"grants"`
			}{args[0], views})
		},
	}
}

// guardCaller names the session a guard decision comes from, or "" for the
// user outside any Questmaster session. A shell the environment ties to a
// session is that session; one it cannot resolve is refused, not read as the
// user.
func guardCaller(ctx context.Context, store *state.Store, client *tmux.Client, routes []*tmuxroute.Router) (string, error) {
	router, err := commandRouter(store, client, routes)
	if err != nil {
		return "", err
	}
	caller, err := discoverSessionRouted(ctx, store, router)
	if err != nil {
		if os.Getenv(state.SessionEnv) != "" {
			return "", err
		}
		return "", nil
	}
	return caller, nil
}

// guardMayDecide says whether caller (a session ID, or "" for the user) may
// approve or deny the worker's requests: its master, or the user.
func guardMayDecide(worker state.Manifest, caller string) error {
	if caller == "" {
		return nil
	}
	parent := worker.ExtraString("parent_session")
	switch {
	case caller == worker.SessionID:
		return fmt.Errorf("a worker cannot decide its own guard requests: ask your master")
	case parent != "" && caller == parent:
		return nil
	}
	return fmt.Errorf("only %s's master (%s) or the user outside any Questmaster session can decide its guard requests, not %s", worker.SessionID, parent, caller)
}

func newGuardDecideCmd(store *state.Store, client *tmux.Client, approve bool, routes []*tmuxroute.Router) *cobra.Command {
	use, short := "deny <worker-id> <grant-id>", "Drop a worker's guard request"
	if approve {
		use, short = "approve <worker-id> <grant-id>", "Let a worker's blocked call run once"
	}
	return &cobra.Command{
		Use:   use,
		Short: short,
		Long: short + `.

Only the worker's master, or you outside any Questmaster session, can decide.
Run "questmaster guard list <worker-id>" first to see the exact command.
An approval covers that one call, in that directory, for 10 minutes, once.
Tell the worker to retry.`,
		Args: cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			workerID, grantID := args[0], args[1]
			worker, err := guardWorker(store, workerID)
			if err != nil {
				return err
			}
			caller, err := guardCaller(cmd.Context(), store, client, routes)
			if err != nil {
				return fmt.Errorf("cannot tell which session runs this command: %w", err)
			}
			if err := guardMayDecide(worker, caller); err != nil {
				return err
			}
			by := caller
			if by == "" {
				by = "user"
			}
			grants := &guard.Grants{Root: store.Root()}
			var grant guard.Grant
			action := "guard_deny"
			if approve {
				action = "guard_approve"
				grant, err = grants.Approve(workerID, grantID, by)
			} else {
				grant, err = grants.Deny(workerID, grantID)
			}
			if err != nil {
				return fmt.Errorf("%s %s: %w", workerID, grantID, err)
			}
			guard.RecordEvent(store.Root(), &worker, action, grant, by, time.Now())
			view := guardGrantView(grant)
			if !approve {
				view.Status = "denied"
			}
			out := struct {
				guardGrantJSON
				DecidedBy string `json:"decided_by"`
				Note      string `json:"note,omitempty"`
			}{guardGrantJSON: view, DecidedBy: by}
			if approve {
				out.Note = "Tell the worker to retry the exact same call. It runs once, within 10 minutes."
			}
			return writeJSON(cmd.OutOrStdout(), out)
		},
	}
}
