package serve

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/fsnotify/fsnotify"
)

func TestMemorySwitchMutationsSetTheSwitchesAndRefuseBadInput(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })}
	project := addProjectFolder(t, srv, t.TempDir(), "app", "")
	settings := state.NewMemorySettingsStore(env.store.Root())
	send := func(method string, data map[string]any) Envelope {
		t.Helper()
		return srv.HandleRequest(t.Context(), Request{Method: method, Data: rawJSON(t, data)})
	}
	requireOK := func(reply Envelope) {
		t.Helper()
		if reply.OK == nil || !*reply.OK {
			t.Fatalf("mutation failed: %+v", reply)
		}
	}
	requireRefused := func(method string, data map[string]any) {
		t.Helper()
		reply := send(method, data)
		if reply.OK == nil || *reply.OK || strings.TrimSpace(reply.Error) == "" {
			t.Errorf("%s %#v = %+v, want a validation error", method, data, reply)
		}
	}

	requireOK(send("memory.enable", map[string]any{"enabled": false}))
	if got := readMemorySwitches(t, settings); got.GlobalEnabled() {
		t.Fatal("memory.enable false left the global switch on")
	}
	requireOK(send("memory.enable", map[string]any{"enabled": true}))
	if got := readMemorySwitches(t, settings); !got.GlobalEnabled() {
		t.Fatal("memory.enable true left the global switch off")
	}
	for _, data := range []map[string]any{{}, {"enabled": "false"}, {"enabled": nil}, {"enabled": 0}} {
		requireRefused("memory.enable", data)
	}

	reply := send("project.memory.enable", map[string]any{"project_id": project.ID, "enabled": false})
	requireOK(reply)
	if encoded, _ := json.Marshal(reply.Data); string(encoded) != `{"project_id":"`+project.ID+`","enabled":false}` {
		t.Fatalf("project.memory.enable reply = %s", encoded)
	}
	if got := readMemorySwitches(t, settings); got.ProjectEnabled(project.ID) || !got.GlobalEnabled() {
		t.Fatalf("project.memory.enable false set %+v, want only this project off", got)
	}

	const unknown = "/example/unknown/.git"
	unknownReply := send("project.memory.enable", map[string]any{"project_id": unknown, "enabled": false})
	if unknownReply.OK == nil || *unknownReply.OK || !strings.Contains(unknownReply.Error, "not found") {
		t.Fatalf("project.memory.enable for an unknown project = %+v, want a not-found error", unknownReply)
	}
	if _, listed := readMemorySwitches(t, settings).Projects[unknown]; listed {
		t.Fatal("an unknown project was written to the settings file")
	}
	requireRefused("project.memory.enable", map[string]any{"enabled": false})
	requireRefused("project.memory.enable", map[string]any{"project_id": project.ID, "enabled": "false"})
}

func TestTrackerReportsMemorySwitchesOnlyWhenOff(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })}
	project := addProjectFolder(t, srv, t.TempDir(), "app", "")
	settings := state.NewMemorySettingsStore(env.store.Root())

	snapshot := func() (TrackerSnapshot, string) {
		t.Helper()
		tracker, err := srv.Snapshotter.fullTracker()
		if err != nil {
			t.Fatalf("fullTracker: %v", err)
		}
		encoded, err := json.Marshal(tracker)
		if err != nil {
			t.Fatalf("marshal tracker: %v", err)
		}
		return tracker, string(encoded)
	}
	projectOf := func(tracker TrackerSnapshot) ProjectSnapshot {
		t.Helper()
		for _, p := range tracker.Projects {
			if p.ID == project.ID {
				return p
			}
		}
		t.Fatalf("project %s missing from the tracker", project.ID)
		return ProjectSnapshot{}
	}

	tracker, encoded := snapshot()
	if tracker.MemoryDisabled || projectOf(tracker).MemoryDisabled || strings.Contains(encoded, "memory_disabled") {
		t.Fatalf("memory on: fields set or present in %s", encoded)
	}

	if err := settings.SetEnabled(false); err != nil {
		t.Fatalf("SetEnabled(false): %v", err)
	}
	tracker, encoded = snapshot()
	if !tracker.MemoryDisabled || projectOf(tracker).MemoryDisabled || !strings.Contains(encoded, `"memory_disabled":true`) {
		t.Fatalf("global switch off: tracker = %s, want the global flag only", encoded)
	}

	if err := settings.SetEnabled(true); err != nil {
		t.Fatalf("SetEnabled(true): %v", err)
	}
	if err := settings.SetProjectEnabled(project.ID, false); err != nil {
		t.Fatalf("SetProjectEnabled(false): %v", err)
	}
	tracker, encoded = snapshot()
	if tracker.MemoryDisabled || !projectOf(tracker).MemoryDisabled || strings.Count(encoded, `"memory_disabled":true`) != 1 {
		t.Fatalf("project switch off: tracker = %s, want the project flag only", encoded)
	}
}

func TestFileChangeSourceWatchesTheMemorySettings(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	source, err := NewFileChangeSource(t.Context(), testSnapshotter(state.OpenStore(root), tmux.NewClient(fakeTmuxRunner{}), nil), time.Hour)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	memoryDir := filepath.Join(root, state.ProjectMemoryDir)
	settingsPath := filepath.Join(memoryDir, state.MemorySettingsFile)
	watched := func(path string) bool {
		source.mu.Lock()
		defer source.mu.Unlock()
		_, ok := source.watched[path]
		return ok
	}
	requireBroadTracker := func(what string, changes []Change) {
		t.Helper()
		if len(changes) != 1 || !changes[0].BroadTracker || !strings.Contains(strings.Join(changes[0].Topics, ","), topicTracker) {
			t.Fatalf("%s: changes = %+v, want one broad tracker change", what, changes)
		}
	}

	if watched(memoryDir) {
		t.Fatal("memory directory watched before it exists")
	}
	if err := os.Mkdir(memoryDir, 0o700); err != nil {
		t.Fatal(err)
	}
	requireBroadTracker("memory directory created", source.handleEvent(fsnotify.Event{Name: memoryDir, Op: fsnotify.Create}))
	if !watched(memoryDir) {
		t.Fatal("memory directory not watched once it exists")
	}

	if err := os.WriteFile(settingsPath+".tmp", []byte(`{"enabled":false}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if changes := source.handleEvent(fsnotify.Event{Name: settingsPath + ".tmp", Op: fsnotify.Create}); len(changes) != 0 {
		t.Fatalf("temporary settings file: changes = %+v, want none", changes)
	}
	if err := os.Rename(settingsPath+".tmp", settingsPath); err != nil {
		t.Fatal(err)
	}
	requireBroadTracker("settings file written", source.handleEvent(fsnotify.Event{Name: settingsPath, Op: fsnotify.Create}))

	noteDir := filepath.Join(memoryDir, "projectkey")
	if changes := source.handleEvent(fsnotify.Event{Name: filepath.Join(noteDir, state.ProjectMemoryNoteFile), Op: fsnotify.Write}); len(changes) != 0 {
		t.Fatalf("project note: changes = %+v, want none", changes)
	}

	if err := os.RemoveAll(memoryDir); err != nil {
		t.Fatal(err)
	}
	source.handleEvent(fsnotify.Event{Name: memoryDir, Op: fsnotify.Remove})
	if watched(memoryDir) {
		t.Fatal("memory directory still watched after it was removed")
	}
}

func readMemorySwitches(t *testing.T, store *state.MemorySettingsStore) state.MemorySettings {
	t.Helper()
	settings, err := store.Read()
	if err != nil {
		t.Fatalf("read memory settings: %v", err)
	}
	return settings
}
