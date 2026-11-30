package agent

// providerDef ties an agent's static Spec to its constructor. providerDefs is
// the single source of truth from which the constructor map, the default
// config, and the master harness-guide order are all derived, so a new
// built-in harness is declared in exactly one place rather than threaded
// through several parallel lists.
type providerDef struct {
	spec Spec
	new  func(AgentConfig) Agent
}

func (d providerDef) defaultConfig() AgentConfig {
	return AgentConfig{CLI: d.spec.DefaultCLI}
}

// providerDefs lists the built-in harnesses in master harness-guide order.
// The stub provider is intentionally absent: it is constructable (for the
// reference adapter and tests) but is not a default-config agent and carries
// no harness-guide blurb.
var providerDefs = []providerDef{
	{spec: claudeSpec, new: func(c AgentConfig) Agent { return NewClaude(c) }},
	{spec: codexSpec, new: func(c AgentConfig) Agent { return NewCodex(c) }},
	{spec: piSpec, new: func(c AgentConfig) Agent { return NewPi(c) }},
}

// specsByName indexes the built-in specs for capability lookups by the agent
// name recorded in a session manifest. Unknown names resolve to the zero Spec,
// which uses direct pane reads with the generic filter.
var specsByName = buildSpecsByName()

func buildSpecsByName() map[string]Spec {
	m := make(map[string]Spec, len(providerDefs))
	for _, d := range providerDefs {
		m[d.spec.Name] = d.spec
	}
	return m
}

// SpecOf returns the named agent's static spec. Unknown names resolve to the
// zero Spec, which is the safe default for callers.
func SpecOf(name string) Spec {
	return specsByName[name]
}

// IsBuiltin reports whether name belongs to the built-in harness catalogue.
func IsBuiltin(name string) bool {
	_, ok := specsByName[name]
	return ok
}

// Names lists the built-in agent names in harness-guide order.
func Names() []string {
	names := make([]string, 0, len(providerDefs))
	for _, d := range providerDefs {
		names = append(names, d.spec.Name)
	}
	return names
}

// UsesSidecarState reports whether the agent uses the Pi event format, which
// publishes structured activity for worker reads.
func UsesSidecarState(name string) bool {
	return specsByName[name].Runtime.Hook == HookPi
}

// UsesCodexFilter reports whether the named agent's pane should be read with
// the Codex-specific line filter.
func UsesCodexFilter(name string) bool {
	return specsByName[name].Filter == filterCodex
}
