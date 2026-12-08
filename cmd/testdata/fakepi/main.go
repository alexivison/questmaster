// Command fakepi stands in for the Pi CLI in the tmux integration tests that run
// a real headless Pi worker. Run with --mode rpc it behaves like Pi under a
// launcher: a response per command (get_state, prompt, clear_queue, abort), a
// user message written to its session file when it takes a prompt, a select
// dialog (extension_ui_request) for a turn whose text holds ASK-QUESTION, and an
// exit when stdin closes. Run without --mode rpc it is the TUI the launcher
// switches to: it prints what it receives to the pane. Either way it opens the
// messaging socket the Questmaster extension keeps in the runtime directory, so
// Questmaster delivers messages to it the way it does to Pi. The TUI opens it
// late, as Pi does once its extensions have loaded.
//
// Everything it does is appended to fake-pi.log next to the executable.
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
)

// tuiSocketDelay is how long the TUI takes to open its messaging socket.
const tuiSocketDelay = 1500 * time.Millisecond

var (
	logMu   sync.Mutex
	logPath string
)

func logf(format string, args ...any) {
	logMu.Lock()
	defer logMu.Unlock()
	f, err := os.OpenFile(logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return
	}
	defer f.Close()
	fmt.Fprintf(f, format+"\n", args...)
}

func flagValue(args []string, name string) string {
	for i := 0; i+1 < len(args); i++ {
		if args[i] == name {
			return args[i+1]
		}
	}
	return ""
}

// loggable drops the long system prompts, which span lines, from the arguments.
func loggable(args []string) []string {
	out := append([]string{}, args...)
	for i := 0; i+1 < len(out); i++ {
		if out[i] == "--append-system-prompt" {
			out[i+1] = "<prompt>"
		}
	}
	return out
}

func main() {
	exe, _ := os.Executable()
	logPath = filepath.Join(filepath.Dir(exe), "fake-pi.log")
	args := os.Args[1:]
	rpc := flagValue(args, "--mode") == "rpc"
	mode := "tui"
	if rpc {
		mode = "headless"
	}
	conversation := flagValue(args, "--session-id")
	logf("start pid=%d mode=%s conversation=%s args=%s", os.Getpid(), mode, conversation, strings.Join(loggable(args), " "))

	f := &fake{
		rpc: rpc, conversation: conversation, thinking: flagValue(args, "--thinking"),
		sessionFile: filepath.Join(filepath.Dir(exe), "session-"+conversation+".jsonl"),
		out:         bufio.NewWriter(os.Stdout),
	}
	delay := time.Duration(0)
	if !rpc {
		delay = tuiSocketDelay
	}
	cleanup := serveMessages(f, delay)
	defer cleanup()
	term := make(chan os.Signal, 1)
	signal.Notify(term, syscall.SIGTERM, syscall.SIGHUP)
	go func() {
		<-term
		logf("signal: exiting")
		cleanup()
		os.Exit(0)
	}()

	if rpc {
		f.readStdin()
		logf("stdin closed")
		// A test makes Pi slow to stop by leaving a linger file (a duration)
		// beside the executable.
		if data, err := os.ReadFile(filepath.Join(filepath.Dir(exe), "linger")); err == nil {
			if d, err := time.ParseDuration(strings.TrimSpace(string(data))); err == nil {
				time.Sleep(d)
			}
		}
		logf("exiting")
		return
	}
	fmt.Printf("fake pi TUI conversation=%s\n", conversation)
	select {}
}

type fake struct {
	rpc          bool
	conversation string
	thinking     string
	sessionFile  string

	mu      sync.Mutex
	out     *bufio.Writer
	pending []string
}

func (f *fake) emit(line string) {
	f.out.WriteString(line + "\n")
	f.out.Flush()
}

func (f *fake) respond(id, command string, success bool, rest string) {
	f.emit(fmt.Sprintf(`{"id":%q,"type":"response","command":%q,"success":%t%s}`, id, command, success, rest))
}

