// Package guard blocks the few worker actions that destroy work or leak
// secrets, on every harness. Each harness's pre-tool hook calls Check
// with the tool call; Check parses shell commands without running them and
// denies a call that breaks a rule, or that touches one and cannot be
// resolved. A worker's master (or the user) approves one blocked call at a
// time with a one-shot grant.
//
// The guard is a guardrail against mistakes, not a security boundary: a
// worker runs as the same user and can read its own grants.
package guard

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// Harness names.
const (
	HarnessClaude = "claude"
	HarnessCodex  = "codex"
	HarnessPi     = "pi"
	// HarnessAntigravity has its own hook input and verdict (parseInput,
	// Output).
	HarnessAntigravity = "antigravity"
)

// Harnesses lists the harnesses whose hook calls the guard.
func Harnesses() []string {
	return []string{HarnessClaude, HarnessCodex, HarnessPi, HarnessAntigravity}
}

// maxInputBytes bounds the hook input a check reads.
const maxInputBytes = maxScriptBytes + 16<<10

// maxManifestBytes bounds the manifest read.
const maxManifestBytes = 1 << 20

// Options is one check.
type Options struct {
	Harness string
	// Session is the session the hook runs in; the CLI fills it from
	// QUESTMASTER_SESSION.
	Session string
	// Root is the Questmaster state root.
	Root string
	// Stdin is the hook's JSON input.
	Stdin io.Reader
	// Environ reads environment variables (os.Getenv when nil).
	Environ func(string) string
	// Now is the clock (time.Now when nil).
	Now func() time.Time
	// TempDirs are the temp directories a worker may delete in
	// (DefaultTempDirs when nil).
	TempDirs []string
}

// Decision is a check's verdict. Block is false for an allowed call.
type Decision struct {
	Block  bool
	Reason string
}

// hookInput is a tool call as the guard reads it: the JSON Claude's and Codex's
// hooks and the Pi extension hand it, and what parseInput makes of another
// shape.
type hookInput struct {
	ToolName  string          `json:"tool_name"`
	ToolInput json.RawMessage `json:"tool_input"`
	Cwd       string          `json:"cwd"`
}

// parseInput reads a harness's hook input. Antigravity names the call
// {"toolCall":{"name":...,"args":{...}}}, beside the workspace's cwd.
func parseInput(harness string, data []byte) (hookInput, error) {
	var in hookInput
	if err := json.Unmarshal(data, &in); err != nil {
		return hookInput{}, err
	}
	if harness == HarnessAntigravity {
		var native struct {
			ToolCall struct {
				Name string          `json:"name"`
				Args json.RawMessage `json:"args"`
			} `json:"toolCall"`
		}
		if err := json.Unmarshal(data, &native); err != nil {
			return hookInput{}, err
		}
		in.ToolName, in.ToolInput = native.ToolCall.Name, native.ToolCall.Args
	}
	return in, nil
}

// call is a tool call the guard understands.
type call struct {
	tool    string   // native tool name
	command string   // a shell command
	reads   []string // paths a read tool opens
	globs   []string // glob patterns a search tool filters on
	patch   string   // an apply_patch body
}

func (o Options) environ(name string) string {
	if o.Environ != nil {
		return o.Environ(name)
	}
	return os.Getenv(name)
}

func (o Options) now() time.Time {
	if o.Now != nil {
		return o.Now()
	}
	return time.Now()
}

// Check decides one tool call. An error means the guard could not run; the
// caller allows the call and logs it.
func Check(o Options) (Decision, error) {
	if !state.IsValidSessionID(o.Session) {
		return Decision{}, nil
	}
	m, err := readManifest(o.Root, o.Session)
	if err != nil || m.AgentSessionType() != "worker" {
		return Decision{}, nil // a master, a shell, or an unknown session is not guarded
	}
	m.SessionID = o.Session
	data, err := io.ReadAll(io.LimitReader(o.Stdin, maxInputBytes+1))
	if err != nil {
		return Decision{}, fmt.Errorf("read hook input: %w", err)
	}
	oversize := len(data) > maxInputBytes
	if oversize {
		data = data[:maxInputBytes]
	}
	in, err := parseInput(o.Harness, data)
	if err != nil {
		if oversize {
			return o.tooComplex(string(data), "", m)
		}
		return Decision{}, fmt.Errorf("parse hook input: %w", err)
	}
	c, ok := classify(o.Harness, in)
	if !ok {
		return Decision{}, nil
	}
	home := o.environ("HOME")
	if home == "" {
		home, _ = os.UserHomeDir()
	}
	zoneDir := m.Cwd
	if zoneDir == "" {
		zoneDir = in.Cwd
	}
	v, tool, subject, shown, err := evaluate(o.env(home, zoneDir), c, in.Cwd)
	if err != nil {
		return o.tooComplex(subject, in.Cwd, m)
	}
	if v == nil {
		return Decision{}, nil
	}
	return o.decide(m, tool, subject, shown, in.Cwd, v)
}

