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

// queuedConversation returns the session's queued user entries that are still waited for,
// oldest first.
func queuedConversation(r *HookRunner, sessionID string) []state.QueuedMessage {
	if r.LoadState == nil || r.ResolveConversation == nil {
		return nil
	}
	ss, err := r.LoadState(sessionID)
	if err != nil || ss == nil {
		return nil
	}
	return state.LiveQueuedMessages(ss.Panes["agent"].ConversationQueued, r.Now())
}

func resolveConversation(ctx context.Context, r *HookRunner, sessionID string, resolutions []state.ConversationResolution, stderr io.Writer) {
	if len(resolutions) == 0 || r.ResolveConversation == nil {
		return
	}
	if err := r.ResolveConversation(ctx, sessionID, resolutions); err != nil {
		fmt.Fprintf(stderr, "questmaster hook: resolve conversation: %v\n", err)
	}
}

// clearQueuedConversation forgets what is waited for when the agent's conversation ends: a
// session start (not a compaction's, which keeps the queue), a stop, a Pi session start (not
// a reload) or shutdown.
func clearQueuedConversation(ctx context.Context, r *HookRunner, sessionID string, stderr io.Writer) {
	if r.ClearConversation == nil {
		return
	}
	if err := r.ClearConversation(ctx, sessionID); err != nil {
		fmt.Fprintf(stderr, "questmaster hook: clear queued conversation: %v\n", err)
	}
}

// endsConversation reports whether a Claude or Codex hook ends the agent's conversation, so
// nothing queued in it is waited for: a session start (not the re-fire of a compaction, which
// keeps the queue) or a stop.
func endsConversation(action, source string) bool {
	return action == "stopped" || (action == "starting" && !sessionStartIsCompaction(source))
}

// resolveQueuedByText resolves the oldest queued entry whose text is prompt (as the harness
// showed it) with receipt at at. Nothing is queued, or no entry matches: nothing happens.
func resolveQueuedByText(ctx context.Context, r *HookRunner, sessionID, prompt, receipt string, at time.Time, stderr io.Writer) {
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
			resolveConversation(ctx, r, sessionID, []state.ConversationResolution{{For: q.At, Receipt: receipt, At: at}}, stderr)
			return
		}
	}
}

const (
	// transcriptTailRead is the one read of a transcript's or rollout's tail a hook makes while
	// something is queued: the lines of the last turns, not the whole file.
	transcriptTailRead = 1 << 20
	// queueClockSlack is how far before the hook's recording a harness line may lie and still be
	// the entry's: the hook runs just before the harness writes its line, so a line before the
	// entry is an earlier message with the same words.
	queueClockSlack = 500 * time.Millisecond
	// queueEnqueueWindow is how long after the hook's recording Claude Code's enqueue line may come.
	queueEnqueueWindow = 10 * time.Second
)

// claudeQueueEvent is one queue-operation line of a Claude Code transcript.
type claudeQueueEvent struct {
	op     string // enqueue, remove, dequeue, popAll
	reason string // of a remove
	sum    string // of the text, for enqueue and remove
	at     time.Time
}

// claudeUserLine is a transcript line that carries typed text.
type claudeUserLine struct {
	sum string
	at  time.Time
}

// resolveClaudeQueued resolves the session's queued entries from the tail of the Claude Code
// transcript. It reads no file when nothing is queued.
func resolveClaudeQueued(ctx context.Context, r *HookRunner, sessionID, transcriptPath string, stderr io.Writer) {
	if transcriptPath == "" {
		return
	}
	queued := queuedConversation(r, sessionID)
	if len(queued) == 0 {
		return
	}
	data, whole, err := readTranscriptTail(transcriptPath)
	if err != nil {
		fmt.Fprintf(stderr, "questmaster hook claude: read transcript queue: %v\n", err)
		return
	}
	out, direct := claudeReceipts(queued, parseClaudeQueueEvents(data), whole)
	if len(direct) > 0 {
		// Entries with no enqueue line may have run directly (the state was stale): their user line is the take.
		out = append(out, claudeDirectReceipts(direct, parseClaudeUserLines(data))...)
	}
	resolveConversation(ctx, r, sessionID, out, stderr)
}

