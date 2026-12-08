//go:build linux || darwin

package serve

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"time"

	"github.com/alexivison/questmaster/internal/sessionactivity"
	"github.com/alexivison/questmaster/internal/state"
)

// errSessionNotFound is a request that names a session with no manifest; its error
// code is session_not_found.
var errSessionNotFound = errors.New("session not found")

type lastMessagePayload struct {
	SessionID string `json:"session_id"`
}

// LastMessageResult is the reply to last_message: the agent's latest assistant text in
// full (line breaks kept, redacted, at most state.LastMessageRunes runes, an ellipsis
// where cut), and when it was written. A session that has said nothing yet gets
// no text and no at; the tracker row carries only a preview of the same text.
type LastMessageResult struct {
	SessionID string     `json:"session_id"`
	Text      string     `json:"text,omitempty"`
	At        *time.Time `json:"at,omitempty"`
}

func (s *Server) lastMessage(req Request) (any, error) {
	if len(bytes.TrimSpace(req.Data)) == 0 {
		return nil, fmt.Errorf("last_message data is required")
	}
	var payload lastMessagePayload
	if err := json.Unmarshal(req.Data, &payload); err != nil {
		return nil, fmt.Errorf("decode last_message data: %w", err)
	}
	id, err := requiredValue("session_id", payload.SessionID)
	if err != nil {
		return nil, err
	}
	store := s.mutationStore()
	if _, err := store.Read(id); err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return nil, fmt.Errorf("%w: %s", errSessionNotFound, id)
		}
		return nil, err
	}
	ss, err := state.LoadSessionStateAt(store.Root(), id)
	if err != nil {
		return nil, err
	}
	result := LastMessageResult{SessionID: id}
	if ss != nil {
		last := sessionactivity.FromState(ss, "")
		result.Text = last.LastMessage
		result.At = timePtr(last.LastMessageAt)
	}
	return result, nil
}
