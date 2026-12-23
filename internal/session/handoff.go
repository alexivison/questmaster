package session

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/sessionactivity"
	"github.com/alexivison/questmaster/internal/sessiontheme"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

const (
	handoffSettleTimeout = 5 * time.Minute
	handoffStopTimeout   = 15 * time.Second
	handoffStartTimeout  = 60 * time.Second
	previousResumeKey    = "handoff_previous_resume_id"
)

// QueueHandoff snapshots the exact panes to be replaced. The queue also holds
// message delivery while the calling master finishes its current turn. With
// workersOnly the notes name only workers of the master: the master and the
// other workers are not members, and only the members are held.
func (s *Service) QueueHandoff(ctx context.Context, masterID string, notes map[string]string, workersOnly bool) (state.Handoff, error) {
	if err := validateSessionID(masterID); err != nil {
		return state.Handoff{}, err
	}
	// Every member carries a note, so this also bounds the record's member list.
	// The registry is not bounded: stopped workers stay registered for 30 days.
	if len(notes) > state.MaxHandoffMembers {
		return state.Handoff{}, fmt.Errorf("handoff accepts at most %d notes", state.MaxHandoffMembers)
	}
	total := 0
	for id, note := range notes {
		total += len(note)
		if !state.IsValidSessionID(id) || strings.TrimSpace(note) == "" || len(note) > state.MaxHandoffNoteBytes || strings.ContainsRune(note, 0) {
			return state.Handoff{}, fmt.Errorf("invalid handoff note for %q: a non-blank note of at most %d bytes is required", id, state.MaxHandoffNoteBytes)
		}
	}

	if total > state.MaxHandoffNotesBytes {
		return state.Handoff{}, fmt.Errorf("handoff notes exceed %d bytes", state.MaxHandoffNotesBytes)
	}
	var h state.Handoff
	err := s.locked(ctx, []string{masterID}, func(ctx context.Context) error {
		if err := s.Store.RequireNoHandoff(masterID); err != nil {
			return err
		}
		master, err := s.Store.Read(masterID)
		if err != nil {
			return err
		}
		members, err := s.handoffMembers(ctx, master, notes, workersOnly)
		if err != nil {
			return err
		}
		h = state.Handoff{ID: rand.Text(), MasterID: masterID, Status: state.HandoffQueued, QueuedAt: time.Now().UTC(), WorkersOnly: workersOnly, Members: members}
		return s.Store.WithHandoffLock(ctx, masterID, true, func() error {
			return s.Store.SaveHandoff(h)
		})
	})
	return h.WithoutNotes(), err
}

