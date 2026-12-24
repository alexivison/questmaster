//go:build linux || darwin

package tmuxroute

import (
	"context"
	"fmt"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state/statetest"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
)

// benchmarkLiveSessions is how many sessions the fake tmux server reports.
const benchmarkLiveSessions = 30

// BenchmarkRouterInventory repeats Inventory against a synthetic state root.
// The tmux half answers from its one-second cache after the first call; every
// call still discovers all the manifests.
func BenchmarkRouterInventory(b *testing.B) {
	// A sub-benchmark body runs again for each b.N it tries, so a root is built
	// once, on first use, and owned by the parent, which outlives those runs.
	parent := b
	roots := map[int]statetest.Seeded{}
	for _, manifests := range []int{500, 2000} {
		b.Run(fmt.Sprintf("manifests=%d", manifests), func(b *testing.B) {
			seeded, ok := roots[manifests]
			if !ok {
				seeded = statetest.SeedStoppedSessions(parent, filepath.Join(parent.TempDir(), "state"), manifests)
				roots[manifests] = seeded
			}
			live := strings.Join(seeded.IDs[:benchmarkLiveSessions], "\n")
			client := tmux.NewClient(tmuxtest.RunnerFunc(func(context.Context, ...string) (string, error) { return live, nil }))
			r := New(seeded.Store, map[string]*tmux.Client{statetest.TmuxLabel: client}, func() string { return statetest.TmuxLabel }, nil)
			if inv := r.Inventory(context.Background()); len(inv.Rows) != benchmarkLiveSessions {
				b.Fatalf("inventory rows: got %d, want %d", len(inv.Rows), benchmarkLiveSessions)
			}

			b.ReportAllocs()
			b.ResetTimer()

			for i := 0; i < b.N; i++ {
				if inv := r.Inventory(context.Background()); len(inv.Rows) != benchmarkLiveSessions {
					b.Fatalf("inventory rows: got %d, want %d", len(inv.Rows), benchmarkLiveSessions)
				}
			}

			b.StopTimer()
		})
	}
}
