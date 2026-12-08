// Command fakeclaude stands in for the Claude CLI in the tmux integration tests
// that run a real headless worker. Run with -p and stream-json it behaves like
// Claude under a launcher: an init event on the first turn, an assistant text
// and a result per turn, a control_response per control request, and an exit
// when stdin closes. Run without -p it is the TUI the launcher switches
// to: it prints what it receives to the pane. Either way it opens a messaging
// socket and writes the session record Claude keeps in its config directory, so
// Questmaster delivers messages to it the way it does to Claude.
//
// Everything it does is appended to fake-claude.log next to the executable.
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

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

// projectInstructions returns the project's shared instructions framed in the
// system prompt, or "" when the prompt carries none.
func projectInstructions(args []string) string {
	for i := 0; i+1 < len(args); i++ {
		if args[i] != "--append-system-prompt" {
			continue
		}
		if _, rest, ok := strings.Cut(args[i+1], "<project-instructions>\n"); ok {
			note, _, _ := strings.Cut(rest, "\n</project-instructions>")
			return note
		}
	}
	return ""
}

func has(args []string, name string) bool {
	for _, a := range args {
		if a == name {
			return true
		}
	}
	return false
}

func main() {
	exe, _ := os.Executable()
	logPath = filepath.Join(filepath.Dir(exe), "fake-claude.log")
	args := os.Args[1:]
	headless := has(args, "-p")
	mode := "tui"
	if headless {
		mode = "headless"
	}
	conversation := flagValue(args, "--session-id")
	if conversation == "" {
		conversation = flagValue(args, "--resume")
	}
	logf("start pid=%d mode=%s conversation=%s instructions=%q args=%s", os.Getpid(), mode, conversation, projectInstructions(args), strings.Join(loggable(args), " "))

	f := &fake{headless: headless, conversation: conversation, model: flagValue(args, "--model"), out: bufio.NewWriter(os.Stdout)}
	cleanup := serveMessages(f)
	defer cleanup()
	term := make(chan os.Signal, 1)
	signal.Notify(term, syscall.SIGTERM, syscall.SIGHUP)
	go func() {
		<-term
		logf("signal: exiting")
		cleanup()
		os.Exit(0)
	}()

	if headless {
		f.readStdin()
		logf("stdin closed")
		// A test makes Claude slow to stop by leaving a linger file (a duration)
		// beside the executable.
		if data, err := os.ReadFile(filepath.Join(filepath.Dir(exe), "linger")); err == nil {
			if d, err := time.ParseDuration(strings.TrimSpace(string(data))); err == nil {
				time.Sleep(d)
			}
		}
		logf("exiting")
		return
	}
	fmt.Printf("fake claude TUI conversation=%s\n", conversation)
	select {}
}

type fake struct {
	headless     bool
	conversation string
	model        string

	mu      sync.Mutex
	out     *bufio.Writer
	started bool
}

func (f *fake) emit(line string) {
	f.out.WriteString(line + "\n")
	f.out.Flush()
}

// turn is one user turn, whether it came from stdin or the messaging socket.
func (f *fake) turn(source, text string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	logf("turn %s: %s", source, strings.TrimSpace(text))
	if !f.headless {
		fmt.Printf("GOT %s: %s\n", source, strings.TrimSpace(text))
		return
	}
	if !f.started {
		f.started = true
		f.emit(fmt.Sprintf(`{"type":"system","subtype":"init","session_id":%q,"model":%q,"cwd":"/tmp","tools":["Bash"]}`, f.conversation, f.model))
	}
	f.emit(`{"type":"assistant","message":{"content":[{"type":"text","text":"ok"}]}}`)
	f.emit(f.result("success", false, "ok"))
}

