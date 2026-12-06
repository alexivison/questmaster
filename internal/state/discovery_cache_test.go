//go:build linux || darwin

package state

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"sync"
	"testing"
	"time"
)

func newCacheTestStore(t *testing.T) *Store {
	t.Helper()
	s, err := NewStore(filepath.Join(t.TempDir(), "state"))
	if err != nil {
		t.Fatalf("NewStore: %v", err)
	}
	return s
}

func discoverTitles(t *testing.T, s *Store) map[string]string {
	t.Helper()
	sessions, err := s.DiscoverSessions()
	if err != nil {
		t.Fatalf("DiscoverSessions: %v", err)
	}
	titles := map[string]string{}
	for _, m := range sessions {
		titles[m.SessionID] = m.Title
	}
	return titles
}

func cacheEntryCount(root string) int {
	c := manifestCacheFor(root)
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.entries)
}

func TestDiscoverSessions_SeesRewriteWithSameSizeAndPreservedMtime(t *testing.T) {
	t.Parallel()
	s := newCacheTestStore(t)
	if err := s.Create(Manifest{SessionID: "qm-a", Title: "aaaa"}); err != nil {
		t.Fatal(err)
	}
	if got := discoverTitles(t, s)["qm-a"]; got != "aaaa" {
		t.Fatalf("title: got %q", got)
	}

	path := s.manifestPath("qm-a")
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	// Rewrite in place with the same size and put the old mtime back, as a
	// preserved-mtime write does; only inode and ctime can tell.
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	next := []byte(string(data))
	idx := indexOf(next, "aaaa")
	copy(next[idx:], "bbbb")
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, next, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(tmp, info.ModTime(), info.ModTime()); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(tmp, path); err != nil {
		t.Fatal(err)
	}
	after, _ := os.Stat(path)
	if after.Size() != info.Size() || !after.ModTime().Equal(info.ModTime()) {
		t.Fatalf("setup: size/mtime changed (%d/%v -> %d/%v)", info.Size(), info.ModTime(), after.Size(), after.ModTime())
	}

	if got := discoverTitles(t, s)["qm-a"]; got != "bbbb" {
		t.Fatalf("title after same-size preserved-mtime rewrite: got %q, want bbbb", got)
	}
}

func indexOf(b []byte, sub string) int {
	for i := 0; i+len(sub) <= len(b); i++ {
		if string(b[i:i+len(sub)]) == sub {
			return i
		}
	}
	return -1
}

func TestDiscoverSessions_SeesChangeMadeThroughAnotherStore(t *testing.T) {
	t.Parallel()
	first := newCacheTestStore(t)
	second := OpenStore(first.Root())
	if err := first.Create(Manifest{SessionID: "qm-a", Title: "one"}); err != nil {
		t.Fatal(err)
	}
	if got := discoverTitles(t, first)["qm-a"]; got != "one" {
		t.Fatalf("title: got %q", got)
	}

	if err := second.Update("qm-a", func(m *Manifest) { m.Title = "two" }); err != nil {
		t.Fatal(err)
	}
	if err := second.Create(Manifest{SessionID: "qm-b", Title: "new"}); err != nil {
		t.Fatal(err)
	}
	got := discoverTitles(t, first)
	if got["qm-a"] != "two" || got["qm-b"] != "new" {
		t.Fatalf("titles after second-store writes: %v", got)
	}
}

func TestDiscoverSessions_ReturnsCopiesNotCacheMemory(t *testing.T) {
	t.Parallel()
	s := newCacheTestStore(t)
	m := Manifest{
		SessionID: "qm-a",
		Agents:    []AgentManifest{{Name: "claude", Role: "agent", CLI: "claude"}},
		Workers:   []string{"qm-w1"},
		Display:   &DisplayMetadata{Color: "red", Extra: map[string]json.RawMessage{"d": json.RawMessage(`"x"`)}},
	}
	m.SetExtra("note", "hello")
	if err := s.Create(m); err != nil {
		t.Fatal(err)
	}

	want, err := s.DiscoverSessions()
	if err != nil || len(want) != 1 {
		t.Fatalf("DiscoverSessions: %v, %d", err, len(want))
	}
	want = []Manifest{want[0].Clone()}

	got, _ := s.DiscoverSessions()
	e := got[0]
	e.Agents[0].Name = "mutated"
	e.Agents = append(e.Agents, AgentManifest{Name: "extra"})
	e.Workers[0] = "mutated"
	e.Workers = append(e.Workers, "qm-w2")
	e.Display.Color = "blue"
	e.Display.Extra["d"] = append(e.Display.Extra["d"], 'Z')
	e.Display.Extra["new"] = json.RawMessage(`1`)
	e.Extra["note"] = append(e.Extra["note"], 'Z')
	e.SetExtra("title_locked", "1")
	e.Extra["added"] = json.RawMessage(`2`)
	e.Title = "mutated"

	again, _ := s.DiscoverSessions()
	if !reflect.DeepEqual(again, want) {
		t.Fatalf("a caller's edit reached the next result:\n got %+v\nwant %+v", again[0], want[0])
	}
}

