//go:build linux || darwin

package piheadless

import (
	"bytes"
	"io"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state/statetest"
)

// gatedStdin stands in for Pi's stdin. A write blocks until release is closed,
// like a write to a Pi that is slow to read, and fails if the pipe is closed
// first. Close ends Pi, as EOF on its stdin does. events is the order in which
// writes and the close finished.
type gatedStdin struct {
	release chan struct{}
	closed  chan struct{}
	onClose func()

	mu        sync.Mutex
	events    []string
	closeOnce sync.Once
}

func newGatedStdin(onClose func()) *gatedStdin {
	return &gatedStdin{release: make(chan struct{}), closed: make(chan struct{}), onClose: onClose}
}

func (g *gatedStdin) record(event string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.events = append(g.events, event)
}

func (g *gatedStdin) Events() []string {
	g.mu.Lock()
	defer g.mu.Unlock()
	return append([]string(nil), g.events...)
}

func (g *gatedStdin) Write(p []byte) (int, error) {
	select {
	case <-g.release:
	case <-g.closed:
	}
	// A pipe closed while the write waited fails it, whether or not the gate
	// opened since.
	select {
	case <-g.closed:
		g.record("write failed: " + string(bytes.TrimSpace(p)))
		return 0, io.ErrClosedPipe
	default:
	}
	g.record("write: " + string(bytes.TrimSpace(p)))
	return len(p), nil
}

func (g *gatedStdin) Close() error {
	g.closeOnce.Do(func() {
		g.record("close")
		close(g.closed)
		g.onClose()
	})
	return nil
}

func stoppingRun(t *testing.T) (*run, *gatedStdin) {
	t.Helper()
	logFile, err := launcher.OpenLog(t.TempDir(), LogName, maxLogBytes)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { logFile.Close() })
	done := make(chan struct{})
	stdin := newGatedStdin(func() { close(done) })
	r := &run{log: logFile, stdin: launcher.NewStdin(stdin), done: done, pending: map[string]chan response{}}
	return r, stdin
}

const lateDialog = `{"type":"extension_ui_request","id":"late","method":"confirm","title":"Follow up?"}`

// A dialog that reaches the launcher while Pi is being stopped is cancelled from
// a goroutine, so the reader keeps draining Pi's output. The stop must let that
// write finish before it closes Pi's stdin: Pi that sees EOF with the dialog
// open never gets its answer.
//
// Not parallel: it changes refuseGrace.
func TestStopChildWritesRefusedDialogsBeforeClosingStdin(t *testing.T) {
	oldGrace := refuseGrace
	refuseGrace = 30 * time.Second // far beyond the test; it is the release that ends the wait
	t.Cleanup(func() { refuseGrace = oldGrace })

	r, stdin := stoppingRun(t)
	r.mu.Lock()
	r.stopping = true // what stopChild sets first; the dialog arrives after it
	r.mu.Unlock()
	r.handleUIRequest([]byte(lateDialog))

	// The cancel write is in flight and blocked. A stop that did not wait for it
	// would close stdin now; this lets it have much longer than that takes.
	go func() {
		select {
		case <-stdin.closed:
		case <-time.After(300 * time.Millisecond):
		}
		close(stdin.release)
	}()
	r.stopChild(false)

	events := stdin.Events()
	if len(events) != 2 || events[1] != "close" ||
		!strings.HasPrefix(events[0], "write: ") ||
		!strings.Contains(events[0], `"id":"late"`) || !strings.Contains(events[0], `"cancelled":true`) {
		t.Fatalf("events = %q, want the cancel of dialog late written, then the close", events)
	}
}

// The wait for refusals is bounded: a write that never finishes does not hold
// the stop, and closing stdin ends it.
//
// Not parallel: it changes refuseGrace.
func TestStopChildDoesNotWaitForeverForARefusal(t *testing.T) {
	oldGrace := refuseGrace
	refuseGrace = 100 * time.Millisecond
	t.Cleanup(func() { refuseGrace = oldGrace })

	r, stdin := stoppingRun(t) // release is never closed
	r.mu.Lock()
	r.stopping = true
	r.mu.Unlock()
	r.handleUIRequest([]byte(lateDialog))

	begin := time.Now()
	r.stopChild(false)
	if elapsed := time.Since(begin); elapsed > 10*time.Second {
		t.Errorf("stop took %v with one refusal stuck", elapsed)
	}
	// The write was released by the close, as a write to a closed pipe is.
	statetest.WaitFor(t, "the stuck write to end", func() bool {
		events := stdin.Events()
		return len(events) == 2 && events[0] == "close" && strings.HasPrefix(events[1], "write failed: ")
	})
}
