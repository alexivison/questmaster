package agent

import (
	"fmt"
	"os"
	"strconv"

	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/state"
)

var codexSpec = Spec{
	Name:           "codex",
	DisplayName:    "Codex",
	DefaultCLI:     "codex",
	ResumeKey:      "codex_thread_id",
	ResumeFileName: "codex-thread-id",
	EnvVar:         "CODEX_THREAD_ID",
	BinaryEnvVar:   "CODEX_BIN",
	FallbackPath:   "/opt/homebrew/bin/codex",
	Runtime:        codexRuntime,
	Efforts:        EffortSourceCodexCache,
	EffortModel:    EffortSourceCodexConfig,
	Models: ModelPolicy{
		Sources: []ModelSource{{Catalog: "openai"}},
	},
}

// Codex implements the built-in Codex provider.
type Codex struct {
	base
}

// NewCodex constructs a Codex provider from config.
func NewCodex(cfg AgentConfig) *Codex {
	return &Codex{base: newBase(codexSpec, cfg)}
}

// codexNoUserInputTool is the app-server override that leaves request_user_input
// out of the model's tools (codex-rs core config, rust-v0.172.0).
const codexNoUserInputTool = `tools.experimental_request_user_input.enabled=false`

func (c *Codex) BuildCmd(opts CmdOpts) string {
	binary := opts.Binary
	if binary == "" {
		binary = c.Binary()
	}
	launcher := opts.LauncherBinary
	if launcher == "" {
		launcher, _ = os.Executable()
	}
	cmd := fmt.Sprintf("export PATH=%s; exec %s agent codex --binary %s",
		config.ShellQuote(opts.AgentPath), config.ShellQuote(launcher), config.ShellQuote(binary))
	headless := opts.Mode == state.ModeHeadless
	if headless {
		// The launcher starts or resumes the thread and sends the first turn itself;
		// it starts a TUI only when a jump asks for one.
		cmd += " --headless"
		if opts.ResumeID != "" {
			cmd += " --resume " + config.ShellQuote(opts.ResumeID)
		}
		if opts.Prompt != "" {
			cmd += " --prompt " + config.ShellQuote(opts.Prompt)
		}
	}
	settings := []string{`approval_policy="never"`, `sandbox_mode="danger-full-access"`}
	if headless {
		// Nobody reads a headless worker's pane, and a worker asks its master
		// through questmaster send, so the model is not offered request_user_input
		// (and its async form). The app-server keeps the setting after a jump.
		settings = append(settings, codexNoUserInputTool)
		// A headless worker's thinking log holds its reasoning summaries, so the launch
		// asks for them instead of leaving Codex's default in place. A master, and a TUI
		// worker, keep the configuration they have.
		settings = append(settings, `model_reasoning_summary="auto"`)
	}
	if opts.Model != "" {
		settings = append(settings, "model="+strconv.Quote(opts.Model))
	}
	if opts.ReasoningEffort != "" {
		settings = append(settings, "model_reasoning_effort="+strconv.Quote(opts.ReasoningEffort))
	}
	if prompt := systemPromptForRole(opts.Role, opts.Class, c.MasterPrompt(), c.WorkerPrompt(), opts.SystemBrief, opts.ProjectMemory); prompt != "" {
		settings = append(settings, "developer_instructions="+strconv.Quote(prompt))
	}
	for _, setting := range settings {
		cmd += " --config " + config.ShellQuote(setting)
	}
	cmd += " --"
	if headless {
		return cmd
	}
	if opts.ResumeID != "" {
		cmd += " resume " + config.ShellQuote(opts.ResumeID)
	}
	if opts.Prompt != "" {
		cmd += " -- " + config.ShellQuote(opts.Prompt)
	}
	return cmd
}
