package agent

import (
	"context"
	"fmt"

	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/hooks"
)

const claudeDisableTipsSettings = `{"spinnerTipsEnabled":false,"crossSessionInbound":"accept"}`

var claudeSpec = Spec{
	Name:           "claude",
	DisplayName:    "Claude",
	DefaultCLI:     "claude",
	ResumeKey:      "claude_session_id",
	ResumeFileName: "claude-session-id",
	EnvVar:         "CLAUDE_SESSION_ID",
	BinaryEnvVar:   "CLAUDE_BIN",
	FallbackPath:   "~/.local/bin/claude",
	Runtime: Runtime{
		Hook:             HookClaude,
		newHookInstaller: func() hooks.Installer { return hooks.NewClaudeInstaller("") },
		send:             sendClaude,
	},
	Efforts: EffortSourceClaudeHelp,
	Models: ModelPolicy{
		Sources: []ModelSource{{Catalog: "anthropic"}},
	},
}

// Claude implements the built-in Claude provider.
type Claude struct {
	base
}

// NewClaude constructs a Claude provider from config.
func NewClaude(cfg AgentConfig) *Claude {
	return &Claude{base: newBase(claudeSpec, cfg)}
}

func (c *Claude) BuildCmd(opts CmdOpts) string {
	binary := opts.Binary
	if binary == "" {
		binary = c.Binary()
	}

	cmd := fmt.Sprintf("export PATH=%s; unset CLAUDECODE; exec %s --permission-mode bypassPermissions",
		config.ShellQuote(opts.AgentPath), config.ShellQuote(binary))
	cmd += " --settings " + config.ShellQuote(claudeDisableTipsSettings)
	if opts.ReasoningEffort != "" {
		cmd += " --effort " + config.ShellQuote(opts.ReasoningEffort)
	}
	if opts.Model != "" {
		cmd += " --model " + config.ShellQuote(opts.Model)
	}
	systemPrompt := systemPromptForRole(opts.Role, opts.Class, c.MasterPrompt(), c.WorkerPrompt(), opts.SystemBrief, opts.ProjectMemory)
	if systemPrompt != "" {
		cmd += " --append-system-prompt " + config.ShellQuote(systemPrompt)
	}
	if opts.Role == RoleMaster && opts.SystemBrief != "" {
		cmd += " --append-system-prompt " + config.ShellQuote(opts.SystemBrief)
	}
	if opts.Title != "" {
		cmd += " --name " + config.ShellQuote(opts.Title)
	}
	if opts.ResumeID != "" {
		cmd += " --resume " + config.ShellQuote(opts.ResumeID)
	}
	if opts.Prompt != "" {
		cmd += " -- " + config.ShellQuote(opts.Prompt)
	}
	return cmd
}

// PreLaunchSetup clears CLAUDECODE from the session so a nested Claude launch
// starts clean. The launch command unsets it too; the server's global
// environment is left alone because every session shares it. It overrides the
// no-op base behaviour.
func (c *Claude) PreLaunchSetup(ctx context.Context, client TmuxClient, session string) error {
	if client == nil {
		return nil
	}
	_ = client.UnsetEnvironment(ctx, session, "CLAUDECODE")
	return nil
}
