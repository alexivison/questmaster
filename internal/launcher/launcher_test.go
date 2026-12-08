//go:build linux || darwin

package launcher

import (
	"context"
	"errors"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

// shortDir returns a runtime directory short enough for a Unix socket path.
func shortDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "qm-launcher-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	return dir
}

// staleSocket leaves a socket file at path that nothing listens on, as a dead
// launcher does. It binds and closes without ever listening. A listener that was
// open could have its descriptor copied into a child that a parallel test forks,
// and the child keeps it listening until it execs, so a dial would connect and
// then be reset instead of refused.
func staleSocket(t *testing.T, path string) {
	t.Helper()
	fd, err := syscall.Socket(syscall.AF_UNIX, syscall.SOCK_STREAM, 0)
	if err != nil {
		t.Fatal(err)
	}
	bindErr := syscall.Bind(fd, &syscall.SockaddrUnix{Name: path})
	syscall.Close(fd)
	if bindErr != nil {
		t.Fatal(bindErr)
	}
	if err := os.Chmod(path, 0o600); err != nil {
		t.Fatal(err)
	}
}

func serve(t *testing.T, dir string, h Handler) *Server {
	t.Helper()
	server, err := Listen(dir)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		server.Serve(ctx, h)
		close(done)
	}()
	t.Cleanup(func() {
		cancel()
		<-done
		server.Close()
	})
	return server
}

// flakyListener fails its first Accept calls with a temporary error, as a process
// out of file descriptors does, then behaves.
type flakyListener struct {
	net.Listener
	failures atomic.Int32
}

func (l *flakyListener) Accept() (net.Conn, error) {
	if l.failures.Add(-1) >= 0 {
		return nil, &net.OpError{Op: "accept", Net: "unix", Err: syscall.EMFILE}
	}
	return l.Listener.Accept()
}

func TestServeRetriesATemporaryAcceptError(t *testing.T) {
	oldMin, oldMax := acceptBackoffMin, acceptBackoffMax
	acceptBackoffMin, acceptBackoffMax = time.Millisecond, 5*time.Millisecond
	t.Cleanup(func() { acceptBackoffMin, acceptBackoffMax = oldMin, oldMax })

	dir := shortDir(t)
	server, err := Listen(dir)
	if err != nil {
		t.Fatal(err)
	}
	flaky := &flakyListener{Listener: server.listener}
	flaky.failures.Store(4)
	server.listener = flaky
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		server.Serve(ctx, func(context.Context, Request) (Response, func(), error) {
			return Response{OK: true, Answered: true}, nil, nil
		})
		close(done)
	}()
	t.Cleanup(func() {
		cancel()
		<-done
		server.Close()
	})

	reqCtx, reqCancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer reqCancel()
	resp, err := SendRequest(reqCtx, dir, Request{Op: OpAnswer, Text: "x"})
	if err != nil || !resp.Answered {
		t.Fatalf("a request after four failed accepts = %+v, %v; want it served", resp, err)
	}
	if left := flaky.failures.Load(); left >= 0 {
		t.Errorf("the failing accepts were not all consumed: %d left", left)
	}
}

