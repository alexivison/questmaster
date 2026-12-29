package state

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"
)

// A user entry of the conversation is a message the agent may not have taken yet: it
// arrived while the agent was in the middle of a turn, so the harness queued it. The entry
// is recorded then with Queued set, and what happens to it later is a receipt: a line of
// conversation.jsonl of its own (the file is append-only) that names the entry by its time.
// The reader folds the receipts into the entries it serves (conversationTail).
const (
	// ConversationReceiptTaken says the agent pulled the queued message into a turn.
	ConversationReceiptTaken = "taken"
	// ConversationReceiptWithdrawn says the user pulled the queued message back (Claude
	// Code's Up key), or a pause handed it back to the user: the agent will not see it, so
	// the reader drops the entry.
	ConversationReceiptWithdrawn = "withdrawn"

	// ConversationQueuedMax bounds the queued messages the pane state tracks; the oldest
	// beyond it are forgotten and stay queued.
	ConversationQueuedMax = 8
	// ConversationQueuedTTL is how long a queued message is waited for. Past it the entry is
	// forgotten (it stays queued in the conversation): an agent that exited, was cleared or
	// never showed the take would otherwise make every hook look for it for ever.
	ConversationQueuedTTL = 30 * time.Minute
)

// LiveQueuedMessages returns the queued messages that are still waited for at now.
func LiveQueuedMessages(queued []QueuedMessage, now time.Time) []QueuedMessage {
	var live []QueuedMessage
	for _, q := range queued {
		if now.Sub(q.At) <= ConversationQueuedTTL {
			live = append(live, q)
		}
	}
	return live
}

// ClearConversationQueued forgets the session's queued messages: the agent's conversation
// ended (a restart, /clear, resume or exit), so nothing is waited for. The entries stay in
// the conversation as they were.
func ClearConversationQueued(ctx context.Context, root, id string) error {
	if !IsValidSessionID(id) {
		return fmt.Errorf("invalid session id: %q", id)
	}
	if root == "" {
		return errors.New("no state root resolved")
	}
	return withStateLockContext(ctx, root, id, func() error {
		ss, err := loadOrResetSessionStateLocked(root, id)
		if err != nil {
			return err
		}
		pane, ok := ss.Panes["agent"]
		if !ok || len(pane.ConversationQueued) == 0 {
			return nil
		}
		pane.ConversationQueued = nil
		ss.Panes["agent"] = pane
		return writeSessionStateLocked(root, id, ss)
	})
}

// QueuedMessage is a user entry still waiting in the agent's queue: its time (the entry's
// identity) and the ConversationSum of its text, which a harness's later receipt is
// matched by.
type QueuedMessage struct {
	At  time.Time `json:"at"`
	Sum string    `json:"sum"`
}

// ConversationResolution is the end of a queued message: Receipt (taken or withdrawn) for
// the entry recorded at For, as the harness showed it at At.
type ConversationResolution struct {
	For     time.Time
	Receipt string
	At      time.Time
}

// conversationReceiptLine is the line that resolves an entry.
type conversationReceiptLine struct {
	Role    string    `json:"role"`
	Receipt string    `json:"receipt"`
	For     time.Time `json:"for"`
	At      time.Time `json:"at"`
}

// conversationFileLine is a line of conversation.jsonl as it is read: an entry, or a receipt
// (Receipt set) that resolves one.
type conversationFileLine struct {
	ConversationEntry
	Receipt string    `json:"receipt"`
	For     time.Time `json:"for"`
}

// ConversationSum identifies a message's text across the forms the harnesses show it in: a
// paste wrapper and the spacing between words do not change it.
func ConversationSum(text string) string {
	sum := sha256.Sum256([]byte(strings.Join(strings.Fields(text), " ")))
	return hex.EncodeToString(sum[:8])
}

