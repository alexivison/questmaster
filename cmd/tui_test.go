//go:build linux || darwin

package cmd

import (
	"context"
	"encoding/json"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

func TestTUICmdIsIdempotentForATUIWorker(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-tui-worker", "worker", t.TempDir(), "worker")
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		t.Errorf("a TUI worker needs no tmux call, got %v", args)
		return "", nil
	}}
	out := runCmd(t, store, runner, "worker", "tui", "qm-tui-worker")
	var result struct {
		SessionID string `json:"session_id"`
		Mode      string `json:"mode"`
		Switched  bool   `json:"switched"`
	}
	if err := json.Unmarshal([]byte(out), &result); err != nil {
		t.Fatalf("decode %q: %v", out, err)
	}
	if result.SessionID != "qm-tui-worker" || result.Mode != state.ModeTUI || result.Switched {
		t.Fatalf("result = %+v", result)
	}
	if strings.Contains(out, "switched") {
		t.Fatalf("an unswitched result should omit the key: %s", out)
	}
}

func TestTUICmdRefusesPlainTerminalsAndUnknownSessions(t *testing.T) {
	store := setupStore(t)
	if err := store.Create(state.Manifest{SessionID: "qm-plain", TmuxServer: "dev_previous", Cwd: t.TempDir()}); err != nil {
		t.Fatal(err)
	}
	runner := &mockRunner{fn: func(context.Context, ...string) (string, error) { return "", nil }}
	if _, err := runCmdErr(t, store, runner, "worker", "tui", "qm-plain"); err == nil || !strings.Contains(err.Error(), "no agent") {
		t.Fatalf("plain terminal: err = %v", err)
	}
	if _, err := runCmdErr(t, store, runner, "worker", "tui", "qm-missing"); err == nil {
		t.Fatal("an unknown session was accepted")
	}
	if _, err := runCmdErr(t, store, runner, "worker", "tui"); err == nil {
		t.Fatal("tui without a session was accepted")
	}
}

func TestHiddenClaudeLauncherNeedsAManagedSession(t *testing.T) {
	t.Setenv(state.SessionEnv, "")
	store := setupStore(t)
	runner := &mockRunner{fn: func(context.Context, ...string) (string, error) { return "", nil }}
	_, err := runCmdErr(t, store, runner, "agent", "claude", "--binary", "/bin/sh", "--", "--model", "haiku")
	if err == nil || !strings.Contains(err.Error(), "managed session") {
		t.Fatalf("err = %v, want a refusal outside a managed session", err)
	}
}

func TestHiddenCodexHeadlessLauncherNeedsAManagedSession(t *testing.T) {
	t.Setenv(state.SessionEnv, "")
	store := setupStore(t)
	runner := &mockRunner{fn: func(context.Context, ...string) (string, error) { return "", nil }}
	_, err := runCmdErr(t, store, runner, "agent", "codex", "--headless", "--resume", "thread-1", "--prompt", "go", "--binary", "/bin/sh", "--config", `model="x"`, "--")
	if err == nil || !strings.Contains(err.Error(), "managed session") {
		t.Fatalf("err = %v, want a refusal outside a managed session", err)
	}
}

func TestHeadlessCmdRefusesWhatIsNotATUIWorker(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-a-master", "master", t.TempDir(), "master")
	headlessWorker := state.Manifest{SessionID: "qm-headless-worker", TmuxServer: "dev_previous", Cwd: t.TempDir(),
		Agents: []state.AgentManifest{{Name: "claude", Role: "agent", Mode: state.ModeHeadless}}}
	headlessWorker.SetExtra("parent_session", "qm-a-master")
	if err := store.Create(headlessWorker); err != nil {
		t.Fatal(err)
	}
	if err := store.Create(state.Manifest{SessionID: "qm-plain", TmuxServer: "dev_previous", Cwd: t.TempDir()}); err != nil {
		t.Fatal(err)
	}
	runner := &mockRunner{fn: func(_ context.Context, args ...string) (string, error) {
		t.Errorf("a refused switch needs no tmux call, got %v", args)
		return "", nil
	}}
	for _, tc := range []struct{ id, want string }{
		{"qm-a-master", "master"},
		{"qm-headless-worker", "already headless"},
		{"qm-plain", "no agent"},
	} {
		if _, err := runCmdErr(t, store, runner, "worker", "headless", tc.id); err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("headless %s: err = %v, want it to say %q", tc.id, err, tc.want)
		}
	}
	if _, err := runCmdErr(t, store, runner, "worker", "headless", "qm-missing"); err == nil {
		t.Error("an unknown session was accepted")
	}
	if _, err := runCmdErr(t, store, runner, "worker", "headless"); err == nil {
		t.Error("headless without a session was accepted")
	}
}
