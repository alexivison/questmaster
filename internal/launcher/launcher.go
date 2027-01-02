//go:build linux || darwin

// Package launcher is the harness-neutral half of a headless session. A launcher
// is the pane's process: it runs the harness without a terminal UI, prints
// nothing to the pane, and takes commands from Questmaster on a private control
// socket in the session's runtime directory. Each harness supplies its own
// launcher (see internal/claudeheadless) and the handler for the commands.
//
// Control protocol: one newline-terminated JSON request per connection and one
// JSON reply, each at most 1 MiB. The reply is flushed before the handler's
// follow-up runs, so a command that replaces the launcher process still answers
// its caller. Four requests exist:
//
//	{"op":"message","text":"..."} reply {"ok":true}
//
//	{"op":"tui"}                 reply {"ok":true,"mode":"tui"}
//	{"op":"answer","text":"..."} reply {"ok":true,"answered":true|false}
//	{"op":"interrupt"}           reply {"ok":true,"outcome":"...","reason":"..."}
//
// "message" hands the harness a message. Only a launcher that is the harness's
// own inbox takes it (internal/acpheadless); the others' harnesses open a
// native socket of their own. ok means the launcher took it.
//
// "interrupt" stops the turn in flight and leaves the harness running, ready for
// the next message. outcome is one of the Outcome constants.
//
// "answer" hands text to the question the harness is waiting on (a Pi extension
// dialog, a Codex request). Claude's launcher has none: its worker's ask-user
// tool is disallowed. answered=false means no question is open and the text is an
// ordinary message. Any request can instead get
// {"ok":false,"error":"..."}.
//
// A launcher reports each question it holds to the worker's master and, once that
// report has arrived, marks the question held (Held, HeldName). The
// worker-attention job withholds its blocked alert only while the marker exists
// (QuestionHeld), so a question whose report failed is still alerted.
//
// The launcher also records the PID of the harness process it supervises in
// ChildPIDName, for the senders that find a harness through the pane's process.
package launcher

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

const (
	// SocketName is the control socket inside a runtime directory.
	SocketName = "ctl.sock"
	// ChildPIDName holds the PID of the harness process the launcher supervises.
	ChildPIDName = "launcher-child.pid"

	// OpTUI asks a headless launcher to stop its harness and resume the same
	// conversation as an interactive TUI in the pane, permanently.
	OpTUI = "tui"
	// OpAnswer gives the question the harness is waiting on its answer.
	OpAnswer = "answer"
	// OpInterrupt stops the turn in flight and leaves the harness running.
	OpInterrupt = "interrupt"
	// OpMessage gives the harness a message.
	OpMessage = "message"

	// What an interrupt came to. OutcomeInterrupted: the turn was seen to end, or
	// the harness acknowledged it. OutcomeRequested: sent, its effect not
	// confirmed. OutcomeIdle: no turn was running, nothing sent. OutcomeRefused:
	// nothing sent. Every outcome but the first and the third has a reason.
	OutcomeInterrupted = "interrupted"
	OutcomeRequested   = "requested"
	OutcomeIdle        = "idle"
	OutcomeRefused     = "refused"

	// QueuedStoppedReason is what an interrupted outcome says when the turns that
	// queued messages started were stopped too.
	QueuedStoppedReason = "Messages that were queued for it were stopped too; it reads them with its next message."

	// MaxTextBytes bounds the text of an answer; the caller treats a longer
	// message as an ordinary one.
	MaxTextBytes = 32 << 10
	// maxMessageBytes bounds one request or reply line, and with it the text of a
	// message once encoded. It is also room for MaxTextBytes of text escaped at
	// its worst (six bytes a character).
	maxMessageBytes = 1 << 20
	// maxUnixSocketPath is the longest path a Unix socket binds: sun_path is
	// 104 bytes on macOS, NUL included.
	maxUnixSocketPath = 103
)

// requestTimeout bounds how long the server waits for a request line; tests
// shorten it.
var requestTimeout = 5 * time.Second

// ErrNoLauncher means no launcher is listening in the runtime directory.
var ErrNoLauncher = errors.New("no launcher is listening")

// Request is one control command.
type Request struct {
	Op   string `json:"op"`
	Text string `json:"text,omitempty"`
}

// Response is the launcher's reply to a Request.
type Response struct {
	OK    bool   `json:"ok"`
	Mode  string `json:"mode,omitempty"`
	Error string `json:"error,omitempty"`
	// Answered is true when an answer was taken by an open question.
	Answered bool `json:"answered,omitempty"`
	// Outcome and Reason are what an interrupt came to.
	Outcome string `json:"outcome,omitempty"`
	Reason  string `json:"reason,omitempty"`
}

// Handler runs one command. It returns the reply and, optionally, a function
// to run once the reply has been written and the connection closed.
type Handler func(ctx context.Context, req Request) (resp Response, after func(), err error)

