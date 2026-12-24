package agent

import (
	"context"
	"os"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

// wantClaudeSettingsArg is the --settings flag of a launch whose user has no
// Claude settings of their own, which it arranges.
func wantClaudeSettingsArg(t *testing.T) string {
	t.Helper()
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	return "--settings " + configShellQuote(`{"crossSessionInbound":"accept","spinnerTipsEnabled":false,"statusLine":{"command":"'`+self+`' agent statusline","type":"command"}}`)
}

func TestNewRegistry_DefaultConfig(t *testing.T) {
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())

	cfg, err := LoadConfig(nil)
	if err != nil {
		t.Fatalf("LoadConfig: %v", err)
	}

	registry, err := NewRegistry(cfg)
	if err != nil {
		t.Fatalf("NewRegistry: %v", err)
	}

	bindings := registry.Bindings()
	if len(bindings) != 1 {
		t.Fatalf("Bindings len: got %d, want 1", len(bindings))
	}
	if bindings[0].Role != RoleAgent || bindings[0].Agent.Name() != "claude" {
		t.Fatalf("agent binding: got %s/%s", bindings[0].Role, bindings[0].Agent.Name())
	}
}

func TestNewRegistry_CodexAgentFromOverride(t *testing.T) {
	cfg, err := LoadConfig(&ConfigOverrides{Agent: "codex"})
	if err != nil {
		t.Fatalf("LoadConfig: %v", err)
	}
	registry, err := NewRegistry(cfg)
	if err != nil {
		t.Fatalf("NewRegistry: %v", err)
	}

	agent, err := registry.ForRole(RoleAgent)
	if err != nil {
		t.Fatalf("ForRole(agent): %v", err)
	}
	if agent.Agent.Name() != "codex" {
		t.Fatalf("agent: got %q, want codex", agent.Agent.Name())
	}
}

func TestLoadConfig_Overrides(t *testing.T) {
	cfg, err := LoadConfig(&ConfigOverrides{Agent: "codex"})
	if err != nil {
		t.Fatalf("LoadConfig agent override: %v", err)
	}
	if got := cfg.Roles.Agent.Agent; got != "codex" {
		t.Fatalf("agent override: got %q, want codex", got)
	}
}

func TestLoadConfig_DefaultConfig(t *testing.T) {
	configRoot := t.TempDir()
	t.Setenv("XDG_CONFIG_HOME", configRoot)

	configPath := filepath.Join(configRoot, "questmaster", "config"+"."+"toml")
	if err := os.MkdirAll(filepath.Dir(configPath), 0o755); err != nil {
		t.Fatalf("mkdir ignored config dir: %v", err)
	}
	if err := os.WriteFile(configPath, []byte("[roles.agent]\nagent = \"codex\"\n"), 0o644); err != nil {
		t.Fatalf("write ignored config: %v", err)
	}

	cfg, err := LoadConfig(nil)
	if err != nil {
		t.Fatalf("LoadConfig: %v", err)
	}
	if want := DefaultConfig(); !reflect.DeepEqual(cfg, want) {
		t.Fatalf("LoadConfig(nil) = %#v, want %#v", cfg, want)
	}
}

func TestRegistryGetAndForRole(t *testing.T) {
	t.Parallel()

	cfg := DefaultConfig()
	registry, err := NewRegistry(cfg)
	if err != nil {
		t.Fatalf("NewRegistry: %v", err)
	}

	claude, err := registry.Get("claude")
	if err != nil {
		t.Fatalf("Get(claude): %v", err)
	}
	if claude.Name() != "claude" || claude.DisplayName() != "Claude" || claude.ResumeKey() != "claude_session_id" {
		t.Fatalf("claude metadata: got name=%q display=%q resume=%q", claude.Name(), claude.DisplayName(), claude.ResumeKey())
	}
	if _, err := registry.Get("unknown"); err == nil {
		t.Fatal("Get(unknown): expected error")
	}

	agent, err := registry.ForRole(RoleAgent)
	if err != nil {
		t.Fatalf("ForRole(agent): %v", err)
	}
	if agent.Agent.Name() != "claude" {
		t.Fatalf("ForRole(agent): got %q, want claude", agent.Agent.Name())
	}
}

func TestClaudeBuildCmd(t *testing.T) {
	claude := NewClaude(AgentConfig{})
	got := claude.BuildCmd(CmdOpts{
		Binary:    "/usr/local/bin/claude",
		AgentPath: "/tmp/bin:/usr/bin",
		Role:      RoleWorker,
	})
	want := "export PATH='/tmp/bin:/usr/bin'; unset CLAUDECODE; exec '/usr/local/bin/claude' --permission-mode bypassPermissions " + wantClaudeSettingsArg(t) + " --append-system-prompt " + configShellQuote(claude.WorkerPrompt())
	if got != want {
		t.Fatalf("BuildCmd() = %q, want %q", got, want)
	}
}

