package state

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/alexivison/questmaster/internal/conversation"
)

// A session's conversation is what its user and its agent said to each other: the user's own
// words and the agent's final reply of each turn. It lives apart from state.jsonl, in
// conversation.jsonl, as thinking does in thinking.jsonl, so nothing that reads the feed
// (the Worker Log, plates, narration, last_message, attention) can see it, and it has a byte
// cap of its own.
const (
	// ConversationRoleUser and ConversationRoleAgent are the roles of an entry.
	ConversationRoleUser  = "user"
	ConversationRoleAgent = "agent"

	// ConversationEntryRunes bounds one entry: the same as the latest message the agent's
	// state keeps (LastMessageRunes) and a send from the app (32,000).
	ConversationEntryRunes = 32000
	// ConversationLogMaxSize is the rotation threshold of conversation.jsonl; one rolled
	// file is kept. One live and one rolled file together hold the most a read returns
	// (ConversationMaxRunes in at most ConversationMaxEntries entries).
	ConversationLogMaxSize = 1 << 20

	// ConversationDefaultEntries and ConversationMaxEntries bound a read's entries.
	ConversationDefaultEntries = 20
	ConversationMaxEntries     = 50
	// ConversationMaxRunes bounds the text of a read. Older entries drop first; the newest
	// entry is always whole.
	ConversationMaxRunes = 64000
)

// ConversationEntry is one line of conversation.jsonl.
//
// A user entry also carries what the agent has done with it. Queued says the agent was in
// the middle of a turn when the message arrived, so it waited; TakenAt is when the agent
// pulled it into a turn, as the harness showed it. A message that starts a turn on an idle
// agent is taken at once (TakenAt is At). A queued message has no TakenAt until a receipt
// line says so (conversation_receipt.go).
type ConversationEntry struct {
	Role    string    `json:"role"`
	Text    string    `json:"text"`
	At      time.Time `json:"at"`
	Queued  bool      `json:"queued,omitempty"`
	TakenAt time.Time `json:"taken_at,omitzero"`
}

// SessionConversationLogPath returns the conversation.jsonl path for the session.
func SessionConversationLogPath(root, id string) string {
	return filepath.Join(SessionStateDir(root, id), "conversation.jsonl")
}

// CapConversationText is the text an entry keeps: trimmed, line breaks kept (as \n), cut to
// ConversationEntryRunes runes with an ellipsis. The caller redacts credentials first.
func CapConversationText(text string) string {
	text = strings.TrimSpace(strings.ReplaceAll(strings.ReplaceAll(text, "\r\n", "\n"), "\r", "\n"))
	return capRunes(text, ConversationEntryRunes)
}

// RecordConversation is RecordConversationAt for the live state root.
func RecordConversation(ctx context.Context, id string, entry ConversationEntry) error {
	return RecordConversationAt(ctx, StateRoot(), id, entry)
}

// RecordConversationAt appends entry to the session's conversation.jsonl and moves the agent
// pane's ConversationAt forward (to the entry's time, or just past the last one when the
// entry is older), under the state lock. It changes nothing else in the
// state: the entry is no activity, no chat entry and no message. The entry's text is stored
// as given (see CapConversationText), except that a user entry loses the paste wrapper
// Claude Code puts around a paste (conversation.UnwrapPaste); an empty text or an unknown role is refused. A deadline
// on ctx bounds the wait for the lock.
func RecordConversationAt(ctx context.Context, root, id string, entry ConversationEntry) error {
	if !IsValidSessionID(id) {
		return fmt.Errorf("invalid session id: %q", id)
	}
	if root == "" {
		return errors.New("no state root resolved")
	}
	if entry.Role != ConversationRoleUser && entry.Role != ConversationRoleAgent {
		return fmt.Errorf("invalid conversation role %q", entry.Role)
	}
	if entry.Role == ConversationRoleUser {
		entry.Text = conversation.UnwrapPaste(entry.Text)
	}
	if strings.TrimSpace(entry.Text) == "" {
		return errors.New("empty conversation text")
	}
	if entry.At.IsZero() {
		entry.At = time.Now()
	}
	entry.At = entry.At.UTC()
	if entry.Role == ConversationRoleAgent {
		entry.Queued, entry.TakenAt = false, time.Time{}
	} else if !entry.Queued && entry.TakenAt.IsZero() {
		entry.TakenAt = entry.At
	} else if entry.Queued {
		entry.TakenAt = time.Time{}
	}
	recorded := entry
	data, err := json.Marshal(entry)
	if err != nil {
		return fmt.Errorf("encode conversation entry: %w", err)
	}
	return withStateLockContext(ctx, root, id, func() error {
		if err := appendRotatingLineMax(SessionConversationLogPath(root, id), append(data, '\n'), ConversationLogMaxSize); err != nil {
			return err
		}
		// The entry is on disk before the state moves, so a reader that sees the new time finds it.
		ss, err := loadOrResetSessionStateLocked(root, id)
		if err != nil {
			return err
		}
		pane, ok := ss.Panes["agent"]
		if !ok {
			pane = PaneState{Role: "agent"}
		}
		if !entry.At.After(pane.ConversationAt) {
			// An entry recorded out of order still has to move the signal.
			entry.At = pane.ConversationAt.Add(time.Nanosecond)
		}
		pane.ConversationAt = entry.At
		if recorded.Queued {
			pane.ConversationQueued = append(LiveQueuedMessages(pane.ConversationQueued, recorded.At), QueuedMessage{At: recorded.At, Sum: ConversationSum(recorded.Text)})
			if over := len(pane.ConversationQueued) - ConversationQueuedMax; over > 0 {
				pane.ConversationQueued = append([]QueuedMessage(nil), pane.ConversationQueued[over:]...)
			}
		}
		ss.Panes["agent"] = pane
		return writeSessionStateLocked(root, id, ss)
	})
}

