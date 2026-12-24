// Package agent registers the launch and native runtime behavior of managed
// coding harnesses, including hook setup and inbox delivery.
package agent

import (
	"context"
)

// SessionRole identifies the session type that determines the system prompt.
type SessionRole int

const (
	RoleMaster SessionRole = iota
	RoleWorker
)

// TmuxClient is the subset of tmux.Client used by agent providers.
type TmuxClient interface {
	UnsetEnvironment(ctx context.Context, session, key string) error
}

// Agent represents any CLI coding agent that can run in a tmux pane.
type Agent interface {
	Name() string
	DisplayName() string
	Binary() string

	BuildCmd(opts CmdOpts) string
	ResumeKey() string
	ResumeFileName() string
	EnvVar() string
	MasterPrompt() string
	WorkerPrompt() string

	PreLaunchSetup(ctx context.Context, client TmuxClient, session string) error
	BinaryEnvVar() string
	FallbackPath() string
}

// CmdOpts controls agent launch command construction.
//
// Prompt is an initial user-turn message injected after launch (what the
// user would type first). SystemBrief is appended after the worker system
// prompt so rare session-specific overrides still load as persistent
// identity rather than conversational input.
type CmdOpts struct {
	Binary      string
	AgentPath   string
	ResumeID    string
	Prompt      string
	SystemBrief string
	Title       string
	Role        SessionRole
	// Cwd is the directory the agent starts in. Claude reads the user's own
	// status line from its settings there.
	Cwd string
	// Class is the session's class. Master launches add its class voice to the
	// system prompt; workers and classless masters get none.
	Class string
	// MasterClass is a worker's master class, which Pi exports to the worker's
	// extension. Empty for masters and for workers whose master has no class.
	MasterClass string
	// Instructions are the user's instructions for the session's role and project,
	// read by the caller when the launch is built. Off adds nothing; on adds the
	// framing and the slots that have text.
	Instructions RoleInstructions
	// StateRoot locates Questmaster-managed launch assets.
	StateRoot string
	// Continuing reopens an existing Questmaster session. Providers leave model
	// selection to the native conversation unless Model explicitly overrides it.
	Continuing bool
	// Model is an explicit per-spawn model override. When empty, no --model
	// flag is passed and the harness applies its own behavior.
	Model string
	// ReasoningEffort is an explicit per-spawn reasoning override. When empty,
	// no reasoning-effort flag is passed and the harness applies its own
	// behavior.
	ReasoningEffort string
	// Chrome starts the agent with Claude in Chrome (--chrome). Only harnesses
	// whose Spec declares Chrome honor it; ValidateChrome refuses the rest.
	Chrome bool
	// LauncherBinary is the Questmaster executable supervising that launcher.
	LauncherBinary string
	// Mode is state.ModeHeadless to launch under a launcher with no terminal
	// UI; anything else launches the harness's TUI. Only harnesses whose
	// Runtime declares Headless honor it.
	Mode string
}

func joinSystemPrompt(base, brief string) string {
	if brief == "" {
		return base
	}
	if base == "" {
		return brief
	}
	return base + "\n\n" + brief
}

// RoleInstructions is a launch's instructions: the general shared slot, the general
// slot for its own role, and the project's one slot, for both roles. On is true for a master or worker launch, which then carries the framing
// and guide even when every slot is empty. The general role slot is already
// resolved: the user's text, or the built-in default when they have none.
type RoleInstructions struct {
	On            bool
	GeneralShared string
	GeneralRole   string
	Project       string
}

// systemPromptForRole assembles a launch's system prompt: the role's mechanics, then
// its instructions, then (for a master) the class voice, and a worker's parent
// brief last.
func systemPromptForRole(role SessionRole, class, master, worker, brief string, instructions RoleInstructions) string {
	block := RoleInstructionsBlock(role, instructions)
	switch role {
	case RoleWorker:
		return joinSystemPrompt(joinSystemPrompt(worker, block), brief)
	default:
		return joinSystemPrompt(joinSystemPrompt(master, block), ClassVoice(class))
	}
}
