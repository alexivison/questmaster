//go:build linux || darwin

package state

import (
	"errors"
	"strings"
	"testing"
)

func TestCheckWorkerTitle(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name     string
		master   string
		title    string
		except   string
		wantTook string // worker ID named in the error, "" for no clash
	}{
		{name: "free title", master: "qm-master", title: "Docs"},
		{name: "exact clash", master: "qm-master", title: "Build", wantTook: "qm-build"},
		{name: "case-only clash", master: "qm-master", title: "bUILD", wantTook: "qm-build"},
		{name: "whitespace clash", master: "qm-master", title: "  Build \t", wantTook: "qm-build"},
		{name: "stopped worker still counts", master: "qm-master", title: "Stopped", wantTook: "qm-stopped"},
		{name: "same title under another master", master: "qm-empty", title: "Build"},
		{name: "deleted worker's title is free", master: "qm-master", title: "Gone"},
		{name: "renaming a worker ignores itself", master: "qm-master", title: "BUILD", except: "qm-build"},
		{name: "missing master has no siblings", master: "qm-nomaster", title: "Build"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := newWorkerTitleStore(t)

			err := store.CheckWorkerTitle(tc.master, tc.title, tc.except)
			if tc.wantTook == "" {
				if err != nil {
					t.Fatalf("CheckWorkerTitle = %v, want nil", err)
				}
				return
			}
			var taken *WorkerTitleTakenError
			if !errors.As(err, &taken) {
				t.Fatalf("CheckWorkerTitle = %v, want *WorkerTitleTakenError", err)
			}
			if taken.WorkerID != tc.wantTook || taken.MasterID != tc.master {
				t.Fatalf("error names worker %q of %q, want %q of %q", taken.WorkerID, taken.MasterID, tc.wantTook, tc.master)
			}
			if msg := err.Error(); !strings.Contains(msg, tc.wantTook) || !strings.Contains(msg, "already used") {
				t.Fatalf("error %q should name %s and say the title is already used", msg, tc.wantTook)
			}
		})
	}
}

// newWorkerTitleStore seeds qm-master with a running worker "Build", a stopped
// worker "Stopped" and a listed worker "Gone" whose manifest was deleted, plus
// qm-other, another master with its own "Build" worker, and qm-empty, a
// master with no workers.
func newWorkerTitleStore(t *testing.T) *Store {
	t.Helper()
	store, err := NewStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	create := func(m Manifest) {
		t.Helper()
		if err := store.Create(m); err != nil {
			t.Fatalf("create %s: %v", m.SessionID, err)
		}
	}
	create(Manifest{SessionID: "qm-master", Title: "Master", SessionType: "master", Workers: []string{"qm-build", "qm-stopped", "qm-gone"}})
	create(Manifest{SessionID: "qm-other", Title: "Other", SessionType: "master", Workers: []string{"qm-other-build"}})
	create(Manifest{SessionID: "qm-empty", Title: "Empty", SessionType: "master"})
	for _, w := range []struct{ id, title, parent string }{
		{"qm-build", "Build", "qm-master"},
		{"qm-stopped", "Stopped", "qm-master"},
		{"qm-other-build", "Build", "qm-other"},
	} {
		m := Manifest{SessionID: w.id, Title: w.title}
		m.SetExtra("parent_session", w.parent)
		create(m)
	}
	return store
}
