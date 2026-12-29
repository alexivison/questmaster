package state

import (
	"os"
	"strings"
	"testing"
	"time"
)

func readEntries(t *testing.T, root, id string) []ConversationEntry {
	t.Helper()
	entries, _, err := ReadConversationAt(root, id, 0)
	if err != nil {
		t.Fatal(err)
	}
	return entries
}

func TestIdleUserEntryIsTakenAtOnceAndQueuedOneWaits(t *testing.T) {
	t.Parallel()
	root, id := t.TempDir(), "qm-rcpt"
	ctx := t.Context()
	for _, e := range []ConversationEntry{
		{Role: ConversationRoleUser, Text: "first", At: conversationAt(0)},
		{Role: ConversationRoleAgent, Text: "ok", At: conversationAt(1)},
		{Role: ConversationRoleUser, Text: "second", At: conversationAt(2), Queued: true},
	} {
		if err := RecordConversationAt(ctx, root, id, e); err != nil {
			t.Fatal(err)
		}
	}
	got := readEntries(t, root, id)
	if len(got) != 3 || !got[0].TakenAt.Equal(conversationAt(0)) || got[0].Queued {
		t.Fatalf("idle entry = %+v", got[0])
	}
	if !got[1].TakenAt.IsZero() || got[1].Queued {
		t.Fatalf("agent entry carries a receipt: %+v", got[1])
	}
	if !got[2].Queued || !got[2].TakenAt.IsZero() {
		t.Fatalf("queued entry = %+v", got[2])
	}
	ss, _ := LoadSessionStateAt(root, id)
	if q := ss.Panes["agent"].ConversationQueued; len(q) != 1 || !q[0].At.Equal(conversationAt(2)) || q[0].Sum != ConversationSum("second") {
		t.Fatalf("queued list = %+v", q)
	}
}

func TestResolveTakenFoldsIntoTheEntryAndMovesTheSignal(t *testing.T) {
	t.Parallel()
	root, id := t.TempDir(), "qm-rcpt"
	ctx := t.Context()
	if err := RecordConversationAt(ctx, root, id, ConversationEntry{Role: ConversationRoleUser, Text: "wait", At: conversationAt(0), Queued: true}); err != nil {
		t.Fatal(err)
	}
	if err := ResolveConversationQueued(ctx, root, id, []ConversationResolution{{For: conversationAt(0), Receipt: ConversationReceiptTaken, At: conversationAt(7)}}); err != nil {
		t.Fatal(err)
	}
	got := readEntries(t, root, id)
	if len(got) != 1 || !got[0].Queued || !got[0].TakenAt.Equal(conversationAt(7)) {
		t.Fatalf("entry = %+v", got)
	}
	ss, _ := LoadSessionStateAt(root, id)
	pane := ss.Panes["agent"]
	if len(pane.ConversationQueued) != 0 || !pane.ConversationAt.Equal(conversationAt(7)) {
		t.Fatalf("pane after take = queued %v, at %v", pane.ConversationQueued, pane.ConversationAt)
	}
	// Resolving it again changes nothing: no second line.
	before, _ := os.ReadFile(SessionConversationLogPath(root, id))
	if err := ResolveConversationQueued(ctx, root, id, []ConversationResolution{{For: conversationAt(0), Receipt: ConversationReceiptTaken, At: conversationAt(9)}}); err != nil {
		t.Fatal(err)
	}
	if after, _ := os.ReadFile(SessionConversationLogPath(root, id)); string(after) != string(before) {
		t.Fatal("a resolved entry was resolved again")
	}
}

func TestResolveWithdrawnDropsTheEntry(t *testing.T) {
	t.Parallel()
	root, id := t.TempDir(), "qm-rcpt"
	ctx := t.Context()
	for i, text := range []string{"keep", "pull back"} {
		if err := RecordConversationAt(ctx, root, id, ConversationEntry{Role: ConversationRoleUser, Text: text, At: conversationAt(i), Queued: true}); err != nil {
			t.Fatal(err)
		}
	}
	if err := ResolveConversationQueued(ctx, root, id, []ConversationResolution{{For: conversationAt(1), Receipt: ConversationReceiptWithdrawn, At: conversationAt(3)}}); err != nil {
		t.Fatal(err)
	}
	got := readEntries(t, root, id)
	if len(got) != 1 || got[0].Text != "keep" || !got[0].Queued || !got[0].TakenAt.IsZero() {
		t.Fatalf("entries = %+v", got)
	}
}

func TestQueuedListIsBoundedAndUnknownReceiptsRefused(t *testing.T) {
	t.Parallel()
	root, id := t.TempDir(), "qm-rcpt"
	ctx := t.Context()
	for i := 0; i < ConversationQueuedMax+3; i++ {
		if err := RecordConversationAt(ctx, root, id, ConversationEntry{Role: ConversationRoleUser, Text: strings.Repeat("m", i+1), At: conversationAt(i), Queued: true}); err != nil {
			t.Fatal(err)
		}
	}
	ss, _ := LoadSessionStateAt(root, id)
	q := ss.Panes["agent"].ConversationQueued
	if len(q) != ConversationQueuedMax || !q[0].At.Equal(conversationAt(3)) {
		t.Fatalf("queued list holds %d, first %v", len(q), q[0].At)
	}
	if err := ResolveConversationQueued(ctx, root, id, []ConversationResolution{{For: conversationAt(3), Receipt: "seen"}}); err == nil {
		t.Fatal("an unknown receipt was accepted")
	}
}

