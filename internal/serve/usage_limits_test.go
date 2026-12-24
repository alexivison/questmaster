//go:build linux || darwin

package serve

import (
	"path/filepath"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func TestTrackerCarriesUsageLimitsOnceReported(t *testing.T) {
	env := seedServeFixture(t)
	snapshotter := testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })
	source, err := NewFileChangeSource(t.Context(), snapshotter, time.Hour)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()

	before, err := snapshotter.fullTracker()
	if err != nil {
		t.Fatal(err)
	}
	if before.UsageLimits != nil {
		t.Fatalf("usage limits = %+v before any reading", before.UsageLimits)
	}
	reset := env.now.Add(time.Hour).Unix()
	reading := state.UsageReading{FiveHour: &state.UsageSample{UsedPercent: 44, ResetsAt: reset}}
	if err := state.RecordUsage(env.store.Root(), state.UsageAccountClaude, reading, env.now); err != nil {
		t.Fatal(err)
	}
	after, err := snapshotter.TrackerForChange(source.classify(filepath.Join(env.store.Root(), state.UsageLimitsFile)))
	if err != nil {
		t.Fatal(err)
	}
	limits := after.UsageLimits
	if len(limits) != 1 || limits[0].Account != "claude" || limits[0].Weekly != nil || limits[0].FiveHour == nil || limits[0].FiveHour.UsedPercent != 44 {
		t.Fatalf("usage limits = %+v", limits)
	}
}
