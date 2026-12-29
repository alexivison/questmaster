//go:build linux || darwin

package interrupt

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
)

const (
	bypass  = "⏵⏵ bypass permissions on (shift+tab to cycle)"
	offered = "ctrl+c again to exit"
)

// typedPrompt, peerPrompt and reply are transcript lines as Claude Code writes them.
func typedPrompt(text string) map[string]any {
	return map[string]any{"type": "user", "origin": map[string]any{"kind": "human"}, "message": map[string]any{"content": text}}
}

func peerPrompt(text string) map[string]any {
	return map[string]any{"type": "user", "isMeta": true, "origin": map[string]any{"kind": "peer"}, "message": map[string]any{"content": text}}
}

func reply() map[string]any {
	return map[string]any{"type": "assistant", "message": map[string]any{"content": []any{map[string]any{"type": "text", "text": "Done."}}}}
}

func thought() map[string]any {
	return map[string]any{"type": "assistant", "message": map[string]any{"content": []any{map[string]any{"type": "thinking", "thinking": "Hm."}}}}
}

func pasted(text string) string {
	return "\n\n<pasted_content id=\"1a2b\">\n" + text + "\n</pasted_content id=\"1a2b\">\n"
}

func boxed(lines ...string) string {
	return claudeScreen(strings.Join(lines, "\n  "), bypass)
}

