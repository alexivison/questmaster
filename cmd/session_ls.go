package cmd

import (
	"fmt"
	"time"

	"github.com/alexivison/questmaster/internal/sessionactivity"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/tracker"
	"github.com/spf13/cobra"
)

// sessionLsRow is one session in `session ls`, live or stopped.
type sessionLsRow struct {
	SessionID     string `json:"session_id"`
	Title         string `json:"title"`
	SessionType   string `json:"session_type"`
	ParentSession string `json:"parent_session,omitempty"`
	Agent         string `json:"agent,omitempty"`
	Cwd           string `json:"cwd,omitempty"`
	Live          bool   `json:"live"`
	Active        bool   `json:"active"`
	LastChangeMS  int64  `json:"last_change_ms,omitempty"`
}

func newSessionLsCmd(store *state.Store, client *tmux.Client, router *tmuxroute.Router, routerErr error) *cobra.Command {
	var liveOnly bool
	cmd := &cobra.Command{
		Use:     "ls",
		Aliases: []string{"list"},
		Short:   "List sessions, live ones first in tracker order (JSON array)",
		Long: `List questmaster sessions as a JSON array in tracker order. Each row has
session_id, title, session_type, parent_session (a worker's master), agent,
cwd, live and active. A stopped session has live=false and can be resumed with
"session continue". Use --live to leave stopped sessions out.

active is true while a live session's agent is working, so a status bar or
script can tell busy sessions from idle ones. last_change_ms is when that
work last changed, in Unix milliseconds.`,
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			if routerErr != nil {
				return fmt.Errorf("tmux router: %w", routerErr)
			}
			rows, err := collectSessionRows(store, client, router, liveOnly)
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), rows)
		},
	}
	cmd.Flags().BoolVar(&liveOnly, "live", false, "list only live sessions")
	return cmd
}

func collectSessionRows(store *state.Store, client *tmux.Client, router *tmuxroute.Router, liveOnly bool) ([]sessionLsRow, error) {
	if router == nil {
		return nil, fmt.Errorf("tmux router is required for session ls")
	}
	snapshot, err := tracker.NewLiveSessionFetcher(client, store, state.NewProjectResolver(), router)(tracker.SessionInfo{})
	if err != nil {
		return nil, err
	}
	observedAt := snapshot.ObservedAt
	if observedAt.IsZero() {
		observedAt = time.Now()
	}

	observations := make([]sessionactivity.Observation, 0, len(snapshot.Sessions))
	for _, row := range snapshot.Sessions {
		if row.Status != "active" {
			continue
		}
		observations = append(observations, sessionactivity.Observation{
			Key:       sessionactivity.AgentKey(row.ID),
			SessionID: row.ID,
			Agent:     row.Agent,
			Enabled:   true,
		})
	}
	results := sessionactivity.Evaluate(observations)

	// Live sessions first, each group in tracker order.
	rows := make([]sessionLsRow, 0, len(snapshot.Sessions))
	for _, wantLive := range []bool{true, false} {
		if liveOnly && !wantLive {
			continue
		}
		for _, row := range snapshot.Sessions {
			live := row.Status == "active"
			if live != wantLive {
				continue
			}
			out := sessionLsRow{
				SessionID:     row.ID,
				Title:         row.Title,
				SessionType:   row.SessionType,
				ParentSession: row.ParentID,
				Agent:         row.Agent,
				Cwd:           row.Cwd,
				Live:          live,
			}
			if live {
				result := results[sessionactivity.AgentKey(row.ID)]
				out.Active = result.State == "working"
				if out.Active && !result.LastEvent.IsZero() {
					out.LastChangeMS = result.LastEvent.UnixMilli()
				} else if out.Active {
					out.LastChangeMS = observedAt.UnixMilli()
				}
			}
			rows = append(rows, out)
		}
	}
	return rows, nil
}
