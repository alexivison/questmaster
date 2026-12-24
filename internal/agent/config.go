package agent

// Config is the resolved questmaster agent configuration.
type Config struct {
	Agents map[string]AgentConfig
	// Agent names the harness a new session's agent pane runs.
	Agent string
}

// AgentConfig describes one configured agent provider.
type AgentConfig struct {
	CLI string
}

// ConfigOverrides are per-session overrides.
type ConfigOverrides struct {
	Agent string
}

// DefaultConfig returns the built-in Claude agent layout. The agent set is
// derived from providerDefs so a new built-in harness is picked up here
// automatically.
func DefaultConfig() *Config {
	return &Config{
		Agents: buildDefaultConfigAgents(),
		Agent:  "claude",
	}
}

// defaultConfigAgents is the memoized built-in agent map, derived once from
// providerDefs. Use it for read-only lookups so the fallback path does not
// rebuild the whole DefaultConfig on every call.
var defaultConfigAgents = buildDefaultConfigAgents()

func buildDefaultConfigAgents() map[string]AgentConfig {
	agents := make(map[string]AgentConfig, len(providerDefs))
	for _, d := range providerDefs {
		agents[d.spec.Name] = d.defaultConfig()
	}
	return agents
}

// LoadConfig returns the built-in config with optional per-session overrides
// applied.
func LoadConfig(overrides *ConfigOverrides) *Config {
	cfg := DefaultConfig()
	if overrides != nil && overrides.Agent != "" {
		cfg.Agent = overrides.Agent
	}
	return cfg
}
