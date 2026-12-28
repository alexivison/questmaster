//go:build linux || darwin

// Package fakecodex is a stand-in for the Codex app-server, used only by tests
// of the headless launcher (nothing in the product imports it). Codex is not
// available to run in CI, so the launcher is verified against this fake, whose
// wire shapes follow openai/codex rust-v0.172.0 (codex-rs/app-server-protocol).
// It speaks JSON-RPC over a websocket on a Unix socket: initialize, thread/start,
// thread/resume, thread/read, turn/start, turn/interrupt, and the notifications
// and server requests a turn raises according to a Scenario.
package fakecodex

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os"
	"strconv"
	"sync"
	"time"

	"github.com/coder/websocket"
)

// Scenario scripts what a fake thread does.
type Scenario struct {
	ThreadID string `json:"thread_id,omitempty"`
	Model    string `json:"model,omitempty"`
	Effort   string `json:"effort,omitempty"`
	// ResumeError makes thread/resume fail with this message.
	ResumeError string `json:"resume_error,omitempty"`
	// Reasoning is the summary of a reasoning item each turn completes.
	Reasoning []string `json:"reasoning,omitempty"`
	// ReasoningDeltas streams each summary part's text, by part index, before the
	// reasoning item completes. The item's summary is Reasoning, which may be empty.
	ReasoningDeltas [][]string `json:"reasoning_deltas,omitempty"`
	// Ask lists the server requests the first turn raises one after another; the
	// turn waits for each answer (or an interrupt) before the next.
	Ask []Ask `json:"ask,omitempty"`
	// AskTogether raises every Ask at once instead of one after another.
	AskTogether bool `json:"ask_together,omitempty"`
	// Hang keeps a turn running until it is interrupted.
	Hang bool `json:"hang,omitempty"`
	// IdleStatus is what thread/read reports when no turn runs; "idle" if empty.
	IdleStatus string `json:"idle_status,omitempty"`
	// FailTurn makes a turn end failed, with this message, after an error
	// notification that will not be retried.
	FailTurn string `json:"fail_turn,omitempty"`
	// Delay holds back the reply to a method by this many milliseconds, so a test
	// can act while the launcher is waiting on it.
	Delay map[string]int `json:"delay,omitempty"`
}

// Ask is one server request.
type Ask struct {
	Method string          `json:"method"`
	Params json.RawMessage `json:"params"`
}

// Record is one frame the fake received from a client.
type Record struct {
	Conn   int
	Method string
	Params json.RawMessage
	// Reply is set for a client's answer to a server request: the result, or the
	// error object, and Asked names the request.
	Reply json.RawMessage
	Asked string
}

// Server is the fake app-server.
type Server struct {
	sc Scenario
	ln net.Listener

	mu        sync.Mutex
	peers     map[*peer]bool // subscribed to the thread
	connSeq   int
	turnSeq   int
	reqSeq    int
	active    string
	interrupt chan struct{}
	waiting   map[string]*waiter
	asked     bool
	records   []Record
	// OnRecord, when set, sees each record as it is made.
	OnRecord func(Record)
}

// waiter is a server request waiting for its answer.
type waiter struct {
	id     string
	method string
	params json.RawMessage
	ch     chan json.RawMessage
}

type peer struct {
	id      int
	ws      *websocket.Conn
	writeMu sync.Mutex
}

// Listen binds the fake on path, owner-only.
func Listen(path string, sc Scenario) (*Server, error) {
	if sc.ThreadID == "" {
		sc.ThreadID = "thread-fake-1"
	}
	if sc.Model == "" {
		sc.Model = "fake-model"
	}
	ln, err := net.Listen("unix", path)
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(path, 0o600); err != nil {
		ln.Close()
		return nil, err
	}
	return &Server{sc: sc, ln: ln, peers: map[*peer]bool{}, waiting: map[string]*waiter{}}, nil
}

// Serve accepts connections until Close.
func (s *Server) Serve() {
	srv := &http.Server{ReadHeaderTimeout: time.Second, Handler: http.HandlerFunc(s.handle)}
	_ = srv.Serve(s.ln)
}

// Close stops the listener and drops the connections.
func (s *Server) Close() {
	s.ln.Close()
	s.mu.Lock()
	defer s.mu.Unlock()
	for p := range s.peers {
		p.ws.CloseNow()
	}
}

// DropConnections closes every connection that follows the thread and leaves the
// listener up, as Codex does to a client it disconnects.
func (s *Server) DropConnections() {
	s.mu.Lock()
	defer s.mu.Unlock()
	for p := range s.peers {
		p.ws.CloseNow()
	}
}

// Records returns every frame received so far.
func (s *Server) Records() []Record {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]Record(nil), s.records...)
}

// Find returns the received records of method, oldest first.
func (s *Server) Find(method string) []Record {
	var out []Record
	for _, r := range s.Records() {
		if r.Method == method {
			out = append(out, r)
		}
	}
	return out
}

