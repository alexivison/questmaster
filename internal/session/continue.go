package session

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"os"
	"slices"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/agentavailability"
	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/sessiontheme"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

// ContinueResult holds the outcome of a Continue operation.
type ContinueResult struct {
	SessionID      string   `json:"session_id"`
	Reattach       bool     `json:"reattach"` // true if session was already running
	Master         bool     `json:"master"`
	RevivedWorkers []string `json:"revived_workers,omitempty"` // worker IDs auto-continued on master cascade
	FailedWorkers  []string `json:"failed_workers,omitempty"`  // worker IDs that failed to auto-continue
	// Respawned is true when a running session's agent had exited and
	// Continue started it again in its pane, resuming its conversation.
	Respawned bool `json:"respawned,omitempty"`
	// AgentExit is how that agent ended: "exit 17" or "signal 9".
	AgentExit string `json:"agent_exit,omitempty"`
}

// Continue resumes a stopped session or reattaches to a running one. It holds
// the session's lifecycle lock, and a worker's Continue its master's first. A
// master's workers are continued after its own lock is released.
func (s *Service) Continue(ctx context.Context, sessionID string) (ContinueResult, error) {
	parent := ""
	if m, err := s.Store.Read(sessionID); err == nil {
		parent = lockParent(m)
	}
	var result ContinueResult
	err := s.locked(ctx, []string{parent, sessionID}, func(ctx context.Context) error {
		var err error
		if err = s.Store.RequireNoHandoffFor(handoffMasterForSession(parent, sessionID), sessionID); err == nil {
			result, err = s.continueLocked(ctx, sessionID, "")
		}
		return err
	})
	if err != nil {
		return ContinueResult{}, err
	}
	// Cascade even on reattach: a master may be alive while its workers are dead.
	if result.Master {
		result.RevivedWorkers, result.FailedWorkers = s.cascadeWorkers(ctx, sessionID)
	}
	return result, nil
}

// lockParent is the master whose lifecycle lock a worker's Continue takes before
// its own, or "" for a session that is no worker.
func lockParent(m state.Manifest) string {
	if p := m.ExtraString("parent_session"); p != m.SessionID && state.IsValidSessionID(p) {
		return p
	}
	return ""
}

// withAgentMode returns m with its agent's mode set to mode, so a relaunch builds
// and records the agent in that mode. An empty mode leaves m as it is.
func withAgentMode(m state.Manifest, mode string) state.Manifest {
	if mode == "" {
		return m
	}
	m.Agents = slices.Clone(m.Agents)
	for i := range m.Agents {
		if m.Agents[i].Role == string(agent.RoleAgent) {
			m.Agents[i].Mode = mode
		}
	}
	return m
}

