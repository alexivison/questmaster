//go:build linux || darwin

package launcher

import (
	"io"
	"os"
	"path/filepath"
	"sync"
	"syscall"
)

// Log is a capped, owner-only diagnostics file in a runtime directory. It stands
// in for the pane, which a headless launcher keeps empty. Writes past the cap are
// dropped, and the tail of what was written stays available for error messages.
type Log struct {
	mu        sync.Mutex
	file      *os.File
	remaining int
	tail      []byte
}

const logTailBytes = 2 << 10

// OpenLog truncates and opens name in dir with room for limit bytes. Call it
// after taking Lock: a launcher that is still stopping may be writing to it.
func OpenLog(dir, name string, limit int) (*Log, error) {
	file, err := os.OpenFile(filepath.Join(dir, name), os.O_CREATE|os.O_TRUNC|os.O_WRONLY|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return nil, err
	}
	if err := file.Chmod(0o600); err != nil {
		file.Close()
		return nil, err
	}
	return &Log{file: file, remaining: limit}, nil
}

// Write implements io.Writer. It reports full success even when it drops bytes
// past the cap, so a chatty child never blocks on its own log.
func (l *Log) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	n := len(p)
	l.tail = append(l.tail, p...)
	if len(l.tail) > logTailBytes {
		l.tail = append([]byte(nil), l.tail[len(l.tail)-logTailBytes:]...)
	}
	if len(p) > l.remaining {
		p = p[:l.remaining]
	}
	written, err := l.file.Write(p)
	l.remaining -= written
	return n, err
}

// Tail returns up to the last 2 KiB written.
func (l *Log) Tail() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return string(l.tail)
}

// Close closes the file.
func (l *Log) Close() error { return l.file.Close() }

var _ io.Writer = (*Log)(nil)
