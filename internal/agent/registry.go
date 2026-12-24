package agent

import (
	"fmt"
)

// Registry holds the configured agent providers.
type Registry struct {
	agents    map[string]Agent
	paneAgent Agent
}

// providerConstructors is derived from providerDefs (the single source of
// truth).
var providerConstructors = buildProviderConstructors()

func buildProviderConstructors() map[string]func(AgentConfig) Agent {
	m := make(map[string]func(AgentConfig) Agent, len(providerDefs))
	for _, d := range providerDefs {
		m[d.spec.Name] = d.new
	}
	return m
}

// NewRegistry builds a registry from a loaded config.
func NewRegistry(cfg *Config) (*Registry, error) {
	if cfg == nil {
		cfg = DefaultConfig()
	}

	r := &Registry{
		agents: make(map[string]Agent, len(cfg.Agents)),
	}

	for name, agentCfg := range cfg.Agents {
		constructor, ok := providerConstructors[name]
		if !ok {
			return nil, fmt.Errorf("unknown agent %q", name)
		}
		r.agents[name] = constructor(agentCfg)
	}

	if cfg.Agent == "" {
		return nil, fmt.Errorf("agent role is not configured")
	}
	paneAgent, ok := r.agents[cfg.Agent]
	if !ok {
		return nil, fmt.Errorf("role %s references unknown agent %q", RoleAgent, cfg.Agent)
	}
	r.paneAgent = paneAgent

	return r, nil
}

// Get returns a configured agent provider by name.
func (r *Registry) Get(name string) (Agent, error) {
	agent, ok := r.agents[name]
	if !ok {
		return nil, fmt.Errorf("agent %q is not configured", name)
	}
	return agent, nil
}

// PaneAgent returns the agent a new session's agent pane runs.
func (r *Registry) PaneAgent() Agent {
	return r.paneAgent
}

// Resolve returns an agent by name, preferring the configured registry and
// falling back to built-in providers when the current config does not have it.
func Resolve(name string, registry *Registry) (Agent, error) {
	if registry != nil {
		if agent, err := registry.Get(name); err == nil {
			return agent, nil
		}
	}

	constructor, ok := providerConstructors[name]
	if !ok {
		return nil, fmt.Errorf("agent %q is not configured", name)
	}
	cfg := AgentConfig{}
	if builtin, ok := defaultConfigAgents[name]; ok {
		cfg = builtin
	}
	return constructor(cfg), nil
}
