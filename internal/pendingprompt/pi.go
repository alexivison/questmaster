package pendingprompt

import (
	"encoding/json"
	"errors"
	"fmt"
	"slices"
)

// PiRequest is one question of the ask_user tool in Questmaster's Pi extension.
// The extension shows the dialog; it sends the question and reads back which
// option or what text the app gave.
type PiRequest struct {
	line       int
	Question   string
	Options    []Option
	AllowOther bool
	// form is why the question cannot be shown as the extension reads it.
	form error
}

// ParsePi reads the line the extension sends.
func ParsePi(line []byte) (PiRequest, error) {
	r := PiRequest{line: len(line)}
	if !json.Valid(line) {
		return PiRequest{}, fmt.Errorf("parse question: %w", errForm)
	}
	in, err := decodeObject(line)
	if err != nil {
		r.form = err
		return r, nil
	}
	question, questionErr := field[string](in, "question")
	choices, optionsErr := options(in)
	other, otherErr := field[bool](in, "allowOther")
	if r.form = errors.Join(questionErr, optionsErr, otherErr); r.form == nil {
		r.Question, r.Options, r.AllowOther = question, choices, other
	}
	return r, nil
}

// Prompt is what to publish. It reports false for a request with no question.
func (r PiRequest) Prompt() (Prompt, bool) {
	p := Prompt{Kind: KindQuestion}
	switch {
	case r.line > MaxContentBytes || errors.Is(r.form, errTooDeep):
		p.Reason = reasonTooLarge
		return p, true
	case r.form != nil:
		p.Reason = reasonUnknownForm
		return p, true
	case r.Question == "":
		return Prompt{}, false
	}
	q := Question{Text: r.Question, FreeText: r.AllowOther, Options: append([]Option{}, r.Options...)}
	p.Questions = []Question{q}
	// The app answers by label, so two options may not share one.
	labels := map[string]bool{}
	for _, option := range r.Options {
		if option.Label == "" || labels[option.Label] {
			p.Reason = reasonUnknownForm
			return p, true
		}
		labels[option.Label] = true
	}
	p.Answerable = true
	return p, true
}

// Match is empty: the extension ends its own prompt.
func (r PiRequest) Match() Match { return Match{} }

// Output is the line that answers the extension: the picked option's position,
// or the user's own words.
func (r PiRequest) Output(a Answer) ([]byte, error) {
	if len(a.Answers) != 1 {
		return nil, fmt.Errorf("answer ask_user: %d answers for one question", len(a.Answers))
	}
	answer := a.Answers[0]
	if len(answer.Selected) == 0 {
		return marshalPlain(map[string]string{"text": answer.Text})
	}
	index := slices.IndexFunc(r.Options, func(o Option) bool { return o.Label == answer.Selected[0] })
	if index < 0 {
		return nil, fmt.Errorf("answer ask_user: no option %q", answer.Selected[0])
	}
	return marshalPlain(map[string]int{"selected": index})
}
