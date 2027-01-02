//go:build linux || darwin

package modelsuggest

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"github.com/alexivison/questmaster/internal/acp"
	"github.com/alexivison/questmaster/internal/agent"
)

// acpProbeTimeout bounds one listing over the Agent Client Protocol: the agent
// starts and opens a session, which takes a few seconds.
const acpProbeTimeout = 15 * time.Second

// acpSettings asks an ACP agent for the settings a new session offers. It runs
// in an empty directory with an empty home of its own, both removed afterwards,
// so no hook, MCP server or stored conversation of the user's takes part.
func acpSettings(ctx context.Context, agentName, binary string) ([]acp.ConfigOption, error) {
	profile := agent.SpecOf(agentName).ACP
	if profile == nil {
		return nil, fmt.Errorf("%s does not speak the Agent Client Protocol", agentName)
	}
	if binary == "" {
		var ok bool
		if binary, ok = probeBinary(agentName); !ok {
			return nil, fmt.Errorf("%s binary not found", agentName)
		}
	}
	ctx, cancel := context.WithTimeout(ctx, acpProbeTimeout)
	defer cancel()
	select {
	case modelProbeSlots <- struct{}{}:
		defer func() { <-modelProbeSlots }()
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	root, err := os.MkdirTemp("", "qm-acp-probe-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(root)
	home, cwd := filepath.Join(root, "home"), filepath.Join(root, "cwd")
	for _, dir := range []string{home, cwd} {
		if err := os.Mkdir(dir, 0o700); err != nil {
			return nil, err
		}
	}
	return acp.List(ctx, binary, profile.Args(home), cwd)
}

// acpModels lists the values of an ACP agent's model setting.
func acpModels(options []acp.ConfigOption) ([]Model, error) {
	setting, ok := acp.Setting(options, acp.CategoryModel)
	if !ok {
		return nil, fmt.Errorf("the agent offers no model setting")
	}
	var models []Model
	for _, choice := range setting.Choices() {
		if len(models) == maxProbedModels {
			return nil, fmt.Errorf("model listing exceeds %d models", maxProbedModels)
		}
		models = append(models, Model{ID: choice.Value, Name: choice.Name, Label: choice.Value})
	}
	return models, nil
}

// acpLevels lists the values of an ACP agent's thought-level setting.
func acpLevels(options []acp.ConfigOption) []string {
	setting, ok := acp.Setting(options, acp.CategoryThoughtLevel)
	if !ok {
		return nil
	}
	var levels []string
	for _, choice := range setting.Choices() {
		levels = append(levels, choice.Value)
	}
	return levels
}
