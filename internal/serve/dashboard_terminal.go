package serve

import "context"

// mutateDashboardTerminal returns the route to the Battle Report's own tmux session,
// creating the session in cwd when it is not there. Re-exec'd, as start is.
func (s *Server) mutateDashboardTerminal(ctx context.Context, payload mutationPayload) (any, error) {
	cwd, err := requiredValue("cwd", payload.Cwd)
	if err != nil {
		return nil, err
	}
	return s.runCommandJSON(ctx, []string{"tmux", "dashboard-shell", "--cwd", cwd}, nil)
}
