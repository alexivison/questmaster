package cmd

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/pendingprompt"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/workerfeed"
	"github.com/spf13/cobra"
)

// HookRunner is the dependency surface used by the hook subcommand. It
// exists for testability: tests can substitute fakes for the file-system
// side effects without touching real disks. Production wiring goes
// through the default implementation backed by internal/state.
type HookRunner struct {
	// Now returns the current time; tests override for deterministic
	// LastEvent fields.
	Now func() time.Time

	// Store reads and updates session manifests. Hook handlers use it to
	// capture agent-native resume IDs as they appear.
	Store hookManifestStore

	// TmuxClient writes captured IDs into the tmux session environment.
	TmuxClient        hookTmuxEnvironmentSetter
	initialTmuxClient hookTmuxEnvironmentSetter
	TmuxRouter        *tmuxroute.Router
	TmuxRouteErr      error

	// LoadTranscriptTail returns up to ~64 KiB from the end of a Claude
	// transcript_path file. Returns (nil, nil) if the file is missing or
	// unreadable; Stop hooks must remain best-effort when transcripts lag.
	LoadTranscriptTail func(path string) ([]byte, error)

	// LoadState reads the latest session state before bounded rollout reads.
	LoadState func(sessionID string) (*state.SessionState, error)

	// UpdateAndLog folds the event append and the state.json
	// read-modify-write into a single flock-guarded critical section: it
	// always appends ev, then conditionally writes state.json when mutate
	// returns true, so a hook takes one lock per event.
	// A deadline on ctx bounds the wait for that lock. Nil writes nothing.
	UpdateAndLog func(ctx context.Context, sessionID string, ev *state.StateEvent, mutate func(*state.SessionState) bool, extraEvents func(*state.StateEvent) []*state.StateEvent) error

	// RecordConversation appends one entry to a session's conversation (the user's
	// prompt or the agent's final reply of a turn) and moves its change signal. Nil
	// records nothing. See hook_conversation.go.
	RecordConversation func(ctx context.Context, sessionID string, entry state.ConversationEntry) error

	// ResolveConversation writes the receipts (taken, withdrawn) of user entries that were
	// queued behind a running turn. Nil resolves nothing. See hook_conversation_receipts.go.
	ResolveConversation func(ctx context.Context, sessionID string, resolutions []state.ConversationResolution) error

	// ClearConversation forgets the queued user entries a session waits for (its conversation
	// ended). Nil clears nothing.
	ClearConversation func(ctx context.Context, sessionID string) error

	// UpdateAndLogEvents applies and logs a group of related hook events under
	// one state lock.
	UpdateAndLogEvents func(ctx context.Context, sessionID string, events []*state.StateEvent, mutate func(*state.SessionState) bool) error

	RecordToolDuration func(ctx context.Context, agent, tool, command string, duration time.Duration) error

	// LogHookError appends one line to the session's hook-errors.log. runHook
	// sends every handler error there as well as to stderr, which agents
	// discard.
	LogHookError func(sessionID, text string) error

	// EndPrompts ends the session's open prompts that ends reports. Nil ends
	// nothing. See hook_prompt.go.
	EndPrompts func(ctx context.Context, sessionID string, ends func(pendingprompt.Prompt, pendingprompt.Match) bool) error
}

type completedTool struct {
	tool           string
	command        string
	duration       time.Duration
	waitedForInput bool
}

type hookManifestStore interface {
	Read(sessionID string) (state.Manifest, error)
	Update(sessionID string, fn func(*state.Manifest)) error
}

type hookTmuxEnvironmentSetter interface {
	SetEnvironment(ctx context.Context, session, key, value string) error
	SetPaneOption(ctx context.Context, target, key, value string) error
	ResolveRole(ctx context.Context, sessionID, role string, preferredWindow int) (string, error)
	SetManagedPaneTitle(ctx context.Context, target, title string) error
}

// defaultHookRunner wires HookRunner to the real internal/state package.
func defaultHookRunner() *HookRunner {
	store := state.OpenStore(state.StateRoot())
	client := newDaemonTmuxClient(store.Root())
	runner := newHookRunner(store, client)
	runner.initialTmuxClient = client
	runner.TmuxRouter, runner.TmuxRouteErr = tmuxroute.NewProduction(store, client)
	return runner
}

func newHookRunner(store hookManifestStore, client hookTmuxEnvironmentSetter) *HookRunner {
	return &HookRunner{
		Now:                time.Now,
		Store:              store,
		TmuxClient:         client,
		LoadTranscriptTail: loadTranscriptTail,
		LoadState:          state.LoadSessionState,
		UpdateAndLog:       state.UpdateAndLogWithEvents,
		UpdateAndLogEvents: state.UpdateAndLogBatch,
		RecordConversation: state.RecordConversation,
		ResolveConversation: func(ctx context.Context, sessionID string, resolutions []state.ConversationResolution) error {
			return state.ResolveConversationQueued(ctx, state.StateRoot(), sessionID, resolutions)
		},
		ClearConversation: func(ctx context.Context, sessionID string) error {
			return state.ClearConversationQueued(ctx, state.StateRoot(), sessionID)
		},
		RecordToolDuration: func(ctx context.Context, agent, tool, command string, duration time.Duration) error {
			return state.RecordToolDurationAt(ctx, state.StateRoot(), agent, tool, command, duration)
		},
		LogHookError: state.AppendHookError,
		EndPrompts: func(ctx context.Context, sessionID string, ends func(pendingprompt.Prompt, pendingprompt.Match) bool) error {
			return pendingprompt.End(ctx, state.StateRoot(), sessionID, ends)
		},
	}
}

func (r *HookRunner) recordToolDuration(ctx context.Context, agent string, completed *completedTool, stderr io.Writer) {
	if completed == nil || completed.waitedForInput || r.RecordToolDuration == nil || completed.duration <= 0 {
		return
	}
	if err := r.RecordToolDuration(ctx, agent, completed.tool, completed.command, completed.duration); err != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: record tool duration: %v\n", agent, err)
	}
}

