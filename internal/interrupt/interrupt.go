//go:build linux || darwin

// Package interrupt pauses sessions: it stops the turn an agent is running, as
// Esc does in its terminal. There is no paused state. The session goes idle and
// carries on with the next message.
package interrupt

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"net"
	"sync"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/pendingprompt"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

// The bounds of an interrupt. One session, its locks included, takes at most
// sessionBudget, and a whole group at most groupBudget, which leaves the daemon's
// 30 s mutation timeout room to spare.
var (
	sessionBudget = 10 * time.Second
	groupBudget   = 22 * time.Second
	// rowWait is how long a harness's hook gets to end the row of a stopped turn
	// before Questmaster writes it.
	rowWait = time.Second
)

const (
	// workerParallel bounds the workers of a group interrupted at once.
	workerParallel = 4
	rowPoll        = 50 * time.Millisecond
)

// ErrNoAgent refuses a plain shell session, which has no turn to stop.
var ErrNoAgent = errors.New("a shell session has no agent turn to pause")

// Result is what an interrupt came to for one session: Outcome is one of the
// launcher.Outcome constants. Reason is one plain sentence for the user, always
// set when nothing is certain (requested, refused) and on an interrupted result
// only when there is something to know. RestoredText is the user's unanswered
// message that was taken out of the harness's input box for the caller to keep.
type Result struct {
	SessionID    string `json:"session_id"`
	Outcome      string `json:"outcome"`
	Reason       string `json:"reason,omitempty"`
	RestoredText string `json:"restored_text,omitempty"`
}

// Service interrupts sessions.
type Service struct {
	store  *state.Store
	router *tmuxroute.Router
	dial   func(context.Context, string, string) (net.Conn, error)
}

// New returns a Service over the store and the recorded tmux servers.
func New(store *state.Store, router *tmuxroute.Router) *Service {
	return &Service{store: store, router: router}
}

// Interrupt stops the running turn of session id and, with includeWorkers on a
// master, of each of its workers: the master first, then the workers a few at a
// time. The result for id comes first. A worker that cannot be paused is reported
// as refused and fails no other. An unknown session is an fs.ErrNotExist.
func (s *Service) Interrupt(ctx context.Context, id string, includeWorkers bool) ([]Result, error) {
	if !state.IsValidSessionID(id) {
		return nil, fmt.Errorf("invalid session id: %q", id)
	}
	m, err := s.store.Read(id)
	if err != nil {
		return nil, err
	}
	if len(m.Agents) == 0 {
		return nil, ErrNoAgent
	}
	ctx, cancel := context.WithTimeout(ctx, groupBudget)
	defer cancel()
	results := []Result{s.session(ctx, id)}
	if !includeWorkers || m.AgentSessionType() != "master" {
		return results, nil
	}
	var workers []string
	for _, worker := range m.Workers {
		// A deleted worker may linger in the list; there is nothing to report on.
		if _, err := s.store.Read(worker); !errors.Is(err, fs.ErrNotExist) {
			workers = append(workers, worker)
		}
	}
	done := make([]Result, len(workers))
	slots := make(chan struct{}, workerParallel)
	var wg sync.WaitGroup
	for i, worker := range workers {
		wg.Add(1)
		go func() {
			defer wg.Done()
			select {
			case slots <- struct{}{}:
				defer func() { <-slots }()
			case <-ctx.Done():
			}
			if ctx.Err() != nil {
				done[i] = refused(worker, "There was no time left to reach it; pause it again.")
				return
			}
			done[i] = s.session(ctx, worker)
		}()
	}
	wg.Wait()
	return append(results, done...), nil
}

func refused(id, reason string) Result {
	return Result{SessionID: id, Outcome: launcher.OutcomeRefused, Reason: reason}
}

// session interrupts one session under its delivery lock, so that no message
// Questmaster sends meanwhile is stopped with the turn: it is delivered after.
func (s *Service) session(ctx context.Context, id string) Result {
	ctx, cancel := context.WithTimeout(ctx, sessionBudget)
	defer cancel()
	m, err := s.store.Read(id)
	if err != nil {
		return refused(id, "Its session record could not be read.")
	}
	if len(m.Agents) == 0 {
		return refused(id, ErrNoAgent.Error()+".")
	}
	var result Result
	err = s.store.WithHandoffLock(ctx, m.HandoffMasterID(), false, func() error {
		return s.store.WithDeliveryLock(ctx, id, func() error {
			current, err := s.store.Read(id)
			if err != nil {
				return err
			}
			result = s.locked(ctx, current)
			// Only a turn the pause stopped, or may have: a worker that was already
			// idle may have gone silent, which its master should still hear.
			if result.Outcome == launcher.OutcomeInterrupted || result.Outcome == launcher.OutcomeRequested {
				s.acknowledge(ctx, current)
			}
			return nil
		})
	})
	if err != nil {
		return refused(id, "Another operation on it did not finish in time; pause it again.")
	}
	return result
}

