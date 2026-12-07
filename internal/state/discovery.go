//go:build linux || darwin

package state

import (
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

// DiscoverSessions returns all supported questmaster session manifests found in the state root.
// Non-session files, lock files, and corrupt manifests are silently skipped.
//
// A manifest is decoded only when its file changed since the last call on the
// same root, by any Store in the process (see manifestCache). The returned
// manifests are copies: editing them never changes a later result.
func (s *Store) DiscoverSessions() ([]Manifest, error) {
	entries, err := os.ReadDir(s.root)
	if err != nil {
		if os.IsNotExist(err) {
			dropManifestCache(s.root)
			return nil, nil
		}
		return nil, err
	}

	cache := manifestCacheFor(s.root)
	cache.mu.Lock()
	defer cache.mu.Unlock()

	var sessions []Manifest
	cache.gen++
	for _, e := range entries {
		name := e.Name()
		if e.IsDir() || !strings.HasSuffix(name, ".json") || strings.HasSuffix(name, ".lock") {
			continue
		}

		sessionID := strings.TrimSuffix(name, ".json")
		if !IsValidSessionID(sessionID) {
			continue
		}

		entry := cache.load(sessionID, filepath.Join(s.root, name))
		if !entry.ok {
			continue // skip corrupt manifests
		}
		if sessions == nil {
			sessions = make([]Manifest, 0, len(entries))
		}
		m := entry.manifest.Clone()
		m.SessionID = sessionID // filename is canonical, not JSON content
		sessions = append(sessions, m)
	}

	for id, entry := range cache.entries {
		if entry.gen != cache.gen {
			delete(cache.entries, id) // its file is gone from the listing
		}
	}
	return sessions, nil
}

// manifestCache holds the decoded manifests of one state root, so a listing
// decodes only the files that changed. One cache serves every Store on the root.
type manifestCache struct {
	mu      sync.Mutex
	gen     uint64                         // bumped per listing; entries not stamped with it are gone
	entries map[string]*manifestCacheEntry // by session ID
}

type manifestCacheEntry struct {
	stamp    fileStamp
	manifest Manifest // private to the cache: callers get clones
	ok       bool     // false: the file did not decode; retried when it changes
	gen      uint64   // the listing that last saw this file
}

var (
	manifestCachesMu sync.Mutex
	manifestCaches   = map[string]*manifestCache{}
)

func manifestCacheFor(root string) *manifestCache {
	root = filepath.Clean(root)
	manifestCachesMu.Lock()
	defer manifestCachesMu.Unlock()
	c := manifestCaches[root]
	if c == nil {
		c = &manifestCache{entries: map[string]*manifestCacheEntry{}}
		manifestCaches[root] = c
	}
	return c
}

func dropManifestCache(root string) {
	manifestCachesMu.Lock()
	delete(manifestCaches, filepath.Clean(root))
	manifestCachesMu.Unlock()
}

// load returns the entry for the manifest at path, decoding the file only when
// its stamp differs from the cached one. The caller holds c.mu.
func (c *manifestCache) load(id, path string) *manifestCacheEntry {
	info, err := os.Stat(path)
	if err != nil {
		delete(c.entries, id)
		return &manifestCacheEntry{}
	}
	stamp, stamped := stampOf(info)
	if prev := c.entries[id]; stamped && prev != nil && prev.stamp == stamp {
		prev.gen = c.gen
		return prev
	}

	// Read through one descriptor and stamp what was read, so the stamp can
	// never be newer than the content it guards.
	entry := &manifestCacheEntry{}
	f, err := os.Open(path)
	if err != nil {
		delete(c.entries, id)
		return entry
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil {
		delete(c.entries, id)
		return entry
	}
	stamp, stamped = stampOf(fi)
	data, err := io.ReadAll(f)
	if err != nil {
		delete(c.entries, id)
		return entry
	}
	if json.Unmarshal(data, &entry.manifest) == nil {
		entry.ok = true
	} else {
		entry.manifest = Manifest{}
	}
	entry.stamp = stamp
	entry.gen = c.gen
	if stamped {
		c.entries[id] = entry
	} else {
		delete(c.entries, id)
	}
	return entry
}

// SortByMtime sorts manifests by file modification time, newest first.
func SortByMtime(manifests []Manifest, root string) {
	type manifestWithTime struct {
		manifest Manifest
		modTime  time.Time
	}

	entries := make([]manifestWithTime, len(manifests))
	for i, manifest := range manifests {
		entries[i] = manifestWithTime{
			manifest: manifest,
			modTime:  fileModTime(filepath.Join(root, manifest.SessionID+".json")),
		}
	}

	sort.SliceStable(entries, func(i, j int) bool {
		return entries[i].modTime.After(entries[j].modTime)
	})

	for i, entry := range entries {
		manifests[i] = entry.manifest
	}
}

// TODO(dedup): duplicates agent/codex.go:statMTime. Consolidate in a
// shared fsutil package if a third caller appears.
func fileModTime(path string) time.Time {
	info, err := os.Stat(path)
	if err != nil {
		return time.Time{}
	}
	return info.ModTime()
}