func toolCommandKey(agentName, tool string, input interface{}) string {
	name := strings.TrimSpace(tool)
	shellTool := false
	switch agent.SpecOf(agentName).Runtime.Hook {
	case agent.HookClaude:
		shellTool = name == "Bash"
	case agent.HookCodex:
		shellTool = name == "Bash" || name == "shell" || name == "exec_command"
	case agent.HookPi:
		shellTool = name == "bash" || name == "shell" || name == "sh"
	}
	if !shellTool {
		return ""
	}
	return state.NormalizeToolCommand(toolCommandFromInput(input))
}

func toolCommandFromInput(input interface{}) string {
	if command, ok := input.(string); ok {
		return command
	}
	args, ok := input.(map[string]interface{})
	if !ok {
		return ""
	}
	for _, key := range []string{"command", "cmd"} {
		if value, ok := args[key].(string); ok {
			return value
		}
	}
	return ""
}

// updateAndLog records one hook event through UpdateAndLog, which appends it
// (split into several lines when its chat entries make it long) and writes
// state.json when mutate returns true, under one lock.
func (r *HookRunner) updateAndLog(ctx context.Context, sessionID string, ev *state.StateEvent, mutate func(*state.SessionState) bool) error {
	mutate = trackCompaction(ev, trackWorkerAttention(ev, mutate))
	if r.UpdateAndLog == nil {
		return nil
	}
	return r.UpdateAndLog(ctx, sessionID, ev, mutate, splitChatEvent)
}

// trackWorkerAttention maintains the alert tokens under the same lock as the hook.
// All harnesses pass through here, including each individual event in a Pi batch.
func trackWorkerAttention(ev *state.StateEvent, mutate func(*state.SessionState) bool) func(*state.SessionState) bool {
	if ev.Action == "compacted" || ev.Action == "compacting" {
		return mutate
	}
	return func(ss *state.SessionState) bool {
		previous := ss.Panes["agent"]
		// Read before mutate, which edits the sub-agent map previous shares.
		hadWork := previous.WorkRunning()
		changed := mutate(ss)
		pane, ok := ss.Panes["agent"]
		if !ok {
			return changed
		}
		if startsTurn(ev.Agent, ev.Action) && pane.State == "working" {
			if launchID := os.Getenv(state.AgentLaunchEnv); launchID != "" && ss.HandoffTurn != launchID {
				ss.HandoffTurn = launchID
				changed = true
			}
		}
		if !pane.HasBlockedEpisode() {
			pane.BlockedSince, pane.BlockedAlerted = time.Time{}, false
		} else if !previous.HasBlockedEpisode() || previous.BlockedSince.IsZero() {
			pane.BlockedSince = ev.Ts
			if pane.BlockedSince.IsZero() {
				pane.BlockedSince = pane.LastEvent
			}
			pane.BlockedAlerted = false
		} else {
			pane.BlockedSince, pane.BlockedAlerted = previous.BlockedSince, previous.BlockedAlerted
		}
		trackWorkActivity(ev, previous, &pane, changed)
		trackTurnEnd(ev, hadWork, &pane)
		pane.ClearEndedThinking()
		ss.Panes["agent"] = pane
		return changed || !pane.LastThinkingAt.Equal(previous.LastThinkingAt) ||
			!pane.TurnEndedAt.Equal(previous.TurnEndedAt) || !pane.WorkEndedAt.Equal(previous.WorkEndedAt) ||
			!pane.DiedAt.Equal(previous.DiedAt) ||
			!pane.BlockedSince.Equal(previous.BlockedSince) || pane.BlockedAlerted != previous.BlockedAlerted ||
			!pane.LastWorkActivity.Equal(previous.LastWorkActivity) || pane.InactivityAlerted != previous.InactivityAlerted
	}
}

// startsTurn reports whether action is how agentName's protocol says a turn
// began.
func startsTurn(agentName, action string) bool {
	switch agent.SpecOf(agentName).Runtime.Hook {
	case agent.HookClaude, agent.HookCodex:
		return action == "working"
	case agent.HookPi:
		return action == "agent_start"
	}
	return false
}

// trackTurnEnd records when the agent's own turn ended and when the last work it
// left running did, for the alert about a worker that finished without reporting.
// A row that is running again, or that its harness's exit hook stopped, is not a
// dead one.
func trackTurnEnd(ev *state.StateEvent, hadWork bool, pane *state.PaneState) {
	switch ev.Action {
	case "done", "interrupted", "agent_settled":
		if ev.AgentID == "" && ev.Fields["overtaken"] != true {
			pane.TurnEndedAt = ev.Ts
			pane.TurnInterrupted = ev.Action == "interrupted" || ev.Fields["aborted"] == true
		}
	}
	if hadWork && !pane.WorkRunning() {
		pane.WorkEndedAt = ev.Ts
	}
	if pane.State != "stopped" || ev.Action == "stopped" || ev.Action == "session_shutdown" {
		pane.DiedAt = time.Time{}
	}
}

func trackWorkActivity(ev *state.StateEvent, previous state.PaneState, pane *state.PaneState, changed bool) {
	if pane.State != "working" || pane.HasBlockedEpisode() {
		pane.LastWorkActivity, pane.InactivityAlerted = time.Time{}, false
		return
	}
	last := previous.WorkActivityAt()
	if previous.State != "working" || previous.HasBlockedEpisode() || hookReportedWork(ev, pane.LastEvent, changed) {
		if ev.Ts.Equal(last) || overtaken(ev.Ts, last) {
			return
		}
		pane.LastWorkActivity, pane.InactivityAlerted = ev.Ts, false
	} else if changed && pane.LastWorkActivity.IsZero() {
		// Preserve the legacy timestamp when a status-only hook rewrites LastEvent.
		pane.LastWorkActivity = last
	}
}

func hookReportedWork(ev *state.StateEvent, lastEvent time.Time, changed bool) bool {
	if ev.Fields["overtaken"] == true {
		return false
	}
	switch ev.Action {
	case "progress", "say", "subagent_start", "subagent_stop":
		return changed
	case "turn_end":
		return lastEvent.Equal(ev.Ts)
	default:
		return ev.State == "working" && lastEvent.Equal(ev.Ts)
	}
}

