//go:build linux || darwin

package serve

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmuxconfig"
	"github.com/fsnotify/fsnotify"
)

// Change is a topic-level invalidation produced by serve's file watcher or by
// the serve-side clock for elapsed/runtime fields. It names the smallest
// existing wire surfaces that need to be re-snapshotted; the payload shape
// remains the existing topic response.
type Change struct {
	Topics     []string
	SessionIDs []string
	Clock      bool
	// BroadTracker marks a tracker change that must rebuild the full tracker
	// snapshot, such as repo-colors edits or manifest rewrites that can alter
	// agent identity and repo grouping. It survives coalescing so a broad change
	// merged with per-session changes is not silently demoted to a delta.
	BroadTracker bool
	// Lifecycle marks a change that can alter tmux session liveness (manifest
	// create/delete, session-dir events) as opposed to a state.json/artifacts
	// content rewrite. Only lifecycle changes invalidate the tmux
	// list-sessions TTL cache. Survives coalescing like BroadTracker.
	Lifecycle bool
	TmuxHooks TmuxHookUpdate
}

// Affects reports whether the change should wake a subscriber for topic.
func (c Change) Affects(topic string) bool {
	if len(c.Topics) == 0 {
		return false
	}
	return contains(c.Topics, topic)
}

func allTopicsChange() Change {
	return Change{
		Topics:    []string{topicTracker, topicTmuxHooks},
		TmuxHooks: TmuxHookUpdate{Refresh: true},
	}
}

func topicChange(topics ...string) Change {
	return Change{Topics: dedupe(topics)}
}

func sessionChange() Change {
	return Change{Topics: []string{topicTracker}}
}

func clockChange() Change {
	return Change{Topics: []string{topicTracker}, Clock: true}
}

// ChangeSource publishes file-watch and clock invalidations to subscribers.
type ChangeSource interface {
	Subscribe(context.Context) (<-chan Change, func())
	Close() error
}

// FileChangeSource watches the durable qm files that feed serve's read models.
// It does not own state; it only turns filesystem events into topic
// invalidations.
type FileChangeSource struct {
	snapshotter *Snapshotter
	watcher     *fsnotify.Watcher
	cancel      context.CancelFunc
	once        sync.Once
	wg          sync.WaitGroup

	stateRoot string

	mu          sync.Mutex
	subscribers map[chan Change]struct{}
	watched     map[string]struct{}
}

type fileChangeTimer interface {
	C() <-chan time.Time
	Stop() bool
	Reset(time.Duration) bool
}

type realFileChangeTimer struct{ timer *time.Timer }

func (t realFileChangeTimer) C() <-chan time.Time { return t.timer.C }
func (t realFileChangeTimer) Stop() bool          { return t.timer.Stop() }
func (t realFileChangeTimer) Reset(d time.Duration) bool {
	return t.timer.Reset(d)
}

func newFileChangeTimer(d time.Duration) fileChangeTimer {
	return realFileChangeTimer{timer: time.NewTimer(d)}
}

// NewFileChangeSource creates and starts the serve file watcher. clockInterval
// drives only elapsed/runtime clock fields; state changes are watcher-driven.
func NewFileChangeSource(ctx context.Context, snapshotter *Snapshotter, clockInterval time.Duration) (*FileChangeSource, error) {
	if snapshotter == nil {
		return nil, fmt.Errorf("snapshotter with tmux router is required")
	}
	watcher, err := fsnotify.NewWatcher()
	if err != nil {
		return nil, fmt.Errorf("create file watcher: %w", err)
	}
	ctx, cancel := context.WithCancel(ctx)
	source := &FileChangeSource{
		snapshotter: snapshotter,
		watcher:     watcher,
		cancel:      cancel,
		stateRoot:   filepath.Clean(snapshotter.StateRoot()),
		subscribers: map[chan Change]struct{}{},
		watched:     map[string]struct{}{},
	}
	if err := source.addInitialWatches(); err != nil {
		watcher.Close() //nolint:errcheck
		cancel()
		return nil, err
	}
	source.wg.Add(1)
	go source.run(ctx, clockInterval)
	return source, nil
}

func (s *FileChangeSource) Subscribe(ctx context.Context) (<-chan Change, func()) {
	ch := make(chan Change, 32)
	var once sync.Once
	unsubscribe := func() {
		once.Do(func() {
			s.mu.Lock()
			delete(s.subscribers, ch)
			close(ch)
			s.mu.Unlock()
		})
	}

	s.mu.Lock()
	s.subscribers[ch] = struct{}{}
	s.mu.Unlock()

	go func() {
		<-ctx.Done()
		unsubscribe()
	}()
	return ch, unsubscribe
}