func TestReceiptSurvivesRotationOfItsEntry(t *testing.T) {
	t.Parallel()
	root, id := t.TempDir(), "qm-rcpt"
	ctx := t.Context()
	if err := RecordConversationAt(ctx, root, id, ConversationEntry{Role: ConversationRoleUser, Text: "old", At: conversationAt(0), Queued: true}); err != nil {
		t.Fatal(err)
	}
	live := SessionConversationLogPath(root, id)
	// The entry's file rolls; the receipt then lands in the live file.
	if err := os.Rename(live, live+".1"); err != nil {
		t.Fatal(err)
	}
	if err := ResolveConversationQueued(ctx, root, id, []ConversationResolution{{For: conversationAt(0), Receipt: ConversationReceiptTaken, At: conversationAt(2)}}); err != nil {
		t.Fatal(err)
	}
	if got := readEntries(t, root, id); len(got) != 1 || !got[0].TakenAt.Equal(conversationAt(2)) {
		t.Fatalf("entries = %+v", got)
	}
	// A receipt whose entry is gone is ignored.
	if err := os.Remove(live + ".1"); err != nil {
		t.Fatal(err)
	}
	if got := readEntries(t, root, id); len(got) != 0 {
		t.Fatalf("entries = %+v", got)
	}
}

func TestConversationSumIgnoresSpacingAndWrapper(t *testing.T) {
	t.Parallel()
	if ConversationSum("a  b\n c") != ConversationSum(" a b c ") || ConversationSum("a b") == ConversationSum("a c") {
		t.Fatal("ConversationSum does not compare words only")
	}
}

func TestQueuedEntriesExpireOnAppendAndClearOnDemand(t *testing.T) {
	t.Parallel()
	root, id := t.TempDir(), "qm-rcpt"
	ctx := t.Context()
	old := ConversationEntry{Role: ConversationRoleUser, Text: "stuck", At: conversationAt(0), Queued: true}
	if err := RecordConversationAt(ctx, root, id, old); err != nil {
		t.Fatal(err)
	}
	fresh := ConversationEntry{Role: ConversationRoleUser, Text: "fresh", At: old.At.Add(ConversationQueuedTTL + time.Minute), Queued: true}
	if err := RecordConversationAt(ctx, root, id, fresh); err != nil {
		t.Fatal(err)
	}
	ss, _ := LoadSessionStateAt(root, id)
	if q := ss.Panes["agent"].ConversationQueued; len(q) != 1 || q[0].Sum != ConversationSum("fresh") {
		t.Fatalf("queued list = %+v, want only the fresh entry", q)
	}
	if live := LiveQueuedMessages(ss.Panes["agent"].ConversationQueued, fresh.At.Add(ConversationQueuedTTL+time.Second)); len(live) != 0 {
		t.Fatalf("live = %+v, want none past the TTL", live)
	}
	// The expired entry stays in the conversation, still queued and never taken.
	if got := readEntries(t, root, id); len(got) != 2 || !got[0].TakenAt.IsZero() {
		t.Fatalf("entries = %+v", got)
	}
	if err := ClearConversationQueued(ctx, root, id); err != nil {
		t.Fatal(err)
	}
	ss, _ = LoadSessionStateAt(root, id)
	if len(ss.Panes["agent"].ConversationQueued) != 0 {
		t.Fatalf("queued list not cleared: %+v", ss.Panes["agent"].ConversationQueued)
	}
}

func TestWithdrawDropsATakenEntryAndMovesTheSignal(t *testing.T) {
	t.Parallel()
	root, id := t.TempDir(), "qm-rcpt"
	ctx := t.Context()
	for i, e := range []ConversationEntry{
		{Role: ConversationRoleUser, Text: "keep", At: conversationAt(0)},
		{Role: ConversationRoleUser, Text: "stopped", At: conversationAt(1)},
		{Role: ConversationRoleUser, Text: "queued", At: conversationAt(2), Queued: true},
	} {
		if err := RecordConversationAt(ctx, root, id, e); err != nil {
			t.Fatalf("record %d: %v", i, err)
		}
	}
	before, _ := LoadSessionStateAt(root, id)
	if err := WithdrawConversationAt(ctx, root, id, []time.Time{conversationAt(1), conversationAt(2)}); err != nil {
		t.Fatal(err)
	}
	if got := readEntries(t, root, id); len(got) != 1 || got[0].Text != "keep" {
		t.Fatalf("entries = %+v", got)
	}
	after, _ := LoadSessionStateAt(root, id)
	pane := after.Panes["agent"]
	if len(pane.ConversationQueued) != 0 || !pane.ConversationAt.After(before.Panes["agent"].ConversationAt) {
		t.Fatalf("pane = queued %v, at %v", pane.ConversationQueued, pane.ConversationAt)
	}
}
