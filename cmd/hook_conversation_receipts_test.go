package cmd

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// receiptRunner is a conversation runner that keeps the conversation in a real state root, and
// whose agent is working (or not) as the test says.
func receiptRunner(t *testing.T, harness string) (r *HookRunner, root string, working *bool) {
	t.Helper()
	root = t.TempDir()
	r, _, _ = conversationRunner(t, harness, nil)
	working = new(bool)
	r.RecordConversation = func(ctx context.Context, id string, entry state.ConversationEntry) error {
		return state.RecordConversationAt(ctx, root, id, entry)
	}
	r.ResolveConversation = func(ctx context.Context, id string, rs []state.ConversationResolution) error {
		return state.ResolveConversationQueued(ctx, root, id, rs)
	}
	r.ClearConversation = func(ctx context.Context, id string) error {
		return state.ClearConversationQueued(ctx, root, id)
	}
	r.LoadState = func(id string) (*state.SessionState, error) {
		ss, err := state.LoadSessionStateAt(root, id)
		if err != nil {
			return nil, err
		}
		if ss == nil {
			ss = &state.SessionState{SessionID: id, Panes: map[string]state.PaneState{}}
		}
		pane := ss.Panes["agent"]
		pane.State = ""
		if *working {
			pane.State = "working"
		}
		ss.Panes["agent"] = pane
		return ss, nil
	}
	return r, root, working
}

func receiptEntries(t *testing.T, root string) []state.ConversationEntry {
	t.Helper()
	entries, _, err := state.ReadConversationAt(root, "qm-t", 0)
	if err != nil {
		t.Fatal(err)
	}
	return entries
}

// hookNow is the time conversationRunner's hook runner reports for every event.
var hookNow = time.Date(2026, 5, 20, 12, 0, 0, 0, time.UTC)

func queueLine(op string, at time.Time, content string) string {
	reason := ""
	if op == "remove" {
		reason = "absorbed_mid_turn"
	}
	return queueLineReason(op, at, content, reason)
}

func queueLineReason(op string, at time.Time, content, reason string) string {
	line := map[string]any{"type": "queue-operation", "operation": op, "timestamp": at.Format(time.RFC3339Nano), "sessionId": "s"}
	if content != "" {
		line["content"] = content
	}
	if reason != "" {
		line["reason"] = reason
	}
	data, _ := json.Marshal(line)
	return string(data)
}

func userLine(at time.Time, content string) string {
	data, _ := json.Marshal(map[string]any{"type": "user", "timestamp": at.Format(time.RFC3339Nano), "message": map[string]any{"role": "user", "content": content}})
	return string(data)
}

func writeLines(t *testing.T, lines ...string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "transcript.jsonl")
	if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestClaudeReceiptsFollowTheTranscriptQueue(t *testing.T) {
	enq := hookNow.Add(30 * time.Millisecond) // Claude Code writes its line just after the hook runs
	tool := map[string]any{"tool_name": "Bash"}
	cases := []struct {
		name      string
		lines     []string
		wantTaken time.Time // zero: still waiting
		dropped   bool
	}{
		{"nothing yet", []string{queueLine("enqueue", enq, "do more")}, time.Time{}, false},
		{"absorbed mid-turn", []string{queueLine("enqueue", enq, "do more"), queueLine("remove", hookNow.Add(2*time.Second), "do more")}, hookNow.Add(2 * time.Second), false},
		{"ran as its own turn", []string{queueLine("enqueue", enq, "do more"), queueLine("dequeue", hookNow.Add(5*time.Second), ""), userLine(hookNow.Add(5*time.Second), "do more")}, hookNow.Add(5 * time.Second), false},
		{"another message absorbed is not ours", []string{queueLine("enqueue", enq, "do more"), queueLine("remove", hookNow.Add(time.Second), "something else")}, time.Time{}, false},
		{"pulled back", []string{queueLine("enqueue", enq, "do more"), queueLine("popAll", hookNow.Add(3*time.Second), "do more")}, time.Time{}, true},
		{"never queued: the agent was idle", []string{userLine(hookNow.Add(10*time.Millisecond), "do more")}, hookNow.Add(10 * time.Millisecond), false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			r, root, working := receiptRunner(t, "claude")
			*working = true
			runHookWithStdin(r, "claude", "working", "qm-t", map[string]any{"prompt": "do more"})
			*working = false // the recording is done; the entry waits
			path := writeLines(t, tc.lines...)
			runHookWithStdin(r, "claude", "tool_start", "qm-t", map[string]any{"tool_name": tool["tool_name"], "transcript_path": path})
			got := receiptEntries(t, root)
			if tc.dropped {
				if len(got) != 0 {
					t.Fatalf("withdrawn entry still served: %+v", got)
				}
				return
			}
			if len(got) != 1 || !got[0].Queued {
				t.Fatalf("entries = %+v, want one queued entry", got)
			}
			if !got[0].TakenAt.Equal(tc.wantTaken) {
				t.Fatalf("taken at %v, want %v", got[0].TakenAt, tc.wantTaken)
			}
		})
	}
}

