//go:build linux || darwin

package serve

import (
	"context"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/fsnotify/fsnotify"
)

func TestFileChangeSourceClassifiesManifestAndRegistryWrites(t *testing.T) {
	env := seedServeFixture(t)
	watcher, err := fsnotify.NewWatcher()
	if err != nil {
		t.Fatalf("create watcher: %v", err)
	}
	t.Cleanup(func() { _ = watcher.Close() })
	source := &FileChangeSource{
		snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		watcher:     watcher,
		stateRoot:   env.store.Root(),
		watched:     map[string]struct{}{},
	}

	change := source.classify(filepath.Join(env.store.Root(), "qm-demo.json"))
	if !reflect.DeepEqual(change.Topics, []string{topicTracker}) || !reflect.DeepEqual(change.SessionIDs, []string{"qm-demo"}) ||
		!change.BroadTracker || !change.Lifecycle {
		t.Fatalf("manifest change = %#v, want broad lifecycle tracker change for qm-demo", change)
	}

	change = source.classify(state.ArtifactsRegistryPath(env.store.Root()))
	if !reflect.DeepEqual(change.Topics, []string{topicTracker}) || !change.BroadTracker || len(change.SessionIDs) != 0 {
		t.Fatalf("root artifacts change = %#v, want broad tracker change", change)
	}

	change = source.classify(state.QuestsRegistryPath(env.store.Root()))
	if !reflect.DeepEqual(change.Topics, []string{topicTracker}) || !change.BroadTracker || len(change.SessionIDs) != 0 {
		t.Fatalf("root quests change = %#v, want broad tracker change", change)
	}
}

func TestManifestClassWriteBroadRefreshReadsPersistedClass(t *testing.T) {
	env := seedServeFixture(t)
	snapshotter := testSnapshotter(env.store, tmux.NewClient(fakeTmuxRunner{sessions: "qm-demo"}), func() time.Time { return env.now })
	first, err := snapshotter.TrackerForChange(Change{})
	if err != nil {
		t.Fatalf("initial tracker snapshot: %v", err)
	}
	if len(first.Sessions) != 1 || first.Sessions[0].Class != "" {
		t.Fatalf("initial master row = %#v, want no class before job runs", first.Sessions)
	}

	watcher, err := fsnotify.NewWatcher()
	if err != nil {
		t.Fatalf("create watcher: %v", err)
	}
	defer watcher.Close() //nolint:errcheck
	source := &FileChangeSource{
		snapshotter: snapshotter,
		watcher:     watcher,
		stateRoot:   env.store.Root(),
		watched:     map[string]struct{}{},
	}
	if _, err := env.store.SetSessionClassIfMissing("qm-demo", "wizard"); err != nil {
		t.Fatalf("set manifest class: %v", err)
	}
	change := source.classify(filepath.Join(env.store.Root(), "qm-demo.json"))
	if !change.BroadTracker || !change.Lifecycle {
		t.Fatalf("manifest event = %#v, want broad lifecycle rebuild", change)
	}

	updated, err := snapshotter.TrackerForChange(change)
	if err != nil {
		t.Fatalf("tracker snapshot after manifest event: %v", err)
	}
	if len(updated.Sessions) != 1 || updated.Sessions[0].Class != "wizard" {
		t.Fatalf("updated master rows = %#v, want persisted wizard class", updated.Sessions)
	}
}