// continueLocked runs under Continue's lifecycle locks, so the liveness check
// below cannot go stale before new-session or a respawn runs. A non-empty asMode
// is the agent mode the relaunch uses and records in place of the saved one: a
// jump to the TUI continues a stopped headless worker as a TUI.
func (s *Service) continueLocked(ctx context.Context, sessionID, asMode string) (ContinueResult, error) {
	m, manifestErr := s.Store.Read(sessionID)
	if manifestErr == nil {
		handle, err := s.router().Route(m)
		if err != nil {
			return ContinueResult{}, err
		}
		s = s.onHandle(handle)
	}
	if manifestErr == nil && m.AgentSessionType() == "master" && m.DisplayClass() == "" {
		// Best-effort: a missing class never stops a Continue.
		_, _ = s.Store.SetSessionClassIfMissing(sessionID, s.chooseMasterClass(ctx))
	}
	alive, err := s.Client.HasSession(ctx, sessionID)
	if err != nil {
		return ContinueResult{}, fmt.Errorf("check session: %w", err)
	}
	if alive {
		return s.reattach(ctx, sessionID, asMode)
	}

	// Slow path: reconstruct session from manifest
	if manifestErr != nil {
		return ContinueResult{}, fmt.Errorf("read manifest for %s: %w", sessionID, manifestErr)
	}
	if _, err := s.recoverResumeID(sessionID, m); err != nil {
		return ContinueResult{}, err
	}
	m, err = s.Store.Read(sessionID)
	if err != nil {
		return ContinueResult{}, fmt.Errorf("read updated manifest for %s: %w", sessionID, err)
	}

	m = withAgentMode(m, asMode)
	cwd, err := savedCwd(m)
	if err != nil {
		return ContinueResult{}, err
	}
	note, err := s.continueHandoffNote(m)
	if err != nil {
		return ContinueResult{}, err
	}
	launch, err := s.buildSavedLaunch(m, note.Note)
	if err != nil {
		return ContinueResult{}, err
	}
	previousServer := m.TmuxServer
	creation, err := s.router().Creation()
	if err != nil {
		return ContinueResult{}, err
	}
	if !launch.shell {
		if _, ok := launch.agentResume[agent.RoleAgent]; !ok && note.Note == "" {
			return ContinueResult{}, fmt.Errorf("session %s has no saved agent resume ID; Continue cannot start a new conversation", sessionID)
		}
	}
	s = s.onHandle(creation)
	runtime := launchRuntime(launch.agents)
	if err := runtime.CheckInstall(s.Store.Root()); err != nil {
		return ContinueResult{}, err
	}

	rtDir, err := m.RuntimeDirOrLegacy()
	if err != nil {
		return ContinueResult{}, err
	}
	if m.RuntimeDir == "" {
		// A legacy directory belonged to the tmux session that is gone;
		// the relaunched session gets a private one, recorded before launch so
		// every reader finds it.
		rtDir = state.NewRuntimeDir(s.Store.Root(), sessionID)
	}
	if err := prepareRuntimeDir(rtDir, sessionID, runtime); err != nil {
		return ContinueResult{}, err
	}
	if m.RuntimeDir != rtDir {
		if err := s.Store.Update(sessionID, func(m2 *state.Manifest) { m2.RuntimeDir = rtDir }); err != nil {
			return ContinueResult{}, fmt.Errorf("record runtime dir: %w", err)
		}
	}

	if err := s.prepareCreation(ctx, creation); err != nil {
		return ContinueResult{}, err
	}
	pane, err := s.Client.NewSession(ctx, sessionID, "", cwd)
	if err != nil {
		return ContinueResult{}, fmt.Errorf("create tmux session: %w", err)
	}
	if err := s.Store.Update(sessionID, func(m2 *state.Manifest) { m2.TmuxServer = state.TmuxServer(creation.Label()) }); err != nil {
		return ContinueResult{}, s.continueRollback(ctx, sessionID, previousServer, creation.Label(), false, err)
	}
	if err := s.verifyCreationOwnership(ctx, creation); err != nil {
		return ContinueResult{}, s.continueRollback(ctx, sessionID, previousServer, creation.Label(), true, err)
	}

	isMaster := roleForManifest(m) == roleMaster

	m.RuntimeDir = rtDir
	launchID, err := s.prepareContinuedLaunch(ctx, m, note, launch.agents[agent.RoleAgent])
	if err != nil {
		return ContinueResult{}, s.continueRollback(ctx, sessionID, previousServer, creation.Label(), true, err)
	}

	if !launch.shell {
		s.seedStarting(m)
	}
	if err := s.launchSession(ctx, launchConfig{
		serverLabel: creation.Label(),
		sessionID:   sessionID,
		pane:        pane,
		cwd:         cwd,
		runtimeDir:  rtDir,
		launchID:    launchID,
		agentPath:   launch.agentPath,
		master:      isMaster,
		worker:      m.ExtraString("parent_session") != "",
		shell:       launch.shell,
		agentCmds:   launch.agentCmds,
		agents:      launch.agents,
		agentResume: launch.agentResume,
	}); err != nil {
		return ContinueResult{}, s.continueRollback(ctx, sessionID, previousServer, creation.Label(), true, err)
	}

	if err := s.recordResume(sessionID, launch, "", note); err != nil {
		return ContinueResult{}, s.continueRollback(ctx, sessionID, previousServer, creation.Label(), true, err)
	}
	if err := s.clearSubmittedNote(sessionID, note); err != nil {
		return ContinueResult{}, err
	}

	// Re-register with parent master if this is a child worker
	parentSession := m.ExtraString("parent_session")
	if parentSession != "" {
		_ = s.Store.AddWorker(parentSession, sessionID)
	}

	return ContinueResult{SessionID: sessionID, Master: isMaster}, nil
}