func TestClassVoiceHarnessPromptRoutes(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name         string
		build        func(class string, role SessionRole) string
		masterPrompt func() string
		workerPrompt func() string
		wantRoute    func(prompt string) string
	}{
		{
			name: "claude",
			build: func(class string, role SessionRole) string {
				return NewClaude(AgentConfig{}).BuildCmd(CmdOpts{Binary: "/bin/claude", AgentPath: "/p", Role: role, Class: class})
			},
			masterPrompt: func() string { return NewClaude(AgentConfig{}).MasterPrompt() },
			workerPrompt: func() string { return NewClaude(AgentConfig{}).WorkerPrompt() },
			wantRoute:    func(prompt string) string { return "--append-system-prompt " + configShellQuote(prompt) },
		},
		{
			name: "codex",
			build: func(class string, role SessionRole) string {
				return NewCodex(AgentConfig{}).BuildCmd(CmdOpts{Binary: "/bin/codex", AgentPath: "/p", Role: role, Class: class})
			},
			masterPrompt: func() string { return NewCodex(AgentConfig{}).MasterPrompt() },
			workerPrompt: func() string { return NewCodex(AgentConfig{}).WorkerPrompt() },
			wantRoute: func(prompt string) string {
				return "--config " + configShellQuote("developer_instructions="+strconv.Quote(prompt))
			},
		},
		{
			name: "pi",
			build: func(class string, role SessionRole) string {
				return NewPi(AgentConfig{}).BuildCmd(CmdOpts{Binary: "/bin/pi", AgentPath: "/p", Role: role, Class: class})
			},
			masterPrompt: func() string { return NewPi(AgentConfig{}).MasterPrompt() },
			workerPrompt: func() string { return NewPi(AgentConfig{}).WorkerPrompt() },
			wantRoute:    func(prompt string) string { return "--append-system-prompt " + configShellQuote(prompt) },
		},
	}
	for _, harness := range tests {
		t.Run(harness.name, func(t *testing.T) {
			t.Parallel()
			for _, class := range classVoiceClasses() {
				t.Run(class, func(t *testing.T) {
					t.Parallel()
					voice := ClassVoice(class)
					prompt := harness.masterPrompt() + "\n\n" + voice
					command := harness.build(class, RoleMaster)
					if want := harness.wantRoute(prompt); !strings.Contains(command, want) {
						t.Fatalf("master command missing prompt route %q: %q", want, command)
					}
				})
			}
			for _, class := range classVoiceClasses() {
				workerCommand := harness.build(class, RoleWorker)
				if voice := ClassVoice(class); strings.Contains(workerCommand, voice) {
					t.Fatalf("worker command for %s includes master class voice: %q", class, workerCommand)
				}
				if want := harness.wantRoute(harness.workerPrompt()); !strings.Contains(workerCommand, want) {
					t.Fatalf("worker command for %s missing worker prompt route %q: %q", class, want, workerCommand)
				}
			}
		})
	}
}

// TestClaudeBuildCmd_ModelOverride guards the two things that matter now that
// there is no hardcoded per-role default: no --model flag at all when nothing
// is configured, for any role, and an explicit override always winning.
func TestClaudeBuildCmd_ModelOverride(t *testing.T) {
	t.Parallel()

	claude := NewClaude(AgentConfig{})
	base := CmdOpts{Binary: "/usr/local/bin/claude", AgentPath: "/tmp/bin:/usr/bin"}

	for _, role := range []SessionRole{RoleWorker, RoleMaster} {
		got := claude.BuildCmd(withRole(base, role))
		if strings.Contains(got, "--model '") {
			t.Fatalf("role %v with no override should omit --model: %q", role, got)
		}
	}

	override := base
	override.Role = RoleWorker
	override.Model = "opus"
	got := claude.BuildCmd(override)
	if !strings.Contains(got, "--model 'opus'") {
		t.Fatalf("explicit override should win: %q", got)
	}
}

func TestModelPoliciesDeclareSources(t *testing.T) {
	t.Parallel()

	for _, name := range Names() {
		policy := ModelPolicyOf(name)
		if len(policy.Sources) == 0 && policy.Native == "" {
			t.Errorf("%s declares no model source", name)
		}
		for _, source := range policy.Sources {
			if source.Catalog == "" {
				t.Errorf("%s has a model source with no catalog provider", name)
			}
		}
	}
	// No built-in provider offers family aliases: the suggestion list stays to
	// concrete catalog ids everywhere.
	for _, name := range Names() {
		for _, source := range ModelPolicyOf(name).Sources {
			if source.Aliases {
				t.Errorf("%s should not offer family aliases", name)
			}
		}
	}
}

