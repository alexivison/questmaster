//go:build linux || darwin

package serve

import (
	"time"

	"github.com/alexivison/questmaster/internal/sessionactivity"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tracker"
)

type toolTypicalDurationCache struct {
	loaded bool
	values map[state.ToolDurationKey]int64
}

func (s *Snapshotter) toolTypicalsForRunningTool(cache *toolTypicalDurationCache, running *state.RunningTool) map[state.ToolDurationKey]int64 {
	if running == nil || cache.loaded {
		return cache.values
	}
	cache.values, _ = state.LoadToolTypicalDurationsAt(s.StateRoot())
	cache.loaded = true
	return cache.values
}

// healthScoring is the clock and health settings a session's health score is
// computed with.
func (s *Snapshotter) healthScoring(now time.Time) state.HealthScoring {
	return state.HealthScoring{Now: now, Settings: state.ReadHealthSettings(s.StateRoot())}
}

func (s *Snapshotter) applySessionState(row *SessionSnapshot, ss *state.SessionState, observedAt time.Time, typicalCache *toolTypicalDurationCache) {
	if row == nil {
		return
	}
	row.PendingPrompt = s.pendingPrompt(row.ID, row.Status, row.SessionType)
	if ss == nil {
		return
	}
	row.Health = state.SessionHealthFromState(row.Agent, row.Health.CreatedAt, ss, s.healthScoring(observedAt))
	if row.Status != "active" {
		row.State = "stopped"
		row.ElapsedMS = 0
		row.ElapsedSince = nil
		row.LastChatAt = nil
		row.LastExchange = nil
		row.ActiveSubagents = 0
		stopped := sessionactivity.FromState(ss, "")
		row.Narration = stopped.Narration
		row.LastMessage = lastMessageRow(stopped)
		row.SpokenAt = timePtr(stopped.SpokenAt)
		row.ConversationAt = timePtr(stopped.ConversationAt)
		row.Compacting = nil
		row.PiProgress = ""
		row.Cast = nil
		row.LatestActivity = ""
		row.LastKind = ""
		return
	}
	result := sessionactivity.FromState(ss, row.Agent)
	typicals := s.toolTypicalsForRunningTool(typicalCache, result.RunningTool)
	row.LastChatAt = timePtr(result.LastChatAt)
	row.LastExchange = exchangeRow(result)
	row.ActiveSubagents = result.ActiveSubagents
	row.Narration = result.Narration
	row.LastMessage = lastMessageRow(result)
	row.SpokenAt = timePtr(result.SpokenAt)
	row.ConversationAt = timePtr(result.ConversationAt)
	row.Compacting = result.Compacting()
	row.PiProgress = result.PiProgress
	row.Cast = castSnapshot(result, row.Agent, typicals)
	if result.State != "" {
		row.State = result.State
	}
	if result.LastKind != "" || result.State == "unknown" {
		row.LastKind = result.LastKind
	}
	if result.Activity != "" || result.State == "unknown" {
		row.LatestActivity = result.Activity
	}
	elapsedSince := result.WorkingSince
	if elapsedSince.IsZero() {
		elapsedSince = result.LastEvent
	}
	row.ElapsedMS = elapsedMS(observedAt, elapsedSince)
	row.ElapsedSince = timePtr(elapsedSince)
}