// turn is one user turn, whether it came from stdin or the messaging socket.
func (f *fake) turn(source, text string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	logf("turn %s: %s", source, strings.TrimSpace(text))
	if !f.rpc {
		fmt.Printf("GOT %s: %s\n", source, strings.TrimSpace(text))
		return
	}
	if strings.Contains(text, "ASK-QUESTION") {
		f.pending = append(f.pending, "ask-1")
		f.emit(`{"type":"extension_ui_request","id":"ask-1","method":"select","title":"Which colour?","options":["red","blue"]}`)
		return
	}
	f.emit(`{"type":"agent_end","messages":[]}`)
}

func (f *fake) readStdin() {
	in := bufio.NewReaderSize(os.Stdin, 1<<20)
	for {
		line, err := in.ReadString('\n')
		if err != nil {
			return
		}
		var msg struct {
			ID      string `json:"id"`
			Type    string `json:"type"`
			Message string `json:"message"`
		}
		_ = json.Unmarshal([]byte(line), &msg)
		switch msg.Type {
		case "get_state":
			file, _ := json.Marshal(f.sessionFile)
			f.mu.Lock()
			f.respond(msg.ID, "get_state", true, fmt.Sprintf(`,"data":{"model":{"id":"fake-model","provider":"fakeprov"},"thinkingLevel":%q,"sessionId":%q,"sessionFile":%s}`, f.thinking, f.conversation, file))
			f.mu.Unlock()
		case "prompt":
			// Pi writes the user message into the session before it answers.
			entry, _ := json.Marshal(msg.Message)
			_ = os.WriteFile(f.sessionFile, []byte(`{"type":"session","id":"x"}`+"\n"+`{"type":"message","message":{"role":"user","content":`+string(entry)+`}}`+"\n"), 0o600)
			f.mu.Lock()
			f.respond(msg.ID, "prompt", true, "")
			f.mu.Unlock()
			f.turn("stdin", msg.Message)
		case "clear_queue", "abort":
			logf("command %s", msg.Type)
			f.mu.Lock()
			f.respond(msg.ID, msg.Type, true, "")
			f.mu.Unlock()
		case "extension_ui_response":
			logf("response %s", strings.TrimSpace(line))
			f.mu.Lock()
			f.pending = nil
			f.emit(`{"type":"agent_end","messages":[]}`)
			f.mu.Unlock()
		}
	}
}

// serveMessages opens the messaging socket Questmaster delivers to, in the
// runtime directory like the extension's. The returned function removes it.
func serveMessages(f *fake, delay time.Duration) func() {
	dir := os.Getenv("QUESTMASTER_RUNTIME_DIR")
	if dir == "" {
		logf("no runtime directory; no messaging socket")
		return func() {}
	}
	sock := filepath.Join(dir, "pi.sock")
	var (
		mu     sync.Mutex
		ln     net.Listener
		closed bool
	)
	open := func() {
		mu.Lock()
		defer mu.Unlock()
		if closed {
			return
		}
		_ = os.Remove(sock)
		// The extension creates the socket private from the start.
		old := syscall.Umask(0o077)
		l, err := net.Listen("unix", sock)
		syscall.Umask(old)
		if err != nil {
			logf("listen: %v", err)
			return
		}
		_ = os.Chmod(sock, 0o600)
		ln = l
		go acceptMessages(f, l)
		logf("messaging socket %s", sock)
	}
	if delay <= 0 {
		open()
	} else {
		time.AfterFunc(delay, open)
	}
	return func() {
		mu.Lock()
		defer mu.Unlock()
		closed = true
		if ln != nil {
			ln.Close()
			os.Remove(sock)
		}
	}
}

func acceptMessages(f *fake, ln net.Listener) {
	for {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		go func() {
			defer conn.Close()
			line, err := bufio.NewReaderSize(conn, 1<<20).ReadString('\n')
			if err != nil && line == "" {
				return
			}
			var frame struct {
				ID      string `json:"id"`
				Message string `json:"message"`
			}
			if json.Unmarshal([]byte(line), &frame) != nil {
				return
			}
			_, _ = conn.Write([]byte(fmt.Sprintf(`{"id":%q,"status":"accepted"}`, frame.ID) + "\n"))
			f.turn("socket", frame.Message)
		}()
	}
}
