//go:build linux || darwin

package message

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/state/statetest"
)

type claudeSessionRecord struct {
	PID                 int    `json:"pid"`
	PeerProtocol        int    `json:"peerProtocol"`
	Tmux                string `json:"tmux"`
	MessagingSocketPath string `json:"messagingSocketPath"`
	Kind                string `json:"kind,omitempty"`
	JobID               string `json:"jobId,omitempty"`
	ParkedJobID         string `json:"parkedJobId,omitempty"`
}

type claudeMessageFrame struct {
	Message struct {
		Content string `json:"content"`
	} `json:"message"`
}

// claudeConfigDir points CLAUDE_CONFIG_DIR at a new directory with no session records.
func claudeConfigDir(t *testing.T) string {
	t.Helper()
	configDir := statetest.ShortDir(t, "qm-claude-")
	t.Setenv("CLAUDE_CONFIG_DIR", configDir)
	if err := os.Mkdir(filepath.Join(configDir, "sessions"), 0o700); err != nil {
		t.Fatal(err)
	}
	return configDir
}

// claudeInbox is a claudeConfigDir with a live messaging socket in it.
func claudeInbox(t *testing.T) (string, net.Listener) {
	t.Helper()
	configDir := claudeConfigDir(t)
	listener, err := net.Listen("unix", filepath.Join(configDir, "inbox.sock"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	if err := os.Chmod(listener.Addr().String(), 0o600); err != nil {
		t.Fatal(err)
	}
	return configDir, listener
}

func writeClaudeRecord(t *testing.T, configDir string, record claudeSessionRecord) {
	t.Helper()
	data, _ := json.Marshal(record)
	if err := os.WriteFile(filepath.Join(configDir, "sessions", strconv.Itoa(record.PID)+".json"), data, 0o600); err != nil {
		t.Fatal(err)
	}
}

// receiveClaudeFrame gets the frame listener's first connection writes.
func receiveClaudeFrame(listener net.Listener) chan claudeMessageFrame {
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
	return received
}

func TestClaudeNativeWritesFrameWithoutTmux(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-claude-native", "claude", "worker")
	runner, received, sent := claudeSocketFixture(t, store, "qm-claude-native")
	svc := newService(store, runner)
	delivery, err := svc.Relay(t.Context(), "qm-claude-native", "hello")
	if err != nil {
		t.Fatal(err)
	}
	if delivery.Delivery != DeliveryAccepted {
		t.Fatalf("Claude native delivery = %q, want %q", delivery, DeliveryAccepted)
	}
	frame := <-received
	if frame.Message.Content != "<cross-session-message from-name=\"Questmaster\">\n[FROM:external] hello\n</cross-session-message>" || len(*sent) != 0 {
		t.Fatalf("frame = %+v, tmux = %v", frame, *sent)
	}
}

func TestClaudeParkedSessionDeliversToJob(t *testing.T) {
	dead := exec.Command("true")
	if err := dead.Run(); err != nil {
		t.Fatal(err)
	}
	tests := []struct {
		name     string
		jobPID   int
		writeJob bool
		want     Delivery
	}{
		{name: "live job takes the frame", jobPID: os.Getppid(), writeJob: true, want: DeliveryAccepted},
		{name: "missing job falls back", jobPID: os.Getppid(), want: DeliverySubmitted},
		{name: "dead job falls back", jobPID: dead.Process.Pid, writeJob: true, want: DeliverySubmitted},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			store := setupStore(t)
			createManifest(t, store, "qm-claude-parked", "claude", "worker")
			configDir := claudeConfigDir(t)
			listen := func(name string) *net.UnixListener {
				t.Helper()
				listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: filepath.Join(configDir, name), Net: "unix"})
				if err != nil {
					t.Fatal(err)
				}
				t.Cleanup(func() { listener.Close() })
				if err := os.Chmod(listener.Addr().String(), 0o600); err != nil {
					t.Fatal(err)
				}
				return listener
			}
			parked := listen("parked.sock")
			job := listen("job.sock")
			pid := os.Getpid()
			canonical := "qm-claude-parked:@0.%1"
			writeClaudeRecord(t, configDir, claudeSessionRecord{PID: pid, PeerProtocol: 1, Tmux: canonical, MessagingSocketPath: parked.Addr().String(), Kind: "interactive", ParkedJobID: "job1"})
			if tc.writeJob {
				writeClaudeRecord(t, configDir, claudeSessionRecord{PID: tc.jobPID, PeerProtocol: 1, MessagingSocketPath: job.Addr().String(), Kind: "bg", JobID: "job1"})
			}
			var sent []string
			base := idleAndSendRunner(&sent)
			svc := newService(store, &mockRunner{fn: func(ctx context.Context, args ...string) (string, error) {
				if len(args) > 0 && args[0] == "display-message" && strings.Contains(args[len(args)-1], "#{pane_pid}") {
					return strconv.Itoa(pid) + "\t" + canonical, nil
				}
				return base.Run(ctx, args...)
			}})
			delivery, err := svc.Relay(t.Context(), "qm-claude-parked", "hello")
			if err != nil {
				t.Fatal(err)
			}
			if delivery.Delivery != tc.want {
				t.Fatalf("parked Claude delivery = %q, want %q (tmux = %v)", delivery, tc.want, sent)
			}
			accepted := func(listener *net.UnixListener) bool {
				t.Helper()
				if err := listener.SetDeadline(time.Now().Add(100 * time.Millisecond)); err != nil {
					t.Fatal(err)
				}
				conn, err := listener.Accept()
				if err != nil {
					return false
				}
				conn.Close()
				return true
			}
			if accepted(parked) {
				t.Fatal("frame went to the parked client's socket")
			}
			if got := accepted(job); got != (tc.want == DeliveryAccepted) {
				t.Fatalf("job socket accepted = %v, want %v", got, tc.want == DeliveryAccepted)
			}
		})
	}
}