func (s *Snapshotter) sessionSnapshots(rows []tracker.SessionRow, observedAt time.Time, artifacts []state.Artifact, prs []state.PullRequest) []SessionSnapshot {
	var typicalCache toolTypicalDurationCache
	var prScopes map[string]map[string]bool
	if len(prs) > 0 {
		prScopes = make(map[string]map[string]bool)
		for _, row := range rows {
			if row.SessionType == "master" {
				if prScopes[row.ID] == nil {
					prScopes[row.ID] = map[string]bool{}
				}
				prScopes[row.ID][row.ID] = true
			} else if row.SessionType == "worker" && row.ParentID != "" {
				if prScopes[row.ParentID] == nil {
					prScopes[row.ParentID] = map[string]bool{}
				}
				prScopes[row.ParentID][row.ID] = true
			}
		}
	}

	out := make([]SessionSnapshot, len(rows))
	root := s.StateRoot()
	scoring := s.healthScoring(observedAt)
	for i, row := range rows {
		ss, _ := state.LoadSessionStateAt(root, row.ID)
		var result sessionactivity.Result
		if row.Status == "active" {
			result = sessionactivity.FromState(ss, row.Agent)
		} else {
			stopped := sessionactivity.FromState(ss, "")
			result = sessionactivity.Result{State: "stopped", Narration: stopped.Narration, LastMessage: stopped.LastMessage, LastMessageAt: stopped.LastMessageAt, LastMessageFinal: stopped.LastMessageFinal, SpokenAt: stopped.SpokenAt, ConversationAt: stopped.ConversationAt}
		}
		var running *state.RunningTool
		if row.Status == "active" {
			running = result.RunningTool
		}
		typicals := s.toolTypicalsForRunningTool(&typicalCache, running)
		elapsedSince := result.WorkingSince
		if elapsedSince.IsZero() {
			elapsedSince = result.LastEvent
		}
		if row.Status != "active" {
			elapsedSince = time.Time{}
		}
		prRev := ""
		var prCounts *PullRequestCounts
		if len(prs) > 0 {
			scope := map[string]bool{row.ID: true}
			if row.SessionType == "master" {
				scope = prScopes[row.ID]
			}
			scoped := filterPullRequests(prs, scope)
			prRev = pullRequestsRevision(scoped)
			if row.SessionType == "master" {
				prCounts = countPullRequests(scoped)
			}
		}
		out[i] = SessionSnapshot{
			ID:                row.ID,
			Title:             row.Title,
			Status:            row.Status,
			State:             result.State,
			Health:            state.SessionHealthFromState(row.Agent, row.CreatedAt, ss, scoring),
			ElapsedMS:         elapsedMS(observedAt, elapsedSince),
			ElapsedSince:      timePtr(elapsedSince),
			LastChatAt:        timePtr(result.LastChatAt),
			LastExchange:      exchangeRow(result),
			ActiveSubagents:   result.ActiveSubagents,
			Narration:         result.Narration,
			LastMessage:       lastMessageRow(result),
			SpokenAt:          timePtr(result.SpokenAt),
			ConversationAt:    timePtr(result.ConversationAt),
			Compacting:        result.Compacting(),
			PiProgress:        result.PiProgress,
			PendingPrompt:     s.pendingPrompt(row.ID, row.Status, row.SessionType),
			Cast:              castSnapshot(result, row.Agent, typicals),
			LatestActivity:    result.Activity,
			LastKind:          result.LastKind,
			WorktreePath:      row.Cwd,
			Agent:             row.Agent,
			SessionType:       row.SessionType,
			ParentID:          row.ParentID,
			WorkerCount:       row.WorkerCount,
			PullRequestsRev:   prRev,
			PullRequestCounts: prCounts,
			Artifacts:         artifactSnapshots(state.FilterArtifacts(artifacts, state.ArtifactScopeSession, row.ID, "")),
			Repo: RepoSnapshot{
				Identity: row.RepoIdentity,
				Name:     row.RepoName,
				Color:    row.RepoColor,
			},
			DisplayColor: row.DisplayColor,
			Class:        row.Class,

			AgentRuntime: row.AgentRuntime,
		}
		if row.Status != "active" {
			out[i].Cast = nil
			out[i].LastChatAt = nil
			out[i].LastExchange = nil
			out[i].ActiveSubagents = 0
			out[i].Compacting = nil
		}
	}
	return out
}

func castSnapshot(result sessionactivity.Result, fallbackAgent string, typicals map[state.ToolDurationKey]int64) *CastSnapshot {
	if result.RunningTool == nil {
		return nil
	}
	agent := result.Agent
	if agent == "" {
		agent = fallbackAgent
	}
	typicalMS, ok := typicals[state.ToolDurationKey{Agent: agent, Tool: result.RunningTool.Tool, Command: result.RunningTool.Command}]
	if !ok {
		typicalMS = typicals[state.ToolDurationKey{Agent: agent, Tool: result.RunningTool.Tool}]
	}
	return &CastSnapshot{
		Tool:      result.RunningTool.Tool,
		StartedAt: result.RunningTool.StartedAt,
		TypicalMS: typicalMS,
	}
}

func elapsedMS(observedAt, since time.Time) int64 {
	if since.IsZero() || observedAt.Before(since) {
		return 0
	}
	return observedAt.Sub(since).Milliseconds()
}

func timePtr(t time.Time) *time.Time {
	if t.IsZero() {
		return nil
	}
	utc := t.UTC()
	return &utc
}

func lastMessageRow(result sessionactivity.Result) *LastMessageRow {
	if result.LastMessage == "" {
		return nil
	}
	return &LastMessageRow{Text: state.LastMessagePreview(result.LastMessage), At: result.LastMessageAt.UTC(), Final: result.LastMessageFinal}
}

func exchangeRow(result sessionactivity.Result) *ExchangeRow {
	if result.LastExchangeKind == "" || result.LastExchangeAt.IsZero() {
		return nil
	}
	return &ExchangeRow{Kind: result.LastExchangeKind, At: result.LastExchangeAt.UTC()}
}
