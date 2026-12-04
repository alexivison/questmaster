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

// Health score constants. The score is 1 for a conversation at its own
// starting context and falls as the context grows towards the hand-off limit
// and as the conversation is compacted.
const (
	// DefaultContextLimitTokens is the hand-off limit when none is set: the
	// context size at which the score reaches 0. HealthSettingsFile overrides it.
	DefaultContextLimitTokens int64 = 250_000
	// ContextLimitShareOfWindow caps the limit at this share of a window the
	// harness reports, so a small window hands off before it fills.
	ContextLimitShareOfWindow = 0.6
	// DefaultBaselineTokens is the conversation's starting context until a
	// request shows it.
	DefaultBaselineTokens int64 = 25_000
	// CompactionPenalty is what each compaction takes off the score, for up to
	// MaxPenalizedCompactions compactions.
	CompactionPenalty       = 0.05
	MaxPenalizedCompactions = 3
	// CacheColdAfter and CacheColdMinTokens define cache_cold: the latest
	// request is older than CacheColdAfter and the context at least
	// CacheColdMinTokens, so the next turn re-reads the whole context uncached.
	CacheColdAfter     = time.Hour
	CacheColdMinTokens = 100_000
)

// HealthSettingsFile is the basename of the health settings under the state
// root: {"context_limit_tokens": <int>}.
const HealthSettingsFile = "health-settings.json"

const healthSettingsLimit = 1 << 16

type healthSettings struct {
	ContextLimitTokens int64 `json:"context_limit_tokens"`
}

// ReadContextLimit returns the hand-off limit: context_limit_tokens from
// health-settings.json, else DefaultContextLimitTokens. A missing, oversized,
// malformed or non-positive setting gives the default.
func ReadContextLimit(root string) int64 {
	f, err := os.Open(filepath.Join(root, HealthSettingsFile))
	if err != nil {
		return DefaultContextLimitTokens
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, healthSettingsLimit+1))
	if err != nil || len(data) > healthSettingsLimit {
		return DefaultContextLimitTokens
	}
	var settings healthSettings
	if json.Unmarshal(data, &settings) != nil || settings.ContextLimitTokens <= 0 {
		return DefaultContextLimitTokens
	}
	return settings.ContextLimitTokens
}

// WriteContextLimit saves the hand-off limit. A non-positive limit is refused.
func WriteContextLimit(root string, tokens int64) error {
	if tokens <= 0 {
		return fmt.Errorf("context limit must be positive")
	}
	if err := EnsurePrivateStateRoot(root); err != nil {
		return fmt.Errorf("create state root: %w", err)
	}
	data, err := json.MarshalIndent(healthSettings{ContextLimitTokens: tokens}, "", "  ")
	if err != nil {
		return fmt.Errorf("marshal health settings: %w", err)
	}
	return writeFileAtomically(filepath.Join(root, HealthSettingsFile), append(data, '\n'))
}

// HealthScoring is what turns measurements into a score at read time.
type HealthScoring struct {
	Now time.Time
	// Limit is the hand-off limit before a reported window caps it.
	Limit int64
}

// NoteContext records a context size seen in the conversation. The smallest one
// since the conversation started or was last compacted is its baseline.
func (c *ConversationHealth) NoteContext(tokens int64) {
	if tokens > 0 && (c.BaselineTokens == 0 || tokens < c.BaselineTokens) {
		c.BaselineTokens = tokens
	}
}

// applyScore fills the score fields and cache_cold from the measurements.
// It leaves the score out when nothing was measured: no context figure and no
// compaction. With compactions but no context figure, as right after a
// compaction, there is no context pressure.
//
// The context pressure is the context's distance from the conversation's own
// baseline towards the limit; the limit is capped at ContextLimitShareOfWindow
// of a reported window.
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
	limit := scoring.Limit
	if limit <= 0 {
		limit = DefaultContextLimitTokens
	}
	if window > 0 {
		limit = min(limit, int64(math.Round(ContextLimitShareOfWindow*float64(window))))
	}
	baseline := c.BaselineTokens
	if baseline <= 0 {
		baseline = DefaultBaselineTokens
	}
	pressure := 0.0
	switch {
	case tokens <= 0:
	case limit <= baseline:
		if tokens >= limit {
			pressure = 1
		}
	default:
		pressure = max(float64(tokens-baseline)/float64(limit-baseline), 0)
	}
	compaction := CompactionPenalty * float64(min(c.Compactions, MaxPenalizedCompactions))
	score := math.Round(min(max(1-pressure-compaction, 0), 1)*100) / 100
	h.Score = &score
	h.BudgetTokens = limit
	h.ScoreReason = fmt.Sprintf("context %s of %s", formatTokens(tokens), formatTokens(limit))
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
