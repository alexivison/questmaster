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

// Health score constants. The score is 1 at a conversation's first request and reaches 0
// when the conversation has spent its budget: BudgetContexts full contexts of
// the hand-off limit, counting the context that compactions have already
// summarised and the context now. It never rises on a compaction.
const (
	// DefaultContextLimitTokens is the hand-off limit when none is set: the size
	// of one full context. HealthSettingsFile overrides it.
	DefaultContextLimitTokens int64 = 250_000
	// ContextLimitShareOfWindow caps the limit at this share of a window the
	// harness reports, so a small window hands off before it fills.
	ContextLimitShareOfWindow = 0.6
	// DefaultBudgetContexts is the budget, in full contexts, when none is set.
	// The saved value is a whole number from MinBudgetContexts to MaxBudgetContexts.
	DefaultBudgetContexts = 4
	MinBudgetContexts     = 1
	MaxBudgetContexts     = 10
	// StartShareOfLimit caps the starting context the score leaves out at this
	// share of the limit, so a huge first message, or a conversation first seen
	// when it was already long, still costs health.
	StartShareOfLimit = 0.4
	// CompactSoonShare and HandOffSoonShare are the shares of the limit and of
	// the budget from which the reason says to compact or hand off soon.
	CompactSoonShare = 0.8
	HandOffSoonShare = 0.9
	// CacheColdAfter and CacheColdMinTokens define cache_cold: the latest
	// request is older than CacheColdAfter and the context at least
	// CacheColdMinTokens, so the next turn re-reads the whole context uncached.
	CacheColdAfter     = time.Hour
	CacheColdMinTokens = 100_000
)

// HealthSettingsFile is the basename of the health settings under the state
// root: {"context_limit_tokens": <int>, "budget_contexts": <int>}. Either key
// may be missing.
const HealthSettingsFile = "health-settings.json"

const healthSettingsLimit = 1 << 16

type healthSettingsFile struct {
	ContextLimitTokens int64 `json:"context_limit_tokens,omitempty"`
	BudgetContexts     int   `json:"budget_contexts,omitempty"`
}

// HealthSettings are the two settings the score uses.
type HealthSettings struct {
	// ContextLimitTokens is the hand-off limit L: the size of one full context.
	ContextLimitTokens int64 `json:"context_limit_tokens"`
	// BudgetContexts is K: how many full contexts a conversation may spend.
	BudgetContexts int `json:"budget_contexts"`
}

// ValidBudgetContexts reports whether n can be saved as the budget.
func ValidBudgetContexts(n int) bool {
	return n >= MinBudgetContexts && n <= MaxBudgetContexts
}

// withDefaults fills a missing or invalid setting with its default.
func (s HealthSettings) withDefaults() HealthSettings {
	if s.ContextLimitTokens <= 0 {
		s.ContextLimitTokens = DefaultContextLimitTokens
	}
	if !ValidBudgetContexts(s.BudgetContexts) {
		s.BudgetContexts = DefaultBudgetContexts
	}
	return s
}

// readHealthSettingsFile returns the saved values as written, zero where a key
// is missing. A missing, oversized or malformed file gives none.
func readHealthSettingsFile(root string) healthSettingsFile {
	f, err := os.Open(filepath.Join(root, HealthSettingsFile))
	if err != nil {
		return healthSettingsFile{}
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, healthSettingsLimit+1))
	if err != nil || len(data) > healthSettingsLimit {
		return healthSettingsFile{}
	}
	var saved healthSettingsFile
	if json.Unmarshal(data, &saved) != nil {
		return healthSettingsFile{}
	}
	return saved
}

// ReadHealthSettings returns the settings in effect: each saved value, else its
// default. A non-positive limit and a budget outside its range give the default.
func ReadHealthSettings(root string) HealthSettings {
	saved := readHealthSettingsFile(root)
	return HealthSettings{ContextLimitTokens: saved.ContextLimitTokens, BudgetContexts: saved.BudgetContexts}.withDefaults()
}

// WriteHealthSettings saves the hand-off limit, the budget, or both: a nil
// argument keeps the saved value. It refuses a non-positive limit, a budget
// outside MinBudgetContexts..MaxBudgetContexts, and a call that changes
// nothing, and returns the settings in effect.
func WriteHealthSettings(root string, limit *int64, budget *int) (HealthSettings, error) {
	if limit == nil && budget == nil {
		return HealthSettings{}, fmt.Errorf("health settings need a context limit or a budget")
	}
	if limit != nil && *limit <= 0 {
		return HealthSettings{}, fmt.Errorf("context limit must be positive")
	}
	if budget != nil && !ValidBudgetContexts(*budget) {
		return HealthSettings{}, fmt.Errorf("budget must be a whole number of contexts from %d to %d", MinBudgetContexts, MaxBudgetContexts)
	}
	if err := EnsurePrivateStateRoot(root); err != nil {
		return HealthSettings{}, fmt.Errorf("create state root: %w", err)
	}
	saved := readHealthSettingsFile(root)
	if limit != nil {
		saved.ContextLimitTokens = *limit
	}
	if budget != nil {
		saved.BudgetContexts = *budget
	}
	data, err := json.MarshalIndent(saved, "", "  ")
	if err != nil {
		return HealthSettings{}, fmt.Errorf("marshal health settings: %w", err)
	}
	if err := writeFileAtomically(filepath.Join(root, HealthSettingsFile), append(data, '\n')); err != nil {
		return HealthSettings{}, err
	}
	return HealthSettings{ContextLimitTokens: saved.ContextLimitTokens, BudgetContexts: saved.BudgetContexts}.withDefaults(), nil
}