func (s *FileChangeSource) Close() error {
	var err error
	s.once.Do(func() {
		s.cancel()
		err = s.watcher.Close()
		s.wg.Wait()

		s.mu.Lock()
		for ch := range s.subscribers {
			delete(s.subscribers, ch)
		}
		s.mu.Unlock()
	})
	return err
}

func (s *FileChangeSource) addInitialWatches() error {
	if s.stateRoot == "" || s.stateRoot == "." {
		return nil
	}
	if err := s.watchDir(s.stateRoot); err != nil {
		return err
	}
	if err := s.watchInstructionsDirs(); err != nil {
		return err
	}
	entries, err := os.ReadDir(s.stateRoot)
	if err != nil {
		return fmt.Errorf("read state root for watches: %w", err)
	}
	for _, entry := range entries {
		if !entry.IsDir() || !state.IsValidSessionID(entry.Name()) {
			continue
		}
		if err := s.watchSessionDir(entry.Name()); err != nil {
			return err
		}
	}
	return nil
}

func (s *FileChangeSource) watchDir(dir string) error {
	dir = filepath.Clean(dir)
	if dir == "" || dir == "." {
		return nil
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create watch dir %s: %w", dir, err)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if _, ok := s.watched[dir]; ok {
		return nil
	}
	if err := s.watcher.Add(dir); err != nil {
		return fmt.Errorf("watch %s: %w", dir, err)
	}
	s.watched[dir] = struct{}{}
	return nil
}

func (s *FileChangeSource) run(ctx context.Context, clockInterval time.Duration) {
	s.runWith(ctx, clockInterval, s.watcher.Events, s.watcher.Errors, newFileChangeTimer)
}

func (s *FileChangeSource) runWith(
	ctx context.Context,
	clockInterval time.Duration,
	events <-chan fsnotify.Event,
	watcherErrors <-chan error,
	newTimer func(time.Duration) fileChangeTimer,
) {
	defer s.wg.Done()

	var ticker *time.Ticker
	var ticks <-chan time.Time
	if clockInterval > 0 {
		ticker = time.NewTicker(clockInterval)
		ticks = ticker.C
		defer ticker.Stop()
	}

	var pending Change
	var debounce fileChangeTimer
	var debounceC <-chan time.Time
	var maxWait fileChangeTimer
	var maxWaitC <-chan time.Time
	resetTimer := func(timer fileChangeTimer, d time.Duration) {
		if !timer.Stop() {
			select {
			case <-timer.C():
			default:
			}
		}
		timer.Reset(d)
	}
	stopTimer := func(timer fileChangeTimer) {
		if timer == nil {
			return
		}
		if !timer.Stop() {
			select {
			case <-timer.C():
			default:
			}
		}
	}
	queue := func(change Change) {
		if len(change.Topics) == 0 {
			return
		}
		pending = mergeChanges(pending, change)
		if debounce == nil {
			debounce = newTimer(watchDebounceWindow)
			debounceC = debounce.C()
			maxWait = newTimer(watchDebounceMaxWait)
			maxWaitC = maxWait.C()
			return
		}
		resetTimer(debounce, watchDebounceWindow)
	}
	flush := func() {
		if len(pending.Topics) > 0 {
			s.publish(pending)
			pending = Change{}
		}
		if debounce != nil {
			stopTimer(debounce)
			debounce = nil
			debounceC = nil
		}
		if maxWait != nil {
			stopTimer(maxWait)
			maxWait = nil
			maxWaitC = nil
		}
	}

	for {
		select {
		case <-ctx.Done():
			flush()
			return
		case <-ticks:
			s.publish(clockChange())
		case <-debounceC:
			flush()
		case <-maxWaitC:
			flush()
		case event, ok := <-events:
			if !ok {
				flush()
				return
			}
			if event.Op&fsnotify.Chmod == event.Op {
				continue
			}
			for _, change := range s.handleEvent(event) {
				queue(change)
			}
		case _, ok := <-watcherErrors:
			if !ok {
				flush()
				return
			}
			queue(Change{Topics: []string{topicTmuxHooks}, TmuxHooks: TmuxHookUpdate{Refresh: true}})
		}
	}
}

