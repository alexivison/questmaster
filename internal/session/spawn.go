package session

import (
	"context"
	"fmt"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// SpawnOpts configures a worker session spawned from a master.
type SpawnOpts struct {
	Title string
	Cwd   string
	// DisplayColor is an explicit named color selected for this worker.
	DisplayColor string
	// ResumeIDs maps agent name → resume ID.
	ResumeIDs map[string]string
	// Prompt is the worker's first user turn.
	Prompt string
	// SystemBrief is a rare worker-only system override appended after
	// the built-in worker system prompt.
	SystemBrief string
	Detached    bool
	Registry    *agent.Registry
	// Model overrides the worker agent's model.
	Model string
	// ReasoningEffort overrides the worker agent's reasoning effort.
	ReasoningEffort string
	// Chrome starts the worker with Claude in Chrome (--chrome). Refused for an
	// agent whose harness has no such mode.
	Chrome bool
	// PrepareCwd makes the worker's directory (StartOpts.PrepareCwd). It is
	// given Cwd, or the master's directory.
	PrepareCwd func(ctx context.Context, cwd string) (Cwd, error)
}

// Spawn creates a new worker session owned by the given master.
func (s *Service) Spawn(ctx context.Context, masterID string, opts SpawnOpts) (StartResult, error) {
	if !state.IsValidSessionID(masterID) {
		return StartResult{}, fmt.Errorf("invalid master session name %q", masterID)
	}

	m, err := s.Store.Read(masterID)
	if err != nil {
		return StartResult{}, fmt.Errorf("read master manifest: %w", err)
	}
	if m.AgentSessionType() != "master" {
		return StartResult{}, fmt.Errorf("session %q is not a master", masterID)
	}

	cwd := opts.Cwd
	if cwd == "" {
		cwd = m.Cwd
	}

	registry := opts.Registry
	if registry == nil {
		var err error
		registry, err = WorkerSpawnRegistryWithBase(m, s.Registry, nil)
		if err != nil {
			return StartResult{}, fmt.Errorf("resolve worker agent layout: %w", err)
		}
	}

	child := *s
	child.Registry = registry

	// Taken before the start, so that no report the worker makes can be older.
	briefedAt := time.Now().UTC()
	result, err := child.Start(ctx, StartOpts{
		Title:           opts.Title,
		Cwd:             cwd,
		MasterID:        masterID,
		DisplayColor:    opts.DisplayColor,
		ResumeIDs:       opts.ResumeIDs,
		Prompt:          opts.Prompt,
		SystemBrief:     opts.SystemBrief,
		Detached:        opts.Detached,
		Model:           opts.Model,
		ReasoningEffort: opts.ReasoningEffort,
		Chrome:          opts.Chrome,
		PrepareCwd:      opts.PrepareCwd,
	})
	if err != nil {
		return StartResult{}, err
	}
	if opts.Prompt != "" {
		_ = state.SetBriefedAt(ctx, s.Store.Root(), result.SessionID, briefedAt)
		_ = workerfeed.RecordSpawnPromptAt(s.Store.Root(), result.SessionID, opts.Prompt, time.Now().UTC())
	}
	return result, nil
}

// WorkerSpawnRegistry resolves the worker agent layout for a master. Workers
// inherit the master's agent unless a per-spawn override is provided.
func WorkerSpawnRegistry(master state.Manifest, overrides *agent.ConfigOverrides) (*agent.Registry, error) {
	return WorkerSpawnRegistryWithBase(master, nil, overrides)
}

func WorkerSpawnRegistryWithBase(master state.Manifest, base *agent.Registry, overrides *agent.ConfigOverrides) (*agent.Registry, error) {
	agentName := masterAgent(master)
	if overrides != nil && overrides.Agent != "" {
		agentName = overrides.Agent
	}

	effective := &agent.ConfigOverrides{
		Agent: agentName,
	}
	cfg, err := agent.LoadConfig(effective)
	if err != nil {
		return nil, err
	}
	if base != nil {
		for name := range cfg.Agents {
			if provider, err := base.Get(name); err == nil && provider.Binary() != "" {
				agentCfg := cfg.Agents[name]
				agentCfg.CLI = provider.Binary()
				cfg.Agents[name] = agentCfg
			}
		}
	}
	return agent.NewRegistry(cfg)
}

func masterAgent(master state.Manifest) string {
	for _, spec := range master.Agents {
		if spec.Role == string(agent.RoleAgent) && spec.Name != "" {
			return spec.Name
		}
	}
	return "claude"
}