func TestClaudePromptOnAnIdleAgentIsTakenAtOnce(t *testing.T) {
	r, root, _ := receiptRunner(t, "claude")
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]any{"prompt": "hello"})
	got := receiptEntries(t, root)
	if len(got) != 1 || got[0].Queued || !got[0].TakenAt.Equal(hookNow) {
		t.Fatalf("entries = %+v", got)
	}
}

func TestClaudeReceiptsReadNoTranscriptWhenNothingIsQueued(t *testing.T) {
	r, _, _ := receiptRunner(t, "claude")
	runHookWithStdin(r, "claude", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": filepath.Join(t.TempDir(), "missing.jsonl")})
	// A missing transcript with nothing queued is no error to report: reaching here is the check.
}

// queueTwo records two user entries while the agent works, one hook run apart in time.
func queueTwo(t *testing.T, r *HookRunner, working *bool, first, second string) {
	t.Helper()
	*working = true
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]any{"prompt": first})
	r.Now = func() time.Time { return hookNow.Add(time.Second) }
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]any{"prompt": second})
	*working = false
}

func takenAt(t *testing.T, root string) map[string]time.Time {
	t.Helper()
	out := map[string]time.Time{}
	for _, e := range receiptEntries(t, root) {
		out[e.Text] = e.TakenAt
	}
	return out
}