// env is what a check knows about the machine and the worker's worktree.
func (o Options) env(home, zoneDir string) *Env {
	temps := o.TempDirs
	if temps == nil {
		temps = DefaultTempDirs(o.environ)
	}
	return &Env{
		Home: home, StateRoot: o.Root, Environ: o.environ, Rules: LoadRules(o.Root),
		Zone: findWorktree(zoneDir, home), TempDirs: temps,
	}
}

// tooComplex handles a command the guard cannot read through: it blocks it
// only when it mentions something a rule covers.
func (o Options) tooComplex(command, cwd string, m *state.Manifest) (Decision, error) {
	rule := riskyRule(command)
	if rule == "" || m == nil || !LoadRules(o.Root).On(rule) {
		return Decision{}, nil
	}
	return o.decide(m, "shell", command, command, cwd, &Violation{
		Rule:   rule,
		Reason: "this command is too large or nested to inspect and mentions something the guard covers: use a simple literal command",
	})
}

var riskyWords = []struct {
	re   *regexp.Regexp
	rule string
}{
	{regexp.MustCompile(`(^|[^A-Za-z0-9_-])(pkill|killall|killall5)([^A-Za-z0-9_-]|$)`), RuleProcessKill},
	{regexp.MustCompile(`(^|[^A-Za-z0-9_])(rm|rmdir|find)([^A-Za-z0-9_]|$)`), RuleDeleteOutside},
	{regexp.MustCompile(`(^|[^A-Za-z0-9_])git([^A-Za-z0-9_]|$)`), RuleForcePush},
	{regexp.MustCompile(`(?i)\.env|secrets`), RuleSecretRead},
}

func riskyRule(command string) string {
	for _, w := range riskyWords {
		if w.re.MatchString(command) {
			return w.rule
		}
	}
	return ""
}

func readManifest(root, session string) (*state.Manifest, error) {
	f, err := os.Open(filepath.Join(root, session+".json"))
	if err != nil {
		return nil, err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, maxManifestBytes+1))
	if err != nil || len(data) > maxManifestBytes {
		return nil, fmt.Errorf("manifest unreadable")
	}
	var m state.Manifest
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, err
	}
	return &m, nil
}

// classify turns a harness's tool call into one the guard checks. A tool the
// guard has no rule for is not ok.
func classify(harness string, in hookInput) (call, bool) {
	var fields map[string]json.RawMessage
	if len(in.ToolInput) == 0 || json.Unmarshal(in.ToolInput, &fields) != nil {
		return call{}, false
	}
	str := func(keys ...string) string {
		for _, k := range keys {
			var s string
			if raw, ok := fields[k]; ok && json.Unmarshal(raw, &s) == nil && s != "" {
				return s
			}
		}
		return ""
	}
	c := call{tool: in.ToolName}
	switch harness {
	case HarnessClaude:
		switch in.ToolName {
		case "Bash":
			c.command = str("command")
		case "Read":
			c.reads = []string{str("file_path")}
		case "Grep":
			c.reads = []string{str("path")}
			c.globs = []string{str("glob")}
		}
	case HarnessCodex:
		switch in.ToolName {
		case "Bash":
			c.command = str("command", "cmd")
			if c.command == "" {
				var parts []string
				if raw, ok := fields["command"]; ok && json.Unmarshal(raw, &parts) == nil {
					c.command = shellJoin(parts)
				}
			}
		case "apply_patch":
			c.patch = str("command", "input", "patch")
		}
	case HarnessPi:
		switch in.ToolName {
		case "bash":
			c.command = str("command")
		case "read":
			c.reads = []string{str("path", "file_path")}
		case "grep":
			c.reads = []string{str("path")}
			c.globs = []string{str("glob")}
		}
	case HarnessAntigravity:
		switch in.ToolName {
		case "run_command":
			c.command = str("CommandLine")
		case "manage_task":
			// send_input types into a running command, a shell among them.
			if str("Action") == "send_input" {
				c.command = str("Input")
			}
		case "read_file":
			c.reads = []string{str("Path")}
		}
	}
	if c.command == "" && c.patch == "" && len(c.reads) == 0 && len(c.globs) == 0 {
		return call{}, false
	}
	return c, true
}

// shellJoin quotes argv into one shell command line.
func shellJoin(parts []string) string {
	quoted := make([]string, len(parts))
	for i, p := range parts {
		quoted[i] = "'" + strings.ReplaceAll(p, "'", `'\''`) + "'"
	}
	return strings.Join(quoted, " ")
}

// evaluate runs the rules for one call. subject is the text a grant matches; shown
// is the part of the call the Worker Log names: the command, the delete line of a
// patch, or the path or glob a read names.
func evaluate(env *Env, c call, cwd string) (v *Violation, tool, subject, shown string, err error) {
	switch {
	case c.command != "":
		v, err = env.CheckCommand(c.command, cwd)
		return v, "shell", c.command, c.command, err
	case c.patch != "":
		for _, line := range strings.Split(c.patch, "\n") {
			if path, ok := strings.CutPrefix(strings.TrimSpace(line), "*** Delete File:"); ok {
				if v := env.CheckDelete("apply_patch delete", strings.TrimSpace(path), cwd); v != nil {
					return v, "apply_patch", c.patch, strings.TrimSpace(line), nil
				}
			}
		}
		return nil, "apply_patch", c.patch, "", nil
	}
	for _, p := range c.reads {
		if v := env.CheckRead(c.tool, p, cwd, false); v != nil {
			return v, c.tool, p, p, nil
		}
	}
	for _, g := range c.globs {
		if v := env.CheckRead(c.tool, g, cwd, true); v != nil {
			return v, c.tool, g, g, nil
		}
	}
	return nil, c.tool, "", "", nil
}

