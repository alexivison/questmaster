//go:build linux || darwin

package agent

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/alexivison/questmaster/internal/launcher"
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

func TestMayAnswerNamesOnlyTheOwnMasterAndTheUser(t *testing.T) {
	t.Parallel()
	worker := state.Manifest{SessionID: "qm-worker"}
	worker.SetExtra("parent_session", "qm-owner")
	orphan := state.Manifest{SessionID: "qm-orphan"}
	for _, tc := range []struct {
		name string
		m    state.Manifest
		text string
		want bool
	}{
		{"the worker's master", worker, "[MASTER:qm-owner] Blue", true},
		{"the user", worker, "[FROM:external] Blue", true},
		{"another master's tag", worker, "[MASTER:qm-other] Blue", false},
		{"a peer", worker, "[FROM:qm-peer] Blue", false},
		{"a worker", worker, "[WORKER:qm-peer] Blue", false},
		{"an automatic alert with no tag", worker, "[WORKER BLOCKED:qm-x] needs attention", false},
		{"plain text", worker, "Blue", false},
		{"a tag in the middle", worker, "hello [MASTER:qm-owner] Blue", false},
		{"a master tag on a session with no master", orphan, "[MASTER:] Blue", false},
	} {
		if got := mayAnswer(tc.m, tc.text); got != tc.want {
			t.Errorf("%s: mayAnswer(%q) = %v, want %v", tc.name, tc.text, got, tc.want)
		}
	}
}

// Only a harness whose launcher can hold a question is offered the message as an
// answer: Claude's headless worker has no ask-user tool, so its launcher has none
// to take it, and a send must not depend on one answering.
func TestOnlyARuntimeThatHoldsQuestionsOffersTheMessageToItsLauncher(t *testing.T) {
	t.Parallel()
	for name, holds := range map[string]bool{"holds questions": true, "holds none": false} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			// The runtime directory is named after the session.
			parent, err := os.MkdirTemp("/tmp", "qm-hq-")
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { os.RemoveAll(parent) })
			dir := filepath.Join(parent, "qm-offer")
			if err := os.Mkdir(dir, 0o700); err != nil {
				t.Fatal(err)
			}
			server, err := launcher.Listen(dir)
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { server.Close() })
			var offered atomic.Int32
			ctx, cancel := context.WithCancel(context.Background())
			t.Cleanup(cancel)
			go server.Serve(ctx, func(_ context.Context, req launcher.Request) (launcher.Response, func(), error) {
				if req.Op == launcher.OpAnswer {
					offered.Add(1)
				}
				return launcher.Response{OK: true}, nil, nil
			})
			var delivered atomic.Int32
			runtime := Runtime{Headless: true, HoldsQuestions: holds, send: func(context.Context, InboxMessage) error {
				delivered.Add(1)
				return nil
			}}
			manifest := state.Manifest{SessionID: "qm-offer", RuntimeDir: dir, Agents: []state.AgentManifest{{Name: "claude", Role: "agent", Mode: state.ModeHeadless}}}
			if err := runtime.Send(context.Background(), InboxMessage{Manifest: manifest, Text: "[FROM:external] Blue"}); err != nil {
				t.Fatal(err)
			}
			if got := offered.Load() == 1; got != holds {
				t.Errorf("offered to the launcher = %v, want %v", got, holds)
			}
			if got := delivered.Load(); got != 1 {
				t.Errorf("delivered %d times, want once as an ordinary message", got)
			}
		})
	}
}
