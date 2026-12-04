package serve

import (
	"encoding/json"
	"fmt"

	"github.com/alexivison/questmaster/internal/state"
)

// HealthSettingsResult is the reply to health.settings: the saved hand-off limit.
type HealthSettingsResult struct {
	ContextLimitTokens int64 `json:"context_limit_tokens"`
}

// mutateHealthSettings saves the hand-off limit the session health score reaches
// 0 at. The change applies at the next snapshot, because scores are computed
// when a snapshot is read.
func (s *Server) mutateHealthSettings(payload mutationPayload) (any, error) {
	var tokens *int64
	if err := json.Unmarshal(payload.ContextLimitTokens, &tokens); err != nil || tokens == nil || *tokens <= 0 {
		return nil, fmt.Errorf("context_limit_tokens must be a positive integer")
	}
	if err := state.WriteContextLimit(s.mutationStore().Root(), *tokens); err != nil {
		return nil, err
	}
	return HealthSettingsResult{ContextLimitTokens: *tokens}, nil
}
