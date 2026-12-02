//go:build linux || darwin

package launcher

import (
	"fmt"
	"strconv"
	"strings"
)

// Question is one prompt a headless harness is waiting on: a Claude
// AskUserQuestion entry today, a Pi extension's confirm or select prompt later.
// A person answers from the master with a plain message; this file turns the
// question into the report that asks for it and the message back into answers.
type Question struct {
	// Header is a short label, empty when the harness gives none.
	Header string
	Text   string
	// Options are the offered choices; the question may still take free text.
	Options []Option
	// Multi allows several options, answered as a comma-separated list.
	Multi bool
	// OptionsOnly means the harness takes nothing but an option, so an answer
	// that matches none is refused and the question stays open.
	OptionsOnly bool
}

// Option is one offered choice.
type Option struct {
	Label       string
	Description string
}

// FormatQuestions renders questions for a report to the master. workerID is the
// session to send the answer to.
func FormatQuestions(workerID string, qs []Question) string {
	var b strings.Builder
	if len(qs) == 1 {
		b.WriteString("I need an answer to continue.\n")
	} else {
		fmt.Fprintf(&b, "I need answers to %d questions to continue.\n", len(qs))
	}
	for i, q := range qs {
		b.WriteByte('\n')
		if len(qs) > 1 {
			fmt.Fprintf(&b, "Question %d", i+1)
			if q.Header != "" {
				fmt.Fprintf(&b, " [%s]", q.Header)
			}
			b.WriteString(": ")
		} else if q.Header != "" {
			fmt.Fprintf(&b, "[%s] ", q.Header)
		}
		b.WriteString(q.Text)
		b.WriteByte('\n')
		for j, o := range q.Options {
			fmt.Fprintf(&b, "  %d. %s", j+1, o.Label)
			if o.Description != "" {
				fmt.Fprintf(&b, " - %s", o.Description)
			}
			b.WriteByte('\n')
		}
		if q.Multi {
			b.WriteString("  (several options may be chosen; separate them with commas)\n")
		}
	}
	b.WriteString("\nAnswer with: questmaster send ")
	b.WriteString(workerID)
	b.WriteString(` "<answer>"`)
	switch {
	case len(qs) > 1:
		b.WriteString(". Give one answer per line, in question order.")
	case onlyOptions(qs):
		b.WriteString(". The answer is one of the options, by label or number.")
	case hasOptions(qs):
		b.WriteString(". The answer is an option label or number, or your own words.")
	default:
		b.WriteString(".")
	}
	b.WriteByte('\n')
	return b.String()
}

// onlyOptions reports that every question takes an option and nothing else.
func onlyOptions(qs []Question) bool {
	for _, q := range qs {
		if !q.OptionsOnly || len(q.Options) == 0 {
			return false
		}
	}
	return len(qs) > 0
}

func hasOptions(qs []Question) bool {
	for _, q := range qs {
		if len(q.Options) > 0 {
			return true
		}
	}
	return false
}

// MatchAnswers maps a message to one answer per question. With one question the
// whole message is the answer; with several, each non-empty line answers the
// next question, and any other line count is an error that names what was
// expected. An answer matching an option label (any case) or an option number
// becomes that label; anything else passes through as the person's own words. A
// multi-select answer is matched per comma-separated part and joined with ", ".
func MatchAnswers(qs []Question, text string) ([]string, error) {
	text = strings.TrimSpace(text)
	if text == "" {
		return nil, fmt.Errorf("the answer is empty")
	}
	parts := []string{text}
	if len(qs) > 1 {
		parts = parts[:0]
		for _, line := range strings.Split(text, "\n") {
			if line = strings.TrimSpace(line); line != "" {
				parts = append(parts, line)
			}
		}
		if len(parts) != len(qs) {
			return nil, fmt.Errorf("expected %d answers, one per line in question order, got %d", len(qs), len(parts))
		}
	}
	answers := make([]string, len(qs))
	for i, q := range qs {
		answer, err := matchAnswer(q, parts[i])
		if err != nil {
			return nil, err
		}
		answers[i] = answer
	}
	return answers, nil
}

func matchAnswer(q Question, text string) (string, error) {
	if !q.Multi {
		return matchChoice(q, strings.TrimSpace(text))
	}
	var picked []string
	for _, part := range strings.Split(text, ",") {
		if part = strings.TrimSpace(part); part != "" {
			choice, err := matchChoice(q, part)
			if err != nil {
				return "", err
			}
			picked = append(picked, choice)
		}
	}
	if len(picked) == 0 {
		return "", fmt.Errorf("the answer names nothing: %q", text)
	}
	return strings.Join(picked, ", "), nil
}

// matchChoice is matchOption, except that a question that takes only options
// refuses text matching none and names what it does take.
func matchChoice(q Question, text string) (string, error) {
	choice := matchOption(q.Options, text)
	if !q.OptionsOnly {
		return choice, nil
	}
	for _, o := range q.Options {
		if o.Label == choice {
			return choice, nil
		}
	}
	labels := make([]string, len(q.Options))
	for i, o := range q.Options {
		labels[i] = fmt.Sprintf("%q", o.Label)
	}
	return "", fmt.Errorf("%q is not one of the options: %s", text, strings.Join(labels, ", "))
}

// matchOption returns the label text names, by label or by 1-based number, or
// text itself. A label wins over a number, so an option labelled "2" is kept.
func matchOption(options []Option, text string) string {
	for _, o := range options {
		if strings.EqualFold(o.Label, text) {
			return o.Label
		}
	}
	if n, err := strconv.Atoi(text); err == nil && n >= 1 && n <= len(options) {
		return options[n-1].Label
	}
	return text
}