const maxHookChatEventLineBytes = 64 * 1024

func splitChatEvent(event *state.StateEvent) []*state.StateEvent {
	entries, ok := event.Fields["chat_entries"].([]interface{})
	if !ok || len(entries) < 2 {
		return nil
	}
	encoded, err := json.Marshal(event)
	if err != nil || len(encoded)+1 <= maxHookChatEventLineBytes {
		return nil
	}

	original := *event
	originalFields := maps.Clone(event.Fields)
	empty := original
	empty.Fields = maps.Clone(originalFields)
	empty.Fields["chat_entries"] = []interface{}{}
	base, err := json.Marshal(empty)
	if err != nil {
		return nil
	}
	var chunks [][]interface{}
	chunk := make([]interface{}, 0, len(entries))
	chunkBytes := len(base) + 1
	for _, entry := range entries {
		entryJSON, err := json.Marshal(entry)
		if err != nil {
			return nil
		}
		entryBytes := len(entryJSON)
		if len(chunk) > 0 {
			entryBytes++
		}
		if chunkBytes+entryBytes > maxHookChatEventLineBytes && len(chunk) > 0 {
			chunks = append(chunks, chunk)
			chunk = make([]interface{}, 0, len(entries)-len(chunks))
			chunkBytes = len(base) + 1
			entryBytes = len(entryJSON)
		}
		if chunkBytes+entryBytes > maxHookChatEventLineBytes {
			return nil
		}
		chunk = append(chunk, entry)
		chunkBytes += entryBytes
	}
	if len(chunk) > 0 {
		chunks = append(chunks, chunk)
	}
	if len(chunks) < 2 {
		return nil
	}
	makeEvent := func(entries []interface{}) *state.StateEvent {
		copy := original
		copy.Fields = maps.Clone(originalFields)
		copy.Fields["chat_entries"] = entries
		return &copy
	}
	*event = *makeEvent(chunks[0])
	result := make([]*state.StateEvent, 0, len(chunks)-1)
	for _, entries := range chunks[1:] {
		result = append(result, makeEvent(entries))
	}
	return result
}

func (r *HookRunner) updateAndLogEvents(ctx context.Context, sessionID string, events []*state.StateEvent, mutate func(*state.SessionState) bool) error {
	if r.UpdateAndLogEvents == nil {
		return nil
	}
	return r.UpdateAndLogEvents(ctx, sessionID, events, mutate)
}

// hookOptions holds parsed CLI inputs.
type hookOptions struct {
	ctx      context.Context
	agent    string
	action   string
	session  string
	launchID string
	stdin    []byte
	stdinErr error
	// cwd is the session's working directory, from its manifest.
	cwd string
}

// newHookCmd builds `questmaster hook <agent> <action>`. The tmux/state
// args mirror other subcommand factories for consistency; this hot path
// must never call methods that scan the state root (e.g. DiscoverSessions).
func newHookCmd(store *state.Store, client *tmux.Client, router *tmuxroute.Router) *cobra.Command {
	var sessionFlag string
	cmd := &cobra.Command{
		Use:    "hook <agent> <action>",
		Hidden: true,
		Short:  "Internal: process an agent hook event (called by installed shell scripts)",
		Long: "questmaster hook is the entry point for agent-native hooks. It is\n" +
			"invoked by the small shell scripts written by `questmaster hooks install`\n" +
			"and writes the per-session state.json / state.jsonl.\n\n" +
			"Hook failures must never propagate to the agent: this command always\n" +
			"exits 0 (any internal error is logged to stderr).",
		Args:          cobra.ExactArgs(2),
		SilenceErrors: true,
		SilenceUsage:  true,
		RunE: func(cmd *cobra.Command, args []string) error {
			opts := hookOptions{ctx: cmd.Context(), agent: args[0], action: args[1], session: sessionFlag}
			opts.stdin, opts.stdinErr = readStdinNonBlocking(cmd.InOrStdin())
			runner := newHookRunner(store, client)
			runner.initialTmuxClient = client
			runner.TmuxRouter = router
			runHook(runner, opts, cmd.ErrOrStderr())
			return nil
		},
	}
	cmd.Flags().StringVar(&sessionFlag, "session", "", "session ID (defaults to $QUESTMASTER_SESSION)")
	return cmd
}

// hookDeadline bounds one hook invocation. The wait for the state lock and
// every tmux call share it, so a stuck lock holder or tmux server costs the
// agent at most this long. It stays under the 1 s the Pi extension used to
// allow a hook before killing it. The manifest lock is not bounded by it.
const hookDeadline = 800 * time.Millisecond

// runHook is the testable core. It never returns an error; all failures
// are logged to stderr and, when the session directory exists, its
// hook-errors.log; they are otherwise swallowed so installed shell scripts
// can run this binary with no agent-visible side effect.
func runHook(r *HookRunner, opts hookOptions, stderr io.Writer) {
	if opts.ctx == nil {
		opts.ctx = context.Background()
	}
	ctx, cancel := context.WithTimeout(opts.ctx, hookDeadline)
	defer cancel()
	opts.ctx = ctx
	id := opts.session
	if id == "" {
		id = state.SessionIDFromEnv()
	}
	validID := state.IsValidSessionID(id)
	if validID && r.LogHookError != nil {
		tag := opts.agent + "/" + opts.action + " "
		stderr = hookErrorWriter{stderr: stderr, log: func(text string) { _ = r.LogHookError(id, tag+text) }}
	}
	if opts.stdinErr != nil {
		fmt.Fprintf(stderr, "questmaster hook: read stdin: %v\n", opts.stdinErr)
		return
	}
	if !validID {
		if id != "" {
			fmt.Fprintf(stderr, "questmaster hook: invalid QUESTMASTER_SESSION %q\n", id)
		}
		return
	}
	run := func() error {
		runHookAction(r, opts, id, stderr)
		return nil
	}
	if store, ok := r.Store.(*state.Store); ok {
		manifest, err := store.Read(id)
		if err == nil {
			if err := store.WithHandoffLock(ctx, manifest.HandoffMasterID(), false, run); err != nil {
				fmt.Fprintf(stderr, "questmaster hook: %v\n", err)
			}
			return
		}
	}
	_ = run()
}

