// Package state provides manifest CRUD, locking, and session discovery.
//
// Use ProjectResolver for path-to-project attribution. It resolves symlinks,
// folds linked worktrees onto their main repo, and applies added-folder
// precedence; one-shot lookups should use ProjectIDAt. Session cwd, artifact,
// quest, and color seeding must use that mapping. Do not replace it with
// repo.Resolve, which skips the project registry. ProjectIDForFolder is the
// separate operation for assigning the ID of a folder being added.
//
// ProjectRegistry stores order, added folders, name overrides, and deleted
// (hidden) projects in projects.json. RepoColorStore stores colors in repo-colors.json under those
// same IDs, so project resolution must produce the key used by both.
//
// Pull-request watches, event logs, source deduplication, and per-watcher
// read/alert cursors live together in pull_requests.json. Mutations of that
// registry go through one flocked atomic write. Keep read_seq separate from
// alerted_seq: a user reading events and a daemon delivering alerts are
// independent consumers. Removing a watcher also removes its cursor.
package state

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"regexp"
	"sort"
	"time"
)

// validResumeID matches the shape of all resume IDs Claude Code, Codex,
// and Pi produce (UUIDs, ULIDs, dashed hex). Anything else — path separators,
// glob metacharacters, null bytes, spaces — is blanked out at deserialize
// time so downstream consumers can interpolate the value into filesystem
// or glob patterns without guarding against injection.
var validResumeID = regexp.MustCompile(`^[A-Za-z0-9_-]+$`)

// SanitizeResumeID returns v unchanged when it's a safe identifier, or
// "" when it contains characters that could escape filesystem / glob
// contexts (path traversal, wildcards, NUL, etc.). Exported so downstream
// consumers share the single source of truth rather than carrying their own
// copy of the regex.
func SanitizeResumeID(v string) string {
	if v == "" {
		return ""
	}
	if validResumeID.MatchString(v) {
		return v
	}
	return ""
}

// Manifest represents a questmaster session's persisted state.
// Extra holds unknown fields to preserve fields this version does not interpret.
type Manifest struct {
	SessionID     string           `json:"session_id"`
	TmuxServer    TmuxServer       `json:"tmux_server,omitempty"`
	CreatedAt     string           `json:"created_at,omitempty"`
	UpdatedAt     string           `json:"updated_at,omitempty"`
	Title         string           `json:"title,omitempty"`
	Cwd           string           `json:"cwd,omitempty"`
	WindowName    string           `json:"window_name,omitempty"`
	Agents        []AgentManifest  `json:"agents,omitempty"`
	AgentPath     string           `json:"agent_path,omitempty"`
	AgentLaunchID string           `json:"agent_launch_id,omitempty"`
	SessionType   string           `json:"session_type,omitempty"`
	Workers       []string         `json:"workers,omitempty"`
	Display       *DisplayMetadata `json:"display,omitempty"`
	// RuntimeDir is the session's runtime directory (NewRuntimeDir). It is
	// empty for a session started before it was recorded. Read it through
	// RecordedRuntimeDir, which validates it.
	RuntimeDir string `json:"runtime_dir,omitempty"`

	// Extra preserves unknown fields written by bash helpers
	// (e.g. parent_session, initial_prompt). A manifest from DiscoverSessions
	// shares its raw values with a cache: replace a value (SetExtra), never
	// write into its bytes in place.
	Extra map[string]json.RawMessage `json:"-"`
}

// LacksDedicatedServer marks historical ownership that cannot name a route.
// Aggregates treat these manifests as stopped; targeted actions refuse them.
func (m Manifest) LacksDedicatedServer() bool {
	return m.TmuxServer == "" || m.TmuxServer == "default"
}

// TmuxServer records the tmux socket label used when the session was created.
// Routing requires a nonempty dedicated label.
type TmuxServer string