func (s *FileChangeSource) handleEvent(event fsnotify.Event) []Change {
	path := filepath.Clean(event.Name)
	s.maybeWatchSessionDir(path)
	s.maybeWatchInstructionsDir(path)
	change := s.classify(path)
	if len(change.Topics) == 0 {
		return nil
	}
	return []Change{change}
}

func (s *FileChangeSource) maybeWatchSessionDir(path string) {
	if s.stateRoot == "" || s.stateRoot == "." || filepath.Dir(path) != s.stateRoot {
		return
	}
	_ = s.watchSessionDir(filepath.Base(path))
}

// maybeWatchInstructionsDir watches the instructions directory and its project
// folders as they appear, so an edit of any instructions file reaches the tracker.
func (s *FileChangeSource) maybeWatchInstructionsDir(path string) {
	if s.stateRoot == "" || s.stateRoot == "." {
		return
	}
	dir := filepath.Join(s.stateRoot, state.InstructionsDir)
	switch filepath.Dir(path) {
	case s.stateRoot:
		if path == dir {
			_ = s.watchInstructionsDirs()
		}
	case dir:
		if info, err := os.Lstat(path); err == nil && info.IsDir() {
			_ = s.watchDir(path)
		}
	}
}

// watchInstructionsDirs watches the instructions directory, if it exists, and each
// project folder in it. fsnotify is not recursive, and the files that matter sit one
// level down. It does not create the directory (which watchDir would do) and drops the watch once the directory is gone.
func (s *FileChangeSource) watchInstructionsDirs() error {
	dir := filepath.Join(s.stateRoot, state.InstructionsDir)
	info, err := os.Lstat(dir)
	if err != nil || !info.IsDir() {
		s.unwatchDir(dir)
		return nil
	}
	if err := s.watchDir(dir); err != nil {
		return err
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return fmt.Errorf("read instructions directory for watches: %w", err)
	}
	for _, entry := range entries {
		if entry.IsDir() {
			if err := s.watchDir(filepath.Join(dir, entry.Name())); err != nil {
				return err
			}
		}
	}
	return nil
}

func (s *FileChangeSource) watchSessionDir(sessionID string) error {
	if !state.IsValidSessionID(sessionID) {
		return nil
	}
	path := filepath.Join(s.stateRoot, sessionID)
	manifest, err := os.Lstat(filepath.Join(s.stateRoot, sessionID+".json"))
	if err != nil || !manifest.Mode().IsRegular() {
		s.unwatchDir(path)
		return nil
	}
	info, err := os.Lstat(path)
	if err != nil || !info.IsDir() {
		return nil
	}
	return s.watchDir(path)
}

func (s *FileChangeSource) unwatchDir(path string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if _, ok := s.watched[path]; ok {
		_ = s.watcher.Remove(path)
		delete(s.watched, path)
	}
}

func (s *FileChangeSource) classify(path string) Change {
	base := filepath.Base(path)
	if ignoredWatchFile(base) {
		return Change{}
	}

	if s.stateRoot == "" || s.stateRoot == "." || !isWithin(path, s.stateRoot) {
		return Change{}
	}
	if s.isInstructionsPath(path) {
		change := topicChange(topicTracker)
		change.BroadTracker = true
		return change
	}
	if filepath.Dir(path) == s.stateRoot {
		if hook, ok := tmuxconfig.ParseHookNotification(base); ok {
			return Change{
				Topics:    []string{topicTmuxHooks},
				TmuxHooks: TmuxHookUpdate{Notifications: []tmuxconfig.HookNotification{hook}},
			}
		}
		if base == state.HealthSettingsFile {
			// The hand-off limit and budget set every session's score and the
			// snapshot's own health_limit_tokens and health_budget_contexts.
			change := topicChange(topicTracker)
			change.BroadTracker = true
			return change
		}
		if base == state.InstructionsDir {
			// The directory appearing or going away can change the instructions rows, so
			// the tracker is rebuilt after the watch above is in place.
			change := topicChange(topicTracker)
			change.BroadTracker = true
			return change
		}
		if base == filepath.Base(state.ArtifactsRegistryPath(s.stateRoot)) {
			change := topicChange(topicTracker)
			change.BroadTracker = true
			return change
		}
		if base == filepath.Base(state.PullRequestsRegistryPath(s.stateRoot)) {
			change := topicChange(topicTracker)
			change.BroadTracker = true
			return change
		}
		if base == filepath.Base(state.PullRequestStatusPath(s.stateRoot)) {
			change := topicChange(topicTracker)
			change.BroadTracker = true
			return change
		}
		if base == state.UsageLimitsFile {
			change := topicChange(topicTracker)
			change.BroadTracker = true
			return change
		}
		if base == filepath.Base(state.QuestsRegistryPath(s.stateRoot)) {
			change := topicChange(topicTracker)
			change.BroadTracker = true
			return change
		}
		if base == state.RepoColorsFile || base == state.ProjectRegistryFile {
			change := topicChange(topicTracker)
			change.BroadTracker = true
			return change
		}
		if strings.HasSuffix(base, ".json") {
			sessionID := strings.TrimSuffix(base, ".json")
			if state.IsValidSessionID(sessionID) {
				_ = s.watchSessionDir(sessionID)
				return s.sessionManifestChange(sessionID)
			}
		}
		if state.IsValidSessionID(base) {
			change := s.sessionChange(base)
			change.Lifecycle = true
			return change
		}
		return Change{}
	}

	sessionID := filepath.Base(filepath.Dir(path))
	if !state.IsValidSessionID(sessionID) {
		return Change{}
	}
	switch base {
	case "state.json", "state.jsonl", "state.jsonl.1", "artifacts.json":
		return s.sessionChange(sessionID)
	default:
		return Change{}
	}
}

