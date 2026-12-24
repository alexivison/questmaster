package cmd

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"runtime/debug"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/daemon"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxconfig"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

// stampedVersion is set at link time by the app build
// (-ldflags "-X github.com/alexivison/questmaster/cmd.stampedVersion=<git describe>"),
// so the bundled qm reports the same version as the app's Info.plist.
var stampedVersion string

func appVersion() string {
	if stampedVersion != "" {
		return stampedVersion
	}
	info, ok := debug.ReadBuildInfo()
	if !ok || info.Main.Version == "" || info.Main.Version == "(devel)" {
		return "dev"
	}
	return info.Main.Version
}

// cliSendTimeout bounds one CLI send to a pane, lock wait to the look after Enter. A
// send holds the pane's lock for 290-370 ms (measured on tmux 3.8), so 7s lets about
// 17 queued senders through where tmux.DefaultSendTimeout lets about five. The
// daemon keeps the default: an alert that fails to send is retried on the next
// tick.
const cliSendTimeout = 7 * time.Second

// newCLITmuxClient is the tmux client CLI commands use.
func newCLITmuxClient(root string) *tmux.Client {
	paths := tmuxconfig.Paths(root)
	client := tmux.NewClient(tmux.DefaultServer(paths.Config, paths.Enforced))
	client.SendTimeout = cliSendTimeout
	return client
}

// Option configures a root command. Used for test injection.
type Option func(*rootOpts)

type rootOpts struct {
	store    *state.Store
	client   *tmux.Client
	router   *tmuxroute.Router
	repoRoot string
}

// WithDeps injects the state store and tmux client (used in tests).
func WithDeps(store *state.Store, client *tmux.Client) Option {
	return func(o *rootOpts) {
		o.store = store
		o.client = client
	}
}

// WithTmuxRouter injects private-socket routes for CLI tests.
func WithTmuxRouter(router *tmuxroute.Router) Option {
	return func(o *rootOpts) { o.router = router }
}

// NewRootCmd creates the root cobra command.
func NewRootCmd(opts ...Option) *cobra.Command {
	var o rootOpts
	for _, apply := range opts {
		apply(&o)
	}

	// Lazy-init defaults for production use.
	// OpenStore (no MkdirAll) keeps read-only commands safe to run
	// when the state directory does not yet exist.
	if o.store == nil {
		o.store = state.OpenStore(state.StateRoot())
		// Project memory became instructions: move an old note over, once. A failure
		// is logged and never fails a command.
		if err := state.MigrateMemory(o.store.Root(), os.Stderr); err != nil {
			fmt.Fprintf(os.Stderr, "questmaster: warning: %v\n", err)
		}
	}
	if o.client == nil {
		o.client = newCLITmuxClient(o.store.Root())
	}
	if o.repoRoot == "" {
		o.repoRoot = os.Getenv("PARTY_REPO_ROOT")
	}
	router, routerErr := o.router, error(nil)
	if router == nil {
		router, routerErr = tmuxroute.NewProduction(o.store, o.client)
	}

	root := &cobra.Command{
		Use:   "questmaster",
		Short: "CLI for questmaster sessions",
		Long: `questmaster (also called qm inside managed sessions) manages coding-agent sessions.
Run "questmaster <command> --help" for one command's flags and an example.

To open the native macOS app, open Questmaster from Applications or Spotlight.
When invoked with no subcommand, this CLI shows help.`,
		SilenceUsage:  true,
		SilenceErrors: true,
		RunE: func(cmd *cobra.Command, _ []string) error {
			return cmd.Help()
		},
	}
	root.CompletionOptions.DisableDefaultCmd = true
	skillsCmd := newSkillsCmd()
	if routerErr != nil {
		root.PersistentPreRunE = func(cmd *cobra.Command, _ []string) error {
			if commandWithin(cmd, skillsCmd) {
				return nil
			}
			if cmd.Name() == "session-closed" && cmd.Parent() != nil && cmd.Parent().Name() == "tmux" {
				return nil
			}
			return routerErr
		}
	}

	sessionCmd := newSessionCmd(o.store, o.client, o.repoRoot, router, routerErr)
	workerCmd := newWorkerCmd(o.store, o.client, o.repoRoot, router)
	sendCmd := newSendCmd(o.store, o.client, router)
	ensureDaemonOnHandoffGate(o.store, subcommand(sessionCmd, "continue"), subcommand(sessionCmd, "delete"),
		subcommand(workerCmd, "spawn"), subcommand(workerCmd, "tui"), subcommand(workerCmd, "headless"), sendCmd)

	root.AddCommand(sendCmd)
	root.AddCommand(sessionCmd)
	root.AddCommand(workerCmd)
	root.AddCommand(newQuestCmd(o.store, o.client, o.repoRoot, router))
	root.AddCommand(newArtifactCmd(o.store, o.client))
	root.AddCommand(newPRCmd(o.store, o.client))
	root.AddCommand(newGuardCmd(o.store, o.client, router))
	root.AddCommand(newInstructionsCmd(o.store))
	root.AddCommand(newAgentCmd(o.store, o.client, router))
	root.AddCommand(newProjectCmd(o.store, router))
	root.AddCommand(newHooksCmd())
	root.AddCommand(skillsCmd)
	root.AddCommand(newTmuxCmd(o.store, router, routerErr))
	root.AddCommand(newDaemonCmd(o.store, router, routerErr))
	root.AddCommand(newVersionCmd())
	root.AddCommand(newHookCmd(o.store, o.client, router))

	rejectUnknownSubcommands(root)

	return root
}

