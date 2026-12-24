package agent

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"sync"

	"github.com/alexivison/questmaster/internal/claudestatusline"
	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/hooks"
	"github.com/alexivison/questmaster/internal/state"
)

// claudeLaunchSettings is the --settings of a session that starts in cwd: no
// spinner tips, messages from other sessions accepted, and Questmaster's status
// line, run by the binary launcher.
func claudeLaunchSettings(cwd, launcher string) string {
	data, _ := json.Marshal(map[string]any{
		"spinnerTipsEnabled":  false,
		"crossSessionInbound": "accept",
		"statusLine":          claudestatusline.LaunchSetting(cwd, launcher),
	})
	return string(data)
}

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
		Hook:     HookClaude,
		Headless: true,
		newHookInstaller: func(binary func() string) hooks.Installer {
			installer := hooks.NewClaudeInstaller("")
			installer.Version = sync.OnceValue(func() string { return hooks.ClaudeVersion(binary()) })
			return installer
		},
		send:       sendClaude,
		inboxReady: claudeInboxReady,

		conversationRuntime: claudeConversationRuntime,
	},
	Efforts: EffortSourceClaudeHelp,
	Chrome:  true,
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
	flags := " --permission-mode bypassPermissions"
	launcher := opts.LauncherBinary
	if launcher == "" {
		launcher, _ = os.Executable()
	}
	flags += " --settings " + config.ShellQuote(claudeLaunchSettings(opts.Cwd, launcher))
	if opts.Chrome {
		// Print mode ignores claudeInChromeDefaultEnabled, so a headless worker
		// gets the Chrome tools only from the flag. It is a session flag: the
		// TUI a jump switches to runs with it too.
		flags += " --chrome"
	}
	if opts.ReasoningEffort != "" {
		flags += " --effort " + config.ShellQuote(opts.ReasoningEffort)
	}
	if opts.Model != "" {
		flags += " --model " + config.ShellQuote(opts.Model)
	}
	systemPrompt := systemPromptForRole(opts.Role, opts.Class, c.MasterPrompt(), c.WorkerPrompt(), opts.SystemBrief, opts.Instructions)
	if systemPrompt != "" {
		flags += " --append-system-prompt " + config.ShellQuote(systemPrompt)
	}
	if opts.Role == RoleMaster && opts.SystemBrief != "" {
		flags += " --append-system-prompt " + config.ShellQuote(opts.SystemBrief)
	}
	if opts.Title != "" {
		flags += " --name " + config.ShellQuote(opts.Title)
	}

	if opts.Mode == state.ModeHeadless {
		// The pane runs a launcher that owns a headless Claude. The session flags
		// follow "--" and are shared with the TUI the launcher switches to.
		cmd := fmt.Sprintf("export PATH=%s; unset CLAUDECODE; exec %s agent claude --binary %s",
			config.ShellQuote(opts.AgentPath), config.ShellQuote(launcher), config.ShellQuote(binary))
		if opts.ResumeID != "" {
			cmd += " --resume " + config.ShellQuote(opts.ResumeID)
		}
		if opts.Prompt != "" {
			cmd += " --prompt " + config.ShellQuote(opts.Prompt)
		}
		return cmd + " --" + flags
	}

	cmd := fmt.Sprintf("export PATH=%s; unset CLAUDECODE; exec %s", config.ShellQuote(opts.AgentPath), config.ShellQuote(binary))
	cmd += flags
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