func TestFamilyAlias(t *testing.T) {
	t.Parallel()

	cases := map[string]string{
		"claude-opus":  "opus",
		"claude-fable": "fable",
		"gpt-terra":    "terra",
		"gpt":          "",
		"":             "",
	}
	for family, want := range cases {
		if got := FamilyAlias(family); got != want {
			t.Errorf("FamilyAlias(%q) = %q, want %q", family, got, want)
		}
	}
}

func TestProviderBuildCmd_ResumeKeepsSessionModel(t *testing.T) {
	t.Parallel()

	opts := CmdOpts{
		Binary:     "/bin/agent",
		AgentPath:  "/p",
		ResumeID:   "existing-session",
		Role:       RoleMaster,
		Continuing: true,
	}
	for name, provider := range map[string]Agent{
		"claude": NewClaude(AgentConfig{}),
		"codex":  NewCodex(AgentConfig{}),
		"pi":     NewPi(AgentConfig{}),
	} {
		if got := provider.BuildCmd(opts); strings.Contains(got, "--model '") {
			t.Fatalf("%s resume should not replace its saved model: %q", name, got)
		}
	}
}

// TestProviderBuildCmd_ContinuationWithoutResumeIDOmitsModelWhenUnset guards
// that a continuation with no resume ID and no configured default omits
// --model entirely, same as any other unconfigured launch — there is no
// hardcoded per-role default left to fall back to.
func TestProviderBuildCmd_ContinuationWithoutResumeIDOmitsModelWhenUnset(t *testing.T) {
	t.Parallel()

	opts := CmdOpts{Binary: "/bin/agent", AgentPath: "/p", Role: RoleMaster, Continuing: true}
	for name, provider := range map[string]Agent{
		"claude": NewClaude(AgentConfig{}),
		"codex":  NewCodex(AgentConfig{}),
		"pi":     NewPi(AgentConfig{}),
	} {
		if got := provider.BuildCmd(opts); strings.Contains(got, "--model '") {
			t.Fatalf("%s continuation without a resume ID or configured default should omit --model: %q", name, got)
		}
	}
}

func TestProviderBuildCmd_ReasoningEffortOverride(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name string
		cmd  string
		want string
	}{
		{
			name: "claude",
			cmd:  NewClaude(AgentConfig{}).BuildCmd(CmdOpts{Binary: "/bin/claude", AgentPath: "/p", Role: RoleWorker, ReasoningEffort: "high"}),
			want: "--effort 'high'",
		},
		{
			name: "codex",
			cmd:  NewCodex(AgentConfig{}).BuildCmd(CmdOpts{Binary: "/bin/codex", AgentPath: "/p", Role: RoleWorker, ReasoningEffort: "high"}),
			want: `model_reasoning_effort="high"`,
		},
		{
			name: "pi",
			cmd:  NewPi(AgentConfig{}).BuildCmd(CmdOpts{Binary: "/bin/pi", AgentPath: "/p", Role: RoleWorker, ReasoningEffort: "high"}),
			want: "--thinking 'high'",
		},
		{
			name: "pi max",
			cmd:  NewPi(AgentConfig{}).BuildCmd(CmdOpts{Binary: "/bin/pi", AgentPath: "/p", Role: RoleWorker, ReasoningEffort: "max"}),
			want: "--thinking 'max'",
		},
	}
	for _, tt := range tests {
		if !strings.Contains(tt.cmd, tt.want) {
			t.Fatalf("%s reasoning override missing %q in %q", tt.name, tt.want, tt.cmd)
		}
	}
}

func TestEffortSources(t *testing.T) {
	t.Parallel()

	for _, tt := range []struct {
		provider    string
		efforts     EffortSource
		effortModel EffortSource
	}{
		{provider: "claude", efforts: EffortSourceClaudeHelp},
		{provider: "codex", efforts: EffortSourceCodexCache, effortModel: EffortSourceCodexConfig},
		{provider: "pi", efforts: EffortSourcePiHelp},
		{provider: "unknown"},
	} {
		got := SpecOf(tt.provider).Efforts
		if got != tt.efforts {
			t.Errorf("SpecOf(%q).Efforts.Source = %q, want %q", tt.provider, got, tt.efforts)
		}
		if got := SpecOf(tt.provider).EffortModel; got != tt.effortModel {
			t.Errorf("SpecOf(%q).EffortModel = %q, want %q", tt.provider, got, tt.effortModel)
		}
	}
}

