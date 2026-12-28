//go:build linux || darwin

package pendingprompt

import (
	"errors"
	"reflect"
	"strings"
	"testing"
)

func TestCheckAnswer(t *testing.T) {
	t.Parallel()
	options := []Option{{Label: "Red"}, {Label: "Green"}, {Label: "Blue"}}
	one := Question{Text: "Which?", FreeText: true, Options: options}
	many := Question{Text: "Which ones?", Multi: true, FreeText: true, Options: options}
	closed := Question{Text: "Which?", Options: options}

	tests := []struct {
		name     string
		question Question
		answer   QuestionAnswer
		want     QuestionAnswer
		invalid  bool
	}{
		{name: "single pick", question: one, answer: QuestionAnswer{Selected: []string{"Red"}}, want: QuestionAnswer{Selected: []string{"Red"}}},
		{name: "single free text", question: one, answer: QuestionAnswer{Text: "teal"}, want: QuestionAnswer{Text: "teal"}},
		{name: "multi in option order", question: many, answer: QuestionAnswer{Selected: []string{"Blue", "Red"}}, want: QuestionAnswer{Selected: []string{"Red", "Blue"}}},
		{name: "multi picks and text", question: many, answer: QuestionAnswer{Selected: []string{"Red"}, Text: "teal"}, want: QuestionAnswer{Selected: []string{"Red"}, Text: "teal"}},
		{name: "blank text is none", question: one, answer: QuestionAnswer{Selected: []string{"Red"}, Text: " \n"}, want: QuestionAnswer{Selected: []string{"Red"}}},
		{name: "nothing", question: many, answer: QuestionAnswer{}, invalid: true},
		{name: "unknown label", question: one, answer: QuestionAnswer{Selected: []string{"red"}}, invalid: true},
		{name: "repeated label", question: many, answer: QuestionAnswer{Selected: []string{"Red", "Red"}}, invalid: true},
		{name: "two for one", question: one, answer: QuestionAnswer{Selected: []string{"Red", "Blue"}}, invalid: true},
		{name: "pick and text for one", question: one, answer: QuestionAnswer{Selected: []string{"Red"}, Text: "teal"}, invalid: true},
		{name: "text not taken", question: closed, answer: QuestionAnswer{Text: "teal"}, invalid: true},
		{name: "text too long", question: one, answer: QuestionAnswer{Text: strings.Repeat("a", MaxTextBytes+1)}, invalid: true},
		{name: "text with NUL", question: one, answer: QuestionAnswer{Text: "a\x00b"}, invalid: true},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			p := Prompt{Kind: KindQuestion, Questions: []Question{tc.question}}
			got, err := p.Check(Answer{Answers: []QuestionAnswer{tc.answer}})
			if tc.invalid {
				if !errors.Is(err, ErrInvalidAnswer) {
					t.Fatalf("Check() error = %v, want ErrInvalidAnswer", err)
				}
				return
			}
			if err != nil {
				t.Fatalf("Check() error = %v", err)
			}
			if !reflect.DeepEqual(got.Answers[0], tc.want) {
				t.Fatalf("Check() = %+v, want %+v", got.Answers[0], tc.want)
			}
		})
	}
}

func TestCheckAnswerNeedsEveryQuestion(t *testing.T) {
	t.Parallel()
	q := Question{Text: "Which?", FreeText: true}
	p := Prompt{Kind: KindQuestion, Questions: []Question{q, q}}
	for _, count := range []int{0, 1, 3} {
		answers := make([]QuestionAnswer, count)
		for i := range answers {
			answers[i] = QuestionAnswer{Text: "x"}
		}
		if _, err := p.Check(Answer{Answers: answers}); !errors.Is(err, ErrInvalidAnswer) {
			t.Errorf("Check() with %d answers for 2 questions: error = %v", count, err)
		}
	}
}

func TestCheckDecision(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name    string
		answer  Answer
		want    Answer
		invalid bool
	}{
		{name: "approve", answer: Answer{Decision: DecisionApprove}, want: Answer{Decision: DecisionApprove}},
		{name: "reject", answer: Answer{Decision: DecisionReject}, want: Answer{Decision: DecisionReject}},
		{name: "reject with a reason", answer: Answer{Decision: DecisionReject, Message: "add a test"}, want: Answer{Decision: DecisionReject, Message: "add a test"}},
		{name: "blank reason is none", answer: Answer{Decision: DecisionReject, Message: "  "}, want: Answer{Decision: DecisionReject}},
		{name: "nothing", invalid: true},
		{name: "unknown decision", answer: Answer{Decision: "allow"}, invalid: true},
		{name: "approve with a message", answer: Answer{Decision: DecisionApprove, Message: "but change it"}, invalid: true},
		{name: "answers", answer: Answer{Decision: DecisionApprove, Answers: []QuestionAnswer{{Text: "yes"}}}, invalid: true},
		{name: "reason too long", answer: Answer{Decision: DecisionReject, Message: strings.Repeat("a", MaxTextBytes+1)}, invalid: true},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			got, err := Prompt{Kind: KindPlan, Plan: "1. Do it"}.Check(tc.answer)
			if tc.invalid {
				if !errors.Is(err, ErrInvalidAnswer) {
					t.Fatalf("Check() error = %v, want ErrInvalidAnswer", err)
				}
				return
			}
			if err != nil || !reflect.DeepEqual(got, tc.want) {
				t.Fatalf("Check() = %+v, %v, want %+v", got, err, tc.want)
			}
		})
	}
}

// An answer of one kind never fits a prompt of another.
func TestCheckKinds(t *testing.T) {
	t.Parallel()
	question := Prompt{Kind: KindQuestion, Questions: []Question{{Text: "Which?", FreeText: true}}}
	answers := []QuestionAnswer{{Text: "this"}}
	for name, tc := range map[string]struct {
		prompt Prompt
		answer Answer
	}{
		"decision on a question":  {question, Answer{Decision: DecisionApprove}},
		"decision beside answers": {question, Answer{Answers: answers, Decision: DecisionApprove}},
		"unknown kind":            {Prompt{Kind: "other"}, Answer{}},
	} {
		if _, err := tc.prompt.Check(tc.answer); !errors.Is(err, ErrInvalidAnswer) {
			t.Errorf("%s: error = %v", name, err)
		}
	}
}
