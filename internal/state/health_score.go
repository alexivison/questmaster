package state

import (
	"encoding/json"
	"fmt"
	"io"
	"math"
	"os"
	"path/filepath"
	"time"
)

// Health score constants. The score is 1 for a fresh conversation and falls as
// the context grows and as the conversation is compacted.
const (
	// DefaultContextBudgetTokens is the context budget used when the agent
	// reports no window. HealthSettingsFile can override it.
	DefaultContextBudgetTokens int64 = 250_000
	// ContextBudgetShareOfWindow is the share of a reported window that counts
	// as the budget.
	ContextBudgetShareOfWindow = 0.6
	// CompactionPenalty is what each compaction takes off the score, up to
	// MaxCompactionPenalty in total.
	CompactionPenalty    = 0.15
	MaxCompactionPenalty = 0.45
	// CacheColdAfter and CacheColdMinTokens define cache_cold: the latest
	// request is older than CacheColdAfter and the context at least
	// CacheColdMinTokens, so the next turn re-reads the whole context uncached.
	CacheColdAfter     = time.Hour
	CacheColdMinTokens = 100_000
)

// HealthSettingsFile is the basename of the health settings under the state
// root: {"context_budget_tokens": <int>}.
const HealthSettingsFile = "health-settings.json"

const healthSettingsLimit = 1 << 16

// ReadContextBudget returns the context budget for agents that report no
// window: context_budget_tokens from health-settings.json, else
// DefaultContextBudgetTokens. A missing, oversized, malformed or non-positive
// setting gives the default.
func ReadContextBudget(root string) int64 {
	f, err := os.Open(filepath.Join(root, HealthSettingsFile))
	if err != nil {
		return DefaultContextBudgetTokens
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, healthSettingsLimit+1))
	if err != nil || len(data) > healthSettingsLimit {
		return DefaultContextBudgetTokens
	}
	var settings struct {
		ContextBudgetTokens int64 `json:"context_budget_tokens"`
	}
	if json.Unmarshal(data, &settings) != nil || settings.ContextBudgetTokens <= 0 {
		return DefaultContextBudgetTokens
	}
	return settings.ContextBudgetTokens
}

// HealthScoring is what turns measurements into a score at read time.
type HealthScoring struct {
	Now time.Time
	// Budget is the context budget for agents that report no window.
	Budget int64
}

// applyScore fills the score fields and cache_cold from the measurements.
// It leaves the score out when nothing was measured: no context figure and no
// compaction. With compactions but no context figure, as right after a
// compaction, the context counts as zero.
func (h *SessionHealth) applyScore(scoring HealthScoring) {
	c := h.Conversation
	h.CacheCold = !c.Size.ObservedAt.IsZero() && c.Size.ContextTokens >= CacheColdMinTokens &&
		scoring.Now.Sub(c.Size.ObservedAt) > CacheColdAfter

	tokens, window := c.Size.ContextTokens, c.Size.ContextWindow
	if tokens <= 0 && !c.ContextUsage.ObservedAt.IsZero() {
		tokens, window = c.ContextUsage.Tokens, c.ContextUsage.Window
	}
	if tokens <= 0 && c.Compactions == 0 {
		return
	}
	tokens = max(tokens, 0)
	budget := scoring.Budget
	if budget <= 0 {
		budget = DefaultContextBudgetTokens
	}
	if window > 0 {
		budget = int64(math.Round(ContextBudgetShareOfWindow * float64(window)))
	}
	pressure := float64(tokens) / float64(budget)
	compaction := min(float64(c.Compactions)*CompactionPenalty, MaxCompactionPenalty)
	score := math.Round(min(max(1-pressure-compaction, 0), 1)*100) / 100
	h.Score = &score
	h.BudgetTokens = budget
	h.ScoreReason = fmt.Sprintf("context %s of %s", formatTokens(tokens), formatTokens(budget))
	if compaction > pressure {
		h.ScoreReason = fmt.Sprintf("%d compaction", c.Compactions)
		if c.Compactions != 1 {
			h.ScoreReason += "s"
		}
	}
}

func formatTokens(n int64) string {
	switch {
	case n >= 1_000_000:
		return fmt.Sprintf("%.1fM", float64(n)/1e6)
	case n >= 1000:
		return fmt.Sprintf("%dK", (n+500)/1000)
	}
	return fmt.Sprintf("%d", n)
}
