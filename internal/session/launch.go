package session

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/sessiontheme"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

// launchConfig captures the resolved parameters for launching a session.
// Both Start and Continue build this from their respective inputs, then
// delegate to launchSession for the shared setup sequence.
type launchConfig struct {
	sessionID   string
	serverLabel string
	// pane is the ID of the session's one pane, as new-session reported it.
	pane        string
	cwd         string
	runtimeDir  string
	launchID    string
	agentPath   string
	master      bool
	worker      bool
	shell       bool
	agentCmds   map[agent.Role]string
	agents      map[agent.Role]agent.Agent
	agentResume map[agent.Role]resumeInfo
	// started, when set, is told that the agent may be running: its command
	// reached the pane, or an interrupted call may have put it there.
	started *bool
}

type resumeInfo struct {
	provider agent.Agent
	resumeID string
}

// launchSession performs the shared tmux session setup:
// set session env → build commands → persist resume IDs → set resume env →
// choose layout → launch panes.
func (s *Service) launchSession(ctx context.Context, lc launchConfig) error {
	if err := tmux.ValidateNamedLabel(lc.serverLabel); err != nil {
		return err
	}
	runtime := launchRuntime(lc.agents)
	if err := runtime.Install(s.Store.Root()); err != nil {
		return err
	}
	if provider, ok := lc.agents[agent.RoleAgent]; ok {
		if _, hasCmd := lc.agentCmds[agent.RoleAgent]; hasCmd {
			if err := provider.PreLaunchSetup(ctx, s.Client, lc.sessionID); err != nil {
				return err
			}
		}
	}

	if err := s.Client.SetEnvironment(ctx, lc.sessionID, state.SessionEnv, lc.sessionID); err != nil {
		return err
	}
	if err := s.Client.SetEnvironment(ctx, lc.sessionID, "QUESTMASTER_TMUX_SERVER", lc.serverLabel); err != nil {
		return err
	}
	if err := s.setPaneCreationLabel(ctx, lc.sessionID, lc.serverLabel); err != nil {
		return err
	}
	if err := s.Client.SetEnvironment(ctx, lc.sessionID, state.RuntimeDirEnv, lc.runtimeDir); err != nil {
		return err
	}
	if lc.launchID != "" || os.Getenv(state.AgentLaunchEnv) != "" {
		if err := s.Client.SetEnvironment(ctx, lc.sessionID, state.AgentLaunchEnv, lc.launchID); err != nil {
			return err
		}
	}
	if lc.agentPath != "" {
		if err := s.Client.SetEnvironment(ctx, lc.sessionID, "PATH", lc.agentPath); err != nil {
			return err
		}
	}
	if err := s.refreshAppOwnedSessionEnvironment(ctx, lc.sessionID); err != nil {
		return err
	}
	if err := sessiontheme.Sync(ctx, s.Store, s.router(), lc.sessionID); err != nil {
		return err
	}

	if lc.shell {
		if err := s.launchShellWorkspace(ctx, lc.pane, lc.cwd); err != nil {
			return err
		}
		return nil
	}
	if err := runtime.MarkLaunch(lc.runtimeDir); err != nil {
		return err
	}

	if lc.agentCmds[agent.RoleAgent] == "" {
		return fmt.Errorf("agent command not configured")
	}
	if err := s.persistResumeIDs(lc.runtimeDir, lc.agentResume); err != nil {
		return err
	}
	if err := s.setResumeEnv(ctx, lc.sessionID, lc.agentResume); err != nil {
		return err
	}

	agentCmd, err := stageLaunchCommand(lc.runtimeDir, lc.agentCmds[agent.RoleAgent])
	if err != nil {
		return err
	}
	err = s.launchAppWorkspace(ctx, lc.pane, lc.cwd, lc.master, lc.worker, map[agent.Role]string{agent.RoleAgent: agentCmd})
	if lc.started != nil {
		*lc.started = err == nil || (errors.Is(err, errRespawnAgent) && ctx.Err() != nil)
	}
	if err != nil {
		return err
	}
	if err := s.syncLaunchedPaneTitle(ctx, lc.sessionID, lc.pane); err != nil {
		return err
	}

	return nil
}

