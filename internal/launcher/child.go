//go:build linux || darwin

package launcher

import (
	"io"
	"os/exec"
	"sync"
	"syscall"
	"time"
)

// Stdin is the write end of a harness's stdin pipe.
type Stdin struct {
	pipe      io.WriteCloser
	writeMu   sync.Mutex
	closeOnce sync.Once
}

// NewStdin takes over pipe.
func NewStdin(pipe io.WriteCloser) *Stdin { return &Stdin{pipe: pipe} }

// Send writes one line, one writer at a time.
func (s *Stdin) Send(line []byte) error {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	_, err := s.pipe.Write(line)
	return err
}

// Close closes the pipe once. It does not wait for writeMu: closing the pipe is
// what ends a write stuck on a harness that has stopped reading.
func (s *Stdin) Close() {
	s.closeOnce.Do(func() { _ = s.pipe.Close() })
}

// WaitDone reports whether done closes within d.
func WaitDone(done <-chan struct{}, d time.Duration) bool {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-done:
		return true
	case <-timer.C:
		return false
	}
}

// SignalGroup signals the process group a started cmd leads.
func SignalGroup(cmd *exec.Cmd, sig syscall.Signal) {
	if cmd.Process != nil {
		_ = syscall.Kill(-cmd.Process.Pid, sig)
	}
}
