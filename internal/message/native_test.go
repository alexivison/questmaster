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

type piMessageRequest struct {
	ID      string `json:"id"`
	Message string `json:"message"`
}

func TestClaudeNativeWritesFrameWithoutTmux(t *testing.T) {
	store := setupStore(t)
	createManifest(t, store, "qm-claude-native", "claude", "worker")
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
	svc := newService(store, runner)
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
	delivery, err := svc.Relay(t.Context(), "qm-claude-native", "hello")
	if err != nil {
		t.Fatal(err)
	}
	if delivery.Delivery != DeliveryAccepted {
		t.Fatalf("Claude native delivery = %q, want %q", delivery, DeliveryAccepted)
	}
	frame := <-received
	if frame.Message.Content != "<cross-session-message from-name=\"Questmaster\">\n[FROM:external] hello\n</cross-session-message>" || len(sent) != 0 {
		t.Fatalf("frame = %+v, tmux = %v", frame, sent)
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
			configDir, err := os.MkdirTemp("/tmp", "qm-claude-parked-")
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { os.RemoveAll(configDir) })
			t.Setenv("CLAUDE_CONFIG_DIR", configDir)
			sessionsDir := filepath.Join(configDir, "sessions")
			if err := os.Mkdir(sessionsDir, 0o700); err != nil {
				t.Fatal(err)
			}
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
			writeRecord := func(record claudeSessionRecord) {
				t.Helper()
				data, _ := json.Marshal(record)
				if err := os.WriteFile(filepath.Join(sessionsDir, strconv.Itoa(record.PID)+".json"), data, 0o600); err != nil {
					t.Fatal(err)
				}
			}
			parked := listen("parked.sock")
			job := listen("job.sock")
			pid := os.Getpid()
			canonical := "qm-claude-parked:@0.%1"
			writeRecord(claudeSessionRecord{PID: pid, PeerProtocol: 1, Tmux: canonical, MessagingSocketPath: parked.Addr().String(), Kind: "interactive", ParkedJobID: "job1"})
			if tc.writeJob {
				writeRecord(claudeSessionRecord{PID: tc.jobPID, PeerProtocol: 1, MessagingSocketPath: job.Addr().String(), Kind: "bg", JobID: "job1"})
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

func TestPiReceiptIsUnconfirmedAndNeverRetried(t *testing.T) {
	runtime, err := os.MkdirTemp("/tmp", "qm-native-pi-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(runtime) })
	if err := os.Chmod(runtime, 0o700); err != nil {
		t.Fatal(err)
	}
	socket := filepath.Join(runtime, "pi.sock")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	if err := os.Chmod(socket, 0o600); err != nil {
		t.Fatal(err)
	}
	store := setupStore(t)
	id := filepath.Base(runtime)
	createManifest(t, store, id, "pi", "worker")
	setAgent(t, store, id, "pi")
	if err := store.Update(id, func(m *state.Manifest) { m.RuntimeDir = runtime }); err != nil {
		t.Fatal(err)
	}
	var sent []string
	svc := newService(store, idleAndSendRunner(&sent))
	got := make(chan string, 1)
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		var request piMessageRequest
		_ = json.NewDecoder(conn).Decode(&request)
		got <- request.Message
		_, _ = conn.Write([]byte(`{"id":"` + request.ID + `","status":"unconfirmed"}` + "\n"))
	}()
	message := strings.Repeat("x", LargeMessageThreshold+1)
	delivery, err := svc.Relay(t.Context(), id, message)
	if err != nil {
		t.Fatal(err)
	}
	if delivery.Delivery != DeliveryAccepted {
		t.Fatalf("Pi unconfirmed acknowledgment delivery = %q, want %q", delivery, DeliveryAccepted)
	}
	if <-got != "[FROM:external] "+message || len(sent) != 0 {
		t.Fatalf("Pi native message or tmux fallback wrong: %v", sent)
	}
	svc.dial = func(context.Context, string, string) (net.Conn, error) {
		return &failingConn{}, nil
	}
	if _, err := svc.Relay(t.Context(), id, "again"); err == nil || errors.Is(err, agent.ErrInboxUnavailable) {
		t.Fatalf("post-connect error = %v", err)
	}
	if len(sent) != 0 {
		t.Fatalf("post-connect Pi failure retried: %v", sent)
	}
}

// TestPiAcknowledgmentDecidesDelivery pins what each acknowledgment means: a status
// that says Pi took the frame is accepted, a refusal falls back to typed input, and
// anything ambiguous after the write is an error that is never retried.
func TestPiAcknowledgmentDecidesDelivery(t *testing.T) {
	ack := func(status string) func(string) string {
		return func(id string) string { return `{"id":"` + id + `","status":"` + status + `"}` + "\n" }
	}
	cases := []struct {
		name      string
		reply     func(id string) string
		want      Delivery
		wantTyped int
		wantError bool
	}{
		{name: "accepted", reply: ack("accepted"), want: DeliveryAccepted},
		{name: "queued while Pi compacts", reply: ack("queued"), want: DeliveryAccepted},
		{name: "unconfirmed from a sidecar before the status set", reply: ack("unconfirmed"), want: DeliveryAccepted},
		{name: "rejected falls back to typed input", reply: ack("rejected"), want: DeliverySubmitted, wantTyped: 1},
		{name: "unknown status is not retried", reply: ack("maybe"), wantError: true},
		{name: "malformed acknowledgment is not retried", reply: func(string) string { return "not json\n" }, wantError: true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			svc, typed, id := piAckService(t, tc.reply)
			delivery, err := svc.Relay(t.Context(), id, "hello")
			if tc.wantError {
				if err == nil || errors.Is(err, agent.ErrInboxUnavailable) {
					t.Fatalf("Relay error = %v, want a hard error that is not a fallback", err)
				}
			} else if err != nil {
				t.Fatal(err)
			}
			if delivery.Delivery != tc.want || len(*typed) != tc.wantTyped {
				t.Fatalf("delivery = %q, typed fallback = %v; want %q with %d typed", delivery, *typed, tc.want, tc.wantTyped)
			}
		})
	}
}

// piAckService is a worker whose Pi socket answers every frame with reply.
func piAckService(t *testing.T, reply func(id string) string) (*Service, *[]string, string) {
	t.Helper()
	runtime, err := os.MkdirTemp("/tmp", "qm-native-pi-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(runtime) })
	if err := os.Chmod(runtime, 0o700); err != nil {
		t.Fatal(err)
	}
	socket := filepath.Join(runtime, "pi.sock")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	if err := os.Chmod(socket, 0o600); err != nil {
		t.Fatal(err)
	}
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				defer conn.Close()
				var request piMessageRequest
				_ = json.NewDecoder(conn).Decode(&request)
				_, _ = conn.Write([]byte(reply(request.ID)))
			}()
		}
	}()
	store := setupStore(t)
	id := filepath.Base(runtime)
	createManifest(t, store, id, "pi", "worker")
	setAgent(t, store, id, "pi")
	if err := store.Update(id, func(m *state.Manifest) { m.RuntimeDir = runtime }); err != nil {
		t.Fatal(err)
	}
	var typed []string
	return newService(store, idleAndSendRunner(&typed)), &typed, id
}