func runHookAction(r *HookRunner, opts hookOptions, id string, stderr io.Writer) {
	if r.Store != nil && (r.TmuxRouter != nil || r.TmuxRouteErr != nil) {
		manifest, err := r.Store.Read(id)
		if err == nil {
			origin := os.Getenv("QUESTMASTER_TMUX_SERVER")
			recorded := string(manifest.TmuxServer)
			if err := tmux.ValidateNamedLabel(origin); err != nil {
				fmt.Fprintf(stderr, "questmaster hook: invalid tmux origin: %v\n", err)
				return
			}
			if origin != recorded {
				fmt.Fprintf(stderr, "questmaster hook: stale tmux origin %.32q for %s (recorded %.32q)\n", origin, id, recorded)
				return
			}
			if r.TmuxRouteErr != nil {
				fmt.Fprintf(stderr, "questmaster hook: route: %v\n", r.TmuxRouteErr)
				return
			}
			if r.TmuxRouteErr == nil && r.TmuxRouter != nil && r.TmuxClient == r.initialTmuxClient {
				handle, err := r.TmuxRouter.Route(manifest)
				if err != nil {
					fmt.Fprintf(stderr, "questmaster hook: route %s: %v\n", id, err)
					return
				} else {
					r.TmuxClient = handle.Client()
				}
			}
		}
	}
	// A final hook can arrive after deletion has removed the manifest and state.
	// Do not recreate the deleted session just to record that late event.
	if r.Store != nil {
		manifest, err := r.Store.Read(id)
		if errors.Is(err, os.ErrNotExist) {
			return
		}
		if err == nil && manifest.AgentLaunchID != "" && manifest.AgentLaunchID != os.Getenv(state.AgentLaunchEnv) {
			return
		}
		if err == nil {
			opts.launchID = manifest.AgentLaunchID
			opts.cwd = manifest.Cwd
		}
		// Child harnesses inherit QUESTMASTER_SESSION. Their hooks must not
		// overwrite the managed agent's state or enter its worker feed. An
		// adopted shell still permits agent succession in its recorded pane.
		if err == nil && len(manifest.Agents) > 0 && !manifestTracksAgent(manifest, opts.agent) {
			adoptedPane, adoptionManaged := manifestAdoptedPane(manifest)
			pane := os.Getenv("TMUX_PANE")
			if !adoptionManaged || pane == "" || pane != adoptedPane {
				return
			}
		}
	}

	switch agent.SpecOf(opts.agent).Runtime.Hook {
	case agent.HookClaude:
		handleClaude(r, id, opts, stderr)
	case agent.HookCodex:
		handleCodex(r, id, opts, stderr)
	case agent.HookPi:
		handlePi(r, id, opts, stderr)
	default:
		fmt.Fprintf(stderr, "questmaster hook: unknown agent %q\n", opts.agent)
	}
}

// hookErrorWriter writes each handler error to stderr and appends it to the
// session's hook-errors.log, since agents discard a hook's stderr. Handlers
// write one line per Fprintf, so each write is one log line.
type hookErrorWriter struct {
	stderr io.Writer
	log    func(text string)
}

func (w hookErrorWriter) Write(p []byte) (int, error) {
	w.log(string(p))
	return w.stderr.Write(p)
}

// hookReorderWindow is how far behind the pane's last event a hook may have
// started and still count as overtaken by a newer hook. A hook reads its
// clock before it waits for the state lock, and that wait ends at
// hookDeadline, so a wider gap means the wall clock stepped back. Treating
// that as reordering would freeze the pane until the clock caught up.
const hookReorderWindow = 10 * time.Second

// overtaken reports whether a hook that started at startedAt reached the
// state lock after a newer hook had already moved the pane to lastEvent.
// Claude and Codex payloads carry no emission time, so a hook's start is its
// emission time. Pi stamps its events and runs one hook at a time, so
// LastEvent uses hook start order for Pi too.
//
// An overtaken event is still logged, marked "overtaken". It must not move
// the plate back: an overtaken session or turn boundary changes nothing in
// the pane (it would reset the newer turn), and any other overtaken event
// keeps its own records, a running tool or a chat line, but leaves State,
// Activity, Tool, LastKind, LastEvent and Seq to the newer event.
func overtaken(startedAt, lastEvent time.Time) bool {
	behind := lastEvent.Sub(startedAt)
	return behind > 0 && behind <= hookReorderWindow
}

func markOvertaken(ev *state.StateEvent) {
	if ev.Fields == nil {
		ev.Fields = map[string]interface{}{}
	}
	ev.Fields["overtaken"] = true
}

var stdinLooksInteractive = func(r io.Reader) bool {
	f, ok := r.(*os.File)
	if !ok {
		return false
	}
	info, err := f.Stat()
	if err != nil {
		return false
	}
	return info.Mode()&os.ModeCharDevice != 0
}

// sessionStartIsCompaction reports whether a SessionStart hook is the re-fire
// Claude and Codex send when they compact a session. Compaction is not a
// session start, and when the session was idle no Stop follows it, so letting
// it set "starting" would hold PR alerts (sent only to idle and done panes)
// indefinitely. An absent or unknown source still counts as a session start,
// as it did before this check existed.
func sessionStartIsCompaction(source string) bool {
	return source == "compact"
}

// suppressSpuriousStartingRegression drops a "starting" transition when the
// pane is already mid-session. Codex (and, less often, Claude) re-fires its
// SessionStart hook well after the real session start — e.g. around
// compaction/reconnect — which would otherwise flap an active pane's pill
// back to "Starting…". Only working/blocked count as "already mid-session"
// here: "", "starting", "done" and "stopped" must still let "starting"
// through, since a resumed session's PaneState.State carries over from
// before the resume and a genuine resume's SessionStart has to be able to move
// it off "done"/"stopped". Continue seeds "starting" before it launches an
// agent (state.SeedAgentStartingAt), so a session that stopped with no exit hook
// does not come back as "working" or "blocked" and have its first start dropped.
//
// A row a jump marked blocked because its TUI never opened its inbox
// (state.LastKindTUIDialogWait) is the exception: the TUI's first SessionStart
// only fires once the dialog it was waiting on is answered, and is the one
// event that says the block is over.
func suppressSpuriousStartingRegression(setState, prevState, prevKind string) string {
	if setState != "starting" {
		return setState
	}
	if prevState == "blocked" && prevKind == state.LastKindTUIDialogWait {
		return setState
	}
	if prevState == "working" || prevState == "blocked" {
		return ""
	}
	return setState
}

