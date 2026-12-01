package state

import "time"

// SessionHealth is the telemetry exposed for a managed session. Timestamps let
// clients calculate age without the backend emitting clock-only changes.
type SessionHealth struct {
	CreatedAt    string             `json:"created_at,omitempty"`
	Conversation ConversationHealth `json:"conversation,omitzero"`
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
}

func SessionHealthFromState(agent, createdAt string, ss *SessionState) SessionHealth {
	if agent == "" {
		return SessionHealth{}
	}
	health := SessionHealth{CreatedAt: createdAt}
	if ss != nil && ss.Health.Agent == agent && ss.Health.ID != "" {
		health.Conversation = ss.Health.ConversationHealth
	}
	return health
}