// decide turns a violation into a block, unless the worker holds an approved
// grant for exactly this call. Every block is recorded in the worker's Worker Log.
func (o Options) decide(m *state.Manifest, tool, subject, shown, cwd string, v *Violation) (Decision, error) {
	grants := &Grants{Root: o.Root, Now: o.Now}
	command := grantCommand(subject)
	outcome, grant, _, err := grants.Decide(Call{
		Worker: m.SessionID, Tool: tool, Cwd: cwd, Command: command, Rule: v.Rule, Reason: v.Reason,
	})
	if err != nil {
		// Without a grant file the guard still blocks: the worker can ask its
		// master, and the master can approve nothing, which is the safe side.
		o.recordBlock(m, Grant{Tool: tool, Cwd: cwd, Command: command, Rule: v.Rule}, shown)
		return Decision{Block: true, Reason: blockText(v, m.SessionID, "")}, nil
	}
	if outcome == Used {
		o.record(m, "guard_use", grant, "")
		return Decision{}, nil
	}
	o.recordBlock(m, grant, shown)
	return Decision{Block: true, Reason: blockText(v, m.SessionID, grant.ID)}, nil
}

// recordBlock writes a block's guard_block event and its Worker Log entry in one state
// write. Like the event alone it is best effort: a failure never changes the verdict.
func (o Options) recordBlock(m *state.Manifest, g Grant, shown string) {
	_ = workerfeed.RecordGuardBlockAt(o.Root, m.SessionID, guardEvent("guard_block", m, g, "", o.now()), shown, g.Rule, g.ID)
}

// grantCommand is the text a grant matches: the normalised command, with a long
// one cut and tagged by a hash of the whole so two long commands never match.
func grantCommand(subject string) string {
	command := NormalizeCommand(subject)
	if len(command) <= 1500 {
		return command
	}
	sum := sha256.Sum256([]byte(command))
	return command[:1500] + "…#" + hex.EncodeToString(sum[:8])
}

func blockText(v *Violation, worker, grantID string) string {
	var b strings.Builder
	fmt.Fprintf(&b, "BLOCKED by questmaster guard (rule: %s): %s.", v.Rule, v.Reason)
	if grantID != "" {
		fmt.Fprintf(&b, " Ask your master to approve: questmaster guard approve %s %s", worker, grantID)
		b.WriteString(". Report the grant ID and why you need this to your master with questmaster send master, then retry the exact same call once they approve it. The grant covers the whole call as you ran it: a shorter or different command needs its own grant, so if only one step needs approval, run that step alone first and report the grant it gets. Do not work around the block.")
	}
	return b.String()
}

// Record appends a guard event to the worker's state event log.
func (o Options) record(m *state.Manifest, action string, g Grant, by string) {
	RecordEvent(o.Root, m, action, g, by, o.now())
}

// RecordEvent appends a guard event (guard_block, guard_use, guard_approve or
// guard_deny) to the worker's state event log. The log is best effort: a
// failure to write it never changes the verdict. Only a block also shows in the
// Worker Log (recordBlock).
func RecordEvent(root string, m *state.Manifest, action string, g Grant, by string, at time.Time) {
	_ = state.AppendStateEventAt(root, m.SessionID, guardEvent(action, m, g, by, at))
}

// guardEvent is the state event of one guard action on a call.
func guardEvent(action string, m *state.Manifest, g Grant, by string, at time.Time) state.StateEvent {
	fields := map[string]interface{}{
		"rule": g.Rule, "grant": g.ID, "tool": g.Tool, "cwd": g.Cwd, "command": truncate(g.Command, 300),
	}
	if by != "" {
		fields["by"] = by
	}
	return state.StateEvent{Ts: at.UTC(), Agent: m.AgentName(), Role: "worker", Action: action, Fields: fields}
}

func truncate(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "…"
}

// Output renders a decision in the harness's hook format.
func Output(harness string, d Decision) []byte {
	if !d.Block {
		return []byte("{}\n")
	}
	var out any
	switch harness {
	case HarnessPi:
		out = map[string]any{"block": true, "reason": d.Reason}
	case HarnessAntigravity:
		out = map[string]any{"decision": "deny", "reason": d.Reason}
	default:
		out = map[string]any{"hookSpecificOutput": map[string]any{
			"hookEventName":            "PreToolUse",
			"permissionDecision":       "deny",
			"permissionDecisionReason": d.Reason,
		}}
	}
	data, _ := json.Marshal(out)
	return append(data, '\n')
}
