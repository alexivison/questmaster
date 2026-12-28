//go:build linux || darwin

package serve

import (
	"context"
	"errors"
	"fmt"
	"io/fs"

	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/pendingprompt"
)

// PromptAnswerResult is the reply to prompt.answer. Delivery is "accepted" when
// the harness's waiting hook took the answer and handed it to the harness, or ""
// with a Reason when nothing was delivered. It never says the agent received it.
type PromptAnswerResult struct {
	SessionID string `json:"session_id"`
	PromptID  string `json:"prompt_id"`
	Delivery  string `json:"delivery"`
	Reason    string `json:"reason,omitempty"`
}

// mutatePromptAnswer answers the prompt payload.PromptID of the session
// payload.SessionID. A refusal (the prompt is gone or already answered) is a
// reply, not an error. There is no CLI command for it: the answer is the user's,
// given in the app. That is a guardrail, not a security boundary, since every
// process of the same user can reach the socket.
func (s *Server) mutatePromptAnswer(ctx context.Context, payload mutationPayload) (any, error) {
	id, err := requiredValue("session_id", payload.SessionID)
	if err != nil {
		return nil, err
	}
	promptID, err := requiredValue("prompt_id", payload.PromptID)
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
	reason, err := pendingprompt.Send(ctx, store.Root(), id, promptID, pendingprompt.Answer{Answers: payload.Answers, Decision: payload.Decision, Message: payload.Message})
	if err != nil {
		return nil, err
	}
	result := PromptAnswerResult{SessionID: id, PromptID: promptID, Reason: reason}
	if reason == "" {
		result.Delivery = string(message.DeliveryAccepted)
	}
	return result, nil
}

// pendingPrompt is what the row of an active master shows: the oldest prompt it
// is blocked on.
func (s *Snapshotter) pendingPrompt(sessionID, status, sessionType string) *pendingprompt.Prompt {
	if status != "active" || sessionType != "master" {
		return nil
	}
	open := pendingprompt.Open(s.StateRoot(), sessionID)
	if len(open) == 0 {
		return nil
	}
	return &open[0]
}

// samePrompt compares two rows' prompts: a prompt never changes under one ID.
func samePrompt(a, b *pendingprompt.Prompt) bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.ID == b.ID
}