// switchingToTUI reports that the session's launcher is stopping its headless
// harness to jump to the TUI. The harness's exit hook is then not the worker
// ending: the launcher seeds the row itself, so the hook leaves it alone rather
// than show a worker that is changing mode as stopped.
func (r *HookRunner) switchingToTUI(sessionID string, now time.Time) bool {
	if r.Store == nil {
		return false
	}
	m, err := r.Store.Read(sessionID)
	return err == nil && state.TUISwitching(m, now)
}

// normalizeHookWorkingSince keeps renderer-visible working duration stable:
// stamped on entering working, kept while working, cleared on leaving.
func normalizeHookWorkingSince(pane *state.PaneState, prevState string, now time.Time) {
	if pane.State != "working" {
		pane.WorkingSince = time.Time{}
		return
	}
	if prevState != "working" {
		pane.WorkingSince = now
	}
}

// shortcut: stores at most 8 waking subagents, increase if sessions routinely exceed that.
const maxSubagentWakeIDs = 8

func rememberSubagentWake(pane *state.PaneState, agentID, restoreState, restoreActivity string) {
	if agentID == "" {
		return
	}
	if pane.SubagentWake == nil {
		pane.SubagentWake = &state.SubagentWake{}
	}
	wake := pane.SubagentWake
	for _, id := range wake.IDs {
		if id == agentID {
			return
		}
	}
	if len(wake.IDs) >= maxSubagentWakeIDs {
		return
	}
	if len(wake.IDs) == 0 {
		wake.State = restoreState
		wake.Activity = restoreActivity
	}
	wake.IDs = append(wake.IDs, agentID)
}

func finishSubagentWake(pane *state.PaneState, agentID string) (string, string, bool) {
	wake := pane.SubagentWake
	if wake == nil {
		return "", "", false
	}
	for i, id := range wake.IDs {
		if id != agentID {
			continue
		}
		wake.IDs = slices.Delete(wake.IDs, i, i+1)
		if len(wake.IDs) > 0 {
			return "", "", false
		}
		restoreState, restoreActivity := wake.State, wake.Activity
		clearSubagentWake(pane)
		return restoreState, restoreActivity, true
	}
	return "", "", false
}

func clearSubagentWake(pane *state.PaneState) {
	pane.SubagentWake = nil
}

func hasSubagentWake(pane state.PaneState) bool {
	return pane.SubagentWake != nil && len(pane.SubagentWake.IDs) > 0
}

func cloneSubagentWake(wake *state.SubagentWake) *state.SubagentWake {
	if wake == nil {
		return nil
	}
	clone := *wake
	clone.IDs = slices.Clone(wake.IDs)
	return &clone
}

func sameSubagentWake(a, b *state.SubagentWake) bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.State == b.State && a.Activity == b.Activity && slices.Equal(a.IDs, b.IDs)
}

func addChatEntry(event *state.StateEvent, pane *state.PaneState, kind, text string) {
	addChatEntryAt(event, pane, kind, text, time.Time{})
}

// addChatEntryAt adds one feed entry to the event and returns it, or nil for none and
// for thinking, which takes nothing more.
func addChatEntryAt(event *state.StateEvent, pane *state.PaneState, kind, text string, timestamp time.Time) map[string]interface{} {
	if strings.TrimSpace(text) == "" {
		return nil
	}
	pane.LastChatAt = event.Ts
	if kind == workerfeed.KindThinking {
		// The Worker Log shows thinking as muted lines and the plate takes it as its
		// latest line, as it does a say. The plate is redacted like the entry:
		// thinking can quote what the model read.
		pane.Narration = state.CapNarration(redactCredentials(text))
		pane.NarrationAt = event.Ts
		appendThinkingEntry(event, text, timestamp)
		return nil
	}
	if kind == "say" || kind == "message" {
		pane.Narration = state.CapNarration(text)
		pane.NarrationAt = event.Ts
		pane.LastMessage = state.CapLastMessage(redactCredentials(text))
		pane.LastMessageAt = event.Ts
		pane.LastMessageFinal = kind == "message"
	}
	return appendChatEntry(event, kind, text, timestamp)
}

// appendThinkingEntry records one completed thinking block on the event. Thinking
// can quote what the model read, so credentials are redacted first.
func appendThinkingEntry(event *state.StateEvent, text string, timestamp time.Time) {
	if strings.TrimSpace(text) == "" {
		return
	}
	appendChatEntry(event, workerfeed.KindThinking, redactCredentials(text), timestamp)
}

func appendChatEntry(event *state.StateEvent, kind, text string, timestamp time.Time) map[string]interface{} {
	if event.Fields == nil {
		event.Fields = make(map[string]interface{})
	}
	entry := map[string]interface{}{"chat_kind": kind, "chat_text": workerfeed.CapText(text)}
	if !timestamp.IsZero() && !timestamp.Equal(event.Ts) {
		entry["chat_timestamp"] = timestamp
	}
	if entries, ok := event.Fields["chat_entries"].([]interface{}); ok {
		event.Fields["chat_entries"] = append(entries, entry)
		return entry
	}
	event.Fields["chat_entries"] = []interface{}{entry}
	return entry
}