// Active reports whether a turn is running.
func (s *Server) Active() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.active != ""
}

// Subscribers is how many connections follow the thread.
func (s *Server) Subscribers() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.peers)
}

func (s *Server) record(r Record) {
	s.mu.Lock()
	s.records = append(s.records, r)
	cb := s.OnRecord
	s.mu.Unlock()
	if cb != nil {
		cb(r)
	}
}

func (s *Server) handle(w http.ResponseWriter, r *http.Request) {
	ws, err := websocket.Accept(w, r, nil)
	if err != nil {
		return
	}
	ws.SetReadLimit(16 << 20)
	s.mu.Lock()
	s.connSeq++
	p := &peer{id: s.connSeq, ws: ws}
	s.mu.Unlock()
	defer func() {
		ws.CloseNow()
		s.mu.Lock()
		delete(s.peers, p)
		s.mu.Unlock()
	}()
	for {
		_, data, err := ws.Read(context.Background())
		if err != nil {
			return
		}
		var f struct {
			ID     json.RawMessage `json:"id"`
			Method string          `json:"method"`
			Params json.RawMessage `json:"params"`
			Result json.RawMessage `json:"result"`
			Error  json.RawMessage `json:"error"`
		}
		if json.Unmarshal(data, &f) != nil {
			continue
		}
		switch {
		case f.Method != "" && len(f.ID) > 0:
			s.record(Record{Conn: p.id, Method: f.Method, Params: f.Params})
			s.request(p, f.ID, f.Method, f.Params)
		case f.Method != "":
			s.record(Record{Conn: p.id, Method: f.Method, Params: f.Params})
		default:
			reply := f.Result
			if len(f.Error) > 0 {
				reply = f.Error
			}
			s.mu.Lock()
			w := s.waiting[string(f.ID)]
			if w != nil {
				delete(s.waiting, string(f.ID))
			}
			s.mu.Unlock()
			if w != nil {
				s.record(Record{Conn: p.id, Reply: reply, Asked: w.method})
				w.ch <- reply
			}
		}
	}
}

func (p *peer) send(v any) {
	data, _ := json.Marshal(v)
	p.writeMu.Lock()
	defer p.writeMu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_ = p.ws.Write(ctx, websocket.MessageText, data)
}

func (s *Server) subscribed() []*peer {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]*peer, 0, len(s.peers))
	for p := range s.peers {
		out = append(out, p)
	}
	return out
}

func (s *Server) notify(method string, params any) {
	for _, p := range s.subscribed() {
		p.send(map[string]any{"method": method, "params": params})
	}
}

func (s *Server) request(p *peer, id json.RawMessage, method string, params json.RawMessage) {
	reply := func(result any) { p.send(map[string]any{"id": id, "result": result}) }
	threadReply := func(threadID string) map[string]any {
		out := map[string]any{"thread": map[string]any{"id": threadID, "status": map[string]string{"type": "idle"}}, "model": s.sc.Model, "modelProvider": "fake", "cwd": "/"}
		if s.sc.Effort != "" {
			out["reasoningEffort"] = s.sc.Effort
		} else {
			out["reasoningEffort"] = nil
		}
		return out
	}
	if ms := s.sc.Delay[method]; ms > 0 {
		time.Sleep(time.Duration(ms) * time.Millisecond)
	}
	switch method {
	case "initialize":
		reply(map[string]any{"userAgent": "fake-codex", "codexHome": "/", "platformFamily": "unix", "platformOs": "macos"})
	case "thread/start":
		s.mu.Lock()
		s.peers[p] = true
		s.mu.Unlock()
		reply(threadReply(s.sc.ThreadID))
	case "thread/resume":
		var in struct {
			ThreadID string `json:"threadId"`
		}
		_ = json.Unmarshal(params, &in)
		if s.sc.ResumeError != "" {
			p.send(map[string]any{"id": id, "error": map[string]any{"code": -32600, "message": s.sc.ResumeError}})
			return
		}
		s.mu.Lock()
		s.peers[p] = true
		var open []*waiter
		for _, w := range s.waiting {
			open = append(open, w)
		}
		s.mu.Unlock()
		reply(threadReply(in.ThreadID))
		// Like Codex, ask a new subscriber again what is still waiting for an answer.
		for _, w := range open {
			p.send(map[string]any{"id": json.Number(w.id), "method": w.method, "params": w.params})
		}
	case "thread/read":
		status := s.sc.IdleStatus
		if status == "" {
			status = "idle"
		}
		if s.Active() {
			status = "active"
		}
		reply(map[string]any{"thread": map[string]any{"id": s.sc.ThreadID, "status": map[string]string{"type": status}}})
	case "turn/start":
		s.mu.Lock()
		if s.active != "" {
			turn := s.active
			s.mu.Unlock()
			reply(map[string]any{"turn": map[string]any{"id": turn}}) // steered into the running turn
			return
		}
		s.turnSeq++
		turn := "turn-" + strconv.Itoa(s.turnSeq)
		s.active = turn
		s.interrupt = make(chan struct{})
		stop := s.interrupt
		s.mu.Unlock()
		reply(map[string]any{"turn": map[string]any{"id": turn, "status": "inProgress"}})
		go s.runTurn(turn, stop)
	case "turn/interrupt":
		var in struct {
			TurnID string `json:"turnId"`
		}
		_ = json.Unmarshal(params, &in)
		s.mu.Lock()
		// As Codex does, refuse a turn that is not the running one and name that one.
		if active := s.active; in.TurnID != "" && in.TurnID != active {
			s.mu.Unlock()
			message := "no active turn to interrupt"
			if active != "" {
				message = "expected active turn id " + in.TurnID + " but found " + active
			}
			p.send(map[string]any{"id": id, "error": map[string]any{"code": -32600, "message": message}})
			return
		}
		if s.interrupt != nil {
			close(s.interrupt)
			s.interrupt = nil
		}
		s.mu.Unlock()
		reply(map[string]any{})
	default:
		p.send(map[string]any{"id": id, "error": map[string]any{"code": -32601, "message": "fake: no such method " + method}})
	}
}

