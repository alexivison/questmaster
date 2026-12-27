package state

import "time"

// SessionHealth is the telemetry exposed for a managed session. Timestamps let
// clients calculate age without the backend emitting clock-only changes.
type SessionHealth struct {
	CreatedAt    string             `json:"created_at,omitempty"`
	Conversation ConversationHealth `json:"conversation,omitzero"`
	// Score is 0 (hand off) to 1 (fresh): what is left of the conversation's
	// budget; absent when nothing has been measured. It is a pointer so 0 is kept.
	Score       *float64 `json:"score,omitempty"`
	ScoreReason string   `json:"score_reason,omitempty"`
	// BudgetTokens is the whole budget, K full contexts of the limit used, and
	// SpentTokens what the conversation has spent of it.
	BudgetTokens int64 `json:"budget_tokens,omitempty"`
	SpentTokens  int64 `json:"spent_tokens,omitempty"`
	// CacheCold is set when the latest request is over an hour old and the
	// context is large, so the next turn pays for an uncached re-read. It is
	// computed at read time and is not part of the score.
	CacheCold bool `json:"cache_cold,omitempty"`
}

// Equal reports whether two health objects carry the same values.
func (h SessionHealth) Equal(o SessionHealth) bool {
	if (h.Score == nil) != (o.Score == nil) || (h.Score != nil && *h.Score != *o.Score) {
		return false
	}
	h.Score, o.Score = nil, nil
	return h == o
}

// ConversationHealth describes the native conversation currently observed by
// Questmaster. Compactions counts completed events received since ObservedSince.
type ConversationHealth struct {
	ObservedSince             time.Time    `json:"observed_since"`
	LastStartedAt             time.Time    `json:"last_started_at,omitzero"`
	Compactions               uint64       `json:"compactions"`
	LastCompactionAt          time.Time    `json:"last_compaction_at,omitzero"`
	AutomaticCompactions      uint64       `json:"automatic_compactions"`
	LastAutomaticCompactionAt time.Time    `json:"last_automatic_compaction_at,omitzero"`
	ContextUsage              ContextUsage `json:"context_usage,omitzero"`
	Size                      SessionSize  `json:"size,omitzero"`
	// StartTokens is the context size of the conversation's first request (Pi: its
	// first sample): the system prompt, tools, instructions and first message that
	// a fresh conversation would carry too. Zero when the start was not seen.
	StartTokens int64 `json:"start_tokens,omitempty"`
	// SummarisedTokens is the size of the context each compaction summarised,
	// summed over the compactions whose size was recorded (SizedCompactions of
	// the Compactions). Each compaction summarises the previous summary again,
	// so the sizes add up.
	SummarisedTokens int64  `json:"summarised_tokens,omitempty"`
	SizedCompactions uint64 `json:"sized_compactions,omitempty"`
}

// SessionSize is the conversation's size as its agent's transcript records it
// (Claude Code and Codex). Totals count the main conversation's own model
// requests; sub-agent requests are not included.
type SessionSize struct {
	// Requests is the number of model requests seen since ObservedSince.
	Requests int64 `json:"requests"`
	// ContextTokens is the prompt size of the latest request: input plus cache
	// reads and writes, output excluded. It is absent until a request is seen
	// and after a compaction until the next one.
	ContextTokens int64 `json:"context_tokens,omitempty"`
	// ContextWindow is the model's window as the agent reports it. Claude Code
	// does not report one.
	ContextWindow int64      `json:"context_window,omitempty"`
	Totals        TokenUsage `json:"totals"`
	// ObservedAt is the time of the latest request.
	ObservedAt time.Time `json:"observed_at"`
}

// TokenUsage counts tokens by kind. InputTokens excludes cached tokens.
type TokenUsage struct {
	InputTokens      int64 `json:"input_tokens"`
	OutputTokens     int64 `json:"output_tokens"`
	CacheReadTokens  int64 `json:"cache_read_tokens"`
	CacheWriteTokens int64 `json:"cache_write_tokens"`
}

// TranscriptCursor remembers how far a transcript file has been read, so an
// update parses only the new lines. It stays in state.json.
type TranscriptCursor struct {
	Path     string `json:"path"`
	Offset   int64  `json:"offset"`
	Skipping bool   `json:"skipping,omitempty"`
	// LastKey and LastRequest let a repeated entry of one Claude request
	// replace that request's usage instead of adding it again.
	LastKey     string     `json:"last_key,omitempty"`
	LastRequest TokenUsage `json:"last_request,omitzero"`
	// LastTotal is the latest cumulative Codex token count, to count requests.
	LastTotal int64 `json:"last_total,omitempty"`
}

// ContextUsage is the harness's latest estimate of the occupied context window.
type ContextUsage struct {
	Tokens     int64     `json:"tokens"`
	Window     int64     `json:"context_window"`
	ObservedAt time.Time `json:"observed_at"`
}

// ConversationState binds health measurements to the native conversation.
// The harness and native ID are used for attribution and stay in state.json.
type ConversationState struct {
	Agent    string `json:"agent"`
	ID       string `json:"id"`
	LaunchID string `json:"launch_id,omitempty"`
	ConversationHealth
	Transcript TranscriptCursor `json:"transcript,omitzero"`
}

// SessionHealthFromState reads a session's health from its state, with the
// score and cache_cold computed as of scoring.Now.
func SessionHealthFromState(agent, createdAt string, ss *SessionState, scoring HealthScoring) SessionHealth {
	if agent == "" {
		return SessionHealth{}
	}
	health := SessionHealth{CreatedAt: createdAt}
	if ss != nil && ss.Health.Agent == agent && ss.Health.ID != "" {
		health.Conversation = ss.Health.ConversationHealth
		health.applyScore(scoring)
	}
	return health
}