// result is Claude's result event in Claude's own field order (claude 2.1.334):
// the usage and model usage lead, and "type":"result" follows them, past any short
// head a reader might inspect.
func (f *fake) result(subtype string, isError bool, text string) string {
	return fmt.Sprintf(`{"duration_api_ms":8,"stop_reason":"end_turn","session_id":%q,"total_cost_usd":0,"usage":{"input_tokens":10,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":2,"server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":"standard"},"modelUsage":{%q:{"inputTokens":10,"outputTokens":2,"cacheReadInputTokens":0,"cacheCreationInputTokens":0,"contextWindow":1000000,"maxOutputTokens":128000}},"permission_denials":[],"terminal_reason":"completed","is_error":%t,"num_turns":1,"subtype":%q,"api_error_status":null,"result":%q,"type":"result","duration_ms":48,"queued_turn_count":0}`, f.conversation, f.model, isError, subtype, text)
}

func (f *fake) readStdin() {
	in := bufio.NewReaderSize(os.Stdin, 1<<20)
	for {
		line, err := in.ReadString('\n')
		if err != nil {
			return
		}
		var msg struct {
			Type    string `json:"type"`
			Message struct {
				Content json.RawMessage `json:"content"`
			} `json:"message"`
			Request struct {
				Subtype string `json:"subtype"`
			} `json:"request"`
			RequestID string `json:"request_id"`
		}
		_ = json.Unmarshal([]byte(line), &msg)
		switch msg.Type {
		case "user":
			var text string
			if json.Unmarshal(msg.Message.Content, &text) != nil {
				text = string(msg.Message.Content)
			}
			f.turn("stdin", text)
		case "control_request":
			logf("control %s", msg.Request.Subtype)
			f.mu.Lock()
			f.emit(fmt.Sprintf(`{"type":"control_response","response":{"subtype":"success","request_id":%q}}`, msg.RequestID))
			f.mu.Unlock()
		}
	}
}

// serveMessages opens the messaging socket Questmaster delivers to and records
// it in the session record Claude keeps in its config directory. The returned
// function removes both.
func serveMessages(f *fake) func() {
	configDir := os.Getenv("CLAUDE_CONFIG_DIR")
	if configDir == "" {
		home, _ := os.UserHomeDir()
		configDir = filepath.Join(home, ".claude")
	}
	sessions := filepath.Join(configDir, "sessions")
	if err := os.MkdirAll(sessions, 0o700); err != nil {
		logf("sessions dir: %v", err)
		return func() {}
	}
	// A short directory: Unix socket paths are limited to about 100 bytes.
	dir, err := os.MkdirTemp("", "fc")
	if err != nil {
		logf("socket dir: %v", err)
		return func() {}
	}
	sock := filepath.Join(dir, "m.sock")
	ln, err := net.Listen("unix", sock)
	if err != nil {
		logf("listen: %v", err)
		return func() {}
	}
	_ = os.Chmod(sock, 0o600)
	canonical := ""
	if pane := os.Getenv("TMUX_PANE"); pane != "" {
		out, err := exec.Command("tmux", "display-message", "-p", "-t", pane, "#{session_name}:#{window_id}.#{pane_id}").Output()
		if err != nil {
			logf("tmux identity: %v", err)
		}
		canonical = strings.TrimSpace(string(out))
	}
	record := filepath.Join(sessions, strconv.Itoa(os.Getpid())+".json")
	data, _ := json.Marshal(map[string]any{"pid": os.Getpid(), "peerProtocol": 1, "tmux": canonical, "messagingSocketPath": sock, "kind": "interactive"})
	if err := os.WriteFile(record, data, 0o600); err != nil {
		logf("session record: %v", err)
	}
	go func() {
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
					Message struct {
						Content string `json:"content"`
					} `json:"message"`
				}
				if json.Unmarshal([]byte(line), &frame) != nil {
					return
				}
				f.turn("socket", frame.Message.Content)
			}()
		}
	}()
	logf("messaging socket %s record %s tmux=%s", sock, record, canonical)
	return func() {
		ln.Close()
		os.Remove(record)
		os.RemoveAll(dir)
	}
}