func TestServeStopsOnAPermanentAcceptError(t *testing.T) {
	dir := shortDir(t)
	server, err := Listen(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()
	server.listener.Close() // Accept now fails with net.ErrClosed
	done := make(chan struct{})
	go func() {
		server.Serve(context.Background(), func(context.Context, Request) (Response, func(), error) { return Response{}, nil, nil })
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("Serve kept running on a closed listener")
	}
}

func TestSendRoundTripAndSocketMode(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	serve(t, dir, func(_ context.Context, req Request) (Response, func(), error) {
		return Response{OK: true, Mode: req.Op}, nil, nil
	})
	path, _ := SocketPath(dir)
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if perm := info.Mode().Perm(); perm != 0o600 {
		t.Fatalf("socket mode = %o, want 600", perm)
	}
	resp, err := Send(context.Background(), dir, OpTUI)
	if err != nil {
		t.Fatalf("Send: %v", err)
	}
	if !resp.OK || resp.Mode != OpTUI {
		t.Fatalf("resp = %+v", resp)
	}
}

func TestSendHandlerErrorIsRefusal(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	serve(t, dir, func(context.Context, Request) (Response, func(), error) {
		return Response{}, nil, errors.New("not today")
	})
	resp, err := Send(context.Background(), dir, "nope")
	if err == nil || !strings.Contains(err.Error(), "not today") {
		t.Fatalf("err = %v, want the handler's message", err)
	}
	if resp.OK {
		t.Fatal("refusal must not be OK")
	}
}

func TestSendWithoutLauncher(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	if _, err := Send(context.Background(), dir, OpTUI); !errors.Is(err, ErrNoLauncher) {
		t.Fatalf("missing socket: err = %v, want ErrNoLauncher", err)
	}
	// A socket file nobody listens on is just as absent.
	path, _ := SocketPath(dir)
	staleSocket(t, path)
	if _, err := Send(context.Background(), dir, OpTUI); !errors.Is(err, ErrNoLauncher) {
		t.Fatalf("stale socket: err = %v, want ErrNoLauncher", err)
	}
}

func TestListenReplacesStaleAndRefusesLive(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	path, _ := SocketPath(dir)
	staleSocket(t, path)

	live, err := Listen(dir)
	if err != nil {
		t.Fatalf("Listen over a stale socket: %v", err)
	}
	defer live.Close()
	if _, err := Listen(dir); err == nil || !strings.Contains(err.Error(), "already owns") {
		t.Fatalf("second Listen err = %v, want refusal", err)
	}
}

func TestListenRefusesNonSocket(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	path, _ := SocketPath(dir)
	if err := os.WriteFile(path, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := Listen(dir); err == nil || !strings.Contains(err.Error(), "not a socket") {
		t.Fatalf("err = %v, want not-a-socket", err)
	}
}

func TestSocketPathValidation(t *testing.T) {
	t.Parallel()
	long := "/" + strings.Repeat("d", 120)
	for name, dir := range map[string]string{
		"relative":  "runtime/qm-1",
		"unclean":   "/tmp/a/../b",
		"too long":  long,
		"empty dir": "",
	} {
		if _, err := SocketPath(dir); err == nil {
			t.Errorf("%s: SocketPath(%q) accepted", name, dir)
		}
	}
	got, err := SocketPath("/tmp/qm-1")
	if err != nil || got != "/tmp/qm-1/"+SocketName {
		t.Fatalf("SocketPath = %q, %v", got, err)
	}
}

func TestMalformedAndOversizedRequests(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	calls := make(chan string, 4)
	serve(t, dir, func(_ context.Context, req Request) (Response, func(), error) {
		calls <- req.Op
		return Response{OK: true}, nil, nil
	})
	path, _ := SocketPath(dir)

	dial := func(payload string) string {
		t.Helper()
		conn, err := net.Dial("unix", path)
		if err != nil {
			t.Fatal(err)
		}
		defer conn.Close()
		_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
		_, _ = conn.Write([]byte(payload))
		buf := make([]byte, 512)
		n, _ := conn.Read(buf)
		return string(buf[:n])
	}
	if reply := dial("not json\n"); !strings.Contains(reply, "malformed") {
		t.Fatalf("malformed reply = %q", reply)
	}
	// A request line over the cap is dropped without reaching the handler.
	if reply := dial(strings.Repeat("x", maxMessageBytes+10) + "\n"); reply != "" && !strings.Contains(reply, `"ok":false`) {
		t.Fatalf("oversized reply = %q", reply)
	}
	select {
	case op := <-calls:
		t.Fatalf("handler ran for a bad request: %q", op)
	default:
	}
	// The server survives bad requests.
	if _, err := Send(context.Background(), dir, OpTUI); err != nil {
		t.Fatalf("Send after bad requests: %v", err)
	}
}

func TestReplyIsWrittenBeforeAfterRuns(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	afterStarted := make(chan struct{})
	release := make(chan struct{})
	serve(t, dir, func(context.Context, Request) (Response, func(), error) {
		return Response{OK: true, Mode: OpTUI}, func() {
			close(afterStarted)
			<-release // a process replacement never returns; the caller must already have its reply
		}, nil
	})
	t.Cleanup(func() { close(release) })

	got := make(chan error, 1)
	go func() {
		resp, err := Send(context.Background(), dir, OpTUI)
		if err == nil && resp.Mode != OpTUI {
			err = errors.New("wrong mode")
		}
		got <- err
	}()
	select {
	case err := <-got:
		if err != nil {
			t.Fatalf("Send: %v", err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("reply did not arrive while after() was still running")
	}
	select {
	case <-afterStarted:
	case <-time.After(3 * time.Second):
		t.Fatal("after() never ran")
	}
}

// Not parallel: it shortens the package-level request timeout, and the parallel
// tests only resume after every serial test has returned.
func TestSilentClientCannotWedgeServer(t *testing.T) {
	old := requestTimeout
	requestTimeout = 200 * time.Millisecond
	t.Cleanup(func() { requestTimeout = old })
	dir := shortDir(t)
	serve(t, dir, func(context.Context, Request) (Response, func(), error) {
		return Response{OK: true}, nil, nil
	})
	path, _ := SocketPath(dir)
	silent, err := net.Dial("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer silent.Close()
	// Requests are served one at a time, so a second client waits behind the
	// silent one for at most the request timeout.
	if _, err := Send(context.Background(), dir, OpTUI); err != nil {
		t.Fatalf("Send behind a silent client: %v", err)
	}
}

func TestChildPID(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	if got := ChildPID(dir); got != 0 {
		t.Fatalf("no file: ChildPID = %d", got)
	}
	if got := ChildPID(""); got != 0 {
		t.Fatalf("empty dir: ChildPID = %d", got)
	}
	if err := WriteChildPID(dir, 4242); err != nil {
		t.Fatal(err)
	}
	if got := ChildPID(dir); got != 4242 {
		t.Fatalf("ChildPID = %d, want 4242", got)
	}
	// Only the process the file names is forgotten: a launcher that outlived its
	// replacement must not erase the new one's record.
	RemoveChildPID(dir, 1111)
	if got := ChildPID(dir); got != 4242 {
		t.Fatalf("another launcher's record was removed: ChildPID = %d", got)
	}
	RemoveChildPID(dir, 4242)
	if got := ChildPID(dir); got != 0 {
		t.Fatalf("after remove: ChildPID = %d", got)
	}
	for name, content := range map[string]string{
		"garbage":  "abc\n",
		"pid one":  "1\n",
		"negative": "-5\n",
		"huge":     strings.Repeat("9", 64),
	} {
		if err := os.WriteFile(filepath.Join(dir, ChildPIDName), []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		if got := ChildPID(dir); got != 0 {
			t.Errorf("%s: ChildPID = %d, want 0", name, got)
		}
	}
	// A symlink is not followed.
	target := filepath.Join(dir, "target")
	if err := os.WriteFile(target, []byte("4242\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(dir, ChildPIDName)
	_ = os.Remove(link)
	if err := os.Symlink(target, link); err != nil {
		t.Fatal(err)
	}
	if got := ChildPID(dir); got != 0 {
		t.Fatalf("symlinked pid file: ChildPID = %d, want 0", got)
	}
}

func TestLogCapsFileAndKeepsTail(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	log, err := OpenLog(dir, "x.log", 100)
	if err != nil {
		t.Fatal(err)
	}
	defer log.Close()
	chunk := strings.Repeat("a", 80)
	for i := 0; i < 5; i++ {
		if n, err := log.Write([]byte(chunk)); n != len(chunk) || err != nil {
			t.Fatalf("Write = %d, %v; a capped log still accepts writes", n, err)
		}
	}
	if _, err := log.Write([]byte("END")); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(filepath.Join(dir, "x.log"))
	if err != nil {
		t.Fatal(err)
	}
	if info.Size() != 100 {
		t.Fatalf("file size = %d, want the 100-byte cap", info.Size())
	}
	if info.Mode().Perm() != 0o600 {
		t.Fatalf("log mode = %o", info.Mode().Perm())
	}
	tail := log.Tail()
	if len(tail) > logTailBytes || !strings.HasSuffix(tail, "END") {
		t.Fatalf("tail len %d, suffix %q", len(tail), tail[len(tail)-3:])
	}
}

func TestLockIsExclusiveAndWaitsForTheHolder(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	release, err := Lock(context.Background(), dir, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	// A second launcher gives up once its wait is over, and says why.
	start := time.Now()
	if _, err := Lock(context.Background(), dir, 250*time.Millisecond); err == nil || !strings.Contains(err.Error(), "another launcher is still running") {
		t.Fatalf("second Lock = %v", err)
	} else if time.Since(start) < 200*time.Millisecond {
		t.Fatal("the second launcher did not wait for the holder")
	}
	// Once the holder lets go within the wait, the waiter gets the lock.
	got := make(chan error, 1)
	go func() {
		rel, err := Lock(context.Background(), dir, 5*time.Second)
		if err == nil {
			rel()
		}
		got <- err
	}()
	time.Sleep(150 * time.Millisecond)
	release()
	select {
	case err := <-got:
		if err != nil {
			t.Fatalf("waiting Lock = %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the waiter never got the lock")
	}
	// A waiter whose context ends stops waiting.
	holder, err := Lock(context.Background(), dir, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer holder()
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()
	if _, err := Lock(ctx, dir, time.Minute); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("cancelled Lock = %v", err)
	}
}

func TestLockRefusesAnUnusableDirectory(t *testing.T) {
	t.Parallel()
	if _, err := Lock(context.Background(), "relative/dir", time.Second); err == nil {
		t.Error("a relative runtime directory was accepted")
	}
	if _, err := Lock(context.Background(), filepath.Join(shortDir(t), "missing"), time.Second); err == nil {
		t.Error("a missing runtime directory was accepted")
	}
}

func TestServerCloseUnlinksOnlyItsOwnSocket(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	server, err := Listen(dir)
	if err != nil {
		t.Fatal(err)
	}
	path, _ := SocketPath(dir)
	// The runtime directory is replaced under the old server (a close, then a
	// Continue): the path now holds the next launcher's socket.
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	successor, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer successor.Close()
	server.Close()
	if _, err := os.Lstat(path); err != nil {
		t.Fatalf("Close unlinked the successor's socket: %v", err)
	}
	server.Close() // a second call is harmless
}

func TestServerCloseUnlinksItsSocket(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	server, err := Listen(dir)
	if err != nil {
		t.Fatal(err)
	}
	path, _ := SocketPath(dir)
	server.Close()
	if _, err := os.Lstat(path); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("socket after Close: %v", err)
	}
}

func TestRemoveDirIfFree(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	sub := filepath.Join(dir, "rt")
	if err := os.Mkdir(sub, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(sub, "f"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	release, err := Lock(context.Background(), sub, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	if removed, err := RemoveDirIfFree(sub); err != nil || removed {
		t.Fatalf("held directory: removed=%v err=%v", removed, err)
	}
	if _, err := os.Stat(sub); err != nil {
		t.Fatal("a held directory was removed", err)
	}
	release()
	if removed, err := RemoveDirIfFree(sub); err != nil || !removed {
		t.Fatalf("free directory: removed=%v err=%v", removed, err)
	}
	if _, err := os.Stat(sub); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("free directory remains: %v", err)
	}
	if removed, err := RemoveDirIfFree(sub); err != nil || !removed {
		t.Fatalf("missing directory: removed=%v err=%v", removed, err)
	}
}
