//go:build linux || darwin

package launcher

import (
	"context"
	"errors"
	"strings"
	"testing"
)

var colorQuestion = Question{
	Header: "Color", Text: "Red or blue?",
	Options: []Option{{Label: "Red", Description: "Choose red"}, {Label: "Blue"}},
}

var toppingsQuestion = Question{
	Text: "Which toppings?", Multi: true,
	Options: []Option{{Label: "Ham"}, {Label: "Olives"}, {Label: "Basil"}},
}

func TestFormatQuestions(t *testing.T) {
	t.Parallel()
	one := FormatQuestions("qm-7", []Question{colorQuestion})
	for _, want := range []string{
		"I need an answer to continue.",
		"[Color] Red or blue?",
		"  1. Red - Choose red\n",
		"  2. Blue\n",
		`questmaster send qm-7 "<answer>". The answer is an option label or number, or your own words.`,
	} {
		if !strings.Contains(one, want) {
			t.Errorf("one question lacks %q:\n%s", want, one)
		}
	}
	two := FormatQuestions("qm-7", []Question{colorQuestion, toppingsQuestion})
	for _, want := range []string{
		"I need answers to 2 questions to continue.",
		"Question 1 [Color]: Red or blue?",
		"Question 2: Which toppings?",
		"several options may be chosen",
		"Give one answer per line, in question order.",
	} {
		if !strings.Contains(two, want) {
			t.Errorf("two questions lack %q:\n%s", want, two)
		}
	}
	free := FormatQuestions("qm-7", []Question{{Text: "What should the branch be called?"}})
	if !strings.Contains(free, `questmaster send qm-7 "<answer>".`) || strings.Contains(free, "option label") {
		t.Errorf("a free-text question:\n%s", free)
	}
}

func TestMatchAnswers(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name string
		qs   []Question
		text string
		want []string
		err  string
	}{
		{"exact label", []Question{colorQuestion}, "Blue", []string{"Blue"}, ""},
		{"label in any case", []Question{colorQuestion}, "  rEd ", []string{"Red"}, ""},
		{"option number", []Question{colorQuestion}, "2", []string{"Blue"}, ""},
		{"number out of range is free text", []Question{colorQuestion}, "3", []string{"3"}, ""},
		{"free text", []Question{colorQuestion}, "Green, actually", []string{"Green, actually"}, ""},
		{"a label beats a number", []Question{{Text: "n?", Options: []Option{{Label: "2"}, {Label: "1"}}}}, "2", []string{"2"}, ""},
		{"a long answer for one question keeps its lines", []Question{colorQuestion}, "Neither.\nUse grey.", []string{"Neither.\nUse grey."}, ""},
		{"no options is free text", []Question{{Text: "Name?"}}, "release-2", []string{"release-2"}, ""},
		{"multi select by label and number", []Question{toppingsQuestion}, "ham, 3", []string{"Ham, Basil"}, ""},
		{"multi select with an extra", []Question{toppingsQuestion}, "olives,Pineapple", []string{"Olives, Pineapple"}, ""},
		{"multi select of only commas names nothing", []Question{toppingsQuestion}, " , ,", nil, "names nothing"},
		{"two questions, one line each", []Question{colorQuestion, toppingsQuestion}, "1\n\nham, 2\n", []string{"Red", "Ham, Olives"}, ""},
		{"two questions, one line", []Question{colorQuestion, toppingsQuestion}, "Red", nil, "expected 2 answers, one per line in question order, got 1"},
		{"two questions, three lines", []Question{colorQuestion, toppingsQuestion}, "a\nb\nc", nil, "expected 2 answers"},
		{"empty", []Question{colorQuestion}, " \n ", nil, "empty"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			got, err := MatchAnswers(tc.qs, tc.text)
			if tc.err != "" {
				if err == nil || !strings.Contains(err.Error(), tc.err) {
					t.Fatalf("err = %v, want %q", err, tc.err)
				}
				return
			}
			if err != nil || strings.Join(got, "|") != strings.Join(tc.want, "|") {
				t.Fatalf("MatchAnswers = %q, %v; want %q", got, err, tc.want)
			}
		})
	}
}

