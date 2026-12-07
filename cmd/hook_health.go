package cmd

import (
	"encoding/json"
	"fmt"
	"io"
	"math"
	"time"

	"github.com/alexivison/questmaster/internal/sessionsize"
	"github.com/alexivison/questmaster/internal/state"
)

type healthObservation struct {
	agent        string
	conversation string
	launchID     string
	at           time.Time
	started      bool
	compacted    bool
	automatic    bool
	// tokensBefore is the context size the harness says a compaction summarised
	// (Pi reports it); zero when it does not.
	tokensBefore int64
	sampleUsage  bool
	usage        state.ContextUsage
	// transcript is the agent's transcript file, read for the conversation's
	// size. sampleOnly leaves the conversation and its start untouched: the
	// hook only measures a conversation Questmaster already observes.
	transcript string
	sampleOnly bool
}

// apply runs under the session state lock. A start or a hook from a newly
// fenced launch may replace the native conversation. A same-ID resume keeps
// measurements made before the process restarted.
func (o healthObservation) apply(ss *state.SessionState) bool {
	id := state.SanitizeResumeID(o.conversation)
	if id == "" {
		return false
	}
	current := &ss.Health
	previous := *current
	if current.Agent != o.agent || current.ID != id {
		if o.sampleOnly {
			return false
		}
		newLaunch := !o.compacted && o.launchID != "" && o.launchID != current.LaunchID
		if current.ID != "" && ((!o.started && !newLaunch) || overtaken(o.at, current.ObservedSince)) {
			return false
		}
		*current = state.ConversationState{
			Agent: o.agent, ID: id,
			ConversationHealth: state.ConversationHealth{ObservedSince: o.at},
		}
	}
	current.LaunchID = o.launchID
	if o.started && !overtaken(o.at, current.LastStartedAt) {
		current.LastStartedAt = o.at
	}
	if o.transcript != "" {
		sessionsize.Update(o.agent, o.transcript, current)
	}
	if o.compacted {
		current.NoteCompaction(o.compactionSize(current))
		// The next request supplies the size of the compacted context.
		current.Size.ContextTokens = 0
		if !overtaken(o.at, current.LastCompactionAt) {
			current.LastCompactionAt = o.at
		}
		if !overtaken(o.at, current.ContextUsage.ObservedAt) {
			current.ContextUsage = state.ContextUsage{}
		}
		if o.automatic {
			current.AutomaticCompactions++
			if !overtaken(o.at, current.LastAutomaticCompactionAt) {
				current.LastAutomaticCompactionAt = o.at
			}
		}
	}
	if o.sampleUsage && !overtaken(o.at, current.LastCompactionAt) && !overtaken(o.at, current.ContextUsage.ObservedAt) {
		current.ContextUsage = o.usage
	}
	return *current != previous
}

// compactionSize is the size of the context a compaction summarised, in order:
// what the harness reports (Claude's compact_boundary preTokens, Pi's
// tokensBefore), else the last context size recorded before the compaction (the
// latest transcript request, or Pi's sample), else 0, which scores as one full
// context. It runs before the compaction clears the record.
func (o healthObservation) compactionSize(current *state.ConversationState) int64 {
	if o.agent == "claude" && o.transcript != "" {
		// Reads the transcript's tail. A boundary already counted belongs to the
		// previous compaction, so the new one's is not written yet.
		if boundary, ok := sessionsize.LastCompactBoundary(o.transcript); ok && boundary.ID != current.Transcript.CompactBoundary {
			current.Transcript.CompactBoundary = boundary.ID
			if boundary.PreTokens > 0 {
				return boundary.PreTokens
			}
		}
	}
	if o.tokensBefore > 0 {
		return o.tokensBefore
	}
	if current.Size.ContextTokens > 0 {
		return current.Size.ContextTokens
	}
	return current.ContextUsage.Tokens
}

func (o healthObservation) with(mutate func(*state.SessionState) bool) func(*state.SessionState) bool {
	if o.conversation == "" {
		return mutate
	}
	return func(ss *state.SessionState) bool {
		changed := mutate(ss)
		return o.apply(ss) || changed
	}
}

func nativeConversationObservation(opts hookOptions, source, id, subagentID, transcript string, at time.Time) healthObservation {
	started := opts.action == "starting" && !sessionStartIsCompaction(source)
	if subagentID != "" {
		return healthObservation{}
	}
	if !started && opts.action != "working" {
		if transcript == "" {
			return healthObservation{}
		}
		return healthObservation{agent: opts.agent, conversation: id, at: at, transcript: transcript, sampleOnly: true}
	}
	return healthObservation{agent: opts.agent, conversation: id, launchID: opts.launchID, at: at, started: started, transcript: transcript}
}

func handlePostCompact(r *HookRunner, sessionID string, opts hookOptions, stderr io.Writer) {
	var payload struct {
		SessionID      string `json:"session_id"`
		AgentID        string `json:"agent_id"`
		Trigger        string `json:"trigger"`
		TranscriptPath string `json:"transcript_path"`
	}
	if err := json.Unmarshal(opts.stdin, &payload); err != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: decode PostCompact: %v\n", opts.agent, err)
		return
	}
	if payload.AgentID != "" || state.SanitizeResumeID(payload.SessionID) == "" {
		return
	}
	now := r.Now().UTC()
	observation := healthObservation{
		agent: opts.agent, conversation: payload.SessionID, launchID: opts.launchID, at: now,
		compacted: true, automatic: payload.Trigger == "auto", transcript: payload.TranscriptPath,
	}
	event := &state.StateEvent{Ts: now, Agent: opts.agent, Role: "agent", Action: opts.action, Kind: "PostCompact"}
	appendErr, updateErr := r.updateAndLog(opts.ctx, sessionID, event, observation.apply)
	if appendErr != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: append PostCompact: %v\n", opts.agent, appendErr)
	}
	if updateErr != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: record PostCompact: %v\n", opts.agent, updateErr)
	}
}

func piContextUsage(value interface{}, at time.Time) state.ContextUsage {
	payload, _ := value.(map[string]interface{})
	tokens, tokensOK := payload["tokens"].(float64)
	window, windowOK := payload["context_window"].(float64)
	const maxExactInteger = 1<<53 - 1
	if !tokensOK || !windowOK || tokens < 0 || tokens > maxExactInteger || tokens != math.Trunc(tokens) ||
		window < 1 || window > maxExactInteger || window != math.Trunc(window) {
		return state.ContextUsage{}
	}
	return state.ContextUsage{Tokens: int64(tokens), Window: int64(window), ObservedAt: at}
}
