package cmd

import (
	"context"
	"fmt"
	"io"
	"os"
	"time"

	"github.com/alexivison/questmaster/internal/conversation"
	"github.com/alexivison/questmaster/internal/state"
)

// A master's conversation is what the user said to it and the agent's final reply of each
// turn, kept apart from the feed (state.RecordConversationAt). The hooks of all three
// harnesses record it the same way: the user's prompt when a turn starts (UserPromptSubmit
// for Claude and Codex, before_agent_start for Pi) and the final reply when it ends (Stop,
// agent_settled). A worker keeps its Worker Log and records nothing here.

// conversationManifest reads the session's manifest and says whether its conversation is
// recorded: a managed agent session that is not a worker. A hook with no manifest store or
// no recorder records nothing.
func conversationManifest(r *HookRunner, sessionID string) (state.Manifest, bool) {
	if r.RecordConversation == nil || r.Store == nil {
		return state.Manifest{}, false
	}
	m, err := r.Store.Read(sessionID)
	if err != nil {
		return state.Manifest{}, false
	}
	return m, m.AgentSessionType() == "master"
}

// userPromptText is the user's words in a prompt the agent received, or false when the
// prompt is not the user's: see conversation.Classify. A long message that went in as a
// file is read from it.
func userPromptText(prompt string) (string, bool) {
	switch class := conversation.Classify(prompt); class.Kind {
	case conversation.User:
		return conversation.UnwrapPaste(prompt), true
	case conversation.UserFile:
		// The user's long message went in as a file; the conversation shows the message.
		text, err := conversation.ReadPointerFile(class.Path)
		return text, err == nil
	}
	return "", false
}

// userPromptEntry is the conversation entry for a prompt the agent received, or false when
// it is not recorded: not the user's (see userPromptText), a handoff note, or a session
// whose conversation is not kept. queued says the agent was in the middle of a turn, so the
// prompt waits (see agentWorking). It runs before the hook's state write, because that
// write marks a handoff launch's first turn as seen.
func userPromptEntry(r *HookRunner, sessionID, prompt string, at time.Time, queued bool) (state.ConversationEntry, bool) {
	m, ok := conversationManifest(r, sessionID)
	if !ok {
		return state.ConversationEntry{}, false
	}
	text, ok := userPromptText(prompt)
	if !ok || isHandoffNoteTurn(r, sessionID, m) {
		return state.ConversationEntry{}, false
	}
	entry, ok := conversationEntry(state.ConversationRoleUser, text, at)
	entry.Queued = queued
	return entry, ok
}

// agentReplyEntry is the conversation entry for the agent's final reply of a turn.
func agentReplyEntry(r *HookRunner, sessionID, text string, at time.Time) (state.ConversationEntry, bool) {
	if _, ok := conversationManifest(r, sessionID); !ok {
		return state.ConversationEntry{}, false
	}
	return conversationEntry(state.ConversationRoleAgent, text, at)
}

// conversationText is the text an entry keeps for what the harness showed.
func conversationText(text string) string {
	return state.CapConversationText(redactCredentials(text))
}

func conversationEntry(role, text string, at time.Time) (state.ConversationEntry, bool) {
	text = conversationText(text)
	if text == "" {
		return state.ConversationEntry{}, false
	}
	return state.ConversationEntry{Role: role, Text: text, At: at.UTC()}, true
}

// isHandoffNoteTurn reports whether the next turn is the first of a launch that started with
// a handoff note: Questmaster typed the note as the new conversation's first user turn, so
// it is not the user's words. The first turn of a launch is the one that sets the state's
// HandoffTurn to the launch ID, so this is true only before that write.
func isHandoffNoteTurn(r *HookRunner, sessionID string, m state.Manifest) bool {
	launchID := os.Getenv(state.AgentLaunchEnv)
	if launchID == "" || m.ExtraString(state.HandoffNoteSubmittedKey) != launchID {
		return false
	}
	if r.LoadState == nil {
		return true
	}
	ss, err := r.LoadState(sessionID)
	return err == nil && (ss == nil || ss.HandoffTurn != launchID)
}

// recordConversationEntry writes entry, best-effort like the title: a failure is logged and
// never fails the hook.
func recordConversationEntry(ctx context.Context, r *HookRunner, sessionID string, entry state.ConversationEntry, ok bool, stderr io.Writer) {
	if !ok || r.RecordConversation == nil {
		return
	}
	if err := r.RecordConversation(ctx, sessionID, entry); err != nil {
		fmt.Fprintf(stderr, "questmaster hook: record conversation: %v\n", err)
	}
}
