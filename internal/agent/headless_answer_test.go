//go:build linux || darwin

package agent

import (
	"context"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

func TestSenderTagIsStrippedFromAnAnswer(t *testing.T) {
	t.Parallel()
	for in, want := range map[string]string{
		"[MASTER:qm-1700000001] Blue":          "Blue",
		"[FROM:qm-1700000002] 2":               "2",
		"[FROM:external] Neither, use grey":    "Neither, use grey",
		"[WORKER:qm-3] hello":                  "hello",
		"Blue":                                 "Blue",
		"[a plain bracket] stays":              "[a plain bracket] stays",
		"[MASTER:qm-1] first\n[FROM:x] second": "first\n[FROM:x] second",
	} {
		if got := strings.TrimSpace(senderTag.ReplaceAllString(in, "")); got != want {
			t.Errorf("%q -> %q, want %q", in, got, want)
		}
	}
}

func TestOfferToOpenQuestionSkipsWhatCannotBeAnAnswer(t *testing.T) {
	t.Parallel()
	headless := state.Manifest{SessionID: "qm-offer", Agents: []state.AgentManifest{{Name: "claude", Role: "agent", Mode: state.ModeHeadless}}}
	tui := state.Manifest{SessionID: "qm-offer", Agents: []state.AgentManifest{{Name: "claude", Role: "agent", Mode: state.ModeTUI}}}
	for name, msg := range map[string]InboxMessage{
		"a TUI worker":      {Manifest: tui, Text: "[FROM:external] Blue"},
		"an empty message":  {Manifest: headless, Text: "[FROM:external]   "},
		"a long message":    {Manifest: headless, Text: "[FROM:external] " + strings.Repeat("a", 40<<10)},
		"no launcher there": {Manifest: headless, Text: "[FROM:external] Blue"},
	} {
		handled, err := offerToOpenQuestion(context.Background(), msg)
		if handled || err != nil {
			t.Errorf("%s: handled=%v err=%v, want a plain message", name, handled, err)
		}
	}
}