// reattach continues a running session. It stays manifest-tolerant: a session
// with no readable manifest is reattached as it is. An agent whose process has
// exited, leaving its pane dead (remain-on-exit), is started again in that
// pane.
func (s *Service) reattach(ctx context.Context, sessionID, asMode string) (ContinueResult, error) {
	m, readErr := s.Store.Read(sessionID)
	if readErr == nil {
		// Recovering a live conversation's ID is best-effort on reattach.
		if changed, _ := s.recoverResumeID(sessionID, m); changed {
			m, readErr = s.Store.Read(sessionID)
		}
	}
	if readErr == nil {
		if err := s.reuseRuntimeDir(ctx, m); err != nil {
			return ContinueResult{}, err
		}
	}
	if err := s.refreshContinueSessionEnvironment(ctx, sessionID); err != nil {
		return ContinueResult{}, err
	}
	result := ContinueResult{SessionID: sessionID, Reattach: true}
	if readErr != nil {
		return result, nil
	}
	result.Master = roleForManifest(m) == roleMaster
	if len(m.Agents) == 0 {
		return result, nil
	}
	pane, err := s.Client.RolePane(ctx, sessionID, tmux.RoleAgent)
	if errors.Is(err, tmux.ErrRoleNotFound) || errors.Is(err, tmux.ErrRoleAmbiguous) {
		return result, nil
	}
	if err != nil {
		return ContinueResult{}, err
	}
	if !pane.Dead {
		s.clearHeadlessFailure(m)
		return result, nil
	}
	if err := s.respawnDeadAgent(ctx, withAgentMode(m, asMode), pane); err != nil {
		return ContinueResult{}, err
	}
	result.Respawned, result.AgentExit = true, pane.Exit
	return result, nil
}

// clearHeadlessFailure resets the row of a headless worker whose launcher is
// still running and whose last turn failed. The launcher records a failed turn (an
// expired login, a usage limit) as blocked and keeps running, so after the cause
// is fixed a Continue finds a live pane and starts nothing: with no reset the row
// would stay blocked, where a launcher that exited gets a fresh start. A question
// the launcher holds is a real block and a TUI row is the terminal's own state,
// so both are left. The reset is best-effort, as the rest of reattach's repairs.
func (s *Service) clearHeadlessFailure(m state.Manifest) {
	if m.AgentMode() != state.ModeHeadless || launcher.QuestionHeld(m.RuntimeDir) {
		return
	}
	_, _ = state.ResetBlockedAgent(m.SessionID, time.Now())
}

// respawnDeadAgent starts a running session's exited agent again in its pane,
// resuming its conversation by the saved resume ID, and records how the agent
// ended. Without a saved ID the harness would start a new conversation in
// place of the one that ended, so it refuses and names the recovery. The row is
// seeded "starting" first: the agent's exit left it wherever it was, and a
// resumed agent's start hook is dropped for a working or blocked row.
func (s *Service) respawnDeadAgent(ctx context.Context, m state.Manifest, pane tmux.PaneStatus) error {
	plan, err := s.prepareRespawn(ctx, m, pane, true)
	if err != nil {
		return err
	}
	plan.seedStarting = true
	return s.commitRespawn(ctx, plan)
}

// respawnPlan is everything commitRespawn needs to start an agent again, built by
// prepareRespawn.
type respawnPlan struct {
	m            state.Manifest
	pane         tmux.PaneStatus
	launch       continueLaunch
	note         state.HandoffNote
	runtime      agent.Runtime
	cwd          string
	rotateLaunch bool
	// seedStarting moves the agent's row to "starting" just before the pane is
	// respawned (state.SeedAgentStartingAt).
	seedStarting bool
}