func TestClaudeInboundProjectRestriction(t *testing.T) {
	root := t.TempDir()
	child := filepath.Join(root, "sub")
	if err := os.MkdirAll(filepath.Join(root, ".claude"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(child, 0o700); err != nil {
		t.Fatal(err)
	}
	store := setupStore(t)
	createManifest(t, store, "qm-restricted-claude", "claude", "worker")
	if err := store.Update("qm-restricted-claude", func(m *state.Manifest) { m.Cwd = child }); err != nil {
		t.Fatal(err)
	}
	var sent []string
	base := idleAndSendRunner(&sent)
	var probedNativeInbox bool
	svc := newService(store, &mockRunner{fn: func(ctx context.Context, args ...string) (string, error) {
		if args[0] == "display-message" && strings.Contains(args[len(args)-1], "#{pane_pid}") {
			probedNativeInbox = true
		}
		return base.Run(ctx, args...)
	}})
	for _, value := range []string{"hold", "refuse"} {
		t.Run(value, func(t *testing.T) {
			if err := os.WriteFile(filepath.Join(root, ".claude", "settings.json"), []byte(`{"crossSessionInbound":"`+value+`"}`), 0o600); err != nil {
				t.Fatal(err)
			}
			sent = nil
			delivery, err := svc.Relay(t.Context(), "qm-restricted-claude", "hello")
			if err != nil {
				t.Fatal(err)
			}
			if probedNativeInbox || delivery.Delivery != DeliverySubmitted || len(sent) != 1 || sent[0] != "[FROM:external] hello" {
				t.Fatalf("restricted Claude delivery = %q, probed native inbox = %v, tmux fallback = %v", delivery, probedNativeInbox, sent)
			}
		})
	}
}

func TestClaudeUndecidableSettingsUseTmux(t *testing.T) {
	for _, tc := range []struct {
		name  string
		setup func(string) error
	}{
		{"malformed", func(path string) error { return os.WriteFile(path, []byte(`{"crossSessionInbound":`), 0o600) }},
		{"unreadable", func(path string) error { return os.Mkdir(path, 0o700) }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			cwd := t.TempDir()
			if err := os.Mkdir(filepath.Join(cwd, ".claude"), 0o700); err != nil {
				t.Fatal(err)
			}
			if err := tc.setup(filepath.Join(cwd, ".claude", "settings.json")); err != nil {
				t.Fatal(err)
			}
			store := setupStore(t)
			createManifest(t, store, "qm-claude-settings", "claude", "worker")
			if err := store.Update("qm-claude-settings", func(m *state.Manifest) { m.Cwd = cwd }); err != nil {
				t.Fatal(err)
			}
			var sent []string
			svc := newService(store, idleAndSendRunner(&sent))
			delivery, err := svc.Relay(t.Context(), "qm-claude-settings", "hello")
			if err != nil {
				t.Fatal(err)
			}
			if delivery.Delivery != DeliverySubmitted {
				t.Fatalf("undecidable Claude delivery = %q, want %q", delivery, DeliverySubmitted)
			}
			if len(sent) != 1 || sent[0] != "[FROM:external] hello" {
				t.Fatalf("Claude tmux fallback = %v", sent)
			}
		})
	}
}

// headlessClaudeFixture sets up a headless Claude worker whose pane runs a
// launcher (the pane pid) and whose Claude is a separate child process (the
// launcher's recorded child pid).
type headlessClaudeFixture struct {
	svc        *Service
	sent       *[]string
	configDir  string
	runtimeDir string
	panePID    int // 0 reports a pane with no process, as tmux does once it has exited
	childPID   int
	canonical  string
	listener   net.Listener
	// identityQueries counts the pane identity queries tmux was asked.
	identityQueries int
}

func newHeadlessClaudeFixture(t *testing.T, id string) *headlessClaudeFixture {
	t.Helper()
	store := setupStore(t)
	configDir, listener := claudeInbox(t)
	runtimeDir := filepath.Join(configDir, id)
	if err := os.Mkdir(runtimeDir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := store.Create(state.Manifest{
		SessionID: id, TmuxServer: "dev_previous", Title: id, Cwd: "/tmp", SessionType: "worker",
		RuntimeDir: runtimeDir,
		Agents: []state.AgentManifest{
			{Name: "claude", Role: agentRole, CLI: "/usr/bin/claude", Window: 1, Mode: state.ModeHeadless},
		},
	}); err != nil {
		t.Fatal(err)
	}
	f := &headlessClaudeFixture{
		configDir: configDir, runtimeDir: runtimeDir,
		panePID: os.Getppid(), childPID: os.Getpid(),
		canonical: id + ":@0.%1", listener: listener, sent: new([]string),
	}
	base := idleAndSendRunner(f.sent)
	f.svc = newService(store, &mockRunner{fn: func(ctx context.Context, args ...string) (string, error) {
		if len(args) > 0 && args[0] == "display-message" && strings.Contains(args[len(args)-1], "#{pane_pid}") {
			f.identityQueries++
			if f.panePID == 0 {
				return "\t" + f.canonical, nil // how tmux reports a pane whose process has exited
			}
			return strconv.Itoa(f.panePID) + "\t" + f.canonical, nil
		}
		return base.Run(ctx, args...)
	}})
	return f
}

func (f *headlessClaudeFixture) writeRecord(t *testing.T, pid int, canonical string) {
	t.Helper()
	writeClaudeRecord(t, f.configDir, claudeSessionRecord{PID: pid, PeerProtocol: 1, Tmux: canonical, MessagingSocketPath: f.listener.Addr().String()})
}

func TestClaudeHeadlessDeliversToLauncherChild(t *testing.T) {
	f := newHeadlessClaudeFixture(t, "qm-claude-headless")
	// Only the child (Claude under the launcher) has a session record.
	f.writeRecord(t, f.childPID, f.canonical)
	if err := launcher.WriteChildPID(f.runtimeDir, f.childPID); err != nil {
		t.Fatal(err)
	}
	received := receiveClaudeFrame(f.listener)
	delivery, err := f.svc.Relay(t.Context(), "qm-claude-headless", "hello")
	if err != nil {
		t.Fatal(err)
	}
	if delivery.Delivery != DeliveryAccepted {
		t.Fatalf("delivery = %q, want %q", delivery, DeliveryAccepted)
	}
	if frame := <-received; !strings.Contains(frame.Message.Content, "[FROM:external] hello") {
		t.Fatalf("frame = %+v", frame)
	}
	if len(*f.sent) != 0 {
		t.Fatalf("a headless worker was typed into: %v", *f.sent)
	}
}

func TestClaudeHeadlessNeverFallsBackToTmux(t *testing.T) {
	cases := map[string]func(t *testing.T, f *headlessClaudeFixture){
		"no session record for the launcher's child": func(t *testing.T, f *headlessClaudeFixture) {
			if err := launcher.WriteChildPID(f.runtimeDir, f.childPID); err != nil {
				t.Fatal(err)
			}
		},
		"no launcher child recorded": func(t *testing.T, f *headlessClaudeFixture) {},
		"record names another pane": func(t *testing.T, f *headlessClaudeFixture) {
			f.writeRecord(t, f.childPID, "someone-else:@9.%9")
			if err := launcher.WriteChildPID(f.runtimeDir, f.childPID); err != nil {
				t.Fatal(err)
			}
		},
	}
	for name, setup := range cases {
		t.Run(name, func(t *testing.T) {
			f := newHeadlessClaudeFixture(t, "qm-claude-nofallback")
			setup(t, f)
			delivery, err := f.svc.Relay(t.Context(), "qm-claude-nofallback", "hello")
			if err == nil {
				t.Fatalf("delivery = %q with no error; a headless worker has no keystroke path", delivery)
			}
			if !strings.Contains(err.Error(), "headless Claude is not accepting messages") && !strings.Contains(err.Error(), "pane") {
				t.Errorf("err = %v", err)
			}
			if strings.Contains(err.Error(), "keystroke") {
				t.Errorf("err = %v; a headless worker's refusal does not mention tmux keystrokes", err)
			}
			if len(*f.sent) != 0 {
				t.Fatalf("keystrokes were sent to a headless worker: %v", *f.sent)
			}
		})
	}
}

// A send within a second of a spawn or Continue reaches a Claude that has not yet
// written its session record: it waits for the inbox instead of failing.
func TestClaudeHeadlessSendWaitsForAClaudeThatIsStillStarting(t *testing.T) {
	f := newHeadlessClaudeFixture(t, "qm-claude-starting")
	f.svc.inboxWait = 5 * time.Second
	received := receiveClaudeFrame(f.listener)
	go func() {
		time.Sleep(300 * time.Millisecond)
		f.writeRecord(t, f.childPID, f.canonical)
		_ = launcher.WriteChildPID(f.runtimeDir, f.childPID)
	}()
	delivery, err := f.svc.Relay(t.Context(), "qm-claude-starting", "early")
	if err != nil || delivery.Delivery != DeliveryAccepted {
		t.Fatalf("send during startup = %q, %v; want it to wait and be accepted", delivery, err)
	}
	if frame := <-received; !strings.Contains(frame.Message.Content, "early") {
		t.Fatalf("frame = %+v", frame)
	}
	if len(*f.sent) != 0 {
		t.Fatalf("a headless worker was typed into: %v", *f.sent)
	}
}

// A headless worker whose launcher has exited leaves its pane behind (remain-on-exit).
// A send fails at once with a "not running" error, not after the inbox wait, and
// never types into the dead pane. `send all` is sequential, so a wait here costs the
// whole broadcast one inbox wait for every dead worker.
func TestClaudeHeadlessSendToAnExitedLauncherFailsAtOnce(t *testing.T) {
	cases := map[string]func(t *testing.T, f *headlessClaudeFixture){
		"tmux reports the pane with no process": func(t *testing.T, f *headlessClaudeFixture) { f.panePID = 0 },
		"the pane's pid no longer exists": func(t *testing.T, f *headlessClaudeFixture) {
			cmd := exec.Command("true")
			if err := cmd.Run(); err != nil {
				t.Fatal(err)
			}
			f.panePID = cmd.Process.Pid
		},
	}
	for name, setup := range cases {
		t.Run(name, func(t *testing.T) {
			f := newHeadlessClaudeFixture(t, "qm-claude-exited")
			f.svc.inboxWait = 5 * time.Second
			setup(t, f)
			started := time.Now()
			delivery, err := f.svc.Relay(t.Context(), "qm-claude-exited", "hello")
			if err == nil {
				t.Fatalf("delivery = %q with no error; a dead launcher takes nothing", delivery)
			}
			if !errors.Is(err, agent.ErrWorkerNotRunning) || !strings.Contains(err.Error(), "questmaster session continue qm-claude-exited") {
				t.Errorf("err = %v, want a not-running error that says how to restart the worker", err)
			}
			if elapsed := time.Since(started); elapsed > time.Second {
				t.Errorf("the send took %s, want it to fail at once, not after the 5s inbox wait", elapsed)
			}
			if len(*f.sent) != 0 {
				t.Fatalf("keystrokes were sent to a dead headless pane: %v", *f.sent)
			}
			if f.identityQueries > 2 {
				t.Errorf("the pane identity was queried %d times, want it resolved once", f.identityQueries)
			}
		})
	}
}

// A send waits for a launcher that is still starting by resolving the pane once,
// not on every 100ms poll.
func TestClaudeHeadlessSendWaitResolvesThePaneOnce(t *testing.T) {
	f := newHeadlessClaudeFixture(t, "qm-claude-pinned")
	f.svc.inboxWait = 5 * time.Second
	go func() {
		conn, err := f.listener.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		// Read the frame before closing: a close that lands first breaks the send's
		// write with EPIPE.
		_, _ = bufio.NewReader(conn).ReadBytes('\n')
	}()
	go func() {
		time.Sleep(600 * time.Millisecond)
		f.writeRecord(t, f.childPID, f.canonical)
		_ = launcher.WriteChildPID(f.runtimeDir, f.childPID)
	}()
	delivery, err := f.svc.Relay(t.Context(), "qm-claude-pinned", "early")
	if err != nil || delivery.Delivery != DeliveryAccepted {
		t.Fatalf("send during startup = %q, %v; want it to wait and be accepted", delivery, err)
	}
	if f.identityQueries != 1 {
		t.Errorf("the pane identity was queried %d times over a 600ms wait, want once", f.identityQueries)
	}
}

func TestClaudeTUIWorkerStillFallsBackToTmux(t *testing.T) {
	f := newHeadlessClaudeFixture(t, "qm-claude-tuifallback")
	store := f.svc.store
	if err := store.Update("qm-claude-tuifallback", func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
		t.Fatal(err)
	}
	// No record anywhere: a TUI worker is typed into, as before.
	delivery, err := f.svc.Relay(t.Context(), "qm-claude-tuifallback", "hello")
	if err != nil {
		t.Fatal(err)
	}
	if delivery.Delivery != DeliverySubmitted || len(*f.sent) == 0 {
		t.Fatalf("delivery = %q, sent = %v", delivery, *f.sent)
	}
}

// serveLauncher stands in for a headless worker's launcher, answering "answer"
// requests with reply and recording their text.
func serveLauncher(t *testing.T, dir string, reply func(text string) (launcher.Response, error)) *[]string {
	t.Helper()
	server, err := launcher.Listen(dir)
	if err != nil {
		t.Fatal(err)
	}
	var mu sync.Mutex
	var texts []string
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		server.Serve(ctx, func(_ context.Context, req launcher.Request) (launcher.Response, func(), error) {
			mu.Lock()
			texts = append(texts, req.Op+":"+req.Text)
			mu.Unlock()
			resp, err := reply(req.Text)
			return resp, nil, err
		})
		close(done)
	}()
	t.Cleanup(func() { cancel(); <-done; server.Close() })
	return &texts
}

// Claude's headless worker has no ask-user tool, so its launcher holds no
// question: a message is never offered to it as an answer.
func TestClaudeHeadlessMessageIsNeverOfferedToItsLauncher(t *testing.T) {
	f := newHeadlessClaudeFixture(t, "qm-claude-noquestion")
	f.writeRecord(t, f.childPID, f.canonical)
	if err := launcher.WriteChildPID(f.runtimeDir, f.childPID); err != nil {
		t.Fatal(err)
	}
	texts := serveLauncher(t, f.runtimeDir, func(string) (launcher.Response, error) {
		return launcher.Response{OK: true, Answered: true}, nil
	})
	received := receiveClaudeFrame(f.listener)
	delivery, err := f.svc.Relay(t.Context(), "qm-claude-noquestion", "Blue")
	if err != nil || delivery.Delivery != DeliveryAccepted {
		t.Fatalf("delivery = %q, %v", delivery, err)
	}
	if frame := <-received; !strings.Contains(frame.Message.Content, "Blue") {
		t.Fatalf("frame = %+v", frame)
	}
	if len(*texts) != 0 {
		t.Fatalf("a message to a headless Claude was offered to its launcher: %q", *texts)
	}
}

func TestClaudeTUIWorkerMessageNeverAsksALauncher(t *testing.T) {
	f := newHeadlessClaudeFixture(t, "qm-claude-tuianswer")
	store := f.svc.store
	if err := store.Update("qm-claude-tuianswer", func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
		t.Fatal(err)
	}
	f.writeRecord(t, f.panePID, f.canonical)
	texts := serveLauncher(t, f.runtimeDir, func(string) (launcher.Response, error) {
		return launcher.Response{OK: true, Answered: true}, nil
	})
	// The inbox reads the frame before it closes: a write to a socket the peer
	// already closed can fail, and the send is not what this test is about.
	received := make(chan struct{})
	go func() {
		defer close(received)
		if conn, err := f.listener.Accept(); err == nil {
			defer conn.Close()
			_, _ = bufio.NewReader(conn).ReadBytes('\n')
		}
	}()
	if _, err := f.svc.Relay(t.Context(), "qm-claude-tuianswer", "Blue"); err != nil {
		t.Fatal(err)
	}
	<-received
	if len(*texts) != 0 {
		t.Fatalf("a TUI worker's message reached a launcher: %q", *texts)
	}
}
