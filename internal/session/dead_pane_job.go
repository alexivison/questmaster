//go:build linux || darwin

package session

import (
	"context"
	"errors"
	"fmt"
	"os"
	"sync/atomic"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

const (
	// deadPanePass is how often the job looks at the agent panes.
	deadPanePass = 10 * time.Second
	// deadPaneScan bounds a pass's looking (the inventory and one list-panes per
	// server).
	deadPaneScan = 15 * time.Second
	// deadPaneGrace is how long a pane must have been dead before the job marks
	// its row: a harness that does have an exit hook is writing its own stopped
	// row about now, and a Continue or switch may be about to respawn the pane.
	deadPaneGrace = 5 * time.Second
	// deadPaneLockWait bounds the wait for a session's lifecycle lock. A session
	// whose lifecycle is busy (a Continue, a handoff step) is looked at again next
	// pass.
	deadPaneLockWait = 5 * time.Second
	// deadPaneErrorLogEvery bounds how often a pass error that keeps repeating is
	// logged.
	deadPaneErrorLogEvery = time.Minute
)

// DeadPaneJob marks the row of an agent whose pane is dead stopped. Agent panes
// stay after their process exits (remain-on-exit), and a row's state comes only
// from hooks and launchers: a process that dies with none (SIGKILL, an OOM kill, a
// crash, a Codex TUI the user quit) would stay working, blocked or idle for a pane
// that will never move again. It runs under the daemon's jobs.lock and keeps
// nothing durable: a restart only restarts the grace for a pane whose server does
// not report its death time.
//
// A row is marked only when all of these hold:
//   - its agent pane is dead and its row is not already stopped, or says stopped
//     only because a harness's exit hook did while the pane's process was killed or
//     failed: a killed headless launcher's harness reads the end of its input and
//     exits as if it were quit;
//   - the pane has been dead for deadPaneGrace;
//   - the manifest carries no live switching flag (a jump or return is replacing
//     the process: state.TUISwitching) and no pending handoff holds the session;
//   - under the session's lifecycle lock, the same pane is still dead.
type DeadPaneJob struct {
	store  *state.Store
	router *tmuxroute.Router
	now    func() time.Time
	grace  time.Duration
	// interval overrides deadPanePass in tests.
	interval time.Duration

	hasWork atomic.Bool
	// firstSeen is when a dead pane was first seen dead, for a tmux that does not
	// report pane_dead_time. Keyed by session and pane ID.
	firstSeen map[string]time.Time
}

// NewDeadPaneJob returns the job.
func NewDeadPaneJob(store *state.Store, router *tmuxroute.Router) *DeadPaneJob {
	return &DeadPaneJob{
		store: store, router: router, now: time.Now, grace: deadPaneGrace,
		firstSeen: make(map[string]time.Time),
	}
}

func (*DeadPaneJob) Name() string { return "dead-pane-reconcile" }

// HasWork is true while a managed agent session is live.
func (j *DeadPaneJob) HasWork() bool { return j.hasWork.Load() }

// Run looks at the agent panes until ctx ends. A pass error is logged and the
// next pass still runs: returning would make the daemon sleep a backoff that only
// grows and is never reset, which would leave the job at about one pass a minute
// after a few transient tmux errors.
func (j *DeadPaneJob) Run(ctx context.Context) error {
	interval := j.interval
	if interval <= 0 {
		interval = deadPanePass
	}
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	var lastLogged string
	var lastLoggedAt time.Time
	for ctx.Err() == nil {
		if err := j.step(ctx); err != nil && ctx.Err() == nil {
			j.hasWork.Store(true)
			// An error that repeats every pass is logged when it changes or once a minute.
			if text := err.Error(); text != lastLogged || time.Since(lastLoggedAt) >= deadPaneErrorLogEvery {
				fmt.Fprintf(os.Stderr, "daemon job %s: %v\n", j.Name(), err)
				lastLogged, lastLoggedAt = text, time.Now()
			}
		}
		select {
		case <-ctx.Done():
		case <-ticker.C:
		}
	}
	return nil
}

func (j *DeadPaneJob) step(ctx context.Context) error {
	manifests, err := j.store.DiscoverSessions()
	if err != nil {
		return err
	}
	byID := make(map[string]state.Manifest)
	for _, m := range manifests {
		if m.AgentSessionType() != "" && state.IsValidSessionID(m.SessionID) && !m.NeedsTmuxBackfill() {
			byID[m.SessionID] = m
		}
	}
	if len(byID) == 0 || j.router == nil {
		j.hasWork.Store(false)
		clear(j.firstSeen)
		if len(byID) > 0 {
			return errors.New("tmux router is required to read agent panes")
		}
		return nil
	}
	scanCtx, cancelScan := context.WithTimeout(ctx, deadPaneScan)
	defer cancelScan()
	inv := j.router.Inventory(scanCtx)
	// The sessions each server reports live that this job manages.
	byServer := make(map[string]map[string]state.Manifest)
	for _, row := range inv.Rows {
		m, ok := byID[row.ID]
		if row.Conflict || !ok || string(m.TmuxServer) != row.Label {
			continue
		}
		if byServer[row.Label] == nil {
			byServer[row.Label] = make(map[string]state.Manifest)
		}
		byServer[row.Label][row.ID] = m
	}
	j.hasWork.Store(len(byServer) > 0)
	now := j.now()
	var errs []error
	seen := make(map[string]bool)
	var due []deadPane
	for label, live := range byServer {
		var sample state.Manifest
		for _, m := range live {
			sample = m
			break
		}
		handle, err := j.router.Route(sample)
		if err != nil {
			errs = append(errs, err)
			continue
		}
		panes, err := handle.Client().ListAgentPanes(scanCtx)
		if err != nil {
			errs = append(errs, fmt.Errorf("read panes on %s: %w", label, err)) // nothing changes for its sessions
			continue
		}
		count := make(map[string]int, len(panes))
		for _, p := range panes {
			count[p.Session]++
		}
		for _, p := range panes {
			m, ok := live[p.Session]
			if !ok || count[p.Session] != 1 || !p.Dead {
				continue
			}
			key := p.Session + " " + p.ID
			seen[key] = true
			since := p.DeadAt
			if since.IsZero() {
				first, ok := j.firstSeen[key]
				if !ok {
					first = now
					j.firstSeen[key] = first
				}
				since = first
			}
			if now.Sub(since) >= j.grace {
				due = append(due, deadPane{manifest: m, pane: p.PaneStatus, since: since, client: handle.Client()})
			}
		}
	}
	for key := range j.firstSeen {
		if !seen[key] {
			delete(j.firstSeen, key)
		}
	}
	cancelScan()
	for _, d := range due {
		if err := ctx.Err(); err != nil {
			return err
		}
		if err := j.reconcile(ctx, d); err != nil {
			errs = append(errs, err)
		}
	}
	return errors.Join(errs...)
}

type deadPane struct {
	manifest state.Manifest
	pane     tmux.PaneStatus
	since    time.Time // when the pane died, or was first seen dead
	client   *tmux.Client
}

// reconcile marks one session's row stopped, under its lifecycle lock, if it
// still holds. A session that is not free (a lock held past deadPaneLockWait) is
// left for the next pass.
func (j *DeadPaneJob) reconcile(ctx context.Context, d deadPane) error {
	id := d.manifest.SessionID
	lockCtx, cancel := context.WithTimeout(ctx, deadPaneLockWait)
	defer cancel()
	err := j.store.WithLifecycleLockContext(lockCtx, id, func() error {
		m, err := j.store.Read(id)
		if err != nil {
			if errors.Is(err, os.ErrNotExist) {
				return nil // deleted meanwhile
			}
			return err
		}
		if state.TUISwitching(m, j.now()) {
			return nil
		}
		if err := j.store.RequireNoHandoffFor(m.HandoffMasterID(), id); err != nil {
			if errors.Is(err, state.ErrHandoffInProgress) {
				return nil
			}
			return err
		}
		ss, err := state.LoadSessionStateAt(j.store.Root(), id)
		if err != nil {
			return err
		}
		hookStopped := false
		if ss != nil && ss.Panes["agent"].State == "stopped" {
			row := ss.Panes["agent"]
			hookStopped = row.DiedAt.IsZero() && (row.LastKind == "SessionEnd" || row.LastKind == "session_shutdown")
			if !hookStopped || d.pane.Exit == "exit 0" {
				return nil // already said, or quit as its hook said
			}
		}
		// The pane may have been respawned since the listing.
		pane, err := d.client.RolePane(lockCtx, id, tmux.RoleAgent)
		if errors.Is(err, tmux.ErrRoleNotFound) || errors.Is(err, tmux.ErrRoleAmbiguous) {
			return nil
		}
		if err != nil {
			return fmt.Errorf("read the agent pane of %s: %w", id, err)
		}
		if !pane.Dead || pane.ID != d.pane.ID {
			return nil
		}
		diedAt := d.since
		if pane.Exit == "exit 0" {
			diedAt = time.Time{}
		}
		activity := "the agent process ended without reporting (" + pane.Exit + ")"
		return state.MarkAgentPaneDiedAt(j.store.Root(), id, m.AgentName(), activity, diedAt, j.now())
	})
	if err != nil && lockCtx.Err() != nil && ctx.Err() == nil {
		return nil // the lock stayed busy; try again next pass
	}
	return err
}