// ResolveConversationQueued writes a receipt line for each resolution whose entry is still
// queued in the pane state, removes it from the queue and moves ConversationAt forward, so a
// client reads again. A resolution for an entry that is not queued (resolved already, or
// forgotten) is skipped. Nothing else in the state changes.
func ResolveConversationQueued(ctx context.Context, root, id string, resolutions []ConversationResolution) error {
	if !IsValidSessionID(id) {
		return fmt.Errorf("invalid session id: %q", id)
	}
	if root == "" {
		return errors.New("no state root resolved")
	}
	if len(resolutions) == 0 {
		return nil
	}
	return withStateLockContext(ctx, root, id, func() error {
		ss, err := loadOrResetSessionStateLocked(root, id)
		if err != nil {
			return err
		}
		pane, ok := ss.Panes["agent"]
		if !ok || len(pane.ConversationQueued) == 0 {
			return nil
		}
		changed := false
		for _, r := range resolutions {
			if r.Receipt != ConversationReceiptTaken && r.Receipt != ConversationReceiptWithdrawn {
				return fmt.Errorf("invalid conversation receipt %q", r.Receipt)
			}
			index := -1
			for i, q := range pane.ConversationQueued {
				if q.At.Equal(r.For) {
					index = i
					break
				}
			}
			if index < 0 {
				continue
			}
			at := r.At.UTC()
			if at.IsZero() {
				at = time.Now().UTC()
			}
			data, err := json.Marshal(conversationReceiptLine{Role: ConversationRoleUser, Receipt: r.Receipt, For: r.For.UTC(), At: at})
			if err != nil {
				return fmt.Errorf("encode conversation receipt: %w", err)
			}
			if err := appendRotatingLineMax(SessionConversationLogPath(root, id), append(data, '\n'), ConversationLogMaxSize); err != nil {
				return err
			}
			pane.ConversationQueued = append(pane.ConversationQueued[:index:index], pane.ConversationQueued[index+1:]...)
			if !at.After(pane.ConversationAt) {
				at = pane.ConversationAt.Add(time.Nanosecond)
			}
			pane.ConversationAt = at
			changed = true
		}
		if !changed {
			return nil
		}
		ss.Panes["agent"] = pane
		return writeSessionStateLocked(root, id, ss)
	})
}

// WithdrawConversationAt writes a withdrawn receipt for each user entry recorded at ats
// and moves ConversationAt forward, so a client reads again without them. It is for a
// message the agent took and then dropped from its conversation: a pause before Claude
// answered hands the prompt back to the user.
func WithdrawConversationAt(ctx context.Context, root, id string, ats []time.Time) error {
	if !IsValidSessionID(id) {
		return fmt.Errorf("invalid session id: %q", id)
	}
	if root == "" {
		return errors.New("no state root resolved")
	}
	if len(ats) == 0 {
		return nil
	}
	return withStateLockContext(ctx, root, id, func() error {
		ss, err := loadOrResetSessionStateLocked(root, id)
		if err != nil {
			return err
		}
		pane, ok := ss.Panes["agent"]
		if !ok {
			pane = PaneState{Role: "agent"}
		}
		now := time.Now().UTC()
		for _, at := range ats {
			data, err := json.Marshal(conversationReceiptLine{Role: ConversationRoleUser, Receipt: ConversationReceiptWithdrawn, For: at.UTC(), At: now})
			if err != nil {
				return fmt.Errorf("encode conversation receipt: %w", err)
			}
			if err := appendRotatingLineMax(SessionConversationLogPath(root, id), append(data, '\n'), ConversationLogMaxSize); err != nil {
				return err
			}
			pane.ConversationQueued = slices.DeleteFunc(pane.ConversationQueued, func(q QueuedMessage) bool { return q.At.Equal(at) })
		}
		if !now.After(pane.ConversationAt) {
			now = pane.ConversationAt.Add(time.Nanosecond)
		}
		pane.ConversationAt = now
		ss.Panes["agent"] = pane
		return writeSessionStateLocked(root, id, ss)
	})
}
