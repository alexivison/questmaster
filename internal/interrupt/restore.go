//go:build linux || darwin

package interrupt

// Claude puts a prompt it had not answered back into its input box when Escape stops
// the turn. The box would hold every later send, so a pause takes the text out again and
// hands it to the caller. It does so only for the user's own words, known exactly: from
// the transcript, never from the screen, whose lines are wrapped or folded into a chip.

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/conversation"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/tuiscreen"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// The reasons of a pause that found text back in Claude's input box.
const (
	// TextLeftReason: the text stays where Claude put it.
	TextLeftReason = "Its text is back in its input box, unsent."
	// TextTakenReason goes with the text in the result, for a client that does not read it.
	TextTakenReason = "Its text was taken out of its input box; press Up in its terminal to bring it back."

	textStuckReason       = "Its input box could not be cleared: its text is still there, unsent."
	textUnconfirmedReason = "Clearing its input box could not be confirmed; check its terminal."
)

var (
	// clearWatch is how long the box gets to empty after a Ctrl+C. It is longer than
	// the time within which Claude takes a second Ctrl+C as a wish to exit, so no two
	// presses fall that close together.
	clearWatch = time.Second
)

const (
	// clearKey clears a whole draft in Claude Code, of any number of lines and wherever
	// the cursor is, and cannot be rebound. Under a running turn it stops the turn and
	// leaves the draft; on an empty box it only offers to exit on a second press.
	clearKey = "C-c"
	// clearPresses bounds the presses for one draft: one for each turn that may run
	// unseen under it, and one to clear it.
	clearPresses = 3
	// exitOffer is what Claude prints while a second Ctrl+C would exit. It takes the
	// place of the status line, the running-turn hint included.
	exitOffer = "ctrl+c again to exit"
	// transcriptTail bounds the read of a transcript: Claude writes several hundred
	// kilobytes of context after a prompt.
	transcriptTail = 4 << 20
	// maxUnanswered bounds the prompts a box may hold together.
	maxUnanswered = 8
)

// takeBack is what became of the text in the box.
type takeBack int

const (
	// takeLeft: nothing was pressed; the box is not known to hold the user's own words.
	takeLeft takeBack = iota
	// takeDone: the box reads empty and the text is the caller's.
	takeDone
	// takeStuck: the box still holds the text.
	takeStuck
	// takeUnconfirmed: the key was or may have been pressed, and the box cannot be
	// called empty or full. The caller gets the text too: a second copy loses nothing.
	takeUnconfirmed
)

var errLeaveBox = errors.New("the box is left as it is")

// prompt is a prompt of the user's terminal that the transcript shows unanswered.
type prompt struct {
	text string
	// first says no prompt precedes it in the transcript, so a launch may have given it.
	first bool
}

// takeBackDraft clears the text Claude put back into the input box of m's pane, when
// the box holds exactly the unanswered prompts at the end of its transcript (one, or
// several joined by line breaks) and those are the user's own words. The text is
// returned on takeDone and takeUnconfirmed, and its conversation entries are withdrawn,
// since Claude has rewound it out of its conversation.
func (s *Service) takeBackDraft(ctx context.Context, handle tmuxroute.Handle, m state.Manifest, pane string) (takeBack, string) {
	id := m.SessionID
	prompts := unansweredPrompts(s.row(id).ClaudeNarrationPath)
	if len(prompts) == 0 {
		return takeLeft, ""
	}
	client := handle.Client()
	lockDir := state.SendLockDirForServer(s.store.Root(), handle.SendLockNamespace())
	var text string
	var entries []time.Time
	holds := func(ctx context.Context, pane string) error {
		screen, err := client.CaptureScreen(ctx, pane)
		if err != nil {
			return err
		}
		if turn, _ := tuiscreen.ClaudeTurn(screen); turn != tuiscreen.TurnDraft {
			return errLeaveBox
		}
		if text != "" {
			if tuiscreen.InputBox("claude", screen, text) != tuiscreen.BoxHolds {
				return errLeaveBox
			}
			return nil
		}
		for n := 1; n <= len(prompts); n++ {
			held := prompts[len(prompts)-n:]
			lines := make([]string, len(held))
			for i, p := range held {
				lines[i] = p.text
			}
			joined := strings.Join(lines, "\n")
			if tuiscreen.InputBox("claude", screen, joined) != tuiscreen.BoxHolds {
				continue
			}
			at, ok := s.usersOwn(m, held)
			if !ok {
				return errLeaveBox
			}
			text, entries = joined, at
			return nil
		}
		return errLeaveBox
	}

	box := tuiscreen.BoxHolds
	// failed says the last key's send-keys failed, so whether it went is unknown.
	failed := false
	for press := 0; press < clearPresses && box == tuiscreen.BoxHolds; press++ {
		checked := false
		err := client.PressWithPaneCheck(ctx, lockDir, pane, clearKey, func(ctx context.Context, pane string) error {
			err := holds(ctx, pane)
			checked = err == nil
			return err
		})
		if err != nil && !checked {
			if press == 0 {
				return takeLeft, ""
			}
			break
		}
		// Past the check, an error may come after the key has landed.
		failed = err != nil
		box = watchCleared(ctx, client, pane, text)
	}
	if box == tuiscreen.BoxHolds {
		return takeStuck, ""
	}
	// A lost withdrawal leaves the message in the chat as sent.
	_ = state.WithdrawConversationAt(context.WithoutCancel(ctx), s.store.Root(), id, entries)
	if box == tuiscreen.BoxEmpty && !failed {
		return takeDone, text
	}
	return takeUnconfirmed, text
}