func TestValidateReasoningEffort(t *testing.T) {
	t.Parallel()

	for _, tt := range []struct {
		name     string
		provider string
		effort   string
		levels   []string
		wantErr  string
	}{
		{name: "empty effort", provider: "codex", levels: []string{"low"}},
		{name: "unknown model passes through", provider: "codex", effort: "future", levels: nil},
		{name: "reported value", provider: "codex", effort: "high", levels: []string{"low", "high"}},
		{name: "unreported value rejected", provider: "codex", effort: "minimal", levels: []string{"low", "high"}, wantErr: "supported: low, high"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			err := ValidateReasoningEffort(tt.provider, "gpt-6-luna", tt.effort, tt.levels)
			if tt.wantErr == "" && err != nil {
				t.Fatalf("ValidateReasoningEffort() = %v, want nil", err)
			}
			if tt.wantErr != "" && (err == nil || !strings.Contains(err.Error(), tt.wantErr)) {
				t.Fatalf("ValidateReasoningEffort() = %v, want error containing %q", err, tt.wantErr)
			}
		})
	}
}

func withRole(opts CmdOpts, role SessionRole) CmdOpts {
	opts.Role = role
	return opts
}

func TestClaudeBuildCmd_DisablesTips(t *testing.T) {
	want := wantClaudeSettingsArg(t)
	claude := NewClaude(AgentConfig{})
	got := claude.BuildCmd(CmdOpts{
		Binary:    "/usr/local/bin/claude",
		AgentPath: "/tmp/bin:/usr/bin",
		Role:      RoleWorker,
	})
	if !strings.Contains(got, want) {
		t.Fatalf("BuildCmd() should disable Claude tips, got %q", got)
	}
}

func TestClaudeBuildCmd_WithResumePromptAndTitle(t *testing.T) {
	t.Parallel()

	claude := NewClaude(AgentConfig{})
	got := claude.BuildCmd(CmdOpts{
		Binary:    "/usr/local/bin/claude",
		AgentPath: "/tmp/bin:/usr/bin",
		ResumeID:  "session-123",
		Prompt:    "fix the bug",
		Title:     "Bugfix",
		Role:      RoleWorker,
	})
	for _, needle := range []string{
		"--name 'Bugfix'",
		"--resume 'session-123'",
		"-- 'fix the bug'",
	} {
		if !strings.Contains(got, needle) {
			t.Fatalf("BuildCmd() missing %q in %q", needle, got)
		}
	}
}

func TestClaudeBuildCmd_WorkerPromptAndSystemBrief(t *testing.T) {
	t.Parallel()

	claude := NewClaude(AgentConfig{})
	brief := "Deliver a short joke to the master session."
	got := claude.BuildCmd(CmdOpts{
		Binary:      "/usr/local/bin/claude",
		AgentPath:   "/tmp/bin:/usr/bin",
		Prompt:      "tell the joke",
		SystemBrief: brief,
		Role:        RoleWorker,
	})
	want := "--append-system-prompt " + configShellQuote(claude.WorkerPrompt()+"\n\n"+brief)
	if !strings.Contains(got, want) {
		t.Fatalf("BuildCmd() missing %q in %q", want, got)
	}
	if !strings.Contains(got, "-- 'tell the joke'") {
		t.Fatalf("BuildCmd() should keep the worker task as first user turn: %q", got)
	}
}

func TestClaudeBuildCmd_Master(t *testing.T) {
	claude := NewClaude(AgentConfig{})
	got := claude.BuildCmd(CmdOpts{
		Binary:    "/usr/local/bin/claude",
		AgentPath: "/tmp/bin:/usr/bin",
		Role:      RoleMaster,
	})
	want := "export PATH='/tmp/bin:/usr/bin'; unset CLAUDECODE; exec '/usr/local/bin/claude' --permission-mode bypassPermissions " + wantClaudeSettingsArg(t) + " --append-system-prompt " + configShellQuote(claude.MasterPrompt())
	if got != want {
		t.Fatalf("BuildCmd(master) = %q, want %q", got, want)
	}
}

func TestCodexBuildCmd(t *testing.T) {
	t.Parallel()

	codex := NewCodex(AgentConfig{})
	withResume := codex.BuildCmd(CmdOpts{
		Binary:    "/opt/homebrew/bin/codex",
		AgentPath: "/tmp/bin:/usr/bin",
		ResumeID:  "thread-123",
		Role:      RoleWorker,
	})
	if !strings.Contains(withResume, " resume 'thread-123'") {
		t.Fatalf("BuildCmd(resume) missing resume subcommand: %q", withResume)
	}
	if strings.Contains(withResume, "--resume") {
		t.Fatalf("BuildCmd(resume) used --resume flag: %q", withResume)
	}

	withoutResume := codex.BuildCmd(CmdOpts{
		Binary:    "/opt/homebrew/bin/codex",
		AgentPath: "/tmp/bin:/usr/bin",
		Role:      RoleWorker,
	})
	wantConfig := configShellQuote("developer_instructions=" + strconv.Quote(codex.WorkerPrompt()))
	if !strings.Contains(withoutResume, "--config "+wantConfig) {
		t.Fatalf("BuildCmd(no resume) missing worker developer_instructions: %q", withoutResume)
	}
	if strings.Contains(withoutResume, " resume ") {
		t.Fatalf("BuildCmd(no resume) should not include resume subcommand: %q", withoutResume)
	}
}

