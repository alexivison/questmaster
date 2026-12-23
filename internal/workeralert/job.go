//go:build linux || darwin

// Package workeralert notifies masters about workers waiting for attention:
// blocked, gone quiet while working, finished without reporting, or died.
package workeralert

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

const (
	inactivityThreshold = 30 * time.Minute
	// sendTimeout bounds one alert, its reads of the master included.
	sendTimeout = tmux.DefaultSendTimeout
	// silentGrace is how long a finished worker may stay quiet before its master
	// is told it did not report. One that watches a PR or has a scheduled wakeup
	// is probably waiting on purpose, and gets inactivityThreshold instead.
	silentGrace = time.Minute
)

var errAlertObsolete = errors.New("worker alert no longer pending")

type alertKind int

const (
	alertBlocked alertKind = iota + 1
	alertInactive
	alertSilent
	alertStopped
)

// alertEpisode is one thing to tell a master. since identifies it: when the block
// or the silence began, when the process died, or, for a silent worker, the
// instructions it has not answered.
type alertEpisode struct {
	since time.Time
	kind  alertKind
}

func (e alertEpisode) matches(other alertEpisode) bool {
	return e.kind == other.kind && e.since.Equal(other.since)
}

// Job runs under the daemon's jobs.lock; the hook state is its durable queue.
type Job struct {
	store     *state.Store
	router    *tmuxroute.Router
	send      func(context.Context, string, string, func() error) (message.Delivery, error)
	now       func() time.Time
	hasWork   atomic.Bool
	nextRow   int
	delivered map[string]alertEpisode // sent episodes awaiting their durable acknowledgement
}

func NewJob(store *state.Store, router *tmuxroute.Router) *Job {
	j := &Job{store: store, router: router, now: time.Now, delivered: make(map[string]alertEpisode)}
	j.send = message.NewServiceWithRouter(store, router).NotifyWithCheck
	return j
}

func (*Job) Name() string { return "worker-attention" }

func (j *Job) HasWork() bool { return j.hasWork.Load() }

func (j *Job) Run(ctx context.Context) error {
	ticker := time.NewTicker(5 * time.Second)
	defer ticker.Stop()
	for {
		pass, cancel := context.WithTimeout(ctx, 15*time.Second)
		err := j.step(pass)
		cancel()
		if err != nil {
			j.hasWork.Store(true)
			return err // the daemon logs and retries with its existing job backoff
		}
		select {
		case <-ctx.Done():
			return nil
		case <-ticker.C:
		}
	}
}

