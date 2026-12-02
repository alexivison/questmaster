//go:build linux || darwin

// Command fakecodex stands in for the codex executable in the headless Codex
// worker integration test; nothing in the product runs it. It is one binary
// with the two modes the launcher starts:
//
//	fakecodex app-server --listen unix://PATH [-c ...]   a fakecodex.Server
//	fakecodex [-c ...] --remote unix://PATH [resume ID]   a TUI stand-in
//
// Files sit beside the executable: scenario.json (optional fakecodex.Scenario),
// records.jsonl (each frame the app-server received), tuis.jsonl (one line per
// TUI start: pid and arguments).
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/codexnative/fakecodex"
	"github.com/coder/websocket"
)

func main() {
	exe, err := os.Executable()
	if err != nil {
		fail(err)
	}
	dir := filepath.Dir(exe)
	args := os.Args[1:]
	if len(args) > 0 && args[0] == "app-server" {
		fail(appServer(dir, args[1:]))
		return
	}
	fail(tui(dir, args))
}

func fail(err error) {
	if err != nil {
		fmt.Fprintln(os.Stderr, "fakecodex:", err)
		os.Exit(1)
	}
}

// unixArg is the PATH of the first flag value of the form unix://PATH.
func unixArg(args []string, flag string) string {
	for i, a := range args {
		if a == flag && i+1 < len(args) {
			return strings.TrimPrefix(args[i+1], "unix://")
		}
	}
	return ""
}

func appServer(dir string, args []string) error {
	path := unixArg(args, "--listen")
	if path == "" {
		return fmt.Errorf("app-server: no --listen unix://PATH in %v", args)
	}
	var sc fakecodex.Scenario
	if data, err := os.ReadFile(filepath.Join(dir, "scenario.json")); err == nil {
		if err := json.Unmarshal(data, &sc); err != nil {
			return fmt.Errorf("scenario.json: %w", err)
		}
	}
	// bind creates the socket with the umask's permissions and Listen narrows them
	// afterwards; the launcher checks them as soon as the file exists, so bind it
	// owner-only from the start. This process is the fake's alone.
	syscall.Umask(0o077)
	srv, err := fakecodex.Listen(path, sc)
	if err != nil {
		return err
	}
	var mu sync.Mutex
	out, err := os.OpenFile(filepath.Join(dir, "records.jsonl"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	defer out.Close()
	srv.OnRecord = func(r fakecodex.Record) {
		line, _ := json.Marshal(r)
		mu.Lock()
		defer mu.Unlock()
		_, _ = out.Write(append(line, '\n'))
	}
	go srv.Serve()
	waitForSignal()
	srv.Close()
	return nil
}

func tui(dir string, args []string) error {
	path := unixArg(args, "--remote")
	if path == "" {
		return fmt.Errorf("no --remote unix://PATH in %v", args)
	}
	thread := ""
	for i, a := range args {
		if a == "resume" && i+1 < len(args) {
			thread = args[i+1]
		}
	}
	line, _ := json.Marshal(map[string]any{"pid": os.Getpid(), "args": args})
	f, err := os.OpenFile(filepath.Join(dir, "tuis.jsonl"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	_, _ = f.Write(append(line, '\n'))
	f.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	transport := &http.Transport{DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", path)
	}}
	ws, _, err := websocket.Dial(ctx, "ws://localhost/", &websocket.DialOptions{HTTPClient: &http.Client{Transport: transport}})
	if err != nil {
		return err
	}
	defer ws.CloseNow()
	call := func(id int, method string, params any) error {
		data, _ := json.Marshal(map[string]any{"id": id, "method": method, "params": params})
		if err := ws.Write(ctx, websocket.MessageText, data); err != nil {
			return err
		}
		for {
			_, reply, err := ws.Read(ctx)
			if err != nil {
				return err
			}
			var r struct {
				ID    *int            `json:"id"`
				Error json.RawMessage `json:"error"`
			}
			if json.Unmarshal(reply, &r) == nil && r.ID != nil && *r.ID == id {
				if len(r.Error) > 0 {
					return fmt.Errorf("%s: %s", method, r.Error)
				}
				return nil
			}
		}
	}
	if err := call(1, "initialize", map[string]any{"clientInfo": map[string]string{"name": "fakecodex-tui", "version": "0"}}); err != nil {
		return err
	}
	if thread != "" {
		if err := call(2, "thread/resume", map[string]any{"threadId": thread}); err != nil {
			return err
		}
	}
	waitForSignal()
	return nil
}

func waitForSignal() {
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT)
	<-sig
}