// prepareRespawn does every check that can refuse the relaunch of m's agent in
// pane, and the preparation that touches nothing live: the saved launch, the
// resume ID, the working directory, the harness's launch assets and a private
// runtime directory for a legacy manifest. A caller that stops a live process
// first (the return to headless) runs it before the stop, so a refusal leaves
// that process running. A new launch ID fences the previous process's hooks
// when rotateLaunch is set; a switch of mode keeps the one the session has, since
// it holds the delivery lock and the new launch ID needs the handoff lock, which
// comes before it.
func (s *Service) prepareRespawn(ctx context.Context, m state.Manifest, pane tmux.PaneStatus, rotateLaunch bool) (respawnPlan, error) {
	note, err := s.continueHandoffNote(m)
	if err != nil {
		return respawnPlan{}, err
	}
	launch, err := s.buildSavedLaunch(m, note.Note)
	if err != nil {
		return respawnPlan{}, err
	}
	if _, ok := launch.agentResume[agent.RoleAgent]; !ok && note.Note == "" {
		name := agent.SpecOf(launch.agents[agent.RoleAgent].Name()).DisplayName
		return respawnPlan{}, fmt.Errorf("the agent in session %s exited (%s) and there is no saved %s resume ID, so Continue cannot resume its conversation; delete the session (questmaster session delete %s) and start a new one", m.SessionID, pane.Exit, name, m.SessionID)
	}
	cwd, err := savedCwd(m)
	if err != nil {
		return respawnPlan{}, err
	}
	runtime := launchRuntime(launch.agents)
	if err := runtime.Install(s.Store.Root()); err != nil {
		return respawnPlan{}, err
	}
	if m.RuntimeDir == "" {
		// The staged launch script needs a private runtime. The exited agent's
		// legacy /tmp directory belongs to its previous launch.
		m.RuntimeDir = state.NewRuntimeDir(s.Store.Root(), m.SessionID)
		if err := s.reuseRuntimeDir(ctx, m); err != nil {
			return respawnPlan{}, err
		}
		if err := s.Store.Update(m.SessionID, func(updated *state.Manifest) { updated.RuntimeDir = m.RuntimeDir }); err != nil {
			return respawnPlan{}, err
		}
	}
	return respawnPlan{m: m, pane: pane, launch: launch, note: note, runtime: runtime, cwd: cwd, rotateLaunch: rotateLaunch}, nil
}

// commitRespawn starts the agent in the plan's pane, which holds nothing live that
// matters (a dead process, or one the caller has already stopped), in the mode the
// plan's manifest records.
func (s *Service) commitRespawn(ctx context.Context, plan respawnPlan) error {
	m, pane, launch, note, runtime := plan.m, plan.pane, plan.launch, plan.note, plan.runtime
	if err := runtime.MarkLaunch(m.RuntimeDir); err != nil {
		return err
	}
	if err := s.persistResumeIDs(m.RuntimeDir, launch.agentResume); err != nil {
		return err
	}
	agentCmd, err := stageLaunchCommand(m.RuntimeDir, launch.agentCmds[agent.RoleAgent])
	if err != nil {
		return err
	}
	if err := s.setResumeEnv(ctx, m.SessionID, launch.agentResume); err != nil {
		return err
	}
	if runtime.AccentFile != "" {
		if err := sessiontheme.Sync(ctx, s.Store, s.router(), m.SessionID); err != nil {
			return err
		}
	}
	if plan.rotateLaunch {
		launchID, err := s.prepareContinuedLaunch(ctx, m, note, launch.agents[agent.RoleAgent])
		if err != nil {
			return err
		}
		if launchID != "" {
			if err := s.Client.SetEnvironment(ctx, m.SessionID, state.AgentLaunchEnv, launchID); err != nil {
				return err
			}
		}
	}
	if plan.seedStarting {
		s.seedStarting(m)
	}
	if err := s.Client.RespawnPane(ctx, pane.ID, plan.cwd, agentCmd); err != nil {
		return fmt.Errorf("respawn agent in %s: %w", m.SessionID, err)
	}
	if err := s.recordResume(m.SessionID, launch, pane.Exit, note); err != nil {
		return err
	}
	return s.clearSubmittedNote(m.SessionID, note)
}