func TestClaudeDequeueOfAnotherMessageDoesNotTakeOurs(t *testing.T) {
	// A worker's message W was queued first, then the user's U. The first dequeue pops W only.
	r, root, working := receiptRunner(t, "claude")
	*working = true
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]any{"prompt": "U: the docs too"})
	*working = false
	w := hookNow.Add(-time.Second)
	lines := []string{
		queueLine("enqueue", w, "[WORKER:qm-9] done"),
		queueLine("enqueue", hookNow.Add(30*time.Millisecond), "U: the docs too"),
		queueLine("dequeue", hookNow.Add(2*time.Second), ""),
	}
	runHookWithStdin(r, "claude", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": writeLines(t, lines...)})
	if got := takenAt(t, root); !got["U: the docs too"].IsZero() {
		t.Fatalf("taken by W's dequeue: %v", got)
	}
	lines = append(lines, queueLine("dequeue", hookNow.Add(4*time.Second), ""))
	runHookWithStdin(r, "claude", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": writeLines(t, lines...)})
	if got := takenAt(t, root); !got["U: the docs too"].Equal(hookNow.Add(4 * time.Second)) {
		t.Fatalf("taken at %v, want the second dequeue", got)
	}
}

func TestClaudePopAllAfterAPartialDequeueWithdrawsTheRest(t *testing.T) {
	r, root, working := receiptRunner(t, "claude")
	queueTwo(t, r, working, "first", "second")
	lines := []string{
		queueLine("enqueue", hookNow.Add(30*time.Millisecond), "first"),
		queueLine("enqueue", hookNow.Add(time.Second+30*time.Millisecond), "second"),
		queueLine("dequeue", hookNow.Add(3*time.Second), ""),
		queueLine("popAll", hookNow.Add(4*time.Second), "second"),
	}
	r.Now = func() time.Time { return hookNow.Add(5 * time.Second) }
	runHookWithStdin(r, "claude", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": writeLines(t, lines...)})
	got := takenAt(t, root)
	if len(got) != 1 || !got["first"].Equal(hookNow.Add(3*time.Second)) {
		t.Fatalf("entries = %v, want only first, taken at the dequeue", got)
	}
}

func TestClaudeRemoveCountsAsTakenOnlyForItsKnownReasons(t *testing.T) {
	for reason, taken := range map[string]bool{"absorbed_mid_turn": true, "delivered_to_agent": true, "something_new": false, "": false} {
		t.Run(reason, func(t *testing.T) {
			r, root, working := receiptRunner(t, "claude")
			*working = true
			runHookWithStdin(r, "claude", "working", "qm-t", map[string]any{"prompt": "do more"})
			*working = false
			lines := []string{queueLine("enqueue", hookNow.Add(30*time.Millisecond), "do more"), queueLineReason("remove", hookNow.Add(2*time.Second), "do more", reason)}
			runHookWithStdin(r, "claude", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": writeLines(t, lines...)})
			got := receiptEntries(t, root)
			if len(got) != 1 || got[0].TakenAt.IsZero() == taken {
				t.Fatalf("entries = %+v, taken want %v", got, taken)
			}
		})
	}
}

func TestClaudeRepeatedTextIsNotTakenByAnEarlierLine(t *testing.T) {
	// The user said "continue" a few seconds before and says it again while the agent works: the
	// earlier user line must not take the new entry (the fallback, with no enqueue line yet).
	r, root, working := receiptRunner(t, "claude")
	*working = true
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]any{"prompt": "continue"})
	*working = false
	path := writeLines(t, userLine(hookNow.Add(-4*time.Second), "continue"))
	runHookWithStdin(r, "claude", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": path})
	if got := receiptEntries(t, root); len(got) != 1 || !got[0].TakenAt.IsZero() {
		t.Fatalf("entries = %+v, want still queued", got)
	}
}

func TestCodexRepeatedTextIsNotTakenByAnEarlierMessage(t *testing.T) {
	r, root, working := receiptRunner(t, "codex")
	*working = true
	runHookWithStdin(r, "codex", "working", "qm-t", map[string]any{"prompt": "continue"})
	*working = false
	data, _ := json.Marshal(map[string]any{"type": "event_msg", "timestamp": hookNow.Add(-4 * time.Second).Format(time.RFC3339Nano), "payload": map[string]any{"type": "user_message", "message": "continue"}})
	runHookWithStdin(r, "codex", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": writeLines(t, string(data))})
	if got := receiptEntries(t, root); len(got) != 1 || !got[0].TakenAt.IsZero() {
		t.Fatalf("entries = %+v, want still queued", got)
	}
}

func TestClaudeQueuedEntriesExpireAndReadNoFile(t *testing.T) {
	r, root, working := receiptRunner(t, "claude")
	*working = true
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]any{"prompt": "do more"})
	*working = false
	r.Now = func() time.Time { return hookNow.Add(state.ConversationQueuedTTL + time.Minute) }
	stderr := runHookWithStdin(r, "claude", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": filepath.Join(t.TempDir(), "missing.jsonl")})
	if strings.Contains(stderr, "read transcript") {
		t.Fatalf("an expired entry made the hook read the transcript: %q", stderr)
	}
	// While it is live, the same hook does read (the missing file is reported).
	r.Now = func() time.Time { return hookNow.Add(time.Minute) }
	if stderr = runHookWithStdin(r, "claude", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": filepath.Join(t.TempDir(), "missing.jsonl")}); !strings.Contains(stderr, "read transcript") {
		t.Fatalf("a live entry did not read the transcript: %q", stderr)
	}
	if got := receiptEntries(t, root); len(got) != 1 {
		t.Fatalf("entries = %+v", got)
	}
}

func TestClaudeQueueTailIsOneBoundedRead(t *testing.T) {
	r, root, working := receiptRunner(t, "claude")
	*working = true
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]any{"prompt": "do more"})
	*working = false
	lines := []string{queueLine("enqueue", hookNow.Add(30*time.Millisecond), "do more")}
	pad := strings.Repeat("x", 4096)
	for i := 0; i < 400; i++ { // 1.6 MB of tool output after the enqueue: past the tail
		lines = append(lines, `{"type":"user","timestamp":"`+hookNow.Add(time.Second).Format(time.RFC3339Nano)+`","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"`+pad+`"}]}}`)
	}
	lines = append(lines, queueLine("remove", hookNow.Add(4*time.Second), "do more"))
	runHookWithStdin(r, "claude", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": writeLines(t, lines...)})
	// The enqueue lies beyond the tail and the remove names no entry the tail knows: left queued.
	if got := receiptEntries(t, root); len(got) != 1 || !got[0].TakenAt.IsZero() {
		t.Fatalf("entries = %+v, want still queued", got)
	}
}

// padLines is 1.6 MB of tool results, more than a transcript tail reads.
func padLines() []string {
	pad := strings.Repeat("x", 4096)
	lines := make([]string, 0, 400)
	for i := 0; i < 400; i++ {
		lines = append(lines, `{"type":"user","timestamp":"`+hookNow.Add(-time.Hour).Format(time.RFC3339Nano)+`","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"`+pad+`"}]}}`)
	}
	return lines
}

func TestClaudeDequeueInACutTailIsNotTrusted(t *testing.T) {
	r, root, working := receiptRunner(t, "claude")
	*working = true
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]any{"prompt": "U: the docs too"})
	*working = false
	// W's enqueue lies before the tail: the dequeue may be W's, so U stays pending.
	lines := append([]string{queueLine("enqueue", hookNow.Add(-time.Hour), "[WORKER:qm-9] done")}, padLines()...)
	lines = append(lines,
		queueLine("enqueue", hookNow.Add(30*time.Millisecond), "U: the docs too"),
		queueLine("dequeue", hookNow.Add(2*time.Second), ""))
	runHookWithStdin(r, "claude", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": writeLines(t, lines...)})
	if got := takenAt(t, root)["U: the docs too"]; !got.IsZero() {
		t.Fatalf("taken at %v by a dequeue the tail cannot attribute", got)
	}
}