// claudeReceipts replays the transcript's queue lines as the FIFO queue Claude Code keeps
// (enqueue pushes, remove takes out the message with the same words, dequeue pops the head,
// popAll empties it), so each queued entry is resolved by the event that takes that message and
// no other. A message is taken by a remove for the reason absorbed_mid_turn or delivered_to_agent,
// or by a dequeue; a remove for any other reason leaves the queue without a take, so the entry is
// left to expire. The replay knows only the queue lines of the tail: a dequeue or popAll is the
// entry's own only when the tail is the whole file (whole) or starts before the entry's moment
// (an enqueue of an older message, still queued, cannot then lie before the tail), and no
// dequeue found the queue empty (it took a message the tail never saw). Otherwise the entry is
// left pending; a remove names its words, so it is safe either way. An entry is matched to its enqueue line by its words and by time, after the
// moment the hook recorded it. The entries with no enqueue line are returned apart.
func claudeReceipts(queued []state.QueuedMessage, events []claudeQueueEvent, whole bool) (out []state.ConversationResolution, noEnqueue []state.QueuedMessage) {
	type item struct {
		sum    string
		at     time.Time
		fate   string
		fateAt time.Time
		used   bool
		// byOrder: the fate came from the queue's order (dequeue, popAll), not from the message's words.
		byOrder bool
		// lost: the replay had missed a message when the fate came.
		lost bool
	}
	lost := false
	var items []*item
	var live []*item
	for _, e := range events {
		switch e.op {
		case "enqueue":
			it := &item{sum: e.sum, at: e.at}
			items = append(items, it)
			live = append(live, it)
		case "remove":
			for i, it := range live {
				if it.sum == e.sum {
					live = append(live[:i:i], live[i+1:]...)
					if e.reason == "absorbed_mid_turn" || e.reason == "delivered_to_agent" {
						it.fate, it.fateAt = state.ConversationReceiptTaken, e.at
					}
					break
				}
			}
		case "dequeue":
			if len(live) == 0 {
				lost = true
				break
			}
			live[0].fate, live[0].fateAt, live[0].byOrder, live[0].lost = state.ConversationReceiptTaken, e.at, true, lost
			live = live[1:]
		case "popAll":
			for _, it := range live {
				it.fate, it.fateAt, it.byOrder, it.lost = state.ConversationReceiptWithdrawn, e.at, true, lost
			}
			live = nil
		}
	}
	for _, q := range queued {
		var match *item
		for _, it := range items {
			d := it.at.Sub(q.At)
			if it.used || it.sum != q.Sum || d < -queueClockSlack || d > queueEnqueueWindow {
				continue
			}
			if match == nil || d < match.at.Sub(q.At) {
				match = it
			}
		}
		if match == nil {
			noEnqueue = append(noEnqueue, q)
			continue
		}
		match.used = true
		if match.byOrder && (match.lost || !(whole || (len(events) > 0 && events[0].at.Before(q.At.Add(-queueClockSlack))))) {
			continue
		}
		if match.fate != "" {
			out = append(out, state.ConversationResolution{For: q.At, Receipt: match.fate, At: match.fateAt})
		}
	}
	return out, noEnqueue
}

// claudeDirectReceipts takes the entries whose words appear as a user line of the transcript
// after the moment they were recorded, one line for one entry.
func claudeDirectReceipts(queued []state.QueuedMessage, lines []claudeUserLine) []state.ConversationResolution {
	var out []state.ConversationResolution
	used := make([]bool, len(lines))
	for _, q := range queued {
		for i, l := range lines {
			if !used[i] && l.sum == q.Sum && !l.at.Before(q.At.Add(-queueClockSlack)) {
				used[i] = true
				out = append(out, state.ConversationResolution{For: q.At, Receipt: state.ConversationReceiptTaken, At: l.at})
				break
			}
		}
	}
	return out
}

// readTranscriptTail reads the last transcriptTailRead bytes of a transcript or rollout, from
// the start of a line. whole says the read began at the start of the file.
func readTranscriptTail(path string) (data []byte, whole bool, err error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, false, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, false, err
	}
	start := max(info.Size()-transcriptTailRead, 0)
	data = make([]byte, info.Size()-start)
	if _, err := f.ReadAt(data, start); err != nil && err != io.EOF {
		return nil, false, err
	}
	if start > 0 {
		// The first line is cut by the read.
		nl := bytes.IndexByte(data, '\n')
		if nl < 0 {
			return nil, false, nil
		}
		data = data[nl+1:]
	}
	return data, start == 0, nil
}

// forEachLine calls fn with each line of data that contains one of the markers.
func forEachLine(data []byte, markers [][]byte, fn func(line []byte)) {
	for len(data) > 0 {
		var line []byte
		if end := bytes.IndexByte(data, '\n'); end >= 0 {
			line, data = data[:end], data[end+1:]
		} else {
			line, data = data, nil
		}
		for _, m := range markers {
			if bytes.Contains(line, m) {
				fn(line)
				break
			}
		}
	}
}