// seedStarting moves a session's agent row to "starting" before a Continue
// launches its process. A session that stopped with no exit hook (a reboot, a
// crashed tmux server, a killed agent) keeps the row it had, and the resumed
// agent's own start hook is dropped for a working or blocked row
// (suppressSpuriousStartingRegression), so the row would stay as it was until the
// agent finished its next turn. The seed is older than anything the new process
// reports. A failure is logged and does not fail the Continue.
func (s *Service) seedStarting(m state.Manifest) {
	if err := state.SeedAgentStartingAt(s.Store.Root(), m.SessionID, m.AgentName(), time.Now()); err != nil {
		fmt.Fprintf(os.Stderr, "questmaster: %s: could not seed the starting state: %v\n", m.SessionID, err)
	}
}

// noteSubmittedKey is the manifest extra that records the launch ID of the staged
// note a launch has carried. It is written only after the pane was launched
// (recordResume), so a Continue that failed before then, with the note's launch ID
// already marked on the manifest, still submits the note on its next attempt.
const noteSubmittedKey = state.HandoffNoteSubmittedKey

// A staged note is consumed by the next actual worker launch. A recorded
// submission of the note's launch ID means a previous Continue already launched
// with the prompt, and only its removal of the file is missing.
func (s *Service) continueHandoffNote(m state.Manifest) (state.HandoffNote, error) {
	if m.AgentSessionType() != "worker" {
		return state.HandoffNote{}, nil
	}
	note, err := s.Store.HandoffNote(m.SessionID)
	if err != nil {
		return state.HandoffNote{}, err
	}
	if note.LaunchID != "" && note.LaunchID == m.ExtraString(noteSubmittedKey) {
		return state.HandoffNote{}, s.Store.ClearHandoffNote(m.SessionID)
	}
	return note, nil
}

// clearSubmittedNote removes a staged note once recordResume has recorded its
// submission. It does nothing for a launch that carried no note.
func (s *Service) clearSubmittedNote(sessionID string, note state.HandoffNote) error {
	if note.Note == "" {
		return nil
	}
	return s.Store.ClearHandoffNote(sessionID)
}

func (s *Service) prepareContinuedLaunch(ctx context.Context, m state.Manifest, note state.HandoffNote, provider agent.Agent) (string, error) {
	if note.Note == "" && m.AgentLaunchID == "" {
		return "", nil
	}
	id := note.LaunchID
	if id == "" {
		id = rand.Text()
	}
	err := s.Store.WithHandoffLock(ctx, m.HandoffMasterID(), true, func() error {
		if note.Note != "" {
			previousID := activeResumeID(m)
			if previousID == "" {
				previousID = state.SanitizeResumeID(m.ExtraString(previousResumeKey))
			}
			return s.markHandoffLaunch(ctx, m, id, previousID, provider)
		}
		return s.Store.Update(m.SessionID, func(current *state.Manifest) { current.AgentLaunchID = id })
	})
	return id, err
}

// savedCwd returns the directory a session is relaunched in. It is never
// swapped for another: a session whose directory is gone stays stopped until
// the directory is back or the session is deleted.
func savedCwd(m state.Manifest) (string, error) {
	if m.Cwd == "" {
		return "", fmt.Errorf("session %s has no saved working directory; delete it (questmaster session delete %s) and start a new session", m.SessionID, m.SessionID)
	}
	if info, err := os.Stat(m.Cwd); err != nil || !info.IsDir() {
		return "", fmt.Errorf("session %s's working directory %s is gone; recreate it (mkdir -p %s) or delete the session (questmaster session delete %s)", m.SessionID, m.Cwd, config.ShellQuote(m.Cwd), m.SessionID)
	}
	return m.Cwd, nil
}

