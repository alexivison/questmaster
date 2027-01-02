//go:build linux || darwin

// Package acp is the client half of the Agent Client Protocol
// (https://agentclientprotocol.com): newline-delimited JSON-RPC 2.0 over an
// agent's stdin and stdout. The headless launcher (internal/acpheadless) and the
// model listing (internal/modelsuggest) share it. Nothing here is specific to one
// agent: what differs between agents is a Profile.
package acp

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"sync/atomic"

	"github.com/alexivison/questmaster/internal/launcher"
)

// ProtocolVersion is the protocol version the client speaks.
const ProtocolVersion = 1

// MaxLineBytes bounds one message read from an agent. A longer one is dropped.
const MaxLineBytes = 8 << 20

// Message is one JSON-RPC message: a request (ID and Method), a notification
// (Method) or a response (ID). IDs are kept raw, since an agent may number its
// own requests with strings.
type Message struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
	Result  json.RawMessage `json:"result,omitempty"`
	Error   *Error          `json:"error,omitempty"`
}

// Error is a JSON-RPC error.
type Error struct {
	Code    int             `json:"code"`
	Message string          `json:"message"`
	Data    json.RawMessage `json:"data,omitempty"`
}

func (e *Error) Error() string {
	detail := e.Message
	var data string
	if json.Unmarshal(e.Data, &data) == nil && data != "" && data != detail {
		detail += ": " + data
	}
	return fmt.Sprintf("%s (code %d)", detail, e.Code)
}

// errMethodNotFound is the JSON-RPC code for a method the client does not serve.
const errMethodNotFound = -32601

// IsResponse reports whether m answers a request the client made.
func (m Message) IsResponse() bool { return m.Method == "" && len(m.ID) > 0 }

// IsRequest reports whether m is a request the agent waits on.
func (m Message) IsRequest() bool { return m.Method != "" && len(m.ID) > 0 }

// RequestID is the number of the request a response answers.
func (m Message) RequestID() (int64, bool) {
	var id int64
	if err := json.Unmarshal(m.ID, &id); err != nil {
		return 0, false
	}
	return id, true
}

// Conn writes to an agent's stdin, one message at a time.
type Conn struct {
	stdin *launcher.Stdin
	next  atomic.Int64
}

// NewConn takes over the write end of an agent's stdin.
func NewConn(stdin io.WriteCloser) *Conn { return &Conn{stdin: launcher.NewStdin(stdin)} }

// Close closes the agent's stdin, which ends a well-behaved agent.
func (c *Conn) Close() { c.stdin.Close() }

// NextID reserves a request number, so the caller can expect the response before
// the request is written.
func (c *Conn) NextID() int64 { return c.next.Add(1) }

// Request writes request id.
func (c *Conn) Request(id int64, method string, params any) error {
	raw, err := json.Marshal(id)
	if err != nil {
		return err
	}
	return c.write(raw, method, params, nil, nil)
}

// Notify writes a notification.
func (c *Conn) Notify(method string, params any) error {
	return c.write(nil, method, params, nil, nil)
}

// Reply answers the agent's request id.
func (c *Conn) Reply(id json.RawMessage, result any) error {
	return c.write(id, "", nil, result, nil)
}

// Refuse answers the agent's request for a method the client does not serve.
func (c *Conn) Refuse(id json.RawMessage, method string) error {
	return c.write(id, "", nil, nil, &Error{Code: errMethodNotFound, Message: "method not supported: " + method})
}

func (c *Conn) write(id json.RawMessage, method string, params, result any, failure *Error) error {
	msg := Message{JSONRPC: "2.0", ID: id, Method: method, Error: failure}
	var err error
	if params != nil {
		if msg.Params, err = json.Marshal(params); err != nil {
			return err
		}
	}
	if result != nil {
		if msg.Result, err = json.Marshal(result); err != nil {
			return err
		}
	}
	line, err := json.Marshal(msg)
	if err != nil {
		return err
	}
	return c.stdin.Send(append(line, '\n'))
}

// Read hands every message on out to handle, in order, until the stream ends. A
// line that is not a message, or is over MaxLineBytes, goes to skip.
func Read(out io.Reader, handle func(Message), skip func(reason string)) {
	br := bufio.NewReaderSize(out, 64<<10)
	for {
		line, err := launcher.ReadBoundedLine(br, MaxLineBytes)
		switch {
		case line == nil && (err == nil || errors.Is(err, bufio.ErrBufferFull)):
			skip(fmt.Sprintf("a message over %d bytes", MaxLineBytes))
		case len(bytes.TrimSpace(line)) > 0:
			var msg Message
			if jsonErr := json.Unmarshal(line, &msg); jsonErr != nil {
				skip("a line that is not JSON: " + jsonErr.Error())
			} else {
				handle(msg)
			}
		}
		if err != nil {
			return
		}
	}
}

// InitializeParams opens a connection. The client serves no file system or
// terminal; elicitation says that it takes the agent's questions as forms.
func InitializeParams(elicitation bool) map[string]any {
	capabilities := map[string]any{
		"fs":       map[string]any{"readTextFile": false, "writeTextFile": false},
		"terminal": false,
	}
	if elicitation {
		capabilities["elicitation"] = map[string]any{"form": map[string]any{}}
	}
	return map[string]any{
		"protocolVersion":    ProtocolVersion,
		"clientCapabilities": capabilities,
		"clientInfo":         map[string]any{"name": "questmaster", "version": "1"},
	}
}