func TestDiscoverSessions_DeletedManifestLeavesCache(t *testing.T) {
	t.Parallel()
	s := newCacheTestStore(t)
	for i := 0; i < 4; i++ {
		if err := s.Create(Manifest{SessionID: fmt.Sprintf("qm-%d", i)}); err != nil {
			t.Fatal(err)
		}
	}
	discoverTitles(t, s)
	if n := cacheEntryCount(s.Root()); n != 4 {
		t.Fatalf("cache entries: got %d, want 4", n)
	}

	if err := os.Remove(s.manifestPath("qm-2")); err != nil {
		t.Fatal(err)
	}
	got := discoverTitles(t, s)
	if _, ok := got["qm-2"]; ok || len(got) != 3 {
		t.Fatalf("sessions after delete: %v", got)
	}
	if n := cacheEntryCount(s.Root()); n != 3 {
		t.Fatalf("cache entries after delete: got %d, want 3", n)
	}
}

func TestDiscoverSessions_CorruptManifestSkippedThenPickedUp(t *testing.T) {
	t.Parallel()
	s := newCacheTestStore(t)
	path := s.manifestPath("qm-a")
	if err := os.WriteFile(path, []byte("{not json"), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := discoverTitles(t, s); len(got) != 0 {
		t.Fatalf("corrupt manifest listed: %v", got)
	}
	if got := discoverTitles(t, s); len(got) != 0 {
		t.Fatalf("corrupt manifest listed on second call: %v", got)
	}

	// Fix it by renaming a new file into place.
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(`{"title":"ok"}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(tmp, path); err != nil {
		t.Fatal(err)
	}
	if got := discoverTitles(t, s); got["qm-a"] != "ok" {
		t.Fatalf("fixed manifest not picked up: %v", got)
	}
}

func TestDiscoverSessions_ConcurrentWithWrites(t *testing.T) {
	t.Parallel()
	s := newCacheTestStore(t)
	other := OpenStore(s.Root())
	for i := 0; i < 8; i++ {
		if err := s.Create(Manifest{SessionID: fmt.Sprintf("qm-%d", i)}); err != nil {
			t.Fatal(err)
		}
	}

	var wg sync.WaitGroup
	deadline := time.Now().Add(300 * time.Millisecond)
	for r := 0; r < 4; r++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for time.Now().Before(deadline) {
				sessions, err := s.DiscoverSessions()
				if err != nil {
					t.Errorf("DiscoverSessions: %v", err)
					return
				}
				for _, m := range sessions {
					m.Workers = append(m.Workers, "x")
					if m.Extra == nil {
						m.Extra = map[string]json.RawMessage{}
					}
					m.Extra["k"] = json.RawMessage(`1`)
				}
			}
		}()
	}
	for w := 0; w < 2; w++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := 0; time.Now().Before(deadline); i++ {
				id := fmt.Sprintf("qm-%d", i%8)
				if err := other.Update(id, func(m *Manifest) { m.Title = fmt.Sprint(i) }); err != nil {
					t.Errorf("Update: %v", err)
					return
				}
			}
		}()
	}
	wg.Wait()
}

func TestManifestClone_CoversEveryReferenceField(t *testing.T) {
	t.Parallel()
	// Guard against a new slice, map or pointer field that Clone forgets.
	typ := reflect.TypeOf(Manifest{})
	handled := map[string]bool{"Agents": true, "Workers": true, "Display": true, "Extra": true}
	for i := 0; i < typ.NumField(); i++ {
		f := typ.Field(i)
		switch f.Type.Kind() {
		case reflect.Slice, reflect.Map, reflect.Pointer, reflect.Interface, reflect.Chan, reflect.Func:
			if !handled[f.Name] {
				t.Errorf("Manifest.%s is a reference type Clone does not copy", f.Name)
			}
		}
	}
	for _, typ := range []reflect.Type{reflect.TypeOf(AgentManifest{}), reflect.TypeOf(DisplayMetadata{})} {
		for i := 0; i < typ.NumField(); i++ {
			f := typ.Field(i)
			switch f.Type.Kind() {
			case reflect.Slice, reflect.Pointer, reflect.Interface, reflect.Chan, reflect.Func:
				t.Errorf("%s.%s is a reference type Clone does not copy", typ.Name(), f.Name)
			case reflect.Map:
				if typ.Name() != "DisplayMetadata" || f.Name != "Extra" {
					t.Errorf("%s.%s is a map Clone does not copy", typ.Name(), f.Name)
				}
			}
		}
	}
}
