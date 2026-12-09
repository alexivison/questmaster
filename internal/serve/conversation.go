//go:build linux || darwin

package serve

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

type conversationPayload struct {
	SessionID string `json:"session_id"`
	Limit     int    `json:"limit,omitempty"`
}

// ConversationEntryRow is one entry of a session's conversation: the user's own words
// (role "user") or the agent's final reply of a turn (role "agent"), redacted, line breaks
// kept, at most state.ConversationEntryRunes runes.
//
// A user row says what the agent did with the message: Queued, the agent was in the middle of
// a turn when it arrived, so it waited; TakenAt, when the agent pulled it into a turn, as the
// harness showed it (a message that started a turn on an idle agent is taken at its At). A
// row with neither is a message whose take no harness showed: sent, not known taken. Both are
// omitted on an agent row. A message the user pulled back from the queue is not served.
type ConversationEntryRow struct {
	Role    string     `json:"role"`
	Text    string     `json:"text"`
	At      time.Time  `json:"at"`
	Queued  bool       `json:"queued,omitempty"`
	TakenAt *time.Time `json:"taken_at,omitempty"`
}

// ConversationResult is the reply to conversation: the newest entries, oldest first. There
// are at most limit of them (state.ConversationDefaultEntries without one, at most
// state.ConversationMaxEntries) and their text is at most state.ConversationMaxRunes runes in
// all; older entries drop first and the newest is always whole. Truncated says entries were
// left out. A session with no conversation yet gets no entries. The tracker row's
// conversation_at moves forward with every entry, so a client reads again when it changes.
type ConversationResult struct {
	SessionID string                 `json:"session_id"`
	Entries   []ConversationEntryRow `json:"entries"`
	Truncated bool                   `json:"truncated,omitempty"`
}

func (s *Server) conversation(req Request) (any, error) {
	if len(bytes.TrimSpace(req.Data)) == 0 {
		return nil, fmt.Errorf("conversation data is required")
	}
	var payload conversationPayload
	if err := json.Unmarshal(req.Data, &payload); err != nil {
		return nil, fmt.Errorf("decode conversation data: %w", err)
	}
	id, err := requiredValue("session_id", payload.SessionID)
	if err != nil {
		return nil, err
	}
	if payload.Limit < 0 {
		return nil, fmt.Errorf("limit must not be negative")
	}
	store := s.mutationStore()
	if _, err := store.Read(id); err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return nil, fmt.Errorf("%w: %s", errSessionNotFound, id)
		}
		return nil, err
	}
	entries, truncated, err := state.ReadConversationAt(store.Root(), id, payload.Limit)
	if err != nil {
		return nil, err
	}
	result := ConversationResult{SessionID: id, Entries: make([]ConversationEntryRow, 0, len(entries)), Truncated: truncated}
	for _, e := range entries {
		row := ConversationEntryRow{Role: e.Role, Text: e.Text, At: e.At.UTC(), Queued: e.Queued}
		if !e.TakenAt.IsZero() {
			taken := e.TakenAt.UTC()
			row.TakenAt = &taken
		}
		result.Entries = append(result.Entries, row)
	}
	return result, nil
}