// updateSubagentChat keeps the pane's running sub-agents and their summon and dismiss
// entries. task is what a start event already says the sub-agent was asked, "" else.
func updateSubagentChat(pane *state.PaneState, event *state.StateEvent, action, id, familiar, task string) bool {
	id = strings.TrimSpace(id)
	if id == "" || len([]rune(id)) > 256 {
		return false
	}
	if pane.ActiveSubagents == nil {
		pane.ActiveSubagents = make(map[string]string)
	}
	if pane.ActiveSubagentStartedAt == nil {
		pane.ActiveSubagentStartedAt = make(map[string]time.Time)
	}
	now := event.Ts
	if now.IsZero() {
		now = time.Now()
	}
	pruneActiveSubagents(pane, now)
	switch action {
	case "subagent_start":
		familiar = strings.TrimSpace(familiar)
		if familiar == "" || strings.EqualFold(familiar, "internal") || strings.HasPrefix(strings.ToLower(familiar), "internal:") {
			return false
		}
		if _, exists := pane.ActiveSubagents[id]; exists {
			return false
		}
		if len(pane.ActiveSubagents) >= maxActiveSubagents {
			return false
		}
		pane.ActiveSubagents[id] = workerfeed.CapText(familiar)
		pane.ActiveSubagentStartedAt[id] = now
		if entry := addChatEntryAt(event, pane, "summon", familiar, time.Time{}); entry != nil {
			entry["chat_subagent"] = id
			if task = taskLine(task); task != "" {
				entry["chat_summary"] = task
				noteTaskRecorded(pane, id)
			}
		}
		return true
	case "subagent_stop":
		familiar, exists := pane.ActiveSubagents[id]
		if !exists {
			return false
		}
		delete(pane.ActiveSubagents, id)
		delete(pane.ActiveSubagentStartedAt, id)
		if entry := addChatEntryAt(event, pane, "dismiss", familiar, time.Time{}); entry != nil {
			entry["chat_subagent"] = id
		}
		return true
	}
	return false
}

// clearActiveSubagents forgets a session's sub-agents when the session starts or stops: they can't outlive it.
func clearActiveSubagents(pane *state.PaneState) {
	pane.ActiveSubagents = nil
	pane.ActiveSubagentStartedAt = nil
}

const (
	activeSubagentMaxAge = 6 * time.Hour
	maxActiveSubagents   = 128
)

func pruneActiveSubagents(pane *state.PaneState, now time.Time) {
	for id := range pane.ActiveSubagents {
		startedAt := pane.ActiveSubagentStartedAt[id]
		if startedAt.IsZero() {
			pane.ActiveSubagentStartedAt[id] = now
			continue
		}
		if now.Sub(startedAt) > activeSubagentMaxAge {
			delete(pane.ActiveSubagents, id)
			delete(pane.ActiveSubagentStartedAt, id)
		}
	}
	for id := range pane.ActiveSubagentStartedAt {
		if _, active := pane.ActiveSubagents[id]; !active {
			delete(pane.ActiveSubagentStartedAt, id)
		}
	}
	for len(pane.ActiveSubagents) > maxActiveSubagents {
		oldestID := ""
		var oldest time.Time
		for id, startedAt := range pane.ActiveSubagentStartedAt {
			if oldestID == "" || startedAt.Before(oldest) {
				oldestID, oldest = id, startedAt
			}
		}
		if oldestID == "" {
			return
		}
		delete(pane.ActiveSubagents, oldestID)
		delete(pane.ActiveSubagentStartedAt, oldestID)
	}
}

func isSubagentSpawnTool(agentName, name string) bool {
	name = strings.TrimSpace(name)
	switch agent.SpecOf(agentName).Runtime.Hook {
	case agent.HookClaude:
		return strings.EqualFold(name, "Agent") || strings.EqualFold(name, "Task")
	case agent.HookCodex:
		return strings.EqualFold(name, "spawn_agent") || strings.EqualFold(name, "collaborationspawn_agent")
	case agent.HookPi:
		return strings.EqualFold(name, "Agent")
	default:
		return false
	}
}

// askUserQuestionText extracts the first question's text from an
// AskUserQuestion tool_input payload, whose shape is
// `{ "questions": [{ "question": "...", "options": [...], ... }, ...] }`.
// Returns "" when the shape doesn't match so callers can fall back to
// a generic activity snippet.
func askUserQuestionText(in map[string]interface{}) string {
	qs, ok := in["questions"].([]interface{})
	if !ok || len(qs) == 0 {
		return ""
	}
	first, ok := qs[0].(map[string]interface{})
	if !ok {
		return ""
	}
	q, _ := first["question"].(string)
	return q
}

// truncatePromptLine keeps activity snippets single-line, strips leading
// env-var assignments, and caps display length.
func truncatePromptLine(s string) string {
	if s == "" {
		return ""
	}
	if nl := strings.IndexByte(s, '\n'); nl >= 0 {
		s = s[:nl]
	}
	s = stripLeadingEnvAssignments(s)
	return cutRunes(s, activityRunes)
}

// redactCredentials masks credentials before text is stored or shown; see
// workerfeed.RedactCredentials.
func redactCredentials(s string) string {
	return workerfeed.RedactCredentials(s)
}

// stripLeadingEnvAssignments removes shell-style `KEY=value` prefixes
// from a command line so Bash invocations like
// `OPENAI_API_KEY=sk-... do-the-thing` don't leak into Activity.
func stripLeadingEnvAssignments(s string) string {
	for {
		s = strings.TrimLeft(s, " \t")
		eq := strings.IndexByte(s, '=')
		if eq <= 0 {
			return s
		}
		key := s[:eq]
		if !looksLikeEnvKey(key) {
			return s
		}
		// Drop everything up to and including the first whitespace.
		rest := s[eq+1:]
		ws := strings.IndexAny(rest, " \t")
		if ws < 0 {
			return ""
		}
		s = rest[ws+1:]
	}
}

func looksLikeEnvKey(k string) bool {
	if k == "" {
		return false
	}
	for _, c := range k {
		if c == '_' || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') {
			continue
		}
		return false
	}
	return true
}

func truncatePath(p string) string {
	if p == "" {
		return ""
	}
	return cutRunes(filepath.Base(p), activityRunes)
}