// ReadConversationAt returns the newest entries of the session's conversation, oldest
// first: at most limit (ConversationDefaultEntries when limit is not positive, at most
// ConversationMaxEntries), their text at most ConversationMaxRunes runes in all. The newest
// entry is kept whole; older ones drop to fit. truncated says entries were left out. A
// session with no conversation returns none. Malformed lines are skipped.
//
// The files are read from their ends (the live file, then the rolled one), a block at a time,
// and the read stops once the window is full and an entry outside it has been seen, so a long
// log costs what the window does. A receipt is appended after the entry it names (the writer
// records a receipt only for an entry it queued earlier), so the backward read has met every
// receipt that applies to an entry by the time it reaches that entry; the receipts are kept as
// it goes and folded into each entry as it comes. The window is taken from the newest lines in
// append order: an entry stamped older than the lines after it is still ordered by its time,
// but is looked for only until the first line outside the window.
func ReadConversationAt(root, id string, limit int) (entries []ConversationEntry, truncated bool, err error) {
	if !IsValidSessionID(id) {
		return nil, false, fmt.Errorf("invalid session id: %q", id)
	}
	if limit <= 0 {
		limit = ConversationDefaultEntries
	}
	limit = min(limit, ConversationMaxEntries)
	path := SessionConversationLogPath(root, id)
	tail := conversationTail{
		limit:    limit,
		receipts: make(map[int64]conversationReceiptLine),
		seen:     make(map[conversationEntryKey]struct{}),
	}
	// The live file first: a rotation between the two reads then shows the same lines twice
	// (dropped as they come), never loses them.
	for _, p := range []string{path, path + ".1"} {
		done, err := tail.readFile(p)
		if err != nil {
			return nil, false, err
		}
		if done {
			break
		}
	}
	all, start := tail.ordered()
	return all[start:], start > 0, nil
}

type conversationEntryKey struct {
	role, text string
	at         time.Time
}

// conversationTail collects a conversation's entries newest-first, as readFile finds them.
type conversationTail struct {
	limit    int
	receipts map[int64]conversationReceiptLine // by the entry time named; the latest line wins
	seen     map[conversationEntryKey]struct{}
	segments [][]ConversationEntry // one per file read, each newest line first
	last     conversationEntryKey  // the entry read last, the earliest line so far
	count    int
	runes    int
}

