//go:build linux || darwin

package message

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/conversation"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

func TestReportPointer_ReadOrientedPhrasing(t *testing.T) {
	t.Parallel()
	path := "/tmp/qm-report-xyz.md"
	pointer := reportPointer(path, "Status: DONE\nmore")
	if !strings.Contains(pointer, path) {
		t.Fatalf("expected path in pointer, got %q", pointer)
	}
	if strings.Contains(pointer, "Act on them") || strings.Contains(pointer, "follow the instructions") {
		t.Fatalf("report pointer must not be imperative — it is a readout, got %q", pointer)
	}
	if !strings.Contains(pointer, "report") {
		t.Fatalf("expected the pointer to identify itself as a worker report, got %q", pointer)
	}
}

func TestReportPointer_CarriesSanitizedFirstLine(t *testing.T) {
	t.Parallel()
	const path = "/tmp/qm-relay-1.md"
	long := strings.Repeat("é", maxPointerFirstLine+50)
	for _, tc := range []struct {
		name, report, want string
	}{
		{"status line", "Status: DONE\nNot verified: none\nFor master: none", "First line: Status: DONE"},
		{"skips blank lines", "\n  \nStatus: ISSUES\nx", "First line: Status: ISSUES"},
		{"controls and spacing", "Status:\x1b[31m\tDONE\r  now\x00", "First line: Status:[31m DONE now"},
		{"capped", long, "First line: " + strings.Repeat("é", maxPointerFirstLine-1) + "…"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			got := reportPointer(path, tc.report)
			if !strings.HasPrefix(got, "Worker report available at "+path+". ") || !strings.HasSuffix(got, tc.want) {
				t.Fatalf("pointer = %q, want suffix %q", got, tc.want)
			}
			if strings.ContainsAny(got, "\n\r\x1b\x00") {
				t.Fatalf("pointer must stay one clean line: %q", got)
			}
			if got := conversation.Classify(got); got.Kind != conversation.Automated {
				t.Fatalf("pointer classified as %+v", got)
			}
		})
	}
	if got := reportPointer(path, " \n\t"); strings.Contains(got, "First line") {
		t.Fatalf("a blank report has no first line: %q", got)
	}
}

func TestReport_FallbackPointerShowsFirstLineNotPrefix(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	if _, err := svc.Report(t.Context(), "qm-w1", "Status: DONE\nNot verified: none\nFor master: none"); err != nil {
		t.Fatal(err)
	}
	if len(sent) != 1 || !strings.HasPrefix(sent[0], "[WORKER:qm-w1] Worker report available at ") || !strings.HasSuffix(sent[0], " First line: Status: DONE") {
		t.Fatalf("pointer = %v", sent)
	}
	t.Cleanup(func() { os.Remove(relayFilePathFromPointer(t, sent[0])) })
}

// ---------------------------------------------------------------------------
// Report tests
// ---------------------------------------------------------------------------

func TestReport_Success(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	_, err := svc.Report(t.Context(), "qm-w1", "done: fixed the bug")
	if err != nil {
		t.Fatalf("report: %v", err)
	}
	if len(sent) == 0 {
		t.Fatal("expected send-keys call")
	}
	expected := "[WORKER:qm-w1] done: fixed the bug"
	if sent[0] != expected {
		t.Fatalf("expected %q, got %q", expected, sent[0])
	}
}

func TestReport_LogsCappedFeedEntry(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name string
		text string
		want string
	}{
		{name: "plain", text: "done: fixed the bug", want: "done: fixed the bug"},
		{name: "paragraph cap", text: "one\n\ntwo\n\nthree\n\nfour", want: "one\n\ntwo\n\nthree"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := setupStore(t)
			createManifest(t, store, "qm-master", "master", "master")
			createWorkerManifest(t, store, "qm-w1", "qm-master")
			svc := newService(store, idleAndSendRunner(new([]string)))
			if _, err := svc.Report(t.Context(), "qm-w1", tc.text); err != nil {
				t.Fatalf("report: %v", err)
			}
			log, err := os.ReadFile(state.SessionStateLogPath(store.Root(), "qm-w1"))
			if err != nil {
				t.Fatal(err)
			}
			line := strings.TrimSpace(string(log))
			var event state.StateEvent
			if err := json.Unmarshal([]byte(line), &event); err != nil {
				t.Fatalf("decode report event: %v", err)
			}
			entries, _ := event.Fields["chat_entries"].([]interface{})
			if len(entries) != 1 || entries[0].(map[string]interface{})["chat_kind"] != "report" || entries[0].(map[string]interface{})["chat_text"] != tc.want {
				t.Fatalf("report chat fields = %#v, want one report/%q entry", event.Fields, tc.want)
			}
			ss, err := state.LoadSessionStateAt(store.Root(), "qm-w1")
			if err != nil || ss == nil {
				t.Fatalf("load report state = %v, %v", ss, err)
			}
			if got := ss.Panes["agent"].LastChatAt; !got.Equal(event.Ts) {
				t.Fatalf("report LastChatAt = %s, want event timestamp %s", got, event.Ts)
			}
			if pane := ss.Panes["agent"]; pane.LastExchangeKind != "report" || !pane.LastExchangeAt.Equal(event.Ts) {
				t.Fatalf("report exchange = %q at %s, want report at %s", pane.LastExchangeKind, pane.LastExchangeAt, event.Ts)
			}
		})
	}
}

