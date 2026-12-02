//go:build linux || darwin

package claudeheadless

import (
	"bytes"
	"strings"
	"sync"
	"testing"

	"github.com/alexivison/questmaster/internal/launcher"
)

// newEventRun is a run with a log, the failures it records, and no child.
func newEventRun(t *testing.T) (*run, *recorded) {
	t.Helper()
	h := newHarness(t, "idle")
	logFile, err := launcher.OpenLog(h.dir, LogName, maxLogBytes)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { logFile.Close() })
	rec := &recorded{wake: make(chan struct{}, 8)}
	h.opts.RecordFailure = rec.record
	r := &run{opts: h.opts, log: logFile, settled: make(chan struct{}, 1), wake: make(chan struct{}, 1)}
	r.held = launcher.NewHeld(h.dir, r.logf)
	return r, rec
}

type recorded struct {
	mu    sync.Mutex
	texts []string
	wake  chan struct{}
}

func (c *recorded) record(text string) error {
	c.mu.Lock()
	c.texts = append(c.texts, text)
	c.mu.Unlock()
	c.wake <- struct{}{}
	return nil
}

func (c *recorded) all() []string {
	c.mu.Lock()
	defer c.mu.Unlock()
	return append([]string(nil), c.texts...)
}

func settled(r *run) bool {
	select {
	case <-r.settled:
		return true
	default:
		return false
	}
}

// Claude's result event does not lead with its type: the usage comes first and
// "type":"result" follows it, past any bounded head. These are lines recorded
// from claude 2.1.334, so the classification is not tested only against fixtures
// written the way the code expects them.
func TestClassifyRealClaudeEvents(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		line string
		want string
		late bool // "type":"result" lies past the head, which cannot see it
	}{
		"success result":     {resultSuccess, kindKeyed, true},
		"api error result":   {resultAPIError, kindKeyed, true},
		"interrupted result": {resultInterrupted, kindKeyed, true},
		"state running":      {stateRunning, kindRunning, false},
		"state idle":         {stateIdle, kindIdle, false},
	} {
		if got := classify([]byte(tc.line)); got != tc.want {
			t.Errorf("%s: classify = %q, want %q", name, got, tc.want)
		}
		if at := strings.Index(tc.line, `"type":"result"`); tc.late && at <= headBytes {
			t.Errorf("%s: \"type\":\"result\" at byte %d, inside the %d-byte head: not the recorded shape", name, at, headBytes)
		}
	}
}

// Every event kind the launcher reads, with its type leading as Claude writes
// it, and the lines that look similar but are not.
func TestClassifyEventKinds(t *testing.T) {
	t.Parallel()
	cases := map[string]string{
		`{"type":"system","subtype":"init","session_id":"x"}`:                                kindInit,
		`{"type":"system","subtype":"hook_started","hook_event":"SessionStart"}`:             "",
		`{"type":"system","subtype":"session_state_changed","state":"idle","uuid":"u"}`:      kindIdle,
		`{"type":"system","subtype":"session_state_changed","state":"requires_action"}`:      kindRunning,
		`{"type":"result","subtype":"success"}`:                                              kindResult, // older Claude: type first
		`{"type":"control_response","response":{"subtype":"success","request_id":"qm-int"}}`: kindResponse,
		`{"type":"control_request","request_id":"r","request":{"subtype":"can_use_tool"}}`:   kindRequest,
		`{"type":"control_request","request_id":"r","request":{"subtype":"hook_callback"}}`:  "",
		`{"type":"control_cancel_request","request_id":"r"}`:                                 kindCancel,
		`{"type":"assistant","message":{"content":"type\":\"result"}`:                        "",
		`{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t"}]}}`:   "",
		`{"type":"stream_event","event":{}}`:                                                 "",
		`{"duration_api_ms":1,"type":"rate_limit_event"}`:                                    kindKeyed, // read, then found not to be a result
		``:         "",
		`not json`: "",
	}
	for line, want := range cases {
		if got := classify([]byte(line)); got != want {
			t.Errorf("classify(%s) = %q, want %q", line, got, want)
		}
	}
}