// launchScriptName is the private script an agent launch command is staged in.
const launchScriptName = "launch.sh"

// stageLaunchCommand keeps an agent launch command out of tmux's bounded
// command message. The command carries the whole system prompt, instructions
// included, and shell quoting can multiply quote-heavy instructions fourfold, so
// it can pass the roughly 16 KB tmux accepts in one argument. The command goes
// to a private script in the session's runtime directory, and tmux gets the
// short command that runs it. Every agent launch stages (Start, Continue, the
// restart of an exited agent, handoff), so no launch depends on a size.
//
// The shell opens the script, unlinks it, then runs the command from the same
// directory and environment as an unstaged launch, so the agent receives the
// same argv, environment and working directory.
func stageLaunchCommand(dir, cmd string) (string, error) {
	script := "#!/bin/sh\ncommand -p unlink \"$0\" 2>/dev/null\n" + cmd + "\n"
	if err := state.WriteRuntimeFile(dir, launchScriptName, []byte(script)); err != nil {
		return "", fmt.Errorf("stage agent launch: %w", err)
	}
	return "exec /bin/sh " + config.ShellQuote(filepath.Join(dir, launchScriptName)), nil
}

// Dev sessions carry their creation label into pane CLIs, including workers.
// Production panes without an override create on the production server.
func (s *Service) setPaneCreationLabel(ctx context.Context, sessionID, recorded string) error {
	label := recorded
	if label == "questmaster" {
		var set bool
		label, set = os.LookupEnv("QUESTMASTER_TMUX_LABEL")
		if !set {
			return nil
		}
	}
	if err := tmux.ValidateNamedLabel(label); err != nil {
		return fmt.Errorf("invalid QUESTMASTER_TMUX_LABEL %q: %w", label, err)
	}
	return s.Client.SetEnvironment(ctx, sessionID, "QUESTMASTER_TMUX_LABEL", label)
}

// syncLaunchedPaneTitle puts the manifest's current title on the new pane. A
// rename may have committed after Continue read its launch snapshot but
// before the pane existed, so the title is read now, and
// WriteCommittedPaneTitle follows a rename that commits during the write.
func (s *Service) syncLaunchedPaneTitle(ctx context.Context, sessionID, pane string) error {
	m, err := s.Store.Read(sessionID)
	if err != nil {
		return fmt.Errorf("sync launched pane title: %w", err)
	}
	if m.Title == "" {
		return nil
	}
	if err := state.WriteCommittedPaneTitle(ctx, s.Store, s.Client, sessionID, pane, m.Title); err != nil {
		return fmt.Errorf("sync launched pane title: %w", err)
	}
	return nil
}

func launchRuntime(agents map[agent.Role]agent.Agent) agent.Runtime {
	if provider := agents[agent.RoleAgent]; provider != nil {
		return agent.SpecOf(provider.Name()).Runtime
	}
	return agent.Runtime{}
}

func (s *Service) refreshAppOwnedSessionEnvironment(ctx context.Context, sessionID string) error {
	if err := s.Client.UnsetEnvironment(ctx, sessionID, "QUESTMASTER_HOME"); err != nil {
		return err
	}
	// Propagate the resolved state root so hooks installed in the
	// agent's config dir know where to write state.json / state.jsonl.
	if root := state.StateRoot(); root != "" {
		if err := s.Client.SetEnvironment(ctx, sessionID, state.StateRootEnv, root); err != nil {
			return err
		}
	}
	for _, key := range []string{
		"QUESTMASTER_BIN",
		"QUESTMASTER_PATH_PREFIX",
		"QUESTMASTER_APP",
	} {
		if value := os.Getenv(key); value != "" {
			if err := s.Client.SetEnvironment(ctx, sessionID, key, value); err != nil {
				return err
			}
		}
	}
	return nil
}
