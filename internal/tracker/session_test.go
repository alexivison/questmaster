package tracker

import (
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

func TestManifestToSessionRowKeepsRawAgentName(t *testing.T) {
	t.Parallel()

	row := ManifestToSessionRow("qm-raw-agent", state.Manifest{
		SessionID: "qm-raw-agent",
		Title:     "Raw agent",
		Agents: []state.AgentManifest{{
			Name: "future-agent",
			Role: "agent",
		}},
	}, true)

	if row.Agent != "future-agent" {
		t.Fatalf("Agent = %q, want raw manifest agent", row.Agent)
	}
}

func TestManifestToSessionRowCarriesTheRequestedAndTheReportedRuntime(t *testing.T) {
	t.Parallel()

	manifest := func(agent state.AgentManifest) state.Manifest {
		agent.Name, agent.Role = "claude", "agent"
		return state.Manifest{SessionID: "qm-worker", Title: "Worker", Agents: []state.AgentManifest{agent}}
	}
	tests := []struct {
		name                                       string
		agent                                      state.AgentManifest
		model, effort, requestedModel, requestedEf string
	}{
		{
			name:           "a headless run reports its own and keeps the request",
			agent:          state.AgentManifest{Model: "sonnet", ReasoningEffort: "high", ActualModel: "claude-sonnet-5-5", ActualReasoningEffort: "medium", ActualModelName: "Sonnet"},
			model:          "claude-sonnet-5-5",
			effort:         "medium",
			requestedModel: "sonnet",
			requestedEf:    "high",
		},
		{
			name:           "a worker that never reported carries only the request",
			agent:          state.AgentManifest{Model: "sonnet"},
			requestedModel: "sonnet",
		},
		{
			name:  "a launch that took the defaults carries neither",
			agent: state.AgentManifest{},
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()

			row := ManifestToSessionRow("qm-worker", manifest(tt.agent), true)
			if row.Model != tt.model || row.ReasoningEffort != tt.effort {
				t.Errorf("reported runtime = %q/%q, want %q/%q", row.Model, row.ReasoningEffort, tt.model, tt.effort)
			}
			if row.ModelName != tt.agent.ActualModelName {
				t.Errorf("model name = %q, want %q", row.ModelName, tt.agent.ActualModelName)
			}
			if row.RequestedModel != tt.requestedModel || row.RequestedReasoningEffort != tt.requestedEf {
				t.Errorf("requested runtime = %q/%q, want %q/%q", row.RequestedModel, row.RequestedReasoningEffort, tt.requestedModel, tt.requestedEf)
			}
		})
	}
}
