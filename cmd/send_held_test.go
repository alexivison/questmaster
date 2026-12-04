//go:build linux || darwin

package cmd

import (
	"errors"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

const heldWorkerNote = "Nothing was delivered to qm-worker: its pane is not at its prompt (it may be showing a dialog), so nothing was typed into it. Send the message again later."

func TestSendHeldDirectSaysNothingWasDelivered(t *testing.T) {
	t.Setenv("QUESTMASTER_SESSION", "qm-master")
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "/tmp", "master")
	createWorkerManifest(t, store, "qm-worker", "qm-master")
	runner := newSendCaptureRunner("qm-worker")
	runner.screen = sendTrustDialog
	out, errOut := runCmdStreams(t, store, runner, nil, "send", "qm-worker", "hello")
	if !strings.Contains(out, `"delivery": ""`) || !strings.Contains(out, `"note": "`+heldWorkerNote+`"`) {
		t.Fatalf("held send output = %q", out)
	}
	if !strings.Contains(errOut, "warning: "+heldWorkerNote) {
		t.Fatalf("held send stderr = %q", errOut)
	}
	if len(runner.sends) != 0 {
		t.Fatalf("keys typed into a dialog: %v", runner.sends)
	}
	page, err := workerfeed.ReadSince(store.Root(), "qm-master", nil)
	if err != nil || len(page.Entries) != 0 {
		t.Fatalf("held send was logged: %#v, %v", page.Entries, err)
	}
}

func TestSendAtPromptHasNoHeldNote(t *testing.T) {
	t.Setenv("QUESTMASTER_SESSION", "qm-master")
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "/tmp", "master")
	createWorkerManifest(t, store, "qm-worker", "qm-master")
	runner := newSendCaptureRunner("qm-worker")
	out, errOut := runCmdStreams(t, store, runner, nil, "send", "qm-worker", "hello")
	if !strings.Contains(out, `"delivery": "submitted"`) || strings.Contains(out, `"note"`) || strings.Contains(errOut, "warning:") || len(runner.sends) != 1 {
		t.Fatalf("send at the prompt: output %q, stderr %q, keys %v", out, errOut, runner.sends)
	}
}

func TestSendAllNamesTheWorkersHeld(t *testing.T) {
	t.Setenv("QUESTMASTER_SESSION", "qm-master")
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "/tmp", "master")
	createWorkerManifest(t, store, "qm-w1", "qm-master")
	createWorkerManifest(t, store, "qm-w2", "qm-master")
	runner := newSendCaptureRunner("qm-w1", "qm-w2")
	runner.screen = sendTrustDialog
	out, errOut := runCmdStreams(t, store, runner, nil, "send", "all", "hello")
	const note = "Nothing was delivered to qm-w1, qm-w2: their panes are not at their prompt (they may be showing a dialog), so nothing was typed into them. Send the message again later."
	if !strings.Contains(out, `"submitted": 0`) || !strings.Contains(out, `"qm-w1"`) || !strings.Contains(out, `"qm-w2"`) || !strings.Contains(out, `"note": "`+note+`"`) {
		t.Fatalf("held broadcast output = %q", out)
	}
	if !strings.Contains(errOut, "warning: "+note) || len(runner.sends) != 0 {
		t.Fatalf("held broadcast stderr = %q, keys typed = %v", errOut, runner.sends)
	}
}

func TestReportToMasterHeldIsAnError(t *testing.T) {
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "/tmp", "master")
	createWorkerManifest(t, store, "qm-worker", "qm-master")
	runner := newSendCaptureRunner("qm-master")
	router := tmuxroute.New(store, map[string]*tmux.Client{"dev_previous": tmux.NewClient(runner)}, func() string { return "dev_previous" }, nil)

	runner.screen = sendTrustDialog
	if err := reportToMaster(t.Context(), store, router, "qm-worker", "which file?"); !errors.Is(err, errReportHeld) {
		t.Fatalf("held report error = %v, want errReportHeld", err)
	}
	if len(runner.sends) != 0 {
		t.Fatalf("keys typed into a dialog: %v", runner.sends)
	}

	runner.screen = sendPromptScreen
	if err := reportToMaster(t.Context(), store, router, "qm-worker", "which file?"); err != nil {
		t.Fatalf("report at the prompt: %v", err)
	}
	if len(runner.sends) != 1 {
		t.Fatalf("report at the prompt typed %d messages, want 1", len(runner.sends))
	}
}
