//go:build linux || darwin

package acp

import "encoding/json"

// The categories of the session settings the client reads.
const (
	CategoryModel        = "model"
	CategoryThoughtLevel = "thought_level"
)

// maxChoices bounds the values read from one setting.
const maxChoices = 4096

// SessionSetup is what session/new and session/resume answer with. A resume
// carries no session ID.
type SessionSetup struct {
	SessionID     string         `json:"sessionId"`
	ConfigOptions []ConfigOption `json:"configOptions"`
}

// ConfigOption is one session setting the agent offers.
type ConfigOption struct {
	ID       string `json:"id"`
	Category string `json:"category"`
	// CurrentValue is a string for a selection and a boolean for a switch.
	CurrentValue json.RawMessage `json:"currentValue"`
	Options      []Choice        `json:"options"`
}

// Choice is one value of a selection, or a named group of them.
type Choice struct {
	Value   string   `json:"value"`
	Name    string   `json:"name"`
	Options []Choice `json:"options"`
}

// Current is the selected value, "" for anything but a selection.
func (o ConfigOption) Current() string {
	var value string
	_ = json.Unmarshal(o.CurrentValue, &value)
	return value
}

// Choices lists the values of a selection, with groups flattened.
func (o ConfigOption) Choices() []Choice {
	var out []Choice
	var walk func([]Choice, int)
	walk = func(choices []Choice, depth int) {
		for _, c := range choices {
			if len(out) >= maxChoices {
				return
			}
			if c.Value != "" {
				out = append(out, Choice{Value: c.Value, Name: c.Name})
			}
			if depth == 0 {
				walk(c.Options, depth+1)
			}
		}
	}
	walk(o.Options, 0)
	return out
}

// Setting is the first option of category.
func Setting(options []ConfigOption, category string) (ConfigOption, bool) {
	for _, o := range options {
		if o.Category == category {
			return o, true
		}
	}
	return ConfigOption{}, false
}