// The result events of a real run end the turn: its questions are dropped and a
// stop waiting on it goes on, whatever its outcome.
func TestRealResultEventsEndTheTurn(t *testing.T) {
	t.Parallel()
	for name, line := range map[string]string{"success": resultSuccess, "api error": resultAPIError, "interrupted": resultInterrupted} {
		r, _ := newEventRun(t)
		r.questions = []*question{{requestID: "r1"}}
		r.held.Open("r1")
		r.readEvents(strings.NewReader(line))
		if !settled(r) {
			t.Errorf("%s: the result did not signal a settled turn", name)
		}
		if len(r.questions) != 0 {
			t.Errorf("%s: %d question(s) still open after the turn ended", name, len(r.questions))
		}
	}
}

// A failed turn is recorded once with what Claude said; a successful one, and the
// error results an interrupt causes while the launcher stops Claude, are not.
func TestOnlyAFailedTurnIsRecorded(t *testing.T) {
	t.Parallel()
	r, rec := newEventRun(t)
	r.readEvents(strings.NewReader(resultSuccess))
	r.readEvents(strings.NewReader(resultAPIError))
	<-rec.wake
	r.stopping.Store(true)
	r.readEvents(strings.NewReader(resultInterrupted))
	r.readEvents(strings.NewReader(resultAPIError))
	if got := rec.all(); len(got) != 1 || got[0] != "Invalid API key · Fix external API key (HTTP 401)" {
		t.Errorf("recorded %q, want the one failed turn", got)
	}

	r, rec = newEventRun(t)
	r.readEvents(strings.NewReader(resultInterrupted))
	<-rec.wake
	if got := rec.all(); len(got) != 1 || got[0] != "error_during_execution" {
		t.Errorf("an interrupted turn Claude was not asked to stop recorded %q, want its subtype", got)
	}
}

// A line that leads with another key but is not a result changes nothing, and a
// result too large to read still ends the turn.
func TestKeyedLinesAndOversizeResults(t *testing.T) {
	t.Parallel()
	r, rec := newEventRun(t)
	r.readEvents(strings.NewReader(`{"duration_api_ms":1,"is_error":true,"type":"rate_limit_event"}` + "\n"))
	if settled(r) || len(rec.all()) != 0 {
		t.Error("a keyed line that is not a result ended a turn")
	}

	big := `{"type":"result","subtype":"success","result":"` + strings.Repeat("x", maxResultBytes) + `"}` + "\n"
	r.readEvents(strings.NewReader(big))
	if !settled(r) {
		t.Error("a type-first result over the bound did not end the turn")
	}
	bigKeyed := `{"result":"` + strings.Repeat("x", maxResultBytes) + `","type":"result"}` + "\n"
	r.readEvents(strings.NewReader(bigKeyed))
	if settled(r) {
		t.Error("an oversize keyed line, whose type cannot be read, ended a turn")
	}
	if tail := r.log.Tail(); !bytes.Contains([]byte(tail), []byte("exceeds")) {
		t.Errorf("oversize lines not logged: %q", tail)
	}
}

// The launcher tracks whether Claude is running or idle from its state reports,
// and counts the turns it starts.
func TestStateReportsAndTurnCount(t *testing.T) {
	t.Parallel()
	r, _ := newEventRun(t)
	r.readEvents(strings.NewReader(stateRunning))
	r.mu.Lock()
	running, reported := r.running, r.stateEvents
	r.mu.Unlock()
	if !running || !reported {
		t.Fatalf("after running: running %v reported %v", running, reported)
	}
	r.readEvents(strings.NewReader(`{"type":"system","subtype":"init","session_id":"` + fakeSession + `","model":"m"}` + "\n"))
	r.readEvents(strings.NewReader(`{"type":"system","subtype":"init","session_id":"` + fakeSession + `","model":"m"}` + "\n"))
	r.readEvents(strings.NewReader(stateIdle))
	r.mu.Lock()
	running, inits := r.running, r.inits
	r.mu.Unlock()
	if running || inits != 2 {
		t.Errorf("after idle: running %v, %d turns started, want idle and 2", running, inits)
	}
}
