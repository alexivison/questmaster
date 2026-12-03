//go:build linux || darwin

package agent

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"testing"
)

// InboxReady is false while a Claude TUI is still starting (no session record,
// or a record whose socket is not there yet) and true once a send could go over
// the socket, or when the pane cannot be identified.
func TestClaudeInboxReady(t *testing.T) {
	cfg, err := os.MkdirTemp("/tmp", "qm-ready-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(cfg) })
	if err := os.Mkdir(filepath.Join(cfg, "sessions"), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("CLAUDE_CONFIG_DIR", cfg)

	const pane = "qm-1:@1.%1"
	pid := os.Getpid()
	msg := InboxMessage{PaneIdentity: func(context.Context) (int, string, error) { return pid, pane, nil }}
	runtime := claudeSpec.Runtime
	sock := filepath.Join(cfg, "m.sock")
	writeRecord := func() {
		t.Helper()
		data, err := json.Marshal(map[string]any{"pid": pid, "peerProtocol": 1, "tmux": pane, "messagingSocketPath": sock})
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(cfg, "sessions", fmt.Sprintf("%d.json", pid)), data, 0o600); err != nil {
			t.Fatal(err)
		}
	}

	if runtime.InboxReady(t.Context(), msg) {
		t.Fatal("ready with no session record")
	}
	writeRecord()
	if runtime.InboxReady(t.Context(), msg) {
		t.Fatal("ready with a record whose socket does not exist yet")
	}
	listener, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	if err := os.Chmod(sock, 0o600); err != nil {
		t.Fatal(err)
	}
	if !runtime.InboxReady(t.Context(), msg) {
		t.Fatal("not ready with a record and a listening socket")
	}

	unidentified := InboxMessage{PaneIdentity: func(context.Context) (int, string, error) { return 0, "", errors.New("no such pane") }}
	if !runtime.InboxReady(t.Context(), unidentified) {
		t.Fatal("a pane that cannot be identified has nothing to wait for")
	}
	if !(Runtime{}).InboxReady(t.Context(), msg) {
		t.Fatal("a harness with no inbox has nothing to wait for")
	}
}
