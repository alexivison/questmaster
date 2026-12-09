package cmd

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// Receipts for the user's messages. A message that reaches an agent in the middle of a turn
// waits in the harness's queue, so its entry is recorded queued (state.ConversationEntry) and
// each harness's own signal for the agent taking it resolves it (state.ResolveConversationQueued):
//
//   - Claude: the session transcript. Claude Code writes queue-operation lines (enqueue, then
//     remove with reason absorbed_mid_turn when a running turn takes the message, dequeue when
//     the turn ended and the message ran as its own turn, popAll when the user pulled it back
//     with Up). No hook fires on any of them, so every hook of a master reads the transcript's
//     tail while an entry is queued.
//   - Codex: the rollout's UserMessage item (readCodexCommentary).
//   - Pi: the extension's message_taken hook, sent when Pi starts the queued card's message.

// agentWorking reports whether the session's agent is in the middle of a turn, as the state
// last said: a message that arrives now waits in the harness's queue. It reads the state
// before the hook's own write.
func agentWorking(r *HookRunner, sessionID string) bool {
	if r.LoadState == nil {
		return false
	}
	ss, err := r.LoadState(sessionID)
	if err != nil || ss == nil {
		return false
	}
	return ss.Panes["agent"].State == "working"
}

// queuedConversation returns the session's queued user entries, oldest first.
func queuedConversation(r *HookRunner, sessionID string) []state.QueuedMessage {
	if r.LoadState == nil || r.ResolveConversation == nil {
		return nil
	}
	ss, err := r.LoadState(sessionID)
	if err != nil || ss == nil {
		return nil
	}
	return ss.Panes["agent"].ConversationQueued
}

func resolveConversation(ctx context.Context, r *HookRunner, sessionID string, resolutions []state.ConversationResolution, stderr io.Writer) {
	if len(resolutions) == 0 || r.ResolveConversation == nil {
		return
	}
	if err := r.ResolveConversation(ctx, sessionID, resolutions); err != nil {
		fmt.Fprintf(stderr, "questmaster hook: resolve conversation: %v\n", err)
	}
}

// takeQueuedByText resolves the oldest queued entry whose text is prompt (as the harness
// showed it) as taken at at. Nothing is queued, or no entry matches: nothing happens.
func takeQueuedByText(ctx context.Context, r *HookRunner, sessionID, prompt string, at time.Time, stderr io.Writer) {
	queued := queuedConversation(r, sessionID)
	if len(queued) == 0 {
		return
	}
	text, ok := userPromptText(prompt)
	if !ok {
		return
	}
	sum := state.ConversationSum(conversationText(text))
	for _, q := range queued {
		if q.Sum == sum {
			resolveConversation(ctx, r, sessionID, []state.ConversationResolution{{For: q.At, Receipt: state.ConversationReceiptTaken, At: at}}, stderr)
			return
		}
	}
}

// claudeQueueEvent is one line of a Claude Code transcript that bears on a queued message.
type claudeQueueEvent struct {
	kind string // enqueue, remove, dequeue, popAll, user
	sum  string // of the text, for enqueue, remove and user
	at   time.Time
}

const (
	transcriptFirstRead = 128 << 10
	transcriptMaxRead   = 8 << 20
	// claudeEnqueueSlack is how far a transcript's enqueue line may lie from the time the
	// hook recorded the entry: the hook runs just before Claude Code writes the line.
	claudeEnqueueSlack = 10 * time.Second
)

// resolveClaudeQueued resolves the session's queued entries from the tail of the Claude Code
// transcript. It is a no-op, and reads no file, when nothing is queued.
func resolveClaudeQueued(ctx context.Context, r *HookRunner, sessionID, transcriptPath string, stderr io.Writer) {
	if transcriptPath == "" {
		return
	}
	queued := queuedConversation(r, sessionID)
	if len(queued) == 0 {
		return
	}
	events, err := readClaudeQueueEvents(transcriptPath, queued[0].At.Add(-claudeEnqueueSlack))
	if err != nil {
		fmt.Fprintf(stderr, "questmaster hook claude: read transcript queue: %v\n", err)
		return
	}
	resolveConversation(ctx, r, sessionID, claudeReceipts(queued, events), stderr)
}

