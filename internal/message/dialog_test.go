//go:build linux || darwin

package message

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// trustDialog is Claude 2.1.336's workspace-trust prompt for a fresh folder, with
// "No, exit" selected: the plain text of a live capture of the pane, with the folder
// path replaced.
var trustDialog = promptRule + "\n" +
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

// claudePane is one Claude pane with no session record, as a TUI in a dialog is: it
// has no native inbox, so a send takes the keystroke fallback. capture-pane shows
// screen, with what box holds, or fails with screenErr, and the text and Enter a send
// types are recorded.
type claudePane struct {
	box       fakeBox
	screen    string
	screenErr error
	text      []string
	enters    int
	// pastes are the texts loaded into tmux buffers (load-buffer, from stdin), in order;
	// pasted are the paste-buffer commands, and deleted the delete-buffer ones.
	pastes  []string
	loaded  [][]string
	pasted  [][]string
	deleted [][]string
	// pasteErr fails the paste-buffer command.
	pasteErr error
	// screenTargets are the targets the screen was read from. A send reads the pane
	// it types into, by its ID.
	screenTargets []string
}

func (p *claudePane) runner() tmux.Runner {
	return &mockRunner{input: func(stdin string, args []string) {
		if args[0] == "load-buffer" {
			p.pastes = append(p.pastes, stdin)
			p.box.paste(stdin)
			p.loaded = append(p.loaded, args)
		}
	}, fn: func(_ context.Context, args ...string) (string, error) {
		p.box.see(args)
		switch args[0] {
		case "load-buffer":
			return "", nil
		case "paste-buffer":
			p.pasted = append(p.pasted, args)
			return "", p.pasteErr
		case "delete-buffer":
			p.deleted = append(p.deleted, args)
			return "", nil
		case "has-session":
			return "", nil
		case "list-panes":
			return "1 0 agent", nil
		case "list-clients":
			return "", nil
		case "display-message":
			return livePaneDisplay(args), nil
		case "capture-pane":
			p.screenTargets = append(p.screenTargets, args[2])
			return p.box.draw(p.screen), p.screenErr
		case "send-keys":
			if args[len(args)-1] == "Enter" {
				p.enters++
				return "", nil
			}
			for i, a := range args {
				if a == "-l" && i+2 < len(args) {
					p.text = append(p.text, args[i+2])
				}
			}
			return "", nil
		}
		return "", &tmux.ExitError{Code: 1}
	}}
}

// paneService routes every session in store to the one pane.
func paneService(store *state.Store, pane *claudePane) *Service {
	router := tmuxroute.New(store, map[string]*tmux.Client{"dev_previous": tmux.NewClient(pane.runner())}, func() string { return "dev_previous" }, nil)
	return NewServiceWithRouter(store, router)
}

// writeClaudeActivity records a session's agent pane as activity, which an alert
// waits for (idle or done) before it is sent.
func writeClaudeActivity(t *testing.T, store *state.Store, id, activity string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(state.SessionStatePath(store.Root(), id)), 0o700); err != nil {
		t.Fatal(err)
	}
	data, err := json.Marshal(state.SessionState{SessionID: id, Panes: map[string]state.PaneState{
		agentRole: {Role: agentRole, Agent: "claude", State: activity},
	}})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(state.SessionStatePath(store.Root(), id), data, 0o600); err != nil {
		t.Fatal(err)
	}
}

// createJumpedWorker makes a Claude TUI worker under a master, as a jump leaves one.
func createJumpedWorker(t *testing.T, store *state.Store) {
	t.Helper()
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-jumped", "qm-master")
	if err := store.Update("qm-jumped", func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
		t.Fatal(err)
	}
}

// requireNoKeys fails when the pane was typed into at all.
func requireNoKeys(t *testing.T, pane *claudePane) {
	t.Helper()
	if len(pane.text) != 0 || pane.enters != 0 || len(pane.pastes) != 0 || len(pane.pasted) != 0 {
		t.Fatalf("keys typed into a pane not at its prompt: text %q, pastes %q, enter %d", pane.text, pane.pastes, pane.enters)
	}
}

func TestClaudeKeystrokeFallbackTypesOnlyAtThePrompt(t *testing.T) {
	permissionDialog := promptRule + "\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n" + promptRule + "\n  Esc to cancel"
	for _, tc := range []struct {
		name   string
		screen string
		want   Delivery
	}{
		{"workspace-trust dialog", trustDialog, ""},
		{"permission dialog between the rules", permissionDialog, ""},
		{"typed text in the input box", strings.Replace(idleClaudePrompt, "❯ \n", "❯ fix the parser\n", 1), ""},
		{"no input box yet", "● Claude Code is starting\n", ""},
		{"ordinary prompt", idleClaudePrompt, DeliverySubmitted},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
			store := setupStore(t)
			createJumpedWorker(t, store)
			pane := &claudePane{screen: tc.screen}
			delivery, err := paneService(store, pane).Relay(t.Context(), "qm-jumped", "hello")
			if err != nil {
				t.Fatalf("relay: %v", err)
			}
			if delivery.Delivery != tc.want {
				t.Fatalf("delivery = %q, want %q", delivery, tc.want)
			}
			if len(pane.screenTargets) == 0 || slices.ContainsFunc(pane.screenTargets, func(target string) bool { return target != "%1" }) {
				t.Fatalf("screen read from %q, want only pane %%1", pane.screenTargets)
			}
			if tc.want == "" {
				requireNoKeys(t, pane)
				return
			}
			if len(pane.text) != 1 || pane.text[0] != "[FROM:external] hello" || pane.enters != 1 {
				t.Fatalf("typed text %q, enter %d", pane.text, pane.enters)
			}
		})
	}
}

