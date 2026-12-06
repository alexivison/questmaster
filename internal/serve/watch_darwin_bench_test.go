//go:build darwin

package serve

import (
	"fmt"
	"os"
	"path/filepath"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/fsnotify/fsnotify"
)

// watchBenchEntries are the directory sizes measured: about a few hundred,
// the real state root today, and well past it.
var watchBenchEntries = []int{500, 2500, 10000}

// BenchmarkWatchRenameDarwin measures what the daemon's fsnotify watcher (the
// kqueue backend on macOS) costs when a watched directory holds many entries
// and a file in it is replaced by temp file and rename, as tool-durations.json
// is in the state root after every tool call (internal/state/cast.go).
//
// Each sub-benchmark builds a temporary directory of N files, watches it with a
// real fsnotify watcher and renames a file into it b.N times, a fixed pause apart. The
// watched=false runs skip the watch and give the cost of the writes alone. It reports process
// CPU per rename (getrusage user plus system, after the event stream has gone
// quiet), the events delivered per rename, and the open descriptors the watch
// holds. Run it with a fixed count, one size at a time, on an idle machine:
//
//	nice -n 19 go test -buildvcs=false -run '^$' -bench 'WatchRenameDarwin/entries=2500/' -benchtime=200x ./internal/serve
func BenchmarkWatchRenameDarwin(b *testing.B) {
	for _, entries := range watchBenchEntries {
		for _, pause := range watchBenchPauses {
			for _, watched := range []bool{true, false} {
				name := fmt.Sprintf("entries=%d/pause=%s/watched=%t", entries, pause, watched)
				b.Run(name, func(b *testing.B) {
					benchWatchRename(b, entries, watched, pause)
				})
			}
		}
	}
}

// watchBenchPauses separate renames so the kernel reports each one; renames in
// a tight loop coalesce into a single directory event. 100 ms gives each
// rename its own rescan of the directory. 10 ms is a busy burst of tool calls:
// if one rescan outlasts the pause, the watcher is rescanning continuously.
var watchBenchPauses = []time.Duration{100 * time.Millisecond, 10 * time.Millisecond}

func benchWatchRename(b *testing.B, entries int, watched bool, pause time.Duration) {
	dir := b.TempDir()
	for i := 0; i < entries; i++ {
		if err := os.WriteFile(filepath.Join(dir, fmt.Sprintf("entry-%05d.lock", i)), nil, 0o600); err != nil {
			b.Fatal(err)
		}
	}
	target := filepath.Join(dir, "tool-durations.json")
	tmp := filepath.Join(dir, "tool-durations.json.tmp")
	if err := os.WriteFile(target, []byte("{}"), 0o600); err != nil {
		b.Fatal(err)
	}

	fdsBefore := openDescriptors(b)
	watcher, err := fsnotify.NewWatcher()
	if err != nil {
		b.Fatal(err)
	}
	defer watcher.Close() //nolint:errcheck
	if watched {
		if err := watcher.Add(dir); err != nil {
			b.Fatalf("watch %d entries: %v", entries, err)
		}
	}
	fds := openDescriptors(b) - fdsBefore

	var events atomic.Int64
	var last atomic.Int64
	last.Store(time.Now().UnixNano())
	go func() {
		for {
			select {
			case _, ok := <-watcher.Events:
				if !ok {
					return
				}
				events.Add(1)
				last.Store(time.Now().UnixNano())
			case _, ok := <-watcher.Errors:
				if !ok {
					return
				}
			}
		}
	}()
	waitQuiet(&last)

	startEvents := events.Load()
	b.ResetTimer()
	cpuStart := processCPU(b)
	for i := 0; i < b.N; i++ {
		if err := os.WriteFile(tmp, []byte("{}"), 0o600); err != nil {
			b.Fatal(err)
		}
		if err := os.Rename(tmp, target); err != nil {
			b.Fatal(err)
		}
		time.Sleep(pause)
	}
	waitQuiet(&last)
	cpu := processCPU(b) - cpuStart
	b.StopTimer()

	b.ReportMetric(float64(cpu.Microseconds())/float64(b.N), "cpu-µs/rename")
	b.ReportMetric(float64(events.Load()-startEvents)/float64(b.N), "events/rename")
	b.ReportMetric(float64(fds), "open-fds")
}

// waitQuiet blocks until no event has arrived for a quarter second.
func waitQuiet(last *atomic.Int64) {
	const quiet = 250 * time.Millisecond
	deadline := time.Now().Add(time.Minute)
	for time.Now().Before(deadline) {
		if time.Since(time.Unix(0, last.Load())) >= quiet {
			return
		}
		time.Sleep(25 * time.Millisecond)
	}
}

func processCPU(b *testing.B) time.Duration {
	b.Helper()
	var ru syscall.Rusage
	if err := syscall.Getrusage(syscall.RUSAGE_SELF, &ru); err != nil {
		b.Fatal(err)
	}
	return time.Duration(ru.Utime.Nano() + ru.Stime.Nano())
}

// openDescriptors counts this process's open descriptors through /dev/fd. The
// directory read's own descriptor is included, which cancels in a difference.
func openDescriptors(b *testing.B) int {
	b.Helper()
	dir, err := os.Open("/dev/fd")
	if err != nil {
		b.Fatal(err)
	}
	defer dir.Close() //nolint:errcheck
	names, err := dir.Readdirnames(-1)
	if err != nil {
		b.Fatal(err)
	}
	return len(names)
}
