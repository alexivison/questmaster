//go:build linux || darwin

package message

import (
	"bufio"
	"encoding/json"
	"errors"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"context"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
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
					if c.harness == "claude" {
						// A Claude TUI gets the user's words as a paste.
						if len(pane.text) != 0 || len(pane.pastes) != 1 || pane.pastes[0] != "hello" || pane.enters != 1 {
							t.Fatalf("typed %q, pasted %q, enter %d; want one paste of hello", pane.text, pane.pastes, pane.enters)
						}
						return
					}
					if len(pane.text) != 1 || pane.text[0] != "hello" || pane.enters != 1 {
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

// The user's words reach a Claude TUI as a bracketed paste, whatever their length or
// line count: no relay file, no pointer. A Pi or Codex TUI keeps the pointer for a long text.
func TestSendUserToAClaudeTUIPastesLongAndMultiLineText(t *testing.T) {
	for _, tc := range []struct{ name, text string }{
		{"two lines", "first line\nsecond line"},
		{"over the threshold", strings.Repeat("a long request ", 40)},
		{"long and multi-line", strings.Repeat("a line of text\n", 60)},
		{"tabs and blank lines", "- one\n\n\tindented"},
		{"trailing newline", "fix the parser\n"},
		{"trailing blank lines and spaces", "fix the parser\n\n  \n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
			tmp := t.TempDir()
			t.Setenv("TMPDIR", tmp)
			store := setupStore(t)
			createJumpedWorker(t, store)
			pane := &claudePane{screen: idleClaudePrompt}
			got, err := paneService(store, pane).SendUser(t.Context(), "qm-jumped", tc.text)
			if err != nil || got != (UserSend{Delivery: DeliverySubmitted}) {
				t.Fatalf("SendUser = %+v, %v; want submitted", got, err)
			}
			// The text goes as typed, less its trailing blank space.
			want := strings.TrimRight(tc.text, " \t\r\n")
			if len(pane.pastes) != 1 || pane.pastes[0] != want {
				t.Fatalf("pasted %q, want exactly %q", pane.pastes, want)
			}
			if len(pane.text) != 0 || pane.enters != 1 {
				t.Fatalf("typed %q with enter %d, want no typed text and one Enter", pane.text, pane.enters)
			}
			if entries, _ := os.ReadDir(tmp); len(entries) != 0 {
				t.Fatalf("a send wrote files %v, want none", entries)
			}
			load, paste := pane.loaded[0], pane.pasted
			if len(paste) != 1 {
				t.Fatalf("paste-buffer calls = %v, want one", paste)
			}
			name := load[2]
			if load[0] != "load-buffer" || load[1] != "-b" || !strings.HasPrefix(name, "qm-send-") || load[3] != "-" {
				t.Fatalf("load-buffer = %v, want load-buffer -b qm-send-<id> -", load)
			}
			wantPaste := []string{"paste-buffer", "-p", "-r", "-d", "-b", name, "-t", "%1"}
			if !slices.Equal(paste[0], wantPaste) {
				t.Fatalf("paste-buffer = %v, want %v", paste[0], wantPaste)
			}
		})
	}
}

// Each send gets its own buffer, so two sends never paste or delete each other's text.
func TestSendUserPasteBuffersAreUnique(t *testing.T) {
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createJumpedWorker(t, store)
	pane := &claudePane{screen: idleClaudePrompt}
	svc := paneService(store, pane)
	for range 2 {
		if _, err := svc.SendUser(t.Context(), "qm-jumped", "a\nb"); err != nil {
			t.Fatal(err)
		}
	}
	if len(pane.loaded) != 2 || pane.loaded[0][2] == pane.loaded[1][2] {
		t.Fatalf("buffers = %v, want two distinct names", pane.loaded)
	}
}

// A paste that fails deletes its buffer and the send errors: nothing falls back to a file.
func TestSendUserPasteFailureDeletesTheBufferAndErrors(t *testing.T) {
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	tmp := t.TempDir()
	t.Setenv("TMPDIR", tmp)
	store := setupStore(t)
	createJumpedWorker(t, store)
	pane := &claudePane{screen: idleClaudePrompt, pasteErr: errors.New("boom")}
	got, err := paneService(store, pane).SendUser(t.Context(), "qm-jumped", "a\nb")
	if err == nil || got.Delivery != "" {
		t.Fatalf("SendUser = %+v, %v; want an error", got, err)
	}
	if len(pane.deleted) != 1 || pane.deleted[0][2] != pane.loaded[0][2] {
		t.Fatalf("delete-buffer = %v, want the buffer %q deleted once", pane.deleted, pane.loaded[0][2])
	}
	if pane.enters != 0 || len(pane.text) != 0 {
		t.Fatalf("typed %q, enter %d after a failed paste", pane.text, pane.enters)
	}
	if entries, _ := os.ReadDir(tmp); len(entries) != 0 {
		t.Fatalf("a send wrote files %v, want none", entries)
	}
}

// An escape in the text could end the bracketed paste early, so it is dropped.
func TestPasteSafeDropsControlCharacters(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct{ in, want string }{
		{"plain\ntext\tx", "plain\ntext\tx"},
		{"a\x1b[201~b", "a[201~b"},
		{"crlf\r\nline", "crlf\nline"},
		{"日本語 ✓", "日本語 ✓"},
	} {
		if got := pasteSafe(tc.in); got != tc.want {
			t.Errorf("pasteSafe(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

// A Pi or Codex TUI is not pasted into: a long text keeps the pointer in the user's voice.
func TestSendUserLongTextToACodexTUIGoesByFileInTheUsersVoice(t *testing.T) {
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	store := setupStore(t)
	createJumpedWorker(t, store)
	setAgent(t, store, "qm-jumped", "codex")
	pane := &claudePane{screen: idleCodexPrompt}
	long := strings.TrimSpace(strings.Repeat("a long request ", 40))
	got, err := paneService(store, pane).SendUser(t.Context(), "qm-jumped", long)
	if err != nil || got.Delivery != DeliverySubmitted {
		t.Fatalf("SendUser = %+v, %v; want submitted", got, err)
	}
	if len(pane.pastes) != 0 {
		t.Fatalf("pasted %q into a Codex pane", pane.pastes)
	}
	if len(pane.text) != 1 || !strings.HasPrefix(pane.text[0], "My message is in ") {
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

// claudeSocketFixture is a Claude session id with a live messaging socket, as its
// session record names it. frames gets each frame the socket reads; sent collects the
// text typed by tmux send-keys.
func claudeSocketFixture(t *testing.T, store *state.Store, id string) (runner *mockRunner, frames chan claudeMessageFrame, sent *[]string) {
	t.Helper()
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
	canonical := id + ":@0.%1"
	record, _ := json.Marshal(claudeSessionRecord{PID: pid, PeerProtocol: 1, Tmux: canonical, MessagingSocketPath: listener.Addr().String()})
	if err := os.WriteFile(filepath.Join(sessionsDir, strconv.Itoa(pid)+".json"), record, 0o600); err != nil {
		t.Fatal(err)
	}
	sent = new([]string)
	base := idleAndSendRunner(sent)
	runner = &mockRunner{fn: func(ctx context.Context, args ...string) (string, error) {
		switch args[0] {
		case "display-message":
			if strings.Contains(args[len(args)-1], "#{pane_pid}") {
				return strconv.Itoa(pid) + "\t" + canonical, nil
			}
		case "capture-pane":
			return idleClaudePrompt, nil
		}
		return base.Run(ctx, args...)
	}}
	frames = make(chan claudeMessageFrame, 1)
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
			frames <- frame
		}
	}()
	return runner, frames, sent
}

// A headless Claude worker has no screen: its native socket takes the message, and
// nothing is read from the screen or typed.
func TestSendUserToAHeadlessClaudeWorkerUsesTheNativeSocket(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-claude-native", "master", "master")
	createWorkerManifest(t, store, "qm-claude-headless", "qm-claude-native")
	if err := store.Update("qm-claude-headless", func(m *state.Manifest) { m.Agents[0].Mode = state.ModeHeadless }); err != nil {
		t.Fatal(err)
	}
	runner, frames, sent := claudeSocketFixture(t, store, "qm-claude-headless")
	got, err := newService(store, runner).SendUser(t.Context(), "qm-claude-headless", "hello")
	if err != nil || got != (UserSend{Delivery: DeliveryAccepted}) {
		t.Fatalf("SendUser = %+v, %v; want accepted", got, err)
	}
	frame := <-frames
	if !strings.Contains(frame.Message.Content, "\nhello\n") || strings.Contains(frame.Message.Content, "[FROM:") || len(*sent) != 0 {
		t.Fatalf("frame = %+v, tmux = %v", frame, *sent)
	}
}

// A Claude TUI, a master or a worker jumped to it, is typed into even though its
// native socket is open: Claude Code frames a socket message as another session's, and
// only typing reads as the user.
func TestSendUserToAClaudeTUISkipsTheNativeSocket(t *testing.T) {
	for _, id := range []string{"qm-claude-master", "qm-claude-jumped"} {
		t.Run(id, func(t *testing.T) {
			store := setupStore(t)
			createManifest(t, store, "qm-claude-master", "master", "master")
			if id == "qm-claude-jumped" {
				createWorkerManifest(t, store, id, "qm-claude-master")
				if err := store.Update(id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
					t.Fatal(err)
				}
			}
			runner, frames, sent := claudeSocketFixture(t, store, id)
			pasted := new([]string)
			runner.input = func(stdin string, args []string) {
				if args[0] == "load-buffer" {
					*pasted = append(*pasted, stdin)
				}
			}
			got, err := newService(store, runner).SendUser(t.Context(), id, "hello")
			if err != nil || got != (UserSend{Delivery: DeliverySubmitted}) {
				t.Fatalf("SendUser = %+v, %v; want submitted", got, err)
			}
			if len(*sent) != 0 || len(*pasted) != 1 || (*pasted)[0] != "hello" {
				t.Fatalf("typed %q, pasted %q, want one paste of hello", *sent, *pasted)
			}
			select {
			case frame := <-frames:
				t.Fatalf("the native socket got a frame: %+v", frame)
			default:
			}
		})
	}
}

// A relayed message to a Claude TUI is unchanged: it tries the native socket first.
func TestRelayToAClaudeTUIStillTriesTheNativeSocket(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-claude-master", "master", "master")
	runner, frames, sent := claudeSocketFixture(t, store, "qm-claude-master")
	if _, err := newService(store, runner).Relay(t.Context(), "qm-claude-master", "hello"); err != nil {
		t.Fatalf("Relay: %v", err)
	}
	frame := <-frames
	if !strings.Contains(frame.Message.Content, "hello") || len(*sent) != 0 {
		t.Fatalf("frame = %+v, tmux = %v", frame, *sent)
	}
}

// A message from the user reaches a headless Pi worker as typed, with no tag.
func TestSendUserToAHeadlessPiWorkerCarriesNoTag(t *testing.T) {
	f := newHeadlessPiFixture(t, true)
	serveLauncher(t, f.runtime, func(string) (launcher.Response, error) {
		return launcher.Response{OK: true}, nil // no question is open
	})
	got := f.acknowledge("accepted")
	sent, err := f.svc.SendUser(t.Context(), f.id, "hello")
	if err != nil || sent != (UserSend{Delivery: DeliveryAccepted}) {
		t.Fatalf("SendUser = %+v, %v; want accepted", sent, err)
	}
	if msg := <-got; msg != "hello" {
		t.Fatalf("frame = %q, want the text as typed", msg)
	}
	if len(*f.sent) != 0 {
		t.Fatalf("a headless worker was typed into: %v", *f.sent)
	}
}

// The user answers an open question of a headless Pi worker from the app, with no tag.
func TestSendUserAnswersAnOpenQuestion(t *testing.T) {
	f := newHeadlessPiFixture(t, true)
	texts := serveLauncher(t, f.runtime, func(string) (launcher.Response, error) {
		return launcher.Response{OK: true, Answered: true}, nil
	})
	frames := f.acknowledge("accepted")
	sent, err := f.svc.SendUser(t.Context(), f.id, "green")
	if err != nil || sent != (UserSend{Delivery: DeliveryAccepted}) {
		t.Fatalf("SendUser = %+v, %v; want accepted", sent, err)
	}
	if len(*texts) != 1 || (*texts)[0] != "answer:green" {
		t.Fatalf("the launcher was offered %q, want the bare answer", *texts)
	}
	select {
	case msg := <-frames:
		t.Fatalf("an answer also reached Pi as a message: %q", msg)
	case <-time.After(150 * time.Millisecond):
	}
}

// A Claude TUI at work shows its empty input box with "esc to interrupt" under it and
// queues what is typed, so a user send types there. Pi and Codex, whose working screens
// are unobserved, hold, and so does the strict check a relayed send runs.
func TestSendUserWhileTheAgentWorks(t *testing.T) {
	working := promptRule + "\n❯ \n" + promptRule + "\n  Haiku 5.5\n  ⏵⏵ bypass permissions on · esc to interrupt"
	workingPi := promptRule + "\n\n" + promptRule + "\n  ~/code · esc to interrupt"
	for _, tc := range []struct {
		harness string
		screen  string
		want    Delivery
	}{
		{"claude", working, DeliverySubmitted},
		{"pi", workingPi, ""},
	} {
		t.Run(tc.harness, func(t *testing.T) {
			t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
			store := setupStore(t)
			createJumpedWorker(t, store)
			setAgent(t, store, "qm-jumped", tc.harness)
			pane := &claudePane{screen: tc.screen}
			got, err := paneService(store, pane).SendUser(t.Context(), "qm-jumped", "hello")
			if err != nil || got.Delivery != tc.want {
				t.Fatalf("SendUser = %+v, %v; want %q", got, err, tc.want)
			}
			if tc.want == "" {
				requireNoKeys(t, pane)
			}
		})
	}
	t.Run("a relayed message to a working Claude is held", func(t *testing.T) {
		t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
		store := setupStore(t)
		createJumpedWorker(t, store)
		pane := &claudePane{screen: working}
		if got, err := paneService(store, pane).Relay(t.Context(), "qm-jumped", "hello"); err != nil || got != "" {
			t.Fatalf("Relay = %q, %v; want held", got, err)
		}
		requireNoKeys(t, pane)
	})
}