// AgentManifest stores per-agent runtime state in the manifest.
type AgentManifest struct {
	Name     string `json:"name"`
	Role     string `json:"role"`
	CLI      string `json:"cli"`
	ResumeID string `json:"resume_id,omitempty"`
	Window   int    `json:"window"`
	// Model is the explicit model this agent was launched with, empty when it
	// took its role default. It is recorded so a model chosen once can be
	// offered again without Questmaster knowing the model exists.
	Model string `json:"model,omitempty"`
	// ReasoningEffort is the explicit reasoning effort this agent was launched
	// with, empty when it took its harness default. Recorded so Continue can
	// relaunch with the same effort instead of falling back to the default.
	ReasoningEffort string `json:"reasoning_effort,omitempty"`
	// Chrome records that the agent was launched with Claude in Chrome
	// (--chrome), so Continue, a resume and the switch between headless and the
	// TUI relaunch it with the flag.
	Chrome bool `json:"chrome,omitempty"`
	// Mode is how the agent process runs: ModeHeadless under a launcher with
	// no terminal UI, or ModeTUI. An empty value predates modes: it reads as
	// ModeTUI (AgentMode) but is not a recorded choice (RecordedAgentMode), until
	// a relaunch records one.
	Mode string `json:"mode,omitempty"`
	// ActualModel and ActualReasoningEffort are what a headless worker's
	// launcher recorded when its current process started: the model the harness
	// reported and the effort it was launched with (Claude's init reports none).
	// They differ from Model and ReasoningEffort, which are launch requests, and
	// are never relaunch input. The next start overwrites them.
	ActualModel           string `json:"actual_model,omitempty"`
	ActualReasoningEffort string `json:"actual_reasoning_effort,omitempty"`
	// ActualModelName is the harness's own display name for ActualModel, as it
	// gave it. Only Pi reports one.
	ActualModelName string `json:"actual_model_name,omitempty"`
}

// Agent modes recorded in AgentManifest.Mode.
const (
	// ModeHeadless runs the harness with no terminal UI under a launcher that
	// owns the pane, until a jump switches the session to ModeTUI. A TUI worker
	// returns to ModeHeadless by a relaunch (session.SwitchToHeadless).
	ModeHeadless = "headless"
	ModeTUI      = "tui"
)

// knownManifestKeys is the set of JSON keys mapped to typed Manifest fields.
// Every other key in a manifest object is preserved verbatim in Extra. Kept in
// sync with the struct tags above.
var knownManifestKeys = map[string]struct{}{
	"session_id": {}, "tmux_server": {}, "created_at": {}, "updated_at": {}, "title": {},
	"cwd": {}, "window_name": {}, "agents": {}, "agent_path": {}, "agent_launch_id": {},
	"session_type": {}, "workers": {}, "display": {}, "runtime_dir": {},
}

// UnmarshalJSON preserves unknown fields in Extra. It decodes the typed fields
// in one pass (encoding/json's optimized struct path) and captures unknown keys
// in a second shallow pass into RawMessage — far cheaper than the previous
// token-stream loop, which re-entered the reflection decoder per field and
// boxed every delimiter through Token().
func (m *Manifest) UnmarshalJSON(data []byte) error {
	// plain drops Manifest's methods (no recursion) and, via the json:"-" tag on
	// Extra, decodes only the typed fields.
	type plain Manifest
	var p plain
	if err := json.Unmarshal(data, &p); err != nil {
		return err
	}
	*m = Manifest(p)

	// Second pass: capture every key, then drop the ones already bound to a
	// typed field. RawMessage captures bytes without parsing the value subtree,
	// so unknown nested objects/arrays cost one allocation each, not a deep walk.
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(data, &raw); err != nil {
		return err
	}
	for key := range raw {
		if _, known := knownManifestKeys[key]; known {
			delete(raw, key)
		}
	}
	if len(raw) > 0 {
		m.Extra = raw
	}

	// Defense in depth: sanitize every resume ID before the manifest is
	// handed to consumers that splice it into filesystem paths or glob
	// patterns. A malformed value is blanked out rather than rejected so
	// the session remains usable; only the activity indicator goes dark.
	for i := range m.Agents {
		m.Agents[i].ResumeID = SanitizeResumeID(m.Agents[i].ResumeID)
	}
	for _, key := range []string{"claude_session_id", "codex_thread_id", "pi_session_id"} {
		value := m.ExtraString(key)
		if clean := SanitizeResumeID(value); clean != value {
			if clean == "" {
				delete(m.Extra, key)
			} else {
				m.SetExtra(key, clean)
			}
		}
	}
	return nil
}

// MarshalJSON merges typed fields with Extra to preserve unknown keys.
func (m Manifest) MarshalJSON() ([]byte, error) {
	type plain Manifest
	if len(m.Extra) == 0 {
		return json.Marshal(plain(m))
	}

	fields, err := m.marshalFields()
	if err != nil {
		return nil, err
	}
	return marshalObject(fields)
}

