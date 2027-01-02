//go:build linux || darwin

package session

import (
	"context"
	"errors"
	"fmt"
	"sync/atomic"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

const (
	// IdleReturnGrace is how long a TUI worker must have been left alone before the
	// daemon returns it to headless: no tmux client attached to its session, and its
	// state idle or done, for this long without a break.
	IdleReturnGrace = 3 * time.Minute

	// idleReturnPass is how often the job looks at the TUI workers.
	idleReturnPass = 5 * time.Second
	// idleReturnScan bounds a pass's looking (the tmux inventory and the attached
	// clients); a switch has its own bound.
	idleReturnScan = 15 * time.Second
)

// IdleReturnJob returns TUI workers that were left idle to headless. It runs under
// the daemon's jobs.lock, and decides from what it sees each pass: nothing it needs
// to remember is durable, so a daemon restart only starts every worker's grace
// over, which delays a switch and never causes one.
//
// A worker is switched only when all of these hold:
//   - it is a worker recorded as running as a TUI (mode "tui") on a harness with a
//     headless mode: a worker launched before modes existed records none, and
//     stays a TUI until a relaunch records one (returnCandidate);
//   - no tmux client is attached to its session (the app or a terminal);
//   - its state is idle or done, with no sub-agent, background task or scheduled
//     wakeup left, which a relaunch would end (workAfterTurn);
//   - both have held, without a break, for IdleReturnGrace;
//   - the switch itself, under the session's locks, finds the TUI at rest: no
//     dialog, an empty input line (SwitchToHeadless, tuiscreen.Refusal).
type IdleReturnJob struct {
	service *Service
	router  *tmuxroute.Router
	now     func() time.Time
	grace   time.Duration

	hasWork atomic.Bool
	// quietSince is when each worker was first seen quiet in an unbroken run.
	quietSince map[string]time.Time
	// logged remembers the last failure printed for a worker, so a persistent one
	// is not repeated every try.
	logged map[string]string
}

// NewIdleReturnJob returns the job. efforts validates an effort the TUI's
// conversation was last using before a relaunch passes it on (see
// Service.ReasoningEfforts); nil skips the check.
func NewIdleReturnJob(store *state.Store, client *tmux.Client, router *tmuxroute.Router, efforts func(context.Context, string, string, string) []string) *IdleReturnJob {
	service := NewService(store, client)
	service.Router = router
	service.ReasoningEfforts = efforts
	return &IdleReturnJob{
		service: service, router: router, now: time.Now, grace: IdleReturnGrace,
		quietSince: make(map[string]time.Time), logged: make(map[string]string),
	}
}

func (*IdleReturnJob) Name() string { return "tui-idle-return" }

func (j *IdleReturnJob) HasWork() bool { return j.hasWork.Load() }

func (j *IdleReturnJob) Run(ctx context.Context) error {
	ticker := time.NewTicker(idleReturnPass)
	defer ticker.Stop()
	for {
		err := j.step(ctx)
		if err != nil {
			j.hasWork.Store(true)
			return err // the daemon logs and retries with its job backoff
		}
		select {
		case <-ctx.Done():
			return nil
		case <-ticker.C:
		}
	}
}

// idleCandidate is a TUI worker the job watches.
type idleCandidate struct {
	manifest state.Manifest
	client   *tmux.Client
	label    string
}

func (j *IdleReturnJob) step(ctx context.Context) error {
	store := j.service.Store
	manifests, err := store.DiscoverSessions()
	if err != nil {
		return err
	}
	var watched []state.Manifest
	for _, m := range manifests {
		if returnCandidate(m) {
			watched = append(watched, m)
		}
	}
	if len(watched) == 0 {
		j.hasWork.Store(false)
		j.forgetAll()
		return nil
	}
	j.hasWork.Store(true)
	if j.router == nil {
		return errors.New("tmux router is required to return TUI workers to headless")
	}
	scanCtx, cancelScan := context.WithTimeout(ctx, idleReturnScan)
	defer cancelScan()
	inv := j.router.Inventory(scanCtx)
	liveOn := make(map[string]string, len(inv.Rows))
	for _, row := range inv.Rows {
		if !row.Conflict && state.IsValidSessionID(row.ID) {
			liveOn[row.ID] = row.Label
		}
	}
	var live []idleCandidate
	attached := make(map[string]map[string]int) // by server label
	var errs []error
	for _, m := range watched {
		label, ok := liveOn[m.SessionID]
		if !ok || string(m.TmuxServer) != label {
			delete(j.quietSince, m.SessionID)
			continue
		}
		handle, err := j.router.Route(m)
		if err != nil {
			continue
		}
		if _, seen := attached[label]; !seen {
			counts, err := handle.Client().AttachedClients(scanCtx)
			if err != nil {
				errs = append(errs, fmt.Errorf("list clients on %s: %w", label, err))
				attached[label] = nil
				continue
			}
			attached[label] = counts
		}
		if attached[label] == nil {
			continue // an unreadable server counts as someone being attached
		}
		live = append(live, idleCandidate{manifest: m, client: handle.Client(), label: label})
	}
	now := j.now()
	liveIDs := make(map[string]bool, len(live))
	var due []idleCandidate
	for _, c := range live {
		id := c.manifest.SessionID
		liveIDs[id] = true
		if attached[c.label][id] > 0 {
			delete(j.quietSince, id)
			continue
		}
		activity, err := j.service.settledActivity(c.manifest)
		if err != nil || (activity != "idle" && activity != "done") {
			delete(j.quietSince, id)
			continue
		}
		if busy, err := j.service.workAfterTurn(id); err != nil || busy != "" {
			delete(j.quietSince, id)
			continue
		}
		since, seen := j.quietSince[id]
		if !seen {
			since = now
			j.quietSince[id] = since
		}
		if now.Sub(since) >= j.grace {
			due = append(due, c)
		}
	}
	j.forgetOthers(liveIDs)
	cancelScan()
	// One switch a pass: each takes the session's locks and may wait on its inbox.
	for _, c := range due {
		if err := ctx.Err(); err != nil {
			return err
		}
		if err := j.returnOne(ctx, c); err != nil {
			errs = append(errs, err)
		}
		break
	}
	return errors.Join(errs...)
}

// returnOne switches one worker back. Whatever the outcome, the worker's quiet run
// ends: one that was refused or failed is watched for a full grace period again
// before the next try. A refusal is the worker's own state and is not an error.
func (j *IdleReturnJob) returnOne(ctx context.Context, c idleCandidate) error {
	id := c.manifest.SessionID
	recheck := func(ctx context.Context, routed *Service, m state.Manifest) error {
		counts, err := routed.Client.AttachedClients(ctx)
		if err != nil {
			return err
		}
		if counts[id] > 0 {
			return refuse("a tmux client is attached to %s", id)
		}
		busy, err := routed.workAfterTurn(id)
		if err != nil {
			return err
		}
		if busy != "" {
			return refuse("%s has %s", id, busy)
		}
		return nil
	}
	// The lock waits are bounded as well: a lifecycle operation that holds the
	// worker for long must not hold the job's pass.
	ctx, cancel := context.WithTimeout(ctx, 2*jumpTimeout)
	defer cancel()
	_, err := j.service.returnToHeadless(ctx, id, workerfeed.ReasonIdle, recheck)
	delete(j.quietSince, id)
	if err == nil {
		delete(j.logged, id)
		return nil
	}
	if errors.Is(err, ErrReturnRefused) {
		return nil // the worker is not at rest after all
	}
	if text := err.Error(); j.logged[id] != text {
		j.logged[id] = text
		return fmt.Errorf("return %s to headless: %w", id, err)
	}
	return nil
}

func (j *IdleReturnJob) forgetAll() {
	clear(j.quietSince)
	clear(j.logged)
}

// forgetOthers drops what the job holds about workers it no longer sees live.
func (j *IdleReturnJob) forgetOthers(live map[string]bool) {
	for id := range j.quietSince {
		if !live[id] {
			delete(j.quietSince, id)
		}
	}
	for id := range j.logged {
		if !live[id] {
			delete(j.logged, id)
		}
	}
}

// returnCandidate reports whether m is a TUI worker the job may return to headless.
// Only a recorded mode counts: a worker launched before modes existed records none,
// so it is a TUI nobody chose to make headless, and the job leaves it alone until a
// Continue or restart records its mode (buildSavedLaunch). A manual
// `questmaster worker headless` still works on one, since the user asked for it.
func returnCandidate(m state.Manifest) bool {
	return m.RecordedAgentMode() == state.ModeTUI && m.AgentSessionType() == "worker" &&
		agent.IsBuiltin(m.AgentName()) && agent.SpecOf(m.AgentName()).Runtime.Headless && !agent.SpecOf(m.AgentName()).HeadlessOnly
}