// claudeReceipts decides the fate of each queued entry from the transcript's events, in file
// order. An entry is matched to its enqueue line by text and time; the first later event that
// bears on it decides: its own remove or a dequeue means the agent took it, a popAll means
// the user pulled it back. An entry with no enqueue line ran directly (the agent was idle
// after all): its user line is the take.
func claudeReceipts(queued []state.QueuedMessage, events []claudeQueueEvent) []state.ConversationResolution {
	var out []state.ConversationResolution
	for _, q := range queued {
		enqueue := -1
		for i, e := range events {
			if e.kind != "enqueue" || e.sum != q.Sum {
				continue
			}
			if d := e.at.Sub(q.At).Abs(); d <= claudeEnqueueSlack && (enqueue < 0 || d < events[enqueue].at.Sub(q.At).Abs()) {
				enqueue = i
			}
		}
		if enqueue < 0 {
			for _, e := range events {
				if e.kind == "user" && e.sum == q.Sum && !e.at.Before(q.At.Add(-claudeEnqueueSlack)) {
					out = append(out, state.ConversationResolution{For: q.At, Receipt: state.ConversationReceiptTaken, At: e.at})
					break
				}
			}
			continue
		}
		for _, e := range events[enqueue+1:] {
			if e.kind == "remove" && e.sum == q.Sum || e.kind == "dequeue" {
				out = append(out, state.ConversationResolution{For: q.At, Receipt: state.ConversationReceiptTaken, At: e.at})
				break
			}
			if e.kind == "popAll" {
				out = append(out, state.ConversationResolution{For: q.At, Receipt: state.ConversationReceiptWithdrawn, At: e.at})
				break
			}
		}
	}
	return out
}

// readClaudeQueueEvents reads the transcript's tail and returns the queue events and user
// lines in it, in file order.
func readClaudeQueueEvents(path string, since time.Time) ([]claudeQueueEvent, error) {
	return readTranscriptTail(path, since, parseClaudeQueueEvents)
}

// readTranscriptTail reads a transcript's tail, growing it until parse says its first event
// lies before since (or the start of the file, or the read cap is reached), and returns what
// parse made of the last read. parse gets whole lines only.
func readTranscriptTail[T any](path string, since time.Time, parse func([]byte) ([]T, time.Time)) ([]T, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, err
	}
	for size := int64(transcriptFirstRead); ; size *= 8 {
		size = min(size, transcriptMaxRead)
		start := max(info.Size()-size, 0)
		data := make([]byte, info.Size()-start)
		if _, err := f.ReadAt(data, start); err != nil && err != io.EOF {
			return nil, err
		}
		if start > 0 {
			// The first line is cut by the read.
			if nl := bytes.IndexByte(data, '\n'); nl >= 0 {
				data = data[nl+1:]
			} else {
				data = nil
			}
		}
		events, first := parse(data)
		if start == 0 || size >= transcriptMaxRead || (!first.IsZero() && first.Before(since)) {
			return events, nil
		}
	}
}

// parseClaudeQueueEvents returns the events of transcript lines and the time of the first
// line that carries one.
func parseClaudeQueueEvents(data []byte) (events []claudeQueueEvent, first time.Time) {
	for len(data) > 0 {
		var line []byte
		if end := bytes.IndexByte(data, '\n'); end >= 0 {
			line, data = data[:end], data[end+1:]
		} else {
			line, data = data, nil
		}
		isQueue := bytes.Contains(line, []byte(`"queue-operation"`))
		if !isQueue && !bytes.Contains(line, []byte(`"type":"user"`)) {
			continue
		}
		var l struct {
			Type      string          `json:"type"`
			Operation string          `json:"operation"`
			Timestamp time.Time       `json:"timestamp"`
			Content   string          `json:"content"`
			Message   json.RawMessage `json:"message"`
		}
		if json.Unmarshal(line, &l) != nil || l.Timestamp.IsZero() {
			continue
		}
		var e claudeQueueEvent
		switch {
		case l.Type == "queue-operation" && (l.Operation == "dequeue" || l.Operation == "popAll"):
			e = claudeQueueEvent{kind: l.Operation, at: l.Timestamp}
		case l.Type == "queue-operation" && (l.Operation == "enqueue" || l.Operation == "remove"):
			e = claudeQueueEvent{kind: l.Operation, sum: transcriptSum(l.Content), at: l.Timestamp}
		case l.Type == "user":
			text := claudeUserLineText(l.Message)
			if text == "" {
				continue
			}
			e = claudeQueueEvent{kind: "user", sum: transcriptSum(text), at: l.Timestamp}
		default:
			continue
		}
		if first.IsZero() {
			first = l.Timestamp
		}
		events = append(events, e)
	}
	return events, first
}

// transcriptSum is the sum a queued entry's text has, for text as the transcript shows it.
func transcriptSum(text string) string {
	if user, ok := userPromptText(text); ok {
		text = user
	}
	return state.ConversationSum(conversationText(text))
}

// claudeUserLineText is the text of a user line that carries typed text: a string content,
// or the text parts of a list (a tool result is no typed text).
func claudeUserLineText(message json.RawMessage) string {
	var m struct {
		Content json.RawMessage `json:"content"`
	}
	if json.Unmarshal(message, &m) != nil || len(m.Content) == 0 {
		return ""
	}
	var text string
	if json.Unmarshal(m.Content, &text) == nil {
		return strings.TrimSpace(text)
	}
	var parts []struct {
		Type string `json:"type"`
		Text string `json:"text"`
	}
	if json.Unmarshal(m.Content, &parts) != nil {
		return ""
	}
	var b strings.Builder
	for _, p := range parts {
		if p.Type == "text" {
			b.WriteString(p.Text)
		}
	}
	return strings.TrimSpace(b.String())
}