func TestClaudeHeldSendIsDeliveredOnceThePaneLeavesTheDialog(t *testing.T) {
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createJumpedWorker(t, store)
	pane := &claudePane{screen: trustDialog}
	svc := paneService(store, pane)

	delivery, err := svc.Relay(t.Context(), "qm-jumped", "hello")
	if err != nil || delivery.Delivery != "" {
		t.Fatalf("relay into the dialog = %q, %v; want held", delivery, err)
	}
	requireNoKeys(t, pane)

	// Once the pane is at its prompt, a send goes through as an ordinary one.
	pane.screen = idleClaudePrompt
	delivery, err = svc.Relay(t.Context(), "qm-jumped", "hello")
	if err != nil || delivery.Delivery != DeliverySubmitted {
		t.Fatalf("relay after the dialog = %q, %v; want submitted", delivery, err)
	}
	if len(pane.text) != 1 || pane.text[0] != "[FROM:external] hello" || pane.enters != 1 {
		t.Fatalf("typed text %q, enter %d", pane.text, pane.enters)
	}
}

func TestClaudeTrustDialogHoldsAnAlertUntilThePaneLeavesIt(t *testing.T) {
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	writeClaudeActivity(t, store, "qm-master", "idle")
	pane := &claudePane{screen: trustDialog}
	svc := paneService(store, pane)
	const alert = "[PR owner/repo#12] activity"

	delivery, err := svc.Notify(t.Context(), "qm-master", alert)
	if err != nil || delivery != "" {
		t.Fatalf("alert into the dialog = %q, %v; want held", delivery, err)
	}
	requireNoKeys(t, pane)

	pane.screen = idleClaudePrompt
	delivery, err = svc.Notify(t.Context(), "qm-master", alert)
	if err != nil || delivery != DeliverySubmitted {
		t.Fatalf("alert after the dialog = %q, %v; want submitted", delivery, err)
	}
	if len(pane.text) != 1 || pane.text[0] != alert || pane.enters != 1 {
		t.Fatalf("typed text %q, enter %d", pane.text, pane.enters)
	}
}

func TestClaudeUnreadableScreenTypesNothing(t *testing.T) {
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createJumpedWorker(t, store)
	pane := &claudePane{screenErr: &tmux.ExitError{Code: 1}}

	delivery, err := paneService(store, pane).Relay(t.Context(), "qm-jumped", "hello")
	if err == nil || delivery.Delivery != "" {
		t.Fatalf("relay with an unreadable screen = %q, %v; want an error and no delivery", delivery, err)
	}
	requireNoKeys(t, pane)
}

func TestHeldInstructionIsLoggedOnlyWhenItIsSent(t *testing.T) {
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-worker", "qm-master")
	pane := &claudePane{screen: trustDialog}
	svc := paneService(store, pane)
	instructions := func() int {
		t.Helper()
		page, err := workerfeed.ReadSince(store.Root(), "qm-master", nil)
		if err != nil {
			t.Fatalf("read feed: %v", err)
		}
		n := 0
		for _, entry := range page.Entries {
			if entry.Kind == "instructions" {
				n++
			}
		}
		return n
	}

	delivery, err := svc.RelayFrom(t.Context(), "qm-master", "qm-worker", "start with the failing test")
	if err != nil || delivery.Delivery != "" || instructions() != 0 {
		t.Fatalf("instruction into the dialog = %q, %v, logged %d; want held and not logged", delivery, err, instructions())
	}

	pane.screen = idleClaudePrompt
	delivery, err = svc.RelayFrom(t.Context(), "qm-master", "qm-worker", "start with the failing test")
	if err != nil || delivery.Delivery != DeliverySubmitted || instructions() != 1 {
		t.Fatalf("instruction after the dialog = %q, %v, logged %d; want submitted and logged once", delivery, err, instructions())
	}
}

func TestClaudeBroadcastNamesTheWorkersHeld(t *testing.T) {
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	createWorkerManifest(t, store, "qm-w2", "qm-master")
	pane := &claudePane{screen: trustDialog}

	result, err := paneService(store, pane).BroadcastFrom(t.Context(), "qm-master", "qm-master", "hello")
	if err != nil {
		t.Fatalf("broadcast: %v", err)
	}
	if result.Accepted != 0 || result.Submitted != 0 || !slices.Equal(result.Held, []string{"qm-w1", "qm-w2"}) {
		t.Fatalf("broadcast into the dialog = %+v; want both workers held", result)
	}
	requireNoKeys(t, pane)
}