func TestCodexBuildCmd_ExtendedReasoningEffort(t *testing.T) {
	t.Parallel()

	codex := NewCodex(AgentConfig{})
	for _, tt := range []struct {
		model  string
		effort string
	}{
		{model: "gpt-5.6-sol", effort: "max"},
		{model: "gpt-5.6-terra", effort: "ultra"},
	} {
		got := codex.BuildCmd(CmdOpts{
			Binary:          "/opt/homebrew/bin/codex",
			AgentPath:       "/tmp/bin:/usr/bin",
			Role:            RoleWorker,
			Model:           tt.model,
			ReasoningEffort: tt.effort,
		})
		for _, setting := range []string{"model=" + strconv.Quote(tt.model), "model_reasoning_effort=" + strconv.Quote(tt.effort)} {
			if !strings.Contains(got, "--config "+configShellQuote(setting)) {
				t.Fatalf("BuildCmd(%s) missing %q", tt.effort, setting)
			}
		}
	}
}

// TestCodexBuildCmd_ModelAndReasoningOverride guards the two things that
// matter now that there is no hardcoded per-role default: no model or
// model_reasoning_effort override when nothing is configured, for any
// role, and explicit overrides always winning.
func TestCodexBuildCmd_ModelAndReasoningOverride(t *testing.T) {
	t.Parallel()

	codex := NewCodex(AgentConfig{})
	base := CmdOpts{Binary: "/opt/homebrew/bin/codex", AgentPath: "/tmp/bin:/usr/bin"}

	for _, role := range []SessionRole{RoleWorker, RoleMaster} {
		got := codex.BuildCmd(withRole(base, role))
		if strings.Contains(got, "--config 'model=") {
			t.Fatalf("codex role %v with no override should omit --model: %q", role, got)
		}
		if strings.Contains(got, "model_reasoning_effort") {
			t.Fatalf("codex role %v with no override should omit model_reasoning_effort: %q", role, got)
		}
	}

	override := base
	override.Role = RoleWorker
	override.Model = "gpt-custom"
	if got := codex.BuildCmd(override); !strings.Contains(got, `--config 'model="gpt-custom"'`) {
		t.Fatalf("explicit override should win for codex: %q", got)
	}
}

func TestCodexBuildCmd_WithPrompt(t *testing.T) {
	t.Parallel()

	codex := NewCodex(AgentConfig{})
	got := codex.BuildCmd(CmdOpts{
		Binary:    "/opt/homebrew/bin/codex",
		AgentPath: "/tmp/bin:/usr/bin",
		Prompt:    "- inspect the workers",
		Role:      RoleWorker,
	})
	if !strings.HasSuffix(got, " -- '- inspect the workers'") {
		t.Fatalf("BuildCmd(prompt) = %q, want prompt suffix", got)
	}
}

func TestCodexBuildCmd_WorkerPromptAndSystemBrief(t *testing.T) {
	t.Parallel()

	codex := NewCodex(AgentConfig{})
	brief := "Deliver a short joke to the master session."
	got := codex.BuildCmd(CmdOpts{
		Binary:      "/opt/homebrew/bin/codex",
		AgentPath:   "/tmp/bin:/usr/bin",
		Prompt:      "tell the joke",
		SystemBrief: brief,
		Role:        RoleWorker,
	})
	wantConfig := configShellQuote("developer_instructions=" + strconv.Quote(codex.WorkerPrompt()+"\n\n"+brief))
	if !strings.Contains(got, "--config "+wantConfig) {
		t.Fatalf("BuildCmd() missing %q in %q", "--config "+wantConfig, got)
	}
	if !strings.HasSuffix(got, " -- 'tell the joke'") {
		t.Fatalf("BuildCmd() should keep the worker task as positional user turn: %q", got)
	}
}

