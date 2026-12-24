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
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/conversation"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxconfig"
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

	// Update applies a tracker-style locked read-modify-write to the
	// session's state.json. Returning false from mutate skips the disk
	// write (used for the hot-path conditional flush).
	Update func(sessionID string, mutate func(*state.SessionState) bool) error

	// AppendEvent appends one line to state.jsonl. Best-effort: a write
	// failure here is logged but does not fail the hook.
	AppendEvent func(sessionID string, ev state.StateEvent) error

	// UpdateAndLog folds the event append and the state.json
	// read-modify-write into a single flock-guarded critical section: it
	// always appends ev, then conditionally writes state.json when mutate
	// returns true. Hot-path handlers use this instead of an AppendEvent +
	// Update pair to take one lock per event instead of two.
	// A deadline on ctx bounds the wait for that lock.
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
	RenameWindow(ctx context.Context, target, name string) error
	ResolveRole(ctx context.Context, sessionID, role string, preferredWindow int) (string, error)
	SetManagedPaneTitle(ctx context.Context, target, title string) error
}

// defaultHookRunner wires HookRunner to the real internal/state package.
func defaultHookRunner() *HookRunner {
	store := state.OpenStore(state.StateRoot())
	paths := tmuxconfig.Paths(store.Root())
	client := tmux.NewClient(tmux.DefaultServer(paths.Config, paths.Enforced))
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
		Update:             state.UpdateSessionState,
		AppendEvent:        state.AppendStateEvent,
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

// updateAndLog folds the per-event JSONL append and the state.json
// read-modify-write into a single flock-guarded critical section when the
// runner exposes UpdateAndLog (the production wiring), taking one lock per
// event instead of two. It falls back to the separate AppendEvent + Update
// pair when UpdateAndLog is unset (e.g. test runners that stub the two
// halves independently), preserving identical observable behavior: the
// event is always appended and Update's mutate decides the state write.
//
// It returns the append and update errors separately so callers can keep
// their agent-specific stderr messages.
func (r *HookRunner) updateAndLog(ctx context.Context, sessionID string, ev *state.StateEvent, mutate func(*state.SessionState) bool) (appendErr, updateErr error) {
	mutate = trackCompaction(ev, trackWorkerAttention(ev, mutate))
	var overflowEvents []*state.StateEvent
	apply := func(ss *state.SessionState) bool {
		changed := mutate(ss)
		overflowEvents = splitChatEvent(ev)
		return changed
	}
	appendOverflow := func() error {
		if len(overflowEvents) == 0 {
			return nil
		}
		if r.UpdateAndLogEvents != nil {
			return r.UpdateAndLogEvents(ctx, sessionID, overflowEvents, func(*state.SessionState) bool { return false })
		}
		if r.AppendEvent != nil {
			var err error
			for _, event := range overflowEvents {
				err = errors.Join(err, r.AppendEvent(sessionID, *event))
			}
			return err
		}
		return nil
	}
	if r.UpdateAndLog != nil {
		// The combined path expands and logs all lines under the state lock;
		// surface its single error as the update error.
		return nil, r.UpdateAndLog(ctx, sessionID, ev, mutate, splitChatEvent)
	}
	if r.Update != nil {
		updateErr = r.Update(sessionID, apply)
	}
	if r.AppendEvent != nil {
		appendErr = r.AppendEvent(sessionID, *ev)
	}
	appendErr = errors.Join(appendErr, appendOverflow())
	return appendErr, updateErr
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
		firstTurn := ev.Action == "working" && (ev.Agent == "claude" || ev.Agent == "codex") ||
			ev.Action == "agent_start" && ev.Agent == "pi"
		if firstTurn && pane.State == "working" {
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

// trackTurnEnd records when the agent's own turn ended and when the last work it
// left running did, for the alert about a worker that finished without reporting.
// A row that is running again, or that its harness's exit hook stopped, is not a
// dead one.
func trackTurnEnd(ev *state.StateEvent, hadWork bool, pane *state.PaneState) {
	switch ev.Action {
	case "done", "interrupted", "agent_end", "agent_settled":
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
	if r.UpdateAndLogEvents != nil {
		return r.UpdateAndLogEvents(ctx, sessionID, events, mutate)
	}
	var updateErr error
	if r.Update != nil {
		updateErr = r.Update(sessionID, mutate)
	}
	if updateErr != nil {
		return updateErr
	}
	var appendErr error
	if r.AppendEvent != nil {
		for _, event := range events {
			appendErr = errors.Join(appendErr, r.AppendEvent(sessionID, *event))
		}
	}
	return appendErr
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
func newHookCmd(store *state.Store, client *tmux.Client, routes ...*tmuxroute.Router) *cobra.Command {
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
			if len(routes) > 0 && routes[0] != nil {
				runner.TmuxRouter = routes[0]
			} else if client != nil {
				runner.TmuxRouter, runner.TmuxRouteErr = tmuxroute.NewProduction(store, client)
			}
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

// ---------------------------------------------------------------------
// Claude
// ---------------------------------------------------------------------

// claudePayload mirrors the fields the Claude hook payload exposes. The
// shape is intentionally tolerant: every field is optional, unknown
// fields are ignored, and missing fields use zero values. Schema drift
// in upstream Claude should degrade snippets rather than break state updates.
type claudePayload struct {
	AgentID              string                 `json:"agent_id"`
	AgentType            string                 `json:"agent_type"`
	SessionID            string                 `json:"session_id"`
	Source               string                 `json:"source"`
	PromptID             string                 `json:"prompt_id"`
	ToolName             string                 `json:"tool_name"`
	ToolUseID            string                 `json:"tool_use_id"`
	ToolInput            map[string]interface{} `json:"tool_input"`
	Prompt               string                 `json:"prompt"`
	Message              string                 `json:"message"`
	Text                 string                 `json:"text"`
	TranscriptPath       string                 `json:"transcript_path"`
	Result               string                 `json:"result"`
	LastAssistantMessage string                 `json:"last_assistant_message"`
	MessageID            string                 `json:"message_id"`
	Index                int                    `json:"index"`
	Final                bool                   `json:"final"`
	Delta                string                 `json:"delta"`
	NotificationType     string                 `json:"notification_type"`
	Error                string                 `json:"error"`
	ErrorDetails         string                 `json:"error_details"`
	ToolResponse         json.RawMessage        `json:"tool_response"`
	// Nil when the payload has no list, empty when nothing is running or scheduled.
	BackgroundTasks []claudeBackgroundItem `json:"background_tasks"`
	SessionCrons    []claudeBackgroundItem `json:"session_crons"`
}

func decodeClaude(data []byte) claudePayload {
	var p claudePayload
	if len(data) == 0 {
		return p
	}
	// Errors are tolerated — a bad payload still produces a useful event
	// log line (action+timestamp) and the renderer falls back to
	// last-known state.
	_ = json.Unmarshal(data, &p)
	return p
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

func handleClaude(r *HookRunner, sessionID string, opts hookOptions, stderr io.Writer) {
	if opts.action == "compacting" {
		handlePreCompact(r, sessionID, opts, stderr)
		return
	}
	if opts.action == "compacted" {
		handlePostCompact(r, sessionID, opts, stderr)
		return
	}
	payload := decodeClaude(opts.stdin)
	now := r.Now().UTC()
	if (opts.action == "stopped" || opts.action == "interrupted") && r.switchingToTUI(sessionID, now) {
		return
	}
	if opts.action == "failed" && r.headless(sessionID) {
		return // the launcher records it (recordWorkerFailure)
	}
	isSubagent := payload.AgentID != ""
	if isSubagent && (opts.action == "interrupted" || opts.action == "failed") {
		return // only the main agent's turn moves the row
	}

	ev := state.StateEvent{
		Ts:        now,
		Agent:     "claude",
		AgentID:   payload.AgentID,
		AgentType: payload.AgentType,
		Role:      "agent",
		Action:    opts.action,
	}
	if opts.action == "starting" && sessionStartIsCompaction(payload.Source) {
		// The SessionStart a compaction re-fires: it ends an open compaction as done.
		ev.Fields = map[string]interface{}{"source": "compact"}
	}

	// Compute the desired pane mutation. Subagent suppression is
	// Claude-specific because only Claude carries an agent_id discriminator.
	var (
		setState     string // empty → do not change State
		setActivity  string
		setTool      string
		clearTool    bool
		lastKind     string
		finalMessage string
		failure      string   // the error a failed turn ended with
		call         toolCall // the tool call of a tool_start
		reason       string   // what a blocked agent waits on
		// suppressStateForSubagent controls whether the subagent rule
		// applies to this action. tool_start / tool_end on a subagent
		// still update Activity (so the renderer can show what the
		// subagent is doing) but never flip the parent State.
		suppressStateForSubagent bool
		// clearStaleNotificationActivity flips on for PostToolUse so
		// the mutation closure can drop a stale "Notification: …"
		// snippet left over from a permission/approval prompt that
		// has now been resolved.
		clearStaleNotificationActivity bool
	)

	switch opts.action {
	case "starting":
		lastKind = "SessionStart"
		// A compaction keeps the pane's state and snippet.
		if !sessionStartIsCompaction(payload.Source) {
			setState = "starting"
			setActivity = "started"
		}
	case "working":
		// UserPromptSubmit marks the agent pane as working at turn start.
		setState = "working"
		if isTaskNotification(payload.Prompt) {
			setActivity = "Background agent resumed"
		}
		lastKind = "UserPromptSubmit"
		suppressStateForSubagent = true
	case "tool_start":
		setState = "working"
		call = claudeToolCall(payload)
		setActivity = call.activity()
		setTool = payload.ToolName
		lastKind = "PreToolUse"
		suppressStateForSubagent = true
		// AskUserQuestion is Claude's permission-gated prompt-the-user
		// tool. Mirror Pi's waiting_for_user rendering: flip to blocked
		// and surface the actual question text instead of the generic
		// "Agent: …" snippet. Falls back to setActivity from
		// activityForTool (i.e. "AskUserQuestion") if the payload shape
		// doesn't expose a question string.
		if payload.ToolName == "AskUserQuestion" {
			setState = "blocked"
			if q := askUserQuestionText(payload.ToolInput); q != "" {
				call = toolCall{word: "Question", arg: q}
				setActivity, reason = call.activity(), call.line("")
			}
		}
	case "tool_end":
		setState = "working"
		clearTool = true
		lastKind = "PostToolUse"
		suppressStateForSubagent = true
		// Activity stays as the most recent PreToolUse snippet, except
		// when a Notification overwrote it with "Notification: …".
		// Once the user resolves the permission prompt PostToolUse
		// fires; flag the closure to drop the stale notification line
		// so the pane doesn't keep advertising a prompt that is no
		// longer active.
		clearStaleNotificationActivity = true
	case "done":
		if !isSubagent {
			setState = "done"
		}
		// Prefer the payload-provided last assistant message — Claude's
		// Stop fires before the transcript file is fully flushed, so
		// reading the file races and frequently returns no assistant
		// record. Fall back to the transcript tail when the payload
		// field is absent.
		finalMessage = payload.LastAssistantMessage
		if finalMessage == "" {
			if tail, err := r.LoadTranscriptTail(payload.TranscriptPath); err == nil && len(tail) > 0 {
				finalMessage = saidText(tail)
			}
		}
		if finalMessage != "" {
			setActivity = truncatePromptLine(finalMessage)
		}
		lastKind = "Stop"
	case "interrupted":
		// The turn ended with no reply: what the agent said last is not one.
		setState = "idle"
		setActivity = interruptedActivity
		lastKind = "Interrupt"
	case "failed":
		failure = redactCredentials(claudeFailureText(payload))
		setState = "blocked"
		setActivity = truncatePromptLine("Error: " + failure)
		reason = toolCall{word: "Error", arg: failure}.line("")
		lastKind = "StopFailure"
	case "subagent_start":
		lastKind = "SubagentStart"
	case "subagent_stop":
		result := strings.TrimSpace(payload.LastAssistantMessage)
		if result == "" {
			result = strings.TrimSpace(payload.Result)
		}
		if result == "" {
			result = strings.TrimSpace(payload.Text)
		}
		if result != "" {
			ev.Fields = map[string]interface{}{"subagent_result": workerfeed.CapText(result)}
		}
		lastKind = "SubagentStop"
	case "blocked":
		msg := payload.Message
		if msg == "" {
			msg = payload.Text
		}
		lastKind = "Notification"
		// Claude fires Notification for permission and question dialogs AND
		// for plain news such as idle-waiting, which arrives after Stop and
		// would otherwise paint a finished pane red. News only updates
		// LastKind and leaves State and Activity alone.
		if notificationNeedsUser(payload.NotificationType, msg) {
			setState = "blocked"
			wait := toolCall{word: "Notification", arg: msg}
			setActivity, reason = wait.activity(), wait.line("")
		}
	case "stopped":
		setState = "stopped"
		lastKind = "SessionEnd"
	case "say":
	default:
		fmt.Fprintf(stderr, "questmaster hook claude: unknown action %q\n", opts.action)
		return
	}

	if isSubagent && opts.action == "done" {
		// Suppress both State and Activity for a subagent Stop — the
		// parent pane shouldn't show the subagent message as if the
		// parent just spoke. The SubagentStop event carries the actual
		// subagent snippet.
		setState = ""
		setActivity = ""
	}
	setActivity = redactCredentials(setActivity)
	ev.State = setState
	ev.Activity = setActivity
	ev.Tool = setTool
	ev.Kind = lastKind

	commandKey := ""
	if !isSubagent && opts.action == "tool_start" {
		commandKey = toolCommandKey("claude", payload.ToolName, payload.ToolInput)
	}
	firstPrompt := false
	health := nativeConversationObservation(opts, payload.Source, payload.SessionID, payload.AgentID, payload.TranscriptPath, now)
	suppressFinalMessage := false
	var completed *completedTool
	// The user's prompt is read before the state write, which marks a handoff launch's first turn as seen.
	var convoEntry state.ConversationEntry
	var convoOK bool
	if !isSubagent {
		switch opts.action {
		case "working":
			convoEntry, convoOK = userPromptEntry(r, sessionID, payload.Prompt, now, agentWorking(r, sessionID))
		case "done":
			convoEntry, convoOK = agentReplyEntry(r, sessionID, finalMessage, now)
		}
	}
	appendErr, mutateErr := r.updateAndLog(opts.ctx, sessionID, &ev, health.with(func(ss *state.SessionState) bool {
		role := "agent"
		pane, exists := ss.Panes[role]
		isOvertaken := overtaken(now, pane.LastEvent)
		if isOvertaken {
			markOvertaken(&ev)
			switch opts.action {
			case "starting", "working", "done", "interrupted", "failed", "stopped":
				return false
			}
			setState, setActivity, setTool, lastKind = "", "", "", ""
			clearTool, clearStaleNotificationActivity = false, false
		}
		if (opts.action == "interrupted" || opts.action == "failed") &&
			endsPastTurn(payload.PromptID, pane.ClaudePromptID, pane.ClaudePastPromptID) {
			markOvertaken(&ev)
			return false
		}
		ss.SeenAt = now
		if !exists {
			pane = state.PaneState{Role: role, Agent: "claude"}
		}
		pane.SubagentWake = cloneSubagentWake(pane.SubagentWake)
		// Snapshot the renderer-visible fields before mutation so we can
		// skip writes when the dot/snippet output would be identical.
		prev := struct {
			State, Activity, Tool, LastKind string
			LastEvent, WorkingSince         time.Time
			LastChatStatus                  string
			LastChatAt                      time.Time
		}{pane.State, pane.Activity, pane.Tool, pane.LastKind, pane.LastEvent, pane.WorkingSince, pane.LastChatStatus, pane.LastChatAt}
		prevClaude := pane
		prevActiveSubagents := maps.Clone(pane.ActiveSubagents)
		prevRunningTools := slices.Clone(pane.RunningTools)
		prevNarration := pane.Narration
		prevSubagentWake := cloneSubagentWake(pane.SubagentWake)
		prevClaude.ClaudeDisplayChunks = maps.Clone(pane.ClaudeDisplayChunks)
		prevClaude.ClaudeOpenChatActions = slices.Clone(pane.ClaudeOpenChatActions)
		if !isSubagent && !isOvertaken {
			if hasSubagentWake(pane) && setActivity == "" {
				pane.Activity = pane.SubagentWake.Activity
			}
			clearSubagentWake(&pane)
		}
		if !isSubagent {
			if opts.action == "interrupted" {
				dismissForegroundSubagents(&pane, &ev)
			}
			switch opts.action {
			case "working", "done", "interrupted", "failed", "stopped":
				state.ClearRunningTools(&pane)
			}
			if opts.action == "tool_start" {
				state.StartRunningTool(&pane, payload.ToolName, payload.ToolUseID, commandKey, now)
			}
			if opts.action == "tool_end" {
				if ended, duration, matched := state.EndRunningTool(&pane, payload.ToolName, payload.ToolUseID, now); matched {
					completed = &completedTool{tool: ended.Tool, command: ended.Command, duration: duration, waitedForInput: ended.WaitedForInput}
				}
			}
			pruneClaudeOpenChatActions(&pane, now)
			if opts.action == "starting" || opts.action == "stopped" {
				clearActiveSubagents(&pane)
			}
			switch opts.action {
			case "working", "done", "interrupted", "failed", "stopped":
				pane.ClaudeOpenChatActions = nil
			case "tool_end":
				closeClaudeOpenChatAction(&pane, payload.ToolUseID)
			}
		}

		if !isOvertaken {
			trackClaudeBackground(&pane, opts.action, payload)
		}

		if opts.action == "say" {
			stoppedTurn := sameClaudeTurn(pane.ClaudeLastStopPromptID, payload.PromptID, pane.ClaudeLastStopTranscript, payload.TranscriptPath)
			if !isSubagent && !stoppedTurn &&
				(pane.ClaudePromptID == "" || pane.ClaudePromptID == payload.PromptID) {
				if pane.ClaudeDisplayMessageID != payload.MessageID || pane.ClaudeDisplayPromptID != payload.PromptID {
					clearClaudeDisplay(&pane)
					pane.ClaudeDisplayMessageID = payload.MessageID
					pane.ClaudeDisplayPromptID = payload.PromptID
					pane.ClaudeDisplayChunks = make(map[int]string)
				}
				if payload.MessageID != "" && payload.Index >= 0 && payload.Index < maxClaudeDisplayBatches {
					if !pane.ClaudeDisplayAbandoned {
						if pane.ClaudeDisplayChunks == nil {
							pane.ClaudeDisplayChunks = make(map[int]string)
						}
						if _, seen := pane.ClaudeDisplayChunks[payload.Index]; !seen {
							if pane.ClaudeDisplayEarliestBatchAt.IsZero() || now.Before(pane.ClaudeDisplayEarliestBatchAt) {
								pane.ClaudeDisplayEarliestBatchAt = now
							}
							if payload.Index == 0 {
								firstBatchAt := now
								pane.ClaudeDisplayFirstBatchAt = &firstBatchAt
							}
							delta := capClaudeDisplayDelta(pane.ClaudeDisplayChunks, payload.Index, payload.Delta)
							if len(pane.ClaudeDisplayChunks) >= maxClaudeDisplayChunks || claudeDisplayChunksRawSize(pane.ClaudeDisplayChunks)+len(delta) > maxClaudeDisplayBytes {
								abandonClaudeDisplay(&pane)
							} else {
								pane.ClaudeDisplayChunks[payload.Index] = delta
								if claudeDisplayChunksSize(pane.ClaudeDisplayChunks) > maxClaudeDisplayBytes {
									abandonClaudeDisplay(&pane)
								} else {
									capClaudeDisplayChunks(pane.ClaudeDisplayChunks)
								}
							}
						}
						if !pane.ClaudeDisplayAbandoned && payload.Final {
							pane.ClaudeDisplayFinal = true
							pane.ClaudeDisplayFinalIndex = payload.Index
						}
						if text, complete := claudeDisplayText(pane); complete {
							capped := workerfeed.CapText(text)
							if capped != "" {
								firstBatchAt := time.Time{}
								if pane.ClaudeDisplayFirstBatchAt != nil {
									firstBatchAt = *pane.ClaudeDisplayFirstBatchAt
								}
								chatAt := claudeSayChatTimestamp(&pane, payload.PromptID, firstBatchAt, pane.ClaudeDisplayEarliestBatchAt, now)
								addChatEntryAt(&ev, &pane, "say", text, chatAt)
								pane.ClaudeLastSayMessage = capped
								pane.ClaudeLastSayPromptID = payload.PromptID
								pane.ClaudeLastSayTranscript = payload.TranscriptPath
								clearClaudeDisplay(&pane)
							} else {
								clearClaudeDisplay(&pane)
							}
						}
					}
				}
			}
			ss.Panes[role] = pane
			return claudeDisplayStateChanged(prevClaude, pane) ||
				!sameSubagentWake(prevSubagentWake, pane.SubagentWake)
		}

		if !isSubagent {
			if opts.action == "done" {
				cappedFinal := workerfeed.CapText(finalMessage)
				suppressFinalMessage = cappedFinal != "" && pane.ClaudeLastSayMessage == cappedFinal &&
					sameClaudeTurn(pane.ClaudeLastSayPromptID, payload.PromptID, pane.ClaudeLastSayTranscript, payload.TranscriptPath)
				clearClaudeDisplay(&pane)
				pane.ClaudeLastSayMessage = ""
				pane.ClaudeLastSayPromptID = ""
				pane.ClaudeLastSayTranscript = ""
				pane.ClaudeLastStopPromptID = payload.PromptID
				pane.ClaudeLastStopTranscript = payload.TranscriptPath
			} else if opts.action == "interrupted" || opts.action == "failed" {
				// Text the turn was still showing arrives late, and is not a reply.
				clearClaudeDisplay(&pane)
				pane.ClaudeLastStopPromptID = payload.PromptID
				pane.ClaudeLastStopTranscript = payload.TranscriptPath
				// The next turn's own status entry must not be skipped as a repeat.
				pane.LastChatStatus = ""
			} else if opts.action == "tool_start" {
				// A background task can wake a stopped turn without a
				// UserPromptSubmit; its narration keeps the stopped prompt id.
				pane.ClaudeLastStopPromptID = ""
				pane.ClaudeLastStopTranscript = ""
			} else if opts.action == "working" {
				clearClaudeDisplay(&pane)
				pane.ClaudePromptID, pane.ClaudePastPromptID = startTurn(payload.PromptID, pane.ClaudePromptID, pane.ClaudePastPromptID)
				seedClaudeNarration(&pane, payload.TranscriptPath)
				pane.ClaudeLastSayMessage = ""
				pane.ClaudeLastSayPromptID = ""
				pane.ClaudeLastSayTranscript = ""
				pane.ClaudeLastStopPromptID = ""
				pane.ClaudeLastStopTranscript = ""
			}
		}

		// Subagent suppression: drop the State mutation while preserving
		// Activity/Tool/LastKind updates so the renderer still gets useful
		// snippets out of subagent tool calls. This only needs to happen
		// while the parent is already working — that's the redundant
		// "working" flicker this suppression exists to avoid. It must live
		// here rather than before the read-modify-write starts because it
		// needs prev.State, the pane's state immediately before this hook
		// event. Once the parent has gone idle/done, a sub-agent's real
		// activity must still be able to flip the border back to working.
		restoreState, restoreActivity, restoreWake := "", "", false
		if isSubagent && opts.action == "subagent_stop" && !isOvertaken {
			restoreState, restoreActivity, restoreWake = finishSubagentWake(&pane, payload.AgentID)
		} else if isSubagent && setState == "working" &&
			(prev.State != "working" || hasSubagentWake(pane)) {
			rememberSubagentWake(&pane, payload.AgentID, prev.State, prev.Activity)
		}

		if isSubagent && suppressStateForSubagent && prev.State == "working" {
			setState = ""
		}

		// The first UserPromptSubmit arrives while the pane is still in its
		// post-SessionStart "starting" state. That is the only turn worth a
		// manifest title check, so steady-state prompts never touch it.
		firstPrompt = opts.action == "working" && prev.State == "starting" && !isTaskNotification(payload.Prompt)

		// Notification fires after the AskUserQuestion PreToolUse with a
		// generic "Claude needs your permission to use AskUserQuestion"
		// message. The PreToolUse already painted "Question: …" — keep
		// it instead of clobbering with the less useful notification
		// snippet. State is already blocked, so suppressing the State
		// write is a no-op but kept for symmetry with the Activity
		// preservation.
		preserveAskUserQuestion := opts.action == "blocked" &&
			pane.Tool == "AskUserQuestion" &&
			strings.HasPrefix(pane.Activity, "Question: ")
		if preserveAskUserQuestion {
			setState = ""
			setActivity = ""
		}
		setState = suppressSpuriousStartingRegression(setState, prev.State, prev.LastKind)

		if restoreWake {
			pane.State = restoreState
		} else if setState != "" {
			pane.State = setState
		}
		if pane.State == "blocked" {
			state.MarkRunningToolsWaitedForInput(&pane)
		}
		normalizeHookWorkingSince(&pane, prev.State, prev.LastEvent, now)
		if restoreWake {
			pane.Activity = restoreActivity
		} else if setActivity != "" {
			pane.Activity = setActivity
		}
		if setTool != "" {
			pane.Tool = setTool
		} else if clearTool && !(opts.action == "tool_end" && !isSubagent) {
			pane.Tool = ""
		}
		if clearStaleNotificationActivity && strings.HasPrefix(pane.Activity, "Notification: ") {
			pane.Activity = ""
		}
		if lastKind != "" {
			pane.LastKind = lastKind
		}
		if !isOvertaken {
			pane.LastEvent = now
			pane.Seq = now.UnixNano()
		}
		pane.Agent = "claude"
		pane.Role = role
		addClaudeSubagentTask(&ev, &pane, opts.action, payload)
		if opts.action == "subagent_start" || opts.action == "subagent_stop" {
			updateSubagentChat(&pane, &ev, opts.action, payload.AgentID, payload.AgentType, "")
		}
		if !isSubagent {
			if opts.action == "tool_start" || opts.action == "done" {
				addClaudeNarration(&ev, &pane, payload.TranscriptPath, stderr)
			}
			if opts.action == "done" && finalMessage != "" && pane.State == "done" {
				if suppressFinalMessage {
					// The turn's last say is its final reply, already the latest message.
					pane.LastMessageFinal = true
				} else {
					addChatEntry(&ev, &pane, "message", finalMessage)
				}
			}
			if opts.action == "failed" {
				addErrorEntry(&ev, &pane, failure, time.Time{})
			}
			if opts.action == "tool_start" && payload.ToolName != "" {
				if pane.State != prev.State {
					addVisibleStatus(&ev, &pane, pane.State, reason)
				}
				promptID := payload.PromptID
				if promptID == "" {
					promptID = pane.ClaudePromptID
				}
				addClaudeOpenChatAction(&pane, payload.ToolUseID, promptID, now)
				if !isSubagentSpawnTool("claude", payload.ToolName) {
					addActionEntry(&ev, &pane, payload.ToolName, call.detail(opts.cwd), time.Time{})
				}
			}
			if opts.action != "tool_start" && pane.State != prev.State {
				addVisibleStatus(&ev, &pane, pane.State, reason)
			}
		}
		if restoreWake {
			ev.State = pane.State
			// A restored block still waits on what the pane said before the sub-agent.
			addVisibleStatus(&ev, &pane, pane.State, restoreActivity)
		}
		ss.Panes[role] = pane

		// Compare the renderer fields here. The outer hook wrapper also
		// persists work activity for inactivity alerts.
		if pane.State == prev.State &&
			pane.Activity == prev.Activity &&
			pane.Tool == prev.Tool &&
			pane.LastKind == prev.LastKind &&
			pane.WorkingSince.Equal(prev.WorkingSince) &&
			pane.LastChatStatus == prev.LastChatStatus &&
			sameSubagentWake(prevSubagentWake, pane.SubagentWake) &&
			pane.LastChatAt.Equal(prev.LastChatAt) &&
			pane.Narration == prevNarration &&
			maps.Equal(pane.ActiveSubagents, prevActiveSubagents) &&
			slices.Equal(pane.RunningTools, prevRunningTools) &&
			slices.Equal(pane.BackgroundTasks, prevClaude.BackgroundTasks) &&
			slices.Equal(pane.SessionCrons, prevClaude.SessionCrons) &&
			!claudeDisplayStateChanged(prevClaude, pane) {
			return false
		}
		return true
	}))
	if appendErr != nil {
		fmt.Fprintf(stderr, "questmaster hook claude: append event: %v\n", appendErr)
	}
	if mutateErr != nil {
		fmt.Fprintf(stderr, "questmaster hook claude: update state: %v\n", mutateErr)
	}
	r.recordToolDuration(opts.ctx, "claude", completed, stderr)
	recordConversationEntry(opts.ctx, r, sessionID, convoEntry, convoOK, stderr)
	if !isSubagent {
		if endsConversation(opts.action, payload.Source) {
			clearQueuedConversation(opts.ctx, r, sessionID, stderr)
		}
		resolveClaudeQueued(opts.ctx, r, sessionID, payload.TranscriptPath, stderr)
	}

	if firstPrompt {
		maybeDeriveTitle(opts.ctx, r, sessionID, payload.Prompt, stderr)
	}
	if opts.action == "stopped" {
		clearAdoptedAgentOnExit(opts.ctx, r, stderr, sessionID, "claude")
	} else if payload.SessionID != "" && opts.action != "subagent_start" && opts.action != "subagent_stop" {
		captureResumeID(opts.ctx, r, stderr, sessionID, "claude_session_id", "CLAUDE_SESSION_ID", payload.SessionID, "claude")
	}
}

// normalizeHookWorkingSince keeps renderer-visible working duration stable
// across legacy state files that predate working_since.
func normalizeHookWorkingSince(pane *state.PaneState, prevState string, prevLastEvent, now time.Time) {
	if pane.State != "working" {
		pane.WorkingSince = time.Time{}
		return
	}
	if prevState != "working" {
		pane.WorkingSince = now
		return
	}
	if !pane.WorkingSince.IsZero() {
		return
	}
	if !prevLastEvent.IsZero() {
		pane.WorkingSince = prevLastEvent
		return
	}
	pane.WorkingSince = now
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

const claudeChatActionBackdateWindow = 250 * time.Millisecond

func addClaudeOpenChatAction(pane *state.PaneState, toolUseID, promptID string, startedAt time.Time) {
	if toolUseID == "" {
		return
	}
	action := state.ClaudeOpenChatAction{ToolUseID: toolUseID, PromptID: promptID, StartedAt: startedAt}
	closeClaudeOpenChatAction(pane, toolUseID)
	pane.ClaudeOpenChatActions = append(pane.ClaudeOpenChatActions, action)
}

func closeClaudeOpenChatAction(pane *state.PaneState, toolUseID string) {
	if toolUseID == "" {
		return
	}
	for i := len(pane.ClaudeOpenChatActions) - 1; i >= 0; i-- {
		if pane.ClaudeOpenChatActions[i].ToolUseID == toolUseID {
			pane.ClaudeOpenChatActions = slices.Delete(pane.ClaudeOpenChatActions, i, i+1)
			return
		}
	}
}

func pruneClaudeOpenChatActions(pane *state.PaneState, now time.Time) {
	kept := pane.ClaudeOpenChatActions[:0]
	for _, action := range pane.ClaudeOpenChatActions {
		if !action.StartedAt.IsZero() && now.Sub(action.StartedAt) <= claudeChatActionBackdateWindow {
			kept = append(kept, action)
		}
	}
	pane.ClaudeOpenChatActions = kept
}

// ponytail: result narration before PostToolUse can still be backdated while its action remains open.
func claudeSayChatTimestamp(pane *state.PaneState, promptID string, firstBatchAt, earliestBatchAt, now time.Time) time.Time {
	var earliestOpenAction time.Time
	for _, action := range pane.ClaudeOpenChatActions {
		if action.PromptID != promptID || action.StartedAt.After(now) ||
			now.Sub(action.StartedAt) > claudeChatActionBackdateWindow || !earliestBatchAt.After(action.StartedAt) {
			continue
		}
		if earliestOpenAction.IsZero() || action.StartedAt.Before(earliestOpenAction) {
			earliestOpenAction = action.StartedAt
		}
	}
	if !earliestOpenAction.IsZero() {
		return earliestOpenAction.Add(-time.Millisecond)
	}
	return firstBatchAt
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

const (
	maxClaudeDisplayBatches = 4096
	// ponytail: cap display tracking at 1,501 batches; Stop still writes the final say.
	maxClaudeDisplayChunks = 1501
	maxClaudeDisplayBytes  = 24 * 1024
)

func claudeDisplayChunksSize(chunks map[int]string) int {
	encoded, _ := json.Marshal(chunks)
	return len(encoded)
}

func claudeDisplayChunksRawSize(chunks map[int]string) int {
	size := 0
	for _, chunk := range chunks {
		size += len(chunk)
	}
	return size
}

func capClaudeDisplayDelta(chunks map[int]string, index int, delta string) string {
	remaining := 1500
	leading := true
	for previous := 0; previous < index; previous++ {
		text, ok := chunks[previous]
		if !ok {
			leading = false
			break
		}
		if leading {
			text = strings.TrimLeftFunc(text, unicode.IsSpace)
			leading = text == ""
		}
		remaining -= len([]rune(text))
		if remaining <= 0 {
			return ""
		}
	}
	if leading {
		delta = strings.TrimLeftFunc(delta, unicode.IsSpace)
	}
	runes := []rune(delta)
	if len(runes) > remaining {
		return string(runes[:remaining])
	}
	return delta
}

func abandonClaudeDisplay(pane *state.PaneState) {
	pane.ClaudeDisplayChunks = nil
	pane.ClaudeDisplayFirstBatchAt = nil
	pane.ClaudeDisplayFinalIndex = 0
	pane.ClaudeDisplayFinal = false
	pane.ClaudeDisplayAbandoned = true
}

func capClaudeDisplayChunks(chunks map[int]string) {
	indexes := sortedClaudeDisplayIndexes(chunks)
	remaining := 1500
	leading := true
	for expected, index := range indexes {
		if index != expected {
			return
		}
		text := chunks[index]
		if leading {
			text = strings.TrimLeftFunc(text, unicode.IsSpace)
			chunks[index] = text
			leading = text == ""
		}
		runes := []rune(text)
		if len(runes) > remaining {
			chunks[index] = string(runes[:remaining])
			remaining = 0
			continue
		}
		remaining -= len(runes)
	}
}

func claudeDisplayText(pane state.PaneState) (string, bool) {
	if !pane.ClaudeDisplayFinal || pane.ClaudeDisplayFinalIndex < 0 || pane.ClaudeDisplayFinalIndex >= maxClaudeDisplayBatches {
		return "", false
	}
	indexes := sortedClaudeDisplayIndexes(pane.ClaudeDisplayChunks)
	if len(indexes) != pane.ClaudeDisplayFinalIndex+1 {
		return "", false
	}
	var text strings.Builder
	for expected, index := range indexes {
		if index != expected {
			return "", false
		}
		text.WriteString(pane.ClaudeDisplayChunks[index])
	}
	return text.String(), true
}

func sortedClaudeDisplayIndexes(chunks map[int]string) []int {
	indexes := make([]int, 0, len(chunks))
	for index := range chunks {
		indexes = append(indexes, index)
	}
	slices.Sort(indexes)
	return indexes
}

func sameClaudeTurn(aPromptID, bPromptID, aTranscript, bTranscript string) bool {
	if aPromptID != "" && bPromptID != "" {
		return aPromptID == bPromptID
	}
	return aTranscript != "" && aTranscript == bTranscript
}

func clearClaudeDisplay(pane *state.PaneState) {
	pane.ClaudeDisplayMessageID = ""
	pane.ClaudeDisplayPromptID = ""
	pane.ClaudeDisplayFirstBatchAt = nil
	pane.ClaudeDisplayEarliestBatchAt = time.Time{}
	pane.ClaudeDisplayChunks = nil
	pane.ClaudeDisplayFinalIndex = 0
	pane.ClaudeDisplayFinal = false
	pane.ClaudeDisplayAbandoned = false
}

func claudeDisplayStateChanged(before, after state.PaneState) bool {
	return before.ClaudePromptID != after.ClaudePromptID ||
		before.ClaudeDisplayMessageID != after.ClaudeDisplayMessageID ||
		before.ClaudeDisplayPromptID != after.ClaudeDisplayPromptID ||
		!sameClaudeDisplayTime(before.ClaudeDisplayFirstBatchAt, after.ClaudeDisplayFirstBatchAt) ||
		!before.ClaudeDisplayEarliestBatchAt.Equal(after.ClaudeDisplayEarliestBatchAt) ||
		!slices.Equal(before.ClaudeOpenChatActions, after.ClaudeOpenChatActions) ||
		!maps.Equal(before.ClaudeDisplayChunks, after.ClaudeDisplayChunks) ||
		before.ClaudeDisplayFinalIndex != after.ClaudeDisplayFinalIndex ||
		before.ClaudeDisplayFinal != after.ClaudeDisplayFinal ||
		before.ClaudeDisplayAbandoned != after.ClaudeDisplayAbandoned ||
		!before.LastChatAt.Equal(after.LastChatAt) ||
		before.Narration != after.Narration ||
		before.ClaudeLastSayMessage != after.ClaudeLastSayMessage ||
		before.ClaudeLastSayPromptID != after.ClaudeLastSayPromptID ||
		before.ClaudeLastSayTranscript != after.ClaudeLastSayTranscript ||
		before.ClaudeLastStopPromptID != after.ClaudeLastStopPromptID ||
		before.ClaudeLastStopTranscript != after.ClaudeLastStopTranscript ||
		before.ClaudeNarrationPath != after.ClaudeNarrationPath ||
		before.ClaudeNarrationOffset != after.ClaudeNarrationOffset ||
		before.ClaudeNarrationSkippingLine != after.ClaudeNarrationSkippingLine
}

func sameClaudeDisplayTime(a, b *time.Time) bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.Equal(*b)
}

func isTaskNotification(prompt string) bool {
	return conversation.IsTaskNotification(prompt)
}

// activityForTool formats the Activity field for a PreToolUse event.
// Falls back to "Tool: <name>" when the tool isn't one of the rich-format
// cases claudeToolCall handles.
func activityForTool(p claudePayload) string {
	return claudeToolCall(p).activity()
}

func claudeToolCall(p claudePayload) toolCall {
	name := p.ToolName
	in := p.ToolInput
	get := func(k string) string {
		if v, ok := in[k].(string); ok {
			return v
		}
		return ""
	}
	switch name {
	case "Edit", "Write", "MultiEdit", "NotebookEdit":
		return toolCall{word: "Edit", arg: get("file_path"), path: true}
	case "Read":
		return toolCall{word: "Read", arg: get("file_path"), path: true}
	case "Bash":
		return toolCall{word: "Bash", arg: get("command")}
	case "Task":
		return toolCall{word: "Agent", arg: get("description")}
	case "Grep", "Glob":
		return toolCall{word: "Search", arg: get("pattern")}
	default:
		return toolCall{text: name}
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

// isIdleWaitingNotification reports whether a Notification message is
// the idle-waiting variant ("Claude is waiting for your input") rather
// than a genuine permission/approval prompt. Claude fires both through
// the same hook, but only the latter should flip the pane to blocked.
// The idle-waiting variant typically arrives after Stop and means the
// agent finished its turn — keeping state=done is the correct
// rendering.
func isIdleWaitingNotification(msg string) bool {
	return strings.HasPrefix(strings.ToLower(strings.TrimSpace(msg)), "claude is waiting")
}

func truncatePath(p string) string {
	if p == "" {
		return ""
	}
	return cutRunes(filepath.Base(p), activityRunes)
}

// loadTranscriptTail reads up to ~64 KiB from the end of the transcript
// file. Missing or unreadable transcripts must not fail the hook, so any
// error returns (nil, nil).
//
// 64 KiB (16× the original 4 KiB) is chosen empirically: Claude appends
// many post-message metadata records (attachment, queue-operation,
// system, last-prompt, custom-title, agent-name, permission-mode,
// pr-link, bridge-session, agent-color) AFTER the last assistant
// message. In observed transcripts up to ~1 MB, the trailing assistant
// message landed within ~32 KiB of EOF. 4 KiB undersized; 64 KiB covers
// the empirical worst case while staying small enough that the hot path
// remains well under the <20 ms latency budget.
func loadTranscriptTail(path string) ([]byte, error) {
	if path == "" {
		return nil, nil
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, nil
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, nil
	}
	const tailSize = 64 * 1024
	offset := info.Size() - tailSize
	if offset < 0 {
		offset = 0
	}
	if _, err := f.Seek(offset, io.SeekStart); err != nil {
		return nil, nil
	}
	data, err := io.ReadAll(io.LimitReader(f, tailSize))
	if err != nil {
		return nil, nil
	}
	return data, nil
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

// claudeNarration is one visible narration block read from a Claude transcript.
type claudeNarration struct {
	text      string
	timestamp time.Time
}

// claudeTranscriptReadLimit bounds one transcript read. A line longer than it is
// skipped whole, the way Codex rollout reads skip oversized lines.
const claudeTranscriptReadLimit = 1 << 20

// readClaudeNarration returns the visible narration written to a Claude
// transcript after offset, and the offset the next read resumes from. Only
// complete lines are consumed, so a line still being written is read whole
// later.
func readClaudeNarration(path string, offset int64, skipping bool) ([]claudeNarration, int64, bool, error) {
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
		// The transcript was replaced or truncated. Resume at its new end
		// rather than replay lines that may already have been said.
		return nil, info.Size(), false, nil
	}
	available := min(info.Size()-offset, claudeTranscriptReadLimit)
	if available == 0 {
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
		if len(data) >= claudeTranscriptReadLimit {
			return nil, offset + int64(len(data)), true, nil
		}
		return nil, offset, false, nil
	}
	var narrations []claudeNarration
	for _, line := range bytes.Split(data[:lastNewline], []byte{'\n'}) {
		narrations = append(narrations, claudeNarrationsInLine(line)...)
	}
	return narrations, offset + int64(lastNewline+1), false, nil
}

// claudeNarrationsInLine returns the visible narration blocks in one transcript
// line. Claude Code shows a thinking block that has text as plain text; a
// redacted one has empty text and stays hidden. Only assistant records count,
// because api-request-blob records repeat the same blocks.
func claudeNarrationsInLine(line []byte) []claudeNarration {
	if !bytes.Contains(line, []byte(`"thinking"`)) {
		return nil
	}
	var rec struct {
		Type      string `json:"type"`
		Timestamp string `json:"timestamp"`
		Message   struct {
			Content []struct {
				Type     string `json:"type"`
				Thinking string `json:"thinking"`
			} `json:"content"`
		} `json:"message"`
	}
	if err := json.Unmarshal(line, &rec); err != nil || rec.Type != "assistant" {
		return nil
	}
	timestamp, _ := time.Parse(time.RFC3339Nano, rec.Timestamp)
	var narrations []claudeNarration
	for _, block := range rec.Message.Content {
		text := strings.TrimSpace(block.Thinking)
		if block.Type == "thinking" && text != "" {
			narrations = append(narrations, claudeNarration{text: text, timestamp: timestamp})
		}
	}
	return narrations
}

// seedClaudeNarration starts the cursor at the transcript's current end, so a
// new prompt never says narration written before it.
func seedClaudeNarration(pane *state.PaneState, path string) {
	if path == "" {
		return
	}
	pane.ClaudeNarrationPath = path
	pane.ClaudeNarrationOffset = claudeTranscriptSize(path)
	pane.ClaudeNarrationSkippingLine = false
}

// claudeTranscriptSize is 0 for a transcript Claude has not written yet, so its
// first lines are read when they arrive.
func claudeTranscriptSize(path string) int64 {
	info, err := os.Stat(path)
	if err != nil {
		return 0
	}
	return info.Size()
}

// addClaudeNarration records the thinking written since the pane's cursor as
// thinking entries and moves the cursor past it. A cursor that belongs to another
// transcript restarts at that transcript's end.
func addClaudeNarration(ev *state.StateEvent, pane *state.PaneState, path string, stderr io.Writer) {
	if path == "" {
		return
	}
	if pane.ClaudeNarrationPath != path {
		seedClaudeNarration(pane, path)
		return
	}
	narrations, next, skipping, err := readClaudeNarration(path, pane.ClaudeNarrationOffset, pane.ClaudeNarrationSkippingLine)
	if err != nil {
		fmt.Fprintf(stderr, "questmaster hook claude: read narration: %v\n", err)
		return
	}
	for _, narration := range narrations {
		at := narration.timestamp
		if at.IsZero() {
			at = ev.Ts
		}
		line, lineAt := pane.Narration, pane.NarrationAt
		addChatEntryAt(ev, pane, workerfeed.KindThinking, narration.text, narration.timestamp)
		pane.NoteLatestThinking(redactCredentials(narration.text), at)
		if at.After(lineAt) {
			pane.NarrationAt = at
			continue
		}
		// A say that arrived after this block was written set the line. Keep
		// the thinking entry for the Worker Log; leave the plate on the newer line.
		pane.Narration, pane.NarrationAt = line, lineAt
	}
	pane.ClaudeNarrationOffset = next
	pane.ClaudeNarrationSkippingLine = skipping
}

// ---------------------------------------------------------------------
// Codex
// ---------------------------------------------------------------------

// codexPayload mirrors the current Codex hook command input fields. The
// parser is tolerant for the same reason as Claude: Codex hook schemas are
// still moving, so missing fields should degrade the Activity snippet
// rather than break the state transition.
type codexPayload struct {
	AgentID              string                 `json:"agent_id"`
	AgentType            string                 `json:"agent_type"`
	ToolName             string                 `json:"tool_name"`
	ToolUseID            string                 `json:"tool_use_id"`
	ToolInput            map[string]interface{} `json:"tool_input"`
	ToolResponse         json.RawMessage        `json:"tool_response"`
	Prompt               string                 `json:"prompt"`
	Message              string                 `json:"message"`
	Permission           string                 `json:"permission"`
	Command              string                 `json:"command"`
	SessionID            string                 `json:"session_id"`
	TurnID               string                 `json:"turn_id"`
	Source               string                 `json:"source"`
	ThreadID             string                 `json:"thread_id"`
	ConversationID       string                 `json:"conversation_id"`
	TranscriptPath       string                 `json:"transcript_path"`
	AgentTranscriptPath  string                 `json:"agent_transcript_path"`
	LastAssistantMessage string                 `json:"last_assistant_message"`
}

var codexUUIDish = regexp.MustCompile(`[A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12}`)

func decodeCodex(data []byte) codexPayload {
	var p codexPayload
	if len(data) == 0 {
		return p
	}
	_ = json.Unmarshal(data, &p)
	return p
}

// ponytail: 1 MiB per hook; oversized rollout lines are skipped across hooks.
const codexRolloutReadLimit = 1 << 20
const maxCodexRolloutRetries = 3

type codexRolloutRead struct {
	previousPath     string
	previousOffset   int64
	previousSkipping bool
	path             string
	nextOffset       int64
	nextSkipping     bool
	commentary       []codexCommentaryEntry
}

type codexCommentaryEntry struct {
	text      string
	timestamp time.Time
}

func loadCodexRollout(r *HookRunner, sessionID, transcriptPath string) (codexRolloutRead, error) {
	rollout := codexRolloutRead{path: transcriptPath}
	if r.LoadState == nil {
		return rollout, nil
	}
	ss, err := r.LoadState(sessionID)
	if err != nil {
		return rollout, err
	}
	if ss != nil {
		pane := ss.Panes["agent"]
		rollout.previousPath = pane.CodexTranscriptPath
		rollout.previousOffset = pane.CodexTranscriptOffset
		rollout.previousSkipping = pane.CodexTranscriptSkippingLine
	}
	start := rollout.previousOffset
	skipping := rollout.previousSkipping
	if rollout.previousPath != transcriptPath {
		start = 0
		skipping = false
	}
	rollout.commentary, rollout.nextOffset, rollout.nextSkipping, err = readCodexCommentary(transcriptPath, start, skipping)
	return rollout, err
}

func readCodexCommentary(path string, offset int64, skipping bool) ([]codexCommentaryEntry, int64, bool, error) {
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
		offset = 0
		skipping = false
	}
	available := info.Size() - offset
	if available <= 0 {
		return nil, offset, skipping, nil
	}
	if available > codexRolloutReadLimit {
		available = codexRolloutReadLimit
	}
	data := make([]byte, int(available))
	n, readErr := f.ReadAt(data, offset)
	if readErr != nil && !errors.Is(readErr, io.EOF) {
		return nil, offset, skipping, readErr
	}
	data = data[:n]
	baseOffset := offset
	if skipping {
		if newline := bytes.IndexByte(data, '\n'); newline < 0 {
			return nil, offset + int64(len(data)), true, nil
		} else {
			baseOffset += int64(newline + 1)
			data = data[newline+1:]
			skipping = false
		}
	}
	lastNewline := bytes.LastIndexByte(data, '\n')
	if lastNewline < 0 {
		if !skipping && len(data) >= codexRolloutReadLimit {
			return nil, baseOffset + int64(len(data)), true, nil
		}
		return nil, baseOffset, skipping, nil
	}
	data = data[:lastNewline]
	nextOffset := baseOffset + int64(lastNewline+1)
	var commentary []codexCommentaryEntry
	// A final answer usually ends the turn and reaches the feed through Stop.
	// When input is steered into the turn after it, no Stop fires for it, so
	// it is narration instead.
	// ponytail: a read that ends between the answer and the steered input
	// drops the answer; hooks rarely fire in that sub-second gap.
	var pendingFinal *codexCommentaryEntry
	for len(data) > 0 {
		end := bytes.IndexByte(data, '\n')
		var line []byte
		if end < 0 {
			line = data
			data = nil
		} else {
			line = data[:end]
			data = data[end+1:]
		}
		if !bytes.Contains(line, []byte("AgentMessage")) && !bytes.Contains(line, []byte("UserMessage")) &&
			!bytes.Contains(line, []byte("task_complete")) {
			continue
		}
		var event struct {
			Type      string `json:"type"`
			Timestamp string `json:"timestamp"`
			Payload   struct {
				Type          string `json:"type"`
				CompletedAtMS int64  `json:"completed_at_ms"`
				Item          struct {
					Type    string `json:"type"`
					Phase   string `json:"phase"`
					Text    string `json:"text"`
					Content []struct {
						Type string `json:"type"`
						Text string `json:"text"`
					} `json:"content"`
				} `json:"item"`
			} `json:"payload"`
		}
		if json.Unmarshal(line, &event) != nil || event.Type != "event_msg" {
			continue
		}
		if event.Payload.Type == "task_complete" {
			pendingFinal = nil
			continue
		}
		if event.Payload.Type != "item_completed" {
			continue
		}
		if event.Payload.Item.Type == "UserMessage" && pendingFinal != nil {
			commentary = append(commentary, *pendingFinal)
			pendingFinal = nil
			continue
		}
		phase := event.Payload.Item.Phase
		if event.Payload.Item.Type == "AgentMessage" && (phase == "commentary" || phase == "final_answer") {
			var text strings.Builder
			for _, part := range event.Payload.Item.Content {
				if strings.EqualFold(part.Type, "Text") {
					text.WriteString(part.Text)
				}
			}
			if text.Len() == 0 {
				text.WriteString(event.Payload.Item.Text)
			}
			if text.Len() > 0 {
				timestamp := time.Time{}
				if event.Payload.CompletedAtMS > 0 {
					timestamp = time.UnixMilli(event.Payload.CompletedAtMS).UTC()
				} else if parsed, err := time.Parse(time.RFC3339Nano, event.Timestamp); err == nil {
					timestamp = parsed
				}
				entry := codexCommentaryEntry{text: text.String(), timestamp: timestamp}
				if phase == "final_answer" {
					pendingFinal = &entry
				} else {
					commentary = append(commentary, entry)
				}
			}
		}
	}
	return commentary, nextOffset, false, nil
}

func retryCodexRollout(ctx context.Context, r *HookRunner, sessionID, transcriptPath string, now time.Time, stderr io.Writer) bool {
	for attempt := 0; attempt < maxCodexRolloutRetries; attempt++ {
		rollout, err := loadCodexRollout(r, sessionID, transcriptPath)
		if err != nil {
			fmt.Fprintf(stderr, "questmaster hook codex: retry rollout read: %v\n", err)
			return false
		}
		if rollout.path == rollout.previousPath && rollout.nextOffset == rollout.previousOffset && rollout.nextSkipping == rollout.previousSkipping {
			return false
		}

		ev := state.StateEvent{Ts: now, Agent: "codex", Role: "agent", Action: "rollout"}
		conflict := false
		committed := false
		_, err = r.updateAndLog(ctx, sessionID, &ev, func(ss *state.SessionState) bool {
			pane, ok := ss.Panes["agent"]
			if !ok {
				pane = state.PaneState{Role: "agent", Agent: "codex"}
			}
			if pane.CodexTranscriptPath != rollout.previousPath || pane.CodexTranscriptOffset != rollout.previousOffset || pane.CodexTranscriptSkippingLine != rollout.previousSkipping {
				conflict = true
				return false
			}
			pane.CodexTranscriptPath = rollout.path
			pane.CodexTranscriptOffset = rollout.nextOffset
			pane.CodexTranscriptSkippingLine = rollout.nextSkipping
			for _, item := range rollout.commentary {
				addChatEntryAt(&ev, &pane, "say", item.text, item.timestamp)
			}
			ss.SeenAt = now
			ss.Panes["agent"] = pane
			committed = true
			return true
		})
		if err != nil {
			fmt.Fprintf(stderr, "questmaster hook codex: retry rollout update: %v\n", err)
			return false
		}
		if committed || !conflict {
			return false
		}
	}
	return true
}

func catchUpCodexRolloutUnderLock(ctx context.Context, r *HookRunner, sessionID, transcriptPath string, now time.Time, stderr io.Writer) {
	ev := state.StateEvent{Ts: now, Agent: "codex", Role: "agent", Action: "rollout"}
	var readErr error
	_, updateErr := r.updateAndLog(ctx, sessionID, &ev, func(ss *state.SessionState) bool {
		pane, ok := ss.Panes["agent"]
		if !ok {
			pane = state.PaneState{Role: "agent", Agent: "codex"}
		}
		offset := pane.CodexTranscriptOffset
		skipping := pane.CodexTranscriptSkippingLine
		if pane.CodexTranscriptPath != transcriptPath {
			offset = 0
			skipping = false
		}
		commentary, nextOffset, nextSkipping, err := readCodexCommentary(transcriptPath, offset, skipping)
		if err != nil {
			readErr = err
			return false
		}
		if pane.CodexTranscriptPath == transcriptPath && nextOffset == pane.CodexTranscriptOffset && nextSkipping == pane.CodexTranscriptSkippingLine {
			return false
		}
		pane.CodexTranscriptPath = transcriptPath
		pane.CodexTranscriptOffset = nextOffset
		pane.CodexTranscriptSkippingLine = nextSkipping
		for _, item := range commentary {
			addChatEntryAt(&ev, &pane, "say", item.text, item.timestamp)
		}
		ss.SeenAt = now
		ss.Panes["agent"] = pane
		return true
	})
	if readErr != nil {
		fmt.Fprintf(stderr, "questmaster hook codex: final rollout read: %v\n", readErr)
	}
	if updateErr != nil {
		fmt.Fprintf(stderr, "questmaster hook codex: final rollout update: %v\n", updateErr)
	}
}

func handleCodex(r *HookRunner, sessionID string, opts hookOptions, stderr io.Writer) {
	if opts.action == "compacting" {
		handlePreCompact(r, sessionID, opts, stderr)
		return
	}
	if opts.action == "compacted" {
		handlePostCompact(r, sessionID, opts, stderr)
		return
	}
	payload := decodeCodex(opts.stdin)
	isSubagent := payload.AgentID != ""
	threadID := codexResumeID(payload)
	now := r.Now().UTC()
	var rollout codexRolloutRead
	if payload.AgentID == "" && payload.TranscriptPath != "" &&
		(opts.action == "tool_start" || opts.action == "tool_end" || opts.action == "done") && r.LoadState != nil {
		var err error
		rollout, err = loadCodexRollout(r, sessionID, payload.TranscriptPath)
		if err != nil {
			fmt.Fprintf(stderr, "questmaster hook codex: load state for rollout: %v\n", err)
			rollout.path = ""
		}
	}

	ev := state.StateEvent{
		Ts:        now,
		Agent:     "codex",
		AgentID:   payload.AgentID,
		AgentType: payload.AgentType,
		Role:      "agent",
		Action:    opts.action,
	}
	if opts.action == "starting" && sessionStartIsCompaction(payload.Source) {
		// The SessionStart a compaction re-fires: it ends an open compaction as done.
		ev.Fields = map[string]interface{}{"source": "compact"}
	}

	var (
		setState     string
		setActivity  string
		setTool      string
		clearTool    bool
		lastKind     string
		finalMessage string
		call         toolCall // the tool call of a tool_start
		reason       string   // what a blocked agent waits on
	)

	switch opts.action {
	case "starting":
		lastKind = "SessionStart"
		// A compaction keeps the pane's state and snippet.
		if !sessionStartIsCompaction(payload.Source) {
			setState = "starting"
			setActivity = "started"
		}
	case "working":
		setState = "working"
		lastKind = "UserPromptSubmit"
	case "tool_start":
		setState = "working"
		call = codexToolCall(payload)
		setActivity = call.activity()
		setTool = payload.ToolName
		lastKind = "PreToolUse"
		if isCodexRequestUserInputTool(payload.ToolName) {
			setState = "blocked"
			call, reason = codexRequestUserInput(payload)
			setActivity = call.activity()
		}
	case "tool_end":
		setState = "working"
		clearTool = true
		lastKind = "PostToolUse"
	case "permission":
		setState = "blocked"
		var wait toolCall
		wait, reason = codexPermission(payload)
		setActivity = wait.activity()
		lastKind = "PermissionRequest"
	case "done":
		setState = "done"
		finalMessage = payload.LastAssistantMessage
		if finalMessage == "" {
			if tail, err := r.LoadTranscriptTail(payload.TranscriptPath); err == nil && len(tail) > 0 {
				finalMessage = saidText(tail)
			}
		}
		if finalMessage != "" {
			setActivity = truncatePromptLine(finalMessage)
		}
		lastKind = "Stop"
	case "interrupted":
		// The turn ended with no reply: what the agent said last is not one.
		setState = "idle"
		setActivity = interruptedActivity
		lastKind = "Interrupt"
	case "subagent_start":
		lastKind = "SubagentStart"
	case "subagent_stop":
		lastKind = "SubagentStop"
	default:
		fmt.Fprintf(stderr, "questmaster hook codex: unknown action %q\n", opts.action)
		return
	}
	setActivity = redactCredentials(setActivity)
	ev.State = setState
	ev.Activity = setActivity
	ev.Tool = setTool
	ev.Kind = lastKind

	// Read outside the state lock, like the rollout above.
	subagentName := ""
	if opts.action == "subagent_start" {
		subagentName = codexSubagentName(payload.TranscriptPath, payload.AgentID)
	}

	firstPrompt := false
	rolloutConflict := false
	// The native payload identifies the thread that fired the hook. Older
	// hook versions can report the same ID through the existing fallbacks.
	conversationID := payload.SessionID
	if conversationID == "" {
		conversationID = threadID
	}
	health := nativeConversationObservation(opts, payload.Source, conversationID, payload.AgentID, payload.TranscriptPath, now)
	commandKey := ""
	if payload.AgentID == "" && opts.action == "tool_start" {
		commandKey = toolCommandKey("codex", payload.ToolName, payload.ToolInput)
	}
	var completed *completedTool
	// The user's prompt is read before the state write, which marks a handoff launch's first turn as seen.
	var convoEntry state.ConversationEntry
	var convoOK bool
	if !isSubagent {
		switch opts.action {
		case "working":
			convoEntry, convoOK = userPromptEntry(r, sessionID, payload.Prompt, now, agentWorking(r, sessionID))
		case "done":
			convoEntry, convoOK = agentReplyEntry(r, sessionID, finalMessage, now)
		}
	}
	appendErr, mutateErr := r.updateAndLog(opts.ctx, sessionID, &ev, health.with(func(ss *state.SessionState) bool {
		role := "agent"
		pane, exists := ss.Panes[role]
		isOvertaken := overtaken(now, pane.LastEvent)
		if isOvertaken {
			markOvertaken(&ev)
			if opts.action == "starting" || opts.action == "working" || opts.action == "done" || opts.action == "interrupted" {
				return false
			}
			setState, setActivity, setTool, lastKind = "", "", "", ""
			clearTool = false
		}
		if opts.action == "interrupted" && endsPastTurn(payload.TurnID, pane.CodexTurnID, pane.CodexPastTurnID) {
			markOvertaken(&ev)
			return false
		}
		ss.SeenAt = now
		if !exists {
			pane = state.PaneState{Role: role, Agent: "codex"}
		}
		pane.SubagentWake = cloneSubagentWake(pane.SubagentWake)
		prev := struct {
			State, Activity, Tool, LastKind string
			LastEvent, WorkingSince         time.Time
			LastChatStatus, CodexTurnID     string
			CodexTranscriptPath             string
			CodexTranscriptOffset           int64
			CodexTranscriptSkippingLine     bool
			LastChatAt                      time.Time
		}{pane.State, pane.Activity, pane.Tool, pane.LastKind, pane.LastEvent, pane.WorkingSince, pane.LastChatStatus, pane.CodexTurnID, pane.CodexTranscriptPath, pane.CodexTranscriptOffset, pane.CodexTranscriptSkippingLine, pane.LastChatAt}
		prevSubagentWake := cloneSubagentWake(pane.SubagentWake)
		prevRunningTools := slices.Clone(pane.RunningTools)
		prevActiveSubagents := maps.Clone(pane.ActiveSubagents)
		prevNarration := pane.Narration
		if !isSubagent && !isOvertaken {
			if hasSubagentWake(pane) && setActivity == "" {
				pane.Activity = pane.SubagentWake.Activity
			}
			clearSubagentWake(&pane)
		}
		// An async question returns at once and leaves the question open, so the session keeps
		// waiting on the user through the tool's end and the Stop that ends the turn, until the
		// next prompt. A tool started after it shows that work, and its turn ends done.
		keepOpenQuestion := !isSubagent && !isOvertaken && prev.State == "blocked" &&
			strings.HasPrefix(pane.Activity, "Question: ") &&
			(opts.action == "tool_end" && (isCodexAsyncQuestionTool(payload.ToolName) || isCodexAsyncQuestionTool(pane.Tool)) ||
				// Only the async question is still blocked after its tool ended.
				opts.action == "done" && pane.LastKind == "PostToolUse")
		if keepOpenQuestion {
			setState, setActivity = "", ""
			ev.State, ev.Activity = prev.State, ""
		}
		clearStaleQuestionActivity := !isOvertaken && !keepOpenQuestion && opts.action == "tool_end" &&
			isCodexRequestUserInputTool(pane.Tool) && strings.HasPrefix(pane.Activity, "Question: ")
		if payload.AgentID == "" {
			if opts.action == "working" || opts.action == "done" || opts.action == "interrupted" {
				state.ClearRunningTools(&pane)
			}
			if opts.action == "working" {
				pane.CodexTurnID, pane.CodexPastTurnID = startTurn(payload.TurnID, pane.CodexTurnID, pane.CodexPastTurnID)
			}
			if opts.action == "interrupted" {
				// The next turn's own status entry must not be skipped as a repeat.
				pane.LastChatStatus = ""
			}
			if opts.action == "tool_start" {
				state.StartRunningTool(&pane, payload.ToolName, payload.ToolUseID, commandKey, now)
			}
			if opts.action == "tool_end" {
				if ended, duration, matched := state.EndRunningTool(&pane, payload.ToolName, payload.ToolUseID, now); matched {
					completed = &completedTool{tool: ended.Tool, command: ended.Command, duration: duration, waitedForInput: ended.WaitedForInput}
				}
			}
		}
		if rollout.path != "" {
			if pane.CodexTranscriptPath == rollout.previousPath && pane.CodexTranscriptOffset == rollout.previousOffset && pane.CodexTranscriptSkippingLine == rollout.previousSkipping {
				pane.CodexTranscriptPath = rollout.path
				pane.CodexTranscriptOffset = rollout.nextOffset
				pane.CodexTranscriptSkippingLine = rollout.nextSkipping
				for _, item := range rollout.commentary {
					addChatEntryAt(&ev, &pane, "say", item.text, item.timestamp)
				}
			} else {
				rolloutConflict = true
			}
		}

		// Only the first prompt (pane still "starting") is worth a manifest
		// title check; steady-state prompts never touch it.
		firstPrompt = opts.action == "working" && prev.State == "starting"
		setState = suppressSpuriousStartingRegression(setState, prev.State, prev.LastKind)
		restoreState, restoreActivity, restoreWake := "", "", false
		if isSubagent && opts.action == "subagent_stop" && !isOvertaken {
			restoreState, restoreActivity, restoreWake = finishSubagentWake(&pane, payload.AgentID)
		} else if isSubagent && setState == "working" &&
			(prev.State != "working" || hasSubagentWake(pane)) {
			rememberSubagentWake(&pane, payload.AgentID, prev.State, prev.Activity)
		}

		if restoreWake {
			pane.State = restoreState
		} else if setState != "" {
			pane.State = setState
		}
		if pane.State == "blocked" {
			state.MarkRunningToolsWaitedForInput(&pane)
		}
		normalizeHookWorkingSince(&pane, prev.State, prev.LastEvent, now)
		if restoreWake {
			pane.Activity = restoreActivity
		} else if setActivity != "" {
			pane.Activity = setActivity
		} else if clearStaleQuestionActivity {
			pane.Activity = ""
		}
		if setTool != "" {
			pane.Tool = setTool
		} else if clearTool && !(opts.action == "tool_end" && payload.AgentID == "") {
			pane.Tool = ""
		}
		if lastKind != "" {
			pane.LastKind = lastKind
		}
		if !isOvertaken {
			pane.LastEvent = now
			pane.Seq = now.UnixNano()
		}
		pane.Agent = "codex"
		pane.Role = role
		if opts.action == "tool_end" {
			addCodexSubagentTask(&ev, &pane, payload)
		}
		if opts.action == "subagent_start" || opts.action == "subagent_stop" {
			updateSubagentChat(&pane, &ev, opts.action, payload.AgentID, payload.AgentType, subagentName)
		}
		if payload.AgentID == "" {
			if opts.action == "done" && finalMessage != "" && (pane.State == "done" || keepOpenQuestion) {
				addChatEntry(&ev, &pane, "message", finalMessage)
			}
			if opts.action == "tool_start" && payload.ToolName != "" {
				if pane.State != prev.State {
					addVisibleStatus(&ev, &pane, pane.State, reason)
				}
				if !isSubagentSpawnTool("codex", payload.ToolName) {
					addActionEntry(&ev, &pane, payload.ToolName, call.detail(opts.cwd), time.Time{})
				}
			}
			if opts.action != "tool_start" && pane.State != prev.State {
				addVisibleStatus(&ev, &pane, pane.State, reason)
			}
		}
		if restoreWake {
			ev.State = pane.State
			ev.Activity = pane.Activity
			addVisibleStatus(&ev, &pane, pane.State, restoreActivity)
		}
		ss.Panes[role] = pane

		if pane.State == prev.State &&
			pane.Activity == prev.Activity &&
			pane.Tool == prev.Tool &&
			pane.LastKind == prev.LastKind &&
			pane.WorkingSince.Equal(prev.WorkingSince) &&
			pane.LastChatStatus == prev.LastChatStatus &&
			pane.CodexTurnID == prev.CodexTurnID &&
			pane.CodexTranscriptPath == prev.CodexTranscriptPath &&
			pane.CodexTranscriptOffset == prev.CodexTranscriptOffset &&
			pane.CodexTranscriptSkippingLine == prev.CodexTranscriptSkippingLine &&
			sameSubagentWake(prevSubagentWake, pane.SubagentWake) &&
			pane.LastChatAt.Equal(prev.LastChatAt) &&
			pane.Narration == prevNarration &&
			maps.Equal(pane.ActiveSubagents, prevActiveSubagents) &&
			slices.Equal(pane.RunningTools, prevRunningTools) {
			return false
		}
		return true
	}))
	if appendErr != nil {
		fmt.Fprintf(stderr, "questmaster hook codex: append event: %v\n", appendErr)
	}
	if mutateErr != nil {
		fmt.Fprintf(stderr, "questmaster hook codex: update state: %v\n", mutateErr)
	}
	r.recordToolDuration(opts.ctx, "codex", completed, stderr)
	recordConversationEntry(opts.ctx, r, sessionID, convoEntry, convoOK, stderr)
	if !isSubagent {
		if endsConversation(opts.action, payload.Source) {
			clearQueuedConversation(opts.ctx, r, sessionID, stderr)
		}
		resolveCodexQueued(opts.ctx, r, sessionID, payload.TranscriptPath, stderr)
	}
	if rolloutConflict && mutateErr == nil && retryCodexRollout(opts.ctx, r, sessionID, payload.TranscriptPath, now, stderr) {
		if opts.action == "done" {
			catchUpCodexRolloutUnderLock(opts.ctx, r, sessionID, payload.TranscriptPath, now, stderr)
		} else {
			fmt.Fprintf(stderr, "questmaster hook codex: rollout offset changed during %d retries\n", maxCodexRolloutRetries)
		}
	}
	if firstPrompt {
		maybeDeriveTitle(opts.ctx, r, sessionID, payload.Prompt, stderr)
	}
	if threadID != "" && opts.action != "subagent_start" && opts.action != "subagent_stop" {
		captureResumeID(opts.ctx, r, stderr, sessionID, "codex_thread_id", "CODEX_THREAD_ID", threadID, "codex")
	}
}

func codexResumeID(p codexPayload) string {
	for _, candidate := range []string{
		os.Getenv("CODEX_THREAD_ID"),
		p.ThreadID,
		p.SessionID,
		p.ConversationID,
		codexResumeIDFromTranscriptPath(p.TranscriptPath),
		codexResumeIDFromTranscriptPath(p.AgentTranscriptPath),
	} {
		if id := cleanCodexResumeID(candidate); id != "" {
			return id
		}
	}
	return ""
}

func codexResumeIDFromTranscriptPath(transcriptPath string) string {
	transcriptPath = strings.TrimSpace(transcriptPath)
	if transcriptPath == "" {
		return ""
	}
	return codexUUIDish.FindString(filepath.Base(transcriptPath))
}

func cleanCodexResumeID(id string) string {
	return state.SanitizeResumeID(strings.TrimSpace(id))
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

// codexPermission is the wait a permission request starts, and its reason: "" when
// the payload names nothing to permit.
func codexPermission(p codexPayload) (toolCall, string) {
	text := strings.TrimSpace(p.Message)
	if text == "" {
		text = codexToolInputString(p.ToolInput, "command", "cmd")
	}
	if text == "" {
		text = strings.TrimSpace(p.Command)
	}
	if text == "" {
		text = strings.TrimSpace(p.Permission)
	}
	wait := toolCall{word: "Permission", arg: text}
	reason := wait.line("")
	if text == "" {
		wait.arg = "Permission required"
	}
	return wait, reason
}

// codexRequestUserInput is the wait a question starts, and its reason: "" when the
// payload has no question text.
func codexRequestUserInput(p codexPayload) (toolCall, string) {
	text := askUserQuestionText(p.ToolInput)
	if text == "" {
		// request_user_input_async names each question by its title.
		if qs, ok := p.ToolInput["questions"].([]interface{}); ok && len(qs) > 0 {
			if first, ok := qs[0].(map[string]interface{}); ok {
				text, _ = first["title"].(string)
			}
		}
	}
	if text == "" {
		text = strings.TrimSpace(p.Message)
	}
	if text == "" {
		text = strings.TrimSpace(p.Prompt)
	}
	wait := toolCall{word: "Question", arg: text}
	reason := wait.line("")
	if text == "" {
		wait.arg = "User input requested"
	}
	return wait, reason
}

// isCodexRequestUserInputTool reports a Codex tool that asks the user: request_user_input waits
// for the answer, and request_user_input_async returns at once and leaves the question open.
func isCodexRequestUserInputTool(name string) bool {
	name = strings.ToLower(strings.TrimSpace(name))
	return name == "request_user_input" || strings.HasSuffix(name, ".request_user_input") || isCodexAsyncQuestionTool(name)
}

func isCodexAsyncQuestionTool(name string) bool {
	name = strings.ToLower(strings.TrimSpace(name))
	return name == "request_user_input_async" || strings.HasSuffix(name, ".request_user_input_async")
}

func activityForCodexTool(p codexPayload) string {
	return codexToolCall(p).activity()
}

func codexToolCall(p codexPayload) toolCall {
	name := p.ToolName
	in := p.ToolInput
	switch name {
	case "Edit", "Write", "MultiEdit", "NotebookEdit", "apply_patch":
		return toolCall{word: "Edit", arg: codexToolInputString(in, "file_path", "path"), path: true}
	case "Read":
		return toolCall{word: "Read", arg: codexToolInputString(in, "file_path", "path"), path: true}
	case "Bash", "Shell", "shell", "exec_command":
		return toolCall{word: "Bash", arg: codexToolInputString(in, "command", "cmd")}
	case "Task":
		return toolCall{word: "Agent", arg: codexToolInputString(in, "description", "prompt")}
	case "Grep", "Glob", "Search", "rg":
		return toolCall{word: "Search", arg: codexToolInputString(in, "pattern", "query")}
	default:
		return toolCall{text: name}
	}
}

func codexToolInputString(in map[string]interface{}, keys ...string) string {
	for _, k := range keys {
		if v, ok := in[k].(string); ok {
			return strings.TrimSpace(v)
		}
	}
	return ""
}

// ---------------------------------------------------------------------
// Pi
// ---------------------------------------------------------------------

type piPayload struct {
	ID                    string                  `json:"id"`
	SessionID             string                  `json:"session_id"`
	PiSessionID           string                  `json:"pi_session_id"`
	StartReason           string                  `json:"start_reason"`
	CompactionReason      string                  `json:"compaction_reason"`
	TokensBefore          int64                   `json:"tokens_before"`
	SessionFile           string                  `json:"session_file"`
	Recent                []string                `json:"recent"`
	Snippet               string                  `json:"snippet"`
	Progress              *string                 `json:"progress"`
	Busy                  bool                    `json:"busy"`
	Text                  string                  `json:"text"`
	Prompt                string                  `json:"prompt"`
	PromptText            string                  `json:"prompt_text"`
	CardWaiting           bool                    `json:"card_waiting"`
	StopReason            string                  `json:"stopReason"`
	ErrorMessage          string                  `json:"errorMessage"`
	OccurredAtMS          int64                   `json:"occurred_at_ms"`
	Model                 interface{}             `json:"model"`
	Thinking              interface{}             `json:"thinking"`
	Context               interface{}             `json:"context"`
	Turn                  interface{}             `json:"turn"`
	Usage                 interface{}             `json:"usage"`
	SubagentID            string                  `json:"subagent_id"`
	AgentType             string                  `json:"agent_type"`
	Description           string                  `json:"description"` // a sub-agent's task, on its start
	ToolName              string                  `json:"toolName"`
	ToolNameSnake         string                  `json:"tool_name"`
	Name                  string                  `json:"name"`
	ToolCallID            string                  `json:"tool_call_id"`
	Args                  interface{}             `json:"args"`
	Arguments             interface{}             `json:"arguments"`
	Input                 interface{}             `json:"input"`
	Tool                  piToolPayload           `json:"tool"`
	Message               interface{}             `json:"message"`
	Messages              []interface{}           `json:"messages"`
	AssistantMessageEvent piAssistantMessageEvent `json:"assistantMessageEvent"`
}

type piToolPayload struct {
	Name          string      `json:"name"`
	ToolName      string      `json:"toolName"`
	ToolNameSnake string      `json:"tool_name"`
	Summary       string      `json:"summary"`
	Args          interface{} `json:"args"`
	Arguments     interface{} `json:"arguments"`
	Input         interface{} `json:"input"`
}

type piAssistantMessageEvent struct {
	Type    string      `json:"type"`
	Delta   interface{} `json:"delta"`
	Content interface{} `json:"content"`
}

func decodePi(data []byte) (piPayload, error) {
	var p piPayload
	if len(data) == 0 {
		return p, nil
	}
	if err := json.Unmarshal(data, &p); err != nil {
		return piPayload{}, err
	}
	return p, nil
}

func handlePi(r *HookRunner, sessionID string, opts hookOptions, stderr io.Writer) {
	if opts.action == "batch" {
		var batch struct {
			Events []struct {
				Action  string          `json:"action"`
				Payload json.RawMessage `json:"payload"`
			} `json:"events"`
		}
		if err := json.Unmarshal(opts.stdin, &batch); err != nil {
			fmt.Fprintf(stderr, "questmaster hook %s: decode batch: %v\n", opts.agent, err)
			return
		}
		if len(batch.Events) > 32 {
			fmt.Fprintf(stderr, "questmaster hook %s: batch has %d events, maximum is 32\n", opts.agent, len(batch.Events))
			return
		}
		prepared := make([]preparedPiEvent, 0, len(batch.Events))
		for _, event := range batch.Events {
			batchOpts := opts
			batchOpts.action = event.Action
			batchOpts.stdin = event.Payload
			item, ok := preparePiLike(r, sessionID, batchOpts, stderr, opts.agent)
			if !ok {
				return
			}
			prepared = append(prepared, item)
		}
		applyPiBatch(opts.ctx, r, sessionID, prepared, stderr, opts.agent)
		return
	}
	handlePiLike(r, sessionID, opts, stderr, opts.agent)
}

type preparedPiEvent struct {
	event           *state.StateEvent
	mutate          func(*state.SessionState) bool
	after           func()
	recordCompleted func()
}

func applyPiBatch(ctx context.Context, r *HookRunner, sessionID string, prepared []preparedPiEvent, stderr io.Writer, agentName string) {
	events := make([]*state.StateEvent, len(prepared))
	for i := range prepared {
		events[i] = prepared[i].event
	}
	err := r.updateAndLogEvents(ctx, sessionID, events, func(ss *state.SessionState) bool {
		changed := false
		for i := range prepared {
			if trackCompaction(prepared[i].event, trackWorkerAttention(prepared[i].event, prepared[i].mutate))(ss) {
				changed = true
			}
		}
		return changed
	})
	if err != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: update batch: %v\n", agentName, err)
		return
	}
	for i := range prepared {
		if prepared[i].after != nil {
			prepared[i].after()
		}
		if prepared[i].recordCompleted != nil {
			prepared[i].recordCompleted()
		}
	}
}

// handlePiLike processes a Pi-style activity event for the named agent. The
// tolerant payload parser is shared so other Pi-style harnesses can reuse it.
func handlePiLike(r *HookRunner, sessionID string, opts hookOptions, stderr io.Writer, agentName string) {
	prepared, ok := preparePiLike(r, sessionID, opts, stderr, agentName)
	if !ok {
		return
	}
	appendErr, updateErr := r.updateAndLog(opts.ctx, sessionID, prepared.event, prepared.mutate)
	if appendErr != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: append event: %v\n", agentName, appendErr)
	}
	if updateErr != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: update state: %v\n", agentName, updateErr)
	}
	if prepared.after != nil {
		prepared.after()
	}
	if prepared.recordCompleted != nil {
		prepared.recordCompleted()
	}
}

const piOccurredAtWindow = 5 * time.Minute

// piRunEnded reports whether a Pi action closes an agent run. agent_settled is the
// idle signal, sent once Pi will not run again on its own. agent_end still closes
// a run for sidecars loaded before agent_settled existed.
func piRunEnded(action string) bool {
	return action == "agent_end" || action == "agent_settled"
}

func preparePiLike(r *HookRunner, sessionID string, opts hookOptions, stderr io.Writer, agentName string) (preparedPiEvent, bool) {
	payload, err := decodePi(opts.stdin)
	if err != nil {
		fmt.Fprintf(stderr, "questmaster hook %s: decode payload: %v\n", agentName, err)
		return preparedPiEvent{}, false
	}
	now := r.Now().UTC()
	if opts.action == "session_shutdown" && r.switchingToTUI(sessionID, now) {
		return preparedPiEvent{
			event:  &state.StateEvent{Ts: now, Agent: agentName, Role: "agent", Action: opts.action},
			mutate: func(*state.SessionState) bool { return false },
		}, true
	}
	if opts.action == "progress" {
		return preparedPiEvent{
			event: &state.StateEvent{Ts: now, Agent: agentName, Role: "agent", Action: opts.action},
			mutate: func(ss *state.SessionState) bool {
				pane := ss.Panes["agent"]
				if payload.Progress == nil || pane.Agent != agentName || pane.State != "working" || overtaken(now, pane.LastEvent) {
					return false
				}
				label := state.CapNarration(redactCredentials(*payload.Progress))
				if label == pane.PiProgress {
					return false
				}
				pane.PiProgress = label
				ss.Panes["agent"] = pane
				return true
			},
		}, true
	}
	occurredAt := now
	if payload.OccurredAtMS > 0 {
		candidate := time.UnixMilli(payload.OccurredAtMS).UTC()
		if delta := candidate.Sub(now); delta >= -piOccurredAtWindow && delta <= piOccurredAtWindow {
			occurredAt = candidate
		}
	}
	if opts.action == "thinking" {
		// One completed thinking block: its feed entry, and the plate and chat time a
		// Claude thinking block sets. Pi sends thinking in batches, so a batch is one
		// state write.
		text := piAssistantMessageText(payload)
		event := &state.StateEvent{Ts: now, Agent: agentName, Role: "agent", Action: opts.action}
		appendThinkingEntry(event, text, occurredAt)
		return preparedPiEvent{event: event, mutate: func(ss *state.SessionState) bool {
			if strings.TrimSpace(text) == "" {
				return false
			}
			state.NoteThinking(ss, redactCredentials(text), now, occurredAt)
			return true
		}}, true
	}
	if opts.action == piMessageQueuedAction || opts.action == piMessageTakenAction || opts.action == piMessageDroppedAction {
		return preparePiMessageReceipt(r, sessionID, opts, payload, now, occurredAt, stderr, agentName), true
	}
	piSessionID := strings.TrimSpace(payload.PiSessionID)
	if opts.action == "compacting" {
		event := &state.StateEvent{Ts: now, Agent: agentName, Role: "agent", Action: opts.action, Kind: "session_before_compact"}
		return preparedPiEvent{event: event, mutate: compactingMutate(event, agentName, payload.CompactionReason)}, true
	}
	if opts.action == compactFailedAction {
		// The compaction failed or was cancelled; trackCompaction closes the overlay.
		return preparedPiEvent{
			event:  &state.StateEvent{Ts: now, Agent: agentName, Role: "agent", Action: opts.action, Kind: "session_compact_failed"},
			mutate: func(*state.SessionState) bool { return false },
		}, true
	}
	if opts.action == "compacted" {
		health := healthObservation{
			agent: agentName, conversation: piSessionID, launchID: opts.launchID, at: occurredAt, compacted: true,
			automatic:    payload.CompactionReason == "threshold" || payload.CompactionReason == "overflow",
			tokensBefore: max(payload.TokensBefore, 0),
		}
		return preparedPiEvent{
			event:  &state.StateEvent{Ts: now, Agent: agentName, Role: "agent", Action: opts.action, Kind: "session_compact"},
			mutate: health.apply,
		}, true
	}
	lastKind := opts.action

	var (
		setState    string
		setActivity string
		setTool     string
		clearTool   bool
		call        toolCall // the tool call of a tool_execution_start
		reason      string   // what a blocked agent waits on
	)

	switch opts.action {
	case "session_start":
		setState = "starting"
		setActivity = "started"
	case "before_agent_start":
		setState = "starting"
		if strings.TrimSpace(payload.Prompt) == "" && strings.TrimSpace(payload.Text) == "" {
			setActivity = "started"
		}
	case "agent_start":
		setState = "working"
		lastKind = "agent_start"
	case "message_update", "message_end":
		setState = "working"
		if text := piAssistantMessageText(payload); text != "" {
			setActivity = truncatePromptLine(text)
		}
	case "say":
		setState = "working"
		setActivity = truncatePromptLine(piAssistantMessageText(payload))
		lastKind = "say"
	case "tool_execution_start":
		setState = "working"
		setTool = piToolName(payload)
		call = piToolCall(payload)
		setActivity = call.activity()
	case "subagent_start":
		lastKind = "SubagentStart"
	case "subagent_stop":
		lastKind = "SubagentStop"
	case "tool_execution_end":
		setState = "working"
		clearTool = true
	case "turn_end":
		clearTool = true
	case "waiting_for_user":
		setState = "blocked"
		setTool = piToolName(payload)
		wait := toolCall{word: "Question", arg: piQuestionText(payload)}
		setActivity, reason = wait.activity(), wait.line("")
		lastKind = "waiting_for_user"
	case "agent_end", "agent_settled":
		setState = "done"
		clearTool = true
		if !piAgentEndAborted(payload) {
			if errorMessage := piAgentEndError(payload); errorMessage != "" {
				setState = "blocked"
				setActivity = truncatePromptLine("Error: " + errorMessage)
				reason = toolCall{word: "Error", arg: errorMessage}.line("")
			} else if text := piAssistantMessageText(payload); text != "" {
				activity := strings.TrimSpace(payload.Snippet)
				if activity == "" || !strings.Contains(text, activity) {
					activity = text
				}
				setActivity = truncatePromptLine(activity)
			}
		}
	case "ui_prompt_end":
		// A dialog ends the wait for the user. Whether the agent is working again
		// depends on whether a run is still open when the dialog closes.
		setState = "done"
		if payload.Busy {
			setState = "working"
		}
	case "session_shutdown":
		setState = "stopped"
		clearTool = true
	default:
		fmt.Fprintf(stderr, "questmaster hook %s: unknown action %q\n", agentName, opts.action)
		return preparedPiEvent{}, false
	}
	setActivity = redactCredentials(setActivity)
	var after func()
	if opts.action == "session_start" || opts.action == "before_agent_start" {
		piPrompt := payload.Prompt
		if strings.TrimSpace(piPrompt) == "" {
			piPrompt = payload.Text
		}
		after = func() { maybeDeriveTitle(opts.ctx, r, sessionID, piPrompt, stderr) }
	}
	if opts.action == "session_shutdown" {
		after = func() { clearAdoptedAgentOnExit(opts.ctx, r, stderr, sessionID, agentName) }
	}
	if (opts.action == "session_start" && payload.StartReason != "reload") || opts.action == "session_shutdown" {
		// The conversation ended: nothing queued in it is waited for.
		previous := after
		after = func() {
			if previous != nil {
				previous()
			}
			clearQueuedConversation(opts.ctx, r, sessionID, stderr)
		}
	}
	// The conversation: the user's prompt when a run starts, the final reply when it ends. The
	// prompt is read here, before the batch's state write marks a handoff launch's first turn as seen.
	var convoEntry state.ConversationEntry
	var convoOK bool
	switch {
	case opts.action == "before_agent_start":
		prompt := payload.PromptText
		if strings.TrimSpace(prompt) == "" {
			prompt = payload.Prompt // an extension that predates prompt_text
		}
		// A card already reported as queued is in the conversation: this run is its take.
		if !payload.CardWaiting {
			convoEntry, convoOK = userPromptEntry(r, sessionID, prompt, occurredAt, false)
		}
	case piRunEnded(opts.action) && !piAgentEndAborted(payload) && piAgentEndError(payload) == "":
		convoEntry, convoOK = agentReplyEntry(r, sessionID, piAssistantMessageText(payload), occurredAt)
	}
	if convoOK {
		previous := after
		after = func() {
			if previous != nil {
				previous()
			}
			recordConversationEntry(opts.ctx, r, sessionID, convoEntry, true, stderr)
		}
	}
	var completed *completedTool

	recent, hasRecent := piRecentForAction(opts.action, payload)
	sessionFile := strings.TrimSpace(payload.SessionFile)
	commandKey := ""
	if opts.action == "tool_execution_start" {
		commandKey = toolCommandKey(agentName, piToolName(payload), piToolArgs(payload))
	}

	ev := &state.StateEvent{
		Ts:       now,
		Agent:    agentName,
		Role:     "agent",
		Action:   opts.action,
		State:    setState,
		Activity: setActivity,
		Tool:     setTool,
		Kind:     lastKind,
	}
	if sessionFile != "" || piSessionID != "" || hasRecent || payload.Model != nil || payload.Thinking != nil || payload.Context != nil || payload.Turn != nil || payload.Usage != nil {
		fields := make(map[string]interface{}, 8)
		if sessionFile != "" {
			fields["session_file"] = sessionFile
		}
		if piSessionID != "" {
			fields["pi_session_id"] = piSessionID
		}
		if hasRecent {
			fields["recent_count"] = len(recent)
		}
		for key, value := range map[string]interface{}{
			"model": payload.Model, "thinking": payload.Thinking, "context": payload.Context,
			"turn": payload.Turn, "usage": payload.Usage,
		} {
			if value != nil {
				fields[key] = value
			}
		}
		ev.Fields = fields
	}
	turnBoundary := opts.action == "session_start" || opts.action == "before_agent_start" || opts.action == "agent_start" ||
		opts.action == "turn_end" || piRunEnded(opts.action) || opts.action == "session_shutdown"
	if piRunEnded(opts.action) && piAgentEndAborted(payload) {
		if ev.Fields == nil {
			ev.Fields = map[string]interface{}{}
		}
		ev.Fields["aborted"] = true
	}
	mutate := func(ss *state.SessionState) bool {
		role := "agent"
		pane, exists := ss.Panes[role]
		isOvertaken := overtaken(now, pane.LastEvent)
		if isOvertaken {
			markOvertaken(ev)
			if turnBoundary {
				return false
			}
			setState, setActivity, setTool = "", "", ""
			clearTool = false
		}
		ss.SeenAt = now
		if !exists {
			pane = state.PaneState{Role: role, Agent: agentName}
		}
		prev := struct {
			State, Activity, Tool, LastKind string
			LastEvent, WorkingSince         time.Time
			Recent                          []string
			SessionFile, PiSessionID        string
			LastChatStatus                  string
			LastChatAt                      time.Time
		}{pane.State, pane.Activity, pane.Tool, pane.LastKind, pane.LastEvent, pane.WorkingSince, pane.Recent, pane.SessionFile, pane.PiSessionID, pane.LastChatStatus, pane.LastChatAt}
		prevRunningTools := slices.Clone(pane.RunningTools)
		prevActiveSubagents := maps.Clone(pane.ActiveSubagents)
		prevNarration := pane.Narration
		prevProgress := pane.PiProgress
		if turnBoundary {
			state.ClearRunningTools(&pane)
		}
		if opts.action == "tool_execution_start" {
			state.StartRunningTool(&pane, piToolName(payload), payload.ToolCallID, commandKey, occurredAt)
		}
		if opts.action == "tool_execution_end" {
			if ended, duration, matched := state.EndRunningTool(&pane, piToolName(payload), payload.ToolCallID, occurredAt); matched {
				completed = &completedTool{tool: ended.Tool, command: ended.Command, duration: duration, waitedForInput: ended.WaitedForInput}
			}
		}

		preserveBlockedQuestion := opts.action == "tool_execution_start" && pane.State == "blocked" && pane.LastKind == "waiting_for_user"
		clearStaleQuestionActivity := !isOvertaken && (opts.action == "tool_execution_end" || opts.action == "ui_prompt_end") && pane.LastKind == "waiting_for_user" && strings.HasPrefix(pane.Activity, "Question: ")
		if preserveBlockedQuestion {
			setState = ""
			setActivity = ""
			setTool = ""
			clearTool = false
			lastKind = pane.LastKind
		}

		if setState != "" {
			pane.State = setState
		}
		if !isOvertaken && (turnBoundary || pane.State != "working" || (setActivity != "" && opts.action != "tool_execution_start")) {
			pane.PiProgress = ""
		}
		if pane.State == "blocked" {
			state.MarkRunningToolsWaitedForInput(&pane)
		}
		normalizeHookWorkingSince(&pane, prev.State, prev.LastEvent, now)
		if setActivity != "" {
			pane.Activity = setActivity
		} else if clearStaleQuestionActivity {
			pane.Activity = ""
		}
		if setTool != "" {
			pane.Tool = setTool
		} else if clearTool && opts.action != "tool_execution_end" {
			pane.Tool = ""
		}
		if hasRecent {
			pane.Recent = recent
		}
		if sessionFile != "" {
			pane.SessionFile = sessionFile
		}
		if piSessionID != "" {
			pane.PiSessionID = piSessionID
		}
		if !isOvertaken {
			pane.LastKind = lastKind
			pane.LastEvent = now
			pane.Seq = now.UnixNano()
		}
		pane.Agent = agentName
		pane.Role = role
		if opts.action == "subagent_start" || opts.action == "subagent_stop" {
			updateSubagentChat(&pane, ev, opts.action, payload.SubagentID, payload.AgentType, payload.Description)
		}
		if opts.action == "tool_execution_start" {
			if !preserveBlockedQuestion && pane.State != prev.State {
				addVisibleStatusAt(ev, &pane, pane.State, reason, occurredAt)
			}
			if !isSubagentSpawnTool(agentName, piToolName(payload)) {
				addActionEntry(ev, &pane, piToolName(payload), call.detail(opts.cwd), occurredAt)
			}
		}
		if opts.action == "say" {
			addChatEntryAt(ev, &pane, "say", piAssistantMessageText(payload), occurredAt)
		}
		if piRunEnded(opts.action) {
			if !piAgentEndAborted(payload) {
				if errorMessage := piAgentEndError(payload); errorMessage != "" {
					addErrorEntry(ev, &pane, errorMessage, occurredAt)
				} else if text := piAssistantMessageText(payload); text != "" && pane.State == "done" {
					addChatEntryAt(ev, &pane, "message", text, occurredAt)
				}
			}
		}
		if !preserveBlockedQuestion && opts.action != "tool_execution_start" && pane.State != prev.State {
			addVisibleStatusAt(ev, &pane, pane.State, reason, occurredAt)
		}
		ss.Panes[role] = pane

		if pane.State == prev.State &&
			pane.Activity == prev.Activity &&
			pane.Tool == prev.Tool &&
			pane.LastKind == prev.LastKind &&
			pane.WorkingSince.Equal(prev.WorkingSince) &&
			slices.Equal(pane.Recent, prev.Recent) &&
			pane.SessionFile == prev.SessionFile &&
			pane.PiSessionID == prev.PiSessionID &&
			pane.LastChatStatus == prev.LastChatStatus &&
			pane.LastChatAt.Equal(prev.LastChatAt) &&
			pane.Narration == prevNarration &&
			pane.PiProgress == prevProgress &&
			maps.Equal(pane.ActiveSubagents, prevActiveSubagents) &&
			slices.Equal(pane.RunningTools, prevRunningTools) {
			return false
		}
		return true
	}
	started := opts.action == "session_start" && payload.StartReason != "reload"
	sampleUsage := opts.action == "session_start" || opts.action == "turn_end" || piRunEnded(opts.action)
	if sampleUsage || opts.action == "agent_start" {
		health := healthObservation{
			agent: agentName, conversation: piSessionID, launchID: opts.launchID, at: occurredAt,
			started: started, sampleUsage: sampleUsage, usage: piContextUsage(payload.Context, occurredAt),
		}
		mutate = health.with(mutate)
	}
	return preparedPiEvent{
		event: ev, mutate: mutate, after: after,
		recordCompleted: func() { r.recordToolDuration(opts.ctx, agentName, completed, stderr) },
	}, true
}

func piRecentForAction(action string, payload piPayload) ([]string, bool) {
	if payload.Recent != nil {
		return cleanPiRecent(payload.Recent), true
	}
	if action == "message_end" || piRunEnded(action) {
		if text := piAssistantMessageText(payload); text != "" {
			return cleanPiRecent(strings.Split(text, "\n")), true
		}
	}
	return nil, false
}

func piQuestionText(p piPayload) string {
	for _, text := range []string{p.Prompt, p.Tool.Summary, p.Text, p.Snippet} {
		if strings.TrimSpace(text) != "" {
			return text
		}
	}
	return ""
}

func piToolName(p piPayload) string {
	for _, name := range []string{p.ToolName, p.ToolNameSnake, p.Name, p.Tool.ToolName, p.Tool.ToolNameSnake, p.Tool.Name} {
		if clean := strings.TrimSpace(name); clean != "" {
			return clean
		}
	}
	return ""
}

func piToolActivity(p piPayload) string {
	return piToolCall(p).activity()
}

func piToolCall(p piPayload) toolCall {
	name := piToolName(p)
	args := piToolArgs(p)
	summary := strings.TrimSpace(p.Tool.Summary)
	fallbackSummary := func() string {
		if summary == "" {
			return ""
		}
		return truncatePromptLine(summary)
	}
	fallbackArg := func(keys ...string) string {
		if value := piToolArgString(args, keys...); value != "" {
			return value
		}
		return piSummaryDetail(summary)
	}

	if name == "" {
		if snippet := piArgsSnippet(args); snippet != "" {
			return toolCall{text: snippet}
		}
		return toolCall{text: fallbackSummary()}
	}

	var call toolCall
	switch piToolKind(name) {
	case "edit":
		call = toolCall{word: "Edit", arg: fallbackArg("file_path", "path", "filePath"), path: true}
	case "read":
		call = toolCall{word: "Read", arg: fallbackArg("file_path", "path", "filePath"), path: true}
	case "bash":
		call = toolCall{word: "Bash", arg: fallbackArg("command", "cmd")}
	case "agent":
		call = toolCall{word: "Agent", arg: fallbackArg("description", "prompt")}
	case "search":
		call = toolCall{word: "Search", arg: fallbackArg("pattern", "query", "path")}
	default:
		return toolCall{text: name}
	}
	if call.arg == "" {
		if summary := fallbackSummary(); summary != "" {
			return toolCall{text: summary}
		}
	}
	return call
}

func piToolKind(name string) string {
	switch strings.ToLower(strings.TrimSpace(name)) {
	case "edit", "write", "multiedit", "multi_edit", "notebookedit", "notebook_edit", "apply_patch":
		return "edit"
	case "read", "read_file":
		return "read"
	case "bash", "shell", "sh":
		return "bash"
	case "task", "agent":
		return "agent"
	case "grep", "glob", "search", "rg", "ripgrep", "find":
		return "search"
	default:
		return ""
	}
}

func piToolArgString(value interface{}, keys ...string) string {
	switch v := value.(type) {
	case nil:
		return ""
	case string:
		clean := strings.TrimSpace(v)
		if clean == "" {
			return ""
		}
		var parsed map[string]interface{}
		if err := json.Unmarshal([]byte(clean), &parsed); err == nil {
			return piToolArgString(parsed, keys...)
		}
		return clean
	case map[string]interface{}:
		for _, key := range keys {
			if s, ok := v[key].(string); ok && strings.TrimSpace(s) != "" {
				return strings.TrimSpace(s)
			}
		}
	case map[string]string:
		for _, key := range keys {
			if s := strings.TrimSpace(v[key]); s != "" {
				return s
			}
		}
	}
	return ""
}

func piSummaryDetail(summary string) string {
	summary = strings.TrimSpace(summary)
	if summary == "" {
		return ""
	}
	if i := strings.Index(summary, ":"); i >= 0 {
		return strings.TrimSpace(summary[i+1:])
	}
	return ""
}

func piToolArgs(p piPayload) interface{} {
	for _, value := range []interface{}{p.Args, p.Arguments, p.Input, p.Tool.Args, p.Tool.Arguments, p.Tool.Input} {
		if value != nil {
			return value
		}
	}
	return nil
}

func piArgsSnippet(value interface{}) string {
	switch v := value.(type) {
	case nil:
		return ""
	case string:
		return truncatePromptLine(v)
	case map[string]interface{}:
		for _, key := range []string{"command", "cmd", "path", "file_path", "pattern", "query", "description", "prompt", "text"} {
			if s, ok := v[key].(string); ok && strings.TrimSpace(s) != "" {
				return truncatePromptLine(s)
			}
		}
		data, err := json.Marshal(v)
		if err != nil {
			return ""
		}
		return truncatePromptLine(string(data))
	default:
		data, err := json.Marshal(v)
		if err != nil {
			return fmt.Sprint(v)
		}
		return truncatePromptLine(string(data))
	}
}

func piAssistantMessageText(p piPayload) string {
	for i := len(p.Messages) - 1; i >= 0; i-- {
		if text := piTextFromMessage(p.Messages[i]); text != "" {
			return text
		}
	}
	if text := piTextFromMessage(p.Message); text != "" {
		return text
	}
	switch p.AssistantMessageEvent.Type {
	case "", "text_start", "text_delta", "text_end":
	default:
		return ""
	}
	if text := piTextFromContent(p.AssistantMessageEvent.Content); text != "" {
		return text
	}
	if text, ok := p.AssistantMessageEvent.Delta.(string); ok && strings.TrimSpace(text) != "" {
		return text
	}
	return ""
}

func piAgentEndError(p piPayload) string {
	if piAgentEndAborted(p) {
		return ""
	}
	if errorMessage := strings.TrimSpace(p.ErrorMessage); errorMessage != "" {
		return errorMessage
	}
	if strings.EqualFold(strings.TrimSpace(p.StopReason), "error") {
		return "Pi reported an error"
	}
	return ""
}

func piAgentEndAborted(p piPayload) bool {
	return strings.EqualFold(strings.TrimSpace(p.StopReason), "aborted")
}

func piTextFromMessage(value interface{}) string {
	switch v := value.(type) {
	case nil:
		return ""
	case string:
		return ""
	case map[string]interface{}:
		if role, _ := v["role"].(string); role != "assistant" {
			return ""
		}
		if text := piTextFromContent(v["content"]); text != "" {
			return text
		}
		if text, _ := v["text"].(string); strings.TrimSpace(text) != "" {
			return text
		}
	}
	return ""
}

func piTextFromContent(value interface{}) string {
	switch v := value.(type) {
	case nil:
		return ""
	case string:
		return v
	case []interface{}:
		parts := make([]string, 0, len(v))
		for _, item := range v {
			obj, ok := item.(map[string]interface{})
			if !ok {
				continue
			}
			kind, _ := obj["type"].(string)
			if kind != "" && kind != "text" {
				continue
			}
			text, _ := obj["text"].(string)
			if strings.TrimSpace(text) != "" {
				parts = append(parts, text)
			}
		}
		return strings.Join(parts, "\n")
	}
	return ""
}

func cleanPiRecent(lines []string) []string {
	const limit = 40
	clean := make([]string, 0, len(lines))
	for _, line := range lines {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		clean = append(clean, redactCredentials(line))
	}
	if len(clean) > limit {
		clean = clean[len(clean)-limit:]
	}
	return clean
}
