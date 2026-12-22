//go:build linux || darwin

package session

import (
	"context"
	"errors"
	"fmt"
	"os"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/sessionactivity"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tuiscreen"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// ErrReturnRefused marks a worker that is not switched to headless because of its
// own state (it is working, blocked, showing a dialog, a master, already headless).
// A caller that retries later, as the daemon does, tells it from a failure.
var ErrReturnRefused = errors.New("not switched to headless")

type refusal string

func (r refusal) Error() string        { return string(r) }
func (r refusal) Is(target error) bool { return target == ErrReturnRefused }

func refuse(format string, args ...any) error { return refusal(fmt.Sprintf(format, args...)) }

// HeadlessResult is the outcome of SwitchToHeadless.
type HeadlessResult struct {
	SessionID string `json:"session_id"`
	// Mode is always state.ModeHeadless.
	Mode string `json:"mode"`
	// Reason is workerfeed.ReasonManual or workerfeed.ReasonIdle.
	Reason string `json:"reason"`
}

// SwitchToHeadless returns a worker that jumped to its TUI to headless mode: the
// reverse of SwitchToTUI, asked for by hand (`questmaster worker headless`, the headless
// mutation). The TUI is stopped and the same conversation resumes under the
// harness's headless launcher in the same pane. A master, a worker that is
// already headless, a stopped worker and a TUI that is working, blocked, still
// starting or showing anything but an empty input box are refused with the
// reason: stopping such a TUI would lose work, typed text or a pending answer.
//
// The switch takes the locks a jump takes, in the same order (the session's
// lifecycle lock, then its delivery lock), so a jump racing it ends in one
// mode, whichever comes second. The delivery lock is held until the launcher has
// opened its inbox, so a message sent meanwhile waits and is then delivered to the
// headless harness, never typed into the empty pane in between.
func (s *Service) SwitchToHeadless(ctx context.Context, sessionID string) (HeadlessResult, error) {
	return s.returnToHeadless(ctx, sessionID, workerfeed.ReasonManual, nil)
}

// returnToHeadless is SwitchToHeadless with the reason it records and an optional
// check the daemon's idle switch adds: it runs once the locks are held, against the
// routed service and the manifest, before the TUI is touched.
func (s *Service) returnToHeadless(ctx context.Context, sessionID, reason string, recheck func(context.Context, *Service, state.Manifest) error) (HeadlessResult, error) {
	if err := validateSessionID(sessionID); err != nil {
		return HeadlessResult{}, err
	}
	timeout := s.lifecycleTimeout
	if timeout == 0 {
		timeout = jumpTimeout
	}
	var result HeadlessResult
	err := s.Store.WithLifecycleLockContext(ctx, sessionID, func() error {
		ctx, cancel := context.WithTimeout(ctx, timeout)
		defer cancel()
		return s.Store.WithDeliveryLock(ctx, sessionID, func() error {
			var err error
			result, err = s.returnToHeadlessLocked(ctx, sessionID, reason, recheck)
			return err
		})
	})
	return result, err
}

// returnToHeadlessLocked runs under the session's lifecycle and delivery locks.
func (s *Service) returnToHeadlessLocked(ctx context.Context, sessionID, reason string, recheck func(context.Context, *Service, state.Manifest) error) (HeadlessResult, error) {
	m, err := s.Store.Read(sessionID)
	if err != nil {
		return HeadlessResult{}, err
	}
	if err := s.headlessPrecheck(m); err != nil {
		return HeadlessResult{}, err
	}
	routed, pane, running, err := s.agentRunning(ctx, m)
	if err != nil {
		return HeadlessResult{}, err
	}
	if !running {
		return HeadlessResult{}, refuse("worker %s is stopped, so there is no TUI to return from; Continue resumes it as a TUI, which a later switch can return to headless", sessionID)
	}
	if recheck != nil {
		if err := recheck(ctx, routed, m); err != nil {
			return HeadlessResult{}, err
		}
	}
	if err := routed.requireQuietTUI(ctx, m, pane); err != nil {
		return HeadlessResult{}, err
	}
	// The conversation id is what the headless launcher resumes. Recovering it
	// reads the hook state, so a conversation the TUI replaced (a /clear, a /resume)
	// is the one resumed.
	if _, err := routed.recoverResumeID(sessionID, m); err != nil {
		return HeadlessResult{}, err
	}
	if m, err = s.Store.Read(sessionID); err != nil {
		return HeadlessResult{}, err
	}
	if headlessResumeID(m) == "" {
		return HeadlessResult{}, refuse("worker %s has no saved conversation ID, so a headless launcher cannot resume it", sessionID)
	}
	next := routed.withConversationRuntime(ctx, m)
	if err := routed.relaunchHeadless(ctx, next, pane); err != nil {
		return HeadlessResult{}, err
	}
	now := time.Now().UTC()
	if err := state.SeedAgentStartingAt(s.Store.Root(), sessionID, m.AgentName(), now); err != nil {
		fmt.Fprintf(os.Stderr, "questmaster: %s: could not seed the starting state: %v\n", sessionID, err)
	}
	if err := workerfeed.RecordModeEntryAt(s.Store.Root(), sessionID, state.ModeHeadless, reason, now); err != nil {
		fmt.Fprintf(os.Stderr, "questmaster: %s: could not record the mode switch: %v\n", sessionID, err)
	}
	if current, err := s.Store.Read(sessionID); err == nil {
		routed.waitForInbox(ctx, current, pane.ID)
	}
	return HeadlessResult{SessionID: sessionID, Mode: state.ModeHeadless, Reason: reason}, nil
}

// headlessPrecheck refuses a session that cannot return to headless for what it
// is: not a worker, already headless, a harness with no headless mode, or mid
// handoff.
func (s *Service) headlessPrecheck(m state.Manifest) error {
	switch m.AgentMode() {
	case "":
		return refuse("session %s has no agent (plain terminal session)", m.SessionID)
	case state.ModeHeadless:
		return refuse("worker %s is already headless", m.SessionID)
	}
	if m.AgentSessionType() != "worker" {
		return refuse("session %s is a master: masters are always TUIs, and only a worker returns to headless", m.SessionID)
	}
	spec := agent.SpecOf(m.AgentName())
	if !spec.Runtime.Headless {
		return refuse("worker %s runs %s, which has no headless mode", m.SessionID, spec.DisplayName)
	}
	if err := s.Store.RequireNoHandoffFor(m.HandoffMasterID(), m.SessionID); err != nil {
		return err
	}
	note, err := s.continueHandoffNote(m)
	if err != nil {
		return err
	}
	if note.Note != "" {
		return refuse("worker %s has a staged handoff note, which its next launch must use", m.SessionID)
	}
	return nil
}

// headlessResumeID is the conversation a headless launch resumes.
func headlessResumeID(m state.Manifest) string {
	for _, spec := range m.Agents {
		if spec.Role == string(agent.RoleAgent) && spec.ResumeID != "" {
			return spec.ResumeID
		}
	}
	return ""
}

// requireQuietTUI refuses a TUI that is not at rest: its state is not idle or done
// (a turn is running, it waits on a dialog or it is still starting), or its pane
// shows a dialog or typed text. s is the service routed to the session's server.
func (s *Service) requireQuietTUI(ctx context.Context, m state.Manifest, pane tmux.PaneStatus) error {
	id := m.SessionID
	activity, err := s.settledActivity(m)
	if err != nil {
		return err
	}
	switch activity {
	case "idle", "done":
	case "working":
		return refuse("worker %s is working; it returns to headless once its turn ends", id)
	case "blocked":
		return refuse("worker %s is blocked, possibly on a dialog in its TUI; answer it first", id)
	case "starting":
		return refuse("worker %s is still starting; try again in a few seconds", id)
	default:
		return refuse("worker %s has activity state %q, not idle or done", id, activity)
	}
	screen, err := s.Client.CaptureScreen(ctx, pane.ID)
	if err != nil {
		return err
	}
	if reason := tuiscreen.Refusal(m.AgentName(), screen); reason != "" {
		return refuse("worker %s's TUI is not at rest: %s", id, reason)
	}
	return nil
}

// settledActivity is the activity state the session's hooks last recorded, with a
// TUI that has reached its prompt and been quiet since folded from starting to idle
// (the tracker does that for rows it shows; nothing else does).
func (s *Service) settledActivity(m state.Manifest) (string, error) {
	activity, err := s.recordedActivity(m)
	if err != nil || activity != "starting" {
		return activity, err
	}
	if _, err := state.MarkSessionObservedAt(s.Store.Root(), m.SessionID, time.Now()); err != nil {
		return "", err
	}
	return s.recordedActivity(m)
}

// workAfterTurn names what the session's agent left running or scheduled past its
// turn, which replacing its process would end, or returns "".
func (s *Service) workAfterTurn(id string) (string, error) {
	ss, err := state.LoadSessionStateAt(s.Store.Root(), id)
	if err != nil || ss == nil {
		return "", err
	}
	pane := ss.Panes["agent"]
	switch {
	case pane.WorkRunning():
		return "sub-agents or background tasks still running", nil
	case len(pane.SessionCrons) > 0:
		return "a scheduled wakeup (a cron or /loop) pending", nil
	}
	return "", nil
}

// recordedActivity is the activity state the session's hooks last recorded.
func (s *Service) recordedActivity(m state.Manifest) (string, error) {
	ss, err := state.LoadSessionStateAt(s.Store.Root(), m.SessionID)
	if err != nil {
		return "", err
	}
	if ss == nil {
		return "unknown", nil
	}
	return sessionactivity.FromState(ss, m.AgentName()).State, nil
}

// withConversationRuntime returns m with the model and effort its TUI conversation
// last ran with in place of the launch request, when they differ from what the
// worker last reported: a /model or /effort typed in the TUI lands only in the
// harness's own record, and the headless launch, which asks for the manifest's
// values, must not undo it. An effort the harness lists as unsupported for the model
// is left out (its listing is the check: a launch with an effort it rejects would
// leave the pane stopped). What the record does not say stays as it was.
func (s *Service) withConversationRuntime(ctx context.Context, m state.Manifest) state.Manifest {
	name := m.AgentName()
	model, effort := agent.SpecOf(name).Runtime.ConversationRuntime(s.Store.Root(), m)
	actualModel, actualEffort := m.ActualAgentRuntime()
	requestedModel, requestedEffort := m.RequestedAgentRuntime()
	if model == "" || model == actualModel {
		model = requestedModel
	}
	if effort == "" || effort == actualEffort {
		effort = requestedEffort
	} else if s.ReasoningEfforts != nil && model != "" && agent.SpecOf(name).Efforts != agent.EffortSourceNone {
		cli := ""
		for _, spec := range m.Agents {
			if spec.Role == string(agent.RoleAgent) {
				cli = spec.CLI
			}
		}
		if err := agent.ValidateReasoningEffort(name, model, effort, s.ReasoningEfforts(ctx, name, model, cli)); err != nil {
			effort = requestedEffort
		}
	}
	m.Agents = append([]state.AgentManifest(nil), m.Agents...)
	for i := range m.Agents {
		if m.Agents[i].Role == string(agent.RoleAgent) {
			m.Agents[i].Model, m.Agents[i].ReasoningEffort = model, effort
		}
	}
	return m
}

// relaunchHeadless stops the TUI in pane and starts the harness's headless
// launcher in its place, resuming the conversation. The caller holds the session's
// lifecycle and delivery locks and has checked the TUI is at rest.
//
// The TUI is stopped by itself first, in an inert respawn that keeps the pane, and
// its process is waited for: a launcher starting beside a TUI that is still exiting
// would share its conversation file. The switching flag keeps the TUI's exit hook
// (SessionEnd, Pi's session_shutdown) from marking the worker stopped; it expires
// by itself (state.TUISwitching), after the new launcher's own start has overtaken
// anything the old process reports.
func (s *Service) relaunchHeadless(ctx context.Context, m state.Manifest, pane tmux.PaneStatus) error {
	id := m.SessionID
	// Every check that can refuse the launch runs while the TUI is still alive: a
	// refusal here leaves it running.
	headless := withAgentMode(m, state.ModeHeadless)
	pane.Exit = ""
	plan, err := s.prepareRespawn(ctx, headless, pane, false)
	if err != nil {
		return refuse("worker %s's headless launcher cannot be started, so its TUI is left running: %v", id, err)
	}
	if err := state.MarkTUISwitching(s.Store, id, time.Now()); err != nil {
		return fmt.Errorf("mark the switch: %w", err)
	}
	clearFlag := func() { _ = s.Store.Update(id, state.ClearTUISwitching) }
	pid, _, err := s.Client.PaneIdentity(ctx, pane.ID)
	if err != nil {
		clearFlag()
		return err
	}
	if err := s.setRemainOnExit(ctx, pane.ID); err != nil {
		clearFlag()
		return err
	}
	if err := s.Client.RespawnPane(ctx, pane.ID, m.Cwd, "exit 0"); err != nil {
		clearFlag()
		return err
	}
	// From here the TUI is stopped. The manifest still says TUI, so Continue
	// resumes it as one, and the row says so rather than idle.
	wait := s.waitTUIExit
	if wait == nil {
		wait = func(ctx context.Context, pid int) error { return waitProcessExit(ctx, pid, tuiStopWait) }
	}
	if err := wait(ctx, pid); err != nil {
		return s.stoppedByFailedReturn(m, fmt.Errorf("stop the TUI of %s: %w", id, err))
	}
	if err := s.commitRespawn(ctx, plan); err != nil {
		return s.stoppedByFailedReturn(m, fmt.Errorf("start the headless launcher of %s: %w; the TUI is stopped and Continue resumes the worker", id, err))
	}
	return nil
}

// stoppedByFailedReturn records, for a worker whose TUI a return to headless
// stopped and could not replace, that it is stopped (state.MarkAgentStoppedAt) and
// why, and returns cause. The TUI's own exit hook was kept from saying so by the
// switching flag, so without this the row stays idle for a dead pane.
func (s *Service) stoppedByFailedReturn(m state.Manifest, cause error) error {
	now := time.Now().UTC()
	if err := state.MarkAgentStoppedAt(s.Store.Root(), m.SessionID, m.AgentName(), cause.Error(), now); err != nil {
		fmt.Fprintf(os.Stderr, "questmaster: %s: could not mark the row stopped: %v\n", m.SessionID, err)
	}
	if err := workerfeed.RecordChatEntryAt(s.Store.Root(), m.SessionID, "message", "Error: "+cause.Error(), now); err != nil {
		fmt.Fprintf(os.Stderr, "questmaster: %s: could not record the failure: %v\n", m.SessionID, err)
	}
	return cause
}

// tuiStopWait bounds how long the stopped TUI's process may take to exit before it
// is killed.
const tuiStopWait = 5 * time.Second

// waitProcessExit waits for pid to exit, then kills it if it has not by limit. pid is
// the exact process tmux reported for the pane.
func waitProcessExit(ctx context.Context, pid int, limit time.Duration) error {
	deadline := time.NewTimer(limit)
	defer deadline.Stop()
	poll := time.NewTicker(50 * time.Millisecond)
	defer poll.Stop()
	for {
		if exited, err := handoffProcessExited(pid); err != nil {
			return err
		} else if exited {
			return nil
		}
		select {
		case <-poll.C:
		case <-deadline.C:
			if err := syscall.Kill(pid, syscall.SIGKILL); err != nil && !errors.Is(err, syscall.ESRCH) {
				return err
			}
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	}
}