func (s *Service) handoffMembers(ctx context.Context, master state.Manifest, notes map[string]string, workersOnly bool) ([]state.HandoffMember, error) {
	if master.AgentSessionType() != "master" || !workersOnly && !agent.IsBuiltin(master.AgentName()) {
		return nil, fmt.Errorf("%s must be a managed master", master.SessionID)
	}
	candidates := append([]string{master.SessionID}, master.Workers...)
	if workersOnly {
		if _, named := notes[master.SessionID]; named {
			return nil, fmt.Errorf("a worker-only handoff takes no note for master %s; leave the master out or hand off the whole group", master.SessionID)
		}
		candidates = master.Workers
	}
	seen := map[string]bool{}
	liveByServer := map[string]map[string]bool{}
	members := make([]state.HandoffMember, 0, len(candidates))
	for _, id := range candidates {
		if seen[id] {
			continue
		}
		seen[id] = true
		if workersOnly && notes[id] == "" {
			continue
		}
		m := master
		if id != master.SessionID {
			var err error
			m, err = s.Store.Read(id)
			if err != nil {
				return nil, fmt.Errorf("read worker %s: %w", id, err)
			}
			if m.AgentSessionType() != "worker" || m.HandoffMasterID() != master.SessionID {
				return nil, fmt.Errorf("%s is no longer a worker of %s", id, master.SessionID)
			}
		}
		if id != master.SessionID && m.NeedsTmuxBackfill() && notes[id] == "" {
			continue
		}
		handle, err := s.router().Route(m)
		if err != nil {
			return nil, err
		}
		live, known := liveByServer[handle.Label()]
		if !known {
			ids, _, err := handle.Client().ListSessionsStatus(ctx)
			if err != nil {
				return nil, err
			}
			if len(ids) > 0 {
				if err := s.verifyCreationOwnership(ctx, handle); err != nil {
					return nil, err
				}
			}
			live = make(map[string]bool, len(ids))
			for _, id := range ids {
				live[id] = true
			}
			liveByServer[handle.Label()] = live
		}
		member := state.HandoffMember{
			SessionID: id, Agent: m.AgentName(), Cwd: m.Cwd, Server: m.TmuxServer,
			Status: state.HandoffDeferred, Note: notes[id],
		}
		if live[id] {
			pane, err := handle.Client().RolePane(ctx, id, tmux.RoleAgent)
			if err != nil {
				return nil, err
			}
			if !pane.Dead {
				pid, _, err := handle.Client().PaneIdentity(ctx, pane.ID)
				if err != nil {
					return nil, err
				}
				member.Status, member.Pane, member.PID = state.HandoffWaiting, pane.ID, pid
			}
		}
		if id == master.SessionID && member.Status != state.HandoffWaiting {
			return nil, fmt.Errorf("master %s has no live agent pane", id)
		}
		if member.Status == state.HandoffWaiting && member.Note == "" {
			return nil, fmt.Errorf("missing handoff note for %s", id)
		}
		if member.Note == "" {
			continue
		}
		if !agent.IsBuiltin(m.AgentName()) {
			return nil, fmt.Errorf("cannot hand off the harness in %s", id)
		}
		if _, err := savedCwd(m); err != nil {
			return nil, err
		}
		launch, err := s.buildSavedLaunch(m, member.Note)
		if err != nil {
			return nil, err
		}
		runtime := launchRuntime(launch.agents)
		if err := runtime.CheckInstall(s.Store.Root()); err != nil {
			return nil, err
		}
		dir, err := s.handoffRuntimeDir(m)
		if err != nil {
			return nil, err
		}
		if err := runtime.ValidateRuntimeDir(dir); err != nil {
			return nil, err
		}
		members = append(members, member)
	}
	for id := range notes {
		if !seen[id] {
			if workersOnly {
				return nil, fmt.Errorf("%s is not a worker of master %s", id, master.SessionID)
			}
			return nil, fmt.Errorf("%s is outside master %s's handoff group", id, master.SessionID)
		}
	}
	return members, nil
}

// handoffQuiet reports whether the member's agent sits at an idle turn boundary with
// nothing left running or scheduled (workAfterTurn).
// A session that started or was continued and has had no turn since is recorded as
// starting, and only a client's tracker snapshot folds that to idle. A handoff has
// to work with no client, so it folds the row itself, as settledActivity does; the
// fold keeps its own grace period, so a session that started a moment ago still waits.
func (s *Service) handoffQuiet(member state.HandoffMember) (bool, error) {
	ss, err := state.LoadSessionStateAt(s.Store.Root(), member.SessionID)
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	activity := sessionactivity.FromState(ss, member.Agent)
	if activity.State == "starting" {
		if _, err := state.MarkSessionObservedAt(s.Store.Root(), member.SessionID, time.Now()); err != nil {
			return false, err
		}
		if ss, err = state.LoadSessionStateAt(s.Store.Root(), member.SessionID); err != nil {
			return false, err
		}
		activity = sessionactivity.FromState(ss, member.Agent)
	}
	if activity.State != "idle" && activity.State != "done" {
		return false, nil
	}
	busy, err := s.workAfterTurn(member.SessionID)
	return busy == "" && err == nil, err
}

func (s *Service) advanceHandoff(ctx context.Context, h state.Handoff) error {
	if !h.Active() {
		return s.Store.FinishHandoff(h)
	}
	if h.Status == state.HandoffQueued {
		return s.beginHandoff(ctx, h)
	}
	for i := range h.Members {
		member := &h.Members[i]
		switch member.Status {
		case state.HandoffWaiting, state.HandoffStopping, state.HandoffStarting:
			if i > 0 && h.MasterLed() && h.Members[0].Status != state.HandoffReady {
				member.Status = state.HandoffFailed
				member.Error = "master did not start a verified conversation"
				continue
			}
			return s.advanceHandoffMember(ctx, h, member)
		}
	}
	return s.finishHandoff(h)
}