// readFile reads one file's lines from its end, a missing file having none. It reports done
// once the window is settled and nothing older can change it.
func (t *conversationTail) readFile(path string) (done bool, err error) {
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	defer f.Close()
	t.segments = append(t.segments, nil)
	segment := len(t.segments) - 1
	err = scanLinesBackward(f, func(raw []byte) bool {
		var line conversationFileLine
		if json.Unmarshal(raw, &line) != nil {
			return true
		}
		if line.Receipt != "" {
			if !line.For.IsZero() {
				if _, later := t.receipts[line.For.UnixNano()]; !later {
					t.receipts[line.For.UnixNano()] = conversationReceiptLine{Role: line.Role, Receipt: line.Receipt, For: line.For, At: line.At}
				}
			}
			return true
		}
		e := line.ConversationEntry
		if e.Text == "" || (e.Role != ConversationRoleUser && e.Role != ConversationRoleAgent) {
			return true
		}
		if e.Role == ConversationRoleUser {
			if r, ok := t.receipts[e.At.UnixNano()]; ok {
				if r.Receipt == ConversationReceiptWithdrawn {
					return true
				}
				if e.TakenAt.IsZero() {
					e.TakenAt = r.At.UTC()
				}
			}
			// Entries recorded before the hook looked through Claude Code's wrappers show clean too:
			// a paste wrapper goes, and a user entry that is no user's words (a cross-session
			// message from a worker or peer) drops.
			if conversation.Classify(e.Text).Kind == conversation.Automated {
				return true
			}
			e.Text = strings.TrimSpace(conversation.UnwrapPaste(e.Text))
		}
		key := conversationEntryKey{e.Role, e.Text, e.At}
		if _, dup := t.seen[key]; dup {
			return true
		}
		t.seen[key] = struct{}{}
		t.segments[segment] = append(t.segments[segment], e)
		t.last = key
		t.count++
		t.runes += utf8.RuneCountInString(e.Text)
		if t.count > t.limit || t.runes > ConversationMaxRunes {
			// The window holds the newest entries; the earliest line read must be outside it.
			all, start := t.ordered()
			for i := 0; i < start; i++ {
				if (conversationEntryKey{all[i].Role, all[i].Text, all[i].At}) == t.last {
					done = true
					return false
				}
			}
		}
		return true
	})
	return done, err
}

// ordered returns what was read ordered by time, and the index of the first of the newest
// entries that fit the limit and the rune total (start > 0 when older entries are left out).
func (t *conversationTail) ordered() (all []ConversationEntry, start int) {
	for _, segment := range t.segments {
		for i := len(segment) - 1; i >= 0; i-- {
			all = append(all, segment[i])
		}
	}
	sort.SliceStable(all, func(i, j int) bool { return all[i].At.Before(all[j].At) })
	runes := 0
	start = len(all)
	for start > 0 && len(all)-start < t.limit {
		n := utf8.RuneCountInString(all[start-1].Text)
		if len(all)-start > 0 && runes+n > ConversationMaxRunes {
			break
		}
		runes += n
		start--
	}
	return all, start
}

// conversationTailBlock is how much of a file one backward step reads.
const conversationTailBlock = 64 << 10

// conversationLineMax is the longest line read: an entry is at most ConversationEntryRunes
// runes of up to 4 bytes, and JSON escaping can widen control characters to 6 bytes. A longer
// line is skipped.
const conversationLineMax = 6*ConversationEntryRunes + 4096

// scanLinesBackward calls fn with each line of f from the last to the first, until fn returns
// false. The line is valid only during the call. A final line with no newline counts as a line.
func scanLinesBackward(f *os.File, fn func(line []byte) bool) error {
	info, err := f.Stat()
	if err != nil {
		return err
	}
	pos := info.Size()
	buf := make([]byte, min(int64(conversationTailBlock), max(pos, 1)))
	var carry []byte  // the end of a line whose start is in a block not read yet
	skipping := false // inside a line longer than conversationLineMax: dropped to its start
	emit := func(head []byte) bool {
		if skipping {
			skipping = false
			carry = nil
			return true
		}
		line := head
		if len(carry) > 0 {
			line = append(head[:len(head):len(head)], carry...)
		}
		carry = nil
		if len(line) == 0 || len(line) > conversationLineMax {
			return true
		}
		return fn(line)
	}
	for pos > 0 {
		n := min(int64(len(buf)), pos)
		pos -= n
		block := buf[:n]
		if _, err := f.ReadAt(block, pos); err != nil {
			return err
		}
		end := len(block)
		for {
			i := bytes.LastIndexByte(block[:end], '\n')
			if i < 0 {
				break
			}
			if !emit(block[i+1 : end]) {
				return nil
			}
			end = i
		}
		if !skipping {
			carry = append(append([]byte(nil), block[:end]...), carry...)
			if len(carry) > conversationLineMax {
				carry, skipping = nil, true
			}
		}
	}
	if !skipping && len(carry) > 0 {
		fn(carry)
	}
	return nil
}
