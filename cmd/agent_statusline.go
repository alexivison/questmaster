package cmd

import (
	"io"
	"strconv"

	"github.com/alexivison/questmaster/internal/claudestatusline"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/spf13/cobra"
)

// ExitStatus is an error that only sets the process's exit status: the command
// passes another program's through and has already shown what it had to show.
type ExitStatus int

func (e ExitStatus) Error() string { return "exit status " + strconv.Itoa(int(e)) }

// isStatuslineInvocation selects the fast path: a Claude TUI runs its status line
// after every reply and waits for it, so it skips building the command tree.
func isStatuslineInvocation(args []string) bool {
	return len(args) == 2 && args[0] == "agent" && args[1] == "statusline"
}

func runStatusline(in io.Reader, out, stderr io.Writer) error {
	if code := claudestatusline.Run(in, out, stderr, state.StateRoot()); code != 0 {
		return ExitStatus(code)
	}
	return nil
}

func newAgentStatuslineCmd() *cobra.Command {
	return &cobra.Command{
		Use: "statusline", Short: "Record Claude's plan usage, then run your own status line", Hidden: true,
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			return runStatusline(cmd.InOrStdin(), cmd.OutOrStdout(), cmd.ErrOrStderr())
		},
	}
}