func (s *Service) beginHandoff(ctx context.Context, h state.Handoff) error {
	master, err := s.Store.Read(h.MasterID)
	if err != nil {
		return s.rejectHandoff(ctx, h, err)
	}
	notes := make(map[string]string, len(h.Members))
	for _, member := range h.Members {
		notes[member.SessionID] = member.Note
		if member.Status == state.HandoffDeferred {
			continue
		}
		quiet, err := s.handoffQuiet(member)
		if err != nil {
			return s.rejectHandoff(ctx, h, err)
		}
		if !quiet {
			if time.Since(h.QueuedAt) < handoffSettleTimeout {
				return nil
			}
			busy, err := s.workAfterTurn(member.SessionID)
			if err != nil {
				return s.rejectHandoff(ctx, h, err)
			}
			if busy != "" {
				return s.rejectHandoff(ctx, h, fmt.Errorf("%s has %s, which a handoff would end; let it finish, or have the agent stop or cancel it, then hand off again", member.SessionID, busy))
			}
			return s.rejectHandoff(ctx, h, fmt.Errorf("%s did not reach an idle turn boundary", member.SessionID))
		}
	}
	members, err := s.handoffMembers(ctx, master, notes, h.WorkersOnly)
	if err != nil {
		return s.rejectHandoff(ctx, h, err)
	}
	if len(members) != len(h.Members) {
		return s.rejectHandoff(ctx, h, errors.New("master or worker membership changed; prepare fresh notes"))
	}
	for i, member := range members {
		if member != h.Members[i] {
			return s.rejectHandoff(ctx, h, fmt.Errorf("%s changed since its note was staged", member.SessionID))
		}
	}
	h.Status = state.HandoffRunning
	return s.Store.SaveHandoff(h)
}