// watchCleared looks at the box after a Ctrl+C until it reads empty with the offer to
// exit gone, or clearWatch is over. An empty box is reported even if the offer stayed.
// The key is out by now, so the look goes on after the pause's own time is up.
func watchCleared(ctx context.Context, client *tmux.Client, pane, text string) tuiscreen.Box {
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), clearWatch+escapeSettle)
	defer cancel()
	deadline := time.Now().Add(clearWatch)
	box := tuiscreen.BoxUnknown
	for {
		select {
		case <-ctx.Done():
			return box
		case <-time.After(escapePoll):
		}
		screen, err := client.CaptureScreen(ctx, pane)
		if err != nil {
			box = tuiscreen.BoxUnknown
		} else {
			box = tuiscreen.InputBox("claude", screen, text)
		}
		if box == tuiscreen.BoxEmpty && !strings.Contains(screen, exitOffer) || !time.Now().Before(deadline) {
			return box
		}
	}
}

// usersOwn reports whether every prompt is the user's own words, and for a master the
// times of their conversation entries. Questmaster types and launches text of its own,
// some of it untagged, and none of that belongs in the user's draft. A master's
// conversation records only the user's words, so it must hold each prompt. A worker
// records none: its launch prompt (its master's brief) and a launch's handoff note are
// told apart by the manifest.
func (s *Service) usersOwn(m state.Manifest, prompts []prompt) ([]time.Time, bool) {
	for _, p := range prompts {
		if conversation.Classify(p.text).Kind != conversation.User {
			return nil, false
		}
	}
	if m.AgentSessionType() != "master" {
		launch := m.ExtraString("initial_prompt")
		note := m.ExtraString(state.HandoffNoteSubmittedKey)
		for _, p := range prompts {
			if launch != "" && state.ConversationSum(p.text) == state.ConversationSum(launch) ||
				p.first && note != "" && note == m.AgentLaunchID {
				return nil, false
			}
		}
		return nil, true
	}
	entries, _, err := state.ReadConversationAt(s.store.Root(), m.SessionID, state.ConversationMaxEntries)
	if err != nil {
		return nil, false
	}
	var at []time.Time
	used := make([]bool, len(entries))
	for i := len(prompts) - 1; i >= 0; i-- {
		// As the hook stored it.
		want := state.ConversationSum(state.CapConversationText(workerfeed.RedactCredentials(prompts[i].text)))
		found, answered := false, false
		for j := len(entries) - 1; j >= 0 && !found; j-- {
			e := entries[j]
			switch {
			case e.Role == state.ConversationRoleAgent:
				answered = true
			// A queued message is recorded before the reply of the turn it waited for.
			case !used[j] && (!answered || e.Queued) && state.ConversationSum(e.Text) == want:
				used[j], found = true, true
				at = append(at, e.At)
			}
		}
		if !found {
			return nil, false
		}
	}
	return at, true
}

// unansweredPrompts returns the prompts typed or pasted into the Claude TUI that no
// reply follows, from the end of its transcript, oldest first. It returns none for a
// transcript it cannot read.
func unansweredPrompts(path string) []prompt {
	if path == "" {
		return nil
	}
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil
	}
	start := max(info.Size()-transcriptTail, 0)
	data := make([]byte, info.Size()-start)
	if _, err := f.ReadAt(data, start); err != nil && err != io.EOF {
		return nil
	}
	if start > 0 {
		// The read cuts the first line.
		_, data, _ = bytes.Cut(data, []byte("\n"))
	}
	var run []prompt
	seen := false
	for len(data) > 0 {
		var line []byte
		line, data, _ = bytes.Cut(data, []byte("\n"))
		if !bytes.Contains(line, []byte(`"type":"user"`)) && !bytes.Contains(line, []byte(`"type":"assistant"`)) {
			continue
		}
		var l struct {
			Type        string `json:"type"`
			IsSidechain bool   `json:"isSidechain"`
			Origin      *struct {
				Kind string `json:"kind"`
			} `json:"origin"`
			Message struct {
				Content json.RawMessage `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(line, &l) != nil || l.IsSidechain {
			continue
		}
		switch {
		case l.Type == "assistant":
			if !onlyThinking(l.Message.Content) {
				run = run[:0]
			}
		// Tool results, reminders and interruption notes carry no origin.
		case l.Type == "user" && l.Origin != nil:
			first := start == 0 && !seen
			seen = true
			// Another session's message is never put back into the box.
			if l.Origin.Kind != "human" {
				continue
			}
			text, ok := promptText(l.Message.Content)
			if !ok {
				run = run[:0]
				continue
			}
			run = append(run, prompt{text: text, first: first})
		}
	}
	return run[max(len(run)-maxUnanswered, 0):]
}

// onlyThinking reports whether an assistant line holds nothing but thinking. Each
// block of a reply is a line of its own, and Claude puts a prompt back while its
// reply has shown nothing but thinking, so such a line is no answer.
func onlyThinking(content json.RawMessage) bool {
	var blocks []struct {
		Type string `json:"type"`
	}
	if json.Unmarshal(content, &blocks) != nil || len(blocks) == 0 {
		return false
	}
	for _, b := range blocks {
		if b.Type != "thinking" && b.Type != "redacted_thinking" {
			return false
		}
	}
	return true
}

// promptText is a prompt's text exactly as Claude's input box held it, or false when
// the content holds more than text (an image), which the box cannot give back.
func promptText(content json.RawMessage) (string, bool) {
	var text string
	if json.Unmarshal(content, &text) != nil {
		var blocks []struct {
			Type string `json:"type"`
			Text string `json:"text"`
		}
		if json.Unmarshal(content, &blocks) != nil || len(blocks) != 1 || blocks[0].Type != "text" {
			return "", false
		}
		text = blocks[0].Text
	}
	if strings.Contains(text, "[Image #") {
		return "", false
	}
	return conversation.ExactPrompt(text)
}
