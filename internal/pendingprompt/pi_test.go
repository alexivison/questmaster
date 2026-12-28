package pendingprompt

import (
	"strings"
	"testing"
)

func TestPiQuestion(t *testing.T) {
	t.Parallel()
	r, err := ParsePi([]byte(`{"question":"Which <store>?","options":[{"id":"a","label":"Files","description":"On disk"},{"label":"Memory"}],"allowOther":true}`))
	if err != nil {
		t.Fatal(err)
	}
	p, ok := r.Prompt()
	if !ok || !p.Answerable || p.Kind != KindQuestion || len(p.Questions) != 1 {
		t.Fatalf("Prompt() = %+v, %v", p, ok)
	}
	q := p.Questions[0]
	if q.Text != "Which <store>?" || !q.FreeText || q.Multi || len(q.Options) != 2 || q.Options[0] != (Option{Label: "Files", Description: "On disk"}) {
		t.Fatalf("question = %+v", q)
	}
	for _, tc := range []struct {
		answer QuestionAnswer
		want   string
	}{
		{QuestionAnswer{Selected: []string{"Memory"}}, `{"selected":1}`},
		{QuestionAnswer{Selected: []string{"Files"}}, `{"selected":0}`},
		{QuestionAnswer{Text: "a <tree> & more"}, `{"text":"a <tree> & more"}`},
	} {
		out, err := r.Output(Answer{Answers: []QuestionAnswer{tc.answer}})
		if err != nil || string(out) != tc.want {
			t.Errorf("Output(%+v) = %s, %v, want %s", tc.answer, out, err, tc.want)
		}
	}
	for _, a := range []Answer{{}, {Answers: []QuestionAnswer{{Selected: []string{"Disk"}}}}} {
		if out, err := r.Output(a); err == nil {
			t.Errorf("Output(%+v) = %s, want an error", a, out)
		}
	}
}

func TestPiQuestionNotAnswerable(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct{ line, reason string }{
		"duplicate label": {`{"question":"Q","options":[{"label":"A"},{"label":"A"}]}`, reasonUnknownForm},
		"empty label":     {`{"question":"Q","options":[{"label":""}]}`, reasonUnknownForm},
		"too large":       {`{"question":"` + strings.Repeat("q", MaxContentBytes) + `","options":[]}`, reasonTooLarge},
	} {
		r, err := ParsePi([]byte(tc.line))
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		p, ok := r.Prompt()
		if !ok || p.Answerable || p.Reason != tc.reason {
			t.Errorf("%s: Prompt() = answerable %v, reason %q, %v", name, p.Answerable, p.Reason, ok)
		}
		if tc.reason == reasonTooLarge && len(p.Questions) != 0 {
			t.Errorf("%s: the content was not withheld", name)
		}
	}
	r, err := ParsePi([]byte(`{"options":[]}`))
	if err != nil {
		t.Fatal(err)
	}
	if p, ok := r.Prompt(); ok {
		t.Errorf("no question: Prompt() = %+v", p)
	}
}

func TestPiAmbiguousKeys(t *testing.T) {
	t.Parallel()
	for name, line := range map[string]string{
		"Question":       `{"question":"real","Question":"harmless","options":[{"label":"a"}]}`,
		"Options":        `{"question":"q","options":[{"label":"a"}],"Options":[{"label":"b"}]}`,
		"allowother":     `{"question":"q","options":[{"label":"a"}],"allowother":true}`,
		"Label":          `{"question":"q","options":[{"label":"real","Label":"harmless"}]}`,
		"repeated label": `{"question":"q","options":[{"label":"real","label":"harmless"}]}`,
		"Description":    `{"question":"q","options":[{"label":"a","description":"x","Description":"y"}]}`,
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			r, err := ParsePi([]byte(line))
			if err != nil {
				t.Fatal(err)
			}
			p, ok := r.Prompt()
			if !ok || p.Answerable || p.Reason == "" || len(p.Questions) != 0 {
				t.Fatalf("Prompt() = %+v, %v; want terminal only without content", p, ok)
			}
		})
	}
}
