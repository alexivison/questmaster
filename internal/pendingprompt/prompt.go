//go:build linux || darwin

// Package pendingprompt holds the blocking prompts a master's agent is waiting
// on, so the app can show one and answer it while the terminal dialog keeps
// working. The wire shape, the store and the waiter are harness-neutral; each
// harness has an adapter that reads its prompt and writes its answer.
//
// It is a guardrail against stale and mistaken answers, not a security
// boundary: every process of the same user can read and write these files.
package pendingprompt

import (
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"
)

// KindQuestion is a prompt asking the user to choose or write answers.
const KindQuestion = "question"

const (
	// MaxContentBytes bounds the harness input a prompt is built from. A larger
	// prompt is published without content and cannot be answered from the app:
	// content is never cut.
	MaxContentBytes = 64 << 10
	// MaxTextBytes bounds each text the user writes into an answer.
	MaxTextBytes = 32 << 10
)

// Prompt is one open prompt as the app shows it.
type Prompt struct {
	ID         string    `json:"id"`
	Kind       string    `json:"kind"`
	AskedAt    time.Time `json:"asked_at"`
	Answerable bool      `json:"answerable"`
	// Reason says why the prompt can only be answered in the terminal.
	Reason    string     `json:"reason,omitempty"`
	Questions []Question `json:"questions,omitempty"`
}

// Question is one question of a question prompt.
type Question struct {
	Header      string `json:"header,omitempty"`
	Text        string `json:"text"`
	Description string `json:"description,omitempty"`
	Multi       bool   `json:"multi"`
	// FreeText allows an answer in the user's own words.
	FreeText bool     `json:"free_text"`
	Options  []Option `json:"options"`
}

// Option is one choice of a question.
type Option struct {
	Label       string `json:"label"`
	Description string `json:"description,omitempty"`
}

// Answer is the user's answer to a prompt.
type Answer struct {
	// Answers holds one entry per question, in the prompt's order.
	Answers []QuestionAnswer `json:"answers,omitempty"`
}

// QuestionAnswer is the answer to one question: picked labels, the user's own
// words, or both where the question takes several.
type QuestionAnswer struct {
	Selected []string `json:"selected,omitempty"`
	Text     string   `json:"text,omitempty"`
}

// ErrInvalidAnswer is wrapped by every answer that does not fit its prompt.
var ErrInvalidAnswer = errors.New("invalid answer")

func invalid(format string, args ...any) error {
	return fmt.Errorf("%w: "+format, append([]any{ErrInvalidAnswer}, args...)...)
}

// Check validates a against the prompt and returns it with each question's
// picked labels in the prompt's option order.
func (p Prompt) Check(a Answer) (Answer, error) {
	if len(a.Answers) != len(p.Questions) {
		return Answer{}, invalid("%d answers for %d questions", len(a.Answers), len(p.Questions))
	}
	checked := Answer{Answers: make([]QuestionAnswer, len(a.Answers))}
	for i, q := range p.Questions {
		answer, err := q.check(a.Answers[i])
		if err != nil {
			return Answer{}, fmt.Errorf("question %d: %w", i+1, err)
		}
		checked.Answers[i] = answer
	}
	return checked, nil
}

func (q Question) check(a QuestionAnswer) (QuestionAnswer, error) {
	out := QuestionAnswer{Text: a.Text}
	if strings.TrimSpace(a.Text) == "" {
		out.Text = ""
	}
	if out.Text != "" && !q.FreeText {
		return QuestionAnswer{}, invalid("free text is not accepted")
	}
	if len(out.Text) > MaxTextBytes {
		return QuestionAnswer{}, invalid("text is over %d bytes", MaxTextBytes)
	}
	if strings.ContainsRune(out.Text, 0) {
		return QuestionAnswer{}, invalid("text holds a NUL byte")
	}
	picked := 0
	for _, option := range q.Options {
		if slices.Contains(a.Selected, option.Label) {
			out.Selected = append(out.Selected, option.Label)
			picked++
		}
	}
	if picked != len(a.Selected) {
		return QuestionAnswer{}, invalid("selected labels must be distinct options of the question")
	}
	switch {
	case picked == 0 && out.Text == "":
		return QuestionAnswer{}, invalid("no answer")
	case !q.Multi && (picked > 1 || (picked == 1 && out.Text != "")):
		return QuestionAnswer{}, invalid("the question takes one answer")
	}
	return out, nil
}