// ExtraString reads a string value from the manifest's Extra map.
func (m Manifest) ExtraString(key string) string {
	raw, ok := m.Extra[key]
	if !ok {
		return ""
	}
	var s string
	if err := json.Unmarshal(raw, &s); err != nil {
		return ""
	}
	return s
}

// agentSpec returns the first named agent-role entry, zero when there is none.
func (m Manifest) agentSpec() AgentManifest {
	for _, spec := range m.Agents {
		if spec.Role == "agent" && spec.Name != "" {
			return spec
		}
	}
	return AgentManifest{}
}

// AgentName returns the harness recorded for the agent pane.
func (m Manifest) AgentName() string {
	return m.agentSpec().Name
}

// AgentMode returns how the agent process runs: ModeHeadless or ModeTUI, or ""
// for a plain terminal session. A manifest without a recorded mode is ModeTUI.
func (m Manifest) AgentMode() string {
	switch spec := m.agentSpec(); {
	case spec.Name == "":
		return ""
	case spec.Mode == ModeHeadless:
		return ModeHeadless
	default:
		return ModeTUI
	}
}

// RecordedAgentMode returns the mode the agent's manifest entry records, "" when
// it records none: a plain terminal, or an agent launched before modes existed.
// AgentMode reads the second as ModeTUI; this tells the two apart, for a decision
// that must act only on a mode someone chose.
func (m Manifest) RecordedAgentMode() string {
	return m.agentSpec().Mode
}

// ActualAgentRuntime returns the model and reasoning effort a headless
// worker's launcher recorded when its current process started, empty when unknown.
func (m Manifest) ActualAgentRuntime() (model, reasoningEffort string) {
	spec := m.agentSpec()
	return spec.ActualModel, spec.ActualReasoningEffort
}

// ActualModelName returns the harness's own display name for the model
// ActualAgentRuntime returns, empty when it gave none.
func (m Manifest) ActualModelName() string {
	return m.agentSpec().ActualModelName
}

// RequestedAgentRuntime returns the model and reasoning effort the agent was
// launched with on request, empty for a value that took its default.
func (m Manifest) RequestedAgentRuntime() (model, reasoningEffort string) {
	spec := m.agentSpec()
	return spec.Model, spec.ReasoningEffort
}

// AgentRuntime is how a session's agent runs, as the CLI listings and the tracker
// rows report it. Every field is omitted when unknown, so a listing that embeds it
// only gains keys. The JSON names are the tracker rows'.
type AgentRuntime struct {
	// Mode is ModeHeadless (no terminal UI, under a launcher) or ModeTUI; empty
	// for a plain terminal. A worker that jumped to its TUI goes back to headless
	// by hand or once the daemon finds it idle.
	Mode string `json:"mode,omitempty"`
	// Model and ReasoningEffort are what a headless harness reported when it
	// started. A switch to the TUI keeps them (it resumes with the same flags);
	// a relaunch drops them. Empty for a session that never ran headless.
	Model           string `json:"model,omitempty"`
	ReasoningEffort string `json:"reasoning_effort,omitempty"`
	// ModelName is the harness's own display name for Model, as it gave it; empty
	// when it gave none (only Pi does).
	ModelName string `json:"model_name,omitempty"`
	// RequestedModel and RequestedReasoningEffort are what the agent was launched
	// with on request (the manifest's, whatever its mode), so a client can show
	// them when the harness reported nothing. Empty when the launch took the default.
	RequestedModel           string `json:"requested_model,omitempty"`
	RequestedReasoningEffort string `json:"requested_reasoning_effort,omitempty"`
}

// AgentRuntime returns the agent's mode, reported and requested model and effort.
func (m Manifest) AgentRuntime() AgentRuntime {
	rt := AgentRuntime{Mode: m.AgentMode()}
	rt.Model, rt.ReasoningEffort = m.ActualAgentRuntime()
	rt.ModelName = m.ActualModelName()
	rt.RequestedModel, rt.RequestedReasoningEffort = m.RequestedAgentRuntime()
	return rt
}

// AgentSessionType derives managed roles from the agent and parent fields.
func (m Manifest) AgentSessionType() string {
	if m.ExtraString("parent_session") != "" {
		return "worker"
	}
	if len(m.Agents) == 0 {
		return ""
	}
	return "master"
}