func (s *Server) turnBody(id, status string) map[string]any {
	return map[string]any{"id": id, "status": status, "items": []any{}}
}

func (s *Server) runTurn(turn string, stop <-chan struct{}) {
	thread := s.sc.ThreadID
	s.notify("turn/started", map[string]any{"threadId": thread, "turn": s.turnBody(turn, "inProgress")})
	if len(s.sc.Reasoning) > 0 || len(s.sc.ReasoningDeltas) > 0 {
		for part, deltas := range s.sc.ReasoningDeltas {
			for _, delta := range deltas {
				s.notify("item/reasoning/summaryTextDelta", map[string]any{
					"threadId": thread, "turnId": turn, "itemId": "rs-" + turn, "summaryIndex": part, "delta": delta,
				})
			}
		}
		summary := s.sc.Reasoning
		if summary == nil {
			summary = []string{}
		}
		s.notify("item/completed", map[string]any{
			"threadId": thread, "turnId": turn, "completedAtMs": time.Now().UnixMilli(),
			"item": map[string]any{"type": "reasoning", "id": "rs-" + turn, "summary": summary, "content": []string{}},
		})
	}
	status := "completed"
	s.mu.Lock()
	asks := []Ask(nil)
	if !s.asked {
		s.asked = true
		asks = s.sc.Ask
	}
	s.mu.Unlock()
	interrupted := false
	var open []string // ids of requests waiting for an answer
	raise := func(ask Ask) (string, *waiter) {
		s.mu.Lock()
		s.reqSeq++
		id := strconv.Itoa(1000 + s.reqSeq)
		w := &waiter{id: id, method: ask.Method, params: ask.Params, ch: make(chan json.RawMessage, 4)}
		s.waiting[id] = w
		s.mu.Unlock()
		for _, p := range s.subscribed() {
			p.send(map[string]any{"id": json.Number(id), "method": ask.Method, "params": ask.Params})
		}
		return id, w
	}
	wait := func(id string, w *waiter) {
		select {
		case <-w.ch:
		case <-stop:
			interrupted = true
			s.notify("serverRequest/resolved", map[string]any{"threadId": thread, "requestId": json.Number(id)})
		}
	}
	if s.sc.AskTogether {
		waiters := map[string]*waiter{}
		for _, ask := range asks {
			id, w := raise(ask)
			open = append(open, id)
			waiters[id] = w
		}
		for _, id := range open {
			wait(id, waiters[id])
		}
	} else {
		for _, ask := range asks {
			id, w := raise(ask)
			wait(id, w)
			if interrupted {
				break
			}
		}
	}
	if !interrupted && s.sc.Hang {
		<-stop
		interrupted = true
	}
	if interrupted {
		status = "interrupted"
	}
	body := s.turnBody(turn, status)
	if s.sc.FailTurn != "" && !interrupted {
		s.notify("error", map[string]any{
			"threadId": thread, "turnId": turn, "willRetry": false,
			"error": map[string]any{"message": s.sc.FailTurn},
		})
		body = s.turnBody(turn, "failed")
		body["error"] = map[string]any{"message": s.sc.FailTurn}
	}
	s.mu.Lock()
	s.active, s.interrupt = "", nil
	s.mu.Unlock()
	s.notify("turn/completed", map[string]any{"threadId": thread, "turn": body})
}

// Describe is a one-line summary for debugging.
func (r Record) Describe() string {
	if r.Method != "" {
		return fmt.Sprintf("#%d %s %s", r.Conn, r.Method, r.Params)
	}
	return fmt.Sprintf("#%d reply %s", r.Conn, r.Reply)
}