// continueLaunch is what Continue relaunches for a session's manifest.
type continueLaunch struct {
	shell          bool
	agentPath      string
	agentCmds      map[agent.Role]string
	agents         map[agent.Role]agent.Agent
	agentResume    map[agent.Role]resumeInfo
	manifestAgents []state.AgentManifest
}

// handoffNotePrefix frames a handoff note as the first prompt of a fresh
// conversation. Tests match on its leading words.
const handoffNotePrefix = "Handoff from the previous conversation. Treat the note below as authoritative and do not redo finished work; verify one inherited claim against the worktree before continuing.\n\n"

// buildSavedLaunch preserves the saved role and launch settings. A handoff
// note selects a fresh conversation and becomes its initial user turn.
func (s *Service) buildSavedLaunch(m state.Manifest, note string) (continueLaunch, error) {
	l := continueLaunch{
		shell:       len(m.Agents) == 0,
		agentPath:   mergePathLists(os.Getenv("QUESTMASTER_PATH_PREFIX"), m.AgentPath, defaultAgentPath()),
		agentCmds:   map[agent.Role]string{},
		agents:      map[agent.Role]agent.Agent{},
		agentResume: map[agent.Role]resumeInfo{},
	}
	if l.shell {
		return l, nil
	}
	agentRole := agentSessionRole(roleForManifest(m))
	manifestSpecs, err := orderedManifestAgents(m)
	if err != nil {
		return continueLaunch{}, err
	}
	l.manifestAgents = make([]state.AgentManifest, 0, len(manifestSpecs))
	masterClass := s.parentMasterClass(m.ExtraString("parent_session"))
	instructions := s.instructionsFor(agentRole, m.Cwd)

	for _, agentState := range manifestSpecs {
		role := agent.Role(agentState.Role)
		provider, err := agent.Resolve(agentState.Name, s.Registry)
		if err != nil {
			return continueLaunch{}, fmt.Errorf("resolve provider %q: %w", agentState.Name, err)
		}
		if err := agentavailability.RequireEnabled(s.Store.Root(), agentState.Name); err != nil {
			return continueLaunch{}, err
		}

		cli, resolvedPath, resolved := resolveAgentBinaryForLaunch(provider, agentState.CLI, l.agentPath)
		if !resolved {
			return continueLaunch{}, agentBinaryNotFoundError(provider)
		}
		l.agentPath = resolvedPath

		resumeID := ""
		if note == "" {
			resumeID = agentState.ResumeID
			if resumeID == "" {
				resumeID = m.ExtraString(provider.ResumeKey())
			}
			if resumeID == "" && role == agent.RoleAgent {
				resumeID = state.SanitizeResumeID(m.ExtraString(previousResumeKey))
			}
		}

		l.agents[role] = provider
		brief := ""
		if role == agent.RoleAgent && agentRole == agent.RoleWorker {
			brief = workerParentBrief(m.ExtraString("parent_session"))
		}
		prompt := note
		if prompt != "" {
			prompt = handoffNotePrefix + prompt
		}
		mode := agentState.Mode
		if mode == "" && role == agent.RoleAgent && agentRole == agent.RoleWorker && agent.SpecOf(provider.Name()).Runtime.Headless {
			// A worker launched before modes existed restarts as the TUI it was, and
			// this relaunch records that: the mode makes it a worker the daemon's
			// idle-return job may switch to headless (returnCandidate).
			mode = state.ModeTUI
		}
		l.agentCmds[role] = provider.BuildCmd(agent.CmdOpts{
			Binary:          cli,
			AgentPath:       l.agentPath,
			ResumeID:        resumeID,
			Title:           m.Title,
			Cwd:             m.Cwd,
			Role:            agentRole,
			Class:           m.DisplayClass(),
			MasterClass:     masterClass,
			Instructions:    instructions,
			StateRoot:       s.Store.Root(),
			SystemBrief:     brief,
			Continuing:      note == "",
			Prompt:          prompt,
			Model:           agentState.Model,
			ReasoningEffort: agentState.ReasoningEffort,
			Chrome:          agentState.Chrome,
			LauncherBinary:  os.Getenv("QUESTMASTER_BIN"),
			// A headless worker restarts headless; a TUI one, and any session
			// that predates modes, restarts as a TUI.
			Mode: mode,
		})
		if resumeID != "" {
			l.agentResume[role] = resumeInfo{
				provider: provider,
				resumeID: resumeID,
			}
		}

		l.manifestAgents = append(l.manifestAgents, state.AgentManifest{
			Name:     provider.Name(),
			Role:     string(role),
			CLI:      cli,
			ResumeID: resumeID,
			Window:   tmux.WindowWorkspace,
			// A resumed session keeps the harness's own conversation
			// model, but the model it was first launched with stays
			// recorded so it survives in the recents list.
			Model:           agentState.Model,
			ReasoningEffort: agentState.ReasoningEffort,
			Chrome:          agentState.Chrome,
			// The model and effort the previous process reported stay until the
			// relaunched one reports its own (a launcher overwrites them when its
			// init differs): the relaunch asks for the same model and effort, and a
			// worker that has not taken a turn yet would otherwise read as having
			// none. A TUI reports nothing and keeps what its headless run did.
			ActualModel:           agentState.ActualModel,
			ActualReasoningEffort: agentState.ActualReasoningEffort,
			ActualModelName:       agentState.ActualModelName,
			Mode:                  mode,
		})
	}
	return l, nil
}

