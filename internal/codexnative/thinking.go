//go:build linux || darwin

package codexnative

import (
	"slices"
	"strings"
	"sync"
	"time"
)

// maxQueuedThinking bounds the summaries waiting for the writer. A summary costs a
// store write, so a burst can outrun the writer; past this many, the read loop waits
// for room rather than dropping one.
const maxQueuedThinking = 64

// thinkingDrainWait bounds how long a stopping launcher waits for the writer to record
// what is queued, so a stuck store cannot hold up the exit.
const thinkingDrainWait = 5 * time.Second

// thinkingLog records reasoning summaries on a writer goroutine. The read loop only
// queues them: a store write costs milliseconds, and the read loop serves every
// notification of the thread.
type thinkingLog struct {
	record    func(text string, at time.Time) error
	logf      func(format string, args ...any)
	jobs      chan thinkingJob
	quit      chan struct{}
	done      chan struct{}
	stopOnce  sync.Once
	drainWait time.Duration
}

type thinkingJob struct {
	text string
	at   time.Time
}

// newThinkingLog starts the writer, which records through record. A nil record drops
// what it is given.
func newThinkingLog(record func(text string, at time.Time) error, logf func(format string, args ...any)) *thinkingLog {
	l := &thinkingLog{
		record: record, logf: logf,
		jobs: make(chan thinkingJob, maxQueuedThinking),
		quit: make(chan struct{}), done: make(chan struct{}),
		drainWait: thinkingDrainWait,
	}
	go l.run()
	return l
}

// add queues a summary. It waits only while the queue is full, and returns at once
// once the writer has stopped.
func (l *thinkingLog) add(text string, at time.Time) {
	select {
	case <-l.done:
		return
	default:
	}
	select {
	case l.jobs <- thinkingJob{text: text, at: at}:
	case <-l.done:
	}
}

// run records each queued summary in order. Once stopped, it records what is still
// queued, then returns.
func (l *thinkingLog) run() {
	defer close(l.done)
	for {
		select {
		case job := <-l.jobs:
			l.write(job)
		case <-l.quit:
			for {
				select {
				case job := <-l.jobs:
					l.write(job)
				default:
					return
				}
			}
		}
	}
}

func (l *thinkingLog) write(job thinkingJob) {
	if l.record == nil {
		return
	}
	if err := l.record(job.text, job.at); err != nil {
		l.logf("record thinking: %v", err)
	}
}

// stop ends the writer once it has recorded what is queued, and waits for it, for at
// most drainWait.
func (l *thinkingLog) stop() {
	l.stopOnce.Do(func() { close(l.quit) })
	timer := time.NewTimer(l.drainWait)
	defer timer.Stop()
	select {
	case <-l.done:
	case <-timer.C:
		l.logf("the thinking writer did not finish within %s", l.drainWait)
	}
}

// streamedSummary is the summary a reasoning item streams as deltas before it
// completes: the text of each summary part, by index, kept to maxThinkingBytes in all.
type streamedSummary struct {
	parts map[int]*strings.Builder
	size  int
}

// add appends a delta to a part. Once maxThinkingBytes are kept, the rest is dropped.
func (s *streamedSummary) add(part int, delta string) {
	room := maxThinkingBytes - s.size
	if room <= 0 || delta == "" {
		return
	}
	if len(delta) > room {
		delta = delta[:room]
	}
	if s.parts == nil {
		s.parts = make(map[int]*strings.Builder)
	}
	b := s.parts[part]
	if b == nil {
		b = new(strings.Builder)
		s.parts[part] = b
	}
	b.WriteString(delta)
	s.size += len(delta)
}

// text is the summary the parts make, in index order, as a completed item's summary
// reads.
func (s *streamedSummary) text() string {
	indexes := make([]int, 0, len(s.parts))
	for i := range s.parts {
		indexes = append(indexes, i)
	}
	slices.Sort(indexes)
	parts := make([]string, 0, len(indexes))
	for _, i := range indexes {
		parts = append(parts, s.parts[i].String())
	}
	return joinSummary(parts)
}

// joinSummary is a summary's non-empty parts, trimmed and joined by a blank line.
func joinSummary(parts []string) string {
	kept := make([]string, 0, len(parts))
	for _, part := range parts {
		if part = strings.TrimSpace(part); part != "" {
			kept = append(kept, part)
		}
	}
	return strings.Join(kept, "\n\n")
}