func (s *FileChangeSource) sessionChange(sessionID string) Change {
	change := sessionChange()
	change.SessionIDs = []string{sessionID}
	return change
}

func (s *FileChangeSource) sessionManifestChange(sessionID string) Change {
	change := sessionChange()
	change.SessionIDs = []string{sessionID}
	change.BroadTracker = true
	change.Lifecycle = true
	return change
}

// isInstructionsPath reports whether path is an instructions file, general or in a
// project folder, or a project folder itself. They set the snapshot's instructions rows.
func (s *FileChangeSource) isInstructionsPath(path string) bool {
	dir := filepath.Join(s.stateRoot, state.InstructionsDir)
	switch filepath.Dir(path) {
	case dir:
		return strings.HasSuffix(path, ".md") || strings.HasPrefix(filepath.Base(path), "project-")
	default:
		return filepath.Dir(filepath.Dir(path)) == dir && strings.HasSuffix(path, ".md")
	}
}

func ignoredWatchFile(base string) bool {
	return strings.HasSuffix(base, ".tmp") ||
		strings.HasSuffix(base, ".lock") ||
		strings.HasPrefix(base, ".")
}

func (s *FileChangeSource) publish(change Change) {
	if len(change.Topics) == 0 {
		return
	}
	// Hold s.mu across the fan-out: unsubscribe() closes subscriber channels
	// under the same lock, so releasing it before sending would let a send race
	// a close and panic ("send on closed channel"). The sends are non-blocking
	// channel ops, so lock-hold stays nanosecond-scale.
	s.mu.Lock()
	defer s.mu.Unlock()
	for ch := range s.subscribers {
		select {
		case ch <- change:
		default:
			// Coalesce a backed-up client to a broad catch-up invalidation
			// without blocking the daemon's watcher loop.
			select {
			case <-ch:
			default:
			}
			select {
			case ch <- allTopicsChange():
			default:
			}
		}
	}
}

func isWithin(path, root string) bool {
	rel, err := filepath.Rel(root, path)
	if err != nil {
		return false
	}
	return rel == "." || (rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator)))
}

func contains(values []string, want string) bool {
	for _, value := range values {
		if value == want {
			return true
		}
	}
	return false
}

func dedupe(values []string) []string {
	out := make([]string, 0, len(values))
	seen := make(map[string]struct{}, len(values))
	for _, value := range values {
		if value == "" {
			continue
		}
		if _, ok := seen[value]; ok {
			continue
		}
		seen[value] = struct{}{}
		out = append(out, value)
	}
	return out
}

const (
	watchDebounceWindow  = 75 * time.Millisecond
	watchDebounceMaxWait = 200 * time.Millisecond
)

func mergeChanges(a, b Change) Change {
	return Change{
		Topics:       dedupe(append(append([]string{}, a.Topics...), b.Topics...)),
		SessionIDs:   dedupe(append(append([]string{}, a.SessionIDs...), b.SessionIDs...)),
		Clock:        a.Clock || b.Clock,
		BroadTracker: a.BroadTracker || b.BroadTracker,
		Lifecycle:    a.Lifecycle || b.Lifecycle,
		TmuxHooks:    mergeTmuxHookUpdates(a.TmuxHooks, b.TmuxHooks),
	}
}