type failingConn struct{ net.Conn }

func (f *failingConn) Write([]byte) (int, error)   { return 1, errors.New("write failed") }
func (f *failingConn) SetDeadline(time.Time) error { return nil }
func (f *failingConn) Close() error                { return nil }

// A session that records its runtime directory takes Pi's socket from there,
// not from /tmp/<id>.
func TestPiDeliveryUsesTheRecordedRuntimeDir(t *testing.T) {
	// Not t.TempDir: its path carries the test name and can exceed the
	// 103-byte socket limit.
	root, err := os.MkdirTemp("", "qmp")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(root) })
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	id := state.NewSessionID(time.Now().UnixNano())
	dir := state.NewRuntimeDir(root, id)
	if err := state.EnsureRuntimeDir(dir); err != nil {
		t.Fatal(err)
	}
	listener, err := net.Listen("unix", filepath.Join(dir, "pi.sock"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	if err := os.Chmod(filepath.Join(dir, "pi.sock"), 0o600); err != nil {
		t.Fatal(err)
	}
	createManifest(t, store, id, "pi", "worker")
	setAgent(t, store, id, "pi")
	if err := store.Update(id, func(m *state.Manifest) { m.RuntimeDir = dir }); err != nil {
		t.Fatal(err)
	}
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		var request piMessageRequest
		_ = json.NewDecoder(conn).Decode(&request)
		_, _ = conn.Write([]byte(`{"id":"` + request.ID + `","status":"unconfirmed"}` + "\n"))
	}()
	var sent []string
	delivery, err := newService(store, idleAndSendRunner(&sent)).Relay(t.Context(), id, "hello")
	if err != nil {
		t.Fatal(err)
	}
	if delivery.Delivery != DeliveryAccepted || len(sent) != 0 {
		t.Fatalf("delivery = %q, tmux fallback = %v; want the recorded socket to accept it", delivery, sent)
	}
	if _, err := os.Lstat(filepath.Join("/tmp", id)); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("/tmp/%s exists: %v", id, err)
	}
}

