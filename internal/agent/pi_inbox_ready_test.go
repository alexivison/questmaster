//go:build linux || darwin

package agent

import (
	"net"
	"os"
	"path/filepath"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

// InboxReady is false while a Pi TUI is still starting (no messaging socket yet,
// or a stale socket file nothing listens on) and true once a send could go over
// the socket. It never sends a frame.
func TestPiInboxReady(t *testing.T) {
	runtimeDir, err := os.MkdirTemp("/tmp", "qm-pi-ready-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(runtimeDir) })
	if err := os.Chmod(runtimeDir, 0o700); err != nil {
		t.Fatal(err)
	}
	msg := InboxMessage{Manifest: state.Manifest{
		SessionID:  filepath.Base(runtimeDir),
		RuntimeDir: runtimeDir,
		Agents:     []state.AgentManifest{{Name: "pi", Mode: state.ModeTUI}},
	}}
	runtime := piSpec.Runtime
	sock := filepath.Join(runtimeDir, "pi.sock")

	if runtime.InboxReady(t.Context(), msg) {
		t.Fatal("ready with no messaging socket")
	}
	listener, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(sock, 0o600); err != nil {
		t.Fatal(err)
	}
	frames := make(chan int, 1)
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			buf := make([]byte, 64)
			n, _ := conn.Read(buf)
			frames <- n
			conn.Close()
		}
	}()
	if !runtime.InboxReady(t.Context(), msg) {
		t.Fatal("not ready with a listening socket")
	}
	if n := <-frames; n != 0 {
		t.Fatalf("the readiness check sent %d bytes to the extension", n)
	}

	// A socket file left behind by a Pi that was killed has no listener.
	listener.(*net.UnixListener).SetUnlinkOnClose(false)
	listener.Close()
	if _, err := os.Lstat(sock); err != nil {
		t.Fatalf("the stale socket file is gone: %v", err)
	}
	if runtime.InboxReady(t.Context(), msg) {
		t.Fatal("ready with a socket file nothing listens on")
	}

	if !(Runtime{}).InboxReady(t.Context(), msg) {
		t.Fatal("a harness with no inbox has nothing to wait for")
	}
}
