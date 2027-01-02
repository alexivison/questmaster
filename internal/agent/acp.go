//go:build linux || darwin

package agent

import (
	"context"
	"errors"
	"fmt"
	"os"
	"time"

	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/launcher"
)

// acpSendTimeout bounds handing a message to an ACP launcher.
const acpSendTimeout = 5 * time.Second

// acpRuntime is how every Agent Client Protocol agent takes part in a session:
// headless under the ACP launcher, which is its inbox, holds its questions and
// reports its activity in the Pi actions. displayName names the agent in errors.
func acpRuntime(displayName string) Runtime {
	return Runtime{
		Hook:           HookPi,
		Headless:       true,
		HoldsQuestions: true,
		send: func(ctx context.Context, msg InboxMessage) error {
			return headlessRefusal(msg, displayName, sendACP(ctx, msg))
		},
		inboxReady: acpInboxReady,
	}
}

// sendACP hands a message to the session's launcher.
func sendACP(ctx context.Context, msg InboxMessage) error {
	dir, err := msg.Manifest.RecordedRuntimeDir()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, acpSendTimeout)
	defer cancel()
	err = launcher.SendMessage(ctx, dir, msg.Text, msg.BeforeSend)
	if errors.Is(err, launcher.ErrNoLauncher) {
		return fmt.Errorf("%w: %v", ErrInboxUnavailable, err)
	}
	return err
}

// acpInboxReady reports whether the launcher has bound its control socket. It
// holds a message until the agent's session is set up.
func acpInboxReady(_ context.Context, msg InboxMessage) bool {
	dir, err := msg.Manifest.RecordedRuntimeDir()
	if err != nil {
		return true
	}
	path, err := launcher.SocketPath(dir)
	if err != nil {
		return true
	}
	err = validateInboxSocket("launcher", path)
	return err == nil || !errors.Is(err, ErrInboxUnavailable)
}

// acpAgent is the provider for a harness that speaks ACP. Its Spec carries the
// acp.Profile that makes it that agent.
type acpAgent struct {
	base
}

func newACPAgent(spec Spec, cfg AgentConfig) *acpAgent {
	return &acpAgent{base: newBase(spec, cfg)}
}

// BuildCmd runs the ACP launcher in the pane. There is no TUI launch.
func (a *acpAgent) BuildCmd(opts CmdOpts) string {
	binary := opts.Binary
	if binary == "" {
		binary = a.Binary()
	}
	questmaster := opts.LauncherBinary
	if questmaster == "" {
		questmaster, _ = os.Executable()
	}
	cmd := fmt.Sprintf("export PATH=%s; exec %s agent acp %s --binary %s",
		config.ShellQuote(opts.AgentPath), config.ShellQuote(questmaster), config.ShellQuote(a.Name()), config.ShellQuote(binary))
	systemPrompt := systemPromptForRole(opts.Role, opts.Class, a.MasterPrompt(), a.WorkerPrompt(), opts.SystemBrief, opts.Instructions)
	for _, flag := range []struct{ name, value string }{
		{"resume", opts.ResumeID},
		{"model", opts.Model},
		{"reasoning-effort", opts.ReasoningEffort},
		{"system-prompt", systemPrompt},
		{"prompt", opts.Prompt},
	} {
		if flag.value != "" {
			cmd += " --" + flag.name + "=" + config.ShellQuote(flag.value)
		}
	}
	return cmd
}