func (j *Job) step(ctx context.Context) error {
	// An empty worker set needs neither tmux nor a background-work lease. In
	// particular, a missing tmux binary must not keep an unused daemon alive.
	manifests, err := j.store.DiscoverSessions()
	if err != nil {
		return err
	}
	byID := make(map[string]state.Manifest, len(manifests))
	for _, m := range manifests {
		if agent.IsBuiltin(m.AgentName()) {
			byID[m.SessionID] = m
		}
	}
	registered := false
	for _, master := range byID {
		if master.AgentSessionType() != "master" {
			continue
		}
		for _, id := range master.Workers {
			worker := byID[id]
			if worker.AgentSessionType() == "worker" && worker.ExtraString("parent_session") == master.SessionID {
				registered = true
				break
			}
		}
		if registered {
			break
		}
	}
	if !registered {
		j.hasWork.Store(false)
		clear(j.delivered)
		return nil
	}
	j.hasWork.Store(true)
	if j.router == nil {
		return fmt.Errorf("tmux router is required for worker alerts")
	}
	inv := j.router.Inventory(ctx)
	live := make(map[string]state.Manifest, len(inv.Rows))
	owners := make(map[string]bool)
	var errs []error
	for _, server := range inv.Servers {
		if server.Outcome == tmuxroute.Unavailable {
			errs = append(errs, fmt.Errorf("tmux server %s unavailable: %s", server.Label, server.Error))
		}
	}
	for _, row := range inv.Rows {
		if err := ctx.Err(); err != nil {
			return err
		}
		if row.Conflict || !state.IsValidSessionID(row.ID) {
			continue
		}
		m, err := j.store.Read(row.ID)
		if err != nil {
			continue // plain tmux sessions have no manifest
		}
		if string(m.TmuxServer) != row.Label || !agent.IsBuiltin(m.AgentName()) {
			continue
		}
		live[row.ID] = m
	}
	for _, m := range live {
		if m.AgentSessionType() == "master" {
			for _, worker := range m.Workers {
				if _, ok := live[worker]; ok {
					owners[m.SessionID+"\x00"+worker] = true
				}
			}
		}
	}
	for id := range j.delivered {
		worker, ok := live[id]
		if !ok || !owners[worker.ExtraString("parent_session")+"\x00"+id] {
			delete(j.delivered, id)
		}
	}
	// Read hook state for live, registered workers on supported harnesses.
	start := 0
	if len(inv.Rows) > 0 {
		start = j.nextRow % len(inv.Rows)
	}
	now := j.now()
	heldMasters := make(map[string]bool)
	watching := j.prWatchers()
	for i := range inv.Rows {
		if err := ctx.Err(); err != nil {
			return err
		}
		index := (start + i) % len(inv.Rows)
		row := inv.Rows[index]
		// Advance before an operation can consume the rest of this pass's budget.
		j.nextRow = (index + 1) % len(inv.Rows)
		worker, ok := live[row.ID]
		parent := worker.ExtraString("parent_session")
		if !ok || worker.AgentSessionType() != "worker" || !owners[parent+"\x00"+row.ID] {
			continue
		}
		ss, err := state.LoadSessionStateAt(j.store.Root(), worker.SessionID)
		if err != nil {
			errs = append(errs, err)
			continue
		}
		if ss == nil {
			continue
		}
		pane := ss.Panes["agent"]
		episode, err := j.pendingAlert(worker.SessionID, pane, now, watching)
		if err != nil {
			errs = append(errs, err)
			continue
		}
		if episode.since.IsZero() {
			delete(j.delivered, worker.SessionID)
			continue
		}
		if episode.kind == alertBlocked && pane.State != "blocked" {
			continue
		}
		if episode.kind == alertBlocked && headlessQuestion(worker) {
			// The launcher has already reported this question to the master, who
			// answers it with a plain send; the tracker still shows the block.
			continue
		}
		delivered := j.delivered[worker.SessionID]
		if !delivered.matches(episode) {
			if heldMasters[parent] {
				continue
			}
			call, cancel := context.WithTimeout(ctx, sendTimeout)
			delivery, err := j.send(call, parent, alertText(worker, pane, episode), func() error {
				return j.checkPendingAlert(worker.SessionID, episode, now)
			})
			cancel()
			if errors.Is(err, errAlertObsolete) {
				delete(j.delivered, worker.SessionID)
				continue
			}
			// The alert's text is in the master's input box, so the alert is done:
			// another pass would type a second copy.
			typed := errors.Is(err, tmux.ErrTypedNotSent)
			if typed {
				fmt.Fprintf(os.Stderr, "daemon job worker-attention: alert about %s to %s: %v\n", worker.SessionID, parent, err)
			} else if err != nil {
				errs = append(errs, fmt.Errorf("notify %s about %s: %w", parent, worker.SessionID, err))
				continue
			}
			if delivery == "" {
				heldMasters[parent] = true
			}
			if !typed && delivery != message.DeliveryAccepted && delivery != message.DeliverySubmitted {
				continue
			}
			j.delivered[worker.SessionID] = episode
		}
		if ackErr := j.acknowledge(ctx, worker.SessionID, episode); ackErr != nil {
			errs = append(errs, ackErr)
		} else {
			delete(j.delivered, worker.SessionID)
		}
	}
	// Keep monitoring while any managed worker is live.
	hasWorkers := false
	for id, worker := range live {
		if worker.AgentSessionType() == "worker" && owners[worker.ExtraString("parent_session")+"\x00"+id] {
			hasWorkers = true
			break
		}
	}
	j.hasWork.Store(hasWorkers || len(errs) > 0)
	return errors.Join(errs...)
}

// headlessQuestion reports whether a headless worker's block is a question its
// launcher holds and has already reported to the master. The launcher says so
// itself, with a marker in the runtime directory (launcher.HeldName); it does not
// depend on which tool or dialog raised the block. Any other block of a headless
// worker, such as a question whose report failed, a harness tool that asks some
// other way, or an error, is alerted like a TUI worker's.
func headlessQuestion(worker state.Manifest) bool {
	if worker.AgentMode() != state.ModeHeadless {
		return false
	}
	dir, err := worker.RuntimeDirOrLegacy()
	return err == nil && launcher.QuestionHeld(dir)
}

func (j *Job) acknowledge(ctx context.Context, workerID string, episode alertEpisode) error {
	root := j.store.Root()
	switch episode.kind {
	case alertBlocked:
		return state.MarkBlockedAlertedAt(ctx, root, workerID, episode.since)
	case alertSilent:
		return state.MarkSilentAlerted(ctx, root, workerID, episode.since)
	case alertStopped:
		return state.MarkDeathAlertedAt(ctx, root, workerID, episode.since)
	default:
		return state.MarkInactivityAlertedAt(ctx, root, workerID, episode.since)
	}
}

// prWatchers returns the sessions with a live PR watch. The registry is read on the
// first call of a pass only, so a pass with no finished worker does not read it.
func (j *Job) prWatchers() func() (map[string]bool, error) {
	return sync.OnceValues(func() (map[string]bool, error) {
		prs, err := state.LoadPullRequests(j.store.Root())
		if err != nil {
			return nil, fmt.Errorf("read PR watches: %w", err)
		}
		watchers := make(map[string]bool)
		for _, pr := range prs {
			for _, watcher := range pr.Watchers {
				watchers[watcher.SessionID] = true
			}
		}
		return watchers, nil
	})
}

