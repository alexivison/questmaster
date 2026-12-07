package serve

import (
	"encoding/json"
	"fmt"

	"github.com/alexivison/questmaster/internal/state"
)

// HealthSettingsResult is the reply to health.settings: the settings now saved.
type HealthSettingsResult struct {
	ContextLimitTokens int64 `json:"context_limit_tokens"`
	BudgetContexts     int   `json:"budget_contexts"`
}

// mutateHealthSettings saves the hand-off limit L, the budget K in full
// contexts, or both; a field left out keeps its saved value. The change applies
// at the next snapshot, because scores are computed when a snapshot is read.
func (s *Server) mutateHealthSettings(payload mutationPayload) (any, error) {
	var limit *int64
	if len(payload.ContextLimitTokens) > 0 {
		var tokens *int64
		if err := json.Unmarshal(payload.ContextLimitTokens, &tokens); err != nil || tokens == nil || *tokens <= 0 {
			return nil, fmt.Errorf("context_limit_tokens must be a positive integer")
		}
		limit = tokens
	}
	var budget *int
	if len(payload.BudgetContexts) > 0 {
		var contexts *int
		if err := json.Unmarshal(payload.BudgetContexts, &contexts); err != nil || contexts == nil || !state.ValidBudgetContexts(*contexts) {
			return nil, fmt.Errorf("budget_contexts must be a whole number from %d to %d", state.MinBudgetContexts, state.MaxBudgetContexts)
		}
		budget = contexts
	}
	if limit == nil && budget == nil {
		return nil, fmt.Errorf("health.settings needs context_limit_tokens or budget_contexts")
	}
	saved, err := state.WriteHealthSettings(s.mutationStore().Root(), limit, budget)
	if err != nil {
		return nil, err
	}
	return HealthSettingsResult(saved), nil
}
