//go:build linux || darwin

package state_test

import (
	"fmt"
	"path/filepath"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/state/statetest"
)

func BenchmarkDiscoverSessions(b *testing.B) {
	// A sub-benchmark body runs again for each b.N it tries, so a root is built
	// once, on first use, and owned by the parent, which outlives those runs.
	parent := b
	stores := map[int]*state.Store{}
	for _, count := range []int{100, 500, 2000} {
		b.Run(fmt.Sprintf("manifests=%d", count), func(b *testing.B) {
			s := stores[count]
			if s == nil {
				s = statetest.SeedStoppedSessions(parent, filepath.Join(parent.TempDir(), "state"), count).Store
				stores[count] = s
			}

			// Freshly written files read slowly the first time (the OS scans
			// them), which would swamp a one-iteration run. Read them once.
			if _, err := s.DiscoverSessions(); err != nil {
				b.Fatalf("DiscoverSessions: %v", err)
			}

			b.ReportAllocs()
			b.ResetTimer()

			for i := 0; i < b.N; i++ {
				sessions, err := s.DiscoverSessions()
				if err != nil {
					b.Fatalf("DiscoverSessions: %v", err)
				}
				if len(sessions) != count {
					b.Fatalf("session count: got %d, want %d", len(sessions), count)
				}
			}

			b.StopTimer()
		})
	}
}