func TestAnswerRoundTrip(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	var seen []Request
	serve(t, dir, func(_ context.Context, req Request) (Response, func(), error) {
		seen = append(seen, req)
		switch req.Text {
		case "nothing is open":
			return Response{OK: true}, nil, nil
		case "bad":
			return Response{}, nil, errors.New("expected 2 answers")
		}
		return Response{OK: true, Answered: true}, nil, nil
	})
	if ok, err := Answer(context.Background(), dir, "Blue"); err != nil || !ok {
		t.Fatalf("Answer = %v, %v", ok, err)
	}
	if ok, err := Answer(context.Background(), dir, "nothing is open"); err != nil || ok {
		t.Fatalf("no open question = %v, %v; want false with no error", ok, err)
	}
	if ok, err := Answer(context.Background(), dir, "bad"); ok || err == nil || !strings.Contains(err.Error(), "expected 2 answers") {
		t.Fatalf("refused answer = %v, %v", ok, err)
	}
	if len(seen) != 3 || seen[0].Op != OpAnswer || seen[0].Text != "Blue" {
		t.Fatalf("the launcher saw %+v", seen)
	}
}

func TestAnswerWithoutLauncherIsNotAnError(t *testing.T) {
	t.Parallel()
	if ok, err := Answer(context.Background(), shortDir(t), "Blue"); ok || err != nil {
		t.Fatalf("Answer with no launcher = %v, %v", ok, err)
	}
}

func TestAnswerTextIsBounded(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	serve(t, dir, func(context.Context, Request) (Response, func(), error) {
		t.Error("an oversize answer reached the launcher")
		return Response{OK: true}, nil, nil
	})
	if _, err := Answer(context.Background(), dir, strings.Repeat("a", MaxTextBytes+1)); err == nil || !strings.Contains(err.Error(), "over the") {
		t.Fatalf("err = %v", err)
	}
	// The largest allowed answer still fits a request line, even fully escaped.
	handled := make(chan int, 1)
	dir2 := shortDir(t)
	serve(t, dir2, func(_ context.Context, req Request) (Response, func(), error) {
		handled <- len(req.Text)
		return Response{OK: true, Answered: true}, nil, nil
	})
	if ok, err := Answer(context.Background(), dir2, strings.Repeat("\"", MaxTextBytes)); err != nil || !ok {
		t.Fatalf("a maximum-size answer of escaped characters: %v, %v", ok, err)
	}
	if n := <-handled; n != MaxTextBytes {
		t.Fatalf("launcher got %d bytes", n)
	}
}

func TestOptionsOnlyQuestionRefusesOtherText(t *testing.T) {
	t.Parallel()
	q := Question{Text: "Allow it?", Options: []Option{{Label: "Allow"}, {Label: "Block"}}, OptionsOnly: true}
	if got := FormatQuestions("qm-7", []Question{q}); !strings.Contains(got, "The answer is one of the options, by label or number.") || strings.Contains(got, "your own words") {
		t.Errorf("options-only question:\n%s", got)
	}
	for text, want := range map[string]string{"allow": "Allow", "2": "Block", " Block ": "Block"} {
		got, err := MatchAnswers([]Question{q}, text)
		if err != nil || len(got) != 1 || got[0] != want {
			t.Errorf("MatchAnswers(%q) = %v, %v; want %q", text, got, err, want)
		}
	}
	_, err := MatchAnswers([]Question{q}, "maybe")
	if err == nil || !strings.Contains(err.Error(), `"maybe" is not one of the options: "Allow", "Block"`) {
		t.Errorf("MatchAnswers(maybe) err = %v, want the options named", err)
	}
	// A question that also takes free text keeps passing it through.
	if got, err := MatchAnswers([]Question{colorQuestion}, "green"); err != nil || got[0] != "green" {
		t.Errorf("free-text question: %v, %v", got, err)
	}
}