// saidSnippet extracts the most recent assistant text from a Claude
// transcript tail. The transcript is JSONL; we walk lines in reverse
// looking for the first assistant message with non-empty text content.
// Best-effort: returns "" rather than failing on a malformed line.
func saidText(tail []byte) string {
	// Walk the tail line-by-line from EOF without allocating a []string of
	// every line: most transcripts surface the assistant message within the
	// last few lines, so the reverse LastIndexByte scan returns early.
	s := string(tail)
	for end := len(s); end > 0; {
		start := strings.LastIndexByte(s[:end], '\n') + 1
		raw := strings.TrimSpace(s[start:end])
		end = start - 1
		if raw == "" {
			continue
		}
		var rec struct {
			Type    string `json:"type"`
			Role    string `json:"role"`
			Message struct {
				Role    string          `json:"role"`
				Content json.RawMessage `json:"content"`
			} `json:"message"`
			Text string `json:"text"`
		}
		if err := json.Unmarshal([]byte(raw), &rec); err != nil {
			continue
		}
		role := rec.Role
		if role == "" {
			role = rec.Message.Role
		}
		if role != "assistant" {
			continue
		}
		text := extractAssistantText(rec.Message.Content)
		if text == "" {
			text = rec.Text
		}
		if text == "" {
			continue
		}
		return text
	}
	return ""
}

// extractAssistantText pulls the first text block out of the Claude
// content array. The content field can be a string (legacy) or an array
// of {type: "text", text: "..."} / {type: "tool_use", ...} blocks.
func extractAssistantText(raw json.RawMessage) string {
	if len(raw) == 0 {
		return ""
	}
	var s string
	if err := json.Unmarshal(raw, &s); err == nil {
		return s
	}
	var arr []struct {
		Type string `json:"type"`
		Text string `json:"text"`
	}
	if err := json.Unmarshal(raw, &arr); err == nil {
		for _, b := range arr {
			if b.Type == "text" && b.Text != "" {
				return b.Text
			}
		}
	}
	return ""
}

// readNewLines returns the complete lines written to path after offset, without
// their last newline, and where the next read resumes. Only complete lines are
// consumed, so a line still being written is read whole later. One read is at
// most limit bytes; a line longer than that is skipped whole, across reads while
// skipping is true. A file shorter than offset was replaced or truncated: the
// next read resumes at its end if restartAtEnd, else it is read from the start.
func readNewLines(path string, offset int64, skipping bool, limit int64, restartAtEnd bool) ([]byte, int64, bool, error) {
	if path == "" {
		return nil, offset, skipping, nil
	}
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, offset, skipping, nil
	}
	if err != nil {
		return nil, offset, skipping, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, offset, skipping, err
	}
	if offset < 0 || info.Size() < offset {
		if restartAtEnd {
			return nil, info.Size(), false, nil
		}
		offset, skipping = 0, false
	}
	available := min(info.Size()-offset, limit)
	if available <= 0 {
		return nil, offset, skipping, nil
	}
	data := make([]byte, available)
	n, err := f.ReadAt(data, offset)
	if err != nil && !errors.Is(err, io.EOF) {
		return nil, offset, skipping, err
	}
	data = data[:n]
	if skipping {
		newline := bytes.IndexByte(data, '\n')
		if newline < 0 {
			return nil, offset + int64(n), true, nil
		}
		offset += int64(newline + 1)
		data = data[newline+1:]
	}
	lastNewline := bytes.LastIndexByte(data, '\n')
	if lastNewline < 0 {
		if int64(len(data)) >= limit {
			return nil, offset + int64(len(data)), true, nil
		}
		return nil, offset, false, nil
	}
	return data[:lastNewline], offset + int64(lastNewline+1), false, nil
}

const (
	adoptedPaneManifestKey   = "adopted_pane"
	titleProvisionalExtraKey = "title_provisional"
)

func captureResumeID(ctx context.Context, r *HookRunner, stderr io.Writer, sessionID, manifestKey, envKey, value, agent string) {
	// Codex exposes the new thread ID through CODEX_THREAD_ID, so that
	// env var cannot prove the tmux session env is already current.
	skipTmuxEnv := envKey != "CODEX_THREAD_ID" && os.Getenv(envKey) == value
	tmuxPane := os.Getenv("TMUX_PANE")
	if r.Store != nil {
		manifest, err := r.Store.Read(sessionID)
		if err != nil {
			fmt.Fprintf(stderr, "questmaster hook %s: read manifest: %v\n", agent, err)
		} else {
			adopt := len(manifest.Agents) == 0
			tracksAgent := manifestTracksAgent(manifest, agent)
			adoptedPane, adoptionManaged := manifestAdoptedPane(manifest)
			succession := !adopt && !tracksAgent && adoptionManaged && tmuxPane != "" && adoptedPane == tmuxPane
			if !adopt && !tracksAgent && !succession {
				return
			}
			persisted := !succession && resumeIDPersisted(manifest, manifestKey, agent, value)
			if persisted {
				// The hook that persisted this value also set the tmux env; the
				// manifest and the tmux session share a lifetime, so skip the
				// per-event tmux fork+exec on every later event.
				skipTmuxEnv = true
			}
			if adopt || succession || !persisted {
				tagAgent := false
				nextCwd := ""
				if adopt || succession {
					nextCwd, _ = os.Getwd()
				}
				if err := r.Store.Update(sessionID, func(m *state.Manifest) {
					if len(m.Agents) == 0 {
						m.Agents = []state.AgentManifest{{
							Name: agent, Role: "agent", CLI: agent,
							ResumeID: value, Window: tmux.WindowWorkspace,
						}}
						if nextCwd != "" {
							m.Cwd = nextCwd
						}
						m.SetExtra(adoptedPaneManifestKey, tmuxPane)
						tagAgent = tmuxPane != ""
					} else if succession && !manifestTracksAgent(*m, agent) {
						lockedPane, ok := manifestAdoptedPane(*m)
						if !ok || tmuxPane == "" || lockedPane != tmuxPane {
							return
						}
						m.Agents = []state.AgentManifest{{
							Name: agent, Role: "agent", CLI: agent,
							ResumeID: value, Window: tmux.WindowWorkspace,
						}}
						if nextCwd != "" {
							m.Cwd = nextCwd
						}
						m.SetExtra(adoptedPaneManifestKey, tmuxPane)
						m.SetExtra(titleProvisionalExtraKey, "1")
						tagAgent = true
					}
					if !manifestTracksAgent(*m, agent) {
						return
					}
					for i := range m.Agents {
						if m.Agents[i].Name == agent {
							m.Agents[i].ResumeID = value
						}
					}
					m.SetExtra(manifestKey, value)
				}); err != nil {
					fmt.Fprintf(stderr, "questmaster hook %s: update manifest: %v\n", agent, err)
				}
				if tagAgent && r.TmuxClient != nil {
					if err := r.TmuxClient.SetPaneOption(ctx, tmuxPane, tmux.PaneRoleOption, tmux.RoleAgent); err != nil {
						fmt.Fprintf(stderr, "questmaster hook %s: tag adopted pane: %v\n", agent, err)
					}
				}
			}
		}
	}
	if r.TmuxClient != nil && !skipTmuxEnv {
		if err := r.TmuxClient.SetEnvironment(ctx, sessionID, envKey, value); err != nil {
			fmt.Fprintf(stderr, "questmaster hook %s: set tmux env: %v\n", agent, err)
		}
	}
}

