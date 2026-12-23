//go:build linux || darwin

package message

import (
	"errors"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// Every keystroke path of every harness looks at the input box after Enter: the text is
// typed once whatever happens, and Enter is pressed again only while the box holds it.
func TestKeystrokeSendsCheckThatTheTextLeftTheBox(t *testing.T) {
	idle := map[string]string{"claude": idleClaudePrompt, "pi": idlePiPrompt, "codex": idleCodexPrompt}
	outcomes := []struct {
		name    string
		swallow int
		after   string
		enters  int
		notSent bool
		reason  bool
	}{
		{name: "submitted", enters: 1},
		{name: "first Enter swallowed", swallow: 1, enters: 2},
		{name: "every Enter swallowed", swallow: -1, enters: 2, notSent: true},
		{name: "unknown screen", after: "a screen no harness draws\n", enters: 1, reason: true},
	}
	sends := map[string]func(*Service, *testing.T) (Sent, error){
		"relay": func(s *Service, t *testing.T) (Sent, error) { return s.Relay(t.Context(), "qm-jumped", "hello") },
		"user":  func(s *Service, t *testing.T) (Sent, error) { return s.SendUser(t.Context(), "qm-jumped", "hello") },
		"alert": func(s *Service, t *testing.T) (Sent, error) {
			delivery, err := s.Notify(t.Context(), "qm-jumped", "[PR example/repo#12] activity")
			return Sent{Delivery: delivery}, err
		},
	}
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	for harness, screen := range idle {
		for _, tc := range outcomes {
			for name, send := range sends {
				t.Run(harness+"/"+tc.name+"/"+name, func(t *testing.T) {
					t.Parallel()
					store := setupStore(t)
					createJumpedWorker(t, store)
					setAgent(t, store, "qm-jumped", harness)
					writeClaudeActivity(t, store, "qm-jumped", "idle")
					pane := &claudePane{screen: screen, box: fakeBox{swallow: tc.swallow, after: tc.after}}
					sent, err := send(paneService(store, pane), t)

					switch {
					case !tc.notSent:
						if err != nil || sent.Delivery != DeliverySubmitted {
							t.Fatalf("send = %+v, %v; want submitted", sent, err)
						}
						if name != "alert" && (sent.Reason != "") != tc.reason {
							t.Fatalf("reason = %q, want one: %v", sent.Reason, tc.reason)
						}
					case name == "user":
						if err != nil || sent != (Sent{Reason: TypedNotSent}) {
							t.Fatalf("send = %+v, %v; want the reason %q", sent, err, TypedNotSent)
						}
					case !errors.Is(err, tmux.ErrTypedNotSent) || sent != (Sent{}):
						t.Fatalf("send = %+v, %v; want ErrTypedNotSent", sent, err)
					}
					if typed := len(pane.text) + len(pane.pastes); typed != 1 || pane.enters != tc.enters {
						t.Fatalf("typed %d times with %d Enters, want once with %d", typed, pane.enters, tc.enters)
					}
				})
			}
		}
	}
}

// A message left in the input box reached nobody, so the Worker Log does not show it,
// and a broadcast names its worker.
func TestTypedNotSentIsNotLoggedAndIsNamedByABroadcast(t *testing.T) {
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-worker", "qm-master")
	setAgent(t, store, "qm-worker", "pi")
	svc := func() *Service {
		return paneService(store, &claudePane{screen: idlePiPrompt, box: fakeBox{swallow: -1}})
	}
	if _, err := svc().RelayFrom(t.Context(), "qm-master", "qm-worker", "start"); !errors.Is(err, tmux.ErrTypedNotSent) {
		t.Fatalf("relay = %v, want ErrTypedNotSent", err)
	}
	result, err := svc().BroadcastFrom(t.Context(), "qm-master", "qm-master", "start")
	if err != nil || strings.Join(result.NotSent, ",") != "qm-worker" || result.Submitted != 0 || len(result.Held) != 0 {
		t.Fatalf("broadcast = %+v, %v; want the worker in NotSent only", result, err)
	}
	page, err := workerfeed.ReadSince(store.Root(), "qm-master", nil)
	if err != nil || len(page.Entries) != 0 {
		t.Fatalf("feed = %+v, %v; want nothing logged", page.Entries, err)
	}
	unknown := &claudePane{screen: idlePiPrompt, box: fakeBox{after: "something else\n"}}
	result, err = paneService(store, unknown).BroadcastFrom(t.Context(), "qm-master", "qm-master", "start")
	if err != nil || result.Submitted != 1 || strings.Join(result.Unconfirmed, ",") != "qm-worker" {
		t.Fatalf("broadcast = %+v, %v; want submitted and unconfirmed", result, err)
	}
}
