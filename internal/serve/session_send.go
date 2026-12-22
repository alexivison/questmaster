//go:build linux || darwin

package serve

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"strings"
	"unicode/utf8"

	"github.com/alexivison/questmaster/internal/message"
)

// sessionSendMaxRunes bounds a message the user sends from the app.
const sessionSendMaxRunes = 32000

// SessionSender sends the user's own words to a session's agent. *message.Service
// is the production one; tests inject their own.
type SessionSender interface {
	SendUser(ctx context.Context, id, text string) (message.Sent, error)
}

// SessionSendResult is the reply to session.send. Delivery is what happened:
// "accepted" (the agent's native socket took the message), "submitted" (it was typed
// into the pane through tmux), or "" (nothing was sent, and Reason says why, as the
// screen check read it: nothing was typed, or the text is typed but Enter did not send
// it). A "submitted" reply has a Reason when the screen did not show that the text left
// the input box. It never says the agent received the message.
type SessionSendResult struct {
	SessionID string `json:"session_id"`
	Delivery  string `json:"delivery"`
	Reason    string `json:"reason,omitempty"`
}

// mutateSessionSend sends payload.Text to the managed agent session payload.SessionID,
// master or worker, as the user's own message. A held send is a reply, not an error.
func (s *Server) mutateSessionSend(ctx context.Context, payload mutationPayload) (any, error) {
	id, err := requiredValue("session_id", payload.SessionID)
	if err != nil {
		return nil, err
	}
	if strings.TrimSpace(payload.Text) == "" {
		return nil, fmt.Errorf("text is required")
	}
	if utf8.RuneCountInString(payload.Text) > sessionSendMaxRunes {
		return nil, fmt.Errorf("text is longer than %d characters", sessionSendMaxRunes)
	}
	store := s.mutationStore()
	if _, err := store.Read(id); err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return nil, fmt.Errorf("%w: %s", errSessionNotFound, id)
		}
		return nil, err
	}
	sender := s.SessionSender
	if sender == nil {
		router, err := s.mutationRouter(store)
		if err != nil {
			return nil, err
		}
		sender = message.NewServiceWithRouter(store, router)
	}
	sent, err := sender.SendUser(ctx, id, payload.Text)
	if err != nil {
		return nil, err
	}
	return SessionSendResult{SessionID: id, Delivery: string(sent.Delivery), Reason: sent.Reason}, nil
}