func TestCodexBuildCmd_Master(t *testing.T) {
	t.Parallel()

	codex := NewCodex(AgentConfig{})
	got := codex.BuildCmd(CmdOpts{
		Binary:    "/opt/homebrew/bin/codex",
		AgentPath: "/tmp/bin:/usr/bin",
		Role:      RoleMaster,
		Prompt:    "triage the backlog",
	})
	if !strings.Contains(got, "agent codex --binary '/opt/homebrew/bin/codex'") ||
		!strings.Contains(got, "--config "+configShellQuote("developer_instructions="+strconv.Quote(codex.MasterPrompt()))) ||
		!strings.HasSuffix(got, " -- -- 'triage the backlog'") {
		t.Fatalf("BuildCmd(master) lost launcher, role or prompt: %q", got)
	}
	if strings.Contains(got, "Task: triage the backlog") {
		t.Fatalf("BuildCmd(master) should not rewrite user prompt: %q", got)
	}
}

func TestPiBuildCmdUsesHookStateSidecar(t *testing.T) {
	t.Parallel()

	pi := NewPi(AgentConfig{})
	got := pi.BuildCmd(CmdOpts{
		Binary:    "/opt/homebrew/bin/pi",
		AgentPath: "/tmp/bin:/usr/bin",
		Prompt:    "inspect activity",
		Role:      RoleWorker,
	})

	want := "export PATH='/tmp/bin:/usr/bin'; export QUESTMASTER_ROLE='worker'; exec '/opt/homebrew/bin/pi'"
	if !strings.Contains(got, want) {
		t.Fatalf("BuildCmd() missing Pi exec prefix %q in %q", want, got)
	}
	if strings.Contains(got, "PI_ACTIVITY_FILE") || strings.Contains(got, "PI_ACTIVITY_ID") {
		t.Fatalf("BuildCmd() should not configure legacy activity sidecar env: %q", got)
	}
	if !strings.HasSuffix(got, " 'inspect activity'") {
		t.Fatalf("BuildCmd() should keep the prompt as positional user turn: %q", got)
	}
}

func TestPiBuildCmdWithResume(t *testing.T) {
	t.Parallel()

	resumeID := "019dee69-5623-75c9-9317-04bf7f94e92b"
	pi := NewPi(AgentConfig{})
	got := pi.BuildCmd(CmdOpts{
		Binary:    "/opt/homebrew/bin/pi",
		AgentPath: "/tmp/bin:/usr/bin",
		ResumeID:  resumeID,
		Role:      RoleWorker,
	})
	if !strings.Contains(got, " --session '"+resumeID+"'") {
		t.Fatalf("BuildCmd(resume) missing --session UUID: %q", got)
	}
}

// TestPiBuildCmdHeadlessRunsTheLauncher pins the launcher's command line: the
// identity exports the extension reads stay in the pane's environment, the first
// turn and the resume id are the launcher's own flags, and the session flags
// follow "--" exactly as the TUI command carries them.
func TestPiBuildCmdHeadlessRunsTheLauncher(t *testing.T) {
	t.Parallel()

	opts := CmdOpts{
		Binary: "/opt/homebrew/bin/pi", AgentPath: "/tmp/bin:/usr/bin", Role: RoleWorker,
		Title: "scan repo", StateRoot: "/state", Model: "openai/custom", ReasoningEffort: "high",
		Prompt: "inspect it", ResumeID: "019dee69-5623-75c9-9317-04bf7f94e92b",
		LauncherBinary: "/app/qm",
	}
	headless := opts
	headless.Mode = state.ModeHeadless
	got := NewPi(AgentConfig{}).BuildCmd(headless)

	wantHead := "export PATH='/tmp/bin:/usr/bin'; export QUESTMASTER_ROLE='worker' QUESTMASTER_TITLE='scan repo'; " +
		"exec '/app/qm' agent pi --binary '/opt/homebrew/bin/pi' --resume '019dee69-5623-75c9-9317-04bf7f94e92b' --prompt 'inspect it' -- " +
		"-e '/state/pi/questmaster-pi-messaging.ts' --name 'scan repo' --append-system-prompt "
	if !strings.HasPrefix(got, wantHead) {
		t.Fatalf("BuildCmd() = %q, want prefix %q", got, wantHead)
	}
	if !strings.HasSuffix(got, " --model 'openai/custom' --thinking 'high'") {
		t.Errorf("BuildCmd() = %q, want the model and thinking flags last", got)
	}
	// The launcher owns the conversation (--session-id) and the mode (--mode rpc);
	// the system prompt is left out of the search, since it mentions flags.
	head, _, _ := strings.Cut(got, " --append-system-prompt ")
	for _, unwanted := range []string{" --session ", " --mode", " --session-id"} {
		if strings.Contains(head, unwanted) {
			t.Errorf("BuildCmd() head = %q carries %q", head, unwanted)
		}
	}

	// The same session flags open the TUI.
	tui := NewPi(AgentConfig{}).BuildCmd(opts)
	_, headlessFlags, _ := strings.Cut(got, " -- ")
	_, tuiFlags, _ := strings.Cut(tui, "exec '/opt/homebrew/bin/pi'")
	if !strings.HasPrefix(tuiFlags, " "+headlessFlags) {
		t.Errorf("TUI flags %q do not start with the launcher's session flags %q", tuiFlags, headlessFlags)
	}
}

