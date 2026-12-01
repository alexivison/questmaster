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
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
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
	if delivery != DeliveryAccepted {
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
			if delivery != tc.want {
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
			if probedNativeInbox || delivery != DeliverySubmitted || len(sent) != 1 || sent[0] != "[FROM:external] hello" {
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
			if delivery != DeliverySubmitted {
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
	if delivery != DeliveryAccepted {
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
			if delivery != tc.want || len(*typed) != tc.wantTyped {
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
	if delivery != DeliveryAccepted || len(sent) != 0 {
		t.Fatalf("delivery = %q, tmux fallback = %v; want the recorded socket to accept it", delivery, sent)
	}
	if _, err := os.Lstat(filepath.Join("/tmp", id)); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("/tmp/%s exists: %v", id, err)
	}
}