func (s *Service) recoverResumeID(sessionID string, m state.Manifest) (bool, error) {
	spec := agent.SpecOf(m.AgentName())
	changed, err := spec.Runtime.RecoverResumeID(s.Store, sessionID, m)
	if err != nil {
		return false, fmt.Errorf("persist %s resume ID: %w", spec.DisplayName, err)
	}
	return changed, nil
}

// recordResume stores what a relaunch used (the agents, their path and resume
// IDs) and when, and how the agent it replaced ended when there was one. A launch
// that carried a staged note started a new conversation: markHandoffLaunch already
// cleared the resume IDs and kept the previous one for recovery, so those are left
// as they are, and the note's submission is recorded instead.
func (s *Service) recordResume(sessionID string, l continueLaunch, agentExit string, note state.HandoffNote) error {
	if err := s.Store.Update(sessionID, func(m2 *state.Manifest) {
		if !l.shell {
			m2.Agents = l.manifestAgents
		}
		m2.AgentPath = l.agentPath
		if note.Note != "" {
			m2.SetExtra(noteSubmittedKey, note.LaunchID)
		} else {
			for _, info := range l.agentResume {
				if info.provider != nil {
					m2.SetExtra(info.provider.ResumeKey(), info.resumeID)
					delete(m2.Extra, previousResumeKey)
				}
			}
		}
		m2.SetExtra("last_resumed_at", state.NowUTC())
		if agentExit != "" {
			m2.SetExtra("last_agent_exit", agentExit)
		}
	}); err != nil {
		return fmt.Errorf("update manifest: %w", err)
	}
	return nil
}

// reuseRuntimeDir hands a live session the runtime directory its manifest
// records, recreating a recorded one that has gone missing. A legacy
// session's directory is used as it is and never recreated.
func (s *Service) reuseRuntimeDir(ctx context.Context, m state.Manifest) error {
	dir, err := m.RuntimeDirOrLegacy()
	if err != nil {
		return err
	}
	if m.RuntimeDir != "" {
		if err := ensureRuntimeDir(dir, m.SessionID); err != nil {
			return err
		}
	}
	return s.Client.SetEnvironment(ctx, m.SessionID, state.RuntimeDirEnv, dir)
}