func TestFileChangeSourceWatchesOnlyManifestDirectories(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	for _, id := range []string{"qm-manifest", "qm-orphan"} {
		if err := os.Mkdir(filepath.Join(root, id), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	manifest := filepath.Join(root, "qm-manifest.json")
	if err := os.WriteFile(manifest, []byte("{}"), 0o600); err != nil {
		t.Fatal(err)
	}
	source, err := NewFileChangeSource(t.Context(), testSnapshotter(state.OpenStore(root), tmux.NewClient(fakeTmuxRunner{}), nil), time.Hour)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	assertWatches := func(want ...string) {
		t.Helper()
		source.mu.Lock()
		defer source.mu.Unlock()
		if len(source.watched) != len(want) {
			t.Fatalf("watched=%v, want %v", source.watched, want)
		}
		for _, path := range want {
			if _, ok := source.watched[path]; !ok {
				t.Fatalf("%s not watched: %v", path, source.watched)
			}
		}
	}
	assertWatches(root, filepath.Join(root, "qm-manifest"))
	if err := os.Remove(manifest); err != nil {
		t.Fatal(err)
	}
	if err := source.watchSessionDir("qm-manifest"); err != nil {
		t.Fatal(err)
	}
	assertWatches(root)
	if err := os.WriteFile(filepath.Join(root, "qm-orphan.json"), []byte("{}"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := source.watchSessionDir("qm-orphan"); err != nil {
		t.Fatal(err)
	}
	assertWatches(root, filepath.Join(root, "qm-orphan"))
}

func TestFileChangeSourceSlowSubscriberCoalescesWithoutBlockingOthers(t *testing.T) {
	t.Parallel()
	slow := make(chan Change, 1)
	fast := make(chan Change, 2)
	source := &FileChangeSource{subscribers: map[chan Change]struct{}{slow: {}, fast: {}}}
	source.publish(topicChange(topicModels))
	done := make(chan struct{})
	go func() {
		source.publish(topicChange(topicDirSuggest))
		close(done)
	}()
	_ = receiveServeTestValue(t, done, "second publish to finish")
	if got := receiveServeTestValue(t, slow, "slow subscriber update"); !got.Affects(topicTracker) || !got.Affects(topicTmuxHooks) || !got.TmuxHooks.Refresh {
		t.Fatalf("slow subscriber did not coalesce to all topics: %+v", got)
	}
	first := receiveServeTestValue(t, fast, "first fast subscriber update")
	second := receiveServeTestValue(t, fast, "second fast subscriber update")
	if !reflect.DeepEqual(first.Topics, []string{topicModels}) || !reflect.DeepEqual(second.Topics, []string{topicDirSuggest}) {
		t.Fatalf("fast subscriber missed changes: first=%+v second=%+v", first, second)
	}
}

func TestFileChangeSourceClassifiesStateJSONLAsSessionChange(t *testing.T) {
	env := seedServeFixture(t)
	source := &FileChangeSource{
		snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		stateRoot:   env.store.Root(),
	}

	for _, name := range []string{"state.jsonl", "state.jsonl.1"} {
		change := source.classify(filepath.Join(env.store.Root(), "qm-demo", name))
		if !reflect.DeepEqual(change.Topics, []string{topicTracker}) {
			t.Fatalf("%s topics = %v, want tracker", name, change.Topics)
		}
		if !reflect.DeepEqual(change.SessionIDs, []string{"qm-demo"}) {
			t.Fatalf("%s session ids = %v, want qm-demo", name, change.SessionIDs)
		}
		if change.BroadTracker || change.Lifecycle {
			t.Fatalf("%s change = %#v, want narrow session tracker change", name, change)
		}
	}
}

type manualFileChangeTimer struct {
	initial time.Duration
	fired   chan time.Time
	resets  chan time.Duration
}

func (t *manualFileChangeTimer) C() <-chan time.Time { return t.fired }
func (t *manualFileChangeTimer) Stop() bool          { return true }
func (t *manualFileChangeTimer) Reset(d time.Duration) bool {
	t.resets <- d
	return true
}

func TestFileChangeSourceBurstFlushesAtMaxWait(t *testing.T) {
	const (
		sessionID  = "qm-burst"
		eventCount = 20
	)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	changes := make(chan Change, 1)
	source := &FileChangeSource{
		stateRoot:   t.TempDir(),
		subscribers: map[chan Change]struct{}{changes: {}},
		watched:     map[string]struct{}{},
	}
	events := make(chan fsnotify.Event)
	eventErrors := make(chan error)
	timers := make(chan *manualFileChangeTimer, 2)
	newTimer := func(d time.Duration) fileChangeTimer {
		timer := &manualFileChangeTimer{
			initial: d,
			fired:   make(chan time.Time, 1),
			resets:  make(chan time.Duration, eventCount),
		}
		timers <- timer
		return timer
	}
	done := make(chan struct{})
	source.wg.Add(1)
	go func() {
		source.runWith(ctx, 0, events, eventErrors, newTimer)
		close(done)
	}()
	path := filepath.Join(source.stateRoot, sessionID, "state.json")
	event := fsnotify.Event{Name: path, Op: fsnotify.Write}
	events <- event
	debounce := receiveServeTestValue(t, timers, "debounce timer")
	maxWait := receiveServeTestValue(t, timers, "max-wait timer")
	if debounce.initial != watchDebounceWindow || maxWait.initial != watchDebounceMaxWait {
		t.Fatalf("initial timers = %s and %s, want debounce %s and max wait %s", debounce.initial, maxWait.initial, watchDebounceWindow, watchDebounceMaxWait)
	}
	for range eventCount - 1 {
		events <- event
		if got := receiveServeTestValue(t, debounce.resets, "debounce timer reset"); got != watchDebounceWindow {
			t.Fatalf("debounce reset = %s, want %s", got, watchDebounceWindow)
		}
	}
	select {
	case change := <-changes:
		t.Fatalf("burst flushed before max wait: %+v", change)
	default:
	}
	maxWait.fired <- time.Time{}
	change := receiveServeTestValue(t, changes, "max-wait change notification")
	if !change.Affects(topicTracker) || !slices.Contains(change.SessionIDs, sessionID) {
		t.Fatalf("max-wait change = %+v", change)
	}
	cancel()
	_ = receiveServeTestValue(t, done, "file change source to stop")
}