func TestClaudeTUITakesBackTheDraft(t *testing.T) {
	t.Parallel()
	// screens are what each look shows after that many keys: Escape first, then Ctrl+C.
	byKeys := func(screens ...string) func(int) string {
		return func(n int) string { return screens[min(n, len(screens)-1)] }
	}
	const esc, clear = "Escape", "C-c"
	one := []map[string]any{typedPrompt("add a test")}
	for name, tc := range map[string]struct {
		transcript []map[string]any
		// said is what a master's conversation recorded as the user's; worker makes
		// the session a worker with these manifest extras instead.
		said    []string
		worker  map[string]string
		screen  func(int) string
		outcome string
		reason  string
		text    string
		keys    []string
		// left is what the chat still shows.
		left []string
		// lost makes every Ctrl+C's send-keys fail after it is recorded.
		lost bool
	}{
		"one line": {
			transcript: one, said: []string{"add a test"},
			screen:  byKeys(runningScreen, boxed("add a test"), idleScreen),
			outcome: launcher.OutcomeInterrupted, reason: TextTakenReason, text: "add a test", keys: []string{esc, clear},
		},
		"wrapped lines keep the transcript's": {
			transcript: []map[string]any{typedPrompt("first  line\n    second line that wraps")}, said: []string{"first  line\n    second line that wraps"},
			screen:  byKeys(runningScreen, boxed("first  line", "    second line that", "wraps"), idleScreen),
			outcome: launcher.OutcomeInterrupted, reason: TextTakenReason, text: "first  line\n    second line that wraps", keys: []string{esc, clear},
		},
		"a paste shown as a chip": {
			transcript: []map[string]any{typedPrompt(pasted("  one\ntwo\n\nfour"))}, said: []string{"one\ntwo\n\nfour"},
			screen:  byKeys(runningScreen, boxed("[Pasted text #3 +3 lines]"), idleScreen),
			outcome: launcher.OutcomeInterrupted, reason: TextTakenReason, text: "  one\ntwo\n\nfour", keys: []string{esc, clear},
		},
		"two unanswered prompts in one box": {
			transcript: []map[string]any{typedPrompt("old"), reply(), typedPrompt("first"), typedPrompt("second")}, said: []string{"old", "first", "second"},
			screen:  byKeys(runningScreen, boxed("first", "second"), idleScreen),
			outcome: launcher.OutcomeInterrupted, reason: TextTakenReason, text: "first\nsecond", keys: []string{esc, clear}, left: []string{"old"},
		},
		"a turn runs unseen under the text": {
			// The first Ctrl+C stops it and leaves the draft.
			transcript: []map[string]any{typedPrompt("add a test"), peerPrompt("[WORKER:qm-2] done")}, said: []string{"add a test"},
			screen:  byKeys(runningScreen, boxed("add a test"), boxed("add a test"), idleScreen),
			outcome: launcher.OutcomeInterrupted, reason: TextTakenReason, text: "add a test", keys: []string{esc, clear, clear},
		},
		"a queued turn starts once the box is empty": {
			transcript: one, said: []string{"add a test"},
			screen:  byKeys(runningScreen, boxed("add a test"), runningScreen, idleScreen),
			outcome: launcher.OutcomeInterrupted, reason: TextTakenReason, text: "add a test", keys: []string{esc, clear, esc},
		},
		"the offer to exit hides the hint": {
			transcript: one, said: []string{"add a test"},
			screen:  byKeys(runningScreen, boxed("add a test"), claudeScreen("", offered)),
			outcome: launcher.OutcomeInterrupted, reason: TextTakenReason, text: "add a test", keys: []string{esc, clear},
		},
		"the box keeps the text": {
			transcript: one, said: []string{"add a test"},
			screen:  byKeys(runningScreen, boxed("add a test")),
			outcome: launcher.OutcomeRequested, reason: "could not be cleared", keys: []string{esc, clear, clear, clear}, left: []string{"add a test"},
		},
		"thinking is no answer": {
			transcript: []map[string]any{typedPrompt("add a test"), thought()}, said: []string{"add a test"},
			screen:  byKeys(runningScreen, boxed("add a test"), idleScreen),
			outcome: launcher.OutcomeInterrupted, reason: TextTakenReason, text: "add a test", keys: []string{esc, clear},
		},
		"a send-keys error after the key emptied the box": {
			transcript: one, said: []string{"add a test"}, lost: true,
			screen:  byKeys(runningScreen, boxed("add a test"), idleScreen),
			outcome: launcher.OutcomeRequested, reason: "could not be confirmed", text: "add a test", keys: []string{esc, clear},
		},
		"a send-keys error with the box unreadable": {
			transcript: one, said: []string{"add a test"}, lost: true,
			screen:  byKeys(runningScreen, boxed("add a test"), dialogScreen),
			outcome: launcher.OutcomeRequested, reason: "could not be confirmed", text: "add a test", keys: []string{esc, clear},
		},
		"a send-keys error that leaves the text": {
			transcript: one, said: []string{"add a test"}, lost: true,
			screen:  byKeys(runningScreen, boxed("add a test")),
			outcome: launcher.OutcomeRequested, reason: "could not be cleared", keys: []string{esc, clear, clear, clear}, left: []string{"add a test"},
		},
		"the box cannot be seen empty": {
			transcript: one, said: []string{"add a test"},
			screen:  byKeys(runningScreen, boxed("add a test"), dialogScreen),
			outcome: launcher.OutcomeRequested, reason: "could not be confirmed", text: "add a test", keys: []string{esc, clear},
		},
		"the user typed since": {
			transcript: one, said: []string{"add a test"},
			screen:  byKeys(runningScreen, boxed("add a test and more")),
			outcome: launcher.OutcomeInterrupted, reason: TextLeftReason, keys: []string{esc}, left: []string{"add a test"},
		},
		"an answered prompt": {
			transcript: []map[string]any{typedPrompt("add a test"), reply()}, said: []string{"add a test"},
			screen:  byKeys(runningScreen, boxed("add a test")),
			outcome: launcher.OutcomeInterrupted, reason: TextLeftReason, keys: []string{esc}, left: []string{"add a test"},
		},
		"Questmaster's typed message": {
			transcript: []map[string]any{typedPrompt("[PR o/r#1] CI: success")},
			screen:     byKeys(runningScreen, boxed("[PR o/r#1] CI: success")),
			outcome:    launcher.OutcomeInterrupted, reason: TextLeftReason, keys: []string{esc},
		},
		"a master's unrecorded prompt, as a handoff note": {
			transcript: []map[string]any{typedPrompt("Carry on the search work.")},
			screen:     byKeys(runningScreen, boxed("Carry on the search work.")),
			outcome:    launcher.OutcomeInterrupted, reason: TextLeftReason, keys: []string{esc},
		},
		"a prompt with an image": {
			transcript: []map[string]any{typedPrompt("look at [Image #1]")}, said: []string{"look at [Image #1]"},
			screen:  byKeys(runningScreen, boxed("look at [Image #1]")),
			outcome: launcher.OutcomeInterrupted, reason: TextLeftReason, keys: []string{esc}, left: []string{"look at [Image #1]"},
		},
		"a worker's typed prompt": {
			transcript: []map[string]any{typedPrompt("the brief"), reply(), typedPrompt("add a test")},
			worker:     map[string]string{"initial_prompt": "the brief"},
			screen:     byKeys(runningScreen, boxed("add a test"), idleScreen),
			outcome:    launcher.OutcomeInterrupted, reason: TextTakenReason, text: "add a test", keys: []string{esc, clear},
		},
		"a worker's brief": {
			transcript: []map[string]any{typedPrompt("the brief")}, worker: map[string]string{"initial_prompt": "the brief"},
			screen:  byKeys(runningScreen, boxed("the brief")),
			outcome: launcher.OutcomeInterrupted, reason: TextLeftReason, keys: []string{esc},
		},
		"a worker's handoff note": {
			transcript: []map[string]any{typedPrompt("notes")}, worker: map[string]string{state.HandoffNoteSubmittedKey: "launch-1"},
			screen:  byKeys(runningScreen, boxed("notes")),
			outcome: launcher.OutcomeInterrupted, reason: TextLeftReason, keys: []string{esc},
		},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			e := newEnv(t)
			e.session(t, "qm-1", "claude", state.ModeTUI, "")
			if err := e.store.Update("qm-1", func(m *state.Manifest) {
				if tc.worker == nil {
					return
				}
				m.SetExtra("parent_session", "qm-master")
				m.AgentLaunchID = "launch-1"
				for k, v := range tc.worker {
					m.SetExtra(k, v)
				}
			}); err != nil {
				t.Fatal(err)
			}
			transcript := filepath.Join(t.TempDir(), "conversation.jsonl")
			var lines []byte
			for _, line := range tc.transcript {
				data, err := json.Marshal(line)
				if err != nil {
					t.Fatal(err)
				}
				lines = append(append(lines, data...), '\n')
			}
			if err := os.WriteFile(transcript, lines, 0o600); err != nil {
				t.Fatal(err)
			}
			e.row(t, "qm-1", state.PaneState{State: "idle", ClaudeNarrationPath: transcript})
			for i, text := range tc.said {
				entry := state.ConversationEntry{Role: state.ConversationRoleUser, Text: text, At: time.Now().Add(time.Duration(i-10) * time.Second)}
				if err := state.RecordConversationAt(t.Context(), e.store.Root(), "qm-1", entry); err != nil {
					t.Fatal(err)
				}
			}
			e.tmux.screen = tc.screen
			if tc.lost {
				e.tmux.sendError = func(key string) error {
					if key == clear {
						return errors.New("tmux went away")
					}
					return nil
				}
			}

			got := e.interrupt(t, "qm-1", false)[0]
			wantResult(t, got, tc.outcome, tc.reason)
			if got.RestoredText != tc.text {
				t.Errorf("restored = %q, want %q", got.RestoredText, tc.text)
			}
			if keys := e.tmux.pressed(); !slices.Equal(keys, tc.keys) {
				t.Errorf("keys = %q, want %q", keys, tc.keys)
			}
			entries, _, err := state.ReadConversationAt(e.store.Root(), "qm-1", 0)
			if err != nil {
				t.Fatal(err)
			}
			var left []string
			for _, entry := range entries {
				left = append(left, entry.Text)
			}
			want := tc.left
			if tc.text == "" && want == nil {
				want = tc.said
			}
			if !slices.Equal(left, want) {
				t.Errorf("chat = %q, want %q", left, want)
			}
		})
	}
}