func (s *Service) refreshContinueSessionEnvironment(ctx context.Context, sessionID string) error {
	if err := s.Client.SetEnvironment(ctx, sessionID, state.SessionEnv, sessionID); err != nil {
		return err
	}
	m, readErr := s.Store.Read(sessionID)
	var handle tmuxroute.Handle
	var err error
	if readErr == nil {
		handle, err = s.router().Route(m)
	} else {
		handle, err = s.router().Creation()
	}
	if err != nil {
		return err
	}
	label := handle.Label()
	if err := s.Client.SetEnvironment(ctx, sessionID, "QUESTMASTER_TMUX_SERVER", label); err != nil {
		return err
	}
	if err := s.setPaneCreationLabel(ctx, sessionID, label); err != nil {
		return err
	}
	agentPath := defaultAgentPath()
	if m, err := s.Store.Read(sessionID); err == nil {
		agentPath = mergePathLists(os.Getenv("QUESTMASTER_PATH_PREFIX"), m.AgentPath, agentPath)
	}
	if agentPath != "" {
		if err := s.Client.SetEnvironment(ctx, sessionID, "PATH", agentPath); err != nil {
			return err
		}
	}
	return s.refreshAppOwnedSessionEnvironment(ctx, sessionID)
}

// continueRollback preserves the manifest and runtime for a later retry.
// The prior route is restored only after the new container is gone.
func (s *Service) continueRollback(ctx context.Context, sessionID string, previousServer state.TmuxServer, newServer string, routeRecorded bool, cause error) error {
	ctx, cancel := rollbackContext(ctx)
	defer cancel()
	if err := s.Client.KillSession(ctx, sessionID); err != nil {
		if !routeRecorded {
			if recordErr := s.Store.Update(sessionID, func(m *state.Manifest) { m.TmuxServer = state.TmuxServer(newServer) }); recordErr != nil {
				return errors.Join(cause, fmt.Errorf("rollback kill failed: %w", err), fmt.Errorf("record live tmux server: %w", recordErr))
			}
		}
		return errors.Join(cause, fmt.Errorf("rollback kill failed: %w", err))
	}
	if routeRecorded {
		if err := s.Store.Update(sessionID, func(m *state.Manifest) { m.TmuxServer = previousServer }); err != nil {
			return errors.Join(cause, fmt.Errorf("restore previous tmux server: %w", err))
		}
	}
	return cause
}

// cascadeWorkers continues all orphaned workers for a master session.
// A worker is orphaned if it has a manifest on disk but no live tmux session.
// Workers whose manifests were deleted are skipped.
// It runs without the master's lifecycle lock: each Continue takes it.
func (s *Service) cascadeWorkers(ctx context.Context, masterID string) (revived, failed []string) {
	workerIDs, err := s.Store.GetWorkers(masterID)
	if err != nil {
		return nil, nil
	}

	for _, wid := range workerIDs {
		m, readErr := s.Store.Read(wid)
		if readErr != nil {
			if errors.Is(readErr, os.ErrNotExist) {
				continue
			}
			failed = append(failed, wid)
			continue
		}
		handle, err := s.router().Route(m)
		if err != nil {
			failed = append(failed, wid)
			continue
		}
		alive, err := handle.Client().HasSession(ctx, wid)
		if err == nil && alive {
			continue // already running
		}

		if _, err := s.Continue(ctx, wid); err != nil {
			failed = append(failed, wid)
		} else {
			revived = append(revived, wid)
		}
	}
	return revived, failed
}

func orderedManifestAgents(m state.Manifest) ([]state.AgentManifest, error) {
	indexed := make(map[agent.Role]state.AgentManifest, len(m.Agents))
	for _, spec := range m.Agents {
		role := agent.Role(spec.Role)
		switch role {
		case agent.RoleAgent:
			indexed[role] = spec
		default:
			continue
		}
	}

	if _, ok := indexed[agent.RoleAgent]; !ok {
		return nil, fmt.Errorf("manifest is missing an agent")
	}

	ordered := []state.AgentManifest{indexed[agent.RoleAgent]}
	return ordered, nil
}
