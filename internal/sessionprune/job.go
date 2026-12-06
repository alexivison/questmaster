//go:build linux || darwin

package sessionprune

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

const (
	// JobName is the daemon job's name.
	JobName = "session-prune"
	// startDelay is how long after the daemon takes its jobs the first pass waits.
	startDelay = time.Minute
	// passInterval separates two passes.
	passInterval = 24 * time.Hour
	// retryInterval replaces passInterval after a failed pass, such as an
	// incomplete tmux inventory.
	retryInterval = time.Hour
)

// Job prunes stale sessions once a day under the daemon's jobs.lock, with the
// age and the on/off switch read from prune-settings.json at each pass.
type Job struct {
	store  *state.Store
	router *tmuxroute.Router
	// sleep waits for d or until ctx ends, and returns ctx's error then.
	sleep func(ctx context.Context, d time.Duration) error
	logf  func(format string, args ...any)
	// legacyRoot is where old-layout runtime directories live; empty skips them.
	legacyRoot string
}

// NewJob returns the job for the state root of store.
func NewJob(store *state.Store, router *tmuxroute.Router) *Job {
	j := &Job{store: store, router: router, sleep: sleepContext, logf: logToStderr}
	if filepath.Clean(store.Root()) == filepath.Clean(state.StateRoot()) {
		j.legacyRoot = "/tmp"
	}
	return j
}

func (*Job) Name() string { return JobName }

// HasWork is always false: pruning must never keep an idle daemon alive.
func (*Job) HasWork() bool { return false }

// Run waits startDelay, prunes, then prunes again every passInterval until ctx ends.
func (j *Job) Run(ctx context.Context) error {
	wait := startDelay
	for {
		if err := j.sleep(ctx, wait); err != nil {
			return nil
		}
		wait = passInterval
		if err := j.pass(ctx); err != nil {
			if ctx.Err() != nil {
				return nil
			}
			j.logf("daemon job %s: %v", JobName, err)
			wait = retryInterval
		}
	}
}

// pass runs one prune with the current settings. An unreadable or invalid
// settings file counts as the defaults.
func (j *Job) pass(ctx context.Context) error {
	settings, err := state.ReadPruneSettings(j.store.Root())
	if err != nil {
		j.logf("daemon job %s: %v; using the defaults", JobName, err)
	}
	if !settings.Enabled {
		return nil
	}
	result, err := Run(ctx, j.store, j.router, Options{Days: settings.Days, LegacyRoot: j.legacyRoot})
	for _, path := range result.Paths {
		j.logf("daemon job %s: removed %s", JobName, path)
	}
	return err
}

func sleepContext(ctx context.Context, d time.Duration) error {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return nil
	}
}

func logToStderr(format string, args ...any) {
	fmt.Fprintf(os.Stderr, format+"\n", args...)
}