func manifestTracksAgent(m state.Manifest, agent string) bool {
	for _, spec := range m.Agents {
		if spec.Name == agent {
			return true
		}
	}
	return false
}

func manifestAdoptedPane(m state.Manifest) (string, bool) {
	if m.Extra == nil {
		return "", false
	}
	_, ok := m.Extra[adoptedPaneManifestKey]
	return m.ExtraString(adoptedPaneManifestKey), ok
}

func clearAdoptedAgentOnExit(ctx context.Context, r *HookRunner, stderr io.Writer, sessionID, agent string) {
	if r.Store == nil {
		return
	}
	manifest, err := r.Store.Read(sessionID)
	if err != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: read manifest: %v\n", agent, err)
		return
	}
	if !manifestAdoptedAgent(manifest, agent) {
		return
	}
	tmuxPane := os.Getenv("TMUX_PANE")
	retagShell := false
	if err := r.Store.Update(sessionID, func(m *state.Manifest) {
		if !manifestAdoptedAgent(*m, agent) {
			return
		}
		m.Agents = nil
		delete(m.Extra, adoptedPaneManifestKey)
		if m.ExtraString("title_locked") == "" {
			m.Title = "Shell"
			m.SetExtra(titleProvisionalExtraKey, "1")
		}
		m.WindowName = ""
		retagShell = tmuxPane != ""
	}); err != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: clear adopted agent: %v\n", agent, err)
		return
	}
	if r.TmuxClient == nil {
		return
	}
	if retagShell {
		if err := r.TmuxClient.SetPaneOption(ctx, tmuxPane, tmux.PaneRoleOption, tmux.RoleShell); err != nil {
			fmt.Fprintf(stderr, "questmaster hook %s: retag adopted pane: %v\n", agent, err)
		}
		if err := r.TmuxClient.SetManagedPaneTitle(ctx, tmuxPane, ""); err != nil {
			fmt.Fprintf(stderr, "questmaster hook %s: clear adopted pane title: %v\n", agent, err)
		}
	}
}

func manifestAdoptedAgent(m state.Manifest, agent string) bool {
	if _, ok := manifestAdoptedPane(m); !ok {
		return false
	}
	return len(m.Agents) == 1 && m.Agents[0].Name == agent
}

// maybeDeriveTitle fills a blank or provisional session title from the user's
// first message, mirroring the way Claude's app names a conversation. It is a
// no-op once the user locked an explicit title, so only the first turn writes.
// Best-effort: failures are logged but never block the hook.
func maybeDeriveTitle(ctx context.Context, r *HookRunner, sessionID, prompt string, stderr io.Writer) {
	if r.Store == nil {
		return
	}
	title := session.TitleFromPrompt(prompt)
	if title == "" {
		return
	}
	manifest, err := r.Store.Read(sessionID)
	if err != nil {
		// Best-effort: a missing or unreadable manifest just means there is
		// no title to fill in. Stay silent so the hook never adds noise.
		return
	}
	if manifest.ExtraString("title_locked") != "" ||
		(strings.TrimSpace(manifest.Title) != "" && manifest.ExtraString(titleProvisionalExtraKey) == "") {
		return
	}
	// A worker's title is unique among its master's workers, and that check runs
	// under the master's lifecycle lock, which a hook must not wait on. Spawn
	// already gives every worker an explicit title, so a worker is named by its
	// master and never by its first prompt: keep whatever title it has.
	if manifest.AgentSessionType() == "worker" {
		return
	}
	committed, agentPane := false, false
	if err := r.Store.Update(sessionID, func(m *state.Manifest) {
		// Re-check under the lock: a concurrent turn may have set it.
		if m.ExtraString("title_locked") != "" ||
			(strings.TrimSpace(m.Title) != "" && m.ExtraString(titleProvisionalExtraKey) == "") {
			return
		}
		m.Title = title
		m.WindowName = ""
		delete(m.Extra, titleProvisionalExtraKey)
		committed = true
		agentPane = len(m.Agents) > 0
	}); err != nil {
		fmt.Fprintf(stderr, "questmaster hook: update title: %v\n", err)
		return
	}
	if !committed || !agentPane || r.TmuxClient == nil {
		return
	}
	// The pane write runs after the commit; WriteCommittedPaneTitle follows an
	// explicit rename that commits meanwhile.
	pane, err := r.TmuxClient.ResolveRole(ctx, sessionID, tmux.RoleAgent, tmux.WindowWorkspace)
	if err == nil {
		err = state.WriteCommittedPaneTitle(ctx, r.Store, r.TmuxClient, sessionID, pane, title)
	}
	if err != nil {
		fmt.Fprintf(stderr, "questmaster hook: update pane title: %v\n", err)
	}
}

func resumeIDPersisted(m state.Manifest, manifestKey, agentName, value string) bool {
	if m.ExtraString(manifestKey) != value {
		return false
	}
	for _, spec := range m.Agents {
		if spec.Name == agentName && spec.ResumeID != value {
			return false
		}
	}
	return true
}