// SessionRole returns the visible role for a managed agent or plain shell session.
func (m Manifest) SessionRole() string {
	if role := m.AgentSessionType(); role != "" {
		return role
	}
	return "shell"
}

// SetExtra sets a string value in the manifest's Extra map.
func (m *Manifest) SetExtra(key, value string) {
	if m.Extra == nil {
		m.Extra = make(map[string]json.RawMessage)
	}
	raw, _ := json.Marshal(value)
	m.Extra[key] = raw
}

// NowUTC returns the current time in the format used by bash manifest helpers.
func NowUTC() string {
	return time.Now().UTC().Format("2006-01-02T15:04:05Z")
}

// ensureEOF confirms a decoder has consumed exactly one JSON value, rejecting
// trailing data. Shared with the DisplayMetadata decoder in display.go.
func ensureEOF(dec *json.Decoder) error {
	var extra json.RawMessage
	if err := dec.Decode(&extra); err != io.EOF {
		if err == nil {
			return fmt.Errorf("unexpected JSON value after object")
		}
		return err
	}
	return nil
}

func (m Manifest) marshalFields() (map[string]json.RawMessage, error) {
	fields := make(map[string]json.RawMessage, len(m.Extra)+10)

	if err := marshalField(fields, "session_id", m.SessionID); err != nil {
		return nil, err
	}
	if m.TmuxServer != "" {
		if err := marshalField(fields, "tmux_server", m.TmuxServer); err != nil {
			return nil, err
		}
	}
	if m.CreatedAt != "" {
		if err := marshalField(fields, "created_at", m.CreatedAt); err != nil {
			return nil, err
		}
	}
	if m.UpdatedAt != "" {
		if err := marshalField(fields, "updated_at", m.UpdatedAt); err != nil {
			return nil, err
		}
	}
	if m.Title != "" {
		if err := marshalField(fields, "title", m.Title); err != nil {
			return nil, err
		}
	}
	if m.Cwd != "" {
		if err := marshalField(fields, "cwd", m.Cwd); err != nil {
			return nil, err
		}
	}
	if m.WindowName != "" {
		if err := marshalField(fields, "window_name", m.WindowName); err != nil {
			return nil, err
		}
	}
	if len(m.Agents) > 0 {
		if err := marshalField(fields, "agents", m.Agents); err != nil {
			return nil, err
		}
	}
	if m.AgentLaunchID != "" {
		if err := marshalField(fields, "agent_launch_id", m.AgentLaunchID); err != nil {
			return nil, err
		}
	}
	if m.AgentPath != "" {
		if err := marshalField(fields, "agent_path", m.AgentPath); err != nil {
			return nil, err
		}
	}
	if m.SessionType != "" {
		if err := marshalField(fields, "session_type", m.SessionType); err != nil {
			return nil, err
		}
	}
	if len(m.Workers) > 0 {
		if err := marshalField(fields, "workers", m.Workers); err != nil {
			return nil, err
		}
	}
	if m.Display != nil && !m.Display.IsZero() {
		if err := marshalField(fields, "display", m.Display); err != nil {
			return nil, err
		}
	}
	if m.RuntimeDir != "" {
		if err := marshalField(fields, "runtime_dir", m.RuntimeDir); err != nil {
			return nil, err
		}
	}

	for key, raw := range m.Extra {
		if _, exists := fields[key]; exists {
			continue
		}
		fields[key] = raw
	}

	return fields, nil
}

func marshalField(fields map[string]json.RawMessage, key string, value any) error {
	raw, err := json.Marshal(value)
	if err != nil {
		return err
	}
	fields[key] = raw
	return nil
}

func marshalObject(fields map[string]json.RawMessage) ([]byte, error) {
	keys := make([]string, 0, len(fields))
	for key := range fields {
		keys = append(keys, key)
	}
	sort.Strings(keys)

	var buf bytes.Buffer
	buf.WriteByte('{')
	for i, key := range keys {
		if i > 0 {
			buf.WriteByte(',')
		}

		rawKey, err := json.Marshal(key)
		if err != nil {
			return nil, err
		}
		buf.Write(rawKey)
		buf.WriteByte(':')

		raw := fields[key]
		if raw == nil {
			buf.WriteString("null")
			continue
		}
		buf.Write(raw)
	}
	buf.WriteByte('}')

	return buf.Bytes(), nil
}