func TestReport_ParentLinkedSessionUsesWorkerPrefix(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-child", "qm-master")
	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	if _, err := svc.Report(t.Context(), "qm-child", "hello"); err != nil {
		t.Fatal(err)
	}
	if len(sent) != 1 || sent[0] != "[WORKER:qm-child] hello" {
		t.Fatalf("worker report payloads = %v", sent)
	}
	if _, err := svc.Report(t.Context(), "qm-child", strings.Repeat("x", LargeMessageThreshold+1)); err != nil {
		t.Fatal(err)
	}
	if len(sent) != 2 || !strings.HasPrefix(sent[1], "[WORKER:qm-child] Worker report available at ") {
		t.Fatalf("worker report pointer = %v", sent)
	}
	path := relayFilePathFromPointer(t, sent[1])
	t.Cleanup(func() { os.Remove(path) })
	content, err := os.ReadFile(path)
	if err != nil || !strings.HasPrefix(string(content), "[WORKER:qm-child] ") {
		t.Fatalf("worker report file = %q, err = %v", content, err)
	}
}

func TestReport_NoParentSession(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-solo", "solo", "")

	svc := newService(store, idleAndSendRunner(new([]string)))
	_, err := svc.Report(t.Context(), "qm-solo", "done")
	if err == nil {
		t.Fatal("expected error for session without parent")
	}
	if !strings.Contains(err.Error(), "parent") {
		t.Fatalf("expected parent-related error, got: %v", err)
	}
}

func TestReport_MasterNotRunning(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			return "", &tmux.ExitError{Code: 1} // master not running
		}
		return "", &tmux.ExitError{Code: 1}
	}}
	svc := newService(store, runner)
	_, err := svc.Report(t.Context(), "qm-w1", "done")
	if err == nil {
		t.Fatal("expected error when master is not running")
	}
	if !strings.Contains(err.Error(), "not running") {
		t.Fatalf("expected 'not running' error, got: %v", err)
	}
}

func TestReport_LargeMessage_UsesFileIndirection(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	long := strings.Repeat("x", LargeMessageThreshold+1)
	_, err := svc.Report(t.Context(), "qm-w1", long)
	if err != nil {
		t.Fatalf("report: %v", err)
	}
	if len(sent) == 0 {
		t.Fatal("expected send-keys call")
	}
	if !strings.HasPrefix(sent[0], "[WORKER:qm-w1] ") {
		t.Fatalf("expected [WORKER:] prefix, got %q", sent[0])
	}
	if strings.Contains(sent[0], "Act on them") || strings.Contains(sent[0], "follow the instructions") {
		t.Fatalf("worker-report pointer must not be imperative, got %q", sent[0])
	}
	if !strings.Contains(sent[0], "qm-relay-") {
		t.Fatalf("expected pointer to the relay file, got %q", sent[0])
	}
}

// ---------------------------------------------------------------------------
// B2: Report file content must include sender prefix
// ---------------------------------------------------------------------------

func TestReport_LargeMessage_FileContentIncludesPrefix(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	long := strings.Repeat("x", LargeMessageThreshold+1)
	_, err := svc.Report(t.Context(), "qm-w1", long)
	if err != nil {
		t.Fatalf("report: %v", err)
	}
	if len(sent) == 0 {
		t.Fatal("expected send-keys call")
	}

	// Extract file path from pointer message. The pointer reads:
	// "[WORKER:qm-w1] Worker report available at <path>. Read it to see the results."
	const marker = " at "
	idx := strings.Index(sent[0], marker)
	if idx < 0 {
		t.Fatalf("could not locate relay path marker in pointer: %q", sent[0])
	}
	tail := sent[0][idx+len(marker):]
	end := strings.Index(tail, ".md")
	if end < 0 {
		t.Fatalf("could not locate relay path end in pointer: %q", sent[0])
	}
	path := tail[:end+3]
	defer os.Remove(path)

	content, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read relay file: %v", err)
	}

	// The file content must include the sender prefix so the receiver knows the sender.
	if !strings.Contains(string(content), "[WORKER:qm-w1]") {
		t.Errorf("relay file must contain sender prefix, got: %s", string(content)[:min(100, len(content))])
	}
}