// HealthScoring is what turns measurements into a score at read time.
type HealthScoring struct {
	Now time.Time
	// Settings are the limit before a reported window caps it, and the budget.
	// A zero value means the defaults.
	Settings HealthSettings
}

// NoteCompaction records a compaction of a context of the given size; zero
// means the size is unknown. A compaction with no recorded size counts as one
// full context (the limit) when the score is read.
func (c *ConversationHealth) NoteCompaction(contextTokens int64) {
	c.Compactions++
	if contextTokens > 0 {
		c.SummarisedTokens += contextTokens
		c.SizedCompactions++
	}
}

// NoteStart records the context size of the conversation's first request. The
// smallest start seen is kept, and none is taken after a compaction, so
// measuring a transcript again never raises the score.
func (c *ConversationHealth) NoteStart(contextTokens int64) {
	if contextTokens <= 0 || c.Compactions > 0 || (c.StartTokens > 0 && c.StartTokens <= contextTokens) {
		return
	}
	c.StartTokens = contextTokens
}

// applyScore fills the score fields and cache_cold from the measurements.
// It leaves the score out when nothing was measured: no context figure and no
// compaction.
//
//	health = clamp(1 - (summarised + context - start) / (K * L - start), 0, 1)
//
// Start is StartTokens, at most StartShareOfLimit of L: a handoff cannot win it
// back, so it costs no health. The budget still runs out at K * L.
// L is the limit, capped at ContextLimitShareOfWindow of a reported window; K is
// the budget in contexts. Summarised is the size of the context each compaction
// summarised, the previous summary included; a compaction whose size was never
// recorded (an older record, or a harness that did not report one) counts as L.
// Context is the current context size, what the next compaction would summarise.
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
	settings := scoring.Settings.withDefaults()
	limit := settings.ContextLimitTokens
	if window > 0 {
		limit = min(limit, int64(math.Round(ContextLimitShareOfWindow*float64(window))))
	}
	limit = max(limit, 1)
	unsized := uint64(0)
	if c.Compactions > c.SizedCompactions {
		unsized = c.Compactions - c.SizedCompactions
	}
	spent := float64(c.SummarisedTokens) + float64(unsized)*float64(limit) + float64(tokens)
	budget := float64(settings.BudgetContexts) * float64(limit)
	start := min(float64(c.StartTokens), StartShareOfLimit*float64(limit))
	score := math.Round(min(max(1-(spent-start)/(budget-start), 0), 1)*100) / 100
	h.Score = &score
	h.BudgetTokens = int64(math.Round(budget))
	h.SpentTokens = int64(math.Round(spent))
	h.ScoreReason = scoreReason(spent, budget, tokens, limit, settings.BudgetContexts)
}

// scoreReason says what to do: hand off when the budget is nearly or fully
// spent, else compact when the context is near the limit, else where the
// conversation stands. A compaction cannot help once the budget is gone, so
// handing off comes first.
func scoreReason(spent, budget float64, tokens, limit int64, contexts int) string {
	used := fmt.Sprintf("%s of %d %s spent", formatContexts(spent/float64(limit)), contexts, pluralContexts(contexts))
	switch {
	case spent >= budget:
		return "hand off: " + used
	case spent >= HandOffSoonShare*budget:
		return "hand off soon: " + used
	}
	if tokens <= 0 {
		// Right after a compaction, before a request reports the new size.
		return used
	}
	context := fmt.Sprintf("context %s of %s", formatTokens(tokens), formatTokens(limit))
	switch {
	case tokens >= limit:
		return "compact now: " + context
	case float64(tokens) >= CompactSoonShare*float64(limit):
		return "compact soon: " + context
	}
	return used + ", " + context
}

func pluralContexts(n int) string {
	if n == 1 {
		return "context"
	}
	return "contexts"
}

// formatContexts shows contexts to one decimal, rounded down so a figure reads
// as spent only once it is.
func formatContexts(x float64) string {
	v := math.Floor(x*10+1e-9) / 10
	if v == math.Trunc(v) {
		return fmt.Sprintf("%d", int64(v))
	}
	return fmt.Sprintf("%.1f", v)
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
