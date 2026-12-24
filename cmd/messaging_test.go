//go:build linux || darwin

package cmd

import (
	"context"
	"encoding/json"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// ---------------------------------------------------------------------------
// Helpers for messaging tests
// ---------------------------------------------------------------------------

func createWorkerManifest(t *testing.T, store *state.Store, id, parentID string) {
	t.Helper()
	m := state.Manifest{TmuxServer: "dev_previous",
		SessionID:  id,
		RuntimeDir: state.NewRuntimeDir(store.Root(), id),
		Title:      id,
		Cwd:        "/tmp",
		Agents: []state.AgentManifest{
			{Name: "claude", Role: "agent", CLI: "/usr/bin/claude", Window: 1},
		},
		Extra: map[string]json.RawMessage{
			"parent_session": json.RawMessage(`"` + parentID + `"`),
		},
	}
	if err := store.Create(m); err != nil {
		t.Fatalf("create worker manifest %s: %v", id, err)
	}
	if err := store.AddWorker(parentID, id); err != nil {
		t.Fatalf("add worker %s to %s: %v", id, parentID, err)
	}
}

// livePaneDisplay answers display-message like tmux for one live pane that is
// not in copy mode.
func livePaneDisplay(args []string) string {
	if args[len(args)-1] == "#{pane_id}\t#{pane_dead}" {
		return "%1\t0"
	}
	return "0"
}

// messagingRunner simulates live sessions with idle agent panes.
func messagingRunner(live ...string) *mockRunner {
	liveSet := make(map[string]bool)
	for _, s := range live {
		liveSet[s] = true
	}
	return &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		if len(args) >= 1 && args[0] == "has-session" {
			target := args[len(args)-1]
			if liveSet[exactSession(target)] {
				return "", nil
			}
			return "", &tmux.ExitError{Code: 1}
		}
		if len(args) >= 1 && args[0] == "list-panes" {
			return "1 0 agent", nil
		}
		if len(args) >= 1 && args[0] == "display-message" {
			return livePaneDisplay(args), nil
		}
		if len(args) >= 1 && args[0] == "send-keys" {
			return "", nil
		}
		if len(args) >= 1 && args[0] == "capture-pane" {
			return "⏺ captured output line 1\n⎿ captured output line 2", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}
}

// sendRule is a full-width rule, as Claude draws it around its input box.
var sendRule = strings.Repeat("─", 40)

// sendPromptScreen is an ordinary Claude pane at its prompt: an empty input box between two rules.
var sendPromptScreen = "● Done.\n\n" + sendRule + "\n❯ \n" + sendRule + "\n  ? for shortcuts"

// sendTrustDialog is Claude 2.1.336's workspace-trust prompt for a fresh folder: the
// plain text of a live capture of the pane, with the folder path replaced, as in the
// message package's dialog test.
var sendTrustDialog = sendRule + "\n" +
	" Accessing workspace:\n" +
	"\n" +
	" /tmp/untrusted-folder\n" +
	"\n" +
	" Quick safety check: Is this a project you created or one you trust? (Like your\n" +
	" own code, a well-known open source project, or work from your team). If not,\n" +
	" take a moment to review what's in this folder first.\n" +
	"\n" +
	" Claude Code'll be able to read, edit, and execute files here.\n" +
	"\n" +
	" Security guide\n" +
	"\n" +
	" ❯ No, exit\n" +
	"   Yes, I trust this folder\n" +
	"\n" +
	" Enter to confirm · Esc to cancel"

type sendCaptureRunner struct {
	live  map[string]bool
	sends []string
	// screen is what a keystroke send reads from a pane (capture-pane -e). It starts at
	// an ordinary prompt, where a Claude pane takes text, and shows a typed text in its
	// input box until an Enter submits it.
	screen string
	typed  string
	stuck  bool // no Enter submits
}

func newSendCaptureRunner(live ...string) *sendCaptureRunner {
	liveSet := make(map[string]bool, len(live))
	for _, s := range live {
		liveSet[s] = true
	}
	return &sendCaptureRunner{live: liveSet, screen: sendPromptScreen}
}

func (r *sendCaptureRunner) Run(_ context.Context, args ...string) (string, error) {
	if len(args) >= 1 && args[0] == "has-session" {
		target := args[len(args)-1]
		if r.live[exactSession(target)] {
			return "", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}
	if len(args) >= 1 && args[0] == "list-panes" {
		return "1 0 agent", nil
	}
	if len(args) >= 1 && args[0] == "display-message" {
		if len(args) > 0 && args[len(args)-1] == "#{session_name}" {
			return "", &tmux.ExitError{Code: 1}
		}
		return livePaneDisplay(args), nil
	}
	if len(args) >= 1 && args[0] == "send-keys" {
		if len(args) >= 2 && args[len(args)-1] != "Enter" {
			r.sends = append(r.sends, args[len(args)-1])
			r.typed = args[len(args)-1]
		} else if !r.stuck {
			r.typed = ""
		}
		return "", nil
	}
	if len(args) >= 1 && args[0] == "capture-pane" {
		if slices.Contains(args, "-e") {
			return strings.Replace(r.screen, "❯ \n", "❯ "+r.typed+"\n", 1), nil
		}
		return "captured output", nil
	}
	return "", &tmux.ExitError{Code: 1}
}

// ---------------------------------------------------------------------------
// read command tests
// ---------------------------------------------------------------------------

// createTerminalManifest records a plain terminal: a session with no agent.
func createTerminalManifest(t *testing.T, store *state.Store, id string) {
	t.Helper()
	m := state.Manifest{SessionID: id, TmuxServer: "dev_previous", Title: "shell", Cwd: "/tmp", SessionType: "terminal"}
	if err := store.Create(m); err != nil {
		t.Fatalf("create terminal manifest %s: %v", id, err)
	}
}

// A plain terminal has no worker feed, so read captures its pane.
func TestReadCmd_Success(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createTerminalManifest(t, store, "qm-w1")

	out := runCmd(t, store, messagingRunner("qm-w1"), "session", "read", "qm-w1")
	var got struct {
		SessionID string `json:"session_id"`
		Output    string `json:"output"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("read output is not JSON: %v\n%s", err, out)
	}
	if got.SessionID != "qm-w1" || !strings.Contains(got.Output, "captured output") {
		t.Fatalf("read JSON mismatch: %#v", got)
	}
}

func TestReadCmd_WithLinesFlag(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createTerminalManifest(t, store, "qm-w1")

	out := runCmd(t, store, messagingRunner("qm-w1"), "session", "read", "qm-w1", "--limit", "200")
	var got struct {
		Output string `json:"output"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("read output is not JSON: %v\n%s", err, out)
	}
	if !strings.Contains(got.Output, "captured output") {
		t.Fatalf("read JSON mismatch: %#v", got)
	}
}

// An agent session never reads as its pane: a headless worker's pane is empty.
func TestReadCmd_AgentSessionReadsRecordedActivity(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-w1", "worker1", "/tmp", "")

	out := runCmd(t, store, messagingRunner("qm-w1"), "session", "read", "qm-w1")
	var got struct {
		Output string `json:"output"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("read output is not JSON: %v\n%s", err, out)
	}
	if strings.Contains(got.Output, "captured output") || got.Output != "(no recorded activity)" {
		t.Fatalf("agent read = %q, want the recorded-activity fallback and no pane capture", got.Output)
	}
}

// A worker's thinking is part of what read shows, and --no-thinking leaves it out.
func TestReadCmd_ShowsThinkingUnlessAskedNotTo(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	master := state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-master", Agents: []state.AgentManifest{{Name: "claude", Role: "agent"}}, Workers: []string{"qm-w1"}}
	if err := store.Create(master); err != nil {
		t.Fatal(err)
	}
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	for i, item := range []struct{ kind, text string }{
		{"say", "Reading the config."},
		{"thinking", "the config may be stale"},
		{"message", "Done."},
	} {
		if err := workerfeed.RecordChatEntryAt(store.Root(), "qm-w1", item.kind, item.text, time.Now().Add(time.Duration(i-10)*time.Second)); err != nil {
			t.Fatal(err)
		}
	}

	read := func(args ...string) string {
		t.Helper()
		var got struct {
			Output string `json:"output"`
		}
		out := runCmd(t, store, messagingRunner("qm-w1"), append([]string{"session", "read", "qm-w1"}, args...)...)
		if err := json.Unmarshal([]byte(out), &got); err != nil {
			t.Fatalf("read output is not JSON: %v\n%s", err, out)
		}
		return got.Output
	}
	if shown := read(); !strings.Contains(shown, "[Thinking] the config may be stale") || !strings.Contains(shown, "Done.") {
		t.Fatalf("default read = %q, want the thinking among the entries", shown)
	}
	if hidden := read("--no-thinking"); strings.Contains(hidden, "stale") || !strings.Contains(hidden, "Reading the config.") || !strings.Contains(hidden, "Done.") {
		t.Fatalf("read --no-thinking = %q, want the entries without the thinking", hidden)
	}
}

func TestReadCmd_MissingArgs(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	_, err := runCmdErr(t, store, messagingRunner(), "session", "read")
	if err == nil {
		t.Fatal("expected error for missing args")
	}
}

// ---------------------------------------------------------------------------
// workers command tests
// ---------------------------------------------------------------------------

func TestWorkersCmd_OutputFormat(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "/tmp", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	createWorkerManifest(t, store, "qm-w2", "qm-master")

	out := runCmd(t, store, messagingRunner("qm-w1"), "worker", "ls", "--master", "qm-master")
	var got workersJSONOutput
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("workers output is not JSON: %v\n%s", err, out)
	}
	if len(got.Workers) != 2 {
		t.Fatalf("workers = %#v, want 2", got.Workers)
	}
	if got.Workers[0].SessionID != "qm-w1" || got.Workers[0].Status != "active" {
		t.Fatalf("worker 0 mismatch: %#v", got.Workers[0])
	}
	if got.Workers[1].SessionID != "qm-w2" || got.Workers[1].Status != "stopped" {
		t.Fatalf("worker 1 mismatch: %#v", got.Workers[1])
	}
}

func TestWorkersCmd_JSON(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "/tmp", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")

	out := runCmd(t, store, messagingRunner("qm-w1"), "worker", "ls", "--master", "qm-master")

	var got struct {
		MasterID string `json:"master_id"`
		Workers  []struct {
			SessionID string `json:"session_id"`
			Status    string `json:"status"`
			Title     string `json:"title"`
		} `json:"workers"`
	}
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("workers output is not JSON: %v\n%s", err, out)
	}
	if got.MasterID != "qm-master" {
		t.Fatalf("master_id = %q, want qm-master", got.MasterID)
	}
	if len(got.Workers) != 1 || got.Workers[0].SessionID != "qm-w1" || got.Workers[0].Status != "active" {
		t.Fatalf("workers JSON mismatch: %#v", got.Workers)
	}
}

func TestWorkersCmd_NoWorkers(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "/tmp", "master")

	out := runCmd(t, store, messagingRunner(), "worker", "ls", "--master", "qm-master")
	var got workersJSONOutput
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("workers output is not JSON: %v\n%s", err, out)
	}
	if got.MasterID != "qm-master" || len(got.Workers) != 0 {
		t.Fatalf("workers JSON mismatch: %#v", got)
	}
}

func TestWorkersCmd_MissingArgs(t *testing.T) {
	t.Parallel()
	store := setupStore(t)
	_, err := runCmdErr(t, store, messagingRunner(), "worker", "ls")
	if err == nil {
		t.Fatal("expected error for missing args")
	}
}