// SocketPath validates dir and returns the control socket path in it.
func SocketPath(dir string) (string, error) {
	if !filepath.IsAbs(dir) || filepath.Clean(dir) != dir {
		return "", errors.New("launcher runtime directory must be an absolute clean path")
	}
	path := filepath.Join(dir, SocketName)
	if len(path) > maxUnixSocketPath {
		return "", fmt.Errorf("the launcher socket %s is %d bytes, over the %d-byte Unix socket limit; set %s to a shorter state root", path, len(path), maxUnixSocketPath, state.StateRootEnv)
	}
	return path, nil
}

// Server accepts control commands on the launcher socket.
type Server struct {
	listener net.Listener
	path     string
	// bound is the socket file this server created, so Close unlinks only
	// that file and never a successor's socket at the same path.
	bound os.FileInfo
}

// Listen binds the control socket in dir, owner-only. A socket left by a dead
// launcher is replaced; one that still accepts connections is refused.
func Listen(dir string) (*Server, error) {
	path, err := SocketPath(dir)
	if err != nil {
		return nil, err
	}
	if info, err := os.Lstat(path); err == nil {
		if info.Mode()&os.ModeSocket == 0 {
			return nil, fmt.Errorf("%s exists and is not a socket", path)
		}
		conn, dialErr := net.DialTimeout("unix", path, time.Second)
		if dialErr == nil {
			conn.Close()
			return nil, errors.New("another launcher already owns this session's control socket")
		}
		if !errors.Is(dialErr, syscall.ECONNREFUSED) && !errors.Is(dialErr, os.ErrNotExist) {
			return nil, fmt.Errorf("probe launcher socket: %w", dialErr)
		}
		if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
			return nil, fmt.Errorf("remove stale launcher socket: %w", err)
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	// The runtime directory is owner-only, which covers the socket until the
	// chmod; the process umask is shared, so it is not changed here.
	listener, err := net.Listen("unix", path)
	if err != nil {
		return nil, fmt.Errorf("listen on launcher socket: %w", err)
	}
	// The listener's own Close would unlink by path; Server.Close unlinks only
	// the file this server bound.
	listener.(*net.UnixListener).SetUnlinkOnClose(false)
	bound, err := os.Lstat(path)
	if err != nil {
		listener.Close()
		return nil, err
	}
	s := &Server{listener: listener, path: path, bound: bound}
	if err := os.Chmod(path, 0o600); err != nil {
		s.Close()
		return nil, err
	}
	return s, nil
}

// acceptBackoff bounds the wait before Serve retries a temporary Accept error
// (such as running out of file descriptors); tests shorten it.
var (
	acceptBackoffMin = 5 * time.Millisecond
	acceptBackoffMax = time.Second
)

// Serve handles commands one at a time until ctx ends or Close is called. A
// temporary Accept error (descriptor exhaustion, an aborted connection) is
// retried with a growing, bounded wait, since the launcher keeps running and a
// jump or an answer would otherwise connect to a socket nobody serves.
func (s *Server) Serve(ctx context.Context, handle Handler) {
	go func() {
		<-ctx.Done()
		s.listener.Close()
	}()
	var wait time.Duration
	for {
		conn, err := s.listener.Accept()
		if err != nil {
			if errors.Is(err, net.ErrClosed) || ctx.Err() != nil || !temporaryAcceptError(err) {
				return
			}
			wait = min(max(wait*2, acceptBackoffMin), acceptBackoffMax)
			select {
			case <-time.After(wait):
			case <-ctx.Done():
				return
			}
			continue
		}
		wait = 0
		s.serveConn(ctx, conn, handle)
	}
}

// temporaryAcceptError reports whether retrying Accept can succeed.
func temporaryAcceptError(err error) bool {
	var errno syscall.Errno
	if errors.As(err, &errno) {
		switch errno {
		case syscall.EMFILE, syscall.ENFILE, syscall.ENOBUFS, syscall.ENOMEM, syscall.ECONNABORTED, syscall.EINTR:
			return true
		}
	}
	var netErr net.Error
	return errors.As(err, &netErr) && netErr.Timeout()
}

func (s *Server) serveConn(ctx context.Context, conn net.Conn, handle Handler) {
	defer conn.Close()
	_ = conn.SetReadDeadline(time.Now().Add(requestTimeout))
	line, err := readLine(conn)
	if err != nil {
		return
	}
	var req Request
	var resp Response
	var after func()
	if err := json.Unmarshal(line, &req); err != nil {
		resp = Response{Error: "malformed request"}
	} else if r, a, err := handle(ctx, req); err != nil {
		resp = Response{Error: err.Error()}
	} else {
		resp, after = r, a
	}
	data, _ := json.Marshal(resp)
	_ = conn.SetWriteDeadline(time.Now().Add(requestTimeout))
	_, _ = conn.Write(append(data, '\n'))
	conn.Close()
	if after != nil {
		after()
	}
}

// Close stops accepting commands and removes the socket this server bound. The
// runtime directory's Lock keeps a successor from starting while this launcher
// runs; the identity check keeps Close from unlinking a successor's socket at
// the same path if the directory was replaced under it. It is safe to call
// more than once.
func (s *Server) Close() {
	if s == nil {
		return
	}
	s.listener.Close()
	if s.bound == nil {
		return
	}
	if cur, err := os.Lstat(s.path); err == nil && os.SameFile(s.bound, cur) {
		_ = os.Remove(s.path)
	}
}

// Send runs op on the launcher in dir and returns its reply. A missing or
// refusing socket is ErrNoLauncher. A reply that never comes (the launcher
// replaced itself first) is an error the caller must resolve from state.
func Send(ctx context.Context, dir, op string) (Response, error) {
	return SendRequest(ctx, dir, Request{Op: op})
}

// SendRequest is Send for a request that carries text.
func SendRequest(ctx context.Context, dir string, req Request) (Response, error) {
	if len(req.Text) > MaxTextBytes {
		return Response{}, fmt.Errorf("launcher request text is %d bytes, over the %d-byte limit", len(req.Text), MaxTextBytes)
	}
	return exchange(ctx, dir, req, nil)
}

// SendMessage hands text to the launcher in dir as a message for its harness,
// calling before, when set, just before it is written. A missing or refusing
// socket is ErrNoLauncher, and nothing was sent.
func SendMessage(ctx context.Context, dir, text string, before func() error) error {
	_, err := exchange(ctx, dir, Request{Op: OpMessage, Text: text}, before)
	return err
}

func exchange(ctx context.Context, dir string, req Request, before func() error) (Response, error) {
	data, err := json.Marshal(req)
	if err != nil {
		return Response{}, err
	}
	if len(data)+1 > maxMessageBytes {
		return Response{}, fmt.Errorf("launcher request is %d bytes, over the %d-byte limit", len(data)+1, maxMessageBytes)
	}
	path, err := SocketPath(dir)
	if err != nil {
		return Response{}, err
	}
	var dialer net.Dialer
	conn, err := dialer.DialContext(ctx, "unix", path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) || errors.Is(err, syscall.ECONNREFUSED) {
			return Response{}, fmt.Errorf("%w: %v", ErrNoLauncher, err)
		}
		return Response{}, fmt.Errorf("dial launcher socket: %w", err)
	}
	defer conn.Close()
	if deadline, ok := ctx.Deadline(); ok {
		_ = conn.SetDeadline(deadline)
	}
	stop := context.AfterFunc(ctx, func() { conn.Close() })
	defer stop()
	if before != nil {
		if err := before(); err != nil {
			return Response{}, err
		}
	}
	if _, err := conn.Write(append(data, '\n')); err != nil {
		return Response{}, fmt.Errorf("write launcher request: %w", err)
	}
	line, err := readLine(conn)
	if err != nil {
		return Response{}, fmt.Errorf("read launcher reply: %w", err)
	}
	var resp Response
	if err := json.Unmarshal(line, &resp); err != nil {
		return Response{}, fmt.Errorf("decode launcher reply: %w", err)
	}
	if !resp.OK {
		return resp, fmt.Errorf("launcher refused %s: %s", req.Op, resp.Error)
	}
	return resp, nil
}

