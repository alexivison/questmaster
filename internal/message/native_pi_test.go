//go:build linux || darwin

package message

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/state/statetest"
)

type piMessageRequest struct {
	ID      string `json:"id"`
	Message string `json:"message"`
}

// piRuntimeDir is a private runtime directory, named as a session, short enough for pi.sock.
func piRuntimeDir(t *testing.T) string {
	t.Helper()
	dir := statetest.ShortDir(t, "qm-native-pi-")
	if err := os.Chmod(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	return dir
}

// listenPiSocket listens on dir's pi.sock.
func listenPiSocket(t *testing.T, dir string) net.Listener {
	t.Helper()
	socket := filepath.Join(dir, "pi.sock")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	if err := os.Chmod(socket, 0o600); err != nil {
		t.Fatal(err)
	}
	return listener
}

// createPiWorker records a Pi worker whose runtime directory is dir.
func createPiWorker(t *testing.T, store *state.Store, id, dir string) {
	t.Helper()
	createManifest(t, store, id, "pi", "worker")
	setAgent(t, store, id, "pi")
	if err := store.Update(id, func(m *state.Manifest) { m.RuntimeDir = dir }); err != nil {
		t.Fatal(err)
	}
}

func TestPiReceiptIsUnconfirmedAndNeverRetried(t *testing.T) {
	runtime := piRuntimeDir(t)
	listener := listenPiSocket(t, runtime)
	store := setupStore(t)
	id := filepath.Base(runtime)
	createPiWorker(t, store, id, runtime)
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
	runtime := piRuntimeDir(t)
	listener := listenPiSocket(t, runtime)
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
	createPiWorker(t, store, id, runtime)
	var typed []string
	return newService(store, idleAndSendRunner(&typed)), &typed, id
}

type failingConn struct{ net.Conn }

func (f *failingConn) Write([]byte) (int, error)   { return 1, errors.New("write failed") }
func (f *failingConn) SetDeadline(time.Time) error { return nil }
func (f *failingConn) Close() error                { return nil }

// A session that records its runtime directory takes Pi's socket from there.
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
	listener := listenPiSocket(t, dir)
	createPiWorker(t, store, id, dir)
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
	runtime := piRuntimeDir(t)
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
		f.listener = listenPiSocket(t, runtime)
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