// TestPiBuildCmdIdentityAndExtension compares the part of the command before
// the system prompt: the identity export, the extension and the session name.
func TestPiBuildCmdIdentityAndExtension(t *testing.T) {
	t.Parallel()

	const stateRoot = "/state"
	base := CmdOpts{Binary: "/opt/homebrew/bin/pi", AgentPath: "/tmp/bin:/usr/bin"}
	tests := []struct {
		name     string
		opts     CmdOpts
		wantHead string
	}{
		{
			name: "master with extension and no title or class",
			opts: CmdOpts{Binary: base.Binary, AgentPath: base.AgentPath, Role: RoleMaster, StateRoot: stateRoot},
			wantHead: "export PATH='/tmp/bin:/usr/bin'; export QUESTMASTER_ROLE='master'; " +
				"exec '/opt/homebrew/bin/pi' -e '/state/pi/questmaster-pi-messaging.ts'",
		},
		{
			name:     "master with a quoted title and class",
			opts:     CmdOpts{Binary: base.Binary, AgentPath: base.AgentPath, Role: RoleMaster, StateRoot: stateRoot, Title: "Fix Bob's auth", Class: "paladin"},
			wantHead: `export PATH='/tmp/bin:/usr/bin'; export QUESTMASTER_ROLE='master' QUESTMASTER_TITLE='Fix Bob'"'"'s auth' QUESTMASTER_CLASS='paladin'; exec '/opt/homebrew/bin/pi' -e '/state/pi/questmaster-pi-messaging.ts' --name 'Fix Bob'"'"'s auth'`,
		},
		{
			name: "worker with a title and master class",
			opts: CmdOpts{Binary: base.Binary, AgentPath: base.AgentPath, Role: RoleWorker, Title: "scan repo", MasterClass: "wizard"},
			wantHead: "export PATH='/tmp/bin:/usr/bin'; " +
				"export QUESTMASTER_ROLE='worker' QUESTMASTER_TITLE='scan repo' QUESTMASTER_MASTER_CLASS='wizard'; " +
				"exec '/opt/homebrew/bin/pi' --name 'scan repo'",
		},
		{
			name: "worker without title, class or extension",
			opts: CmdOpts{Binary: base.Binary, AgentPath: base.AgentPath, Role: RoleWorker},
			wantHead: "export PATH='/tmp/bin:/usr/bin'; export QUESTMASTER_ROLE='worker'; " +
				"exec '/opt/homebrew/bin/pi'",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			got := NewPi(AgentConfig{}).BuildCmd(tt.opts)
			head, _, found := strings.Cut(got, " --append-system-prompt ")
			if !found {
				t.Fatalf("BuildCmd() has no system prompt flag: %q", got)
			}
			if head != tt.wantHead {
				t.Fatalf("BuildCmd() head = %q, want %q", head, tt.wantHead)
			}
		})
	}
}

// TestPiBuildCmd_ModelAndThinkingOverride guards the two things that matter
// now that there is no hardcoded per-role default: no --model or --thinking
// flag at all when nothing is configured, for any role, and an explicit
// override always winning.
func TestPiBuildCmd_ModelAndThinkingOverride(t *testing.T) {
	t.Parallel()

	pi := NewPi(AgentConfig{})
	base := CmdOpts{Binary: "/opt/homebrew/bin/pi", AgentPath: "/tmp/bin:/usr/bin"}

	for _, role := range []SessionRole{RoleWorker, RoleMaster} {
		got := pi.BuildCmd(withRole(base, role))
		if strings.Contains(got, "--model '") {
			t.Fatalf("pi role %v with no override should omit --model: %q", role, got)
		}
		if strings.Contains(got, "--thinking") {
			t.Fatalf("pi role %v with no override should omit --thinking: %q", role, got)
		}
	}

	override := base
	override.Role = RoleWorker
	override.Model = "openai/custom"
	if got := pi.BuildCmd(override); !strings.Contains(got, "--model 'openai/custom'") {
		t.Fatalf("explicit override should win for pi: %q", got)
	}
}