func readLine(r io.Reader) ([]byte, error) {
	line, err := bufio.NewReaderSize(io.LimitReader(r, maxMessageBytes+1), 4<<10).ReadBytes('\n')
	if err != nil {
		return nil, err
	}
	if len(line) > maxMessageBytes {
		return nil, errors.New("message too long")
	}
	return line, nil
}

// Answer offers text to the question the launcher's harness is waiting on.
// answered is false when nothing is waiting, or when no launcher is running
// (ErrNoLauncher is folded in), so the caller delivers the text as a message.
// A launcher that refuses the answer, say for the wrong number of answers,
// returns its reason as the error and keeps the question open.
func Answer(ctx context.Context, dir, text string) (answered bool, err error) {
	resp, err := SendRequest(ctx, dir, Request{Op: OpAnswer, Text: text})
	if errors.Is(err, ErrNoLauncher) {
		return false, nil
	}
	return resp.Answered, err
}

// WriteChildPID records the supervised harness process for senders.
func WriteChildPID(dir string, pid int) error {
	return state.WriteRuntimeFile(dir, ChildPIDName, []byte(strconv.Itoa(pid)+"\n"))
}

// RemoveChildPID forgets the supervised harness process, if the file still names
// pid: a launcher that outlived its replacement must not erase the new one's.
func RemoveChildPID(dir string, pid int) {
	if ChildPID(dir) == pid {
		_ = os.Remove(filepath.Join(dir, ChildPIDName))
	}
}

// ChildPID returns the harness PID a launcher recorded in dir, or 0 when there
// is none. The file lives in an owner-only directory; callers must still check
// that the process is the harness they expect.
func ChildPID(dir string) int {
	return readPIDFile(dir, ChildPIDName)
}

// readPIDFile returns the PID in the small plain file name of dir, or 0 when
// there is none.
func readPIDFile(dir, name string) int {
	if dir == "" {
		return 0
	}
	path := filepath.Join(dir, name)
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() > 32 {
		return 0
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return 0
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(data)))
	if err != nil || pid <= 1 {
		return 0
	}
	return pid
}