func (s *Service) advanceHandoffMember(ctx context.Context, h state.Handoff, member *state.HandoffMember) error {
	fail := func(err error) error {
		if cutShort(ctx, err) {
			return err
		}
		member.Status, member.Error = state.HandoffFailed, err.Error()
		return s.Store.SaveHandoff(h)
	}
	m, err := s.Store.Read(member.SessionID)
	if err != nil {
		return fail(err)
	}
	if m.HandoffMasterID() != h.MasterID || m.AgentName() != member.Agent || m.TmuxServer != member.Server || m.Cwd != member.Cwd {
		return fail(errors.New("session ownership or launch settings changed"))
	}
	handle, err := s.router().Route(m)
	if err != nil {
		return fail(err)
	}
	s = s.onHandle(handle)
	if member.Status != state.HandoffStarting {
		if err := s.verifyCreationOwnership(ctx, handle); err != nil {
			return fail(err)
		}
	}
	pane, err := s.Client.RolePane(ctx, m.SessionID, tmux.RoleAgent)
	if err != nil {
		return fail(err)
	}
	if pane.ID != member.Pane {
		return fail(errors.New("the recorded agent pane changed"))
	}

	switch member.Status {
	case state.HandoffWaiting:
		quiet, err := s.handoffQuiet(*member)
		if err != nil {
			return err
		}
		if !quiet {
			return fail(errors.New("agent became busy after handoff began"))
		}
		pid, _, err := s.Client.PaneIdentity(ctx, pane.ID)
		if err != nil {
			return fail(err)
		}
		if pane.Dead || pid <= 1 || pid != member.PID {
			return fail(errors.New("the original agent is no longer running"))
		}
		if recovered, err := s.recoverResumeID(m.SessionID, m); err != nil {
			return fail(err)
		} else if recovered {
			m, err = s.Store.Read(m.SessionID)
			if err != nil {
				return fail(err)
			}
		}
		member.PreviousID = activeResumeID(m)
		if member.PreviousID == "" {
			return fail(errors.New("the original conversation has no saved resume ID"))
		}
		launch, err := s.buildSavedLaunch(m, member.Note)
		if err != nil {
			return fail(err)
		}
		runtime := launchRuntime(launch.agents)
		if err := runtime.CheckInstall(s.Store.Root()); err != nil {
			return fail(err)
		}
		dir, err := s.handoffRuntimeDir(m)
		if err != nil {
			return fail(err)
		}
		if err := runtime.ValidateRuntimeDir(dir); err != nil {
			return fail(err)
		}
		if err := state.EnsureRuntimeDir(dir); err != nil {
			return fail(err)
		}
		member.Status, member.Deadline = state.HandoffStopping, time.Now().Add(handoffStopTimeout)
		if err := s.Store.SaveHandoff(h); err != nil {
			return err
		}
		return s.stopHandoffAgent(ctx, m, pane, fail)
	case state.HandoffStopping:
		// The deadline is the last test: a pass that comes late (a restarted or
		// sleeping daemon, a long lock wait) still moves on when the old agent is gone.
		expired := !time.Now().Before(member.Deadline)
		releaseTimeout := errors.New("the original agent did not release its pane and runtime")
		if !pane.Dead {
			if expired {
				return fail(releaseTimeout)
			}
			pid, _, err := s.Client.PaneIdentity(ctx, pane.ID)
			if err != nil {
				return fail(err)
			}
			if pid == member.PID {
				// The daemon may have stopped between saving the intent and
				// issuing respawn-pane. Check the original agent is still idle.
				quiet, err := s.handoffQuiet(*member)
				if err != nil {
					return err
				}
				if !quiet {
					return fail(errors.New("agent became busy before it stopped"))
				}
				return s.stopHandoffAgent(ctx, m, pane, fail)
			}
			return nil
		}
		gone, err := handoffProcessExited(member.PID)
		if err != nil {
			return fail(err)
		}
		if !gone {
			if expired {
				return fail(releaseTimeout)
			}
			return nil
		}
		launch, err := s.buildSavedLaunch(m, member.Note)
		if err != nil {
			return fail(err)
		}
		member.Status, member.Deadline = state.HandoffStarting, time.Now().Add(handoffStartTimeout)
		if err := s.Store.SaveHandoff(h); err != nil {
			return err
		}
		if err := s.respawnHandoffAgent(ctx, m, pane.ID, h.ID, member.PreviousID, launch); err != nil {
			return fail(err)
		}
		return nil
	case state.HandoffStarting:
		// Confirmation outranks the deadline, which is tested last: see Stopping.
		if pane.Dead {
			return fail(fmt.Errorf("the replacement stopped (%s); Continue can recover the saved conversation", pane.Exit))
		}
		if m.AgentLaunchID == h.ID {
			ss, err := state.LoadSessionStateAt(s.Store.Root(), m.SessionID)
			if err != nil {
				return err
			}
			if ss != nil && ss.HandoffTurn == h.ID {
				if recovered, err := s.recoverResumeID(m.SessionID, m); err != nil {
					return err
				} else if recovered {
					m, err = s.Store.Read(m.SessionID)
					if err != nil {
						return err
					}
				}
				if id := activeResumeID(m); id != "" && id != member.PreviousID {
					member.Status, member.ConversationID = state.HandoffReady, id
					member.Note = ""
					return s.Store.SaveHandoff(h)
				}
			}
		}
		if !time.Now().Before(member.Deadline) {
			return fail(errors.New("the replacement did not confirm a fresh conversation and first turn"))
		}
	}
	return nil
}

// An inert respawn closes the original terminal process while retaining the
// pane. Start the replacement after the old launcher has released its runtime.
func (s *Service) stopHandoffAgent(ctx context.Context, m state.Manifest, pane tmux.PaneStatus, fail func(error) error) error {
	if err := s.setRemainOnExit(ctx, pane.ID); err != nil {
		return fail(err)
	}
	if err := s.Client.RespawnPane(ctx, pane.ID, m.Cwd, "exit 0"); err != nil {
		return fail(err)
	}
	return nil
}

func (s *Service) handoffRuntimeDir(m state.Manifest) (string, error) {
	if m.RuntimeDir == "" {
		return state.NewRuntimeDir(s.Store.Root(), m.SessionID), nil
	}
	return m.RuntimeDirOrLegacy()
}