// resolveCodexQueued resolves the session's queued entries from the tail of the Codex rollout:
// the user's message turning up there as a UserMessage is the agent taking it.
func resolveCodexQueued(ctx context.Context, r *HookRunner, sessionID, rolloutPath string, stderr io.Writer) {
	if rolloutPath == "" {
		return
	}
	queued := queuedConversation(r, sessionID)
	if len(queued) == 0 {
		return
	}
	events, err := readTranscriptTail(rolloutPath, queued[0].At.Add(-claudeEnqueueSlack), parseCodexUserMessages)
	if err != nil {
		fmt.Fprintf(stderr, "questmaster hook codex: read rollout user messages: %v\n", err)
		return
	}
	var out []state.ConversationResolution
	used := make([]bool, len(events))
	for _, q := range queued {
		for i, e := range events {
			if !used[i] && e.sum == q.Sum && !e.at.Before(q.At.Add(-claudeEnqueueSlack)) {
				used[i] = true
				out = append(out, state.ConversationResolution{For: q.At, Receipt: state.ConversationReceiptTaken, At: e.at})
				break
			}
		}
	}
	resolveConversation(ctx, r, sessionID, out, stderr)
}

type codexUserMessage struct {
	sum string
	at  time.Time
}

// parseCodexUserMessages returns the user messages of rollout lines, in file order, and the
// time of the first line that carries one. Codex records one as an item_completed event
// whose item is a UserMessage, or as a user_message event.
func parseCodexUserMessages(data []byte) (messages []codexUserMessage, first time.Time) {
	for len(data) > 0 {
		var line []byte
		if end := bytes.IndexByte(data, '\n'); end >= 0 {
			line, data = data[:end], data[end+1:]
		} else {
			line, data = data, nil
		}
		if !bytes.Contains(line, []byte("UserMessage")) && !bytes.Contains(line, []byte("user_message")) {
			continue
		}
		var l struct {
			Type      string    `json:"type"`
			Timestamp time.Time `json:"timestamp"`
			Payload   struct {
				Type    string `json:"type"`
				Message string `json:"message"`
				Item    struct {
					Type    string `json:"type"`
					Text    string `json:"text"`
					Content []struct {
						Type string `json:"type"`
						Text string `json:"text"`
					} `json:"content"`
				} `json:"item"`
			} `json:"payload"`
		}
		if json.Unmarshal(line, &l) != nil || l.Type != "event_msg" || l.Timestamp.IsZero() {
			continue
		}
		text := ""
		switch {
		case l.Payload.Type == "user_message":
			text = l.Payload.Message
		case l.Payload.Type == "item_completed" && l.Payload.Item.Type == "UserMessage":
			var b strings.Builder
			for _, part := range l.Payload.Item.Content {
				if strings.EqualFold(part.Type, "text") {
					b.WriteString(part.Text)
				}
			}
			if text = b.String(); text == "" {
				text = l.Payload.Item.Text
			}
		}
		if strings.TrimSpace(text) == "" {
			continue
		}
		if first.IsZero() {
			first = l.Timestamp
		}
		messages = append(messages, codexUserMessage{sum: transcriptSum(text), at: l.Timestamp})
	}
	return messages, first
}

// The Pi extension's hooks for a routed message (a card) that did not start a run: it is
// queued when it reached Pi in the middle of a run or a compaction, and taken when Pi starts
// its message. Both carry the card's text as prompt_text. A card that started a run on an idle
// agent needs neither: before_agent_start records it, taken.
const (
	piMessageQueuedAction = "message_queued"
	piMessageTakenAction  = "message_taken"
)

// preparePiMessageReceipt is the Pi event for a message_queued or message_taken hook. It
// changes no state of the pane (the conversation is kept apart), so it ends no compaction and
// is no activity.
func preparePiMessageReceipt(r *HookRunner, sessionID string, opts hookOptions, payload piPayload, now, occurredAt time.Time, stderr io.Writer, agentName string) preparedPiEvent {
	prompt := payload.PromptText
	if strings.TrimSpace(prompt) == "" {
		prompt = payload.Prompt
	}
	prepared := preparedPiEvent{
		event:  &state.StateEvent{Ts: now, Agent: agentName, Role: "agent", Action: opts.action, Kind: opts.action},
		mutate: func(*state.SessionState) bool { return false },
	}
	if opts.action == piMessageQueuedAction {
		entry, ok := userPromptEntry(r, sessionID, prompt, occurredAt, true)
		prepared.after = func() { recordConversationEntry(opts.ctx, r, sessionID, entry, ok, stderr) }
	} else {
		prepared.after = func() { takeQueuedByText(opts.ctx, r, sessionID, prompt, occurredAt, stderr) }
	}
	return prepared
}