// rejectUnknownSubcommands makes every command group fail on a word it does
// not know. Cobra prints help and exits 0 for "questmaster agent query", which
// hides a stale command name from an agent that read it in an old prompt.
func rejectUnknownSubcommands(parent *cobra.Command) {
	for _, c := range parent.Commands() {
		if len(c.Commands()) == 0 {
			continue
		}
		if c.RunE == nil && c.Run == nil {
			c.Args = cobra.ArbitraryArgs
			c.RunE = func(cmd *cobra.Command, args []string) error {
				if len(args) > 0 {
					return fmt.Errorf("unknown command %q for %q", args[0], cmd.CommandPath())
				}
				return cmd.Help()
			}
		}
		rejectUnknownSubcommands(c)
	}
}

// subcommand returns the direct child of parent named name. The names are fixed
// in code, so a miss is a programming error.
func subcommand(parent *cobra.Command, name string) *cobra.Command {
	for _, c := range parent.Commands() {
		if c.Name() == name {
			return c
		}
	}
	panic("cmd: no subcommand " + name + " under " + parent.Name())
}

func commandWithin(cmd, ancestor *cobra.Command) bool {
	for current := cmd; current != nil; current = current.Parent() {
		if current == ancestor {
			return true
		}
	}
	return false
}

func newVersionCmd() *cobra.Command {
	var jsonOutput bool
	cmd := &cobra.Command{
		Use:   "version",
		Short: "Print the questmaster version",
		RunE: func(cmd *cobra.Command, _ []string) error {
			if jsonOutput {
				return json.NewEncoder(cmd.OutOrStdout()).Encode(map[string]any{"version": appVersion(), "protocol_version": daemon.ProtocolVersion})
			}
			fmt.Fprintf(cmd.OutOrStdout(), "questmaster %s\n", appVersion())
			return nil
		},
	}
	cmd.Flags().BoolVar(&jsonOutput, "json", false, "print machine-readable version and protocol")
	return cmd
}

// Execute runs the root command.
func Execute() error {
	return executeWithArgs(
		os.Args[1:],
		os.Stdin,
		os.Stdout,
		os.Stderr,
		func() *cobra.Command { return NewRootCmd() },
	)
}

func executeWithArgs(args []string, in io.Reader, out, stderr io.Writer, rootFactory func() *cobra.Command) error {
	if isHookInvocation(args) {
		if handled, err := executeHookFastPath(args[1:], in, stderr); handled {
			return err
		}
	}
	if isGuardInvocation(args) && executeGuardFastPath(args[2:], in, out, stderr) {
		return nil
	}
	if isStatuslineInvocation(args) {
		return runStatusline(in, out, stderr)
	}
	root := rootFactory()
	root.SetArgs(args)
	root.SetIn(in)
	root.SetOut(out)
	root.SetErr(stderr)
	return root.Execute()
}

func isHookInvocation(args []string) bool {
	return len(args) > 0 && args[0] == "hook"
}

func executeHookFastPath(args []string, in io.Reader, stderr io.Writer) (bool, error) {
	var session string
	positionals := make([]string, 0, 2)
	for i := 0; i < len(args); i++ {
		arg := args[i]
		switch {
		case arg == "--help" || arg == "-h":
			return false, nil
		case arg == "--session":
			if i+1 >= len(args) {
				return false, nil
			}
			i++
			session = args[i]
		case strings.HasPrefix(arg, "--session="):
			session = strings.TrimPrefix(arg, "--session=")
		case arg == "--":
			positionals = append(positionals, args[i+1:]...)
			i = len(args)
		case strings.HasPrefix(arg, "-"):
			return false, nil
		default:
			positionals = append(positionals, arg)
		}
	}
	if len(positionals) != 2 {
		return false, nil
	}

	opts := hookOptions{agent: positionals[0], action: positionals[1], session: session}
	opts.stdin, opts.stdinErr = readStdinNonBlocking(in)
	runHook(defaultHookRunner(), opts, stderr)
	return true, nil
}
