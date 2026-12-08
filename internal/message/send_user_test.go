//go:build linux || darwin

package message

import (
	"bufio"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"context"
)

// idle screens of the three harnesses, drawn to the layouts tuiscreen.Refusal reads.
var (
	idlePiPrompt    = "● Done.\n\n" + promptRule + "\n\n" + promptRule + "\n  ~/code · model"
	idleCodexPrompt = "• Done.\n\n› \n\n  gpt-model · ~/code"
)

func TestSendUserReadsTheScreenOfEveryHarnessBeforeTyping(t *testing.T) {
	permissionDialog := promptRule + "\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n" + promptRule + "\n  Esc to cancel"
	cases := []struct {
		harness string
		idle    string
		typed   string // the idle screen with text in its input line
		dialog  string
		unknown string
	}{
		{"claude", idleClaudePrompt, strings.Replace(idleClaudePrompt, "❯ \n", "❯ fix the parser\n", 1), permissionDialog, "● Claude Code is starting\n"},
		{"pi", idlePiPrompt, strings.Replace(idlePiPrompt, promptRule+"\n\n", promptRule+"\nfix the parser\n", 1), permissionDialog, "Pi is starting\n"},
		{"codex", idleCodexPrompt, strings.Replace(idleCodexPrompt, "› \n", "› fix the parser\n", 1), "Do you want to proceed?\n› 1. Yes\n  2. No\n\n  Esc to cancel", "Codex is starting\n"},
	}
	for _, c := range cases {
		for _, tc := range []struct {
			name   string
			screen string
			reason string // a substring of the reply's reason; "" when the text is typed
		}{
			{"idle input box", c.idle, ""},
			{"text in the input line", c.typed, "text is typed in the input line"},
			{"dialog open", c.dialog, "the screen shows"},
			{"unknown screen", c.unknown, "no "},
		} {
			t.Run(c.harness+"/"+tc.name, func(t *testing.T) {
				t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
				store := setupStore(t)
				createJumpedWorker(t, store)
				setAgent(t, store, "qm-jumped", c.harness)
				pane := &claudePane{screen: tc.screen}
				got, err := paneService(store, pane).SendUser(t.Context(), "qm-jumped", "hello")
				if err != nil {
					t.Fatalf("SendUser: %v", err)
				}
				if len(pane.screenTargets) != 1 || pane.screenTargets[0] != "%1" {
					t.Fatalf("screen read from %q, want once from pane %%1", pane.screenTargets)
				}
				if tc.reason == "" {
					if got != (UserSend{Delivery: DeliverySubmitted}) {
						t.Fatalf("SendUser = %+v, want submitted", got)
					}
					if len(pane.text) != 1 || pane.text[0] != "[FROM:external] hello" || pane.enters != 1 {
						t.Fatalf("typed text %q, enter %d", pane.text, pane.enters)
					}
					return
				}
				if got.Delivery != "" || !strings.Contains(got.Reason, tc.reason) {
					t.Fatalf("SendUser = %+v, want held with a reason containing %q", got, tc.reason)
				}
				requireNoKeys(t, pane)
			})
		}
	}
}

func TestSendUserWorksOnAMasterToo(t *testing.T) {
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createManifest(t, store, "qm-master", "master", "master")
	pane := &claudePane{screen: idleClaudePrompt}
	got, err := paneService(store, pane).SendUser(t.Context(), "qm-master", "hello")
	if err != nil || got.Delivery != DeliverySubmitted {
		t.Fatalf("SendUser = %+v, %v; want submitted", got, err)
	}
}

func TestSendUserLongTextGoesByFileAndSaysItIsTheUsers(t *testing.T) {
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createJumpedWorker(t, store)
	pane := &claudePane{screen: idleClaudePrompt}
	long := strings.Repeat("a long request ", 40)
	got, err := paneService(store, pane).SendUser(t.Context(), "qm-jumped", long)
	if err != nil || got.Delivery != DeliverySubmitted {
		t.Fatalf("SendUser = %+v, %v; want submitted", got, err)
	}
	if len(pane.text) != 1 || !strings.HasPrefix(pane.text[0], "[FROM:external] The user's message is in ") {
		t.Fatalf("typed text %q, want the pointer to the user's message file", pane.text)
	}
	path := relayFilePathFromPointer(t, pane.text[0])
	body, err := os.ReadFile(path)
	if err != nil || !strings.Contains(string(body), long) {
		t.Fatalf("message file %s = %q, %v", path, body, err)
	}
}

func TestSendUserRefusals(t *testing.T) {
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createJumpedWorker(t, store)
	createPlainManifest(t, store, "qm-shell", "shell")
	pane := &claudePane{screen: idleClaudePrompt}
	svc := paneService(store, pane)
	for _, tc := range []struct{ name, id, text, want string }{
		{"unknown session", "qm-nobody", "hi", "read session manifest"},
		{"invalid id", "../etc", "hi", "invalid session id"},
		{"empty text", "qm-jumped", "", "empty"},
		{"blank text", "qm-jumped", " \n", "empty"},
		{"plain terminal session", "qm-shell", "hi", "no agent"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := svc.SendUser(t.Context(), tc.id, tc.text)
			if err == nil || !strings.Contains(err.Error(), tc.want) || got != (UserSend{}) {
				t.Fatalf("SendUser = %+v, %v; want an error containing %q", got, err, tc.want)
			}
			requireNoKeys(t, pane)
		})
	}
}

// A native socket that takes the message is accepted, and nothing is read from the
// screen or typed.
func TestSendUserNativeSocketIsAccepted(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-claude-native", "claude", "master")
	configDir, err := os.MkdirTemp("/tmp", "qm-claude-native-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(configDir) })
	t.Setenv("CLAUDE_CONFIG_DIR", configDir)
	sessionsDir := filepath.Join(configDir, "sessions")
	if err := os.Mkdir(sessionsDir, 0o700); err != nil {
		t.Fatal(err)
	}
	listener, err := net.Listen("unix", filepath.Join(configDir, "inbox.sock"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	if err := os.Chmod(listener.Addr().String(), 0o600); err != nil {
		t.Fatal(err)
	}
	pid := os.Getpid()
	canonical := "qm-claude-native:@0.%1"
	record, _ := json.Marshal(claudeSessionRecord{PID: pid, PeerProtocol: 1, Tmux: canonical, MessagingSocketPath: listener.Addr().String()})
	if err := os.WriteFile(filepath.Join(sessionsDir, strconv.Itoa(pid)+".json"), record, 0o600); err != nil {
		t.Fatal(err)
	}
	var sent []string
	base := idleAndSendRunner(&sent)
	runner := &mockRunner{fn: func(ctx context.Context, args ...string) (string, error) {
		if len(args) > 0 && args[0] == "display-message" {
			return strconv.Itoa(pid) + "\t" + canonical, nil
		}
		return base.Run(ctx, args...)
	}}
	received := make(chan claudeMessageFrame, 1)
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		line, err := bufio.NewReader(conn).ReadBytes('\n')
		if err != nil {
			return
		}
		var frame claudeMessageFrame
		if json.Unmarshal(line, &frame) == nil {
			received <- frame
		}
	}()
	got, err := newService(store, runner).SendUser(t.Context(), "qm-claude-native", "hello")
	if err != nil || got != (UserSend{Delivery: DeliveryAccepted}) {
		t.Fatalf("SendUser = %+v, %v; want accepted", got, err)
	}
	frame := <-received
	if !strings.Contains(frame.Message.Content, "[FROM:external] hello") || len(sent) != 0 {
		t.Fatalf("frame = %+v, tmux = %v", frame, sent)
	}
}
