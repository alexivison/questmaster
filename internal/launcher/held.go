//go:build linux || darwin

package launcher

import (
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"

	"github.com/alexivison/questmaster/internal/state"
)

// HeldName is the marker a launcher keeps in its runtime directory for as long as
// it holds a question that it has reported to the master. The master answers such
// a question with a plain send, so the worker-attention job does not also alert
// about the block; any other block, or a question whose report did not arrive,
// has no marker and is alerted as usual. The marker holds the launcher's PID, so
// one left by a launcher that died is ignored.
const HeldName = "question-held"

// Held keeps the marker for one launcher. Every harness's launcher routes its
// questions through it: Open when a question is held, Reported when its report
// reached the master, Close when it is answered, cancelled or expires, and Clear
// when they are all dropped, before the launcher stops its harness, replaces
// itself with the TUI or exits. The marker exists while a question is both open
// and reported. The methods do nothing on a nil *Held.
type Held struct {
	dir  string
	logf func(format string, args ...any)

	mu     sync.Mutex
	open   map[string]bool // question id -> its report reached the master
	marked bool
}

// NewHeld returns the tracker for the launcher that holds dir's lock, and
// removes a marker an earlier launcher left. logf takes the diagnostics; it may
// be nil.
func NewHeld(dir string, logf func(format string, args ...any)) *Held {
	h := &Held{dir: dir, logf: logf, open: map[string]bool{}}
	_ = os.Remove(filepath.Join(dir, HeldName))
	return h
}

// Open records a held question that has not been reported yet.
func (h *Held) Open(id string) {
	if h == nil {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if _, ok := h.open[id]; !ok {
		h.open[id] = false
	}
}

// Reported records that the report of an open question reached the master. A
// question that is no longer open stays closed.
func (h *Held) Reported(id string) {
	if h == nil {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if _, ok := h.open[id]; ok {
		h.open[id] = true
		h.sync()
	}
}

// Close forgets a question that was answered, cancelled or expired.
func (h *Held) Close(id string) {
	if h == nil {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	delete(h.open, id)
	h.sync()
}

// Clear forgets every question and removes the marker.
func (h *Held) Clear() {
	if h == nil {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	clear(h.open)
	h.sync()
}

// sync brings the marker file in line with the questions. The caller holds mu.
func (h *Held) sync() {
	want := false
	for _, reported := range h.open {
		want = want || reported
	}
	if want == h.marked {
		return
	}
	var err error
	if want {
		err = state.WriteRuntimeFile(h.dir, HeldName, []byte(strconv.Itoa(os.Getpid())+"\n"))
	} else if err = os.Remove(filepath.Join(h.dir, HeldName)); os.IsNotExist(err) {
		err = nil
	}
	if err != nil {
		if h.logf != nil {
			h.logf("held-question marker: %v", err)
		}
		return
	}
	h.marked = want
}

// QuestionHeld reports whether the launcher of the runtime directory dir holds a
// question it has reported to the master. It is false when the marker is missing,
// is not a plain file, or names a process that is gone.
func QuestionHeld(dir string) bool {
	if dir == "" {
		return false
	}
	path := filepath.Join(dir, HeldName)
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() > 32 {
		return false
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(data)))
	if err != nil || pid <= 1 {
		return false
	}
	err = syscall.Kill(pid, 0)
	return err == nil || err == syscall.EPERM
}