func TestClaudeDequeueOnAnEmptyReplayIsNotTrusted(t *testing.T) {
	// The tail begins inside the queue's history: a dequeue pops a message it never saw enqueued.
	r, root, working := receiptRunner(t, "claude")
	*working = true
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]any{"prompt": "U: the docs too"})
	*working = false
	lines := append(padLines(),
		queueLine("dequeue", hookNow.Add(-time.Second), ""),
		queueLine("enqueue", hookNow.Add(30*time.Millisecond), "U: the docs too"),
		queueLine("dequeue", hookNow.Add(2*time.Second), ""))
	runHookWithStdin(r, "claude", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": writeLines(t, lines...)})
	if got := takenAt(t, root)["U: the docs too"]; !got.IsZero() {
		t.Fatalf("taken at %v", got)
	}
}

func TestClaudeDequeueIsTrustedWhenTheTailReachesBackPastTheEntry(t *testing.T) {
	r, root, working := receiptRunner(t, "claude")
	*working = true
	runHookWithStdin(r, "claude", "working", "qm-t", map[string]any{"prompt": "U: the docs too"})
	*working = false
	// The tail's first queue line is older than the entry by more than the slack, and the queue is whole from there.
	lines := []string{queueLine("enqueue", hookNow.Add(-time.Hour), "old"), queueLine("dequeue", hookNow.Add(-time.Hour+time.Second), "")}
	small := writeLines(t, append(lines,
		queueLine("enqueue", hookNow.Add(30*time.Millisecond), "U: the docs too"),
		queueLine("dequeue", hookNow.Add(2*time.Second), ""))...)
	runHookWithStdin(r, "claude", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": small})
	if got := takenAt(t, root)["U: the docs too"]; !got.Equal(hookNow.Add(2 * time.Second)) {
		t.Fatalf("taken at %v", got)
	}
}

func TestQueuedEntriesClearWhenTheConversationEnds(t *testing.T) {
	for _, tc := range []struct {
		name, action string
		payload      map[string]any
		cleared      bool
	}{
		{"session start", "starting", map[string]any{"source": "startup"}, true},
		{"session resume", "starting", map[string]any{"source": "resume"}, true},
		{"compaction keeps the queue", "starting", map[string]any{"source": "compact"}, false},
		{"stop", "stopped", map[string]any{}, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r, root, working := receiptRunner(t, "claude")
			*working = true
			runHookWithStdin(r, "claude", "working", "qm-t", map[string]any{"prompt": "do more"})
			*working = false
			runHookWithStdin(r, "claude", tc.action, "qm-t", tc.payload)
			ss, err := state.LoadSessionStateAt(root, "qm-t")
			if err != nil || ss == nil {
				t.Fatalf("state: %v %v", ss, err)
			}
			if left := len(ss.Panes["agent"].ConversationQueued); (left == 0) != tc.cleared {
				t.Fatalf("queued entries left = %d, cleared want %v", left, tc.cleared)
			}
		})
	}
}