// headlessClaudeFixture sets up a headless Claude worker whose pane runs a
// launcher (the pane pid) and whose Claude is a separate child process (the
// launcher's recorded child pid).
type headlessClaudeFixture struct {
	svc         *Service
	sent        *[]string
	sessionsDir string
	configDir   string
	runtimeDir  string
	panePID     int // 0 reports a pane with no process, as tmux does once it has exited
	childPID    int
	canonical   string
	listener    net.Listener
	// identityQueries counts the pane identity queries tmux was asked.
	identityQueries int
}

func newHeadlessClaudeFixture(t *testing.T, id string) *headlessClaudeFixture {
	t.Helper()
	store := setupStore(t)
	configDir, err := os.MkdirTemp("/tmp", "qm-claude-headless-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(configDir) })
	t.Setenv("CLAUDE_CONFIG_DIR", configDir)
	sessionsDir := filepath.Join(configDir, "sessions")
	if err := os.Mkdir(sessionsDir, 0o700); err != nil {
		t.Fatal(err)
	}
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
	listener, err := net.Listen("unix", filepath.Join(configDir, "inbox.sock"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	if err := os.Chmod(listener.Addr().String(), 0o600); err != nil {
		t.Fatal(err)
	}
	f := &headlessClaudeFixture{
		sessionsDir: sessionsDir, configDir: configDir, runtimeDir: runtimeDir,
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
	data, _ := json.Marshal(claudeSessionRecord{PID: pid, PeerProtocol: 1, Tmux: canonical, MessagingSocketPath: f.listener.Addr().String()})
	if err := os.WriteFile(filepath.Join(f.sessionsDir, strconv.Itoa(pid)+".json"), data, 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestClaudeHeadlessDeliversToLauncherChild(t *testing.T) {
	f := newHeadlessClaudeFixture(t, "qm-claude-headless")
	// Only the child (Claude under the launcher) has a session record.
	f.writeRecord(t, f.childPID, f.canonical)
	if err := launcher.WriteChildPID(f.runtimeDir, f.childPID); err != nil {
		t.Fatal(err)
	}
	received := make(chan claudeMessageFrame, 1)
	go func() {
		conn, err := f.listener.Accept()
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
	received := make(chan claudeMessageFrame, 1)
	go func() {
		conn, err := f.listener.Accept()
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
	received := make(chan claudeMessageFrame, 1)
	go func() {
		conn, err := f.listener.Accept()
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

// headlessPiFixture sets up a headless Pi worker. Its extension's socket is in
// the runtime directory when listen is set, next to the launcher's.
type headlessPiFixture struct {
	svc      *Service
	id       string
	runtime  string
	sent     *[]string
	listener net.Listener
}

func newHeadlessPiFixture(t *testing.T, listen bool) *headlessPiFixture {
	t.Helper()
	runtime, err := os.MkdirTemp("/tmp", "qm-pi-headless-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(runtime) })
	if err := os.Chmod(runtime, 0o700); err != nil {
		t.Fatal(err)
	}
	id := filepath.Base(runtime)
	store := setupStore(t)
	if err := store.Create(state.Manifest{
		SessionID: id, TmuxServer: "dev_previous", Title: id, Cwd: "/tmp", SessionType: "worker",
		RuntimeDir: runtime,
		Agents:     []state.AgentManifest{{Name: "pi", Role: agentRole, CLI: "/usr/bin/pi", Window: 1, Mode: state.ModeHeadless}},
	}); err != nil {
		t.Fatal(err)
	}
	f := &headlessPiFixture{id: id, runtime: runtime, sent: new([]string)}
	f.svc = newService(store, idleAndSendRunner(f.sent))
	if listen {
		socket := filepath.Join(runtime, "pi.sock")
		if f.listener, err = net.Listen("unix", socket); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { f.listener.Close() })
		if err := os.Chmod(socket, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	return f
}

// acknowledge takes one frame and answers it with status. A connection that
// sends no frame is the readiness probe, and is closed.
func (f *headlessPiFixture) acknowledge(status string) <-chan string {
	got := make(chan string, 1)
	go func() {
		for {
			conn, err := f.listener.Accept()
			if err != nil {
				return
			}
			var request piMessageRequest
			_ = json.NewDecoder(conn).Decode(&request)
			if request.Message == "" {
				conn.Close()
				continue
			}
			got <- request.Message
			_, _ = conn.Write([]byte(`{"id":"` + request.ID + `","status":"` + status + `"}` + "\n"))
			conn.Close()
			return
		}
	}()
	return got
}

func TestPiHeadlessDeliversThroughTheExtensionSocket(t *testing.T) {
	f := newHeadlessPiFixture(t, true)
	got := f.acknowledge("accepted")
	delivery, err := f.svc.Relay(t.Context(), f.id, "hello")
	if err != nil {
		t.Fatal(err)
	}
	if delivery.Delivery != DeliveryAccepted {
		t.Fatalf("delivery = %q, want %q", delivery, DeliveryAccepted)
	}
	if msg := <-got; msg != "[FROM:external] hello" {
		t.Fatalf("frame = %q", msg)
	}
	if len(*f.sent) != 0 {
		t.Fatalf("a headless worker was typed into: %v", *f.sent)
	}
}

func TestPiHeadlessNeverFallsBackToTmux(t *testing.T) {
	cases := map[string]func(f *headlessPiFixture){
		"no extension socket": func(f *headlessPiFixture) {},
		"a refused frame":     func(f *headlessPiFixture) { f.acknowledge("rejected") },
	}
	for name, setup := range cases {
		t.Run(name, func(t *testing.T) {
			f := newHeadlessPiFixture(t, name != "no extension socket")
			setup(f)
			delivery, err := f.svc.Relay(t.Context(), f.id, "hello")
			if err == nil {
				t.Fatalf("delivery = %q with no error; a headless worker has no keystroke path", delivery)
			}
			if !strings.Contains(err.Error(), "headless Pi is not accepting messages") || strings.Contains(err.Error(), "keystroke") {
				t.Errorf("err = %v", err)
			}
			if len(*f.sent) != 0 {
				t.Fatalf("keystrokes were sent to a headless worker: %v", *f.sent)
			}
		})
	}
}

// A send during Pi's start-up waits for the extension's socket.
// bindPrivate binds a Unix socket with owner-only permissions at a temporary name
// and returns publish, which moves it to path in one step. net.Listen leaves the
// socket at the umask's permissions until a Chmod, and a sender that sees it in
// that window refuses it; the Pi extension avoids the window by binding under a
// 0077 umask, which a test cannot set for the whole process.
func bindPrivate(path string) (listener net.Listener, publish func() error, err error) {
	tmp := path + ".bind"
	if listener, err = net.Listen("unix", tmp); err != nil {
		return nil, nil, err
	}
	if err = os.Chmod(tmp, 0o600); err != nil {
		listener.Close()
		return nil, nil, err
	}
	return listener, func() error { return os.Rename(tmp, path) }, nil
}

func TestPiHeadlessSendWaitsForAPiThatIsStillStarting(t *testing.T) {
	f := newHeadlessPiFixture(t, false)
	f.svc.inboxWait = 5 * time.Second
	socket := filepath.Join(f.runtime, "pi.sock")
	got := make(chan string, 1)
	go func() {
		time.Sleep(300 * time.Millisecond)
		listener, publish, err := bindPrivate(socket)
		if err != nil {
			return
		}
		defer listener.Close()
		if err := publish(); err != nil {
			return
		}
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			var request piMessageRequest
			if json.NewDecoder(conn).Decode(&request) == nil && request.Message != "" {
				got <- request.Message
				_, _ = conn.Write([]byte(`{"id":"` + request.ID + `","status":"accepted"}` + "\n"))
				conn.Close()
				return
			}
			conn.Close() // the readiness probe sends no frame
		}
	}()
	delivery, err := f.svc.Relay(t.Context(), f.id, "early")
	if err != nil || delivery.Delivery != DeliveryAccepted {
		t.Fatalf("send during startup = %q, %v; want it to wait and be accepted", delivery, err)
	}
	if msg := <-got; msg != "[FROM:external] early" {
		t.Fatalf("frame = %q", msg)
	}
	if len(*f.sent) != 0 {
		t.Fatalf("a headless worker was typed into: %v", *f.sent)
	}
}

func TestPiTUIWorkerStillFallsBackToTmux(t *testing.T) {
	f := newHeadlessPiFixture(t, false)
	if err := f.svc.store.Update(f.id, func(m *state.Manifest) { m.Agents[0].Mode = state.ModeTUI }); err != nil {
		t.Fatal(err)
	}
	delivery, err := f.svc.Relay(t.Context(), f.id, "hello")
	if err != nil {
		t.Fatal(err)
	}
	if delivery.Delivery != DeliverySubmitted || len(*f.sent) == 0 {
		t.Fatalf("delivery = %q, sent = %v", delivery, *f.sent)
	}
}

func TestPiHeadlessMessageAnswersAnOpenDialog(t *testing.T) {
	f := newHeadlessPiFixture(t, true)
	texts := serveLauncher(t, f.runtime, func(string) (launcher.Response, error) {
		return launcher.Response{OK: true, Answered: true}, nil
	})
	frames := f.acknowledge("accepted")
	delivery, err := f.svc.Relay(t.Context(), f.id, "green")
	if err != nil {
		t.Fatal(err)
	}
	if delivery.Delivery != DeliveryAccepted {
		t.Fatalf("delivery = %q, want %q", delivery, DeliveryAccepted)
	}
	if len(*texts) != 1 || (*texts)[0] != "answer:green" {
		t.Fatalf("the launcher was offered %q, want the bare answer without the sender tag", *texts)
	}
	select {
	case <-frames:
		t.Fatal("an answered message also started a new turn through Pi's socket")
	case <-time.After(150 * time.Millisecond):
	}
	if len(*f.sent) != 0 {
		t.Fatalf("keystrokes sent: %v", *f.sent)
	}
}

// Only the worker's own master and the user answer an open dialog. A message
// from another worker or a peer master is an ordinary message and the dialog
// stays open.
func TestPiHeadlessOnlyTheOwnMasterOrTheUserAnswers(t *testing.T) {
	cases := []struct {
		name     string
		send     func(t *testing.T, f *headlessPiFixture) error
		answered bool
	}{
		{"the worker's master", func(t *testing.T, f *headlessPiFixture) error {
			_, err := f.svc.RelayFrom(t.Context(), "qm-owner-master", f.id, "Blue")
			return err
		}, true},
		{"the user, with no sender", func(t *testing.T, f *headlessPiFixture) error {
			_, err := f.svc.Relay(t.Context(), f.id, "Blue")
			return err
		}, true},
		{"a broadcast from the worker's master", func(t *testing.T, f *headlessPiFixture) error {
			_, err := f.svc.BroadcastFrom(t.Context(), "qm-owner-master", "qm-owner-master", "Blue")
			return err
		}, true},
		{"a peer master", func(t *testing.T, f *headlessPiFixture) error {
			_, err := f.svc.RelayFrom(t.Context(), "qm-peer-master", f.id, "Blue")
			return err
		}, false},
		{"another worker", func(t *testing.T, f *headlessPiFixture) error {
			_, err := f.svc.RelayFrom(t.Context(), "qm-peer-worker", f.id, "Blue")
			return err
		}, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newHeadlessPiFixture(t, true)
			store := f.svc.store
			if err := store.Update(f.id, func(m *state.Manifest) { m.SetExtra("parent_session", "qm-owner-master") }); err != nil {
				t.Fatal(err)
			}
			for _, sender := range []state.Manifest{
				{SessionID: "qm-owner-master", TmuxServer: "dev_previous", Title: "owner", Cwd: "/tmp", SessionType: "master", Workers: []string{f.id},
					Agents: []state.AgentManifest{{Name: "claude", Role: agentRole, CLI: "/usr/bin/claude", Window: 1}}},
				{SessionID: "qm-peer-master", TmuxServer: "dev_previous", Title: "peer", Cwd: "/tmp", SessionType: "master",
					Agents: []state.AgentManifest{{Name: "claude", Role: agentRole, CLI: "/usr/bin/claude", Window: 1}}},
				{SessionID: "qm-peer-worker", TmuxServer: "dev_previous", Title: "peer worker", Cwd: "/tmp", SessionType: "worker",
					Agents: []state.AgentManifest{{Name: "claude", Role: agentRole, CLI: "/usr/bin/claude", Window: 1}}},
			} {
				if err := store.Create(sender); err != nil {
					t.Fatal(err)
				}
			}
			texts := serveLauncher(t, f.runtime, func(string) (launcher.Response, error) {
				return launcher.Response{OK: true, Answered: true}, nil
			})
			frames := f.acknowledge("accepted")
			if err := tc.send(t, f); err != nil {
				t.Fatal(err)
			}
			if tc.answered {
				if len(*texts) != 1 || (*texts)[0] != "answer:Blue" {
					t.Fatalf("the launcher was offered %q, want the bare answer", *texts)
				}
				select {
				case msg := <-frames:
					t.Fatalf("an answer also reached Pi as a message: %q", msg)
				case <-time.After(150 * time.Millisecond):
				}
				return
			}
			if len(*texts) != 0 {
				t.Fatalf("a message from %s was offered as an answer: %q", tc.name, *texts)
			}
			select {
			case msg := <-frames:
				if !strings.Contains(msg, "Blue") {
					t.Fatalf("frame = %q", msg)
				}
			case <-time.After(2 * time.Second):
				t.Fatal("the message was not delivered as an ordinary message")
			}
		})
	}
}
