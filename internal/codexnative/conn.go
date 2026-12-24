//go:build linux || darwin

package codexnative

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"strconv"
	"sync"
	"time"

	"github.com/coder/websocket"
)

const (
	// maxConnFrame bounds one frame on the launcher's long-lived connection. The
	// launcher opts out of the streaming delta notifications it does not read, so what
	// is left is whole items (command output and MCP results, which Codex already
	// caps) and summary deltas, which are small.
	maxConnFrame = 16 << 20
	writeTimeout = 10 * time.Second
)

// frame is one JSON-RPC message. A server request has an id and a method, a
// notification only a method, and a response an id with a result or an error.
type frame struct {
	ID     json.RawMessage `json:"id"`
	Method string          `json:"method"`
	Params json.RawMessage `json:"params"`
	Result json.RawMessage `json:"result"`
	Error  *struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
	} `json:"error"`
}

type rpcResult struct {
	result json.RawMessage
	err    error
}

// conn is the launcher's own connection to the session-owned app-server: unlike
// the one-shot relay in client.go it stays open, so it receives the thread's
// notifications and the server requests that need an answer.
type conn struct {
	ws      *websocket.Conn
	cancel  context.CancelFunc
	writeMu sync.Mutex

	mu      sync.Mutex
	nextID  int
	pending map[int]chan rpcResult
	err     error
	// done closes when the read loop has ended; err then says why.
	done chan struct{}
}

// dialSocket opens the websocket to the app-server's resolved socket path, reading
// frames of at most readLimit bytes. The transport is returned for a caller that
// closes its idle connections with the websocket.
func dialSocket(ctx context.Context, path string, readLimit int64) (*websocket.Conn, *http.Transport, error) {
	transport := &http.Transport{MaxResponseHeaderBytes: 8192, DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", path)
	}}
	ws, _, err := websocket.Dial(ctx, "ws://localhost/", &websocket.DialOptions{HTTPClient: &http.Client{Transport: transport}})
	if err != nil {
		transport.CloseIdleConnections()
		return nil, nil, fmt.Errorf("connect Codex app-server: %w", err)
	}
	ws.SetReadLimit(readLimit)
	return ws, transport, nil
}

// dialConn opens the launcher's connection to the app-server.
func dialConn(ctx context.Context, path string) (*conn, error) {
	ws, _, err := dialSocket(ctx, path, maxConnFrame)
	if err != nil {
		return nil, err
	}
	return &conn{ws: ws, pending: map[int]chan rpcResult{}, done: make(chan struct{})}, nil
}

// start runs the read loop. onNotify and onRequest are called on its goroutine,
// one frame at a time, so they must not wait for another frame.
func (c *conn) start(ctx context.Context, onNotify func(method string, params json.RawMessage), onRequest func(id json.RawMessage, method string, params json.RawMessage)) {
	ctx, c.cancel = context.WithCancel(ctx)
	go func() {
		defer close(c.done)
		for {
			_, data, err := c.ws.Read(ctx)
			if err != nil {
				c.fail(fmt.Errorf("Codex app-server connection: %w", err))
				return
			}
			var f frame
			if json.Unmarshal(data, &f) != nil {
				continue
			}
			switch {
			case f.Method != "" && len(f.ID) > 0:
				onRequest(f.ID, f.Method, f.Params)
			case f.Method != "":
				onNotify(f.Method, f.Params)
			default:
				c.deliver(f)
			}
		}
	}()
}

func (c *conn) deliver(f frame) {
	id, err := strconv.Atoi(string(f.ID))
	if err != nil {
		return
	}
	c.mu.Lock()
	ch := c.pending[id]
	delete(c.pending, id)
	c.mu.Unlock()
	if ch == nil {
		return
	}
	if f.Error != nil {
		ch <- rpcResult{err: &rpcRejection{code: f.Error.Code, message: f.Error.Message}}
		return
	}
	ch <- rpcResult{result: f.Result}
}

// fail records why the connection ended and wakes every waiting call.
func (c *conn) fail(err error) {
	c.mu.Lock()
	if c.err == nil {
		c.err = err
	}
	c.mu.Unlock()
}

func (c *conn) failure() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.err
}

// call sends a request and waits for its response.
func (c *conn) call(ctx context.Context, method string, params, result any) error {
	c.mu.Lock()
	if c.err != nil {
		err := c.err
		c.mu.Unlock()
		return err
	}
	c.nextID++
	id := c.nextID
	ch := make(chan rpcResult, 1)
	c.pending[id] = ch
	c.mu.Unlock()
	defer func() {
		c.mu.Lock()
		delete(c.pending, id)
		c.mu.Unlock()
	}()
	if err := c.write(ctx, map[string]any{"id": id, "method": method, "params": params}); err != nil {
		return fmt.Errorf("Codex %s write: %w", method, err)
	}
	finish := func(res rpcResult) error {
		if res.err != nil {
			var rejection *rpcRejection
			if errors.As(res.err, &rejection) {
				rejection.method = method
			}
			return res.err
		}
		if result == nil {
			return nil
		}
		if len(res.result) == 0 {
			return fmt.Errorf("Codex %s returned no result", method)
		}
		return json.Unmarshal(res.result, result)
	}
	select {
	case res := <-ch:
		return finish(res)
	case <-c.done:
		// A reply that arrived just before the connection dropped was delivered,
		// and select picks at random between two ready cases: the call succeeded.
		select {
		case res := <-ch:
			return finish(res)
		default:
		}
		return fmt.Errorf("Codex %s: %w", method, c.failure())
	case <-ctx.Done():
		return fmt.Errorf("Codex %s: %w", method, ctx.Err())
	}
}

// notify sends a notification, which has no response.
func (c *conn) notify(ctx context.Context, method string) error {
	return c.write(ctx, map[string]any{"method": method})
}

// reply answers a server request with a result.
func (c *conn) reply(ctx context.Context, id json.RawMessage, result any) error {
	return c.write(ctx, map[string]any{"id": id, "result": result})
}

// replyError refuses a server request.
func (c *conn) replyError(ctx context.Context, id json.RawMessage, code int, message string) error {
	return c.write(ctx, map[string]any{"id": id, "error": map[string]any{"code": code, "message": message}})
}

func (c *conn) write(ctx context.Context, value any) error {
	data, err := json.Marshal(value)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, writeTimeout)
	defer cancel()
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	return c.ws.Write(ctx, websocket.MessageText, data)
}

// Close ends the connection, which drops its subscription to the thread.
func (c *conn) Close() {
	c.fail(errors.New("Codex app-server connection closed"))
	if c.cancel != nil {
		c.cancel()
	}
	_ = c.ws.CloseNow()
}