func TestCodexReceiptComesFromTheRolloutUserMessage(t *testing.T) {
	r, root, working := receiptRunner(t, "codex")
	*working = true
	runHookWithStdin(r, "codex", "working", "qm-t", map[string]any{"prompt": "also the docs"})
	*working = false
	item := func(at time.Time, text string) string {
		data, _ := json.Marshal(map[string]any{"type": "event_msg", "timestamp": at.Format(time.RFC3339Nano), "payload": map[string]any{
			"type": "item_completed", "item": map[string]any{"type": "UserMessage", "content": []map[string]any{{"type": "Text", "text": text}}},
		}})
		return string(data)
	}
	path := writeLines(t, item(hookNow.Add(time.Second), "an earlier message"))
	runHookWithStdin(r, "codex", "tool_start", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": path})
	if got := receiptEntries(t, root); len(got) != 1 || !got[0].Queued || !got[0].TakenAt.IsZero() {
		t.Fatalf("before the take: %+v", got)
	}
	path = writeLines(t, item(hookNow.Add(time.Second), "an earlier message"), item(hookNow.Add(3*time.Second), "also the docs"))
	runHookWithStdin(r, "codex", "tool_end", "qm-t", map[string]any{"tool_name": "Bash", "transcript_path": path})
	if got := receiptEntries(t, root); len(got) != 1 || !got[0].TakenAt.Equal(hookNow.Add(3*time.Second)) {
		t.Fatalf("after the take: %+v", got)
	}
}

func TestPiQueuedAndTakenMessages(t *testing.T) {
	r, root, _ := receiptRunner(t, "pi")
	// A card steered into a running run: the extension reports it queued, then taken.
	runHookWithStdin(r, "pi", "message_queued", "qm-t", map[string]any{"prompt_text": "and the tests"})
	got := receiptEntries(t, root)
	if len(got) != 1 || !got[0].Queued || !got[0].TakenAt.IsZero() || got[0].Text != "and the tests" {
		t.Fatalf("after message_queued: %+v", got)
	}
	runHookWithStdin(r, "pi", "message_taken", "qm-t", map[string]any{"prompt_text": "and the tests"})
	if got = receiptEntries(t, root); len(got) != 1 || got[0].TakenAt.IsZero() {
		t.Fatalf("after message_taken: %+v", got)
	}
	// A card that is not the user's (a worker report) is recorded as nothing.
	runHookWithStdin(r, "pi", "message_queued", "qm-t", map[string]any{"prompt_text": "[WORKER:qm-9] done"})
	runHookWithStdin(r, "pi", "message_taken", "qm-t", map[string]any{"prompt_text": "[WORKER:qm-9] done"})
	if got = receiptEntries(t, root); len(got) != 1 {
		t.Fatalf("entries = %+v", got)
	}
}

func TestPiDroppedMessageWithdrawsTheEntry(t *testing.T) {
	r, root, _ := receiptRunner(t, "pi")
	runHookWithStdin(r, "pi", "message_queued", "qm-t", map[string]any{"prompt_text": "and the tests"})
	runHookWithStdin(r, "pi", "message_dropped", "qm-t", map[string]any{"prompt_text": "and the tests"})
	if got := receiptEntries(t, root); len(got) != 0 {
		t.Fatalf("a dropped message is still served: %+v", got)
	}
}

func TestPiRunStartedByAWaitingCardRecordsNothingMore(t *testing.T) {
	r, root, _ := receiptRunner(t, "pi")
	runHookWithStdin(r, "pi", "message_queued", "qm-t", map[string]any{"prompt_text": "and the tests"})
	runHookWithStdin(r, "pi", "before_agent_start", "qm-t", map[string]any{"prompt_text": "and the tests", "card_waiting": true})
	runHookWithStdin(r, "pi", "message_taken", "qm-t", map[string]any{"prompt_text": "and the tests"})
	if got := receiptEntries(t, root); len(got) != 1 || got[0].TakenAt.IsZero() {
		t.Fatalf("entries = %+v, want one taken entry", got)
	}
}