func TestPromptsOmitCompanionAndTransportTokens(t *testing.T) {
	t.Parallel()

	providers := map[string]Agent{
		"claude": NewClaude(AgentConfig{}),
		"codex":  NewCodex(AgentConfig{}),
		"pi":     NewPi(AgentConfig{}),
	}
	banned := []string{
		"--companion",
		"COMPANION_NOT_AVAILABLE",
		"agent-transport/scripts",
	}

	for providerName, provider := range providers {
		for promptName, prompt := range map[string]string{
			"master": provider.MasterPrompt(),
			"worker": provider.WorkerPrompt(),
		} {
			for _, token := range banned {
				if strings.Contains(prompt, token) {
					t.Fatalf("%s %s prompt contains removed token %q: %q", providerName, promptName, token, prompt)
				}
			}
		}
	}
}

func TestProviderMetadata(t *testing.T) {
	t.Parallel()

	claude := NewClaude(AgentConfig{})
	codex := NewCodex(AgentConfig{})

	if claude.ResumeKey() != "claude_session_id" {
		t.Fatalf("Claude ResumeKey = %q, want claude_session_id", claude.ResumeKey())
	}
	if codex.ResumeKey() != "codex_thread_id" {
		t.Fatalf("Codex ResumeKey = %q, want codex_thread_id", codex.ResumeKey())
	}
	if claude.MasterPrompt() == "" {
		t.Fatal("Claude MasterPrompt() is empty")
	}
	if claude.WorkerPrompt() == "" {
		t.Fatal("Claude WorkerPrompt() is empty")
	}
	if codex.MasterPrompt() == "" {
		t.Fatal("Codex MasterPrompt() is empty")
	}
	if codex.WorkerPrompt() == "" {
		t.Fatal("Codex WorkerPrompt() is empty")
	}
}

func configShellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", "'\"'\"'") + "'"
}

func TestClaudePreLaunchSetup_UnsetsClaudeCode(t *testing.T) {
	t.Parallel()

	client := &recordingTmuxClient{}
	if err := NewClaude(AgentConfig{}).PreLaunchSetup(context.Background(), client, "qm-test"); err != nil {
		t.Fatalf("PreLaunchSetup: %v", err)
	}

	want := []unsetCall{{session: "qm-test", key: "CLAUDECODE"}}
	if !reflect.DeepEqual(client.unsetCalls, want) {
		t.Fatalf("unset calls = %+v, want only the session's %+v", client.unsetCalls, want)
	}
}

type unsetCall struct {
	session string
	key     string
}

type recordingTmuxClient struct {
	unsetCalls []unsetCall
}

func (c *recordingTmuxClient) UnsetEnvironment(_ context.Context, session, key string) error {
	c.unsetCalls = append(c.unsetCalls, unsetCall{session: session, key: key})
	return nil
}

func TestClaudeBuildCmd_Chrome(t *testing.T) {
	t.Parallel()

	claude := NewClaude(AgentConfig{})
	base := CmdOpts{Binary: "/usr/local/bin/claude", AgentPath: "/tmp/bin:/usr/bin", Role: RoleWorker}
	for _, tc := range []struct {
		name         string
		chrome       bool
		mode         string
		wantChrome   bool
		wantAfterSep bool // the flag follows the launcher's "--" separator
	}{
		{name: "tui default", mode: ""},
		{name: "headless default", mode: state.ModeHeadless},
		{name: "tui chrome", chrome: true, mode: "", wantChrome: true},
		{name: "headless chrome", chrome: true, mode: state.ModeHeadless, wantChrome: true, wantAfterSep: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			opts := base
			opts.Chrome, opts.Mode = tc.chrome, tc.mode
			got := claude.BuildCmd(opts)
			if has := strings.Contains(got, " --chrome"); has != tc.wantChrome {
				t.Fatalf("--chrome present = %v, want %v: %q", has, tc.wantChrome, got)
			}
			if tc.wantAfterSep {
				before, after, _ := strings.Cut(got, " -- ")
				if strings.Contains(before, "--chrome") || !strings.Contains(after, "--chrome") {
					t.Fatalf("--chrome must be a session flag after the launcher's --: %q", got)
				}
			}
		})
	}
}

func TestValidateChrome(t *testing.T) {
	t.Parallel()

	for _, name := range Names() {
		err := ValidateChrome(name)
		if SpecOf(name).Chrome {
			if err != nil {
				t.Errorf("ValidateChrome(%s) = %v, want nil", name, err)
			}
			continue
		}
		if err == nil || !strings.Contains(err.Error(), "--chrome") || !strings.Contains(err.Error(), SpecOf(name).DisplayName) {
			t.Errorf("ValidateChrome(%s) = %v, want an error naming the flag and the agent", name, err)
		}
	}
	for name, want := range map[string]bool{"claude": true, "codex": false, "pi": false} {
		if got := SpecOf(name).Chrome; got != want {
			t.Errorf("%s Chrome capability = %v, want %v", name, got, want)
		}
	}
}