func (j *Job) checkPendingAlert(workerID string, episode alertEpisode, now time.Time) error {
	ss, err := state.LoadSessionStateAt(j.store.Root(), workerID)
	if err != nil {
		return err
	}
	if ss != nil {
		pane := ss.Panes["agent"]
		current, err := j.pendingAlert(workerID, pane, now, j.prWatchers())
		if err != nil {
			return err
		}
		if episode.matches(current) && (episode.kind != alertBlocked || pane.State == "blocked") {
			return nil
		}
	}
	return errAlertObsolete
}

func (j *Job) pendingAlert(workerID string, pane state.PaneState, now time.Time, watching func() (map[string]bool, error)) (alertEpisode, error) {
	if pane.HasBlockedEpisode() && !pane.BlockedAlerted {
		return alertEpisode{since: pane.BlockedSince, kind: alertBlocked}, nil
	}
	if last := pane.WorkActivityAt(); !pane.InactivityAlerted && !last.IsZero() && now.Sub(last) >= inactivityThreshold {
		return alertEpisode{since: last, kind: alertInactive}, nil
	}
	if pane.State == "stopped" && !pane.DiedAt.IsZero() && !pane.DeathAlertedFor.Equal(pane.DiedAt) {
		return alertEpisode{since: pane.DiedAt, kind: alertStopped}, nil
	}
	instructed, quiet := pane.SilentSince(now)
	if quiet.IsZero() || pane.SilentAlertedFor.Equal(instructed) || now.Sub(quiet) < silentGrace {
		return alertEpisode{}, nil
	}
	if now.Sub(quiet) < inactivityThreshold {
		if len(pane.SessionCrons) > 0 {
			return alertEpisode{}, nil
		}
		watchers, err := watching()
		if err != nil || watchers[workerID] {
			return alertEpisode{}, err
		}
	}
	return alertEpisode{since: instructed, kind: alertSilent}, nil
}

func alertText(worker state.Manifest, pane state.PaneState, episode alertEpisode) string {
	switch episode.kind {
	case alertInactive:
		return fmt.Sprintf("[WORKER INACTIVE:%s] Worker %q is still marked working after at least %d minutes without reported activity.\nInspect with questmaster session read %s.", worker.SessionID, worker.Title, inactivityThreshold/time.Minute, worker.SessionID)
	case alertSilent:
		return silentText(worker, pane)
	case alertStopped:
		return stoppedText(worker, pane)
	}
	if worker.AgentMode() == state.ModeHeadless {
		// No dialog to inspect and no pane to resolve: the worker's feed has it.
		return fmt.Sprintf("[WORKER BLOCKED:%s] Worker %q needs attention.\n%s\nInspect with questmaster session read %s. This is an automatic status alert.", worker.SessionID, worker.Title, pane.Activity, worker.SessionID)
	}
	text := fmt.Sprintf("[WORKER BLOCKED:%s] Worker %q needs attention.\n%s\nInspect with questmaster session read %s. This is an automatic status alert; inspect the current dialog before answering it.", worker.SessionID, worker.Title, pane.Activity, worker.SessionID)
	if handle := worker.TmuxServer; handle != "" {
		text += fmt.Sprintf("\nIts tmux server is %q, session target %q; resolve the agent pane before interacting with it.", handle, tmux.SessionTarget(worker.SessionID))
	}
	return text
}

func silentText(worker state.Manifest, pane state.PaneState) string {
	ended := "finished its turn"
	if pane.TurnInterrupted {
		ended = "was interrupted"
	}
	text := fmt.Sprintf("[WORKER SILENT:%s] Worker %q %s and has not reported since your latest instructions.", worker.SessionID, worker.Title, ended)
	// An older message answers older instructions.
	if at, _ := pane.Instructed(); pane.LastMessageAt.After(at) {
		if last := oneLine(pane.LastMessage); last != "" {
			text += "\nLast message: " + last
		}
	}
	return text + fmt.Sprintf("\nInspect with questmaster session read %s. This is an automatic status alert.", worker.SessionID)
}

func stoppedText(worker state.Manifest, pane state.PaneState) string {
	report := "It had not reported since your latest instructions."
	if _, reported := pane.Instructed(); reported {
		report = "It had reported since your latest instructions."
	}
	return fmt.Sprintf("[WORKER STOPPED:%s] Worker %q died: %s\n%s\nInspect with questmaster session read %s. This is an automatic status alert.", worker.SessionID, worker.Title, oneLine(pane.Activity), report, worker.SessionID)
}

// previewRunes bounds the worker's own words in an alert.
const previewRunes = 200

// oneLine is text as one line of at most previewRunes runes, without the control
// characters that would act on a terminal it is typed into.
func oneLine(text string) string {
	line := strings.Join(strings.FieldsFunc(text, func(r rune) bool {
		return unicode.IsSpace(r) || unicode.IsControl(r)
	}), " ")
	if runes := []rune(line); len(runes) > previewRunes {
		return string(runes[:previewRunes]) + "…"
	}
	return line
}