// locked interrupts the session of m, whose delivery lock the caller holds.
func (s *Service) locked(ctx context.Context, m state.Manifest) Result {
	id := m.SessionID
	result := func(outcome, reason string) Result {
		return Result{SessionID: id, Outcome: outcome, Reason: reason}
	}
	handle, err := s.router.Route(m)
	if err != nil {
		return refused(id, "Its tmux server is not one Questmaster operates.")
	}
	client := handle.Client()
	alive, err := client.HasSession(ctx, id)
	if err != nil {
		return refused(id, "tmux did not answer.")
	}
	if !alive {
		return result(launcher.OutcomeIdle, "")
	}
	pane, err := client.RolePane(ctx, id, tmux.RoleAgent)
	if err != nil {
		return refused(id, "Its agent pane could not be found.")
	}
	if pane.Dead {
		return result(launcher.OutcomeIdle, "")
	}
	if reason := s.waiting(m); reason != "" {
		return refused(id, reason)
	}
	sentAt := time.Now().UTC()
	var outcome, reason, restored string
	switch {
	case m.AgentMode() == state.ModeHeadless:
		outcome, reason = s.headless(ctx, m)
	case m.AgentName() == "claude":
		outcome, reason, restored = s.claudeTUI(ctx, handle, m, pane.ID)
	case m.AgentName() == "codex":
		outcome, reason = s.codexTUI(ctx, m)
	case m.AgentName() == "pi":
		outcome, reason = s.piTUI(ctx, m)
	default:
		outcome, reason = launcher.OutcomeRefused, "Questmaster cannot pause this agent."
	}
	if outcome == launcher.OutcomeInterrupted {
		s.settleRow(ctx, id, sentAt)
	}
	r := result(outcome, reason)
	r.RestoredText = restored
	return r
}

// row is the agent's hook state, zero when there is none to read.
func (s *Service) row(id string) state.PaneState {
	ss, err := state.LoadSessionStateAt(s.store.Root(), id)
	if err != nil || ss == nil {
		return state.PaneState{}
	}
	return ss.Panes["agent"]
}

func (s *Service) working(id string) bool { return s.row(id).State == "working" }

// waiting says why the session cannot be paused while it waits on the user, or
// "". An interrupt would answer or dismiss what it waits on. A row blocked by a
// failed turn waits on no prompt.
func (s *Service) waiting(m state.Manifest) string {
	const asked = "It is waiting on an answer to a question or prompt."
	if dir, err := m.RecordedRuntimeDir(); err == nil && launcher.QuestionHeld(dir) {
		return asked
	}
	if _, open := pendingprompt.Current(s.store.Root(), m.SessionID); open {
		return asked
	}
	pane := s.row(m.SessionID)
	if !pane.HasBlockedEpisode() {
		return ""
	}
	switch pane.LastKind {
	case "StopFailure", "LauncherFailure", "agent_settled":
		return ""
	case state.LastKindTUIDialogWait:
		return "Its terminal is waiting on a dialog."
	}
	return asked
}

// headless asks the session's launcher to stop the turn.
func (s *Service) headless(ctx context.Context, m state.Manifest) (string, string) {
	dir, err := m.RecordedRuntimeDir()
	if err != nil {
		return launcher.OutcomeRefused, "Its launcher could not be found."
	}
	resp, err := launcher.Send(ctx, dir, launcher.OpInterrupt)
	switch {
	case errors.Is(err, launcher.ErrNoLauncher):
		return launcher.OutcomeRefused, "Its launcher is not listening."
	case err != nil && resp.Error != "":
		// A launcher from before this request knows no such command.
		return launcher.OutcomeRefused, "It was started by an older Questmaster: restart it, or jump to its terminal."
	case err != nil || resp.Outcome == "":
		return launcher.OutcomeRequested, "The interrupt was sent, but no answer came back."
	}
	return resp.Outcome, resp.Reason
}

// settleRow leaves the row of a stopped turn idle and "Interrupted". The
// harness's own hook does that; an install without it leaves the row working.
func (s *Service) settleRow(ctx context.Context, id string, sentAt time.Time) {
	deadline := time.Now().Add(rowWait)
	for ctx.Err() == nil && time.Now().Before(deadline) {
		if pane := s.row(id); pane.State != "working" && pane.State != "starting" {
			return
		}
		time.Sleep(rowPoll)
	}
	// The turn is stopped either way; a row that could not be written is left to
	// the next hook.
	_, _ = state.MarkInterruptedAt(s.store.Root(), id, sentAt, time.Now())
}

// acknowledge marks a paused worker's current instructions as told to its master,
// so the silent-worker alert does not wake the master to undo the user's pause.
// New instructions re-arm it. It runs under the delivery lock, so instructions
// delivered after the pause are not acknowledged with it.
func (s *Service) acknowledge(ctx context.Context, m state.Manifest) {
	if m.AgentSessionType() != "worker" {
		return
	}
	instructed, reported := s.row(m.SessionID).Instructed()
	if reported || instructed.IsZero() {
		return
	}
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 2*time.Second)
	defer cancel()
	// A lost acknowledgement costs one alert.
	_ = state.MarkSilentAlerted(ctx, s.store.Root(), m.SessionID, instructed)
}