// parseClaudeQueueEvents returns the queue-operation lines of the transcript, in file order. Only
// those lines are decoded.
func parseClaudeQueueEvents(data []byte) []claudeQueueEvent {
	var events []claudeQueueEvent
	forEachLine(data, [][]byte{[]byte(`"queue-operation"`)}, func(line []byte) {
		var l struct {
			Type      string    `json:"type"`
			Operation string    `json:"operation"`
			Reason    string    `json:"reason"`
			Timestamp time.Time `json:"timestamp"`
			Content   string    `json:"content"`
		}
		if json.Unmarshal(line, &l) != nil || l.Type != "queue-operation" || l.Timestamp.IsZero() {
			return
		}
		switch l.Operation {
		case "enqueue", "remove":
			events = append(events, claudeQueueEvent{op: l.Operation, reason: l.Reason, sum: transcriptSum(l.Content), at: l.Timestamp})
		case "dequeue", "popAll":
			events = append(events, claudeQueueEvent{op: l.Operation, at: l.Timestamp})
		}
	})
	return events
}

// parseClaudeUserLines returns the user lines of the transcript that carry typed text, in file
// order. Every tool result is a user line, so this runs only for an entry with no enqueue line.
func parseClaudeUserLines(data []byte) []claudeUserLine {
	var lines []claudeUserLine
	forEachLine(data, [][]byte{[]byte(`"type":"user"`)}, func(line []byte) {
		var l struct {
			Type      string          `json:"type"`
			Timestamp time.Time       `json:"timestamp"`
			Message   json.RawMessage `json:"message"`
		}
		if json.Unmarshal(line, &l) != nil || l.Type != "user" || l.Timestamp.IsZero() {
			return
		}
		if text := claudeUserLineText(l.Message); text != "" {
			lines = append(lines, claudeUserLine{sum: transcriptSum(text), at: l.Timestamp})
		}
	})
	return lines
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
// the user's message turning up there as a UserMessage, after it was recorded, is the agent
// taking it.
func resolveCodexQueued(ctx context.Context, r *HookRunner, sessionID, rolloutPath string, stderr io.Writer) {
	if rolloutPath == "" {
		return
	}
	queued := queuedConversation(r, sessionID)
	if len(queued) == 0 {
		return
	}
	data, _, err := readTranscriptTail(rolloutPath)
	if err != nil {
		fmt.Fprintf(stderr, "questmaster hook codex: read rollout user messages: %v\n", err)
		return
	}
	events := parseCodexUserMessages(data)
	var out []state.ConversationResolution
	used := make([]bool, len(events))
	for _, q := range queued {
		for i, e := range events {
			if !used[i] && e.sum == q.Sum && !e.at.Before(q.At.Add(-queueClockSlack)) {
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

// parseCodexUserMessages returns the user messages of rollout lines, in file order. Codex
// records one as an item_completed event whose item is a UserMessage, or as a user_message event.
func parseCodexUserMessages(data []byte) []codexUserMessage {
	var messages []codexUserMessage
	forEachLine(data, [][]byte{[]byte("UserMessage"), []byte("user_message")}, func(line []byte) {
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
			return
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
		if strings.TrimSpace(text) != "" {
			messages = append(messages, codexUserMessage{sum: transcriptSum(text), at: l.Timestamp})
		}
	})
	return messages
}

// The Pi extension's hooks for a routed message (a card) that did not start a run: it is
// queued when it reached Pi in the middle of a run or a compaction, taken when Pi starts
// its message, and dropped when Pi refused it or the session ended with it waiting (the agent
// will never see it, so the entry goes like a withdrawn one). All carry the card's text as prompt_text. A card that started a run on an idle
// agent needs neither: before_agent_start records it, taken.
const (
	piMessageQueuedAction  = "message_queued"
	piMessageTakenAction   = "message_taken"
	piMessageDroppedAction = "message_dropped"
)

// preparePiMessageReceipt is the Pi event for a message_queued, message_taken or message_dropped hook. It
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
		receipt := state.ConversationReceiptTaken
		if opts.action == piMessageDroppedAction {
			receipt = state.ConversationReceiptWithdrawn
		}
		prepared.after = func() { resolveQueuedByText(opts.ctx, r, sessionID, prompt, receipt, occurredAt, stderr) }
	}
	return prepared
}
