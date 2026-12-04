package agent

import (
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

func TestCodexNativeCommandKeepsSessionSettings(t *testing.T) {
	t.Parallel()
	provider := NewCodex(AgentConfig{})
	opts := CmdOpts{Binary: "/bin/codex", LauncherBinary: "/bin/qm", AgentPath: "/bin", Model: "example-model", ReasoningEffort: "high", Role: RoleWorker, SystemBrief: "stay in this worktree", ResumeID: "example-thread", Prompt: "check the result"}
	got := provider.BuildCmd(opts)
	for _, part := range []string{"exec '/bin/qm' agent codex --binary '/bin/codex'", `--config 'model="example-model"'`, `--config 'model_reasoning_effort="high"'`, `--config 'approval_policy="never"'`, `--config 'sandbox_mode="danger-full-access"'`, " -- resume 'example-thread' -- 'check the result'", "stay in this worktree"} {
		if !strings.Contains(got, part) {
			t.Fatalf("missing %q in %s", part, got)
		}
	}
	if !strings.Contains(got, "--config 'developer_instructions=") {
		t.Fatal("developer prompt absent")
	}
	if strings.Contains(got, "tools.experimental_request_user_input") {
		t.Fatalf("a TUI launch hides the ask-user tool: %s", got)
	}
}

func TestCodexHeadlessCommandLeavesThreadAndPromptToTheLauncher(t *testing.T) {
	t.Parallel()
	provider := NewCodex(AgentConfig{})
	opts := CmdOpts{Binary: "/bin/codex", LauncherBinary: "/bin/qm", AgentPath: "/bin", Model: "example-model", ReasoningEffort: "high", Role: RoleWorker, Mode: state.ModeHeadless, ResumeID: "example-thread", Prompt: "check the result"}
	got := provider.BuildCmd(opts)
	for _, part := range []string{
		"exec '/bin/qm' agent codex --binary '/bin/codex' --headless --resume 'example-thread' --prompt 'check the result'",
		`--config 'model="example-model"'`, `--config 'model_reasoning_effort="high"'`,
		`--config 'approval_policy="never"'`, `--config 'sandbox_mode="danger-full-access"'`,
		// A headless worker's thinking is its reasoning summaries, which Codex writes on request.
		`--config 'model_reasoning_summary="auto"'`,
		"--config 'developer_instructions=",
		// A headless worker asks its master by message, so the model is not offered
		// the ask-user tool.
		"--config 'tools.experimental_request_user_input.enabled=false'",
	} {
		if !strings.Contains(got, part) {
			t.Errorf("missing %q in %s", part, got)
		}
	}
	// Nothing follows the separator: the TUI's own arguments are the launcher's to
	// build, and only when a jump asks for one.
	if !strings.HasSuffix(got, " --") {
		t.Errorf("a headless command carries TUI arguments: %s", got)
	}

	opts.ResumeID, opts.Prompt = "", ""
	got = provider.BuildCmd(opts)
	// Match the flags with their quoted values: the developer instructions can name
	// other flags, such as spawn's --prompt-file.
	if !strings.Contains(got, "--binary '/bin/codex' --headless --config") || strings.Contains(got, " --resume '") || strings.Contains(got, " --prompt '") {
		t.Errorf("a fresh headless command = %s", got)
	}
}

func TestCodexTUICommandIsNotHeadless(t *testing.T) {
	t.Parallel()
	provider := NewCodex(AgentConfig{})
	for _, mode := range []string{"", state.ModeTUI} {
		got := provider.BuildCmd(CmdOpts{Binary: "/bin/codex", LauncherBinary: "/bin/qm", AgentPath: "/bin", Role: RoleWorker, Mode: mode, ResumeID: "t1", Prompt: "go"})
		if strings.Contains(got, "--headless") || !strings.HasSuffix(got, " -- resume 't1' -- 'go'") {
			t.Errorf("mode %q: %s", mode, got)
		}
	}
	// A master and a TUI worker keep the Codex configuration they have: no reasoning
	// summaries are asked for on their behalf.
	for _, role := range []SessionRole{RoleMaster, RoleWorker} {
		got := provider.BuildCmd(CmdOpts{Binary: "/bin/codex", LauncherBinary: "/bin/qm", AgentPath: "/bin", Role: role})
		if strings.Contains(got, "model_reasoning_summary") {
			t.Errorf("role %v asks for reasoning summaries: %s", role, got)
		}
	}
}

func TestCodexRuntimeIsHeadlessCapable(t *testing.T) {
	t.Parallel()
	if !codexRuntime.Headless {
		t.Fatal("Codex declares no headless mode")
	}
}
