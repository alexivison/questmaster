package agent

import (
	"context"

	"github.com/alexivison/questmaster/internal/acp"
)

// Spec is the static, per-agent metadata that does not vary between sessions:
// identity, the resume/env key naming, the binary discovery hints,
// runtime, model policy and effort sources. Adapters
// declare this alongside their command, hooks, and native inbox.
type Spec struct {
	Name           string
	DisplayName    string
	DefaultCLI     string
	ResumeKey      string
	ResumeFileName string
	EnvVar         string
	BinaryEnvVar   string
	FallbackPath   string
	Runtime        Runtime
	// Models declares the catalog sources dynamic model suggestions are drawn
	// from. See ModelPolicy.
	Models ModelPolicy
	// Efforts declares the harness-owned source of reasoning-effort levels.
	Efforts EffortSource
	// EffortModel declares where to read the harness default model when the
	// caller leaves the model blank during effort discovery. Its presence also
	// marks model-specific effort data for launch validation.
	EffortModel EffortSource
	// Chrome means the harness can run with Claude in Chrome (claude --chrome),
	// which a spawn may ask for. Only Claude does.
	Chrome bool
	// ACP is set for a harness that speaks the Agent Client Protocol: what it
	// adds to the generic launcher and model listing.
	ACP *acp.Profile
	// WorkerOnly means the harness cannot run a master.
	WorkerOnly bool
	// HeadlessOnly means the harness has no terminal UI to switch to.
	HeadlessOnly bool
}

// base implements the boilerplate half of the Agent interface from a Spec.
// Providers embed it and override only what genuinely differs (BuildCmd is
// required; Claude additionally overrides PreLaunchSetup). The two role
// prompts are shared verbatim across every real harness, so they live here.
type base struct {
	spec Spec
	cli  string
}

// newBase resolves the configured CLI (falling back to the Spec default) and
// returns a base ready to embed.
func newBase(spec Spec, cfg AgentConfig) base {
	cli := cfg.CLI
	if cli == "" {
		cli = spec.DefaultCLI
	}
	return base{spec: spec, cli: cli}
}

func (b base) Name() string        { return b.spec.Name }
func (b base) DisplayName() string { return b.spec.DisplayName }
func (b base) Binary() string      { return b.cli }

func (b base) ResumeKey() string      { return b.spec.ResumeKey }
func (b base) ResumeFileName() string { return b.spec.ResumeFileName }
func (b base) EnvVar() string         { return b.spec.EnvVar }
func (b base) BinaryEnvVar() string   { return b.spec.BinaryEnvVar }
func (b base) FallbackPath() string   { return b.spec.FallbackPath }

func (b base) MasterPrompt() string { return masterPrompt }
func (b base) WorkerPrompt() string { return workerPrompt }

func (b base) PreLaunchSetup(context.Context, TmuxClient, string) error { return nil }
