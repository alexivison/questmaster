package session

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strconv"
	"strings"

	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

// DashboardShellResult is the route to the Battle Report's own tmux session.
type DashboardShellResult struct {
	SessionID   string   `json:"session_id"`
	Server      string   `json:"server"`
	ConfigFiles []string `json:"config_files"`
	Live        bool     `json:"live"`
	CreatedUnix int64    `json:"created_unix"`
	Created     bool     `json:"created"`
}

// EnsureDashboardShell returns the Battle Report's tmux session on the creation server,
// creating it in cwd when it is not there. The session has no manifest: the tracker, the
// daemon's jobs and prune never see it. It carries no QUESTMASTER_SESSION, so qm and the
// agent hooks run in it as in any plain terminal.
func (s *Service) EnsureDashboardShell(ctx context.Context, cwd string) (DashboardShellResult, error) {
	handle, err := s.router().Creation()
	if err != nil {
		return DashboardShellResult{}, err
	}
	s = s.onHandle(handle)
	name := tmux.DashboardShellName(handle.Label())
	if err := s.prepareCreation(ctx, handle); err != nil {
		return DashboardShellResult{}, err
	}
	exists, err := s.sessionListed(ctx, name)
	if err != nil {
		return DashboardShellResult{}, err
	}
	created := false
	if !exists {
		if created, err = s.createDashboardShell(ctx, handle, name, cwd); err != nil {
			return DashboardShellResult{}, err
		}
	}

	out, err := s.Client.RunBatch(ctx, []string{"display-message", "-p", "-t", tmux.SessionTarget(name), "-F", "#{session_created}"})
	if err != nil {
		return DashboardShellResult{}, fmt.Errorf("read Battle Report session creation time: %w", err)
	}
	createdUnix, err := strconv.ParseInt(strings.TrimSpace(out), 10, 64)
	if err != nil {
		return DashboardShellResult{}, fmt.Errorf("invalid Battle Report session creation time %q: %w", out, err)
	}
	return DashboardShellResult{
		SessionID: name, Server: handle.Label(), ConfigFiles: handle.ConfigFiles(),
		Live: true, CreatedUnix: createdUnix, Created: created,
	}, nil
}

// sessionListed reports whether name is on the server; a server that is not running has none.
func (s *Service) sessionListed(ctx context.Context, name string) (bool, error) {
	names, present, err := s.Client.ListSessionsStatus(ctx)
	if err != nil {
		return false, fmt.Errorf("find Battle Report tmux session: %w", err)
	}
	return present && slices.Contains(names, name), nil
}

// createDashboardShell makes the session and starts a login shell in it. created is false
// when another caller made it first; a session that cannot be set up is killed.
func (s *Service) createDashboardShell(ctx context.Context, handle tmuxroute.Handle, name, cwd string) (bool, error) {
	pane, err := s.Client.NewSession(ctx, name, "", cwd)
	if err != nil {
		if exists, listErr := s.sessionListed(ctx, name); listErr == nil && exists {
			return false, nil
		}
		return false, fmt.Errorf("create Battle Report tmux session: %w", err)
	}
	setup := func() error {
		if err := s.verifyCreationOwnership(ctx, handle); err != nil {
			return err
		}
		if err := s.Client.SetEnvironment(ctx, name, "QUESTMASTER_TMUX_SERVER", handle.Label()); err != nil {
			return err
		}
		if err := s.setPaneCreationLabel(ctx, name, handle.Label()); err != nil {
			return err
		}
		if err := s.refreshAppOwnedSessionEnvironment(ctx, name); err != nil {
			return err
		}
		return s.Client.RespawnPane(ctx, pane, cwd, loginShellCommand())
	}
	if err := setup(); err != nil {
		cleanupCtx, cancel := rollbackContext(ctx)
		defer cancel()
		return false, errors.Join(fmt.Errorf("set up Battle Report tmux session: %w", err), s.Client.KillSession(cleanupCtx, name))
	}
	return true, nil
}