func (s *Service) respawnHandoffAgent(ctx context.Context, m state.Manifest, pane, launchID, previousID string, launch continueLaunch) error {
	runtime := launchRuntime(launch.agents)
	if err := runtime.Install(s.Store.Root()); err != nil {
		return err
	}
	dir, err := s.handoffRuntimeDir(m)
	if err != nil {
		return err
	}
	if err := prepareRuntimeDir(dir, m.SessionID, runtime); err != nil {
		return err
	}
	if err := runtime.MarkLaunch(dir); err != nil {
		return err
	}
	agentCmd, err := stageLaunchCommand(dir, launch.agentCmds[agent.RoleAgent])
	if err != nil {
		return err
	}
	m.RuntimeDir = dir
	provider := launch.agents[agent.RoleAgent]
	if err := provider.PreLaunchSetup(ctx, s.Client, m.SessionID); err != nil {
		return err
	}
	if err := s.markHandoffLaunch(ctx, m, launchID, previousID, provider); err != nil {
		return err
	}
	if err := s.Client.SetEnvironment(ctx, m.SessionID, state.RuntimeDirEnv, dir); err != nil {
		return err
	}
	if err := s.Client.SetEnvironment(ctx, m.SessionID, state.AgentLaunchEnv, launchID); err != nil {
		return err
	}
	if err := s.refreshAppOwnedSessionEnvironment(ctx, m.SessionID); err != nil {
		return err
	}
	if runtime.AccentFile != "" {
		if err := sessiontheme.Sync(ctx, s.Store, s.router(), m.SessionID); err != nil {
			return err
		}
	}
	return s.Client.RespawnPane(ctx, pane, m.Cwd, agentCmd)
}

func activeResumeID(m state.Manifest) string {
	for _, spec := range m.Agents {
		if spec.Name == m.AgentName() && spec.ResumeID != "" {
			return spec.ResumeID
		}
	}
	return m.ExtraString(agent.SpecOf(m.AgentName()).ResumeKey)
}

func (s *Service) markHandoffLaunch(ctx context.Context, m state.Manifest, launchID, previousID string, provider agent.Agent) error {
	if m.RuntimeDir != "" {
		if err := os.Remove(filepath.Join(m.RuntimeDir, provider.ResumeFileName())); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	// Set an empty session value to mask any copy in the tmux server environment.
	if err := s.Client.SetEnvironment(ctx, m.SessionID, provider.EnvVar(), ""); err != nil {
		return err
	}
	if err := s.Store.ResetHandoffActivity(ctx, m.SessionID, provider.Name()); err != nil {
		return err
	}
	return s.Store.Update(m.SessionID, func(current *state.Manifest) {
		current.RuntimeDir = m.RuntimeDir
		current.AgentLaunchID = launchID
		for i := range current.Agents {
			if current.Agents[i].Name == provider.Name() {
				current.Agents[i].ResumeID = ""
			}
		}
		delete(current.Extra, provider.ResumeKey())
		current.SetExtra(previousResumeKey, previousID)
	})
}

// cutShort reports whether err only says that the pass ran out of time or was
// cancelled (the daemon is stopping, or the pass's budget ran out). That is not
// the handoff's outcome: nothing is recorded and a later pass retries.
func cutShort(ctx context.Context, err error) bool {
	return ctx.Err() != nil || errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded)
}

func (s *Service) rejectHandoff(ctx context.Context, h state.Handoff, err error) error {
	if cutShort(ctx, err) {
		return err
	}
	h.Status, h.Error = state.HandoffFailed, err.Error()
	// A rejected request never supersedes a previously staged stopped note.
	for i := range h.Members {
		h.Members[i].Status = state.HandoffFailed
	}
	return s.finishHandoff(h)
}

func (s *Service) finishHandoff(h state.Handoff) error {
	if h.Status == state.HandoffRunning {
		h.Status = state.HandoffComplete
		failed := 0
		for _, member := range h.Members {
			if member.Status == state.HandoffFailed {
				h.Status = state.HandoffPartial
				failed++
			}
		}
		// A full handoff with no new master, or a worker-only one with no new
		// worker, did nothing worth calling partial.
		if h.MasterLed() && h.Members[0].Status != state.HandoffReady || failed == len(h.Members) {
			h.Status = state.HandoffFailed
		}
	}
	return s.Store.FinishHandoff(h)
}

func handoffMasterForSession(parent, sessionID string) string {
	if parent != "" {
		return parent
	}
	return sessionID
}
